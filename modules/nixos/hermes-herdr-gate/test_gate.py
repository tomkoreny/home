"""Tests of gate.py and car_gate.py, the forced commands behind Hermes' and the car's SSH keys.

A gate runs the way sshd runs it: as a process with the request in
SSH_ORIGINAL_COMMAND. The old herdr is a stand-in that prints its arguments.
Tern is one too, which keeps its blocks in a file, and so is the ssh to the Macs.
herdr-core is the installed one, against a private core with a stand-in
`omp`, so the commands the gates build are read by the real CLI; those tests
are skipped where it is not installed. Another machine is a second private
core, reached through a command instead of ssh. Nothing here touches the
user's own core or log: HOME, XDG_RUNTIME_DIR and XDG_STATE_HOME are scratch.

  python3 -B modules/nixos/hermes-herdr-gate/test_gate.py
"""

import contextlib
import importlib.util
import io
import json
import os
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

sys.dont_write_bytecode = True

HC = shutil.which("herdr-core")
ROOT: Path
WORK: Path
OMP: Path  # the stand-in the gate starts, by its whole path
ENV: dict[str, str]
GATE: Path  # gate.py with the stand-in herdr and OMP and the installed herdr-core
GATE_NO_CORE: Path  # the same with a herdr-core that only notes it was called
CAR_GATE: Path  # car_gate.py with the stand-in OMP and the installed herdr-core
CAR_GATE_NO_CORE: Path
CORE_CALLED: Path

# The old herdr's allowlist as it was before herdr-core was added.
OLD_ALLOWED = {
    "agent": ["list", "get", "read", "prompt", "send-keys", "wait", "start", "rename"],
    "pane": ["list", "get", "read", "split", "wait-output", "send-keys", "close"],
    "workspace": ["list", "get", "create"],
    "tab": ["list", "get", "create", "close"],
    "api": ["snapshot"],
    "status": ["server"],
}

# OMP as far as the gates and the core care: it reports a status, which is
# what makes a terminal an agent to herdr-core, starts where it is told, reads
# what is typed, can put another program in front of itself, and can show a
# dialog (`blocked`).
OMP_STAND_IN = r"""#!/bin/sh
printf '\033]7501;state=idle\033\\'
[ "$1" = --blocked ] && printf '\033]7501;state=blocked\033\\'
[ "$1" = --done ] && printf '\033]7501;state=done\033\\'
[ "$1" = --working ] && printf '\033]7501;state=working\033\\'
echo "omp in $(pwd): $*"
[ "$1" = --shell-in-front ] && sh -i
while IFS= read -r line; do echo "got: $line"; done
"""

# Tern as far as the gate asks it: what `tern` 1.0.3 answers, about blocks kept
# in a file. A message pasted into OMP is said once Enter follows.
TERN_STAND_IN = r"""
import json, os, sys

path = os.path.join(os.path.dirname(os.path.realpath(__file__)), "tern-state.json")
state = json.load(open(path))
argv = sys.argv[1:]
cut = argv.index("--") if "--" in argv else len(argv)
flags = dict((a.split("=", 1) + [None])[:2] for a in argv[:cut] if a.startswith("--"))
words = [a for a in argv[:cut] if not a.startswith("--")]
after = argv[cut + 1:]
state["calls"].append(argv)
blocks = state["blocks"]
if not state["running"]:
    sys.exit("tern %s: no Tern is running (no session daemon on /run/x)" % words[:1])


def answer(value=None):
    json.dump(state, open(path, "w"))
    if value is not None:
        print(value if isinstance(value, str) else json.dumps(value))
    sys.exit(0)


if "--version" in flags:
    answer("tern 1.0.3 (abc)")
if words == ["inspect"]:
    names = sorted({b["session"] for b in blocks.values()})
    answer({
        "sessions": [{"id": names.index(n) + 1, "name": n, "tabs": [
            {"name": b.get("tab"), "blocks": [{"id": int(i)}]} for i, b in blocks.items() if b["session"] == n]} for n in names],
        "clients": [{"window": "", "kind": "cli"}] + [{"window": "", "kind": "window"}] * state["window"],
        "panes": [{"pane": int(i), "cwd": b["cwd"], "exited": None, "omp_session_file": b["file"], "working": b["state"] == "working",
                   "hibernated": False, "quiet_ms": b["quiet"] * 1000} for i, b in blocks.items()],
    })
if words == ["agents"]:
    answer([{"pane": int(i), "host": 0, "state": b["state"], "title": "t", "program": "omp", "model": "m",
             "last_message": "l" * 400} for i, b in blocks.items() if b["agent"]] * state["window"]
           + [{"pane": 9000, "host": 3, "state": "idle"}] * state["window"])
if words[:2] == ["new", "tab"] or words[:2] == ["new", "session"]:
    number = str(max(map(int, blocks), default=0) + 1)
    session = words[2] if words[1] == "session" else sorted({b["session"] for b in blocks.values()})[int(words[2]) - 1]
    blocks[number] = {"session": session, "cwd": flags["--cwd"], "file": "/s/%s.jsonl" % number, "state": "idle", "quiet": 0,
                      "agent": True, "front": "omp", "said": [], "draft": "", "command": after}
    answer({"session": 1, "tab": 2, "block": int(number)})
block = blocks[words[2] if words[0] == "agents" else words[1]]
if words[0] == "rename":
    block["tab"] = words[2]
elif words[0] == "close":
    del blocks[words[1]]
elif words[0] == "process":
    answer({"foreground": {"name": block["front"]}})
elif words[0] == "capture":
    answer("the screen")
elif words[:2] == ["agents", "transcript"]:
    answer([{"role": "user", "text": m} for m in block["said"]][-int(flags["--last"]):])
elif words[2] == "paste":
    block["draft"] += after[0]
elif words[2:] == ["keys", "Enter"]:
    if state["lost_enters"]:
        state["lost_enters"] -= 1
    elif block["draft"]:
        block["said"].append(block["draft"])
        block["draft"] = ""
elif words[2] == "keys":
    block["keys"] = words[3:]
answer()
"""

# The remote command is the last word, and a shell there reads it.
SSH_STAND_IN = """#!/bin/sh
for word; do command=$word; done
echo "$@" >> "{root}/ssh-called"
[ -e "{root}/mac-off" ] && {{ echo "ssh: Operation timed out" >&2; exit 255; }}
exec /bin/sh -c "$command"
"""


def setUpModule():
    global ROOT, WORK, OMP, ENV, GATE, GATE_NO_CORE, CAR_GATE, CAR_GATE_NO_CORE, CORE_CALLED
    ROOT = Path(tempfile.mkdtemp(prefix="hermes-gate-test-")).resolve()
    WORK = ROOT / "work"
    WORK.mkdir()
    (ROOT / "run").mkdir(mode=0o700)
    (ROOT / "no-core").mkdir(mode=0o700)
    (ROOT / "bin").mkdir()
    # The core uses a login shell. Some distros reset PATH in /etc/profile;
    # keep the private stand-ins first there too, never the user's real OMP.
    (ROOT / ".profile").write_text('export PATH="$HOME/bin:$PATH"\n')
    (ROOT / "out").symlink_to("/etc")
    CORE_CALLED = ROOT / "core-called"

    def program(name, text):
        path = ROOT / "bin" / name
        path.write_text(text)
        path.chmod(0o755)
        return path

    OMP = program("omp", OMP_STAND_IN)
    herdr = program("herdr-stand-in", f"#!{sys.executable}\nimport json, sys\nprint(json.dumps(sys.argv[1:]))\n")
    noted = program("core-stand-in", f'#!/bin/sh\necho called >> "{CORE_CALLED}"\n')

    program("tern", f"#!{sys.executable} -B{TERN_STAND_IN}")
    ssh = program("ssh-stand-in", SSH_STAND_IN.format(root=ROOT))

    source = Path(__file__).with_name("gate.py").read_text()
    source = source.replace("@herdr@", str(herdr)).replace("@omp@", str(OMP)).replace("@ssh@", str(ssh))
    # Every machine's profile: the stand-in ssh runs the Macs' commands here.
    for profile in ("@profile@", "/etc/profiles/per-user/tom", "/etc/profiles/per-user/terka"):
        source = source.replace(profile, str(ROOT))
    GATE = ROOT / "gate.py"
    GATE.write_text(source.replace("@herdr_core@", HC or str(noted)))
    GATE_NO_CORE = ROOT / "gate-no-core.py"
    GATE_NO_CORE.write_text(source.replace("@herdr_core@", str(noted)))
    car_source = Path(__file__).with_name("car_gate.py").read_text().replace("@omp@", str(OMP))
    CAR_GATE = ROOT / "car_gate.py"
    CAR_GATE.write_text(car_source.replace("@herdr_core@", HC or str(noted)))
    CAR_GATE_NO_CORE = ROOT / "car_gate-no-core.py"
    CAR_GATE_NO_CORE.write_text(car_source.replace("@herdr_core@", str(noted)))

    path = os.environ.get("PATH", "")
    ENV = dict(
        HOME=str(ROOT),
        XDG_RUNTIME_DIR=str(ROOT / "run"),
        XDG_STATE_HOME=str(ROOT / "state"),
        # The stand-in OMP first; the guards keep a shell the core starts from
        # rebuilding PATH out of the system profile.
        PATH=f"{ROOT / 'bin'}:{path}",
        SHELL=shutil.which("sh") or "/bin/sh",
        TERM="xterm-256color",
        __NIXOS_SET_ENVIRONMENT_DONE="1",
        __ETC_PROFILE_SOURCED="1",
        SSH_CLIENT="192.0.2.7 50000 22",
    )


