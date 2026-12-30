#!/usr/bin/env python3
"""The Mac bar's line-oriented feed. Only the native program talks to the pages."""

import argparse
import json
import math
import os
import re
import socket
import subprocess
import sys
import threading
import time
from collections import deque
from datetime import date, datetime, timedelta
from pathlib import Path

import panels
import timer_backend
import weather
from panels import CONFIG

AEROSPACE = "@aerospace@"
UPGRADE_STATUS = "@upgradeStatus@"
UPGRADE_LOG = "@upgradeLog@"
UPGRADE_AGENT = f"gui/{os.getuid()}/org.nixos.auto-upgrade"
BACKUP_STATUS = "@backupStatus@"
BACKUP_LOG = "@backupLog@"

# AeroSpace and the native program ask for `spaces` on every switch; its
# interval is for what neither reports: Dock badges, and a window closed in the
# background.
INTERVALS = {
    "spaces": 15, "herdr": 2, "battery": 60, "timers": 5,
    "todos": 300, "work": 300, "ai": 300,
    "upgrade": 60, "backup": 60, "homelab": 60, "clock": 60, "weather": 900,
}


def read_json(path: Path) -> dict:
    try:
        return json.loads(path.read_text())
    except (OSError, ValueError):
        return {}


def output(*command: str) -> str:
    return subprocess.run(command, capture_output=True, text=True, timeout=5, check=False).stdout


# --- AeroSpace and the Dock --------------------------------------------------


def dock_badges(output: str) -> set[str]:
    # macOS 27 answers for several apps in an order of its own and leaves out
    # one that has quit, so each block has to name its app.
    unread = set()
    for block in re.split(r"\n\s*\n", output):
        app = re.search(r'bundleID"?\s*=\s*"([^"]+)"', block)
        badge = re.search(r'"label"\s*=\s*"([^"]*)"', block)
        if app and badge and badge[1].strip() not in ("", "0"):
            unread.add(app[1])
    return unread


def spaces_bar(workspaces: list, windows: list) -> dict:
    spaces = {}
    for workspace in workspaces:
        if str(workspace["monitor-appkit-nsscreen-screens-id"]) != "1":
            continue
        name = str(workspace["workspace"])
        spaces[name] = {
            "id": name,
            "visible": str(workspace["workspace-is-visible"]).lower() == "true",
            "focused": str(workspace["workspace-is-focused"]).lower() == "true",
            "apps": {},
        }
    tiled = 0
    for window in windows:
        space = spaces.get(str(window["workspace"]))
        if not space:
            continue
        # Count windows, not distinct apps, and not minimized, native
        # fullscreen or hidden windows, which have a macos_native_* layout.
        layout = window["window-layout"]
        if space["focused"] and layout != "floating" and not layout.startswith("macos_native"):
            tiled += 1
        bundle = window["app-bundle-id"] or window["app-name"]
        space["apps"][bundle] = {"id": bundle, "name": window["app-name"] or bundle}

    visible = []
    for name in sorted(spaces, key=lambda x: (0, int(x)) if x.isdecimal() else (1, x)):
        space = spaces[name]
        if space["apps"] or space["visible"]:
            space["apps"] = sorted(space["apps"].values(), key=lambda app: app["id"])
            visible.append(space)
    return {"single": tiled == 1, "spaces": visible}


def mark_apps(spaces: list) -> None:
    apps = sorted({app["id"] for space in spaces for app in space["apps"]})
    if not apps:
        return
    # lsappinfo accepts several commands in one invocation. Ask once per
    # bundle even when several workspaces contain windows of it.
    command = ["/usr/bin/lsappinfo"]
    for bundle in apps:
        command.extend(("info", "-only", "bundleID,StatusLabel", "-app", bundle))
    unread = dock_badges(output(*command))
    for space in spaces:
        focused = None
        if space["focused"] and space["apps"]:
            if len(space["apps"]) == 1:
                focused = space["apps"][0]["id"]
            else:
                focused = output(AEROSPACE, "list-windows", "--focused", "--format", "%{app-bundle-id}").strip()
        for app in space["apps"]:
            app.update(focused=app["id"] == focused, unread=app["id"] in unread)


# --- Agent sources -----------------------------------------------------------


def herdr_snapshot() -> dict | None:
    # The same request as `herdr api snapshot`, without launching a CLI
    # every two seconds just to discover that the TUI isn't running.
    config = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")
    path = os.environ.get("HERDR_SOCKET_PATH") or str(config / "herdr/herdr.sock")
    try:
        with socket.socket(socket.AF_UNIX) as client:
            client.settimeout(5)
            client.connect(path)
            client.sendall(b'{"id":"bar","method":"session.snapshot","params":{}}\n')
            with client.makefile("rb") as stream:
                reply = json.loads(stream.readline())
        return reply.get("result", {}).get("snapshot")
    except (OSError, ValueError):
        return None


