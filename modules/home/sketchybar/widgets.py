#!/usr/bin/env python3
"""SketchyBar plugin behind the macOS status island.

One script serves every widget so the bar items stay thin: SketchyBar runs
`widgets.py <widget>` on each item's schedule (routine, click, subscribed
event) and this script shells out to the same backends the Quickshell bar uses
on Linux (`notion-todos`, `work-tasks`, `quickshell-timer`, `tern-agents`,
`herdr`, `omp`) and pushes the result back with `sketchybar --set`. Each run
also publishes what the widget's panel shows (see `publish`); bar-panel draws
it under the item and sends its actions back as `widgets.py <widget> <action>
...`.
"""

import json
import math
import os
import re
import socket
import subprocess
import sys
import time
import unicodedata
from datetime import date, datetime
from pathlib import Path

SKETCHYBAR = "@sketchybar@"
NOTION = "@notion@"
WORK = "@work@"  # empty when work tasks are disabled
WORK_LABEL = "@workLabel@"
TIMER = "@timer@"
HERDR = "@herdr@"
HERDR_VIEW = "@herdrView@"
HC = "@hc@"  # empty when the Herdr app is disabled
HERDR_APP = "@herdrApp@"
TERN = "@tern@"  # empty when Tern is disabled
TERN_AGENTS = "@ternAgents@"
OMP = "@omp@"
# <provider>-<tone>.png for every provider id and COLOR key: SketchyBar cannot
# tint images, so the logos are pre-rendered in each status colour.
LOGO_DIR = "@logoDir@"
AEROSPACE = "@aerospace@"  # empty when AeroSpace is disabled
# Written by the auto-upgrade launchd agent (modules/darwin/auto-upgrade).
UPGRADE_STATUS = "@upgradeStatus@"
UPGRADE_LOG = "@upgradeLog@"
# Written by the backup launchd daemons (modules/darwin/backup); empty when
# this Mac has no backup to warn about.
BACKUP_STATUS = "@backupStatus@"
BACKUP_LOG = "@backupLog@"
# bar-panel reads the panels' content from here.
PANEL_DIR = Path("@panelDir@")
COLOR = {
    "accent": "@accent@",
    "accentSurface": "@accentSurface@",
    "surface": "@surface@",
    "muted": "@muted@",
    "subdued": "@subdued@",
    "text": "@text@",
}

# Must match the space.* items in sketchybarrc and the AeroSpace bindings.
WORKSPACES = [str(number) for number in range(1, 11)] + ["S"]

AI_SLOTS = 4
AI_PROVIDERS = {"openai-codex": ("Codex", ["7d"]), "anthropic": ("Claude", ["5h", "7d"])}

ICON_CHECK = "\U000f012c"
ICON_CLOSE = "\U000f0156"
ICON_TIMER = "\U000f051b"
ICON_BRIEFCASE = "\uf0b1"
ICON_CLOCK = "\U000f0954"
ICON_CALENDAR = "\U000f00ed"
ICON_PAUSE = "\U000f03e4"
ICON_PLAY = "\U000f040a"
ICON_CONSOLE = "\U000f018d"
ICON_FILE = "\U000f0219"
ICON_BATTERY = ["\U000f008e"] + [chr(0xF007A + step) for step in range(9)] + ["\U000f0079"]
ICON_BATTERY_CHARGING = "\U000f0084"
ICON_ALERT = "\U000f0026"

CACHE_DIR = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "sketchybar-bar"


# --- sketchybar plumbing -----------------------------------------------------


def sketchybar(*args: str) -> None:
    subprocess.run([SKETCHYBAR, *args], stdout=subprocess.DEVNULL, check=False)


def query(name: str) -> dict:
    result = subprocess.run([SKETCHYBAR, "--query", name], capture_output=True, text=True, check=False)
    try:
        return json.loads(result.stdout)
    except json.JSONDecodeError:
        return {}


class ActionFailed(Exception):
    """An action from a panel failed; the panel shows the message."""


def publish(widget: str, model: dict) -> None:
    """Leave the content of `widget`'s panel where bar-panel reads it.

    panel.html lists the fields of a model. An open panel redraws when its
    file changes, so an unchanged model is not written again.
    """
    text = json.dumps(model, ensure_ascii=False, separators=(",", ":"))
    path = PANEL_DIR / f"{widget}.json"
    try:
        if path.read_text() == text:
            return
    except FileNotFoundError:
        PANEL_DIR.mkdir(mode=0o700, parents=True, exist_ok=True)
    # The schedule and a panel's action can publish the same widget at once.
    unfinished = PANEL_DIR / f".{widget}.{os.getpid()}"
    unfinished.write_text(text)
    unfinished.replace(path)


