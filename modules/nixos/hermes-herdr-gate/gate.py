"""SSH forced command that lets Hermes drive this host's herdr agents.

sshd runs this for every connection with the Hermes key and puts the
requested command in SSH_ORIGINAL_COMMAND. It is split with shlex (never
handed to a shell), checked against an allowlist and executed directly.
Every call is appended to a JSON-lines audit log.

The first word picks the program, and each has its own allowlist:
`herdr-core` or `hc` is the server the Herdr app's terminals run in, `tern` is
Tern (modules/home/tern), anything else is the older herdr, with or without
`herdr` in front.

herdr

Allowed: reading state (list/get/read/wait), prompts and keystrokes to
agents, creating workspaces/tabs/panes, starting agents, and closing single
panes and tabs (Tom asks Hermes to close finished agents).
Not allowed: shells, `pane run`/`send-text`, closing whole workspaces, focus
changes on Tom's screen, server/session management, `--env`, and selecting
another session or machine.

herdr-core

Hermes may prompt existing local OMP sessions, start and manage its own,
and look at the agents of this machine. CORE_ALLOWED has the verbs and their
flags. Every other verb and flag is denied (`exec`, `file`, `attach`, `label`,
`server start|stop|restart`, `--on`, `--parent`, ...).

- `server status` says whether the core runs.
- `ls`, `get`, `read`, `wait`: agents, and the terminals Hermes started. An
  agent is what herdr-core calls one: a terminal whose program reports a
  status, as OMP does. A plain shell is neither listed nor read: what is on
  its screen is no agent's output.
- `run --cwd FOLDER -- omp` starts the session. herdr-core makes a terminal
  and starts its program in one command, and without a program it starts a
  shell, so the program has to be the word `omp`, and alone: OMP's own flags
  would move it to another folder (`--cwd`), reopen a session of Tom's
  (`--resume`) or load code (`--hook`). Its prompt goes through `send`.
  herdr-core is given OMP's whole path, because a template called `omp` would
  run in place of the word. FOLDER is under the home directory. The gate adds
  `--bg`, `--no-parent` and the label `started-by=hermes`.
  `--label herdr.space=ID`, the one label Hermes may set, shows the terminal
  in the Herdr app as a new tab of that space; without it the app does not
  show the terminal. The space must have a live terminal already: the app
  leaves Tom's focus where it is for such a tab (observed, app 0.1.16), and an
  ID it does not know would make a new space.
- `send` can also continue Tom's local OMP threads when idle or done. Only
  ordinary one-line prompts: no forced input, terminal controls or OMP commands.
- `keys`, `kill`, `rm` and forced or mid-turn input still require the local
  `started-by=hermes` label, which Hermes cannot set any other way. `send`
  and `keys` need OMP to be the program in front, as `get` reports it (`ls`
  names what a terminal was started as). Text typed at a shell is a command,
  and a shell is what a kept terminal comes back as after a reboot, and what
  OMP may have put in front of itself.

Other machines stay out. herdr-core lists the terminals of the machines it is
connected to as well, as `mac/t7` but under their bare names. Such an address
is denied, and the gate drops those terminals from every listing, the `ls`
Hermes sees included, before it looks a name up.

Every herdr-core call starts a core when none runs, `server status` too. The
gate tries the core's socket first and answers `herdr_core_not_running`
(exit 69) itself instead of calling herdr-core.

Two of these checks are a look, then the action, with a gap between them
that herdr-core's CLI gives no way to close:

- A core that stops between the gate's try at the socket and herdr-core's own
  connection is started again by herdr-core. The gap is the time it takes to
  start a process.
- The program in front is what `get` saw before `send` or `keys` ran.
  herdr-core holds a `send` while a person has an unfinished draft in the
  terminal (60 seconds unless configured), so the text can arrive after OMP
  has put something else in front.

tern

Tern's agents here, on the Mac and on Terka's Mac. Tom continues his own
threads by voice, so unlike in herdr-core Hermes may do there what he would at
the keyboard: prompt, answer a dialog, press keys. Only closing is kept to what
Hermes started.
Tern's own command line can type into any shell (`run`, `send`), so none of it
is passed through: the verbs in TERN_ALLOWED are the gate's own, each builds
the few Tern commands it needs, and each answers in JSON.

- `--on macos` asks Tern on the Mac, over the `macos-ygg` ssh alias this
  account already has. The Mac needs no key of Hermes' and Hermes gets no
  shell there: the gate checks here and sends only commands it built itself.
- `--on terka` asks Tern on Terka's MacBook in the same way, as her, over the
  `terka-ygg` alias and the one key her Mac admits.
- `agents`, `get`, `read`, `screen`, `wait`: agents alone, as Tern defines
  them. A plain shell is neither listed nor read. What an agent waits for and
  what it said is known to Tern's window; with every window closed the session
  daemon still tells working from idle, and `read` gives the screen instead.
- `new --cwd FOLDER -- omp` opens a tab with OMP, alone and by its whole path,
  in the session `--session` names (made when there is none, `Hermes` unless
  told). Tern leaves the tab Tom looks at where it is. `--read-only` starts it
  with TERN_READ_ONLY, for background jobs that only investigate.
- `send` pastes the text and presses Enter once OMP took the paste: pressed
  at once, Enter was lost and the text stayed in the composer (Tern 1.0.3, OMP
  19.8.14). It then looks for the message in the conversation and says whether
  it arrived; `delivered: false` (exit 75) is no proof that it will not. Tern does not show a draft to a script, and a paste goes behind
  one. So a thread Hermes did not start has to be quiet for TERN_QUIET first,
  and when a draft was there all the same, the answer says so (`as_sent`).
  `--force` skips that wait and the check for an idle OMP: it types into a
  dialog, or mid-turn.
- `keys` and `send` type only where OMP is the program in front, in any thread.
- `close` is for what Hermes started. Tern has no labels, so the gate notes
  the block in tern.json beside the log, and the first conversation OMP opens
  there. A block that shows another one since is Tom's.

No verb starts Tern: without its session daemon the answer is
`tern_not_running`, and `tern_unreachable` when a Mac does not answer
(exit 69, both).
"""

