#!/usr/bin/env python3
"""SketchyBar plugin behind the macOS status island.

One script serves every widget so the bar items stay thin: SketchyBar runs
`widgets.py <widget>` on each item's schedule (routine, click, subscribed
event) and this script shells out to the same backends the Quickshell bar uses
on Linux (`notion-todos`, `work-tasks`, `quickshell-timer`, `tern-agents`,
`herdr`, `omp`) and pushes the result back with `sketchybar --set`. Popup rows
are rebuilt from the data while their popup is open, and row clicks come back
here as `widgets.py <widget> row ...`.
"""

import json
import math
import os
import re
import shlex
import socket
import subprocess
import sys
import time
from datetime import datetime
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
TERN_AGENTS = "@ternAgents@"  # empty when Tern is disabled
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
ICON_PLUS = "\U000f0415"
ICON_PAUSE = "\U000f03e4"
ICON_PLAY = "\U000f040a"
ICON_REFRESH = "\U000f0450"
ICON_BATTERY = ["\U000f008e"] + [chr(0xF007A + step) for step in range(9)] + ["\U000f0079"]
ICON_BATTERY_CHARGING = "\U000f0084"
ICON_ALERT = "\U000f0026"

CACHE_DIR = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "sketchybar-bar"
SELF = [sys.executable, os.path.abspath(__file__)]


# --- sketchybar plumbing -----------------------------------------------------


def sketchybar(*args: str) -> None:
    subprocess.run([SKETCHYBAR, *args], stdout=subprocess.DEVNULL, check=False)


def query(name: str) -> dict:
    result = subprocess.run([SKETCHYBAR, "--query", name], capture_output=True, text=True, check=False)
    try:
        return json.loads(result.stdout)
    except json.JSONDecodeError:
        return {}


def popup_open(name: str) -> bool:
    return query(name).get("popup", {}).get("drawing") == "on"


def row_command(widget: str, *args: str) -> str:
    return " ".join(shlex.quote(part) for part in [*SELF, widget, *args])


def rebuild_popup(owner: str, rows: list[dict]) -> None:
    """Show `rows` in the popup of `owner` in one sketchybar call.

    Each row is {"label", "color"?, "icon"?, "click"?}; rows without a click
    command are inert headers. Rows are updated in place and surplus ones
    hidden, never removed: removing a popup's last item closes its window,
    and on SketchyBar 2.24 the window that comes back after re-adding rows
    stays below other windows (measured), so an open popup vanished on the
    first periodic refresh.
    """
    existing = set(query(owner).get("popup", {}).get("items") or [])
    args = []
    for index, row in enumerate(rows):
        name = f"{owner}.row.{index}"
        if name not in existing:
            args += ["--add", "item", name, f"popup.{owner}"]
        args += [
            "--set",
            name,
            "drawing=on",
            f"label={row['label']}",
            f"label.color={row.get('color', COLOR['text'])}",
            f"icon={row.get('icon', '')}",
            f"icon.color={row.get('color', COLOR['text'])}",
            f"click_script={row.get('click', '')}",
        ]
    for name in existing:
        suffix = name.removeprefix(f"{owner}.row.")
        if suffix.isdigit() and int(suffix) >= len(rows):
            args += ["--set", name, "drawing=off"]
    sketchybar(*args)
    mark_popup_change()


# Creating or resizing a popup window makes SketchyBar fire a burst of
# mouse.exited.global/entered.global events (measured: seven within 55ms, with
# the pointer nowhere near the bar). Exits inside this window are ignored so a
# popup opened from the keyboard is not closed by its own appearance.
POPUP_SETTLE_SECONDS = 1.0


def mark_popup_change() -> None:
    cache_path("popup-changed").touch()


def popup_settling() -> bool:
    try:
        return time.time() - cache_path("popup-changed").stat().st_mtime < POPUP_SETTLE_SECONDS
    except FileNotFoundError:
        return False