def notify(title: str, body: str, sound: bool = False) -> None:
    script = f'display notification {applescript(body)} with title {applescript(title)}'
    if sound:
        script += ' sound name "Glass"'
    subprocess.run(["/usr/bin/osascript", "-e", script], check=False)


def applescript(text: str) -> str:
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'


def run_json(command: list[str], timeout: int = 45) -> dict | None:
    try:
        result = subprocess.run(command, capture_output=True, text=True, timeout=timeout, check=False)
    except (OSError, subprocess.TimeoutExpired) as error:
        print(f"{command[0]}: {error}", file=sys.stderr)
        return None
    if result.returncode != 0:
        print(result.stderr.strip(), file=sys.stderr)
        return None
    try:
        return json.loads(result.stdout)
    except json.JSONDecodeError:
        return None


def act(command: list[str], timeout: int = 45) -> dict:
    """Run a backend command for a panel; its error message goes to the panel."""
    try:
        result = subprocess.run(command, capture_output=True, text=True, timeout=timeout, check=False)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise ActionFailed(str(error)) from error
    if result.returncode != 0:
        raise ActionFailed(result.stderr.strip())
    return json.loads(result.stdout)


def detach(command: list[str]) -> None:
    subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)


def open_url(url: str) -> None:
    if url:
        detach(["/usr/bin/open", url])


def cache_path(name: str) -> Path:
    CACHE_DIR.mkdir(mode=0o700, parents=True, exist_ok=True)
    return CACHE_DIR / name


def read_cache(name: str) -> dict | None:
    try:
        return json.loads(cache_path(name).read_text())
    except (FileNotFoundError, json.JSONDecodeError):
        return None


def write_cache(name: str, payload: dict) -> None:
    cache_path(name).write_text(json.dumps(payload, separators=(",", ":")))


def format_duration(minutes: int) -> str:
    """Compact reset countdown, mirroring the Quickshell bar (no spaces)."""
    minutes = max(0, minutes)
    days, rest = divmod(minutes, 1440)
    hours, mins = divmod(rest, 60)
    if days:
        return f"{days}d{hours}h"
    if hours:
        return f"{hours}h{mins:02d}m"
    return f"{mins}m"


def format_remaining(milliseconds: int) -> str:
    seconds = max(0, math.ceil(milliseconds / 1000))
    hours, rest = divmod(seconds, 3600)
    minutes, secs = divmod(rest, 60)
    if hours:
        return f"{hours}:{minutes:02d}:{secs:02d}"
    return f"{minutes}:{secs:02d}"


def show(name: str, visible: bool, *settings: str) -> None:
    sketchybar("--set", name, f"drawing={'on' if visible else 'off'}", *settings)


# --- AeroSpace workspace strip -----------------------------------------------


def aerospace_lines(*args: str) -> list[list[str]]:
    result = subprocess.run([AEROSPACE, *args], capture_output=True, text=True, timeout=10, check=False)
    if result.returncode != 0:
        return []
    return [line.split("\t") for line in result.stdout.splitlines() if line]


def spaces(args: list[str]) -> None:
    """Show each monitor's occupied or visible workspaces, like WorkspaceStrip.qml."""
    if args[:1] == ["click"]:
        subprocess.run([AEROSPACE, "workspace", os.environ.get("NAME", "").removeprefix("space.")], check=False)
    if not AEROSPACE:
        sketchybar(*[arg for name in WORKSPACES for arg in ("--set", f"space.{name}", "drawing=off")],
                   "--set", "sep.front_app", "drawing=off")
        return
    workspaces = aerospace_lines(
        "list-workspaces", "--monitor", "all",
        "--format", "%{workspace}%{tab}%{monitor-appkit-nsscreen-screens-id}%{tab}%{workspace-is-visible}",
    )
    if not workspaces:
        # AeroSpace always lists its workspaces, so an empty answer means it
        # is not reachable (e.g. restarting during an upgrade). Keep the strip
        # as it is; the 5s routine run in sketchybarrc redraws it once it is.
        return
    occupied = {line[0] for line in aerospace_lines("list-workspaces", "--monitor", "all", "--empty", "no")}
    state = {line[0]: (line[1], line[2] == "true") for line in workspaces if len(line) == 3}

    commands = []
    for name in WORKSPACES:
        item = f"space.{name}"
        display, visible = state.get(name, ("", False))
        if not display or not (visible or name in occupied):
            commands += ["--set", item, "drawing=off"]
            continue
        commands += [
            "--set", item, "drawing=on", f"display={display}",
            f"background.drawing={'on' if visible else 'off'}",
            f"icon.color={COLOR['accent'] if visible else COLOR['subdued']}",
        ]
    commands += ["--set", "sep.front_app", f"drawing={'on' if state else 'off'}"]

    # DesktopBar.qml's singleWindowMode: one tiled window on the focused
    # workspace turns the bar solid black and flattens both islands into it.
    # SketchyBar has one bar for all displays, so the focused monitor decides.
    # Only tiling layouts count: floating windows and macOS-native ones
    # (hidden apps, minimized, native fullscreen) report "floating" or a
    # "macos_native_*" layout.
    tiled = [line for line in aerospace_lines("list-windows", "--workspace", "focused", "--format", "%{window-layout}")
             if line[0] != "floating" and not line[0].startswith("macos_native")]
    single = len(tiled) == 1
    # Only touch the bar and islands when the mode flips: these handlers run
    # on every focus change.
    current = int(str(query("bar").get("color", "0x0")), 16)
    if (current == 0xFF000000) == single:
        sketchybar(*commands)
        return
    # AeroSpace tiles at y=38 pt on the notched display. Only the opaque bar
    # overlaps the first point of the window to cover the macOS hairline.
    commands += [
        "--bar", f"color={'0xff000000' if single else '0x00000000'}",
        f"notch_display_height={39 if single else 38}",
    ]
    for island in ("workspace", "status"):
        commands += [
            "--set", island,
            f"background.color={'0x00000000' if single else COLOR['surface']}",
            f"background.border_width={0 if single else 1}",
            f"background.corner_radius={0 if single else 8}",
        ]
    sketchybar(*commands)