import fcntl
import html.parser
import json
import os
import re
import shlex
import socket
import subprocess
import sys
import time

HERDR = "@herdr@"
HERDR_CORE = "@herdr_core@"
OMP = "@omp@"
SSH = "@ssh@"
# The profile's links, not store paths: Tern keeps the command of a tab and
# runs it again after a reboot, when the old store path may be gone.
PROFILE = "@profile@"

ALLOWED = {
    "agent": {"list", "get", "read", "prompt", "send-keys", "wait", "start", "rename"},
    "pane": {"list", "get", "read", "split", "wait-output", "send-keys", "close"},
    "workspace": {"list", "get", "create"},
    "tab": {"list", "get", "create", "close"},
    "api": {"snapshot"},
    "status": {"server"},
}

FORBIDDEN_FLAGS = ("--env", "--session", "--machine", "--remote", "--focus", "--takeover")

# herdr-core, per verb: how Hermes writes it, its flags (True: the flag takes
# a value) and how many words it takes at least and at most (None: any
# number). `run` takes `--bg` because herdr-core's manual tells agents to
# write it; the gate sets it either way.
CORE_ALLOWED = {
    "server": ("server status [--json]", {"--json": False}, 1, 1),
    "ls": ("ls [--all] [--label K=V] [--json]", {"--all": False, "--label": True, "--json": False}, 0, 0),
    "get": ("get [--json] TERMINAL", {"--json": False}, 1, 1),
    "read": ("read [--lines N] [--json] TERMINAL", {"--lines": True, "--json": False}, 1, 1),
    "wait": ("wait [--timeout SECONDS] [--json] TERMINAL", {"--timeout": True, "--json": False}, 1, 1),
    "run": (
        "run [--name NAME] --cwd FOLDER [--label herdr.space=ID] [--json] -- omp",
        {"--bg": False, "--name": True, "--cwd": True, "--label": True, "--json": False},
        1,
        None,
    ),
    "send": (
        "send [--wait] [--timeout SECONDS] [--if idle|working] [--force] [--json] -- TERMINAL TEXT",
        {"--wait": False, "--timeout": True, "--if": True, "--force": False, "--json": False},
        2,
        2,
    ),
    "keys": ("keys [--json] TERMINAL KEY...", {"--json": False}, 2, None),
    "kill": ("kill [--json] TERMINAL", {"--json": False}, 1, 1),
    "rm": ("rm [--json] TERMINAL", {"--json": False}, 1, 1),
}
# Only normal prompts can reach an existing local agent beyond read access.
CORE_OWN = ("keys", "kill", "rm")
CORE_TERMINAL = ("get", "read", "wait", "send") + CORE_OWN
OWN_KEY, OWN_VALUE = "started-by", "hermes"
OWN_LABEL = "--label=%s=%s" % (OWN_KEY, OWN_VALUE)
# An address (t7) or a name on this machine; `mac/t7` is another machine's.
TERMINAL = re.compile(r"[a-z0-9][a-z0-9._-]{0,31}")
SPACE_LABEL = re.compile(r"herdr\.space=[A-Za-z0-9]{1,64}")
CORE_NOT_RUNNING = 69  # sysexits' EX_UNAVAILABLE

# Tern, per verb: how Hermes writes it, its flags and its number of words, as
# in CORE_ALLOWED. `--on` and `--json` go with every verb.
TERN_ALLOWED = {
    "status": ("status", {}, 0, 0),
    "agents": ("agents", {}, 0, 0),
    "get": ("get AGENT", {}, 1, 1),
    "read": ("read [--last N] AGENT", {"--last": True}, 1, 1),
    "screen": ("screen AGENT", {}, 1, 1),
    "wait": ("wait [--timeout SECONDS] AGENT", {"--timeout": True}, 1, 1),
    "new": (
        "new --cwd FOLDER [--name NAME] [--session SESSION] [--read-only] -- omp",
        {"--cwd": True, "--name": True, "--session": True, "--read-only": False},
        1,
        None,
    ),
    "send": ("send [--force] -- AGENT TEXT", {"--force": False}, 2, 2),
    "keys": ("keys AGENT KEY...", {}, 2, None),
    "close": ("close AGENT", {}, 1, 1),
}
TERN_OWN = ("close",)
# All the tools of an OMP started with `--read-only`: no shell, no edit or write
# tool, no subagents; `--no-tools` keeps MCP servers and extensions out as well.
TERN_READ_ONLY = ("--no-tools", "--tools=read,glob,grep,web_search,todo")
# Where Tern runs: the ssh alias (None: here) and the profile with its programs.
TERN_MACHINES = {
    "nixos": (None, PROFILE),
    "macos": ("macos-ygg", "/etc/profiles/per-user/tom"),
    "terka": ("terka-ygg", "/etc/profiles/per-user/terka"),
}
TERN_QUIET = 10  # seconds without output before a thread of Tom's takes a prompt
TERN_BLOCK = re.compile(r"[0-9]{1,20}")
TERN_KEY = re.compile(r"[A-Za-z0-9][A-Za-z0-9+]{0,31}")
TERN_SESSION = re.compile(r"[^\W_][\w .-]{0,39}")
TERN_UNAVAILABLE = 69  # sysexits' EX_UNAVAILABLE
TERN_UNCONFIRMED = 75  # sysexits' EX_TEMPFAIL

