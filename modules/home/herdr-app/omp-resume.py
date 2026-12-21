#!/usr/bin/env python3
"""Reopen OMP sessions in Herdr app terminals after herdr-core loses them.

herdr-core keeps the terminals of the Herdr app. When the core stops (a reboot,
a logout, a crash), each kept terminal comes back under its old address as a
plain shell in its old folder; the program that ran in it is gone. An OMP
conversation is still on disk then, but nothing reopens it.

While terminals are alive, this records for each address the session file of
the OMP running in it. OMP names that file itself: it writes
~/.omp/agent/terminal-sessions/<pty> (the folder, then the session file)
whenever a session starts or changes, so two sessions in one folder are never
confused. When a recorded terminal is later found recreated with only its
shell in it, `omp --resume <file>` is typed into it.

A terminal counts as recreated when its shell is a different process from the
recorded one. OMP gone from the same shell means the user quit it, and the
record is dropped. Text is only ever typed at a shell: a returned terminal whose
shell has been replaced (`exec nvim` keeps its process id) is left alone. At
most one session is resumed per pass, so a restart does not start every OMP at
once. The core is never started from here: nothing happens until the app or
`hc` has started it.

On NixOS the hourly janitor uses the same terminal identities in reverse:
exit idle OMP into its original shell and leave an Enter-to-resume prompt.
It never closes a terminal or asks a model to read the conversation.

usage: omp-resume.py HC [--park-idle [--dry-run]]
"""

from __future__ import annotations

import argparse
import datetime as dt
import json
import mmap
import os
import pwd
import select
import shlex
import signal
import socket
import subprocess
import sys
import time
from pathlib import Path

INTERVAL = 3  # seconds between passes
RESUME_WINDOW = 600  # a recreated terminal still busy after this is the user's
SETTLE = 30  # after typing a resume, let OMP start before judging the shell
FORGET_AFTER = 30 * 86400  # records of terminals that never came back

HC = "hc"
STATE_HOME = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state")
STATE = STATE_HOME / "herdr-omp-resume/terminals.json"
CRUMBS = Path.home() / ".omp/agent/terminal-sessions"


def shell_names() -> frozenset[str]:
    """What a shell is called here: /etc/shells, the login shell, $SHELL and the usual ones."""
    names = {"sh", "bash", "zsh", "fish", "dash", "ksh", "nu"}
    try:
        names.update(Path(line).name for line in Path("/etc/shells").read_text().split() if line.startswith("/"))
    except OSError:
        pass
    names.update(Path(shell).name for shell in (os.environ.get("SHELL"), pwd.getpwuid(os.getuid()).pw_shell) if shell)
    return frozenset(names)


SHELLS = shell_names()


def log(message: str) -> None:
    print(message, flush=True)


def core_running() -> bool:
    """Whether a core answers on its socket. Calling `hc` would start one."""
    try:
        with socket.socket(socket.AF_UNIX) as probe:
            probe.settimeout(2)
            probe.connect(str(CORE_SOCKET))
        return True
    except OSError:
        return False


def hc(*args: str) -> dict:
    # `hc send` holds a message while the terminal has an unsent draft, for up to a minute.
    result = subprocess.run([HC, *args, "--json"], capture_output=True, text=True, timeout=90)
    if result.returncode != 0:
        raise RuntimeError(f"hc {' '.join(args)}: {result.stderr.strip() or result.stdout.strip()}")
    return json.loads(result.stdout)


# What the system knows about a process, asked the way each system answers.
# BOOT names this boot, start_stamp tells two processes with one pid apart,
# started_at is the start in seconds since the epoch, pty_of is the terminal
# under the name OMP gives its crumb, and comm is the name it runs under now.
if sys.platform == "darwin":
    # macOS has neither /proc nor a runtime directory: the core keeps its
    # socket with its state, and `sysctl` and `ps` answer what /proc does.
    CORE_SOCKET = STATE_HOME / "herdr-core/default/default.sock"
    BOOT = subprocess.run(
        ["/usr/sbin/sysctl", "-n", "kern.bootsessionuuid"], capture_output=True, text=True, check=True
    ).stdout.strip()

    def ps(pid: int, column: str) -> str | None:
        """One `ps` column of a process, None once the process is gone."""
        result = subprocess.run(
            ["/bin/ps", "-o", f"{column}=", "-p", str(pid)], capture_output=True, text=True, env={"LC_ALL": "C"}
        )
        return result.stdout.strip() or None

    def started_at(pid: int) -> float | None:
        started = ps(pid, "lstart")  # "Sat Nov 14 10:36:57 2026", in local time
        return time.mktime(time.strptime(started, "%a %b %d %H:%M:%S %Y")) if started else None

    def start_stamp(pid: int) -> int | None:
        started = started_at(pid)
        return None if started is None else int(started)

    def pty_of(pid: int) -> str | None:
        tty = ps(pid, "tty")  # "ttys034", or "??" without one
        return tty if tty and tty.startswith("ttys") else None

    def comm(pid: int) -> str | None:
        return ps(pid, "ucomm")