def notify(title: str, body: str, sound: bool = False) -> None:
    script = f'display notification {applescript(body)} with title {applescript(title)}'
    if sound:
        script += ' sound name "Glass"'
    subprocess.run(["/usr/bin/osascript", "-e", script], check=False)


def applescript(text: str) -> str:
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'


def ask(title: str, prompt: str) -> str:
    """Text input through a native dialog; empty when cancelled."""
    script = (
        f"text returned of (display dialog {applescript(prompt)} default answer \"\""
        f" with title {applescript(title)} buttons {{\"Cancel\", \"OK\"}} default button \"OK\")"
    )
    result = subprocess.run(["/usr/bin/osascript", "-e", script], capture_output=True, text=True, check=False)
    return result.stdout.strip() if result.returncode == 0 else ""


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


def toggle_popup(name: str) -> bool:
    opened = not popup_open(name)
    sketchybar("--set", "/.*/", "popup.drawing=off")
    if opened:
        sketchybar("--set", name, "popup.drawing=on")
        mark_popup_change()
    return opened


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
    # on every focus change, and a `--bar` update is suspected (not isolated)
    # of closing open popups.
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
    if args[:1] == ["click"]:
        toggle_popup("clock")
    sketchybar("--set", "clock", f"label={ICON_CLOCK} {now:%H:%M}  {ICON_CALENDAR} {now:%a %-d %b}")
    if popup_open("clock"):
        rebuild_popup("clock", [{"label": f"{now:%A, %-d %B %Y}"}])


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


def tern_agents() -> tuple[int, int, int] | None:
    """(working, blocked, idle) among Tern's agents, or None while it is not running."""
    counts = run_json([TERN_AGENTS], timeout=10) if TERN_AGENTS else None
    return None if counts is None else (counts["working"], counts["blocked"], counts["idle"])


def tally(statuses: list, blocked: tuple[str, ...]) -> tuple[int, int, int]:
    """(working, blocked, idle) among agent statuses."""
    return (
        sum(1 for status in statuses if status == "working"),
        sum(1 for status in statuses if status in blocked),
        sum(1 for status in statuses if status in ("idle", "done")),
    )


def agent_summary(label: str, working: int, blocked: int, idle: int) -> str:
    parts = [f"{count} {word}" for count, word in ((working, "working"), (blocked, "blocked"), (idle, "idle")) if count]
    return f"{label} · " + (" · ".join(parts) if parts else "no agents")


OPEN_HERDR_APP = ["/usr/bin/open", "-b", "dev.herdr.app"]


def show_in_app(terminal: str) -> bool:
    """Bring the Herdr app forward and show one of its agents.

    The app comes first: with its window closed nothing answers `herdr-app do`,
    and the agent asked for would be lost. A window that has just opened
    refuses for about a second more, until it has loaded the terminals
    (measured from a cold start: no window at 0 s, "no running terminal" at
    0.6 s, shown at 1.3 s), so the request is repeated until it is taken.
    """
    subprocess.run(OPEN_HERDR_APP, check=False)
    deadline = time.monotonic() + 10
    while True:
        try:
            shown = subprocess.run(
                [HERDR_APP, "do", "agent.focus", "--terminal", terminal], capture_output=True, timeout=10, check=False
            ).returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            shown = False
        if shown or time.monotonic() >= deadline:
            return shown
        time.sleep(0.3)


