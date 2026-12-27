#!/usr/bin/env python3
"""SketchyBar plugin behind the macOS status island.

One script serves every widget so the bar items stay thin: SketchyBar runs
`widgets.py <widget>` on each item's schedule (routine, click, subscribed
event) and this script shells out to the same backends the Quickshell bar uses
on Linux (`notion-todos`, `work-tasks`, `quickshell-timer`, `tern-agents`,
`herdr`, `omp`) and pushes the result back with `sketchybar --set`. Each run
also publishes what the widget's panel shows (see `publish`); bar-panel draws
it under the item and sends its actions back as `widgets.py <widget> <action>
...`. The panels' contents and most actions are in panels.py, which the
Quickshell bar uses too.
"""

import json
import os
import re
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path

import panels
from panels import CONFIG, ICON_CLOSE, format_duration, format_remaining, run_json

SKETCHYBAR = "@sketchybar@"
# <provider>-<tone>.png for every provider id and COLOR key: SketchyBar cannot
# tint images, so the logos are pre-rendered in each status colour.
LOGO_DIR = "@logoDir@"
AEROSPACE = "@aerospace@"  # empty when AeroSpace is disabled
# Written by the auto-upgrade launchd agent (modules/darwin/auto-upgrade).
UPGRADE_STATUS = "@upgradeStatus@"
UPGRADE_LOG = "@upgradeLog@"
UPGRADE_AGENT = f"gui/{os.getuid()}/org.nixos.auto-upgrade"
# Written by the backup launchd daemons (modules/darwin/backup); empty when
# this Mac has no backup to warn about.
BACKUP_STATUS = "@backupStatus@"
BACKUP_LOG = "@backupLog@"
# bar-panel reads the panels' content from here.
PANEL_DIR = Path("@panelDir@")
COLOR = {
    "accent": "@accent@",
    "accentSurface": "@accentSurface@",
    "onAccent": "0xff11111b",
    "surface": "@surface@",
    "muted": "@muted@",
    "subdued": "@subdued@",
    "text": "@text@",
}

# Must match the space.* items in sketchybarrc and the AeroSpace bindings.
WORKSPACES = [str(number) for number in range(1, 11)] + ["S"]

AI_SLOTS = 4

ICON_CHECK = "\U000f012c"
ICON_TIMER = "\U000f051b"
ICON_BRIEFCASE = "\uf0b1"
ICON_CLOCK = "\U000f0954"
ICON_CALENDAR = "\U000f00ed"
ICON_FILE = "\U000f0219"
ICON_REFRESH = "\U000f0450"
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


def publish(widget: str, model: dict) -> None:
    """Leave the content of `widget`'s panel where bar-panel reads it.

    panels.py describes a model's fields. An open panel redraws when its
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


def show(name: str, visible: bool, *settings: str) -> None:
    sketchybar("--set", name, f"drawing={'on' if visible else 'off'}", *settings)


# --- AeroSpace workspace strip -----------------------------------------------


def aerospace_lines(*args: str) -> list[list[str]]:
    result = subprocess.run([AEROSPACE, *args], capture_output=True, text=True, timeout=10, check=False)
    if result.returncode != 0:
        return []
    return [line.split("\t") for line in result.stdout.splitlines() if line]


def spaces(action: str = "") -> None:
    """Show each monitor's occupied or visible workspaces, like WorkspaceStrip.qml."""
    if action == "click":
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


def front_app() -> None:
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


def clock() -> None:
    now = datetime.now()
    sketchybar("--set", "clock", f"label={ICON_CLOCK} {now:%H:%M}  {ICON_CALENDAR} {now:%a %-d %b}")
    publish("clock", panels.clock_model(panels.calendar_events()))


def battery() -> None:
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


# How long the item stays lit after an agent has finished unseen.
HIGHLIGHT_SECONDS = 5