else:
    CORE_SOCKET = Path(os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}") / "herdr-core" / "default.sock"
    BOOT = Path("/proc/sys/kernel/random/boot_id").read_text().strip()
    BOOT_TIME = next(
        int(line.split()[1]) for line in Path("/proc/stat").read_text().splitlines() if line.startswith("btime ")
    )
    TICKS = os.sysconf("SC_CLK_TCK")

    def start_stamp(pid: int) -> int | None:
        try:
            stat = Path(f"/proc/{pid}/stat").read_text()
        except OSError:
            return None
        return int(stat[stat.rindex(")") + 2:].split()[19])

    def started_at(pid: int) -> float | None:
        ticks = start_stamp(pid)
        return None if ticks is None else BOOT_TIME + ticks / TICKS

    def pty_of(pid: int) -> str | None:
        try:
            tty = os.readlink(f"/proc/{pid}/fd/0")
        except OSError:
            return None
        return "pts-" + tty.removeprefix("/dev/pts/") if tty.startswith("/dev/pts/") else None

    def comm(pid: int) -> str | None:
        try:
            return Path(f"/proc/{pid}/comm").read_text().strip()
        except OSError:
            return None


def process_id(pid: int) -> str | None:
    """A name for a process that a reused pid or another boot cannot match."""
    stamp = start_stamp(pid)
    return None if stamp is None else f"{BOOT}:{pid}:{stamp}"


def is_shell(pid: int) -> bool:
    """Whether a process is a shell, by the name it runs under now."""
    return comm(pid) in SHELLS


def crumb_session(pty: str, since: float, argv: list[str] | None = None) -> tuple[bool, str | None]:
    """A current session link for this pty, and its session file if that exists."""
    crumb = CRUMBS / pty
    try:
        stale = crumb.stat().st_mtime < since
        if stale and not argv:
            return False, None
        lines = crumb.read_text(errors="replace").split("\n")
    except OSError:
        return False, None
    if len(lines) < 2 or not lines[1]:
        return False, None
    # Resuming the same file on the same pty leaves an unchanged link's mtime
    # alone. Only the live OMP's explicit session argument can confirm that link.
    if stale and argv[1:] not in (["--resume", lines[1]], ["--restore", lines[1]]):
        return False, None
    return True, lines[1] if os.path.isfile(lines[1]) else None


def visible_terminals() -> set[str]:
    """Protect the whole visible tab, including split panes. The window can be closed."""
    home = Path(os.environ.get("HERDR_APP_HOME") or Path.home() / ".config/herdr-app")
    if not (home / "herdr-app.sock").is_socket():
        return set()
    window = subprocess.run(["herdr-app", "ls"], capture_output=True, text=True, timeout=10)
    # After an unclean shutdown the socket can outlive the window. Don't
    # mistake a hung window or a permission error for an absent one.
    if window.returncode and window.stderr.startswith("herdr-app: no Herdr window at "):
        if "(os error 111)" in window.stderr or "(os error 2)" in window.stderr:
            return set()
    window.check_returncode()
    return {
        pane["terminal"]
        for space in json.loads(window.stdout)["spaces"] if space["active"] and not space.get("machine")
        for tab in space["tabs"] if tab["active"]
        for pane in tab["terminals"]
    }


def last_message(session: str) -> float | None:
    """Read backwards past OMP's restore bookkeeping, not through the whole conversation."""
    with open(session, "rb") as handle:
        if not os.fstat(handle.fileno()).st_size:
            return None
        data = mmap.mmap(handle.fileno(), 0, access=mmap.ACCESS_READ)
    with data:
        end = len(data)
        while end > 0:
            start = data.rfind(b"\n", 0, end) + 1
            if start < end:
                entry = json.loads(data[start:end])
                if entry.get("type") == "message" and (entry.get("message") or {}).get("role") in ("user", "assistant"):
                    stamp = entry.get("timestamp")
                    return dt.datetime.fromisoformat(stamp).timestamp() if isinstance(stamp, str) else None
            end = start - 1
    return None