def herdr(args: list[str]) -> None:
    if args[:1] == ["row"]:
        detach([HERDR_VIEW, args[1]])
        sketchybar("--set", "herdr", "popup.drawing=off")
        return
    if args[:1] == ["app-row"]:
        sketchybar("--set", "herdr", "popup.drawing=off")
        show_in_app(args[1])
        return
    opened = toggle_popup("herdr") if args[:1] == ["click"] else popup_open("herdr")

    payload = run_json([HERDR, "api", "snapshot"], timeout=10)
    snapshot = (payload or {}).get("result", {}).get("snapshot") if payload else None
    if not isinstance(snapshot, dict):
        snapshot = None
    terminals = app_terminals()
    tern = tern_agents()
    if snapshot is None and terminals is None and tern is None:
        sketchybar("--set", "herdr", "label=π –", f"label.color={COLOR['subdued']}")
        if opened:
            rebuild_popup("herdr", [{"label": "Herdr · unavailable", "color": COLOR["subdued"]}])
        return

    tui = tally([agent.get("agent_status") for agent in (snapshot or {}).get("agents") or []], ("blocked",))
    # A terminal is an agent once its program reports a status. One that
    # reports an error waits for the user as a blocked one does.
    app = tally([terminal.get("status") for terminal in terminals or []], ("blocked", "error"))
    working, blocked, _ = map(sum, zip(tui, app, tern or (0, 0, 0)))
    label = f"π {working}  {ICON_CLOSE} {blocked}" if blocked else f"π {working}"
    color = COLOR["muted"] if blocked else COLOR["accent"] if working else COLOR["subdued"]
    sketchybar("--set", "herdr", f"label={label}", f"label.color={color}")

    if not opened:
        return
    status_colors = {"working": COLOR["accent"], "blocked": COLOR["muted"], "error": COLOR["muted"]}
    rows = []
    if snapshot is not None:
        rows.append({"label": agent_summary("Herdr", *tui), "color": COLOR["subdued"]})
        workspaces = {ws.get("workspace_id"): ws.get("label") for ws in snapshot.get("workspaces") or []}
        for pane in snapshot.get("panes") or []:
            pane_id = pane.get("pane_id", "")
            title = pane.get("terminal_title_stripped") or pane.get("terminal_title") or pane_id
            workspace = workspaces.get(pane.get("workspace_id")) or pane.get("workspace_id", "")
            status = pane.get("agent_status") or "terminal"
            agent = pane.get("agent") or "terminal"
            rows.append(
                {
                    "label": f"{workspace} · {agent} · {status}   {title[:60]}",
                    "color": status_colors.get(status, COLOR["text"]),
                    "click": row_command("herdr", "row", pane_id),
                }
            )
    if terminals is not None:
        rows.append({"label": agent_summary("Herdr app", *app), "color": COLOR["subdued"]})
        for terminal in terminals:
            address = terminal.get("address", "")
            # A terminal on another machine is addressed as machine/t7.
            machine = address.rpartition("/")[0]
            place = terminal.get("where") or terminal.get("cwd") or address
            status = terminal.get("status") or "terminal"
            agent = terminal.get("agent") or "terminal"
            rows.append(
                {
                    "label": f"{machine + ' · ' if machine else ''}{place} · {agent} · {status}",
                    "color": status_colors.get(status, COLOR["text"]),
                    "click": row_command("herdr", "app-row", address),
                }
            )
    elif HC:
        rows.append({"label": "Herdr app · not running", "color": COLOR["subdued"]})
    if tern is not None:
        rows.append({"label": agent_summary("Tern", *tern), "color": COLOR["subdued"]})
    elif TERN_AGENTS:
        rows.append({"label": "Tern · not running", "color": COLOR["subdued"]})
    rebuild_popup("herdr", rows)


# --- timers ------------------------------------------------------------------


def timer_snapshot(command: list[str]) -> dict | None:
    """Run a timer command; `tick` also sweeps expired timers and announces them."""
    snapshot = run_json([TIMER, *command], timeout=10)
    if snapshot is None:
        return None
    for expired in snapshot.get("expired", []):
        notify("Timer finished", expired["name"], sound=True)
    return snapshot