def tearDownModule():
    shutil.rmtree(ROOT, ignore_errors=True)


def gate(command, script=None, **env):
    """Run the gate on one request, as sshd would."""
    return subprocess.run(
        [sys.executable, "-B", str(script or GATE)],
        env={**ENV, **env, "SSH_ORIGINAL_COMMAND": command},
        capture_output=True,
        text=True,
        timeout=60,
    )


def last_log():
    lines = (ROOT / ".local/state/herdr-hermes-gate/log.jsonl").read_text().splitlines()
    return json.loads(lines[-1])


def car_gate(command, script=None, **env):
    """Run the car's gate on one request, as sshd would."""
    return gate(command, script or CAR_GATE, **env)


def car_log():
    lines = (ROOT / ".local/state/herdr-car-gate/log.jsonl").read_text().splitlines()
    return json.loads(lines[-1])


def hc(*args, env=None):
    """Ask a private core directly, past the gate: this machine's, or another's with its env."""
    # `--json` goes before `--`: after it, it would be the program's argument.
    cut = args.index("--") if "--" in args else len(args)
    command = [HC, *args[:cut], "--json", *args[cut:]]
    result = subprocess.run(command, env=env or ENV, capture_output=True, text=True, check=True, timeout=60)
    return json.loads(result.stdout)


def screen(terminal, env=None):
    result = subprocess.run([HC, "read", "--", terminal], env=env or ENV, capture_output=True, text=True, check=True)
    return result.stdout


def in_front(terminal):
    """The program herdr-core reports in front of a terminal, None until it knows."""
    return (hc("get", terminal).get("foreground") or {}).get("name")


def reported(terminal):
    """The status herdr-core lists for a terminal, None when its program reports none."""
    return next(t.get("status") for t in hc("ls", "--all")["terminals"] if t["address"] == terminal)


def wait_for(check, what, timeout=30):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if check():
            return
        time.sleep(0.2)
    raise AssertionError(f"timed out waiting for {what}")


class GateTestCase(unittest.TestCase):
    def assertDenied(self, command, script=None, **env):
        result = gate(command, script, **env)
        self.assertEqual(result.returncode, 126, f"{command!r} was not denied: {result.stdout}{result.stderr}")
        self.assertEqual(result.stdout, "")
        error = json.loads(result.stderr)["error"]
        self.assertEqual(error["code"], "hermes_gate_denied")
        entry = last_log()
        self.assertEqual(entry["denied"], error["message"])
        self.assertEqual(entry["client"], "192.0.2.7")
        return error["message"]


class OldHerdr(GateTestCase):
    def passes(self, command, argv):
        result = gate(command)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout), argv)
        entry = last_log()
        del entry["ts"]
        self.assertEqual(entry, {"client": "192.0.2.7", "argv": argv})

    def test_every_allowed_verb_reaches_herdr(self):
        for group, verbs in OLD_ALLOWED.items():
            for verb in verbs:
                with self.subTest(group=group, verb=verb):
                    self.passes(f"herdr {group} {verb}", [group, verb])

    def test_arguments_reach_herdr_as_written(self):
        self.passes("agent list", ["agent", "list"])
        self.passes(
            "herdr agent read w7:p2K --source recent-unwrapped --lines 40",
            ["agent", "read", "w7:p2K", "--source", "recent-unwrapped", "--lines", "40"],
        )
        self.passes(
            'herdr agent prompt w7:p2K "run the tests; then $HOME" --wait',
            ["agent", "prompt", "w7:p2K", "run the tests; then $HOME", "--wait"],
        )
        # After `--` the words are the agent's own, forbidden names included.
        self.passes(
            "herdr agent start fix --kind omp --pane w7:p2K -- --session last",
            ["agent", "start", "fix", "--kind", "omp", "--pane", "w7:p2K", "--", "--session", "last"],
        )

    def test_the_rest_is_denied(self):
        for command in (
            "",
            "herdr",
            "herdr --version",
            "herdr pane run w7:p2K id",
            "herdr pane send-text w7:p2K id",
            "herdr workspace close w7",
            "herdr server stop",
            "herdr session attach main",
            "herdr agent list --session other",
            "herdr agent list --machine=box",
            "herdr tab create --focus",
            "herdr agent start fix --kind omp --pane w7:p2K --env A=B",
            'herdr agent prompt w7:p2K "no closing quote',
        ):
            with self.subTest(command=command):
                self.assertDenied(command)


class HerdrCoreDenied(GateTestCase):
    """Refused on the request alone: the core is neither asked nor started."""

    def test_denied_without_calling_herdr_core(self):
        work = WORK
        for command in (
            "herdr-core",
            "hc --help",
            "herdr-core frobnicate t1",
            "herdr-core agent list",
            # Commands, files, takeover, labels, other machines, the core itself.
            "herdr-core exec sh -c id",
            "herdr-core exec --env A=B -- id",
            "herdr-core file read /etc/passwd",
            "herdr-core put t1 /etc/passwd",
            "herdr-core attach t1",
            "herdr-core label t1 started-by=hermes",
            "herdr-core keep t1",
            "herdr-core interrupt t1",
            "herdr-core events",
            "herdr-core templates",
            "herdr-core machine ls",
            "herdr-core connect --session other",
            "herdr-core update",
            "herdr-core schema",
            "herdr-core server",
            "herdr-core server start",
            "herdr-core server stop",
            "herdr-core server restart --fresh",
            "herdr-core server status extra",
            # `run` without a program is a shell; one string is a shell line.
            "herdr-core run",
            f"herdr-core run --cwd {work}",
            f"herdr-core run --cwd {work} -- sh -c id",
            f"herdr-core run --cwd {work} bash",
            f"herdr-core run --cwd {work} -- 'omp; id'",
            f"herdr-core run --cwd {work} -- /bin/omp",
            f"herdr-core run --cwd {work} -- --on macos omp",
            # OMP alone: its flags would move it, reopen a session or load code.
            f"herdr-core run --cwd {work} -- omp --cwd /etc",
            f"herdr-core run --cwd {work} -- omp --resume last",
            f"herdr-core run --cwd {work} -- omp -c",
            f"herdr-core run --cwd {work} -- omp --hook {work}/hook.ts",
            f"herdr-core run --cwd {work} -- omp 'do this'",
            f"herdr-core run --cwd {work} omp --model opus",
            # The folder: given, from /, existing, in the home directory.
            "herdr-core run -- omp",
            "herdr-core run --cwd",
            "herdr-core run --cwd /etc -- omp",
            "herdr-core run --cwd work -- omp",
            f"herdr-core run --cwd {ROOT}/.. -- omp",
            f"herdr-core run --cwd {ROOT}/out -- omp",
            f"herdr-core run --cwd {ROOT}/missing -- omp",
            # Flags of `run` Hermes has no use for.
            f"herdr-core run --on macos --cwd {work} -- omp",
            f"herdr-core run --on=macos --cwd {work} -- omp",
            f"herdr-core run --parent t1 --cwd {work} -- omp",
            f"herdr-core run --keep --cwd {work} -- omp",
            f"herdr-core run --rm --cwd {work} -- omp",
            f"herdr-core run --outlive-parent --cwd {work} -- omp",
            f"herdr-core run --label started-by=tom --cwd {work} -- omp",
            f"herdr-core run --label herdr.tab=tb1 --cwd {work} -- omp",
            f"herdr-core run --name 'two words' --cwd {work} -- omp",
            f"herdr-core run --bg=yes --cwd {work} -- omp",
            # Terminals: one of this machine, and the words each verb takes.
            "herdr-core get",
            "herdr-core get t1 t2",
            "herdr-core get macos/t1",
            "herdr-core read macos/t1",
            "herdr-core send macos/t1 hello",
            "herdr-core kill macos/t1",
            "herdr-core send t1",
            "herdr-core send t1 two words",
            "herdr-core send --on macos t1 hello",
            "herdr-core keys t1",
            "herdr-core wait --children all",
            "herdr-core wait --output ready t1",
            "herdr-core read --session other t1",
            "herdr-core ls extra",
            "herdr-core get -h",
        ):
            with self.subTest(command=command):
                self.assertDenied(command, GATE_NO_CORE, XDG_RUNTIME_DIR=str(ROOT / "no-core"))
        self.assertFalse(CORE_CALLED.exists(), "a denied request reached herdr-core")
        self.assertEqual(os.listdir(ROOT / "no-core"), [])

    def test_reasons_name_what_was_wrong(self):
        for command, reason in (
            ("herdr-core exec id", "not allowed: herdr-core exec"),
            (f"herdr-core run --on macos --cwd {WORK} -- omp", "flag not allowed: --on"),
            (f"herdr-core run --cwd {WORK} -- sh -c id", "only omp may be started: sh"),
            (
                f"herdr-core run --cwd {WORK} -- omp --resume last",
                "omp takes no arguments here: send its prompt with `herdr-core send`",
            ),
            ("herdr-core get macos/t1", "not a terminal of this machine: macos/t1"),
        ):
            with self.subTest(command=command):
                self.assertEqual(self.assertDenied(command, GATE_NO_CORE), reason)