def idle_session(info: dict, cutoff: float) -> str | None:
    """Only a kept app shell with a directly attached, idle OMP and a current session file."""
    status = info.get("status") or {}
    fg = info.get("foreground") or {}
    root, pid = info.get("pid"), fg.get("pid")
    if (info["state"] != "live" or not info["keep"] or info.get("parent") or not info["labels"].get("herdr.tab")
            or status.get("app") != "omp" or status.get("state") not in ("idle", "done")
            or not info.get("status_ms")
            or not root or not pid or root == pid or fg.get("name") != "omp" or not is_shell(root)):
        return None
    proc = Path(f"/proc/{pid}")
    # /proc stat after comm: state, ppid, pgrp, session, tty, foreground pgrp.
    fields = (proc / "stat").read_text().rsplit(")", 1)[1].split()
    if int(fields[1]) != root or int(fields[5]) != pid or comm(pid) != "omp":
        return None
    if any(children.read_text().strip() for children in (proc / "task").glob("*/children")):
        return None  # a tool or background job is still running
    pty, since = pty_of(pid), started_at(pid)
    if not pty or pty != pty_of(root) or since is None:
        return None
    _, session = crumb_session(pty, since - 5, fg.get("argv"))
    if not session or not session.isprintable() or not Path(session).is_absolute():
        return None
    if info["status_ms"] <= cutoff * 1000 and os.stat(session).st_mtime <= cutoff:
        return session
    # Core recovery starts every kept OMP with --restore, resetting both
    # clocks even when nobody touched the session. A deliberate --resume
    # (including Enter on a parked tab) gets a fresh 24 hours instead.
    if (fg.get("argv") or [])[1:] == ["--restore", session]:
        last = last_message(session)
        if last is not None and last <= cutoff:
            return session
    return None


def park_terminal(address: str, cutoff: float, dry_run: bool) -> bool:
    info = hc("get", address)
    session = idle_session(info, cutoff)
    if not session or address in visible_terminals():
        return False
    root, pid = info["pid"], info["foreground"]["pid"]
    shell = process_id(root)
    if not shell:
        return False
    # SIGTERM runs OMP's draft-saving teardown. Ctrl+D can delete a character
    # in an unsent draft. A pidfd targets only this process, never a reused PID.
    fd = os.pidfd_open(pid)
    try:
        current = hc("get", address)
        if (current["created_ms"] != info["created_ms"] or current.get("pid") != root
                or current.get("status_ms") != info["status_ms"]
                or (current.get("foreground") or {}).get("pid") != pid
                or process_id(root) != shell or idle_session(current, cutoff) != session):
            return False
        if dry_run:
            log(f"{address}: would park")
            return True
        signal.pidfd_send_signal(fd, signal.SIGTERM)
        if not select.select([fd], [], [], 20)[0]:
            raise RuntimeError("OMP did not exit; leaving the terminal alone")
    finally:
        os.close(fd)

    # The app launches OMP from bash -ic, which execs an interactive shell
    # when OMP exits. Never type into a replacement terminal or another job.
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        current = hc("get", address)
        if current["created_ms"] != info["created_ms"] or current.get("pid") != root or process_id(root) != shell:
            raise RuntimeError("terminal changed after OMP exited")
        if (current.get("foreground") or {}).get("pid") == root and is_shell(root):
            fields = Path(f"/proc/{root}/stat").read_text().rsplit(")", 1)[1].split()
            if int(fields[5]) == root:
                break
        time.sleep(0.1)
    else:
        raise RuntimeError("original shell did not return")
    hc("send", address, "omp-resume-prompt " + shlex.quote(session))
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        fg = hc("get", address).get("foreground") or {}
        argv = fg.get("argv") or []
        if len(argv) >= 2 and Path(argv[-2]).name == "omp-resume-prompt" and argv[-1] == session:
            log(f"{address}: parked")
            return True
        time.sleep(0.2)
    raise RuntimeError("resume prompt did not start")


def park_idle(cutoff: float, dry_run: bool = False) -> int:
    if not core_running():
        return 0
    count = 0
    for terminal in hc("ls")["terminals"]:
        address = terminal["address"]
        if ("/" in address or terminal["state"] != "live" or terminal.get("agent") != "omp"
                or terminal.get("status") not in ("idle", "done")):
            continue
        try:
            count += park_terminal(address, cutoff, dry_run)
        except (OSError, RuntimeError, ValueError, subprocess.SubprocessError) as error:
            log(f"{address}: could not park: {error}")
    return count


