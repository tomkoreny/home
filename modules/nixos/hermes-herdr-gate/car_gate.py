"""SSH forced command that lets the car's display follow and start this host's coding agents.

car-display on the car's Raspberry Pi shows Tom's agents in herdr-core (`hc`, the
server the Herdr app's terminals run in), shows an agent's recent output, sends it a
reply typed on the car's screen, marks a finished agent seen and starts a new OMP
session in one of the Herdr app's spaces. herdr-core also reaches the terminals of the
machines it is connected to, addressed as `macos/t2c`; the car sees and starts those
too. sshd runs this for every connection with the car's key and puts the requested
command in SSH_ORIGINAL_COMMAND. It is split with shlex (never handed to a shell) and
must be exactly one of:

    list                 the agents, from the snapshot `hc events --json` starts with,
                         each with only what the car shows
    read TERMINAL N      `hc read --lines N -- TERMINAL`: its screen and N lines of
                         history above it, N 0 to 500
    send TERMINAL TEXT   `hc send --json -- TERMINAL TEXT`: the text, then Enter
    seen TERMINAL TURN   `hc label --json -- TERMINAL herdr.seen=TURN`
    new SPACE TEXT       `hc run`: a new OMP session in the Herdr app's space SPACE
                         (its `herdr.space` id), with TEXT as its first message

TERMINAL is the address (`t3c`, `macos/t2c`) of a terminal with an agent: its program
reports a status to herdr-core, as OMP does, or the program in front is a known agent
(AGENTS). A plain shell is neither listed, read, sent to nor labelled: what is typed
into a shell is a command. TEXT is one line of printable text up to 4000 characters.

send: an agent must be the program in front of the terminal, so the text never reaches
a shell OMP put in front of itself. herdr-core refuses to type into a program showing
a dialog (`blocked`: an approval or a question) unless given `--force`, which the gate
never passes: the car cannot answer an approval.

seen: what the Herdr app writes when Tom looks at a terminal, the turn he saw, which
clears the app's mark of a finished agent. TURN is at most the terminal's own turn; a
label already at or past it stays as it is.

new: the car names only the space and the first message; the gate takes the machine
and the folder from the space's live agents. A space is on one machine, and the
session starts there (`--on`); the folder is the one most of the space's agents run
in, on a tie the one of the agent whose status changed last. The terminal gets
`herdr.space=SPACE`, which makes the Herdr app show it as a new tab of that space,
and `started-by=car`. It runs what the app's + menu runs for an agent tab: the user's
login shell starts `omp TEXT`, and stays once OMP exits. On this machine OMP is given
by its whole path, elsewhere it is the word `omp` on that machine's login PATH. TEXT
may not start with `-`, which OMP would read as one of its flags.

Every call is appended to a JSON-lines audit log, a session's machine and folder
included. Every herdr-core call starts a core when none runs: the gate tries the
core's socket first and answers `herdr_core_not_running` (exit 69) itself instead.
herdr-core's own errors reach the car as herdr-core prints them, JSON on stderr with a
`kind` such as `blocked` or `not_found`; the gate's refusals are
`{"error": {"kind": "car_gate_denied", "message": ...}}`, exit 126.
"""

import collections
import json
import os
import re
import select
import shlex
import socket
import subprocess
import sys
import time
import unicodedata

HC = "@herdr_core@"
OMP = "@omp@"

# `t3c`, or `macos/t2c` for a terminal of a machine the core is connected to.
TERMINAL = re.compile(r"(?:[a-z0-9][a-z0-9._-]{0,31}/)?t[0-9a-z]{1,12}")
SPACE = re.compile(r"sp[A-Za-z0-9]{1,62}")
NUMBER = re.compile(r"0|[1-9][0-9]{0,8}")
MAX_LINES = 500
MAX_TEXT = 4000

# Programs that are agents when in front, before they report a status.
AGENTS = frozenset(("omp", "pi", "claude", "codex", "opencode", "gemini", "amp", "aider", "goose", "cursor-agent"))
# The labels the car shows: the app's space and tab, its name for them, and the turn Tom saw.
LABELS = ("where", "herdr.space", "herdr.tab", "herdr.seen")
STATUS = ("app", "state", "kind", "msg")

# The Herdr app's launcher for an agent tab (its + menu): the program in the user's
# login shell, then the shell. Given `sh PROGRAM ARGS...`; nothing in them is parsed.
LAUNCH = """shell=${SHELL:-/bin/sh}
case "${shell##*/}" in
  fish) exec "$shell" -lic 'command $argv[2..]; exec $argv[1] -li' "$shell" "$@" ;;
  sh|bash|zsh|dash|ksh) exec "$shell" -lic '"$@"; exec "$0" -li' "$shell" "$@" ;;
  *) exec sh -c '"$@"; exec "${SHELL:-sh}" -i' sh "$@" ;;
esac"""

