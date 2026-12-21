"""Recovery tests for omp-resume.py, against a private herdr-core.

Each test starts a kept terminal, records it as running an OMP session, stops
the core as a reboot does, and lets the next `hc` call bring the terminal back
as a plain shell. `omp` is a stand-in that writes its arguments to a file.
Nothing here touches the user's own core: HOME, XDG_RUNTIME_DIR and
XDG_STATE_HOME are scratch.
"""

import importlib.util
import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

sys.dont_write_bytecode = True

HC = shutil.which("hc")
ROOT: Path
SAVED_ENV: dict[str, str]
LOG: list[str] = []
resume = None


def setUpModule():
    global ROOT, SAVED_ENV, resume
    if HC is None:
        raise unittest.SkipTest("herdr-core (hc) is not installed")
    # macOS keeps the core's socket under the state directory, and its own
    # temporary directory is too long a path for a socket.
    ROOT = Path(tempfile.mkdtemp(prefix="omp-resume-test-", dir="/tmp" if sys.platform == "darwin" else None))
    (ROOT / "run").mkdir(mode=0o700)
    (ROOT / "bin").mkdir()
    # A recovered NixOS login shell can rebuild PATH despite the guards
    # below. Its first user profile must also resolve to the test programs.
    (ROOT / ".nix-profile").mkdir()
    (ROOT / ".nix-profile/bin").symlink_to(ROOT / "bin", target_is_directory=True)
    stand_in = ROOT / "bin" / "omp"
    stand_in.write_text('#!/bin/sh\nprintf \'%s\\n\' "$@" > "$HOME/omp-called"\n')
    stand_in.chmod(0o755)
    SAVED_ENV = dict(os.environ)
    os.environ.clear()
    os.environ.update(
        HOME=str(ROOT),
        XDG_RUNTIME_DIR=str(ROOT / "run"),
        XDG_STATE_HOME=str(ROOT / "state"),
        # The stand-in first; the shells the core starts must not put the real
        # omp ahead of it by rebuilding PATH from the system profile, which
        # these NixOS and nix-darwin guards prevent.
        PATH=f"{ROOT / 'bin'}:{Path(HC).parent}:{SAVED_ENV.get('PATH', '')}",
        SHELL=shutil.which("sh", path=SAVED_ENV.get("PATH")) or "/bin/sh",
        TERM="xterm-256color",
        __NIXOS_SET_ENVIRONMENT_DONE="1",
        __ETC_PROFILE_SOURCED="1",
        __NIX_DARWIN_SET_ENVIRONMENT_DONE="1",
    )
    spec = importlib.util.spec_from_file_location("omp_resume", Path(__file__).with_name("omp-resume.py"))
    resume = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = resume
    spec.loader.exec_module(resume)
    resume.HC = HC
    resume.log = LOG.append


def tearDownModule():
    if HC is None:
        return
    subprocess.run([HC, "server", "stop"], capture_output=True, timeout=60)
    os.environ.clear()
    os.environ.update(SAVED_ENV)
    shutil.rmtree(ROOT, ignore_errors=True)


def hc(*args):
    result = subprocess.run([HC, *args, "--json"], capture_output=True, text=True, check=True, timeout=60)
    return json.loads(result.stdout)


def wait_for(check, what, timeout=30):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        value = check()
        if value:
            return value
        time.sleep(0.2)
    raise AssertionError(f"timed out waiting for {what}")