# --- front app / clock / battery ---------------------------------------------


def front_app(args: list[str]) -> None:
    name = os.environ.get("INFO", "")
    if not name:
        # Routine and startup runs have no $INFO. lsappinfo needs no Automation
        # permission, unlike asking System Events through osascript; its first
        # line is `"<display name>" ASN:...`.
        front = subprocess.run(["/usr/bin/lsappinfo", "front"], capture_output=True, text=True, check=False).stdout.strip()
        info = subprocess.run(["/usr/bin/lsappinfo", "info", "-only", "name", front],
                              capture_output=True, text=True, check=False).stdout
        match = re.match(r'"(.+?)" ASN:', info)
        name = match.group(1) if match else ""
    if name:
        # A failed lookup keeps the previous name instead of blanking it.
        sketchybar("--set", "front_app", f"label={name}")


def clock(args: list[str]) -> None:
    now = datetime.now()
    sketchybar("--set", "clock", f"label={ICON_CLOCK} {now:%H:%M}  {ICON_CALENDAR} {now:%a %-d %b}")
    publish("clock", {"title": f"{now:%A, %-d %B %Y}"})


def battery(args: list[str]) -> None:
    result = subprocess.run(["/usr/bin/pmset", "-g", "batt"], capture_output=True, text=True, check=False)
    # The state between the percentage and the next `;` is lowercase
    # ("charging", "discharging", "charged") or "AC attached" while the
    # battery is held on the charger, which the old [a-z ] pattern rejected.
    match = re.search(r"(\d+)%;\s*([^;]+);", result.stdout)
    if not match:
        return
    percent = int(match.group(1))
    state = match.group(2).strip()
    charging = state in ("charging", "finishing charge", "charged") or "AC Power" in result.stdout
    icon = ICON_BATTERY_CHARGING if charging else ICON_BATTERY[min(10, round(percent / 10))]
    color = COLOR["muted"] if percent <= 15 and not charging else COLOR["text"]
    show("battery", True, f"label={icon} {percent}%", f"label.color={color}")


# --- herdr -------------------------------------------------------------------

# The π item counts both Herdrs and Tern, as the Quickshell bar does: the TUI's
# server, the Herdr app's herdr-core and Tern, each while it runs. macOS has no
# runtime directory, so herdr-core keeps its socket with its state.
CORE_SOCKET = Path(os.environ.get("XDG_STATE_HOME") or Path.home() / ".local/state") / "herdr-core/default/default.sock"


def app_terminals() -> list[dict] | None:
    """The Herdr app's live terminals, or None while its herdr-core is not running.

    `hc` starts herdr-core when none runs, and a starting core brings back
    every kept terminal, whose OMP sessions herdr-omp-resume then reopens.
    The bar only looks: it asks a core that already answers on its socket.
    """
    if not HC:
        return None
    try:
        with socket.socket(socket.AF_UNIX) as probe:
            probe.settimeout(2)
            probe.connect(str(CORE_SOCKET))
    except OSError:
        return None
    payload = run_json([HC, "ls", "--json"], timeout=10)
    return None if payload is None else payload.get("terminals") or []


def tern_agents() -> list[dict] | None:
    """Tern's agents, or None while it is not running."""
    return run_json([TERN_AGENTS, "--list"], timeout=10) if TERN_AGENTS else None


OPEN_HERDR_APP = ["/usr/bin/open", "-b", "dev.herdr.app"]
OPEN_TERN = ["/usr/bin/open", "-b", "so.stencil.tern"]