LOG_DIR = os.path.join(os.path.expanduser("~"), ".local", "state", "herdr-hermes-gate")


def client():
    return (os.environ.get("SSH_CLIENT") or "").split(" ")[0]


def log(entry):
    try:
        os.makedirs(LOG_DIR, mode=0o700, exist_ok=True)
        with open(os.path.join(LOG_DIR, "log.jsonl"), "a") as f:
            f.write(json.dumps(entry, ensure_ascii=False) + "\n")
    except OSError:
        pass


def log_call(argv):
    log({"ts": time.time(), "client": client(), "argv": [a if len(a) <= 2000 else a[:2000] + "..." for a in argv]})


def deny(reason, argv):
    log({"ts": time.time(), "client": client(), "denied": reason, "argv": argv})
    print(json.dumps({"error": {"code": "hermes_gate_denied", "message": reason}}), file=sys.stderr)
    sys.exit(126)


def core_words(argv, allowed):
    """Split a herdr-core command into (flags, words).

    A flag is `--x`, `--x=value`, or `--x value` when it takes one. What follows
    `--` is never a flag.
    """
    flags, words = [], []
    rest = iter(argv[2:])
    for arg in rest:
        if arg == "--":
            words.extend(rest)
        elif arg.startswith("-"):
            name, given, value = arg.partition("=")
            if name not in allowed:
                deny("flag not allowed: %s" % arg[:80], argv)
            if not allowed[name]:
                if given:
                    deny("flag takes no value: %s" % name, argv)
                flags.append((name, None))
            else:
                if not given:
                    value = next(rest, None)
                if value is None:
                    deny("flag needs a value: %s" % name, argv)
                flags.append((name, value))
        else:
            words.append(arg)
    return flags, words


def core_run(flags, words, argv):
    """The flags `run` gets, the gate's own and Hermes' checked ones, and the space label if given."""
    home = os.path.realpath(os.path.expanduser("~"))
    given = ["--bg", "--no-parent", OWN_LABEL]
    cwd = space = None
    for flag, value in flags:
        if flag == "--name" and not TERMINAL.fullmatch(value):
            deny("not a name (1-32 of a-z 0-9 - _ .): %s" % value[:80], argv)
        if flag == "--label":
            if not SPACE_LABEL.fullmatch(value):
                deny("label not allowed: %s" % value[:80], argv)
            space = value
        if flag == "--cwd":
            # Resolved, so a link in the home directory cannot lead out of it.
            cwd = os.path.realpath(value)
            if not os.path.isabs(value) or not os.path.isdir(cwd) or os.path.commonpath([home, cwd]) != home:
                deny("--cwd must be an existing folder under %s, given from /: %s" % (home, value[:200]), argv)
            value = cwd
        if flag != "--bg":
            given.append(flag if value is None else "%s=%s" % (flag, value))
    if cwd is None:
        deny("usage: herdr-core %s" % CORE_ALLOWED["run"][0], argv)
    if words[0] != "omp":
        deny("only omp may be started: %s" % words[0][:80], argv)
    if len(words) > 1:
        deny("omp takes no arguments here: send its prompt with `herdr-core send`", argv)
    return given, space


def core_running(env):
    """Whether a core answers on its socket. Asking herdr-core would start one."""
    try:
        with socket.socket(socket.AF_UNIX) as probe:
            probe.settimeout(2)
            probe.connect(os.path.join(env["XDG_RUNTIME_DIR"], "herdr-core", "default.sock"))
        return True
    except OSError:
        return False


def core_ask(env, *command):
    """What herdr-core answers, from JSON. When it refuses, its own error and exit code go to Hermes."""
    answer = subprocess.run([HERDR_CORE, *command], capture_output=True, text=True, env=env, timeout=30)
    if answer.returncode != 0:
        sys.stderr.write(answer.stderr)
        sys.exit(answer.returncode)
    return json.loads(answer.stdout)


def core_local(env, *flags):
    """This machine's terminals among those `herdr-core ls` gives with these flags."""
    return [t for t in core_ask(env, "ls", "--json", *flags)["terminals"] if "/" not in t["address"]]


def core_seen(env, *flags):
    """Of those, the ones Hermes may look at: agents, and the terminals it started."""
    own = {t["address"] for t in core_local(env, "--all", OWN_LABEL)}
    return [t for t in core_local(env, *flags) if t.get("status") or t["address"] in own]


