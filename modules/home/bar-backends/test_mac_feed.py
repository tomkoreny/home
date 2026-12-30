import argparse
import importlib.util
import io
import json
import sys
import tempfile
import threading
import unittest
from contextlib import redirect_stdout
from datetime import date, datetime
from pathlib import Path
from unittest import mock

sys.dont_write_bytecode = True
HERE = Path(__file__).parent


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, HERE / path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


# Nix normally supplies these imports and the list of programs.
with mock.patch("builtins.open", mock.mock_open(read_data='{"calendar":"events.json","calendarMonths":6,"work":"work","workLabel":"Tasks"}')):
    panels = load("panels", "panels.py")
timer = load("timer_backend", "timer-backend.py")
with mock.patch.dict(sys.modules, panels=panels, timer_backend=timer, weather=load("weather", "weather.py")):
    feed = load("feed", "../mac-bar/feed.py")


# The JSON shapes of AeroSpace's list-workspaces and list-windows --format
# fields. Workspaces 1 and 2 have an app in common; 3 is on another display.
WORKSPACES = [
    {"workspace": "10", "monitor-appkit-nsscreen-screens-id": 1, "workspace-is-visible": False, "workspace-is-focused": False},
    {"workspace": "2", "monitor-appkit-nsscreen-screens-id": 1, "workspace-is-visible": True, "workspace-is-focused": True},
    {"workspace": "3", "monitor-appkit-nsscreen-screens-id": 2, "workspace-is-visible": True, "workspace-is-focused": False},
    {"workspace": "1", "monitor-appkit-nsscreen-screens-id": 1, "workspace-is-visible": False, "workspace-is-focused": False},
]
WINDOWS = [
    {"workspace": "2", "window-layout": "h_tiles", "app-name": "Slack", "app-bundle-id": "com.tinyspeck.slackmacgap"},
    {"workspace": "1", "window-layout": "v_tiles", "app-name": "Slack", "app-bundle-id": "com.tinyspeck.slackmacgap"},
    {"workspace": "2", "window-layout": "floating", "app-name": "Finder", "app-bundle-id": "com.apple.finder"},
    {"workspace": "2", "window-layout": "macos_native_minimized", "app-name": "Finder", "app-bundle-id": "com.apple.finder"},
    {"workspace": "3", "window-layout": "h_tiles", "app-name": "Mail", "app-bundle-id": "com.apple.mail"},
]
# Slack's label as lsappinfo printed it here, with the line that names the app:
# https://slack.green/en/blog/slack-red-dot-wont-go-away
BADGES = 'bundleID="com.apple.finder"\n\n"StatusLabel"={ "label"="13" }\nbundleID="com.tinyspeck.slackmacgap"\n'