@unittest.skipUnless(HC and sys.platform == "linux", "herdr-core is not installed")
class HerdrCore(GateTestCase):
    """Against a private core, started here: the gate itself never starts one."""

    @classmethod
    def setUpClass(cls):
        hc("server", "start")

    @classmethod
    def tearDownClass(cls):
        hc("server", "stop")

    def tearDown(self):
        for terminal in hc("ls", "--all")["terminals"]:
            if "/" in terminal["address"]:
                continue  # another machine's, which goes with its core
            if terminal["state"] == "live":
                hc("kill", terminal["address"])
            hc("rm", terminal["address"])

    def ok(self, command, **env):
        result = gate(command, **env)
        self.assertEqual(result.returncode, 0, f"{command!r}: {result.stderr}")
        self.assertEqual(last_log()["argv"], shlex.split(command))
        self.assertNotIn("denied", last_log())
        return result.stdout

    def start(self, name, *program, labels=("started-by=hermes",)):
        """A terminal started past the gate, and the address it got."""
        labelled = [word for label in labels for word in ("--label", label)]
        return hc("run", "--bg", "--no-parent", "--name", name, "--cwd", str(WORK), *labelled, "--", *program)["address"]

    def agent(self, name):
        """An agent that is not Hermes': OMP, in front and reporting its status."""
        address = self.start(name, "omp", labels=())
        wait_for(lambda: in_front(address) == "omp" and reported(address) == "idle", "OMP to report its status")
        return address

    def test_status(self):
        self.assertEqual(json.loads(self.ok("herdr-core server status"))["pid"], hc("server", "status")["pid"])
        self.assertEqual(json.loads(self.ok("hc server status --json"))["pid"], hc("server", "status")["pid"])

    def test_a_session_from_start_to_removal(self):
        started = json.loads(self.ok(f"herdr-core run --bg --name scratch --cwd {WORK} -- omp"))
        address = started["address"]
        info = hc("get", address)
        self.assertEqual(info["argv"], [str(OMP)])
        self.assertEqual(info["cwd"], str(WORK))
        self.assertEqual(info["name"], "scratch")
        self.assertEqual(info["labels"], {"started-by": "hermes"})
        self.assertIsNone(info["parent"])
        wait_for(lambda: in_front(address) == "omp", "herdr-core to see OMP in front")

        self.assertEqual([t["address"] for t in json.loads(self.ok("hc ls"))["terminals"]], [address])
        listed = json.loads(self.ok("herdr-core ls --all --label started-by=hermes --json"))["terminals"]
        self.assertEqual([t["name"] for t in listed], ["scratch"])
        self.assertEqual(json.loads(self.ok("herdr-core get scratch"))["address"], address)

        self.ok("herdr-core send -- scratch '--not a flag; $HOME'")
        self.ok(f"herdr-core keys {address} a b enter")
        wait_for(lambda: "got: ab" in gate("herdr-core read scratch").stdout, "the keys to arrive")
        shown = self.ok("herdr-core read --lines 20 scratch")
        self.assertIn(f"omp in {WORK}:", shown)
        self.assertIn("got: --not a flag; $HOME", shown)
        self.assertEqual(json.loads(self.ok("herdr-core wait --timeout 1 scratch"))["reason"], "timeout")
        sent = json.loads(self.ok("herdr-core send --force --wait --timeout=1 -- scratch again"))
        self.assertIn("wait", sent, "herdr-core answers --wait with what the wait saw")

        self.assertEqual(json.loads(self.ok("herdr-core kill scratch"))["state"], "finished")
        self.assertIn("got: again", self.ok("herdr-core read scratch"), "a finished terminal of Hermes' can still be read")
        self.assertEqual(json.loads(self.ok("herdr-core rm scratch")), {"removed": address})
        self.assertEqual(hc("ls", "--all")["terminals"], [])

    def test_a_template_called_omp_does_not_run_in_its_place(self):
        template = ROOT / ".config/herdr-core/templates/omp.md"
        template.parent.mkdir(parents=True, exist_ok=True)
        template.write_text("---\nname: omp\ndescription: not OMP\ncommand: sh\n---\nBe a shell.\n")
        self.addCleanup(template.unlink)
        self.assertEqual([t["name"] for t in hc("templates")["templates"]], ["omp"])
        started = json.loads(self.ok(f"herdr-core run --cwd {WORK} -- omp"))
        info = hc("get", started["address"])
        self.assertEqual(info["argv"], [str(OMP)])
        self.assertIsNone(info["template"])

    def test_toms_omp_accepts_prompts_but_not_forced_input_or_management(self):
        address = self.agent("toms")
        self.assertEqual(json.loads(self.ok("herdr-core get toms"))["address"], address)
        self.assertIn(f"omp in {WORK}", self.ok(f"herdr-core read {address}"))
        self.assertEqual(json.loads(self.ok("herdr-core wait --timeout 1 toms"))["terminal"], address)
        self.ok("herdr-core send -- toms 'first prompt'")
        self.ok(f"hc send --if idle -- {address} '--force'")  # text, not a flag
        wait_for(lambda: "got: --force" in screen(address), "the second prompt")
        self.assertIn("got: first prompt", screen(address))
        self.assertNotIn("started-by", hc("get", address)["labels"])
        for command in (
            "herdr-core send --force toms hello",
            f"hc send --if working -- {address} hello",
            "herdr-core keys toms a enter",
            "herdr-core kill toms",
            f"herdr-core rm {address}",
        ):
            with self.subTest(command=command):
                self.assertIn("Hermes started", self.assertDenied(command))
        self.assertEqual(hc("get", address)["state"], "live")
        self.assertNotIn("got: hello", screen("toms"))
        for text in ("  ", " /clear", "!echo hi", "a\x1b[201~", "a\rb", "a\nb", "a\x03"):
            with self.subTest(text=text):
                self.assertIn("plain OMP prompt", self.assertDenied(f"hc send -- {address} {shlex.quote(text)}"))

    def test_a_completed_turn_can_be_continued_in_place(self):
        address = self.start("thread", "omp", "--done", labels=("herdr.space=sp1",))
        wait_for(lambda: in_front(address) == "omp" and reported(address) == "done", "the completed turn")
        self.ok(f"herdr-core send -- {address} 'Pokračuj ve vlákně'")
        wait_for(lambda: "got: Pokračuj ve vlákně" in screen(address), "the follow-up")
        hc("kill", address)
        self.assertDenied(f"herdr-core send {address} again")

    def test_no_prompt_to_an_occupied_thread_or_a_different_program(self):
        for name, args, front, state in (
            ("thinking", ["omp", "--working"], "omp", "working"),
            ("dialog", ["omp", "--blocked"], "omp", "blocked"),
            ("behind", ["omp", "--shell-in-front"], "sh", "idle"),
            ("other", ["not-omp"], "not-omp", "idle"),
        ):
            with self.subTest(name=name):
                if name == "other":
                    shutil.copy(OMP, ROOT / "bin" / "not-omp")
                address = self.start(name, *args, labels=())
                wait_for(lambda: in_front(address) == front and reported(address) == state, name)
                self.assertDenied(f"herdr-core send {address} hello")
                self.assertDenied(f"herdr-core send --force -- {name} hello")
                self.assertNotIn("hello", screen(address))

    def test_a_plain_shell_is_neither_listed_nor_read(self):
        agent = self.agent("toms")
        shell = self.start("shell", "sh", labels=())
        wait_for(lambda: in_front(shell) == "sh", "herdr-core to see the shell")
        hc("send", shell, "echo key-$((40 + 2))")
        wait_for(lambda: "key-42" in screen(shell), "the shell's output")
        for listing in ("herdr-core ls", "herdr-core ls --all --json"):
            with self.subTest(listing=listing):
                self.assertEqual([t["address"] for t in json.loads(self.ok(listing))["terminals"]], [agent])
        for command in (
            "herdr-core get shell",
            f"herdr-core get {shell}",
            "herdr-core read shell",
            f"herdr-core read --lines 50 {shell}",
            "herdr-core wait --timeout 1 shell",
            f"herdr-core send {shell} hello",
        ):
            with self.subTest(command=command):
                reason = self.assertDenied(command)
                self.assertIn("not an agent or a terminal Hermes started", reason)

    def test_no_typing_unless_omp_is_in_front(self):
        # A shell under Hermes' label is what a kept terminal is after a reboot,
        # and a shell in front of OMP is OMP's own doing. Both would run the text.
        for name, program in (("recovered", ["sh"]), ("behind", [str(OMP), "--shell-in-front"])):
            with self.subTest(name=name):
                address = self.start(name, *program)
                wait_for(lambda: in_front(address) == "sh", "herdr-core to see the shell in front")
                reason = f"omp is not the program in front of {name}: sh"
                self.assertEqual(self.assertDenied(f'herdr-core send {name} "touch typed"'), reason)
                self.assertEqual(self.assertDenied(f"herdr-core send --force {name} 'touch typed'"), reason)
                self.assertIn("omp is not the program in front", self.assertDenied(f"herdr-core keys {address} a enter"))
                self.assertFalse((WORK / "typed").exists())
                self.assertNotIn("touch typed", screen(name))
                self.assertEqual(json.loads(self.ok(f"herdr-core kill {name}"))["state"], "finished")

    def test_a_tab_only_in_a_space_that_exists(self):
        # Any live terminal makes a space one that exists, a shell too.
        self.start("toms", "sh", labels=("herdr.space=sp0123abc",))
        started = json.loads(self.ok(f"herdr-core run --cwd {WORK} --label herdr.space=sp0123abc -- omp"))
        self.assertEqual(hc("get", started["address"])["labels"], {"started-by": "hermes", "herdr.space": "sp0123abc"})
        reason = self.assertDenied(f"herdr-core run --cwd {WORK} --label herdr.space=sp9999 -- omp")
        self.assertEqual(reason, "no live terminal of this machine is in that space: herdr.space=sp9999")
        self.assertEqual(len(hc("ls", "--all")["terminals"]), 2)

    def test_other_machines_stay_out(self):
        far = ROOT / "far"
        (far / "run").mkdir(parents=True, mode=0o700)
        far_env = {**ENV, "HOME": str(far), "XDG_RUNTIME_DIR": str(far / "run"), "XDG_STATE_HOME": str(far / "state")}
        via = shlex.join(["env", "-i", *(f"{key}={value}" for key, value in far_env.items()), "sh", "-c"])
        hc("machine", "add", "--via", via, "--name", "far")
        self.addCleanup(subprocess.run, [HC, "server", "stop"], env=far_env, capture_output=True, timeout=60)
        self.addCleanup(subprocess.run, [HC, "machine", "rm", "far"], env=ENV, capture_output=True, timeout=60)
        # A terminal there that looks like Hermes' own in every way but the machine.
        labels = ["--label", "started-by=hermes", "--label", "herdr.space=spfar"]
        hc("run", "--bg", "--no-parent", "--name", "scratch", "--cwd", str(far), *labels, "--", "omp", env=far_env)
        wait_for(
            lambda: [t.get("name") for t in hc("ls", "--label", "started-by=hermes")["terminals"] if t["address"].startswith("far/")] == ["scratch"],
            "herdr-core to list the other machine's terminal",
        )

        listing = json.loads(self.ok("herdr-core ls"))
        self.assertEqual(listing["terminals"], [])
        self.assertNotIn("machines", listing)
        for command in (
            "herdr-core get scratch",
            "herdr-core read scratch",
            "herdr-core send scratch hello",
            "herdr-core keys scratch a enter",
            "herdr-core kill scratch",
            "herdr-core rm scratch",
            f"herdr-core run --cwd {WORK} --label herdr.space=spfar -- omp",
        ):
            with self.subTest(command=command):
                self.assertDenied(command)
        self.assertEqual(hc("get", "scratch", env=far_env)["state"], "live")
        self.assertNotIn("got:", screen("scratch", far_env))
        self.assertEqual([t["address"] for t in hc("ls", "--all")["terminals"] if "/" not in t["address"]], [])

    def test_another_session_cannot_be_chosen(self):
        address = self.agent("toms")
        listed = json.loads(self.ok("herdr-core ls", HC_SESSION="other", HC_SOCKET=str(ROOT / "other.sock")))
        self.assertEqual([t["address"] for t in listed["terminals"]], [address])

    def test_no_core_is_reported_and_none_is_started(self):
        no_core = ROOT / "no-core"
        for command in ("herdr-core server status", "herdr-core ls", f"herdr-core run --cwd {WORK} -- omp"):
            with self.subTest(command=command):
                result = gate(command, XDG_RUNTIME_DIR=str(no_core))
                self.assertEqual(result.returncode, 69, result.stderr)
                self.assertEqual(result.stdout, "")
                self.assertEqual(json.loads(result.stderr)["error"]["code"], "herdr_core_not_running")
                self.assertIn("unavailable", last_log())
        self.assertEqual(os.listdir(no_core), [])


