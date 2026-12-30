#!/usr/bin/env python3
"""What the panels behind the desktop bars' items show, and what they do.

The Quickshell bar (BarPanel.qml) and the macOS bar (sheet.js) draw the same
panels from the same description, a model:

  title, status, tone, wide     the header; `wide` for rows with long titles
  refresh                       command behind the refresh button
  search                        placeholder of a field that filters the rows
  input {placeholder, button, command, presets}
                                a field whose text is appended to `command`
  lines [{text, tone}]          text above the rows
  calendar {today, until, first, last}
                                a month to pick a day in, between the months
                                `first` and `last`; shows the sections dated
                                from `today` to `until`, or the picked day's
  sections [{title, note, tone, rows, date}]
  empty, footer                 text without rows, and below them

and each row:

  id, title, detail, detailTone, meta, icon, tone, fraction (a 0..1 meter)
  detailLines                   how many lines `detail` may take, 1 by default
  keywords                      text a search matches without showing it
  command, label                what clicking it runs, and that in words
  closes                        the command shows another app
  check {command, label, done}  a checkbox with its own command
  buttons [{icon, label, command, tone}]
  hidden                        listed only while a search matches it or its
                                day is picked

A tone is accent, muted (the warning colour), subdued or text. A command is
[widget, action, argument...], which `perform` carries out.

The macOS bar imports this module, because its widgets already hold the data.
The Quickshell bar runs it as `bar-panels WIDGET [ACTION ARGUMENT...]`: without
an action it prints the model. `bar-panels watch` keeps printing the agents.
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
from datetime import date, datetime, timedelta
from pathlib import Path
from urllib.parse import quote, urlencode

# Programs and paths, which differ between the hosts (see default.nix). An
# empty one belongs to something this host does not have.
with open("@config@") as config_file:
    CONFIG = json.load(config_file)

ICON_CLOSE = "\U000f0156"
ICON_PAUSE = "\U000f03e4"
ICON_PLAY = "\U000f040a"
ICON_CONSOLE = "\U000f018d"
ICON_EVENT = "\U000f00ed"
ICON_CALL = "\U000f0567"

AI_PROVIDERS = {"openai-codex": ("Codex", ["7d"]), "anthropic": ("Claude", ["5h", "7d"])}


class ActionFailed(Exception):
    """An action from a panel failed; the panel shows the message."""


def run_json(command: list[str], timeout: int = 45, quiet: bool = False) -> dict | list | None:
    try:
        result = subprocess.run(command, capture_output=True, text=True, timeout=timeout, check=False)
    except (OSError, subprocess.TimeoutExpired) as error:
        if not quiet:
            print(f"{command[0]}: {error}", file=sys.stderr)
        return None
    if result.returncode != 0:
        if not quiet:
            print(result.stderr.strip(), file=sys.stderr)
        return None
    try:
        return json.loads(result.stdout)
    except json.JSONDecodeError:
        return None


def act(command: list[str], timeout: int = 45) -> None:
    """Run a backend command; its error message goes to the panel."""
    try:
        result = subprocess.run(command, capture_output=True, text=True, timeout=timeout, check=False)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise ActionFailed(str(error)) from error
    if result.returncode != 0:
        raise ActionFailed(result.stderr.strip())


def detach(command: list[str]) -> None:
    subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)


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


# --- agents ------------------------------------------------------------------

# The agents panel lists both Herdrs and Tern: the TUI's server, the Herdr
# app's herdr-core and Tern, each while it runs.


def app_terminals() -> list[dict] | None:
    """The Herdr app's live terminals, or None while its herdr-core is not running.

    Asked on herdr-core's own socket. `hc` starts herdr-core when none runs, and
    a starting core brings back every kept terminal, whose OMP sessions
    herdr-omp-resume then reopens, while the bar only looks. `hc ls` also leaves
    out the labels, which say what the user has seen.
    """
    if not CONFIG["coreSocket"]:
        return None
    try:
        with socket.socket(socket.AF_UNIX) as core:
            core.settimeout(5)
            core.connect(os.path.expandvars(CONFIG["coreSocket"]))
            with core.makefile("rw", encoding="utf-8") as stream:
                for number, method in enumerate(("hello", "terminal.list")):
                    stream.write(json.dumps({"jsonrpc": "2.0", "id": number, "method": method, "params": {}}) + "\n")
                stream.flush()
                _, listing = (json.loads(stream.readline()) for _ in range(2))
    except (OSError, ValueError):
        return None
    if "result" not in listing:
        print(f"herdr-core: {listing.get('error')}", file=sys.stderr)
        return None
    return listing["result"]["terminals"]


def terminal_state(terminal: dict) -> str:
    """The state of a terminal in the Herdr app, one of AGENT_SECTIONS.

    A terminal is an agent once its program reports a status. Whether a finished
    one was looked at is in the label the app keeps, the last turn it showed.
    """
    state = AGENT_STATES.get((terminal.get("status") or {}).get("state"), "terminal")
    if state in ("idle", "unread"):
        seen = int(terminal["labels"].get("herdr.seen") or 0)
        return "unread" if terminal["turn"] > seen else "idle"
    return state


def show_in_app(show_window: list[str], focus: list[str]) -> None:
    """Bring an app forward and show one of its agents.

    The app comes first: with its window closed nothing answers `focus`, and
    the agent asked for would be lost. A Herdr window that has just opened
    refuses for about a second more, until it has loaded the terminals
    (measured from a cold start: no window at 0 s, "no running terminal" at
    0.6 s, shown at 1.3 s), so the request is repeated until it is taken.
    """
    if sys.platform == "darwin":
        # The Mac bar keeps this process running. Its stdout is the feed,
        # and a failed launch must reach the page as a command result.
        act(show_window, timeout=10)
    else:
        subprocess.run(show_window, check=False)
    deadline = time.monotonic() + 10
    while True:
        try:
            shown = subprocess.run(focus, capture_output=True, timeout=10, check=False).returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            shown = False
        if shown:
            return
        if time.monotonic() >= deadline:
            if sys.platform == "darwin":
                raise ActionFailed("Could not bring the agent to the front")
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
# waits for the user as a blocked one does; "done" is the Herdr TUI's word for a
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


def gist(message: str) -> str:
    """The start of an agent's message as plain text."""
    text = re.sub(r"```.*?(```|$)", " ", message, flags=re.DOTALL)
    text = re.sub(r"\[([^\]]+)\]\([^)]*\)", r"\1", text)  # links
    text = re.sub(r"^\s*(#+|>|[-*]|\d+\.)\s+", "", text, flags=re.MULTILINE)
    return " ".join(re.sub(r"\*\*|`", "", text).split())[:240]