def show_in_app(open_app: list[str], focus: list[str]) -> None:
    """Bring an app forward and show one of its agents.

    The app comes first: with its window closed nothing answers `focus`, and
    the agent asked for would be lost. A Herdr window that has just opened
    refuses for about a second more, until it has loaded the terminals
    (measured from a cold start: no window at 0 s, "no running terminal" at
    0.6 s, shown at 1.3 s), so the request is repeated until it is taken.
    """
    subprocess.run(open_app, check=False)
    deadline = time.monotonic() + 10
    while True:
        try:
            shown = subprocess.run(focus, capture_output=True, timeout=10, check=False).returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            shown = False
        if shown or time.monotonic() >= deadline:
            return
        time.sleep(0.3)


# The panel's sections, most urgent first: (state, heading, tone).
AGENT_SECTIONS = (
    ("blocked", "Waiting for you", "muted"),
    ("working", "Working", "accent"),
    ("unread", "Finished, not seen yet", "text"),
    ("idle", "Idle", "subdued"),
    ("terminal", "Terminals", "subdued"),
)
# What each program calls those states. A Herdr terminal that reports an error
# waits for the user as a blocked one does; "done" is Herdr's word for a
# finished agent nobody has looked at.
AGENT_STATES = {
    "blocked": "blocked",
    "error": "blocked",
    "waiting_input": "blocked",
    "working": "working",
    "done": "unread",
    "idle": "idle",
}


def short_path(path: str) -> str:
    """A path with this or another machine's home folder as ~."""
    return re.sub(r"^/(?:Users|home)/[^/]+", "~", path)


def agent_row(state: str, title: str, path: str, place: str, command: list[str]) -> dict:
    # Tern's titles start with the icon the agent picked for its thread.
    icon = "π"
    if title and unicodedata.category(title[0]) == "Co":
        icon, title = title[0], title[1:].strip()
    row = {
        "id": " ".join(command),
        "icon": ICON_CONSOLE if state == "terminal" else icon,
        "title": title,
        "detail": short_path(path),
        "meta": place,
        "command": command,
        "closes": True,
    }
    if state == "terminal":
        row["hidden"] = True
    return row


def herdr(args: list[str]) -> None:
    if args[:1] == ["pane"]:
        detach([HERDR_VIEW, args[1]])
        return
    if args[:1] == ["terminal"]:
        show_in_app(OPEN_HERDR_APP, [HERDR_APP, "do", "agent.focus", "--terminal", args[1]])
        return
    if args[:1] == ["tern"]:
        show_in_app(OPEN_TERN, [TERN, "focus", "--window", args[1], args[2]])
        return

    payload = run_json([HERDR, "api", "snapshot"], timeout=10)
    snapshot = (payload or {}).get("result", {}).get("snapshot")
    terminals = app_terminals()
    tern = tern_agents()
    if snapshot is None and terminals is None and tern is None:
        sketchybar("--set", "herdr", "label=π –", f"label.color={COLOR['subdued']}")
        publish("herdr", {"title": "Agents", "empty": "Neither Herdr nor Tern is running"})
        return

    agents = []  # (state, row)
    for pane in (snapshot or {}).get("panes") or []:
        pane_id = pane.get("pane_id", "")
        state = AGENT_STATES.get(pane.get("agent_status"), "terminal")
        title = pane.get("terminal_title_stripped") or pane.get("terminal_title") or pane.get("agent") or pane_id
        agents.append((state, agent_row(state, title, pane.get("cwd") or "", "Herdr", ["herdr", "pane", pane_id])))
    for terminal in terminals or []:
        address = terminal.get("address", "")
        # A terminal is an agent once its program reports a status.
        state = AGENT_STATES.get(terminal.get("status"), "terminal")
        title = terminal.get("name") or terminal.get("where") or address
        # A terminal on another machine is addressed as machine/t7.
        place = " on ".join(filter(None, ["Herdr app", address.rpartition("/")[0]]))
        agents.append((state, agent_row(state, title, terminal.get("cwd") or "", place, ["herdr", "terminal", address])))
    for agent in tern or []:
        state = AGENT_STATES.get(agent["state"], "idle")
        if state == "idle" and agent["alert"]:
            state = "unread"
        place = "Tern, remote" if agent["host"] else "Tern"
        command = ["herdr", "tern", agent["window"], str(agent["pane"])]
        agents.append((state, agent_row(state, agent["title"], agent["cwd"], place, command)))

    count = {state: sum(1 for found, _ in agents if found == state) for state, _, _ in AGENT_SECTIONS}
    working, blocked = count["working"], count["blocked"]
    label = f"π {working}  {ICON_CLOSE} {blocked}" if blocked else f"π {working}"
    color = COLOR["muted"] if blocked else COLOR["accent"] if working else COLOR["subdued"]
    sketchybar("--set", "herdr", f"label={label}", f"label.color={color}")

    sections = []
    for state, heading, tone in AGENT_SECTIONS:
        rows = [{**row, "tone": tone} for found, row in agents if found == state]
        if rows:
            sections.append({"title": heading, "note": str(len(rows)), "tone": tone, "rows": rows})
    model = {
        "title": "Agents",
        "wide": True,
        "search": "Search agents and terminals",
        "sections": sections,
        "empty": "No agents",
    }
    if count["terminal"]:
        plural = "" if count["terminal"] == 1 else "s"
        model["footer"] = f"Search also finds {count['terminal']} terminal{plural} without an agent"
    publish("herdr", model)