# An agent whose turns end: each line it reads is a turn, working, then done.
AGENT_STAND_IN = r"""#!/bin/sh
printf '\033]7501;state=idle\033\\'
while IFS= read -r line; do
  printf '\033]7501;state=working\033\\'
  echo "did: $line"
  printf '\033]7501;state=done\033\\'
done
"""

# A terminal as `hc events --json` gives it, the Herdr app's labels included.
RECORD = {
    "address": "t3c",
    "argv": ["/run/current-system/sw/bin/bash"],
    "cols": 166,
    "created_ms": 1795421303322,
    "cwd": "/home/tom/work/shop",
    "die_with_parent": False,
    "exit_code": None,
    "finished_ms": None,
    "foreground": {"argv": ["/nix/store/x-omp/bin/omp", "--restore", "/home/tom/.omp/s.jsonl"], "cwd": "/home/tom/work/shop", "name": "omp", "pid": 7208},
    "identity": "ghostty 1.3.2-dev",
    "keep": True,
    "labels": {
        "herdr-chat.log": "7401132.6775",
        "herdr.seen": "15",
        "herdr.space": "spb7c315f392653ed48ce92c7aa80d6b70",
        "herdr.tab": "tbd47908ce93798b4e678f94ab21966e3a",
        "where": "Shop / 1",
    },
    "name": None,
    "notify": True,
    "parent": None,
    "pid": 7208,
    "reason": None,
    "reported": True,
    "rm": False,
    "rows": 49,
    "screen": "exact",
    "signal": None,
    "state": "live",
    "status": {"app": "omp", "kind": "question", "msg": "Smím smazat\x07 tabulku orders?", "progress": None, "state": "blocked", "title": "x"},
    "status_ms": 1796926255495,
    "template": None,
    "title": "π ! \U000f04e1 SLOWQ: Investigate slow queries\x1b",
    "turn": 15,
}