class MacOutputTests(unittest.TestCase):
    def test_workspace_filter_and_app_order_are_independent_of_window_order(self):
        bar = feed.spaces_bar(WORKSPACES, WINDOWS)
        self.assertEqual(bar, feed.spaces_bar(WORKSPACES, reversed(WINDOWS)))
        self.assertTrue(bar["single"])
        self.assertEqual([space["id"] for space in bar["spaces"]], ["1", "2"])
        with mock.patch.object(feed, "output", side_effect=[BADGES, "com.apple.finder\n"]):
            feed.mark_apps(bar["spaces"])
        other, current = bar["spaces"]
        self.assertEqual([(a["name"], a["focused"], a["unread"]) for a in current["apps"]],
                         [("Finder", True, False), ("Slack", False, True)])
        self.assertTrue(other["apps"][0]["unread"])
        self.assertFalse(other["apps"][0]["focused"])
        # Two tiled windows from the same app turn off single-window mode.
        self.assertFalse(feed.spaces_bar(WORKSPACES, WINDOWS + WINDOWS[:1])["single"])
        self.assertEqual([s["id"] for s in feed.spaces_bar(WORKSPACES, [])["spaces"]], ["2"])

    def test_non_numeric_badge_and_quitting_app(self):
        # The first block is as macOS 27.0.1 prints an app without a badge. How
        # it prints one with a badge has not been seen there yet.
        rows = (
            '[ NULL ]  ASN:0x0-0x5e11e0c: (in front) \n    bundleID="finder"\n    bundle path=[ NULL ] \n'
            ' !cgsConnection !signalled type=[ NULL ]  flavor=[ NULL ]  Version=[ NULL ]  Arch=!!none \n\n'
            '"StatusLabel"={ "label"="•" }\n    bundleID="chat"\n\n    bundleID="mail"\n"StatusLabel"={ "label"="0" }\n'
        )
        self.assertEqual(feed.dock_badges(rows), {"chat"})

    def test_pmset_estimate_depends_on_direction_not_just_percentage(self):
        # pmset -g batt, including the AC hold and no-estimate cases from
        # apple-oss-distributions/PowerManagement, pmset/pmset.m.
        # Discharging: https://apple.stackexchange.com/questions/359416
        sample = "Now drawing from '{} Power'\n -InternalBattery-0 (id=4391011)    61%; {} present: true\n"
        bar, panel = feed.battery_state(sample.format("Battery", "discharging; 3:27 remaining"))
        self.assertEqual(bar, {"percent": 61, "charging": False})
        self.assertEqual(panel["lines"][0]["text"], "3h27m left")
        bar, panel = feed.battery_state(sample.format("AC", "charging; 0:52 remaining"))
        self.assertTrue(bar["charging"])
        self.assertEqual(panel["lines"][0]["text"], "52m until full")
        bar, panel = feed.battery_state(sample.format("AC", "AC attached; not charging"))
        self.assertTrue(bar["charging"])
        self.assertIn("not charging", panel["status"])
        _, panel = feed.battery_state(sample.format("AC", "charged; 0:00 remaining"))
        self.assertEqual(panel["status"], "61% · Fully charged")
        self.assertNotIn("lines", panel)
        _, panel = feed.battery_state(sample.format("Battery", "discharging; (no estimate)"))
        self.assertNotIn("lines", panel)
        self.assertIsNone(feed.battery_state("Now drawing from 'AC Power'\n"))

    def test_limits_exclude_model_overrides_and_keep_both_claude_windows(self):
        usage = {"reports": [{"provider": "anthropic", "limits": [
            {"scope": {"windowId": "5h", "modelId": "one"}, "amount": {"remaining": 1}},
            {"scope": {"windowId": "7d"}, "amount": {"remaining": 76}},
            {"scope": {"windowId": "5h"}, "amount": {"remaining": 90.5}, "window": {"resetsAt": 1710000000000}},
        ]}]}
        account = feed.ai_bar(usage, True)["accounts"][0]
        self.assertEqual(account["limits"], [
            {"name": "5h", "left": 90.5, "spanMs": 18000000, "resetsAt": 1710000000000},
            {"name": "7d", "left": 76, "spanMs": 604800000, "resetsAt": 0},
        ])

    def test_stale_weather_does_not_call_yesterday_tomorrow(self):
        report = {"updatedAt": 1, "code": 3, "temperature": -1.5, "daily": [
            {"date": "2026-02-02", "max": 1, "min": -4}, {"date": "2026-02-03", "max": 4, "min": -2},
        ]}
        result = feed.calendar_weather(report, date(2026, 2, 2))
        self.assertEqual(result["text"], "Overcast, -1 °C. Tomorrow 4 °C, at night -2 °C.")
        self.assertEqual(feed.calendar_weather(report, date(2026, 2, 3))["text"], "Overcast, -1 °C")
        self.assertIsNone(feed.calendar_weather({"error": "offline"}, date(2026, 2, 2)))