# --- timers ------------------------------------------------------------------


def timers(args: list[str]) -> None:
    if args:  # add, pause, resume or cancel, as the backend names them
        act([TIMER, *args], timeout=10)
    # `tick` also sweeps expired timers.
    snapshot = run_json([TIMER, "tick"], timeout=10)
    if snapshot is None:
        sketchybar("--set", "timers", f"label={ICON_TIMER} !", f"label.color={COLOR['muted']}")
        return
    for expired in snapshot["expired"]:
        notify("Timer finished", expired["name"], sound=True)
    now = snapshot["now"]
    active = snapshot["timers"]
    running = [t for t in active if not t["paused"]]
    if running:
        head = running[0]
        label = f"{ICON_TIMER} {format_remaining(head['deadlineMs'] - now)}"
        if len(active) > 1:
            label += f" +{len(active) - 1}"
        color = COLOR["accent"]
    else:
        label, color = ICON_TIMER, COLOR["subdued"]
    sketchybar("--set", "timers", f"label={label}", f"label.color={color}")

    rows = []
    for timer in active:
        paused = timer["paused"]
        toggle = (
            {"icon": ICON_PLAY, "label": "Resume", "command": ["timers", "resume", timer["id"]]}
            if paused
            else {"icon": ICON_PAUSE, "label": "Pause", "command": ["timers", "pause", timer["id"]]}
        )
        cancel = {"icon": ICON_CLOSE, "label": "Cancel", "tone": "muted", "command": ["timers", "cancel", timer["id"]]}
        remaining = format_remaining(timer["remainingMs"])
        rows.append(
            {
                "id": timer["id"],
                "title": timer["name"],
                "detail": f"{remaining}, paused" if paused else remaining,
                "detailTone": "subdued" if paused else "accent",
                "buttons": [toggle, cancel],
            }
        )
    publish(
        "timers",
        {
            "title": "Timers",
            "status": f"{len(active)} active" if active else "",
            "input": {
                "placeholder": "20m pasta",
                "button": "Add",
                "command": ["timers", "add"],
                "presets": ["5m", "10m", "25m", "1h"],
            },
            "sections": [{"rows": rows}],
            "empty": "No active timers",
        },
    )


# --- AI usage ----------------------------------------------------------------


def ai_accounts(payload: dict) -> list[dict]:
    accounts = []
    for index, report in enumerate(payload.get("reports") or []):
        provider = report.get("provider")
        if provider not in AI_PROVIDERS:
            continue
        limits = [
            limit
            for limit in report.get("limits") or []
            if isinstance((limit.get("amount") or {}).get("remaining"), (int, float))
        ]
        if not limits:
            continue
        metadata = report.get("metadata") or {}
        accounts.append(
            {
                "provider": provider,
                "email": metadata.get("email") or "",
                "key": f"{provider}:{metadata.get('accountId') or metadata.get('email') or index}",
                "limits": limits,
            }
        )
    order = list(AI_PROVIDERS)
    accounts.sort(key=lambda account: (order.index(account["provider"]), account["email"]))
    return accounts


def ai_window(account: dict, window_id: str) -> dict:
    for limit in account["limits"]:
        scope = limit.get("scope") or {}
        if scope.get("windowId") == window_id and not scope.get("tier") and not scope.get("modelId"):
            return {"remaining": limit["amount"]["remaining"], "resetsAt": (limit.get("window") or {}).get("resetsAt")}
    return {"remaining": None, "resetsAt": None}


def ai_tone(remaining: float | None) -> str:
    if remaining is None:
        return "subdued"
    if remaining <= 10:
        return "muted"
    if remaining <= 25:
        return "accent"
    return "text"


def label_width(name: str) -> int:
    """Rendered width of an item whose label is its only content."""
    rects = query(name).get("bounding_rects") or {}
    return max((int(rect["size"][0]) for rect in rects.values()), default=0)