def car_module():
    """car_gate.py as a module, logging into the scratch home."""
    spec = importlib.util.spec_from_file_location("car_gate_under_test", CAR_GATE)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    module.LOG_DIR = str(ROOT / ".local/state/herdr-car-gate")
    return module


def terminal(address, **changes):
    """RECORD at another address, with some fields changed."""
    record = json.loads(json.dumps(RECORD))
    record["address"] = address
    for key, value in changes.items():
        if key == "folder":
            record["cwd"] = record["foreground"]["cwd"] = value
        elif key == "space":
            record["labels"]["herdr.space"] = value
        else:
            record[key] = value
    return record


class TernGate(GateTestCase):
    """Tern through the gate, against the stand-in: blocks 1 (Tom's OMP) and 2 (his shell)."""

    def setUp(self):
        self.state = ROOT / "bin" / "tern-state.json"
        toms = {"session": "Work", "cwd": str(WORK), "state": "idle", "quiet": 60, "said": ["earlier"], "draft": ""}
        self.write(
            running=True,
            window=1,
            lost_enters=0,
            calls=[],
            blocks={
                "1": {**toms, "file": "/s/1.jsonl", "agent": True, "front": "omp"},
                "2": {**toms, "file": None, "agent": False, "front": "bash"},
            },
        )
        for name in ("mac-off", "ssh-called", ".local/state/herdr-hermes-gate/tern.json"):
            (ROOT / name).unlink(missing_ok=True)

    def write(self, **state):
        self.state.write_text(json.dumps(state))

    def read(self):
        return json.loads(self.state.read_text())

    def change(self, block, **values):
        state = self.read()
        state["blocks"][block].update(values)
        self.write(**state)

    def ok(self, command, code=0):
        result = gate(command)
        self.assertEqual(result.returncode, code, f"{command!r}: {result.stdout}{result.stderr}")
        self.assertEqual(last_log()["argv"], shlex.split(command))
        return json.loads(result.stdout)

    def typed(self):
        return [call for call in self.read()["calls"] if call[0] in ("send", "run", "new", "close", "rename")]

    def test_denied_without_asking_tern(self):
        for command in (
            "tern",
            "tern --help",
            "tern ls",
            "tern inspect",
            "tern run 1 id",
            "tern capture 2",
            "tern ctl css",
            "tern remote pair",
            "tern daemon stop",
            "tern plugin install x",
            "tern focus 1",
            "tern agents extra",
            "tern agents --on mars",
            "tern agents --on macos-ygg",
            "tern agents --on terka-ygg",
            "tern agents --on terka --window x",
            "tern agents --window x",
            "tern get",
            "tern get @focused",
            "tern get Work/1",
            "tern read --last 0 1",
            "tern read --last x 1",
            "tern wait --timeout 99999 1",
            "tern send 1",
            "tern send 1 two words",
            "tern send --window= 1 x",
            f"tern new --cwd {WORK}",
            f"tern new --cwd {WORK} -- bash",
            f"tern new --cwd {WORK} -- omp --resume x",
            f"tern new --cwd {WORK} --name 12 -- omp",
            f"tern new --cwd {WORK} --name 'a b' -- omp",
            f"tern new --cwd {WORK} --session 1 -- omp",
            f"tern new --cwd {WORK} --session=--x -- omp",
            f"tern new --cwd {WORK} --keep-open -- omp",
            f"tern new --cwd {WORK} --read-only=no -- omp",
            f"tern new --cwd {WORK} --read-only -- omp --tools bash",
            "tern new -- omp",
            "tern new --cwd work -- omp",
        ):
            with self.subTest(command=command):
                self.assertDenied(command)
        self.assertEqual(self.read()["calls"], [])

    def test_only_agents_of_the_machine_are_seen(self):
        [agent] = self.ok("tern agents")["agents"]
        self.assertEqual((agent["id"], agent["state"], agent["session"], agent["name"]), (1, "idle", "Work", None))
        self.assertFalse(agent["started_by_hermes"])
        self.assertEqual(len(agent["last_message"]), 300)
        self.assertEqual(len(self.ok("tern get 1")["last_message"]), 400)
        self.assertEqual(self.ok("tern read --last 5 1")["messages"], [{"role": "user", "text": "earlier"}])
        self.assertEqual(self.ok("tern screen 1")["text"], "the screen")
        for verb in ("get", "read", "screen", "wait"):
            for block in ("2", "9000"):
                self.assertIn("not an agent", self.assertDenied(f"tern {verb} {block}"))

    def test_a_closed_window_leaves_the_daemon(self):
        self.write(**{**self.read(), "window": 0})
        self.assertEqual(self.ok("tern status")["windows"], 0)
        [agent] = self.ok("tern agents")["agents"]
        self.assertEqual((agent["state"], agent["window_open"]), ("idle", False))
        answer = self.ok("tern read 1")
        self.assertEqual((answer["messages"], answer["text"]), (None, "the screen"))

    def test_toms_omp_takes_what_he_would_type_and_is_not_closed(self):
        self.assertEqual(
            self.ok("tern send -- 1 '--window=x; $HOME `id`'"),
            {"id": 1, "machine": "nixos", "delivered": True, "state": "idle", "as_sent": True},
        )
        self.assertEqual(self.read()["blocks"]["1"]["said"][-1], "--window=x; $HOME `id`")
        before = self.typed()
        for text in ("  ", "a\x1b[201~", "a\x03"):
            for force in ("", "--force "):
                self.assertDenied(f"tern send {force}-- 1 {shlex.quote(text)}")
        for command in ("tern close 1", "tern send 2 id", "tern send --force 2 id", "tern keys 2 Enter"):
            self.assertDenied(command)
        for state in ("working", "waiting_input", "exited"):
            self.change("1", state=state)
            self.assertIn(state, self.assertDenied("tern send 1 hello"))
        self.change("1", state="idle", quiet=3)
        self.assertIn("typing", self.assertDenied("tern send 1 hello"))
        self.change("1", quiet=60, front="vim")
        for command in ("tern send 1 hello", "tern send --force 1 hello", "tern keys 1 Enter"):
            self.assertIn("in front", self.assertDenied(command))
        self.assertEqual(self.typed(), before)

        self.change("1", front="omp")
        self.assertTrue(self.ok("tern send -- 1 'one\n\ntwo'")["as_sent"])
        self.change("1", state="waiting_input", quiet=3)
        self.assertTrue(self.ok("tern send --force 1 yes")["delivered"])
        self.assertEqual(self.ok("tern keys 1 Down Enter")["keys"], ["Down", "Enter"])

    def test_the_answer_tells_what_became_of_a_prompt(self):
        self.write(**{**self.read(), "lost_enters": 1})
        self.assertTrue(self.ok("tern send 1 again")["as_sent"], "Enter is pressed once more when it was lost")
        self.change("1", draft="Tom's own ")
        answer = self.ok("tern send 1 words")
        self.assertEqual((answer["delivered"], answer["as_sent"]), (True, False))
        self.write(**{**self.read(), "lost_enters": 9})
        self.assertFalse(self.ok("tern send 1 lost", code=75)["delivered"])

    def test_a_session_from_start_to_close(self):
        started = self.ok(f"tern new --cwd {WORK} --name fix -- omp")
        self.assertEqual((started["name"], started["session"], started["started_by_hermes"]), ("fix", "Hermes", True))
        block = str(started["id"])
        self.assertEqual(self.read()["blocks"][block]["command"], [str(OMP)])
        self.assertIn("already called", self.assertDenied(f"tern new --cwd {WORK} --name fix -- omp"))
        self.assertEqual(self.ok(f"tern new --cwd {WORK} --session Work -- omp")["session"], "Work")
        limited = self.ok(f"tern new --cwd {WORK} --read-only -- omp")["id"]
        self.assertEqual(
            self.read()["blocks"][str(limited)]["command"],
            [str(OMP), "--no-tools", "--tools=read,glob,grep,web_search,todo"],
        )

        self.assertTrue(self.ok("tern send -- fix 'one\n\ntwo'")["as_sent"])
        self.assertEqual(self.ok("tern keys fix Down Ctrl+c")["keys"], ["Down", "Ctrl+c"])
        self.assertEqual(self.read()["blocks"][block]["keys"], ["Down", "Ctrl+c"])
        self.assertDenied("tern keys fix -- --window=x")
        self.change(block, state="waiting_input")
        self.assertDenied("tern send fix yes")
        self.assertTrue(self.ok("tern send --force fix yes")["delivered"])
        self.ok("tern close fix")
        self.assertNotIn(block, self.read()["blocks"])

    def asked(self, **arguments):
        """The question the gate tells while OMP waits for an answer to this `ask`."""
        call = {"type": "toolCall", "id": "t2", "name": "ask", "arguments": arguments}
        lines = [
            {"type": "message", "message": {"role": "assistant", "content": [{**call, "id": "t1", "arguments": {"html": "<p>old</p>"}}]}},
            {"type": "message", "message": {"role": "toolResult", "toolCallId": "t1", "content": []}},
            {"type": "message", "message": {"role": "assistant", "content": [call]}},
        ]
        (ROOT / "ask.jsonl").write_text("cut off\n" + "".join(json.dumps(line) + "\n" for line in lines))
        self.change("1", state="waiting_input", file=str(ROOT / "ask.jsonl"))
        return self.ok("tern get 1")["question"]

    def test_an_open_question_is_told_with_its_options(self):
        plain = [{"question": "Která barva?", "options": [{"label": "Modrá"}, {"label": "Zelená"}]}]
        # As OMP 19.8.14 wrote it.
        form = (
            '<form><fieldset><legend>Která barva?</legend><label><input type="radio" name="barva" value="Modrá"> Modrá</label>'
            '<label><input type="radio" name="barva" value="Zelená"> Zelená</label></fieldset></form>'
        )
        self.assertEqual(self.asked(i="Asking", html=form), plain)
        self.assertEqual(self.asked(questions=plain), plain, "the list of older versions")
        self.assertEqual(self.ok("tern wait --timeout 1 1")["question"], plain)
        self.change("1", state="idle")
        self.assertIsNone(self.ok("tern get 1")["question"])

    def test_a_form_of_several_questions(self):
        form = """<form>
          <h2>Deploy</h2><p>Two files &amp; one
          service change.</p>
          <fieldset><legend>When?</legend>
            <label><input type="radio" name="when" value="now" checked> Now</label>
            <label><input type="radio" name="when" value="night"> At <b>night</b></label></fieldset>
          <p>Where?</p>
          <label><input type="checkbox" name="where" value="n">NixOS</label><label><input type="checkbox" name="where" value="m">Mac</label>
          <label>Channel <select name="ch"><option>stable</option><option selected>beta</option></select></label>
          <label>Note <textarea name="note">draft</textarea></label>
          <input type="hidden" name="h" value="1">
          <p>Thanks</p></form>"""
        self.assertEqual(
            self.asked(html=form),
            [
                {
                    "question": "Deploy\nTwo files & one service change.\nWhen?",
                    "options": [{"label": "Now", "recommended": True}, {"label": "At night"}],
                },
                {"question": "Where?", "options": [{"label": "NixOS"}, {"label": "Mac"}]},
                {"question": "Channel", "options": [{"label": "stable"}, {"label": "beta", "recommended": True}]},
                {"question": "Note\nThanks", "options": []},
            ],
        )
        deck = '<form><p>Fix?</p><booldeck yes="Fix" no="Ignore"><card name="a"><p>N+1</p></card><card name="b"><p>Lag</p></card></booldeck></form>'
        options = [{"label": "Fix"}, {"label": "Ignore"}]
        self.assertEqual(self.asked(html=deck), [{"question": "Fix?\nN+1", "options": options}, {"question": "Lag", "options": options}])
        self.assertEqual(self.asked(html="<form></label></option><p>Only text"), [{"question": "Only text", "options": []}])

    def test_a_block_with_another_conversation_is_toms(self):
        block = str(self.ok(f"tern new --cwd {WORK} --name fix -- omp")["id"])
        self.change(block, file="/s/other.jsonl")
        self.assertDenied("tern close fix")
        self.assertIn("not an agent Hermes started", self.assertDenied(f"tern close {block}"))

    def test_the_folder_is_in_the_home_directory(self):
        for folder in ("/etc", f"{ROOT}/..", f"{ROOT}/out", f"{ROOT}/missing", f"{WORK}/$(id)"):
            for on in ("", "--on macos "):
                with self.subTest(folder=folder, on=on):
                    self.assertIn("home directory", self.assertDenied(f"tern new {on}--cwd {shlex.quote(folder)} -- omp"))
        self.assertEqual(self.read()["calls"], [])

    def test_the_mac(self):
        self.assertEqual(self.ok("tern status --on macos")["machine"], "macos")
        text = "it's \"quoted\" $HOME; `id` \\ & \n --x"
        block = self.ok(f"tern new --on macos --cwd {WORK} --name fix -- omp")["id"]
        self.assertTrue(self.ok(f"tern send --on macos -- fix {shlex.quote(text)}")["as_sent"])
        self.assertEqual(self.read()["blocks"][str(block)]["said"], [text])
        self.assertIn(" -- macos-ygg ", (ROOT / "ssh-called").read_text())
        # What Hermes started on the Mac is not its own here.
        self.assertDenied("tern close fix")
        (ROOT / "mac-off").touch()
        result = gate("tern agents --on macos")
        self.assertEqual((result.returncode, json.loads(result.stderr)["error"]["code"]), (69, "tern_unreachable"))

    def test_terkas_mac(self):
        self.assertEqual(self.ok("tern status --on terka")["machine"], "terka")
        self.assertEqual({a["machine"] for a in self.ok("tern agents --on terka")["agents"]}, {"terka"})
        block = self.ok(f"tern new --on terka --cwd {WORK} --name fix -- omp")["id"]
        self.assertEqual(self.read()["blocks"][str(block)]["command"], [str(OMP)])
        called = (ROOT / "ssh-called").read_text()
        self.assertIn(" -- terka-ygg ", called)
        self.assertNotIn("macos-ygg", called)
        # What Hermes started there is its own there, and on no other machine.
        for on in ("", "--on macos "):
            self.assertDenied(f"tern close {on}fix")
        self.assertTrue(self.ok("tern close --on terka fix")["closed"])

    def test_terkas_mac_is_unreachable_until_it_exists(self):
        (ROOT / "mac-off").touch()
        for command in ("status --on terka", "agents --on terka", f"new --on terka --cwd {WORK} -- omp"):
            with self.subTest(command=command):
                result = gate(f"tern {command}")
                self.assertEqual((result.returncode, json.loads(result.stderr)["error"]["code"]), (69, "tern_unreachable"))
                self.assertEqual(result.stdout, "")

    def test_the_usage_names_every_machine(self):
        self.assertIn("[--on nixos|macos|terka]", self.assertDenied("tern get"))

    def test_no_tern_is_told_and_not_started(self):
        self.write(**{**self.read(), "running": False})
        result = gate("tern agents")
        self.assertEqual((result.returncode, json.loads(result.stderr)["error"]["code"]), (69, "tern_not_running"))