def agent_row(
    state: str, title: str, path: str, place: str, command: list[str], message: str = "", keywords: str = ""
) -> dict:
    # OMP's titles start with the icon the agent picked for its thread, in a
    # terminal after a mark of its own.
    title = re.sub(r"^(?:π >|⏸)\s*", "", title)
    icon = "π"
    if title and unicodedata.category(title[0]) == "Co":
        icon, title = title[0], title[1:].strip()
    row = {
        # Without the file of a remote chat, which it gets only once it has
        # been named: the agent is the same one before and after.
        "id": " ".join(command[:4]),
        "icon": ICON_CONSOLE if state == "terminal" else icon,
        "title": title,
        "detail": short_path(path),
        "meta": place,
        "command": command,
        "closes": True,
        "keywords": keywords,
    }
    if state == "terminal":
        row["hidden"] = True
    # One that waits or has finished has said something worth reading here.
    said = gist(message) if state in ("blocked", "unread") else ""
    if said:
        row |= {"detail": said, "detailLines": 2, "keywords": f"{keywords} {short_path(path)}"}
    return row


def agents() -> tuple[dict, dict | None, dict]:
    """The agents panel, how many agents are in each state, and each one's.

    The counts are None while neither Herdr nor Tern is running.
    """
    # Its server not running is as good an answer as any, every two seconds.
    payload = run_json([CONFIG["herdr"], "api", "snapshot"], timeout=10, quiet=True)
    snapshot = (payload or {}).get("result", {}).get("snapshot")
    terminals = app_terminals()
    tern = run_json([CONFIG["ternAgents"]], timeout=10) if CONFIG["ternAgents"] else None
    return agent_model(snapshot, terminals, tern)