def check_prompt(terminal, flags, text, argv):
    """Extra checks for a prompt to a thread Hermes did not start."""
    status = terminal.get("status") or {}
    if status.get("state") not in ("idle", "done") or status.get("app") not in (None, "omp"):
        deny("an idle or done OMP thread is required", argv)
    if any(key == "--force" or (key == "--if" and value != "idle") for key, value in flags):
        deny("forced or mid-turn input requires a terminal Hermes started", argv)
    # OMP treats leading / and ! specially. Keep pasted prompts, not keys.
    if not text.strip() or text.lstrip().startswith(("/", "!")) or re.search(r"[\x00-\x1f\x7f-\x9f]", text):
        deny("expected a plain OMP prompt", argv)


def core_find(verb, flags, words, env, argv):
    """The address of the one terminal `target` names among those the verb may reach; denied when there is none."""
    target = words[0]
    own_only = verb in CORE_OWN
    reach = core_local(env, "--all", OWN_LABEL) if own_only else core_seen(env, "--all")
    named = [t for t in reach if target in (t["address"], t.get("name"))]
    live = [t for t in named if t["state"] == "live"]
    finished = [t for t in named if t["state"] != "live"]
    if verb == "rm":
        # A finished one. A live one goes on to herdr-core, which says to kill it first.
        found, what = finished or live, "a terminal Hermes started"
    elif own_only:
        found, what = live, "a live terminal Hermes started"
    elif verb == "send":
        found, what = live, "an agent or a terminal Hermes started"
    else:
        found, what = live or finished, "an agent or a terminal Hermes started"
    if len(found) != 1:
        deny("not %s: %s" % (what, target), argv)
    address = found[0]["address"]
    if own_only or verb == "send":
        terminal = core_ask(env, "get", "--json", "--", address)
        if (terminal.get("labels") or {}).get(OWN_KEY) != OWN_VALUE:
            if own_only:
                deny("not a terminal Hermes started: %s" % target, argv)
            check_prompt(terminal, flags, words[1], argv)
        if verb in ("send", "keys") and (terminal.get("state") != "live" or terminal.get("address") != address):
            deny("terminal is no longer live at %s" % address, argv)
        front = (terminal.get("foreground") or {}).get("name")
        if verb in ("send", "keys") and front != "omp":
            deny("omp is not the program in front of %s: %s" % (target, front or "none known yet"), argv)
    return address


def core(argv):
    """Check a herdr-core command, whose first word is `herdr-core` or `hc`, and run it."""
    if len(argv) < 2:
        deny("usage: herdr-core <verb> ...", argv)
    verb = argv[1]
    if verb not in CORE_ALLOWED:
        deny("not allowed: herdr-core %s" % verb[:80], argv)
    usage, allowed, least, most = CORE_ALLOWED[verb]
    flags, words = core_words(argv, allowed)
    if len(words) < least or (most is not None and len(words) > most):
        deny("usage: herdr-core %s" % usage, argv)
    if verb == "server" and words != ["status"]:
        deny("not allowed: herdr-core server %s" % words[0][:80], argv)
    if verb in CORE_TERMINAL and not TERMINAL.fullmatch(words[0]):
        deny("not a terminal of this machine: %s" % words[0][:80], argv)
    space = None
    if verb == "run":
        given, space = core_run(flags, words, argv)
        words = [OMP]
    else:
        given = [flag if value is None else "%s=%s" % (flag, value) for flag, value in flags]

    env = {k: v for k, v in os.environ.items() if not k.startswith("HC_")}
    env.setdefault("XDG_RUNTIME_DIR", "/run/user/%d" % os.getuid())
    if not core_running(env):
        reason = "herdr-core is not running on this host, and Hermes may not start it"
        log({"ts": time.time(), "client": client(), "unavailable": reason, "argv": argv})
        print(json.dumps({"error": {"code": "herdr_core_not_running", "message": reason}}), file=sys.stderr)
        sys.exit(CORE_NOT_RUNNING)
    if space and not core_local(env, "--label=" + space):
        deny("no live terminal of this machine is in that space: %s" % space, argv)
    if verb in CORE_TERMINAL:
        words[0] = core_find(verb, flags, words, env, argv)

    log_call(argv)
    if verb == "ls":
        # Printed here: herdr-core's own answer has more in it than Hermes may see.
        print(json.dumps({"terminals": core_seen(env, *[flag for flag in given if flag != "--json"])}))
        return
    if verb == "server":
        command = [HERDR_CORE, "server", "status"] + given
    else:
        # Words go after `--`: herdr-core never reads one of them as a flag.
        command = [HERDR_CORE, verb] + given + (["--"] + words if words else [])
    os.execve(HERDR_CORE, command, env)