def stack_lines(slot: int, lines: list[tuple[str, str]]) -> None:
    """Draw one or two lines in the ai.N.top/ai.N.bot pair, left-aligned.

    SketchyBar labels are single-line, so the top line is a zero-width item
    anchored at the bottom item's right edge that draws leftward over it; both
    labels then get the wider of the two measured widths. The zero-width top
    item does not push the bottom one, so both carry the same 6pt gap to the
    separator and end at the same x.
    """
    top, bottom = f"ai.{slot}.top", f"ai.{slot}.bot"
    if len(lines) == 1:
        text, tone = lines[0]
        sketchybar(
            "--set", top, "drawing=off",
            "--set", bottom, "drawing=on", "padding_right=6", f"label={text}", f"label.color={COLOR[tone]}",
            "label.y_offset=0", "label.width=dynamic",
        )
        return
    (first, first_tone), (second, second_tone) = lines
    sketchybar(
        "--set", top, "drawing=on", "padding_right=6", f"label={first}", f"label.color={COLOR[first_tone]}",
        "label.y_offset=5", "label.width=dynamic",
        "--set", bottom, "drawing=on", "padding_right=6", f"label={second}", f"label.color={COLOR[second_tone]}",
        "label.y_offset=-5", "label.width=dynamic",
    )
    width = max(label_width(top), label_width(bottom))
    sketchybar("--set", top, f"label.width={width}", "--set", bottom, f"label.width={width}")