def agent_model(snapshot: dict | None, terminals: list | None, tern: list | None) -> tuple[dict, dict | None, dict]:
    if snapshot is None and terminals is None and tern is None:
        return {"title": "Agents", "empty": "Neither Herdr nor Tern is running"}, None, {}

    found = []  # (state, row)
    for pane in (snapshot or {}).get("panes") or []:
        pane_id = pane.get("pane_id", "")
        state = AGENT_STATES.get(pane.get("agent_status"), "terminal")
        title = pane.get("terminal_title_stripped") or pane.get("terminal_title") or pane.get("agent") or pane_id
        found.append((state, agent_row(state, title, pane.get("cwd") or "", "Herdr", ["herdr", "pane", pane_id])))
    for terminal in terminals or []:
        address = terminal["address"]
        state = terminal_state(terminal)
        where, name = terminal["labels"].get("where") or "", terminal.get("name") or ""
        # A plain shell's title is only its prompt.
        title = (terminal.get("title") if state != "terminal" else "") or name or where or address
        # A terminal on another machine is addressed as machine/t7.
        place = " on ".join(filter(None, ["Herdr app", address.rpartition("/")[0]]))
        command = ["herdr", "terminal", address]
        found.append((state, agent_row(state, title, terminal.get("cwd") or "", place, command, keywords=f"{where} {name}")))
    for agent in tern or []:
        if agent["state"] not in AGENT_STATES:
            continue  # exited
        state = AGENT_STATES[agent["state"]]
        if state == "idle" and agent["alert"]:
            state = "unread"
        place = "Tern, remote" if agent["host"] else "Tern"
        command = ["herdr", "tern", agent["window"], str(agent["pane"])]
        if agent["host"] and "file" in agent:
            command += [str(agent["host"]), agent["file"]]
        found.append((state, agent_row(state, agent["title"], agent["cwd"], place, command, agent["message"])))

    counts = {state: sum(1 for each, _ in found if each == state) for state, _, _ in AGENT_SECTIONS}
    sections = []
    for state, heading, tone in AGENT_SECTIONS:
        rows = [{**row, "tone": tone} for each, row in found if each == state]
        if rows:
            sections.append({"title": heading, "note": str(len(rows)), "tone": tone, "rows": rows})
    model = {
        "title": "Agents",
        "wide": True,
        "search": "Search agents and terminals",
        "sections": sections,
        "empty": "No agents",
    }
    if counts["terminal"]:
        plural = "" if counts["terminal"] == 1 else "s"
        model["footer"] = f"Search also finds {counts['terminal']} terminal{plural} without an agent"
    return model, counts, {row["id"]: state for state, row in found if state != "terminal"}


def newly_finished(before: dict, now: dict) -> bool:
    """Whether an agent finished between two `agents()` while nobody looked at it."""
    return any(state == "unread" and before.get(agent, state) != state for agent, state in now.items())


def watch_agents() -> None:
    """Print the agents whenever something about them changes, one JSON per line."""
    before: dict = {}
    printed = ""
    while True:
        model, counts, states = agents()
        finished = newly_finished(before, states)
        before = states
        text = json.dumps({"model": model, "counts": counts}, ensure_ascii=False, separators=(",", ":"))
        if finished or text != printed:
            print(json.dumps({"model": model, "counts": counts, "finished": finished}, ensure_ascii=False), flush=True)
            printed = text
        time.sleep(2)


def open_agent(kind: str, *address: str) -> None:
    if kind == "pane":
        detach([CONFIG["herdrView"], *address])
    elif kind == "terminal":
        show_in_app(CONFIG["showHerdrApp"], [CONFIG["herdrApp"], "do", "agent.focus", "--terminal", *address])
    elif kind == "tern":
        window, pane, *remote = address
        if remote:
            act([*CONFIG["openUrl"], remote_chat(window, *remote)], timeout=10)
        else:
            show_in_app(CONFIG["showTern"], [CONFIG["tern"], "focus", "--window", window, pane])


def tern_socket() -> str:
    return os.environ.get("TERN_DAEMON_SOCKET") or f"{Path.home()}/Library/Application Support/Tern/daemon.sock"