def herdr() -> None:
    model, counts, states = panels.agents()
    publish("herdr", model)
    last = read_cache("agents.json") or {}
    now = time.time()
    lit_until = last.get("litUntil", 0)
    if panels.newly_finished(last.get("states", {}), states):
        lit_until = now + HIGHLIGHT_SECONDS
    lit = lit_until > now
    current = {"states": states, "litUntil": lit_until, "lit": lit}
    if current != last:
        write_cache("agents.json", current)
    if counts is None:
        sketchybar("--set", "herdr", "label=π –", f"label.color={COLOR['subdued']}", "background.color=0x00000000")
        return
    working, blocked = counts["working"], counts["blocked"]
    label = f"π {working}  {ICON_CLOSE} {blocked}" if blocked else f"π {working}"
    color = COLOR["muted"] if blocked else COLOR["accent"] if working else COLOR["subdued"]
    fade = ["--animate", "sin", "20"] if lit != last.get("lit", False) else []
    sketchybar(
        *fade, "--set", "herdr", f"label={label}",
        f"label.color={COLOR['onAccent'] if lit else color}",
        f"background.color={COLOR['accent'] if lit else '0x00000000'}",
    )


# --- timers ------------------------------------------------------------------


def timers() -> None:
    # `tick` also sweeps expired timers.
    snapshot = run_json([CONFIG["timer"], "tick"], timeout=10)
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
    publish("timers", panels.timers_model(snapshot))


# --- AI usage ----------------------------------------------------------------


def ai_window(account: dict, window_id: str) -> dict:
    for limit in account["limits"]:
        scope = limit.get("scope") or {}
        if scope.get("windowId") == window_id and not scope.get("tier") and not scope.get("modelId"):
            return {"remaining": limit["amount"]["remaining"], "resetsAt": (limit.get("window") or {}).get("resetsAt")}
    return {"remaining": None, "resetsAt": None}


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


def ai_usage() -> None:
    payload = run_json([CONFIG["omp"], "usage", "--json"], timeout=50)
    stale = payload is None
    if payload is None:
        payload = read_cache("ai-usage.json") or {}
    else:
        write_cache("ai-usage.json", payload)
    accounts = panels.ai_accounts(payload)
    now = int(time.time() * 1000)

    for slot in range(AI_SLOTS):
        item = f"ai.{slot}"
        if slot >= len(accounts):
            sketchybar(*[arg for part in (item, f"{item}.top", f"{item}.bot") for arg in ("--set", part, "drawing=off")])
            continue
        account = accounts[slot]
        _, windows = panels.AI_PROVIDERS[account["provider"]]
        lines = []
        worst = None
        limits = [(window_id, ai_window(account, window_id)) for window_id in windows]
        # A window without a limit says nothing, unless it is all there is.
        for window_id, window in [each for each in limits if each[1]["remaining"] is not None] or limits[:1]:
            icon = ICON_TIMER if window_id == "5h" else ICON_CALENDAR
            if window["remaining"] is None:
                lines.append([f"{icon} --", "subdued"])
            else:
                reset = format_duration((window["resetsAt"] - now) // 60_000) if window["resetsAt"] else "--"
                lines.append([f"{icon} {round(window['remaining'])}% {reset}", panels.ai_tone(window["remaining"])])
                worst = window["remaining"] if worst is None else min(worst, window["remaining"])
        if stale:
            lines[-1][0] += f" {ICON_CLOSE}"
        show(item, True, f"icon.background.image={LOGO_DIR}/{account['provider']}-{panels.ai_tone(worst)}.png")
        stack_lines(slot, [tuple(line) for line in lines])
    publish("ai", panels.ai_model(payload, stale))


# --- Notion todos ------------------------------------------------------------


def todos() -> None:
    payload = run_json([CONFIG["notion"], "list"]) or {"error": "notion-todos failed"}
    items = payload.get("items") or []
    today = datetime.now().strftime("%Y-%m-%d")
    today_count = sum(1 for item in items if item.get("due") == today)
    overdue_count = sum(1 for item in items if item.get("overdue"))
    label = f"{ICON_CHECK} {today_count}  {ICON_CLOSE} {overdue_count}" if overdue_count else f"{ICON_CHECK} {today_count}"
    color = COLOR["muted"] if overdue_count else COLOR["accent"] if today_count else COLOR["subdued"]
    sketchybar("--set", "todos", f"label={label}", f"label.color={color}")
    publish("todos", panels.todos_model(payload))


# --- work tasks --------------------------------------------------------------


def work() -> None:
    if not CONFIG["work"]:
        show("work", False)
        show("sep.work", False)
        return
    payload = run_json([CONFIG["work"], "list"], timeout=55) or {"stale": True, "error": "work-tasks failed"}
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
    publish("work", panels.work_model(payload))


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
    action: str,
    *,
    status_path: str,
    log_path: str,
    title: str,
    stale_seconds: int,
    before_first_run: bool,
    missing_grace_seconds: int = 0,
    agent: str = "",
) -> bool:
    """A warning that stays hidden while a scheduled job is fine, as in the Quickshell bar.

    `item` names the bar item and is the word on it: `<item>` when the last run
    failed, `no <item>` when none has finished for `stale_seconds`. The job
    records each finished run in `status_path`; one that has never finished
    counts as stale only with `before_first_run`. Without it, a missing or
    unreadable record also shows `no <item>` once the Mac has been up for
    `missing_grace_seconds`, and stays hidden at 0. A job that is a launchd
    `agent` of this user can be run again from the panel. Returns whether it is
    running now.
    """
    if action == "retry":
        started = subprocess.run(["/bin/launchctl", "kickstart", "-p", agent], capture_output=True, text=True, check=False)
        if started.returncode != 0:
            raise panels.ActionFailed(started.stderr.strip())
    if action == "log":
        panels.detach(["ghostty", "-e", "/usr/bin/less", "+G", log_path])
        return False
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
    running = bool(agent) and "\tstate = running" in subprocess.run(
        ["/bin/launchctl", "print", agent], capture_output=True, text=True, check=False
    ).stdout
    revision_suffix = f", {revision}" if revision else ""
    last_success = {"text": f"Last successful {item}: {ago(status.get('lastSuccessAt') or 0, now)}", "tone": "subdued"}
    if not visible:
        heading = title
        when = ""
        lines = [last_success]
    elif failed:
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
    rows = [{"id": "log", "icon": ICON_FILE, "title": f"Open the {item} log", "command": [item, "log"], "closes": True}]
    if agent and not running:
        rows.insert(0, {"id": "retry", "icon": ICON_REFRESH, "title": "Run it again", "command": [item, "retry"]})
    publish(
        item,
        {
            "title": heading,
            "status": "Running now" if running else "",
            "tone": "accent",
            "lines": [{"text": when, "tone": "muted"}, *lines] if when else lines,
            "sections": [{"rows": rows}],
        },
    )
    return running