def ai_usage(args: list[str]) -> None:
    if args[:1] == ["refresh"]:
        subprocess.run([OMP, "usage", "invalidate"], capture_output=True, check=False)

    payload = run_json([OMP, "usage", "--json"], timeout=50)
    stale = payload is None
    if payload is None:
        payload = read_cache("ai-usage.json") or {}
    else:
        write_cache("ai-usage.json", payload)
    accounts = ai_accounts(payload)
    now = int(time.time() * 1000)
    generated = payload.get("generatedAt") or now

    for slot in range(AI_SLOTS):
        item = f"ai.{slot}"
        if slot >= len(accounts):
            sketchybar(*[arg for part in (item, f"{item}.top", f"{item}.bot") for arg in ("--set", part, "drawing=off")])
            continue
        account = accounts[slot]
        provider_label, windows = AI_PROVIDERS[account["provider"]]
        lines = []
        worst = None
        for window_id in windows:
            window = ai_window(account, window_id)
            icon = ICON_TIMER if window_id == "5h" else ICON_CALENDAR
            if window["remaining"] is None:
                lines.append([f"{icon} --", "subdued"])
            else:
                reset = format_duration((window["resetsAt"] - now) // 60_000) if window["resetsAt"] else "--"
                lines.append([f"{icon} {round(window['remaining'])}% {reset}", ai_tone(window["remaining"])])
                worst = window["remaining"] if worst is None else min(worst, window["remaining"])
        if stale:
            lines[-1][0] += f" {ICON_CLOSE}"
        show(item, True, f"icon.background.image={LOGO_DIR}/{account['provider']}-{ai_tone(worst)}.png")
        stack_lines(slot, [tuple(line) for line in lines])

    sections = []
    for account in accounts:
        rows = []
        for limit in account["limits"]:
            resets_at = (limit.get("window") or {}).get("resetsAt")
            if resets_at:
                when = datetime.fromtimestamp(resets_at / 1000)
                detail = f"Resets in {format_duration((resets_at - now) // 60_000)}, {when:%a %-d %b %H:%M}"
            else:
                detail = "No reset time reported"
            remaining = limit["amount"]["remaining"]
            label = limit.get("label", "?")
            rows.append(
                {
                    "id": f"{account['key']} {limit.get('id', label)}",
                    "title": label,
                    "meta": f"{round(remaining)}% left",
                    "tone": ai_tone(remaining),
                    "fraction": min(1, max(0, remaining / 100)),
                    "detail": detail,
                }
            )
        sections.append({"title": AI_PROVIDERS[account["provider"]][0], "note": account["email"], "tone": "text", "rows": rows})
    updated = f"{datetime.fromtimestamp(generated / 1000):%H:%M}"
    publish(
        "ai",
        {
            "title": "AI limits",
            "status": f"Not refreshed since {updated}" if stale else f"Updated {updated}",
            "tone": "muted" if stale else "subdued",
            "refresh": ["ai", "refresh"],
            "sections": sections,
            "empty": "No usage reported",
        },
    )


# --- Notion todos ------------------------------------------------------------


def todo_sort_key(item: dict) -> tuple:
    return (item.get("due") or "9999-99-99", (item.get("title") or "").lower())


def todo_row(item: dict, done: bool = False) -> dict:
    task = item.get("id", "")
    due = item.get("due") or ""
    row = {
        "id": task,
        "title": item.get("title") or "Untitled",
        "command": ["todos", "open", item.get("url", "")],
        "label": "Open in Notion",
        "closes": True,
        "tone": "subdued" if done else "muted" if item.get("overdue") else "accent",
        "check": (
            {"label": "Reopen", "command": ["todos", "reopen", task], "done": True}
            if done
            else {"label": "Complete", "command": ["todos", "complete", task]}
        ),
    }
    if item.get("overdue") and not done:
        row["detail"] = f"Due {date.fromisoformat(due[:10]):%a %-d %b}"
        row["detailTone"] = "muted"
    return row


def todos(args: list[str]) -> None:
    if args[:1] == ["open"]:
        open_url(args[1])
        return
    if args:  # create, complete or reopen, as the backend names them
        act([NOTION, *args])

    payload = run_json([NOTION, "list"]) or {"stale": True, "error": "notion-todos failed"}
    items = sorted(payload.get("items") or [], key=todo_sort_key)
    today = datetime.now().strftime("%Y-%m-%d")
    due_today = [item for item in items if not item.get("overdue")]
    overdue = [item for item in items if item.get("overdue")]
    today_count = sum(1 for item in items if item.get("due") == today)
    label = f"{ICON_CHECK} {today_count}  {ICON_CLOSE} {len(overdue)}" if overdue else f"{ICON_CHECK} {today_count}"
    color = COLOR["muted"] if overdue else COLOR["accent"] if today_count else COLOR["subdued"]
    sketchybar("--set", "todos", f"label={label}", f"label.color={color}")

    done = payload.get("completedToday") or []
    model = {
        "title": "Tasks",
        "input": {"placeholder": "Call the vet @fri !high", "button": "Add", "command": ["todos", "create"]},
        "sections": [
            {"title": "Overdue", "note": str(len(overdue)), "tone": "muted", "rows": [todo_row(item) for item in overdue]},
            {"title": "Today", "note": str(len(due_today)), "tone": "text", "rows": [todo_row(item) for item in due_today]},
            {"title": "Done today", "note": str(len(done)), "rows": [todo_row(item, done=True) for item in done]},
        ],
        "empty": "Nothing due today",
        "refresh": ["todos"],
    }
    if payload.get("stale"):
        model["lines"] = [{"text": f"Notion did not answer: {payload.get('error') or 'waiting for refresh'}", "tone": "muted"}]
    publish("todos", model)


# --- work tasks --------------------------------------------------------------


def work(args: list[str]) -> None:
    if not WORK:
        show("work", False)
        show("sep.work", False)
        return
    if args[:1] == ["open"]:
        open_url(args[1])
        return

    payload = run_json([WORK, "list"], timeout=55) or {"items": [], "stale": True, "error": "work-tasks failed", "events": []}
    for event in payload.get("events") or []:
        if event.get("kind") == "assigned":
            notify("Assigned to you", event.get("title", ""))
    items = [item for item in payload.get("items") or [] if item.get("actionable")]
    stale = bool(payload.get("stale"))
    visible = bool(items)
    label = f"{ICON_BRIEFCASE} {len(items)}" + (" !" if stale else "")
    color = COLOR["muted"] if stale else COLOR["accent"]
    show("work", visible, f"label={label}", f"label.color={color}")
    show("sep.work", visible)

    model = {
        "title": WORK_LABEL,
        "status": f"{len(items)} assigned to you" if items else "",
        "refresh": ["work"],
        "sections": [
            {
                "rows": [
                    {
                        "id": item.get("id", ""),
                        "title": item.get("title", ""),
                        "detail": item.get("statusName", ""),
                        "command": ["work", "open", item.get("url", "")],
                        "label": f"Open in {WORK_LABEL}",
                        "closes": True,
                    }
                    for item in items
                ]
            }
        ],
        "empty": "No tasks assigned to you",
    }
    if stale:
        model["lines"] = [{"text": f"{WORK_LABEL} did not answer: {payload.get('error') or 'waiting for refresh'}", "tone": "muted"}]
    publish("work", model)


# --- warnings about scheduled jobs --------------------------------------------


def ago(timestamp: float, now: float) -> str:
    """Relative age, worded like UnitStatusService.qml."""
    if timestamp <= 0:
        return "never"
    minutes = int((now - timestamp) // 60)
    if minutes < 60:
        return f"{minutes} min ago"
    hours = minutes // 60
    if hours < 48:
        return f"{hours} h ago"
    return f"{hours // 24} days ago"


def boot_time() -> float:
    """When this Mac booted, in seconds since the epoch; 0 when unknown."""
    result = subprocess.run(["/usr/sbin/sysctl", "-n", "kern.boottime"], capture_output=True, text=True, check=False)
    match = re.search(r"\bsec = (\d+)", result.stdout)
    return float(match.group(1)) if match else 0.0


def revision_text(status: dict) -> str:
    """The commit a run was for, worded like UnitStatusService.qml.

    A record from before the recorders named one has no `revision` field and
    shows none; a null field means the run stopped before it resolved one.
    """
    if "revision" not in status:
        return ""
    revision = status["revision"]
    return f"revision {revision[:7]}" if isinstance(revision, str) and revision else "revision unknown"


def status_warning(
    item: str,
    args: list[str],
    *,
    status_path: str,
    log_path: str,
    title: str,
    stale_seconds: int,
    before_first_run: bool,
    missing_grace_seconds: int = 0,
) -> None:
    """A warning that stays hidden while a scheduled job is fine, as in the Quickshell bar.

    `item` names the bar item and is the word on it: `<item>` when the last run
    failed, `no <item>` when none has finished for `stale_seconds`. The job
    records each finished run in `status_path`; one that has never finished
    counts as stale only with `before_first_run`. Without it, a missing or
    unreadable record also shows `no <item>` once the Mac has been up for
    `missing_grace_seconds`, and stays hidden at 0.
    """
    if args[:1] == ["log"]:
        detach(["ghostty", "-e", "/usr/bin/less", "+G", log_path])
        return
    try:
        status = json.loads(Path(status_path).read_text())
    except (OSError, ValueError):
        status = {}  # no run has finished since the recorder was deployed
    now = time.time()
    finished = status.get("finishedAt") or 0
    failed = finished > 0 and status.get("result") != "success"
    stale = now - finished > stale_seconds if finished > 0 else before_first_run
    # Counted from boot: the job cannot report before the Mac is up, and this
    # script keeps no clock of its own between runs.
    booted = boot_time() if finished <= 0 and not stale and missing_grace_seconds > 0 else 0
    unreported = booted > 0 and now - booted > missing_grace_seconds
    visible = failed or stale or unreported
    revision = revision_text(status)

    # Retries fail the same way run after run; notify once per failure streak.
    notified = cache_path(f"{item}-notified")
    if failed and not notified.exists():
        notify(f"{title} failed", " · ".join(filter(None, [revision, status.get("error") or ""])))
        notified.touch()
    elif not failed:
        notified.unlink(missing_ok=True)

    label = f"{ICON_ALERT} {item}" if failed else f"{ICON_ALERT} no {item}"
    show(item, visible, f"label={label}", f"label.color={COLOR['muted']}")
    show(f"sep.{item}", visible)
    if not visible:
        return
    revision_suffix = f", {revision}" if revision else ""
    last_success = {"text": f"Last successful {item}: {ago(status.get('lastSuccessAt') or 0, now)}", "tone": "subdued"}
    if failed:
        heading = f"{title} failed"
        when = f"{ago(finished, now)}{revision_suffix}"
        lines = [{"text": status.get("error") or "No error was recorded"}, last_success]
    elif stale:
        heading = f"{title} has not run"
        when = f"Last run {ago(finished, now)}{revision_suffix}"
        lines = [last_success]
    else:
        heading = f"{title} has not reported"
        when = f"Booted {ago(booted, now)}"
        lines = [{"text": f"Skipped runs leave no record; their reason is in {log_path}"}]
    publish(
        item,
        {
            "title": heading,
            "lines": [{"text": when, "tone": "muted"}, *lines],
            "sections": [
                {
                    "rows": [
                        {"id": "log", "icon": ICON_FILE, "title": f"Open the {item} log", "command": [item, "log"], "closes": True}
                    ]
                }
            ],
        },
    )


def upgrade(args: list[str]) -> None:
    """The agent runs every 30 minutes; a day without a finished run means it
    has stalled, as on Linux. Runs it skips write no record, so having none at
    all two hours after boot means it has not got through a single one."""
    status_warning(
        "upgrade",
        args,
        status_path=UPGRADE_STATUS,
        log_path=UPGRADE_LOG,
        title="macOS auto-upgrade",
        stale_seconds=24 * 60 * 60,
        before_first_run=False,
        missing_grace_seconds=2 * 60 * 60,
    )


def backup(args: list[str]) -> None:
    """The backup only runs at home, so it may rightly skip days; a week
    without one, or none at all yet, is worth a warning."""
    if not BACKUP_STATUS:
        return
    status_warning(
        "backup",
        args,
        status_path=BACKUP_STATUS,
        log_path=BACKUP_LOG,
        title="Mac backup",
        stale_seconds=7 * 24 * 60 * 60,
        before_first_run=True,
    )


WIDGETS = {
    "spaces": spaces,
    "front_app": front_app,
    "clock": clock,
    "battery": battery,
    "herdr": herdr,
    "timers": timers,
    "ai": ai_usage,
    "todos": todos,
    "work": work,
    "upgrade": upgrade,
    "backup": backup,
}


def main() -> None:
    if len(sys.argv) < 2 or sys.argv[1] not in WIDGETS:
        print(f"usage: widgets.py {{{'|'.join(WIDGETS)}}} [action ...]", file=sys.stderr)
        sys.exit(2)
    try:
        WIDGETS[sys.argv[1]](sys.argv[2:])
    except ActionFailed as error:
        print(error, file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