class Tern:
    """Tern on one machine, asked with commands the gate builds."""

    def __init__(self, machine, argv):
        self.machine = machine
        self.host, profile = TERN_MACHINES[machine]
        self.program = os.path.join(profile, "bin", "tern")
        self.omp = os.path.join(profile, "bin", "omp")
        self.argv = argv
        self.env = {k: v for k, v in os.environ.items() if not k.startswith("TERN_")}
        self.env.setdefault("XDG_RUNTIME_DIR", "/run/user/%d" % os.getuid())

    def unavailable(self, code, reason):
        log({"ts": time.time(), "client": client(), "unavailable": reason, "argv": self.argv})
        print(json.dumps({"error": {"code": code, "message": reason}}), file=sys.stderr)
        sys.exit(TERN_UNAVAILABLE)

    def run(self, *command, timeout=30):
        """Run a command on the machine: never through a shell here, each word quoted for the one there."""
        if self.host:
            # A connection of its own: a shared one stays open behind the
            # gate and keeps Hermes' ssh waiting.
            options = ["BatchMode=yes", "ConnectTimeout=10", "ControlMaster=no", "ControlPath=none"]
            command = [SSH, *[word for o in options for word in ("-o", o)], "--", self.host, shlex.join(command)]
        try:
            done = subprocess.run(
                command, capture_output=True, text=True, errors="replace", env=self.env, stdin=subprocess.DEVNULL, timeout=timeout
            )
        except subprocess.TimeoutExpired:
            self.unavailable("tern_unreachable", "no answer from %s in %d s" % (self.machine, timeout))
        if self.host and done.returncode == 255:
            self.unavailable("tern_unreachable", "cannot reach %s: %s" % (self.machine, done.stderr.strip()[-300:]))
        return done

    def tern(self, *command, timeout=30):
        return self.run(self.program, *command, timeout=timeout)

    def ask(self, *command, timeout=30):
        """What Tern answers. When it refuses, its own error and exit code go to Hermes."""
        done = self.tern(*command, timeout=timeout)
        if done.returncode != 0:
            if "no Tern is running" in done.stderr:
                self.unavailable("tern_not_running", "Tern is not running on %s, and Hermes may not start it" % self.machine)
            sys.stderr.write(done.stderr)
            sys.exit(done.returncode)
        return done.stdout

    def windows(self):
        """Tern's state per window key. The first window's key is empty; a closed one keeps its sessions."""
        first = json.loads(self.ask("inspect", "--json"))
        keys = {c["window"] for c in first["clients"] if c.get("window") and c.get("kind") == "window"}
        return {"": first, **{key: json.loads(self.ask("inspect", "--json", "--window=" + key)) for key in sorted(keys)}}

    def agents(self):
        """Every agent of this machine. Those a window shows from another machine are left to that machine."""
        windows = self.windows()
        listed = self.tern("agents", "--all-windows", "--json")
        # A window that does not answer fails the whole list; the daemon still knows the agents.
        shown = {r["pane"]: r for r in json.loads(listed.stdout)} if listed.returncode == 0 else {}
        shown = {pane: r for pane, r in shown.items() if not r.get("host")}
        own = owned(self.machine)
        found = []
        for key, window in windows.items():
            place = {}
            for session in window["sessions"]:
                for tab in session["tabs"]:
                    for block in tab["blocks"]:
                        place[block["id"]] = (session["name"], tab["name"])
            for pane in window["panes"]:
                row = shown.get(pane["pane"], {})
                note = own.get(str(pane["pane"]))
                # A busy window may not answer, and a fresh OMP has no conversation yet: what Hermes started is one.
                if not (row or note or pane.get("omp_session_file")) or pane["pane"] in [a["id"] for a in found]:
                    continue
                session, tab = place.get(pane["pane"], (None, None))
                conversation = pane.get("omp_session_file")
                if note and conversation and note["conversation"] is None and pane.get("cwd") == note["cwd"]:
                    note["conversation"] = conversation
                    owned(self.machine, lambda notes, block=str(pane["pane"]): notes[block].update(conversation=conversation))
                mine = note is not None and note["conversation"] == conversation
                if pane.get("exited") is not None:
                    state = "exited"
                else:
                    state = row.get("state") or ("working" if pane.get("working") else "idle")
                found.append(
                    {
                        "id": pane["pane"],
                        "machine": self.machine,
                        "name": note["name"] if mine else None,
                        "started_by_hermes": mine,
                        "state": state,
                        "title": row.get("title") or pane.get("title") or tab,
                        "session": session,
                        "tab": tab,
                        "cwd": pane.get("cwd"),
                        "program": row.get("program") or "omp",
                        "model": row.get("model"),
                        "hibernated": bool(pane.get("hibernated")),
                        "quiet_seconds": pane.get("quiet_ms", 0) // 1000,
                        "window_open": bool(row),
                        "window": key,
                        "conversation": conversation,
                        "last_message": row.get("last_message"),
                    }
                )
        return found

    def find(self, target):
        """The one agent `target` names: its block, or the name Hermes gave it."""
        found = [a for a in self.agents() if target in (str(a["id"]), a["name"])]
        if len(found) != 1:
            deny("not an agent in Tern on %s: %s" % (self.machine, target), self.argv)
        return found[0]

    def messages(self, agent, last=1000):
        """The conversation as Tern's window shows it, None when no window can tell."""
        if not agent["window_open"]:
            return None
        done = self.tern("agents", "transcript", str(agent["id"]), "--last=%d" % last, "--json", "--window=" + agent["window"])
        return json.loads(done.stdout) if done.returncode == 0 else None

    def screen(self, agent, *flags):
        return self.ask("capture", str(agent["id"]), "--surfaces", *flags, "--window=" + agent["window"]).rstrip()

    def question(self, agent):
        """The questions of OMP's open `ask`, with their options: Tern's own text leaves the options out.

        OMP asks with one HTML form (`html`), and before 19 did with a list (`questions`).
        """
        if agent["state"] != "waiting_input" or not (agent["conversation"] or "").endswith(".jsonl"):
            return None
        done = self.run("tail", "-c", "300000", "--", agent["conversation"])
        asked = {}
        for line in done.stdout.splitlines():
            try:
                message = json.loads(line).get("message") or {}
            except (ValueError, AttributeError):
                continue  # cut off by tail, or no object
            for part in message.get("content") if isinstance(message.get("content"), list) else ():
                if isinstance(part, dict) and part.get("type") == "toolCall" and part.get("name") == "ask":
                    asks = part.get("arguments") or {}
                    form = asks.get("html")
                    asked[part.get("id")] = AskForm(form).questions if isinstance(form, str) else asks.get("questions")
            asked.pop(message.get("toolCallId"), None)
        return list(asked.values())[-1] if asked else None

    def front(self, agent):
        """The program in front, as Tern names it."""
        done = self.tern("process", str(agent["id"]), "--json", "--window=" + agent["window"])
        return ((json.loads(done.stdout).get("foreground") or {}).get("name")) if done.returncode == 0 else None

    def ready(self, block):
        """Wait until the OMP in a block takes a prompt; its row, None when it did not get there.

        OMP is up once its composer names the model (`no-model` before that).
        Without a window nothing tells, so it gets a few seconds.
        """
        started = time.monotonic()

        def up():
            agent = next((a for a in self.agents() if a["id"] == block), None)
            if not agent or agent["hibernated"]:
                return None
            if agent["window_open"]:
                return agent if agent["model"] not in (None, "no-model") else None
            return agent if self.front(agent) == "omp" and time.monotonic() - started > 8 else None

        return self.until(up, 40, 1)

    def until(self, check, seconds, pause=0.5):
        deadline = time.monotonic() + seconds
        while True:
            answer = check()
            if answer or time.monotonic() >= deadline:
                return answer
            time.sleep(pause)