def remote_chat(window: str, host: str, file: str) -> str:
    """The link Tern copies for a chat on another machine, on macOS.

    `tern focus` takes only the blocks of its own machine. The link finds a
    chat by its session file wherever it has moved to, so the block's number,
    which must be there, may be any. It names the machine as the window does
    ("tom@nixos"), and an agent has only the number of its machine there.
    Outside a block `tern ctl` needs the variables of one to find the window;
    the block need not exist.
    """
    variables = {**os.environ, "TERN_PANE": "1", "TERN_PANE_SOCKET": tern_socket(), "TERN_WINDOW_KEY": window}
    try:
        state = subprocess.run(
            [CONFIG["tern"], "ctl", "state"], env=variables, capture_output=True, text=True, timeout=10, check=False
        )
        name = json.loads(state.stdout)["hosts"]["hosts"][int(host)]["name"]
    except (OSError, subprocess.TimeoutExpired, ValueError, LookupError) as error:
        raise ActionFailed("Tern did not say which computer this chat is on") from error
    if not file:
        raise ActionFailed("This chat has not been saved yet, so Tern has no link to it")
    return "tern://omp?" + urlencode({"v": 1, "host": name, "pane": 0, "session": file}, quote_via=quote, safe="")


# --- timers ------------------------------------------------------------------


def timers_model(snapshot: dict) -> dict:
    rows = []
    for timer in snapshot["timers"]:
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
    return {
        "title": "Timers",
        "status": f"{len(rows)} active" if rows else "",
        "input": {
            "placeholder": "20m pasta",
            "button": "Add",
            "command": ["timers", "add"],
            "presets": ["5m", "10m", "25m", "1h"],
        },
        "sections": [{"rows": rows}],
        "empty": "No active timers",
    }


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


def ai_tone(remaining: float | None) -> str:
    if remaining is None:
        return "subdued"
    if remaining <= 10:
        return "muted"
    if remaining <= 25:
        return "accent"
    return "text"


def ai_model(payload: dict, stale: bool = False) -> dict:
    now = int(time.time() * 1000)
    sections = []
    for account in ai_accounts(payload):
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
    updated = f"{datetime.fromtimestamp((payload.get('generatedAt') or now) / 1000):%H:%M}"
    return {
        "title": "AI limits",
        "status": f"Not refreshed since {updated}" if stale else f"Updated {updated}",
        "tone": "muted" if stale else "subdued",
        "refresh": ["ai", "refresh"],
        "sections": sections,
        "empty": "No usage reported",
    }


# --- Notion todos ------------------------------------------------------------


def todo_sort_key(item: dict) -> tuple:
    return (item.get("due") or "9999-99-99", (item.get("title") or "").lower())


def todo_row(item: dict, done: bool = False, upcoming: bool = False) -> dict:
    task = item.get("id", "")
    due = item.get("due") or ""
    row = {
        "id": task,
        "title": item.get("title") or "Untitled",
        "command": ["todos", "open", item.get("url", "")],
        "label": "Open in Notion",
        "closes": True,
        "tone": "subdued" if done or upcoming else "muted" if item.get("overdue") else "accent",
        "check": (
            {"label": "Reopen", "command": ["todos", "reopen", task], "done": True}
            if done
            else {"label": "Complete", "command": ["todos", "complete", task]}
        ),
    }
    if item.get("overdue") and not done:
        row["detail"] = f"Due {date.fromisoformat(due[:10]):%a %-d %b}"
        row["detailTone"] = "muted"
    if upcoming:
        row["detail"] = day_name(date.fromisoformat(due[:10]))
    return row


def todos_model(payload: dict) -> dict:
    items = sorted(payload.get("items") or [], key=todo_sort_key)
    overdue = [item for item in items if item.get("overdue")]
    due_today = [item for item in items if not item.get("overdue")]
    upcoming = sorted(payload.get("upcoming") or [], key=todo_sort_key)
    done = payload.get("completedToday") or []
    model = {
        "title": "Tasks",
        "input": {"placeholder": "Call the vet @fri !high", "button": "Add", "command": ["todos", "create"]},
        "sections": [
            {"title": "Overdue", "note": str(len(overdue)), "tone": "muted", "rows": [todo_row(item) for item in overdue]},
            {"title": "Today", "note": str(len(due_today)), "tone": "text", "rows": [todo_row(item) for item in due_today]},
            {"title": "Next 7 days", "note": str(len(upcoming)), "rows": [todo_row(item, upcoming=True) for item in upcoming]},
            {"title": "Done today", "note": str(len(done)), "rows": [todo_row(item, done=True) for item in done]},
        ],
        "empty": "Nothing due in the next 7 days",
        "refresh": ["todos"],
    }
    if payload.get("error"):
        model["lines"] = [{"text": f"Notion did not answer: {payload['error']}", "tone": "muted"}]
    return model