def note_omp(address: str, records: dict, now: float) -> None:
    """Record, or refresh, the session of the OMP running in a terminal."""
    record = records.get(address)
    argv = None
    if not record or process_id(record["shell_pid"]) != record["shell"]:
        # Unknown, or its shell was replaced since: nothing recorded applies to this OMP.
        records.pop(address, None)
        info = hc("get", address)
        foreground = info.get("foreground") or {}
        omp = foreground.get("pid")
        if foreground.get("name") == "omp":
            argv = foreground.get("argv")
        shell = process_id(info["pid"])
        pty = pty_of(info["pid"])
        since = started_at(omp) if omp else None
        if shell is None or pty is None or since is None:
            return
        record = {
            "created": info.get("created_ms"),
            "shell": shell,
            "shell_pid": info["pid"],
            "pty": pty,
            "omp_since": since - 5,
        }
    written, session = crumb_session(record["pty"], record["omp_since"], argv)
    if written and session != record.get("session"):
        if session:
            log(f"{address}: {session}")
            record["session"] = session
        else:
            # A new session OMP has not saved yet: the recorded one is no longer in this terminal.
            record.pop("session", None)
    record["seen"] = now
    record.pop("lost", None)
    record.pop("sent", None)
    records[address] = record


def note_other(address: str, records: dict, now: float, may_resume: bool) -> bool:
    """A recorded terminal without OMP: forget it, or resume it. True when a resume was typed."""
    record = records[address]
    if "session" not in record:
        del records[address]
        return False
    info = hc("get", address)
    root = info.get("pid")
    shell = process_id(root) if root else None
    if info.get("created_ms") != record["created"]:
        log(f"{address}: another terminal took this address, forgetting {record['session']}")
        del records[address]
        return False
    if shell is None:
        # The core is up but has not started this terminal's shell yet.
        return False
    if shell == record["shell"]:
        if now - record.get("sent", 0) > SETTLE:
            log(f"{address}: OMP was quit, forgetting {record['session']}")
            del records[address]
        return False
    lost = record.setdefault("lost", now)
    # The shell itself in the foreground, and still a shell: `exec cat` keeps its pid.
    idle = (info.get("foreground") or {}).get("pid") == root and is_shell(root)
    if not idle:
        if now - lost > RESUME_WINDOW:
            log(f"{address}: recreated but in use, forgetting {record['session']}")
            del records[address]
        return False
    if not os.path.isfile(record["session"]):
        log(f"{address}: {record['session']} is gone, nothing to resume")
        del records[address]
        return False
    if not may_resume:
        return False
    pty = pty_of(root)
    if pty is None:
        return False
    hc("send", address, "omp --resume " + shlex.quote(record["session"]))
    log(f"{address}: resumed {record['session']}")
    record.update(shell=shell, shell_pid=root, pty=pty, omp_since=now - 5, sent=now, seen=now)
    record.pop("lost", None)
    return True


def one_pass(records: dict) -> None:
    now = time.time()
    resumed = False
    live = [t for t in hc("ls")["terminals"] if t.get("state") == "live" and "/" not in t["address"]]
    for terminal in live:
        address = terminal["address"]
        try:
            if terminal.get("agent") == "omp":
                note_omp(address, records, now)
            elif address in records:
                resumed = note_other(address, records, now, not resumed) or resumed
        except (RuntimeError, OSError, KeyError, ValueError, subprocess.TimeoutExpired) as error:
            log(f"{address}: skipped this pass: {error}")
    for address in [a for a, r in records.items() if now - r.get("seen", now) > FORGET_AFTER]:
        del records[address]


def main() -> None:
    try:
        records = json.loads(STATE.read_text())
    except (OSError, ValueError):
        records = {}
    saved = json.dumps(records, sort_keys=True)
    while True:
        if core_running():
            try:
                one_pass(records)
            except (RuntimeError, OSError, ValueError, subprocess.TimeoutExpired) as error:
                log(f"pass failed: {error}")
            current = json.dumps(records, sort_keys=True)
            if current != saved:
                STATE.parent.mkdir(parents=True, exist_ok=True)
                scratch = STATE.with_suffix(".tmp")
                scratch.write_text(current)
                scratch.replace(STATE)
                saved = current
        time.sleep(INTERVAL)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("hc", help="path to herdr-core's hc")
    parser.add_argument("--park-idle", action="store_true", help="park local sessions idle for 24 hours and exit")
    parser.add_argument("--dry-run", action="store_true", help="list parking candidates without changing anything")
    args = parser.parse_args()
    HC = args.hc
    if args.park_idle:
        count = park_idle(time.time() - 86400, args.dry_run)
        log(f"omp-tab-janitor: {count} {'eligible' if args.dry_run else 'parked'}")
    elif args.dry_run:
        parser.error("--dry-run requires --park-idle")
    else:
        main()