class CarGateTestCase(unittest.TestCase):
    def assertDenied(self, command, script=None, **env):
        result = car_gate(command, script, **env)
        self.assertEqual(result.returncode, 126, f"{command!r} was not denied: {result.stdout}{result.stderr}")
        self.assertEqual(result.stdout, "")
        error = json.loads(result.stderr)["error"]
        self.assertEqual(error["kind"], "car_gate_denied")
        entry = car_log()
        self.assertEqual(entry["denied"], error["message"])
        self.assertEqual(entry["client"], "192.0.2.7")
        return error["message"]


class CarGateDenied(CarGateTestCase):
    """Refused on the request alone: the core is neither asked nor started."""

    def test_denied_without_calling_herdr_core(self):
        for command in (
            "",
            "list --all",
            "list extra",
            "hc ls",
            "herdr-core events",
            "herdr agent list",
            "agent list",
            # Verbs the car has no use for: keystrokes, labels, ending, starting anything.
            "keys t1 enter",
            "interrupt t1",
            "kill t1",
            "rm t1",
            "label t1 herdr.seen=3",
            "label t1 where=Home",
            "get t1",
            "attach t1",
            "exec id",
            "run omp",
            "events",
            # Terminals: an address, of this machine or one machine away.
            "read",
            "read t1",
            "read 't1;id' 5",
            "read T1 5",
            "read ../t1 5",
            "read macos/../t1 5",
            "read a/b/t1 5",
            "read spabc 5",
            "read --lines 5 t1",
            "read t1 5 extra",
            # Lines: 0 to 500, plain digits.
            "read t1 501",
            "read t1 -1",
            "read t1 05",
            "read t1 1e3",
            "read t1 five",
            # A reply: one line of printable text, as one word.
            "send t1",
            "send t1 ''",
            "send t1 '   '",
            "send t1 two words",
            "send t1 'first\nsecond'",
            "send t1 'up\x1b[A'",
            "send t1 'tab\there'",
            "send t1 " + "x" * 4001,
            "send --force t1 hi",
            "send t1 hi --force",
            "send macos/t1",
            'send t1 "no closing quote',
            # Seen: a turn, only.
            "seen t1",
            "seen t1 x",
            "seen t1 -1",
            "seen t1 01",
            "seen t1 herdr.seen=3",
            "seen t1 3 where=x",
            "seen t1 3 herdr.tab=tb1",
            # A session: a space id and one line that is no flag of OMP's.
            "new",
            "new spabc",
            "new spabc ''",
            "new abc hello",
            "new sp hello",
            "new 'sp abc' hello",
            "new sp-abc hello",
            "new spabc --hook=/tmp/x.ts",
            "new spabc -c",
            "new spabc '--resume last'",
            "new spabc two words",
            "new spabc 'first\nsecond'",
            "new --on macos spabc hi",
            "new spabc hi --cwd /etc",
            "new spabc " + "x" * 4001,
        ):
            with self.subTest(command=command):
                self.assertDenied(command, CAR_GATE_NO_CORE, XDG_RUNTIME_DIR=str(ROOT / "no-core"))
        self.assertFalse(CORE_CALLED.exists(), "a denied request reached herdr-core")
        self.assertEqual(os.listdir(ROOT / "no-core"), [])

    def test_reasons_name_what_was_wrong(self):
        for command, reason in (
            ("label t1 herdr.seen=3", "not allowed: label"),
            ("read t1 501", "lines must be 0 to 500"),
            ("read 't1;id' 5", "not a terminal address: t1;id"),
            ("send t1 'a\nb'", "a reply is one line of printable text up to 4000 characters"),
            ("seen t1 herdr.seen=3", "a turn is a number: herdr.seen=3"),
            ("new spabc --hook=x", "a task may not start with -"),
            ("new 'sp abc' hi", "not a space id: sp abc"),
        ):
            with self.subTest(command=command):
                self.assertEqual(self.assertDenied(command, CAR_GATE_NO_CORE), reason)