def timers(args: list[str]) -> None:
    command = ["tick"]
    if args[:1] == ["new"]:
        query_text = ask("New timer", "Duration and name, for example 20m pasta")
        if not query_text:
            return
        command = ["add", query_text]
    elif args[:1] == ["row"]:
        button = os.environ.get("BUTTON", "left")
        timer_id, paused = args[1], args[2] == "paused"
        command = ["cancel", timer_id] if button == "right" else ["resume" if paused else "pause", timer_id]
    opened = toggle_popup("timers") if args[:1] == ["click"] else popup_open("timers")

    snapshot = timer_snapshot(command)
    if snapshot is None:
        sketchybar("--set", "timers", f"label={ICON_TIMER} !", f"label.color={COLOR['muted']}")
        return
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

    if not opened:
        return
    rows = [{"label": "New timer…", "icon": ICON_PLUS, "color": COLOR["accent"], "click": row_command("timers", "new")}]
    for timer in active:
        remaining = timer["remainingMs"] if timer["paused"] else timer["deadlineMs"] - now
        rows.append(
            {
                "label": f"{timer['name']}  {format_remaining(remaining)}   (click pauses, right-click cancels)",
                "icon": ICON_PLAY if timer["paused"] else ICON_PAUSE,
                "color": COLOR["subdued"] if timer["paused"] else COLOR["text"],
                "click": row_command("timers", "row", timer["id"], "paused" if timer["paused"] else "running"),
            }
        )
    rebuild_popup("timers", rows)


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
    # Clicks can land on the logo (ai.N) or either text line (ai.N.top/bot).
    name = ".".join(os.environ.get("NAME", "ai.0").split(".")[:2])
    if args[:1] == ["refresh"]:
        subprocess.run([OMP, "usage", "invalidate"], capture_output=True, check=False)
        sketchybar("--set", "/.*/", "popup.drawing=off")
    opened_name = None
    if args[:1] == ["click"]:
        opened_name = name if toggle_popup(name) else None
    else:
        opened_name = next((f"ai.{slot}" for slot in range(AI_SLOTS) if popup_open(f"ai.{slot}")), None)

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
        if opened_name != item:
            continue
        age = format_duration((now - generated) // 60_000)
        rows = [
            {"label": f"AI limits · updated {age} ago" + (" · stale" if stale else ""), "color": COLOR["subdued"]},
            {"label": f"{provider_label} · {account['email']}", "color": COLOR["accent"]},
        ]
        for limit in account["limits"]:
            resets_at = (limit.get("window") or {}).get("resetsAt")
            if resets_at:
                when = datetime.fromtimestamp(resets_at / 1000)
                reset = f"resets in {format_duration((resets_at - now) // 60_000)} ({when:%a %-d %b %H:%M})"
            else:
                reset = "reset unavailable"
            rows.append({"label": f"{limit.get('label', '?')} · {round(limit['amount']['remaining'])}% · {reset}"})
        rows.append({"label": "Refresh usage", "icon": ICON_REFRESH, "color": COLOR["accent"], "click": row_command("ai", "refresh")})
        rebuild_popup(item, rows)


# --- Notion todos ------------------------------------------------------------


def todo_sort_key(item: dict) -> tuple:
    return (item.get("due") or "9999-99-99", (item.get("title") or "").lower())


def todos(args: list[str]) -> None:
    command = None
    if args[:1] == ["new"]:
        text = ask("New Notion task", "Task title; @today, @fri, @2026-10-01 and !high/!low set due date and priority")
        if not text:
            return
        command = ["create", text]
    elif args[:1] == ["row"]:
        cached = read_cache("todos.json") or {}
        item = next((entry for entry in cached.get("items", []) if entry.get("id") == args[1]), {})
        if os.environ.get("BUTTON", "left") == "right":
            open_url(item.get("url", ""))
            return
        command = ["complete", args[1]]
    opened = toggle_popup("todos") if args[:1] == ["click"] else popup_open("todos")

    if command:
        result = run_json([NOTION, *command])
        if result is None:
            notify("Notion", f"{command[0]} failed")
    payload = run_json([NOTION, "list"]) or {"items": [], "stale": True, "error": "notion-todos failed"}
    items = sorted(payload.get("items") or [], key=todo_sort_key)
    write_cache("todos.json", {"items": items})
    today = datetime.now().strftime("%Y-%m-%d")
    today_count = sum(1 for item in items if item.get("due") == today)
    overdue_count = sum(1 for item in items if item.get("overdue"))
    label = f"{ICON_CHECK} {today_count}  {ICON_CLOSE} {overdue_count}" if overdue_count else f"{ICON_CHECK} {today_count}"
    color = COLOR["muted"] if overdue_count else COLOR["accent"] if today_count else COLOR["subdued"]
    sketchybar("--set", "todos", f"label={label}", f"label.color={color}")

    if not opened:
        return
    if payload.get("stale"):
        header = f"Notion tasks · stale · {payload.get('error') or 'waiting for refresh'}"
    else:
        header = f"{overdue_count} overdue · {today_count} today · click completes, right-click opens"
    rows = [
        {"label": header, "color": COLOR["subdued"]},
        {"label": "New task…", "icon": ICON_PLUS, "color": COLOR["accent"], "click": row_command("todos", "new")},
    ]
    for item in items:
        due = item.get("due") or ""
        rows.append(
            {
                "label": f"{item.get('title', '')[:70]}   {due}",
                "icon": ICON_CLOSE if item.get("overdue") else ICON_CHECK,
                "color": COLOR["muted"] if item.get("overdue") else COLOR["text"],
                "click": row_command("todos", "row", item.get("id", "")),
            }
        )
    rebuild_popup("todos", rows)


# --- work tasks --------------------------------------------------------------


def work(args: list[str]) -> None:
    if not WORK:
        show("work", False)
        show("sep.work", False)
        return
    if args[:1] == ["row"]:
        open_url(args[1])
        sketchybar("--set", "work", "popup.drawing=off")
        return
    opened = toggle_popup("work") if args[:1] == ["click"] else popup_open("work")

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

    if not opened or not visible:
        return
    if stale:
        header = f"{WORK_LABEL} · stale · {payload.get('error') or 'waiting for refresh'}"
    else:
        header = f"{WORK_LABEL} · {len(items)} actionable tasks assigned to you · click opens"
    rows = [{"label": header, "color": COLOR["subdued"]}]
    for item in items:
        rows.append(
            {
                "label": f"{item.get('title', '')[:70]}   {item.get('statusName', '')}",
                "click": row_command("work", "row", item.get("url", "")),
            }
        )
    rebuild_popup("work", rows)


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
    if args[:1] == ["row"]:
        detach(["ghostty", "-e", "/usr/bin/less", "+G", log_path])
        sketchybar("--set", item, "popup.drawing=off")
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
    opened = toggle_popup(item) if args[:1] == ["click"] else popup_open(item)
    if not opened or not visible:
        return
    revision_suffix = f" · {revision}" if revision else ""
    last_success = {"label": f"Last successful {item} · {ago(status.get('lastSuccessAt') or 0, now)}", "color": COLOR["subdued"]}
    if failed:
        rows = [
            {"label": f"{title} failed · {ago(finished, now)}{revision_suffix}", "color": COLOR["muted"]},
            {"label": (status.get("error") or "")[:120]},
            last_success,
        ]
    elif stale:
        rows = [
            {"label": f"{title} has not run · last run {ago(finished, now)}{revision_suffix}", "color": COLOR["muted"]},
            last_success,
        ]
    else:
        rows = [
            {"label": f"{title} has not reported at all · booted {ago(booted, now)}", "color": COLOR["muted"]},
            {"label": f"Skipped runs leave no record; see {log_path}"},
        ]
    rows.append({"label": f"Open the {item} log", "click": row_command(item, "row")})
    rebuild_popup(item, rows)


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
    if os.environ.get("SENDER") == "mouse.exited.global":
        if not popup_settling():
            sketchybar("--set", "/.*/", "popup.drawing=off")
        return
    WIDGETS[sys.argv[1]](sys.argv[2:])


if __name__ == "__main__":
    main()