# --- work tasks --------------------------------------------------------------


def work_model(payload: dict) -> dict:
    provider = CONFIG["workLabel"]
    rows = [
        {
            "id": item.get("id", ""),
            "title": item.get("title", ""),
            "detail": item.get("statusName", ""),
            "command": ["work", "open", item.get("url", "")],
            "label": f"Open in {provider}",
            "closes": True,
        }
        for item in payload.get("items") or []
        if item.get("actionable")
    ]
    model = {
        "title": provider,
        "status": f"{len(rows)} assigned to you" if rows else "",
        "refresh": ["work"],
        "sections": [{"rows": rows}],
        "empty": "No tasks assigned to you",
    }
    if payload.get("error"):
        model["lines"] = [{"text": f"{provider} did not answer: {payload['error']}", "tone": "muted"}]
    return model


# --- clock and calendar ----------------------------------------------------------

# How far ahead the clock's panel lists events unless a day is picked.
AGENDA_DAYS = 14
# Exchange keeps a cancelled meeting and says so in its title only.
CANCELLED = re.compile(r"(?:Cancell?ed|Zrušen[oáýé]):", re.IGNORECASE)


def day_name(day: date) -> str:
    distance = (day - date.today()).days
    return {0: "Today", 1: "Tomorrow"}.get(distance) or f"{day:%a %-d %b}"


def event_days(event: dict) -> tuple[date, date]:
    """The first and last day an event touches; its end is exclusive."""
    start, end = datetime.fromisoformat(event["start"]), datetime.fromisoformat(event["end"])
    last = end - timedelta(seconds=1) if end > start else start
    return start.date(), last.date()


def event_time(event: dict, day: date, first: date, last: date) -> str:
    """When an event takes place on one of its days."""
    start, end = event["start"][11:16], event["end"][11:16]
    if event["allDay"] or first < day < last:
        return "all day"
    if first == last:
        return start if start == end else f"{start}–{end}"
    return f"from {start}" if day == first else f"until {end}"


def calendar_events() -> dict:
    """What this machine's calendar collector last wrote (see default.nix)."""
    try:
        with open(CONFIG["calendar"]) as file:
            return json.load(file)
    except (OSError, ValueError):
        return {"error": "The calendars have not been read yet"}


def calendar_items(payload: dict):
    """The same meeting or holiday can come with several accounts."""
    seen = set()
    events = payload.get("events") or []
    for event in sorted(events, key=lambda event: (not event["allDay"], event["start"], event["title"])):
        same = (event["title"].casefold(), event["start"], event["end"])
        if same in seen or CANCELLED.match(event["title"]):
            continue
        seen.add(same)
        yield event


def next_appointment(payload: dict, now: datetime) -> dict | None:
    """Keep the most recent start for five minutes, not for the whole meeting.

    An ongoing meeting must not mask another one that starts during it.
    """
    upcoming = None
    for event in calendar_items(payload):
        if event["allDay"]:
            continue
        start = datetime.fromisoformat(event["start"])
        end = datetime.fromisoformat(event["end"])
        if end <= now or start + timedelta(minutes=5) <= now:
            continue
        if upcoming and start > now:
            break
        if not upcoming or start > upcoming[0]:
            upcoming = (start, end, event)
        if start > now:
            break
    if not upcoming:
        return None
    start, end, event = upcoming
    return {
        "title": event["title"] or "Untitled",
        "start": int(start.timestamp() * 1000),
        "end": int(end.timestamp() * 1000),
        "link": event.get("link") or "",
        "location": event.get("location") or "",
    }