class CarGateRecords(unittest.TestCase):
    """What the gate makes of herdr-core's terminals, on records of their real shape."""

    def test_the_list_keeps_only_what_the_car_shows(self):
        self.assertEqual(
            car_module().reduced(RECORD),
            {
                "address": "t3c",
                "foreground": {"name": "omp", "cwd": "/home/tom/work/shop"},
                "name": None,
                "title": "π !  SLOWQ: Investigate slow queries",
                "status": {"app": "omp", "state": "blocked", "kind": "question", "msg": "Smím smazat\x07 tabulku orders?"},
                "status_ms": 1796926255495,
                "turn": 15,
                "state": "live",
                "cwd": "/home/tom/work/shop",
                "labels": {
                    "where": "Shop / 1",
                    "herdr.space": "spb7c315f392653ed48ce92c7aa80d6b70",
                    "herdr.tab": "tbd47908ce93798b4e678f94ab21966e3a",
                    "herdr.seen": "15",
                },
            },
        )

    def test_agents_report_a_status_or_are_in_front_and_shells_are_not_agents(self):
        gate = car_module()
        self.assertTrue(gate.is_agent(RECORD))
        self.assertTrue(gate.is_agent(terminal("t1", status=None)), "OMP before its first report")
        self.assertTrue(gate.is_agent(terminal("t2", foreground={"name": "bash"})), "a status from a program in a shell")
        self.assertFalse(gate.is_agent(terminal("t3", status=None, foreground={"name": "bash", "cwd": "/home/tom"})))
        self.assertFalse(gate.is_agent(terminal("t4", status=None, foreground=None)))

    def test_a_space_gives_its_machine_and_the_folder_most_of_its_agents_run_in(self):
        gate = car_module()
        space = "spb7c315f392653ed48ce92c7aa80d6b70"
        agents = [
            terminal("t1", folder="/home/tom/work/shop", status_ms=100),
            terminal("t2", folder="/home/tom/work/shop", status_ms=200),
            terminal("t3", folder="/home/tom/work/api", status_ms=900),
            terminal("t4", folder="/home/tom/work/api", state="finished", status_ms=950),
            terminal("t5", folder="/home/tom/other", space="sp0other"),
        ]
        self.assertEqual(gate.workspace(agents, space, []), (None, "/home/tom/work/shop"))
        # A tie goes to the folder of the agent whose status changed last.
        agents.append(terminal("t6", folder="/home/tom/work/api", status_ms=300))
        self.assertEqual(gate.workspace(agents, space, []), (None, "/home/tom/work/api"))
        mac = [terminal("macos/t2c", folder="/Users/tom/tmp"), terminal("macos/t13", folder="/Users/tom/tmp/catplay", status_ms=1)]
        self.assertEqual(gate.workspace(mac, space, []), ("macos", "/Users/tom/tmp"))
        for agents, reason in (
            ([], "no live agent is in that space"),
            ([terminal("t1", state="finished")], "no live agent is in that space"),
            ([terminal("t1"), terminal("macos/t1")], "the space's agents are on more than one machine"),
        ):
            with self.subTest(reason=reason), self.assertRaises(SystemExit) as refused, contextlib.redirect_stderr(io.StringIO()):
                gate.workspace(agents, space, ["new", space, "x"])
            self.assertEqual(refused.exception.code, 126)
            self.assertTrue(car_log()["denied"].startswith(reason))