class AskForm(html.parser.HTMLParser):
    """The form of OMP's `ask` as `questions`: each with its text and, to choose from, its options.

    The controls of one name are one question. Its text is what the form says
    since the question before, then the legend or the control's own label.
    """

    LINES = ("br", "div", "h1", "h2", "h3", "h4", "li", "p", "pre", "tr")

    def __init__(self, form):
        super().__init__()
        self.questions, self.named = [], {}
        self.said, self.legend = [], ""
        self.sinks = [self.said]  # the last one takes the text
        self.labelled = None  # the controls in the open <label>
        self.select, self.deck = None, ("yes", "no")
        self.feed(form)
        self.close()
        rest = self.words(self.said)
        if rest and self.questions:
            self.questions[-1]["question"] += "\n" + rest
        elif rest:
            self.questions.append({"question": rest, "options": []})

    @staticmethod
    def words(parts):
        lines = [" ".join(line.split()) for line in "".join(parts).split("\n")]
        return "\n".join(line for line in lines if line)

    def asks(self, name):
        """The question of this control name, begun when it is new."""
        if name not in self.named:
            text = [t for t in (self.words(self.said), self.legend) if t]
            self.said.clear()
            self.legend = ""
            self.named[name] = {"question": "\n".join(text), "options": []}
            self.questions.append(self.named[name])
        return self.named[name]

    def option(self, name, label, chosen):
        self.asks(name)["options"].append({"label": label, **({"recommended": True} if chosen else {})})

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        name = attrs.get("name") or ""
        if tag in self.LINES:
            self.sinks[-1].append("\n")
        elif tag == "img":
            self.sinks[-1].append(attrs.get("alt") or "")
        elif tag == "booldeck":
            self.deck = (attrs.get("yes") or "yes", attrs.get("no") or "no")
        elif tag in ("input", "select", "textarea"):
            kind = attrs.get("type") if tag == "input" else tag
            if kind == "hidden":
                return
            choice = kind in ("radio", "checkbox")
            self.asks(name)
            if self.labelled is not None:
                self.labelled.append((name, choice, "checked" in attrs))
            elif choice:
                self.option(name, attrs.get("value") or "", "checked" in attrs)
            if tag == "select":
                self.select = name
        if tag in ("legend", "label", "option", "card", "textarea"):
            self.sinks.append([])
            if tag == "label":
                self.labelled = []
            elif tag == "option":
                self.chosen = "selected" in attrs
            elif tag == "card":
                self.card = name

    def handle_endtag(self, tag):
        if tag == "fieldset":
            self.legend = ""
        if tag not in ("legend", "label", "option", "card", "textarea") or len(self.sinks) < 2:
            return
        text = self.words(self.sinks.pop())
        if tag == "legend":
            self.legend = text
        elif tag == "label":
            for name, choice, chosen in self.labelled or ():
                if choice:
                    self.option(name, text, chosen)
                elif text:
                    asked = self.asks(name)
                    asked["question"] = "\n".join(t for t in (asked["question"], text) if t)
            if not self.labelled:
                self.said.append("\n" + text + "\n")
            self.labelled = None
        elif tag == "option" and self.select is not None:
            self.option(self.select, text, self.chosen)
        elif tag == "card":
            self.asks(self.card)["question"] += ("\n" if self.asks(self.card)["question"] else "") + text
            for answer in self.deck:
                self.option(self.card, answer, False)

    def handle_data(self, data):
        self.sinks[-1].append(re.sub(r"\s", " ", data))