CORE_NOT_RUNNING = 69  # sysexits' EX_UNAVAILABLE
SNAPSHOT_TIMEOUT = 8

LOG_DIR = os.path.join(os.path.expanduser("~"), ".local", "state", "herdr-car-gate")


def client():
    return (os.environ.get("SSH_CLIENT") or "").split(" ")[0]


def log(entry):
    try:
        os.makedirs(LOG_DIR, mode=0o700, exist_ok=True)
        with open(os.path.join(LOG_DIR, "log.jsonl"), "a") as f:
            f.write(json.dumps(entry, ensure_ascii=False) + "\n")
    except OSError:
        pass


def short(argv):
    return [a if len(a) <= 2000 else a[:2000] + "..." for a in argv]


def deny(reason, argv):
    log({"ts": time.time(), "client": client(), "denied": reason, "argv": [a[:200] for a in argv]})
    print(json.dumps({"error": {"kind": "car_gate_denied", "message": reason}}), file=sys.stderr)
    sys.exit(126)


def one_line(text):
    return bool(text.strip()) and len(text) <= MAX_TEXT and text.isprintable()


def refusal(argv):
    """Why argv is not one of the car's five requests, or None when it is."""
    verb, args = (argv[0], argv[1:]) if argv else ("", [])
    if verb == "list":
        return None if not args else "usage: list"
    if verb in ("read", "send", "seen"):
        if len(args) != 2:
            return "usage: %s TERMINAL %s" % (verb, {"read": "LINES", "send": "TEXT", "seen": "TURN"}[verb])
        if not TERMINAL.fullmatch(args[0]):
            return "not a terminal address: %s" % args[0][:80]
        if verb == "read" and (not NUMBER.fullmatch(args[1]) or int(args[1]) > MAX_LINES):
            return "lines must be 0 to %d" % MAX_LINES
        if verb == "send" and not one_line(args[1]):
            return "a reply is one line of printable text up to %d characters" % MAX_TEXT
        if verb == "seen" and not NUMBER.fullmatch(args[1]):
            return "a turn is a number: %s" % args[1][:80]
        return None
    if verb == "new":
        if len(args) != 2:
            return "usage: new SPACE TEXT"
        if not SPACE.fullmatch(args[0]):
            return "not a space id: %s" % args[0][:80]
        if not one_line(args[1]):
            return "a task is one line of printable text up to %d characters" % MAX_TEXT
        if args[1].startswith("-"):
            return "a task may not start with -"
        return None
    return "not allowed: %s" % verb[:80]


def core_running(env):
    """Whether a core answers on its socket. Asking herdr-core would start one."""
    try:
        with socket.socket(socket.AF_UNIX) as probe:
            probe.settimeout(2)
            probe.connect(os.path.join(env["XDG_RUNTIME_DIR"], "herdr-core", "default.sock"))
        return True
    except OSError:
        return False


def is_agent(terminal):
    return bool(terminal.get("status")) or (terminal.get("foreground") or {}).get("name") in AGENTS