def tern_agents() -> list | None:
    # The same two sources as tern-agents: only open windows know about
    # remote agents and unseen replies. With none open, ask the daemon.
    tern = CONFIG["tern"]
    path = os.environ.get("TERN_DAEMON_SOCKET") or Path.home() / "Library/Application Support/Tern/daemon.sock"
    if not tern or not Path(path).is_socket():
        return None
    rows = panels.run_json([tern, "agents", "--all-windows", "--json"], timeout=10, quiet=True)
    if rows is None:
        return None
    if not rows:
        report = panels.run_json([tern, "inspect", "--json"], timeout=10, quiet=True)
        if report is None:
            return None
        rows = [
            {**pane, "state": "working" if pane.get("working") else "idle"}
            for pane in report["panes"] if pane.get("omp_session_file") is not None and pane.get("exited") is None
        ]
    return [
        {
            "window": row.get("window") or "", "pane": row["pane"], "state": row["state"],
            "title": row.get("title") or "", "cwd": row.get("cwd") or "", "host": row.get("host") or 0,
            "alert": bool(row.get("alert")), "message": (row.get("last_message") or "")[:800],
            "file": row.get("omp_session_file") or "",
        }
        for row in rows
    ]


def reachable(kubeconfig: Path) -> bool:
    # Away from home kubectl would wait for its timeout, every minute.
    try:
        host, port = re.search(r"server: https://([^:/\s]+):(\d+)", kubeconfig.read_text()).groups()
        socket.create_connection((host, int(port)), timeout=2).close()
    except (OSError, AttributeError):
        return False
    return True


# --- Other bar and panel data ------------------------------------------------


def battery_state(report: str) -> tuple[dict, dict] | None:
    match = re.search(r"(\d+)%;\s*([^;\n]+)", report)
    if not match:
        return None
    percent, state = int(match[1]), match[2].strip()
    # The strip's bolt means plugged in, including when macOS holds a charge.
    plugged = state in ("charging", "finishing charge", "charged") or "AC Power" in report
    if state == "charged":
        status = "Fully charged"
    elif state in ("charging", "finishing charge"):
        status = "Charging"
    else:
        status = "Plugged in, not charging" if plugged else "On battery"
    panel = {"title": "Battery", "status": f"{percent}% · {status}"}
    if state != "charged" and (estimate := re.search(r"(\d+):(\d\d) remaining", report)):
        duration = panels.format_duration(int(estimate[1]) * 60 + int(estimate[2]))
        panel["lines"] = [{"text": f"{duration} until full" if plugged else f"{duration} left"}]
    return {"percent": percent, "charging": plugged}, panel


def ai_bar(payload: dict, stale: bool) -> dict:
    accounts = []
    for account in panels.ai_accounts(payload):
        provider = account["provider"]
        limits = []
        for name in panels.AI_PROVIDERS[provider][1]:
            for limit in account["limits"]:
                scope = limit.get("scope") or {}
                if scope.get("windowId") != name or scope.get("tier") or scope.get("modelId"):
                    continue
                limits.append({
                    "name": name, "left": max(0, min(100, limit["amount"]["remaining"])),
                    "resetsAt": (limit.get("window") or {}).get("resetsAt") or 0,
                    "spanMs": {"5h": 5 * 3600_000, "7d": 7 * 86400_000}[name],
                })
                break
        if limits:
            accounts.append({"provider": provider, "limits": limits})
    return {"accounts": accounts, "stale": stale}


def weather_words(code: int) -> str:
    if code <= 1:
        return "clear"
    if code == 2:
        return "partly cloudy"
    if code == 3:
        return "overcast"
    if code <= 48:
        return "fog"
    if code <= 57:
        return "drizzle"
    if code <= 67 or 80 <= code <= 82:
        return "rain"
    return "snow" if code <= 86 else "thunderstorms"


def calendar_weather(report: dict, today: date) -> dict | None:
    if not report.get("updatedAt"):
        return None
    words = weather_words(report["code"])
    text = f"{words.capitalize()}, {math.floor(report['temperature'] + 0.5)} °C"
    tomorrow = (today + timedelta(days=1)).isoformat()
    for day in report["daily"]:
        if day["date"] == tomorrow:
            text += f". Tomorrow {math.floor(day['max'] + 0.5)} °C, at night {math.floor(day['min'] + 0.5)} °C."
            break
    return {**report, "available": True, "words": words, "text": text}