def clock_model(payload: dict) -> dict:
    now = datetime.now()
    today = now.date()
    this_month = today.replace(day=1)
    first_month = (this_month - timedelta(days=1)).replace(day=1)
    last_month = this_month
    for _ in range(CONFIG["calendarMonths"]):
        last_month = (last_month + timedelta(days=32)).replace(day=1)
    range_end = (last_month + timedelta(days=32)).replace(day=1)

    days: dict[date, list[dict]] = {}
    for event in calendar_items(payload):
        first, last = event_days(event)
        over = not event["allDay"] and datetime.fromisoformat(event["end"]) <= now
        going_on = not event["allDay"] and datetime.fromisoformat(event["start"]) <= now and not over
        location = event.get("location") or ""
        link = event.get("link") or ""
        day = max(first, first_month)
        while day <= last and day < range_end:
            row = {
                "id": f"{day} {event['start']} {event['title']}",
                "icon": ICON_CALL if link else ICON_EVENT,
                "title": event["title"] or "Untitled",
                "detail": event["calendar"] if not location or location.startswith("http") else location,
                "meta": event_time(event, day, first, last),
                "tone": "accent" if going_on and day == today else "text",
            }
            if link:
                row |= {"command": ["clock", "open", link], "label": "Join the call", "closes": True}
            # An event of several days is announced once, and one that is over
            # today no more; picking the day still shows both.
            if over or day > max(first, today):
                row["hidden"] = True
            days.setdefault(day, []).append(row)
            day += timedelta(days=1)

    model = {
        "title": f"{now:%A, %-d %B %Y}",
        "status": f"Week {today.isocalendar().week}",
        "calendar": {
            "today": today.isoformat(),
            "until": (today + timedelta(days=AGENDA_DAYS - 1)).isoformat(),
            "first": f"{first_month:%Y-%m}",
            "last": f"{last_month:%Y-%m}",
        },
        "sections": [{"title": day_name(day), "date": day.isoformat(), "rows": days[day]} for day in sorted(days)],
        "empty": "Nothing in the next two weeks",
    }
    if payload.get("error"):
        model["lines"] = [{"text": payload["error"], "tone": "muted"}]
    return model


# --- homelab -----------------------------------------------------------------


def alert_link(grafana: str, name: str) -> str:
    """Grafana can show every firing instance of a rule in one query."""
    if not grafana:
        return ""
    query = {
        "refId": "A",
        "datasource": {"uid": "prometheus", "type": "prometheus"},
        "expr": f'ALERTS{{alertname={json.dumps(name)},alertstate="firing"}}',
    }
    pane = {"datasource": "prometheus", "queries": [query], "range": {"from": "now-6h", "to": "now"}}
    params = urlencode({"panes": json.dumps({"a": pane}, separators=(",", ":")), "schemaVersion": 1})
    return f"https://{grafana}/explore?{params}"


def firing_alerts(alerts: list[dict], grafana: str) -> list[dict]:
    """Only problems Alertmanager would notify about, one per affected target."""
    rows = []
    links = {}
    for alert in alerts:
        labels, status = alert["labels"], alert["status"]
        name = labels["alertname"]
        if name in ("Watchdog", "InfoInhibitor") or status["state"] != "active":
            continue
        if status.get("silencedBy") or status.get("inhibitedBy"):
            continue
        annotations = alert.get("annotations", {})
        if name not in links:
            links[name] = alert_link(grafana, name)
        rows.append({
            "name": name,
            "severity": labels.get("severity", ""),
            "summary": annotations.get("summary") or annotations.get("description") or "",
            "since": alert["startsAt"],
            "url": links[name],
        })
    return rows