def snapshot(env):
    """The agents among every terminal herdr-core knows, from the snapshot its events start with."""
    events = subprocess.Popen([HC, "events", "--json"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
    try:
        ready, _, _ = select.select([events.stdout], [], [], SNAPSHOT_TIMEOUT)
        line = events.stdout.readline() if ready else b""
    finally:
        events.kill()
        _, stderr = events.communicate()
    try:
        terminals = json.loads(line)["terminals"]
    except (ValueError, KeyError, TypeError):
        sys.stderr.write(stderr.decode(errors="replace") or json.dumps({"error": {"kind": "no_snapshot", "message": "hc events gave no snapshot"}}) + "\n")
        sys.exit(events.returncode if events.returncode and events.returncode > 0 else 1)
    return [t for t in terminals if is_agent(t)]


def plain(text):
    """Text without control characters and private-use icons, which the car's font lacks."""
    return "".join(c for c in text if c.isprintable() and unicodedata.category(c) != "Co")


def reduced(terminal):
    """What the car shows of a terminal, in herdr-core's own shape."""
    front = terminal.get("foreground") or {}
    status = terminal.get("status")
    labels = terminal.get("labels") or {}
    return {
        "address": terminal["address"],
        "foreground": {"name": front.get("name"), "cwd": front.get("cwd")},
        "name": terminal.get("name"),
        "title": plain(terminal.get("title") or ""),
        "status": status and {key: status[key][:MAX_TEXT] if key == "msg" else status[key] for key in STATUS if status.get(key) is not None},
        "status_ms": terminal.get("status_ms"),
        "turn": terminal.get("turn"),
        "state": terminal.get("state"),
        "cwd": terminal.get("cwd"),
        "labels": {key: labels[key] for key in LABELS if key in labels},
    }


def machine(address):
    """The machine of an address, None for this one's."""
    return address.rpartition("/")[0] or None


def folder(terminal):
    """Where a terminal's program runs now, else where it started."""
    return (terminal.get("foreground") or {}).get("cwd") or terminal.get("cwd")


def workspace(agents, space, argv):
    """The machine and folder of a space's live agents, for a new session there."""
    live = [t for t in agents if t.get("state") == "live" and (t.get("labels") or {}).get("herdr.space") == space]
    if not live:
        deny("no live agent is in that space: %s" % space, argv)
    machines = {machine(t["address"]) for t in live}
    if len(machines) != 1:
        deny("the space's agents are on more than one machine: %s" % space, argv)
    folders = collections.Counter(folder(t) for t in live if folder(t))
    if not folders:
        deny("no agent of that space has a folder: %s" % space, argv)
    newest = collections.defaultdict(int)
    for t in live:
        newest[folder(t)] = max(newest[folder(t)], t.get("status_ms") or 0)
    return machines.pop(), max(folders, key=lambda f: (folders[f], newest[f]))


def find(agents, address, argv):
    for terminal in agents:
        if terminal["address"] == address:
            return terminal
    deny("not an agent: %s" % address, argv)


def main():
    raw = os.environ.get("SSH_ORIGINAL_COMMAND", "")
    try:
        argv = shlex.split(raw)
    except ValueError as e:
        deny("unparsable command: %s" % e, [raw[:200]])
    reason = refusal(argv)
    if reason is not None:
        deny(reason, argv)

    env = {k: v for k, v in os.environ.items() if not k.startswith("HC_")}
    env.setdefault("XDG_RUNTIME_DIR", "/run/user/%d" % os.getuid())
    if not core_running(env):
        reason = "herdr-core is not running on this host, and the car may not start it"
        log({"ts": time.time(), "client": client(), "unavailable": reason, "argv": short(argv)})
        print(json.dumps({"error": {"kind": "herdr_core_not_running", "message": reason}}), file=sys.stderr)
        sys.exit(CORE_NOT_RUNNING)
    agents = snapshot(env)
    verb = argv[0]

    if verb == "list":
        log({"ts": time.time(), "client": client(), "argv": argv})
        listing = {"now_ms": int(time.time() * 1000), "terminals": [reduced(t) for t in agents]}
        print(json.dumps(listing, ensure_ascii=False, separators=(",", ":")))
        return

    if verb == "new":
        space, text = argv[1], argv[2]
        on, cwd = workspace(agents, space, argv)
        log({"ts": time.time(), "client": client(), "argv": short(argv), "on": on, "cwd": cwd})
        command = [HC, "run", "--bg", "--json", "--no-parent", "--keep"] + (["--on", on] if on else [])
        command += ["--cwd", cwd, "--label", "herdr.space=" + space, "--label", "started-by=car"]
        command += ["--", "/bin/sh", "-c", LAUNCH, "sh", "omp" if on else OMP, text]
        os.execve(HC, command, env)

    terminal = find(agents, argv[1], argv)
    address = terminal["address"]
    if verb == "read":
        command = [HC, "read", "--lines", argv[2], "--", address]
    elif verb == "send":
        front = (terminal.get("foreground") or {}).get("name")
        if terminal.get("state") != "live" or front not in AGENTS:
            deny("no agent is the program in front of %s: %s" % (address, front or "none known yet"), argv)
        command = [HC, "send", "--json", "--", address, argv[2]]
    else:
        turn = int(argv[2])
        if turn > (terminal.get("turn") or 0):
            deny("%s has not reached turn %d" % (address, turn), argv)
        seen = (terminal.get("labels") or {}).get("herdr.seen") or ""
        if seen.isdigit() and int(seen) >= turn:
            log({"ts": time.time(), "client": client(), "argv": argv, "unchanged": seen})
            print(json.dumps({"labels": {"herdr.seen": seen}}))
            return
        command = [HC, "label", "--json", "--", address, "herdr.seen=%d" % turn]
    log({"ts": time.time(), "client": client(), "argv": short(argv)})
    os.execve(HC, command, env)


if __name__ == "__main__":
    main()