def ago(timestamp: float, now: float) -> str:
    if timestamp <= 0:
        return "never"
    minutes = int((now - timestamp) // 60)
    if minutes < 1:
        return "just now"
    if minutes < 60:
        return f"{minutes} min ago"
    hours = minutes // 60
    return f"{hours} h ago" if hours < 48 else f"{hours // 24} days ago"


def revision_text(status: dict) -> str:
    if "revision" not in status:
        return ""
    revision = status["revision"]
    return f"revision {revision[:7]}" if revision else "revision unknown"


def action(label: str, *command: str) -> dict:
    return {"label": label, "command": list(command)}


def perform(command: list[str]) -> None:
    widget, *args = command
    if widget == "spaces" and len(args) == 2 and args[0] == "go" and AEROSPACE:
        panels.act([AEROSPACE, "workspace", args[1]], timeout=5)
    elif command == ["upgrade", "retry"]:
        panels.act(["/bin/launchctl", "kickstart", "-p", UPGRADE_AGENT], timeout=10)
    elif widget in ("upgrade", "backup") and args == ["log"]:
        log = UPGRADE_LOG if widget == "upgrade" else BACKUP_LOG
        panels.detach(["ghostty", "-e", "/usr/bin/less", "+G", log])
    elif widget in ("spaces", "upgrade", "backup"):
        raise panels.ActionFailed("Unknown action")
    elif args:  # A single widget name is the panel's refresh button.
        panels.perform(widget, *args)


class Feed:
    def __init__(self):
        self.previous = {}
        self.output_lock = threading.Lock()
        self.closed = False
        self.wake = {name: threading.Event() for name in INTERVALS}
        self.pending = {name: deque() for name in INTERVALS}
        self.agents = {}
        self.failed = {}
        self.next_deadline = None
        self.timer_stamp = None
        self.weather_file = Path(CONFIG["calendar"]).with_name("weather.json")
        self.last_usage = {}
        self.work_ready = False

    def send(self, message: dict) -> None:
        line = json.dumps(message, ensure_ascii=False, separators=(",", ":"))
        with self.output_lock:
            if not self.closed:
                print(line, flush=True)

    def publish(self, name: str, bar: dict | None, panel: dict | None = None) -> None:
        state = (bar, panel)
        if state != self.previous.get(name):
            self.previous[name] = state
            self.send({"widget": name, "bar": bar, "panel": panel})

    def notify(self, identifier, app, title, text, tone, actions, *, glyph=None, stays=False, sound=False):
        self.send({"notify": {
            "id": identifier, "app": app, "title": title, "text": text, "tone": tone,
            **({"glyph": glyph} if glyph else {"mark": "π"}),
            "stays": stays, "sound": sound, "actions": actions,
        }})

    def spaces(self):
        if not AEROSPACE:
            self.publish("spaces", {"spaces": []})
            return
        workspaces = panels.run_json([
            AEROSPACE, "list-workspaces", "--all", "--json", "--format",
            "%{workspace} %{monitor-appkit-nsscreen-screens-id} %{workspace-is-visible} %{workspace-is-focused}",
        ], timeout=5, quiet=True)
        if not workspaces:
            return  # Keep the last strip while AeroSpace is restarting.
        windows = panels.run_json([
            AEROSPACE, "list-windows", "--all", "--json", "--format",
            "%{workspace} %{window-layout} %{app-bundle-id} %{app-name}",
        ], timeout=5, quiet=True)
        if windows is not None:
            bar = spaces_bar(workspaces, windows)
            mark_apps(bar["spaces"])
            self.publish("spaces", bar)

    def herdr(self):
        model, counts, states = panels.agent_model(herdr_snapshot(), panels.app_terminals(), tern_agents())
        for section in model.get("sections", []):
            for row in section["rows"]:
                key = row["id"]
                state = states.get(key)
                if state not in ("blocked", "unread") or self.agents.get(key, state) == state:
                    continue
                waiting = state == "blocked"
                self.notify(key, "Waiting for you" if waiting else "Finished", row["title"], row["detail"],
                            "alert" if waiting else "good", [action("Open", *row["command"])], stays=waiting)
        self.agents = states
        bar = {key: counts[key] for key in ("working", "blocked")} if counts else None
        self.publish("herdr", bar, model)

    def timers(self):
        # External commands replace this file atomically. Check its identity,
        # not its contents, until a deadline or an actual change. The pages
        # count down from deadlineMs without a feed message every second.
        try:
            st = timer_backend.STATE_FILE.stat()
            stamp = (st.st_ino, st.st_mtime_ns)
        except FileNotFoundError:
            stamp = None
        if "timers" in self.previous and stamp == self.timer_stamp:
            if not self.next_deadline or self.next_deadline > timer_backend.now_ms():
                return
        snapshot = timer_backend.run(argparse.Namespace(command="tick"))
        self.timer_stamp = stamp
        timers = snapshot["timers"]
        self.next_deadline = min((t["deadlineMs"] for t in timers if not t["paused"]), default=None)
        if "timers" in self.previous:
            for expired in snapshot["expired"]:
                name = expired["name"]
                self.notify(expired["id"], "Timers", name, "Time is up", "accent",
                            [action("5 more minutes", "timers", "add", f"5m {name}"), action("OK")],
                            glyph="\U000f051b", sound=True, stays=True)
        self.publish("timers", {"timers": timers}, panels.timers_model(snapshot))

    def ai(self):
        payload = panels.run_json([CONFIG["omp"], "usage", "--json"], timeout=50)
        if payload is not None:
            self.last_usage = payload
        stale = payload is None
        self.publish("ai", ai_bar(self.last_usage, stale), panels.ai_model(self.last_usage, stale))

    def todos(self):
        payload = panels.run_json([CONFIG["notion"], "list"]) or {"error": "Could not read the task list"}
        items = payload.get("items") or []
        today = date.today().isoformat()
        bar = {
            "today": sum(1 for item in items if item.get("due") == today),
            "overdue": sum(1 for item in items if item.get("overdue")),
            "stale": bool(payload.get("stale") or payload.get("error")),
        }
        self.publish("todos", bar, panels.todos_model(payload))

    def work(self):
        if not CONFIG["work"]:
            self.publish("work", None)
            return
        payload = panels.run_json([CONFIG["work"], "list"], timeout=55) or {"error": "Could not get work tasks"}
        stale = bool(payload.get("stale") or payload.get("error"))
        # A stale startup cache isn't a baseline. The first live refresh
        # may still include assignments that arrived before the feed ran.
        if self.work_ready and not stale:
            for event in payload.get("events") or []:
                if event["kind"] == "assigned":
                    actions = [action("Open", "work", "open", event["url"])] if event.get("url") else []
                    self.notify(event["id"], CONFIG["workLabel"], "Assigned to you", event["title"], "accent",
                                actions, glyph="\uf0b1")
        if not stale:
            self.work_ready = True
        count = sum(1 for item in payload.get("items") or [] if item.get("actionable"))
        self.publish("work", {"count": count, "stale": stale} if count else None, panels.work_model(payload))

    def battery(self):
        result = battery_state(output("/usr/bin/pmset", "-g", "batt"))
        if result:
            self.publish("battery", *result)

    def clock(self):
        events = panels.calendar_events()
        now = datetime.now()
        meeting = panels.next_appointment(events, now)
        if meeting:
            meeting["startMs"] = meeting.pop("start")
            meeting["endMs"] = meeting.pop("end")
        model = panels.clock_model(events)
        model["weather"] = calendar_weather(read_json(self.weather_file), now.date())
        self.publish("clock", {"next": meeting}, model)

    def weather(self):
        weather.refresh(self.weather_file)
        self.wake["clock"].set()

    def homelab(self):
        # The Mac's default kubeconfig lists work clusters only. Never fall
        # back to its current context when the dedicated file isn't here.
        config = Path.home() / ".kube/homelab-talos.yaml"
        if not config.is_file():
            config = Path.home() / "WebstormProjects/homelab-services/.ai/generated/proxmox-lab/kubeconfig"
        result = panels.homelab_alerts(str(config)) if reachable(config) else {}
        count = result.get("count", 0)
        bar = {"text": f"{count} homelab alert{'s' if count != 1 else ''}"} if count else None
        self.publish("homelab", bar, result.get("panel"))

    def upgrade(self):
        self.job("upgrade", "macOS auto-upgrade", UPGRADE_STATUS, UPGRADE_LOG, 86400)

    def backup(self):
        self.job("backup", "Mac backup", BACKUP_STATUS, BACKUP_LOG, 7 * 86400)

    def job(self, name: str, title: str, path: str, log: str, max_age: int):
        if not path:
            self.publish(name, None)
            return
        status = read_json(Path(path))
        now = time.time()
        finished = status.get("finishedAt") or 0
        failed = finished > 0 and status.get("result") != "success"
        stale = now - finished > max_age if finished else name == "backup"
        # A skipped upgrade leaves no record. Allow two hours after boot for
        # the first one; the timer backend already queried kern.boottime.
        boot = re.search(r"\bsec = (\d+)", timer_backend.BOOT_ID)
        booted = int(boot[1]) if boot else 0
        unreported = not finished and name == "upgrade" and booted and now - booted > 7200
        revision = revision_text(status)
        error = status.get("error") or "No error was recorded"
        if failed and self.failed.get(name) is False:
            self.notify(name, title, f"{title} failed", " · ".join(filter(None, [revision, error])),
                        "alert", [action("Open log", name, "log")], glyph="\U000f0026")
        if finished or name not in self.failed:
            self.failed[name] = failed

        lines = [{"text": f"Last successful {name}: {ago(status.get('lastSuccessAt') or 0, now)}", "tone": "subdued"}]
        heading = title
        if failed or stale:
            heading += " failed" if failed else " has not run"
            when = ago(finished, now) if failed else f"Last run {ago(finished, now)}"
            if failed:
                lines.insert(0, {"text": error})
            lines.insert(0, {"text": ", ".join(filter(None, [when, revision])), "tone": "muted"})
        elif unreported:
            heading += " has not reported"
            lines = [{"text": f"Booted {ago(booted, now)}", "tone": "muted"},
                     {"text": f"Skipped runs leave no record; their reason is in {log}"}]
        visible = failed or stale or unreported
        bar = {"text": name if failed else f"no {name}"} if visible else None
        rows = [{"id": "log", "icon": "\U000f0219", "title": f"Open the {name} log", "command": [name, "log"], "closes": True}]
        running = False
        if name == "upgrade":
            running = visible and "\tstate = running" in output("/bin/launchctl", "print", UPGRADE_AGENT)
            if not running:
                rows.insert(0, {"id": "retry", "icon": "\U000f0450", "title": "Run it again", "command": [name, "retry"]})
        model = {"title": heading, "status": "Running now" if running else "", "tone": "accent",
                 "lines": lines, "sections": [{"rows": rows}]}
        self.publish(name, bar, model)

    def route(self, request: dict) -> None:
        if "refresh" in request:
            name = request["refresh"]
            if name == "all":
                for event in self.wake.values():
                    event.set()
            elif name in self.wake:
                self.wake[name].set()
        elif "run" in request:
            command = request["command"]
            if not command:  # Notification dismissal.
                self.send({"run": request["run"], "error": ""})
            elif command[0] not in self.pending:
                self.send({"run": request["run"], "error": "Unknown widget"})
            else:
                self.pending[command[0]].append(request)
                self.wake[command[0]].set()

    def worker(self, name: str) -> None:
        # One owner per widget serializes actions with reads. Unlike actions,
        # overlapping refresh requests can share one collection.
        collect = getattr(self, name)
        wake = self.wake[name]
        queue = self.pending[name]
        while not self.closed:
            wake.clear()
            results = []
            while queue:
                request = queue.popleft()
                error = ""
                try:
                    perform(request["command"])
                except (panels.ActionFailed, OSError, subprocess.SubprocessError, ValueError, IndexError) as exc:
                    error = (str(exc).strip() or "The command failed").splitlines()[-1]
                results.append({"run": request["run"], "error": error})
            delay = INTERVALS[name]
            try:
                collect()
                if name == "timers" and self.next_deadline:
                    delay = min(delay, max(0, (self.next_deadline - timer_backend.now_ms()) / 1000))
            except (OSError, subprocess.SubprocessError, KeyError, TypeError, ValueError) as exc:
                # Leave the last good state on screen if a provider's output
                # changes. The other widgets and the next refresh still run.
                print(f"{name}: {exc}", file=sys.stderr)
                for result in results:
                    if not result["error"]:
                        result["error"] = "Could not refresh the panel"
            for result in results:
                self.send(result)
            wake.wait(delay)

    def serve(self, stream) -> None:
        for name in INTERVALS:
            threading.Thread(target=self.worker, args=(name,), name=name, daemon=True).start()
        for line in stream:
            try:
                self.route(json.loads(line))
            except (ValueError, KeyError, TypeError) as exc:
                print(f"Invalid bar request: {exc}", file=sys.stderr)
        with self.output_lock:
            self.closed = True
        for wake in self.wake.values():
            wake.set()


if __name__ == "__main__":
    if sys.argv[1:] != ["serve"]:
        sys.exit("usage: feed.py serve")
    Feed().serve(sys.stdin)