def alert_summary(alerts: list[dict]) -> dict:
    # Count the affected targets, but keep the panel to one row per rule.
    groups = {}
    for alert in sorted(alerts, key=lambda alert: datetime.fromisoformat(alert["since"])):
        groups.setdefault(alert["name"], []).append(alert)
    sections = [{"title": title, "rows": [], "note": 0} for title in ("Critical", "Warnings", "Other")]
    priority = {"critical": 0, "page": 0, "error": 0, "warning": 1}
    urgent = sum(priority.get(alert["severity"], 2) == 0 for alert in alerts)
    for name, instances in groups.items():
        first = instances[0]
        section = sections[min(priority.get(item["severity"], 2) for item in instances)]
        section["note"] += len(instances)
        started = datetime.fromisoformat(first["since"]).astimezone()
        row = {
            "id": name,
            "title": f"{name} ×{len(instances)}" if len(instances) > 1 else name,
            "detail": first["summary"],
            "meta": f"Since {started:%-d %b, %H:%M}",
        }
        if first["url"]:
            row |= {"command": ["homelab", "open", first["url"]], "label": "Open in Grafana", "closes": True}
        section["rows"].append(row)
    return {
        "count": urgent,
        "alerts": alerts,
        "panel": {
            "title": "Homelab alerts",
            "status": f"{len(alerts)} firing",
            "wide": True,
            "sections": [section for section in sections if section["rows"]],
            "empty": "No alerts firing",
        },
    }


def homelab_alerts(config: str = "~/.kube/homelab-talos.yaml") -> dict:
    # Never use kubectl's current context: it often points at a work cluster.
    config = os.path.expanduser(config)
    if not os.access(config, os.R_OK):
        return {"error": "The homelab kubeconfig is not readable"}
    get = [CONFIG["kubectl"], "--kubeconfig", config, "--request-timeout=8s", "get", "--raw"]
    path = "/api/v1/namespaces/observability/services/http:alertmanager-operated:9093/proxy/api/v2/alerts"
    filters = "?active=true&silenced=false&inhibited=false&unprocessed=false"
    alerts = run_json([*get, path + filters], timeout=10, quiet=True)
    if not isinstance(alerts, list):
        return {"error": "Alertmanager did not answer"}
    # Alertmanager's own links only resolve inside the cluster. Discover the
    # Grafana ingress here, without putting a private host in the bar config.
    ingress = "/apis/networking.k8s.io/v1/namespaces/observability/ingresses/observability-kube-prometheus-stack-grafana"
    ui = run_json([*get, ingress], timeout=10, quiet=True) if alerts else None
    hosts = (ui or {}).get("spec", {}).get("rules", [])
    host = hosts[0].get("host", "") if hosts else ""
    return alert_summary(firing_alerts(alerts, host))


# --- actions and the command line ----------------------------------------------


def perform(widget: str, action: str, *arguments: str) -> bool:
    """Carry out a panel's command; whether it can have changed the panel."""
    if action == "open":
        if arguments[0]:
            command = [*CONFIG["openUrl"], arguments[0]]
            if sys.platform == "darwin":
                act(command, timeout=10)
            else:
                detach(command)
        return False
    if widget == "herdr":
        open_agent(action, *arguments)
        return False
    if widget == "ai":  # refresh
        act([CONFIG["omp"], "usage", "invalidate"])
    elif widget == "timers":  # add, pause, resume or cancel, as the backend names them
        act([CONFIG["timer"], action, *arguments], timeout=10)
    elif widget == "todos":  # create, complete or reopen, likewise
        act([CONFIG["notion"], action, *arguments])
    return True


def model(widget: str) -> dict | None:
    """The model from data other programs keep fresh, or None without any.

    The Quickshell bar's services fetch the tasks, sweep expired timers and
    announce new assignments; reading them here must not do that again.
    """
    if widget == "herdr":
        return agents()[0]
    if widget == "clock":
        return clock_model(calendar_events())
    if widget == "appointment":
        return {"next": next_appointment(calendar_events(), datetime.now())}
    if widget == "alerts":
        return homelab_alerts()
    build, command = {
        "timers": (timers_model, [CONFIG["timer"], "list"]),
        "ai": (ai_model, [CONFIG["omp"], "usage", "--json"]),
        "todos": (todos_model, [CONFIG["notion"], "cache"]),
        "work": (work_model, [CONFIG["work"], "cache"]),
    }[widget]
    payload = run_json(command)
    return build(payload) if payload else None


def main() -> None:
    widget, *command = sys.argv[1:]
    if widget == "watch":
        watch_agents()
    elif command:
        try:
            perform(widget, *command)
        except ActionFailed as error:
            sys.exit(str(error))
    else:
        found = model(widget)
        if found:
            print(json.dumps(found, ensure_ascii=False, separators=(",", ":")))


if __name__ == "__main__":
    main()