def upgrade(action: str = "") -> None:
    """The agent runs every 30 minutes; a day without a finished run means it
    has stalled, as on Linux. Runs it skips write no record, so having none at
    all two hours after boot means it has not got through a single one."""

    def check(action: str) -> bool:
        return status_warning(
            "upgrade",
            action,
            status_path=UPGRADE_STATUS,
            log_path=UPGRADE_LOG,
            title="macOS auto-upgrade",
            stale_seconds=24 * 60 * 60,
            before_first_run=False,
            missing_grace_seconds=2 * 60 * 60,
            agent=UPGRADE_AGENT,
        )

    running = check(action)
    # A retry stays until the run is over, so the open panel shows how it went.
    while action == "retry" and running:
        time.sleep(2)
        running = check("")


def backup(action: str = "") -> None:
    """The backup only runs at home, so it may rightly skip days; a week
    without one, or none at all yet, is worth a warning."""
    if not BACKUP_STATUS:
        return
    status_warning(
        "backup",
        action,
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

# Widgets whose panel commands panels.py carries out.
PANEL_ACTIONS = {"herdr", "timers", "ai", "todos", "work", "clock"}


def main() -> None:
    if len(sys.argv) < 2 or sys.argv[1] not in WIDGETS:
        print(f"usage: widgets.py {{{'|'.join(WIDGETS)}}} [action ...]", file=sys.stderr)
        sys.exit(2)
    widget, *command = sys.argv[1:]
    try:
        if command and widget in PANEL_ACTIONS:
            if not panels.perform(widget, *command):
                return
            command = []
        WIDGETS[widget](*command)
    except panels.ActionFailed as error:
        sys.exit(str(error))


if __name__ == "__main__":
    main()