class FeedTests(unittest.TestCase):
    def setUp(self):
        self.feed = feed.Feed()
        self.lines = []
        self.feed.send = self.lines.append

    def notes(self):
        return [line["notify"] for line in self.lines if "notify" in line]

    def test_restart_and_unchanged_states_do_not_flood_the_bar(self):
        with mock.patch.object(panels, "run_json", side_effect=[None, WORKSPACES, [], WORKSPACES, [], None]):
            for _ in range(4):
                self.feed.spaces()
        self.assertEqual([line["bar"]["spaces"][0]["id"] for line in self.lines], ["2"])

    def test_calendar_keeps_the_join_command_and_sends_the_notch_milliseconds(self):
        class Clock(datetime):
            @classmethod
            def now(cls):
                return cls(2026, 2, 2, 10)

        event = {
            "start": "2026-02-02T10:05:00", "end": "2026-02-02T10:25:00", "allDay": False,
            "title": "Call", "calendar": "Work", "link": "https://example.com/call", "location": "Room 1",
        }
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(feed, "datetime", Clock), \
             mock.patch.object(panels, "datetime", Clock), mock.patch.dict(feed.CONFIG, calendar=f"{folder}/events.json"):
            service = feed.Feed()
            service.send = self.lines.append
            Path(feed.CONFIG["calendar"]).write_text(json.dumps({"events": [event, event]}))
            service.weather_file.write_text(json.dumps({"updatedAt": 1, "code": 63, "temperature": 5, "daily": []}))
            service.clock()
        message = self.lines[0]
        self.assertEqual(message["bar"]["next"], {
            "startMs": int(Clock(2026, 2, 2, 10, 5).timestamp() * 1000),
            "endMs": int(Clock(2026, 2, 2, 10, 25).timestamp() * 1000),
            "title": "Call", "link": event["link"], "location": "Room 1",
        })
        rows = message["panel"]["sections"][0]["rows"]
        self.assertEqual([row["command"] for row in rows], [["clock", "open", event["link"]]])
        self.assertEqual(message["panel"]["weather"]["text"], "Rain, 5 °C")

    def test_tern_remote_wait_and_unseen_reply_open_the_same_chat(self):
        # A new chat has no session file yet; it stays the same agent once it has.
        new = {"window": "work", "pane": 3, "host": 1, "title": "Plan", "cwd": "/tmp", "state": "working"}
        row = {**new, "omp_session_file": "/home/a b/plan.jsonl"}
        samples = [[new], [{**row, "state": "waiting_input", "last_message": "**Ready?**"}],
                   [{**row, "state": "idle", "alert": True}]]
        with mock.patch.object(feed, "herdr_snapshot", return_value=None), mock.patch.object(panels, "app_terminals", return_value=None), \
             mock.patch.dict(feed.CONFIG, tern="tern"), mock.patch.object(Path, "is_socket", return_value=True), \
             mock.patch.object(panels, "run_json", side_effect=samples):
            for _ in samples:
                self.feed.herdr()
        command = ["herdr", "tern", "work", "3", "1", "/home/a b/plan.jsonl"]
        self.assertEqual([note["actions"][0]["command"] for note in self.notes()], [command] * 2)
        self.assertEqual(self.notes()[0]["text"], "Ready?")

        known = '{"ok":true,"hosts":{"hosts":[{"name":"mac"},{"name":"tom@desk"}]}}'
        link = "tern://omp?v=1&host=tom%40desk&pane=0&session=%2Fhome%2Fa%20b%2Fplan.jsonl"
        for answer, clicked, opened in (
            (known, command, link), (known, [*command[:5], ""], None), ('{"ok":false}', command, None), ("", command, None),
        ):
            with mock.patch.object(panels, "act") as act, mock.patch.dict(feed.CONFIG, tern="tern", openUrl=["open"]), \
                 mock.patch.object(panels.subprocess, "run", return_value=mock.Mock(stdout=answer)):
                if opened:
                    panels.perform(*clicked)
                    act.assert_called_once_with(["open", opened], timeout=10)
                else:
                    self.assertRaises(panels.ActionFailed, panels.perform, *clicked)

    def test_waiting_and_finished_once_only_with_the_matching_open_action(self):
        terminal = {"address": "t4", "title": "Review", "turn": 2, "labels": {"herdr.seen": "1"}, "status": {"state": "idle"}}
        with mock.patch.object(feed, "herdr_snapshot", return_value=None), \
             mock.patch.object(feed, "tern_agents", return_value=None), \
             mock.patch.object(panels, "app_terminals", return_value=[terminal]):
            self.feed.herdr()  # already finished on startup
            for state in ("working", "waiting_input", "waiting_input", "working", "idle", "idle"):
                terminal["status"]["state"] = state
                self.feed.herdr()
            terminal["labels"]["herdr.seen"] = "2"
            for state in ("working", "idle"):
                terminal["status"]["state"] = state
                self.feed.herdr()
        self.assertEqual([(n["tone"], n["stays"]) for n in self.notes()], [("alert", True), ("good", False)])
        self.assertEqual(self.notes()[1]["actions"][0]["command"], ["herdr", "terminal", "t4"])

    def test_assignments_ignore_the_startup_delta_and_stale_results(self):
        event = {"id": "42", "kind": "assigned", "title": "Review", "url": "https://example.com/42"}
        delta = {"items": [{**event, "actionable": True}], "events": [event]}
        reports = [{"error": "offline"}, delta, {**delta, "stale": True}, {"items": []}, delta]
        with mock.patch.object(panels, "run_json", side_effect=reports):
            for _ in reports:
                self.feed.work()
        self.assertEqual([n["actions"][0]["command"] for n in self.notes()], [["work", "open", event["url"]]])
        self.assertIn(None, [line["bar"] for line in self.lines if "bar" in line])

    def test_failure_after_a_success_not_once_per_retry(self):
        with tempfile.TemporaryDirectory() as folder, mock.patch.object(feed, "output", return_value=""):
            record = Path(folder) / "run.json"
            for name in ("upgrade", "backup"):
                for i, status in enumerate(("failed", "failed", "success", "failed", "missing", "failed", "success", "failed")):
                    if status == "missing":
                        record.unlink()
                    else:
                        record.write_text(json.dumps({"finishedAt": i + 1, "result": status, "error": f"failure {i}"}))
                    self.feed.job(name, name.title(), str(record), "log", 86400)
        self.assertEqual([n["text"] for n in self.notes()], ["failure 3", "failure 7"] * 2)
        self.assertEqual([row["command"] for row in self.lines[-1]["panel"]["sections"][0]["rows"]], [["backup", "log"]])
        with self.assertRaises(panels.ActionFailed):
            feed.perform(["backup", "retry"])

    def test_real_timer_expiry_ignores_startup_and_paused_timers(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder)
            with mock.patch.multiple(timer, STATE_DIR=path, LOCK_FILE=path / "lock", STATE_FILE=path / "state"), \
                 mock.patch.object(timer, "now_ms", return_value=1000) as now:
                timer.run(argparse.Namespace(command="add", query="1s old"))
                now.return_value = 2000
                self.feed.timers()
                first = timer.run(argparse.Namespace(command="add", query="2s tea"))["timers"][0]
                timer.run(argparse.Namespace(command="pause", timer_id=first["id"]))
                timer.run(argparse.Namespace(command="add", query="3s toast"))
                self.feed.timers()
                self.assertEqual(self.feed.next_deadline, 5000)
                self.assertEqual(self.lines[-1]["bar"]["timers"][0]["id"], self.lines[-1]["panel"]["sections"][0]["rows"][0]["id"])
                now.return_value = 4999
                self.feed.timers()
                self.assertEqual(self.notes(), [])
                now.return_value = 5000
                self.feed.timers()
                self.feed.timers()
        self.assertEqual([note["title"] for note in self.notes()], ["toast"])
        self.assertTrue(self.notes()[0]["sound"])
        self.assertEqual([a["command"] for a in self.notes()[0]["actions"]], [["timers", "add", "5m toast"], []])
        self.assertIsNone(self.feed.next_deadline)

    def test_a_server_out_of_reach_starts_no_kubectl(self):
        with mock.patch.object(feed, "reachable", return_value=False), mock.patch.object(panels, "homelab_alerts") as ask:
            self.feed.homelab()
        ask.assert_not_called()
        self.assertEqual([line["bar"] for line in self.lines], [None])

    def test_warnings_do_not_light_the_homelab_word(self):
        warning = {"count": 0, "panel": {"status": "3 firing"}}
        with mock.patch.object(feed, "reachable", return_value=True), \
                mock.patch.object(panels, "homelab_alerts", side_effect=[warning, {**warning, "count": 1}, {"error": "offline"}]):
            for _ in range(3):
                self.feed.homelab()
        self.assertEqual([line["bar"] for line in self.lines], [None, {"text": "1 homelab alert"}, None])
        self.assertEqual(self.lines[0]["panel"], warning["panel"])
        self.assertIsNone(self.lines[2]["panel"])

    def test_wake_all_refreshes_unblocked_widgets_and_preserves_run_ids(self):
        # Only the clock collector is blocked; battery and command replies
        # must still arrive on the output stream before we release it.
        seen = threading.Event()
        changed = threading.Event()
        released = threading.Event()
        responded = threading.Event()
        clock = threading.Event()
        result = io.StringIO()
        service = feed.Feed()
        replies = []

        def send(message):
            feed.Feed.send(service, message)
            if "run" in message:
                replies.append(message)
                if len(replies) == 2:
                    responded.set()
            elif message["widget"] == "battery":
                (seen if message["bar"]["percent"] == 10 else changed).set()

        def slow_clock():
            clock.set()
            released.wait(3)

        def requests():
            self.assertTrue(clock.wait(2) and seen.wait(2))
            yield '{"refresh":"all"}\n'
            self.assertTrue(changed.wait(2))
            yield '{"run":"n1","command":[]}\n'
            yield '{"run":"s3","command":["battery","open","https://example.com"]}\n'
            self.assertTrue(responded.wait(2))
            released.set()

        service.send = send
        service.clock = slow_clock
        with mock.patch.object(feed, "INTERVALS", {"battery": 60, "clock": 60}), \
             mock.patch.object(feed, "output", side_effect=["10%; discharging;", "9%; discharging;", "9%; discharging;"]), \
             mock.patch.object(panels, "perform", side_effect=panels.ActionFailed("Traceback\nAccess denied")), \
             redirect_stdout(result):
            service.serve(requests())
        self.assertEqual(replies, [{"run": "n1", "error": ""}, {"run": "s3", "error": "Access denied"}])
        self.assertEqual([r["bar"]["percent"] for r in map(json.loads, result.getvalue().splitlines()) if "bar" in r], [10, 9])


if __name__ == "__main__":
    unittest.main()