def owned(machine, change=None):
    """The blocks Hermes started on a machine, by id; `change` edits them."""
    os.makedirs(LOG_DIR, mode=0o700, exist_ok=True)
    path = os.path.join(LOG_DIR, "tern.json")
    with open(path + ".lock", "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            with open(path) as f:
                notes = json.load(f)
        except FileNotFoundError:
            notes = {}
        mine = notes.setdefault(machine, {})
        if change:
            change(mine)
            with open(path + ".new", "w") as f:
                json.dump(notes, f, ensure_ascii=False)
            os.replace(path + ".new", path)
        return mine


def tern_text(text, argv):
    """What may be typed: anything but terminal controls."""
    if not text.strip() or re.search(r"[\x00-\x08\x0b-\x1f\x7f-\x9f]", text):
        deny("expected text without control characters", argv)


def tern_new(tern, options, words):
    """Open a tab with OMP and wait until it takes a prompt; its row."""
    argv = tern.argv
    if words[0] != "omp":
        deny("only omp may be started: %s" % words[0][:80], argv)
    if len(words) > 1:
        deny("omp takes no arguments here: send its prompt with `tern send`", argv)
    name, session, cwd = options.get("--name"), options.get("--session", "Hermes"), options.get("--cwd")
    if name is not None and (not TERMINAL.fullmatch(name) or name.isdigit()):
        deny("not a name (1-32 of a-z 0-9 - _ ., not a number): %s" % name[:80], argv)
    if not TERN_SESSION.fullmatch(session) or session.isdigit():
        deny("not a session name: %s" % session[:80], argv)
    if cwd is None:
        deny("usage: tern %s" % TERN_ALLOWED["new"][0], argv)
    if not os.path.isabs(cwd) or re.search(r"[\x00-\x1f]", cwd):
        deny("--cwd must be a folder given from /: %s" % cwd[:200], argv)
    # Resolved where it is, so a link in the home directory cannot lead out of it.
    places = tern.run("sh", "-c", 'cd "$HOME" && pwd -P && cd -- "$1" && pwd -P', "sh", cwd).stdout.splitlines()
    if len(places) != 2 or os.path.commonpath(places) != places[0]:
        deny("--cwd must be an existing folder in the home directory: %s" % cwd[:200], argv)
    windows = tern.windows()
    if name and name in [a["name"] for a in tern.agents()]:
        deny("an agent is already called %s" % name, argv)
    log_call(argv)
    launch = ["--cwd=" + places[1], "--json", "--", tern.omp]
    if "--read-only" in options:
        launch += TERN_READ_ONLY
    at = [(key, s["id"]) for key, w in windows.items() for s in w["sessions"] if s["name"] == session]
    if at:
        made = tern.ask("new", "tab", str(at[0][1]), "--window=" + at[0][0], *launch)
    else:
        made = tern.ask("new", "session", session, *launch)
    block = json.loads(made)["block"]
    key = at[0][0] if at else ""

    def row():
        return next((a for a in tern.agents() if a["id"] == block), None)

    agent = tern.ready(block)
    if name:
        tern.tern("rename", str(block), name, "--window=" + key)
    note = {"name": name, "cwd": places[1], "started": time.time(), "conversation": (agent or {}).get("conversation")}
    owned(tern.machine, lambda mine: mine.update({str(block): note}))
    return row() or {"id": block, "machine": tern.machine, "name": name, "state": "unknown"}


def tern_send(tern, agent, text, force):
    """Paste, Enter, and a look whether the message arrived."""
    argv, own = tern.argv, agent["started_by_hermes"]
    tern_text(text, argv)
    if not force and agent["state"] != "idle":
        deny("an idle OMP is required, this one is %s" % agent["state"], argv)
    if not force and not own and not agent["hibernated"] and agent["quiet_seconds"] < TERN_QUIET:
        deny("Tom may be typing there: no prompt before %d quiet seconds" % TERN_QUIET, argv)
    block, window = str(agent["id"]), "--window=" + agent["window"]
    if agent["hibernated"]:
        tern.ask("wake", block, window)
        agent = tern.ready(agent["id"]) or tern.find(block)
    front = tern.front(agent)
    if front != "omp":
        deny("omp is not the program in front of %s: %s" % (block, front or "none known"), argv)

    wanted = " ".join(text.split())

    def said():
        """What the user said there so far; on the screen alone (no window), how often this text stands there."""
        messages = tern.messages(agent)
        if messages is None:
            return [wanted] * " ".join(tern.screen(agent, "--scrollback").split()).count(wanted)
        return [" ".join(m["text"].split()) for m in messages if m["role"] == "user"]

    before = said()
    log_call(argv)
    tern.ask("send", block, "paste", window, "--", text)
    time.sleep(0.5)
    tern.ask("send", block, "keys", "Enter", window)

    def arrived():
        now = said()
        return now[-1:] if len(now) > len(before) and wanted in now[-1] else None

    message = tern.until(arrived, 5)
    if not message and not force and tern.find(block)["state"] == "idle":
        tern.ask("send", block, "keys", "Enter", window)
        # An OMP that just started takes its first prompt up to half a minute later.
        message = tern.until(arrived, 8 if before else 45)
    now = tern.find(block)
    answer = {"id": agent["id"], "machine": tern.machine, "delivered": bool(message), "state": now["state"]}
    if message:
        answer["as_sent"] = message[0] == wanted
    elif now["state"] == "working":
        answer["delivered"] = None  # taken up or queued; the conversation does not show it yet
    print(json.dumps(answer, ensure_ascii=False))
    sys.exit(TERN_UNCONFIRMED if answer["delivered"] is False else 0)


def tern_command(argv):
    """Check a Tern command, whose first word is `tern`, and carry it out."""
    if len(argv) < 2 or argv[1] not in TERN_ALLOWED:
        deny("not allowed: %s" % " ".join(argv[:2])[:80], argv)
    verb = argv[1]
    usage, allowed, least, most = TERN_ALLOWED[verb]
    flags, words = core_words(argv, {**allowed, "--on": True, "--json": False})
    options = dict(flags)
    if len(words) < least or (most is not None and len(words) > most):
        deny("usage: tern %s [--on nixos|macos|terka]" % usage, argv)
    machine = options.get("--on", "nixos")
    if machine not in TERN_MACHINES:
        deny("no such machine: %s" % machine[:80], argv)
    for flag, most_of in (("--last", 1000), ("--timeout", 3600)):
        if flag in options and not (re.fullmatch(r"[0-9]{1,4}", options[flag]) and 1 <= int(options[flag]) <= most_of):
            deny("%s takes a number from 1 to %d" % (flag, most_of), argv)
    if verb not in ("status", "agents", "new") and not (TERN_BLOCK.fullmatch(words[0]) or TERMINAL.fullmatch(words[0])):
        deny("not an agent: %s" % words[0][:80], argv)
    tern = Tern(machine, argv)

    def show(answer):
        print(json.dumps(answer, ensure_ascii=False))

    if verb == "new":
        return show(tern_new(tern, options, words))
    if verb == "status":
        log_call(argv)
        version = tern.ask("--version").split()
        clients = [c for w in tern.windows().values() for c in w["clients"]]
        windows = {c["window"] for c in clients if c.get("kind") == "window"}
        return show({"machine": machine, "running": True, "version": version[1], "windows": len(windows)})
    if verb == "agents":
        log_call(argv)
        # The whole message is in `get` and `read`.
        return show({"agents": [{**a, "last_message": (a["last_message"] or "")[:300] or None} for a in tern.agents()]})
    agent = tern.find(words[0])
    if verb in TERN_OWN and not agent["started_by_hermes"]:
        deny("not an agent Hermes started: %s" % words[0], argv)
    block, window = str(agent["id"]), "--window=" + agent["window"]
    if verb == "send":
        return tern_send(tern, agent, words[1], "--force" in options)
    if verb == "keys":
        for key in words[1:]:
            if not TERN_KEY.fullmatch(key):
                deny("not a key (Enter, Down, Escape, Ctrl+c, a): %s" % key[:80], argv)
        if tern.front(agent) != "omp":
            deny("omp is not the program in front of %s" % block, argv)
        log_call(argv)
        tern.ask("send", block, "keys", *words[1:], window)
        return show({"id": agent["id"], "machine": machine, "keys": words[1:]})
    log_call(argv)
    if verb == "get":
        return show({**agent, "question": tern.question(agent)})
    if verb == "close":
        tern.ask("close", block, window)
        owned(machine, lambda mine: mine.pop(block, None))
        return show({"id": agent["id"], "machine": machine, "closed": True})
    if verb == "screen":
        return show({"id": agent["id"], "machine": machine, "state": agent["state"], "text": tern.screen(agent)})
    if verb == "read":
        messages = tern.messages(agent, int(options.get("--last", 20)))
        answer = {"id": agent["id"], "machine": machine, "state": agent["state"], "messages": messages}
        if not messages:  # no window tells, or a sleeping agent, whose screen is kept
            answer["text"] = tern.screen(agent, "--scrollback")
        return show(answer)
    # wait
    seconds = int(options.get("--timeout", 60))
    ended = tern.until(lambda: next((a for a in [tern.find(block)] if a["state"] != "working"), None), seconds, 3)
    now = ended or tern.find(block)
    show({**now, "timed_out": not ended, "question": tern.question(now)})
    sys.exit(0 if ended else 124)


def main():
    raw = os.environ.get("SSH_ORIGINAL_COMMAND", "")
    try:
        argv = shlex.split(raw)
    except ValueError as e:
        deny("unparsable command: %s" % e, [raw[:200]])
    if argv[:1] in (["herdr-core"], ["hc"]):
        return core(argv)
    if argv[:1] == ["tern"]:
        return tern_command(argv)
    if argv[:1] == ["herdr"]:
        argv = argv[1:]
    if len(argv) < 2:
        deny("usage: herdr <group> <verb> ...", argv)
    group, verb = argv[0], argv[1]
    if verb not in ALLOWED.get(group, ()):
        deny("not allowed: %s %s" % (group, verb), argv)
    # Flags are checked only up to `--`: what follows `agent start ... --`
    # goes to the agent executable itself.
    head = argv[: argv.index("--")] if "--" in argv else argv
    for arg in head:
        if arg.split("=", 1)[0] in FORBIDDEN_FLAGS:
            deny("flag not allowed: %s" % arg, argv)

    log_call(argv)

    env = {k: v for k, v in os.environ.items() if not k.startswith("HERDR_")}
    env.setdefault("XDG_RUNTIME_DIR", "/run/user/%d" % os.getuid())
    os.execve(HERDR, [HERDR] + argv, env)


if __name__ == "__main__":
    main()