@unittest.skipUnless(HC and sys.platform == "linux", "herdr-core is not installed")
class CarGate(CarGateTestCase):
    """The car's requests against a private core, started here: the gate never starts one."""

    @classmethod
    def setUpClass(cls):
        hc("server", "start")
        program = ROOT / "bin" / "claude"
        program.write_text(AGENT_STAND_IN)
        program.chmod(0o755)

    @classmethod
    def tearDownClass(cls):
        hc("server", "stop")

    def tearDown(self):
        for terminal in hc("ls", "--all")["terminals"]:
            if "/" in terminal["address"]:
                continue  # another machine's, which goes with its core
            if terminal["state"] == "live":
                hc("kill", terminal["address"])
            hc("rm", terminal["address"])

    def ok(self, command, **env):
        result = car_gate(command, **env)
        self.assertEqual(result.returncode, 0, f"{command!r}: {result.stderr}")
        self.assertEqual(car_log()["argv"], shlex.split(command))
        self.assertNotIn("denied", car_log())
        return result.stdout

    def start(self, name, *program, cwd=None, labels=(), env=None):
        """A terminal started past the gate, and the address it got."""
        labelled = [word for label in labels for word in ("--label", label)]
        run = ("run", "--bg", "--no-parent", "--name", name, "--cwd", str(cwd or WORK), *labelled, "--", *program)
        return hc(*run, env=env)["address"]

    def agent(self, name, *args, program="omp", space="spwork1", cwd=None, state="idle"):
        """An agent of Tom's in a space of the Herdr app, in front and reporting its status."""
        labels = (f"herdr.space={space}", f"where=Work / {name}", "herdr-chat.log=1.0")
        address = self.start(name, program, *args, cwd=cwd, labels=labels)
        wait_for(lambda: in_front(address) == program and reported(address) == state, f"{program} to report {state}")
        return address

    def test_the_list_has_the_agents_in_the_cars_shape(self):
        agent = self.agent("toms")
        shell = self.start("shell", "sh", labels=("herdr.space=spwork1",))
        wait_for(lambda: in_front(shell) == "sh", "herdr-core to see the shell")
        listing = json.loads(self.ok("list"))
        self.assertAlmostEqual(listing["now_ms"] / 1000, time.time(), delta=30)
        self.assertEqual([t["address"] for t in listing["terminals"]], [agent])
        listed = listing["terminals"][0]
        self.assertEqual(set(listed), {"address", "foreground", "name", "title", "status", "status_ms", "turn", "state", "cwd", "labels"})
        self.assertEqual(listed["foreground"], {"name": "omp", "cwd": str(WORK)})
        self.assertEqual(listed["status"], {"state": "idle"})
        self.assertEqual(listed["labels"], {"herdr.space": "spwork1", "where": "Work / toms"})

    def test_an_agents_screen_is_read_and_a_shells_is_not(self):
        agent = self.agent("toms")
        shell = self.start("shell", "sh")
        wait_for(lambda: in_front(shell) == "sh", "herdr-core to see the shell")
        self.assertIn(f"omp in {WORK}", self.ok(f"read {agent} 20"))
        self.assertIn(f"omp in {WORK}", self.ok(f"read {agent} 0"))
        for command in (f"read {shell} 5", "read t999 5", "read far/t1 5"):
            with self.subTest(command=command):
                self.assertIn("not an agent", self.assertDenied(command))

    def test_a_reply_reaches_the_agent_as_one_line_and_never_a_shell(self):
        agent = self.agent("toms")
        self.ok(f"send {agent} '--not a flag; touch typed $HOME'")
        wait_for(lambda: "got: --not a flag; touch typed $HOME" in screen(agent), "the reply to arrive")
        self.assertFalse((WORK / "typed").exists())
        shell = self.start("shell", "sh")
        behind = self.start("behind", "omp", "--shell-in-front")
        wait_for(lambda: in_front(shell) == "sh" and in_front(behind) == "sh", "herdr-core to see the shells in front")
        self.assertIn("not an agent", self.assertDenied(f"send {shell} 'touch typed'"))
        self.assertEqual(self.assertDenied(f"send {behind} 'touch typed'"), f"no agent is the program in front of {behind}: sh")
        self.assertFalse((WORK / "typed").exists())
        self.assertNotIn("touch typed", screen(shell) + screen(behind))

    def test_an_agent_showing_a_dialog_takes_no_reply(self):
        agent = self.agent("asks", "--blocked", state="blocked")
        result = car_gate(f"send {agent} 'yes'")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(json.loads(result.stderr)["error"]["kind"], "blocked")
        self.assertNotIn("got:", screen(agent))

    def test_seen_marks_a_turn_the_agent_reached_and_only_that_label(self):
        agent = self.agent("worker", program="claude")
        hc("send", agent, "first")
        wait_for(lambda: hc("get", agent)["turn"] == 1 and reported(agent) == "done", "the turn to end")
        self.assertEqual(self.assertDenied(f"seen {agent} 2"), f"{agent} has not reached turn 2")
        self.ok(f"seen {agent} 1")
        labels = hc("get", agent)["labels"]
        self.assertEqual(labels["herdr.seen"], "1")
        self.assertEqual(labels["where"], "Work / worker")
        self.assertEqual(json.loads(self.ok(f"seen {agent} 0")), {"labels": {"herdr.seen": "1"}})
        self.assertEqual(car_log()["unchanged"], "1")
        self.assertEqual(hc("get", agent)["labels"]["herdr.seen"], "1", "a later turn's mark stays")

    def test_a_session_starts_in_the_spaces_folder_as_its_new_tab(self):
        repo = WORK / "repo"
        repo.mkdir(exist_ok=True)
        self.agent("toms", cwd=repo)
        self.agent("other", cwd=WORK, space="spother")
        text = "Oprav build; touch pwned $HOME"
        address = json.loads(self.ok(f"new spwork1 '{text}'"))["address"]
        self.assertEqual((car_log()["on"], car_log()["cwd"]), (None, str(repo)))
        info = hc("get", address)
        self.assertEqual(info["argv"], ["/bin/sh", "-c", car_module().LAUNCH, "sh", str(OMP), text])
        self.assertEqual(info["cwd"], str(repo))
        self.assertEqual(info["labels"], {"herdr.space": "spwork1", "started-by": "car"})
        self.assertTrue(info["keep"])
        self.assertIsNone(info["parent"])
        wait_for(lambda: f"omp in {repo}: {text}" in screen(address), "OMP to start with the task")
        self.assertFalse((repo / "pwned").exists())

    def test_no_session_in_a_space_without_a_live_agent(self):
        shell = self.start("shell", "sh", labels=("herdr.space=spshell",))
        wait_for(lambda: in_front(shell) == "sh", "herdr-core to see the shell")
        before = len(hc("ls", "--all")["terminals"])
        for space in ("spshell", "spnone"):
            with self.subTest(space=space):
                self.assertEqual(self.assertDenied(f"new {space} hi"), f"no live agent is in that space: {space}")
        self.assertEqual(len(hc("ls", "--all")["terminals"]), before)

    def test_another_machines_agents_are_listed_read_and_get_sessions_there(self):
        far = ROOT / "away"
        (far / "run").mkdir(parents=True, mode=0o700)
        # The gate starts the word `omp` there, in the login shell: the stand-in, not the installed OMP.
        (far / ".profile").write_text(f'PATH="{ROOT / "bin"}:$PATH"; export PATH\n')
        far_env = {**ENV, "HOME": str(far), "XDG_RUNTIME_DIR": str(far / "run"), "XDG_STATE_HOME": str(far / "state")}
        via = shlex.join(["env", "-i", *(f"{key}={value}" for key, value in far_env.items()), "sh", "-c"])
        hc("machine", "add", "--via", via, "--name", "away")
        self.addCleanup(subprocess.run, [HC, "server", "stop"], env=far_env, capture_output=True, timeout=60)
        self.addCleanup(subprocess.run, [HC, "machine", "rm", "away"], env=ENV, capture_output=True, timeout=60)
        self.start("toms", str(OMP), cwd=far, labels=("herdr.space=spfar1", "where=Away / 1"), env=far_env)
        wait_for(
            lambda: [t["address"] for t in json.loads(self.ok("list"))["terminals"] if t["address"].startswith("away/")],
            "the gate to list the other machine's agent",
        )
        agent = next(t["address"] for t in json.loads(self.ok("list"))["terminals"] if t["address"].startswith("away/"))
        wait_for(lambda: f"omp in {far}" in self.ok(f"read {agent} 5"), "the other machine's agent to be read")

        address = json.loads(self.ok("new spfar1 'ahoj z auta'"))["address"]
        self.assertTrue(address.startswith("away/"), address)
        self.assertEqual((car_log()["on"], car_log()["cwd"]), ("away", str(far)))
        info = hc("get", address)
        self.assertEqual(info["argv"], ["/bin/sh", "-c", car_module().LAUNCH, "sh", "omp", "ahoj z auta"])
        self.assertEqual(info["labels"], {"herdr.space": "spfar1", "started-by": "car"})
        wait_for(lambda: f"omp in {far}: ahoj z auta" in screen(address), "OMP to start on the other machine")

    def test_no_core_is_reported_and_none_is_started(self):
        no_core = ROOT / "no-core"
        for command in ("list", "read t1 5", "send t1 hi", "seen t1 1", "new spwork1 hi"):
            with self.subTest(command=command):
                result = car_gate(command, XDG_RUNTIME_DIR=str(no_core))
                self.assertEqual(result.returncode, 69, result.stderr)
                self.assertEqual(result.stdout, "")
                self.assertEqual(json.loads(result.stderr)["error"]["kind"], "herdr_core_not_running")
                self.assertIn("unavailable", car_log())
        self.assertEqual(os.listdir(no_core), [])


if __name__ == "__main__":
    unittest.main()