class RecoveryTests(unittest.TestCase):
    def setUp(self):
        self.called = ROOT / "omp-called"
        self.called.unlink(missing_ok=True)
        LOG.clear()

    def passes(self, records, until=lambda: False, count=5):
        """Runs the service's pass as its loop does, until `until` holds or `count` passes are done."""
        for _ in range(count):
            resume.one_pass(records)
            if until():
                return
            time.sleep(1)

    def recovered_terminal(self):
        """A terminal that ran a recorded OMP session, back as a plain shell after the core stopped."""
        address = hc("run", "--bg", "--keep", "--cwd", str(ROOT))["address"]
        self.addCleanup(subprocess.run, [HC, "kill", address], capture_output=True, timeout=60)
        before = wait_for(lambda: (info := hc("get", address)).get("pid") and info, "the terminal's shell")
        session = ROOT / f"{address}.jsonl"
        session.write_text("{}\n")
        records = {
            address: {
                "created": before["created_ms"],
                "shell": resume.process_id(before["pid"]),
                "shell_pid": before["pid"],
                "pty": resume.pty_of(before["pid"]),
                "omp_since": 0,
                "session": str(session),
                "seen": time.time(),
            }
        }
        subprocess.run([HC, "server", "stop"], check=True, capture_output=True, timeout=60)
        wait_for(lambda: hc("get", address).get("pid") not in (None, before["pid"]), "the terminal to come back")
        return address, records, session

    @unittest.skipUnless(sys.platform == "linux" and shutil.which("herdr-app"), "needs the desktop CLI")
    def test_dead_window_socket_after_restart_does_not_block_parking(self):
        os.environ["HERDR_APP_HOME"] = str(ROOT)
        sock = ROOT / "herdr-app.sock"
        with socket.socket(socket.AF_UNIX) as window:
            window.bind(str(sock))
        self.addCleanup(sock.unlink)
        self.assertEqual(resume.visible_terminals(), set())

    @unittest.skipUnless(sys.platform == "linux", "only NixOS parks idle sessions")
    def test_park_only_idle_app_shell_and_resume_its_exact_session(self):
        # The real core owns the terminal, the foreground process and the status.
        # Let the test OMP report idle, save its pty link, and exit on SIGTERM.
        omp = ROOT / "bin/omp"
        original = omp.read_text()
        self.addCleanup(omp.write_text, original)
        omp.write_text(
            "#!/bin/sh\n"
            "trap 'exit 0' TERM\n"
            "printf '%s\\n' \"$PWD\" \"$1\" > \"$HOME/.omp/agent/terminal-sessions/pts-${2}\"\n"
            "printf '\\033]7501;state=idle:app=omp\\033\\\\'\n"
            "while read -r line; do :; done\n"
        )
        resume.CRUMBS.mkdir(parents=True, exist_ok=True)
        session = ROOT / ".omp/agent/sessions/test session.jsonl"
        session.parent.mkdir(exist_ok=True)
        session.write_text("{}\n")
        prompt = ROOT / "bin/omp-resume-prompt"
        prompt.write_text('#!/bin/sh\nprintf "parked: %s\\n" "$1"\nread -r line\nexec omp --resume "$1"\n')
        prompt.chmod(0o755)
        os.environ["HERDR_APP_HOME"] = str(ROOT)
        address = hc("run", "--bg", "--keep", "--label", "herdr.tab=tbtest", "--label", "herdr.space=sptest",
                     "--cwd", str(ROOT))["address"]
        self.addCleanup(subprocess.run, [HC, "kill", address], capture_output=True, timeout=60)
        root = wait_for(lambda: hc("get", address).get("pid"), "the shell")
        pty = resume.pty_of(root)
        hc("send", address, f"omp '{session}' {pty.removeprefix('pts-')}")

        def ready():
            info = hc("get", address)
            return ((info.get("status") or {}).get("state") == "idle"
                    and (info.get("foreground") or {}).get("name") == "omp" and info)

        info = wait_for(ready, "both the idle report and the foreground process")
        now = time.time()
        # A reboot has just updated status_ms and appended bookkeeping to
        # the file, but the last conversation was well over a day ago.
        restored = {**info, "foreground": {**info["foreground"], "argv": ["omp", "--restore", str(session)]}}
        with session.open("a") as out:
            out.write('{"type":"message","timestamp":"2020-01-01T00:00:00Z","message":{"role":"assistant"}}\n')
            out.write(json.dumps({"type": "custom", "data": "x" * 70000}) + "\n")
        self.assertEqual(resume.idle_session(restored, now - 86400), str(session))
        self.assertIsNone(resume.idle_session(info, now - 86400))
        with session.open("a") as out:
            out.write('{"type":"message","timestamp":"2099-01-01T00:00:00Z","message":{"role":"user"}}\n')
        self.assertIsNone(resume.idle_session(restored, now - 86400))
        for state in ("working", "blocked", "error"):
            busy = {**info, "status": {"state": state, "app": "omp"}}
            self.assertIsNone(resume.idle_session(busy, now + 1))
        self.assertEqual(resume.park_idle(now - 86400), 0)
        self.assertEqual(resume.park_idle(now + 1, dry_run=True), 1)
        self.assertEqual(hc("get", address)["foreground"]["name"], "omp")
        self.assertEqual(resume.park_idle(now + 1), 1)
        self.assertIn(f"parked: {session}", hc("read", address)["text"])
        self.assertEqual(resume.park_idle(now + 1), 0)
        omp.write_text(original)
        hc("keys", address, "enter")
        wait_for(self.called.exists, "Enter to resume OMP")
        self.assertEqual(self.called.read_text().splitlines(), ["--resume", str(session)])

    def test_session_without_messages_has_no_idle_timestamp(self):
        session = ROOT / "no-messages.jsonl"
        header = json.dumps({"type": "session", "version": 3, "id": "no-messages"})
        for contents in ("", header, header + "\n"):
            with self.subTest(contents=contents):
                session.write_text(contents)
                self.assertIsNone(resume.last_message(str(session)))

    def test_unchanged_pty_link_requires_the_same_explicit_session(self):
        resume.CRUMBS.mkdir(parents=True, exist_ok=True)
        session = ROOT / "same.jsonl"
        session.touch()
        link = resume.CRUMBS / "old-pty"
        link.write_text(f"{ROOT}\n{session}\n")
        since = link.stat().st_mtime + 10
        for argv in (["omp"], ["omp", "--resume", "other.jsonl"], ["omp", str(session)]):
            self.assertEqual(resume.crumb_session(link.name, since, argv), (False, None))
        for flag in ("--resume", "--restore"):
            self.assertEqual(resume.crumb_session(link.name, since, ["omp", flag, str(session)]), (True, str(session)))

    def test_recreated_shell_gets_its_session_back(self):
        address, records, session = self.recovered_terminal()

        self.passes(records, until=self.called.exists, count=20)

        self.assertTrue(self.called.exists(), f"omp was never started in the returned shell: {LOG}")
        self.assertEqual(self.called.read_text().split("\n")[:2], ["--resume", str(session)])

    def test_returned_pane_taken_over_by_another_program_receives_nothing(self):
        address, records, _ = self.recovered_terminal()
        # `exec` keeps the shell's pid, so the terminal's root process is now cat.
        subprocess.run([HC, "send", address, "exec cat"], check=True, capture_output=True, timeout=60)
        wait_for(lambda: (hc("get", address).get("foreground") or {}).get("name") == "cat", "cat to replace the shell")

        self.passes(records)

        screen = subprocess.run([HC, "read", address], capture_output=True, text=True, timeout=60).stdout
        self.assertNotIn("--resume", screen)
        self.assertFalse(self.called.exists())


if __name__ == "__main__":
    unittest.main()
