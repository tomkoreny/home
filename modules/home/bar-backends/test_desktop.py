import importlib.util
import json
import sys
import tempfile
import unittest
from datetime import datetime, timedelta
from pathlib import Path
from unittest import mock
from urllib.parse import parse_qs, urlsplit

sys.dont_write_bytecode = True


def load(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(f"{name}.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


weather = load("weather")
# The installed module reads Nix's generated list of programs on import.
with mock.patch("builtins.open", mock.mock_open(read_data='{"calendarMonths": 6}')):
    panels = load("panels")


class AppointmentTests(unittest.TestCase):
    start = datetime(2026, 11, 17, 9)

    def event(self, title, offset=0, minutes=30, **fields):
        start = self.start + timedelta(minutes=offset)
        return {
            "title": title, "start": start.isoformat(), "end": (start + timedelta(minutes=minutes)).isoformat(),
            "allDay": False, "calendar": "Work", **fields,
        }

    def test_skip_all_day_and_cancelled_in_both_languages(self):
        events = [
            self.event("Holiday", allDay=True, start="2026-11-17", end="2026-11-18"),
            self.event("Canceled: Call"), self.event("CANCELLED: Lunch"), self.event("Zrušeno: Schůzka"),
        ]
        self.assertIsNone(panels.next_appointment({"events": events}, self.start))

    def test_duplicate_accounts_share_one_call_and_keep_its_details(self):
        call = self.event("Standup", link="https://example.com/call", location="Room 3")
        events = [call, self.event("Standup", calendar="Home"), self.event("standup")]
        payload = {"events": events}
        self.assertEqual(list(panels.calendar_items(payload)), [call])
        self.assertEqual(panels.next_appointment(payload, self.start), {
            "title": "Standup", "start": int(self.start.timestamp()) * 1000,
            "end": int(self.start.timestamp()) * 1000 + 1800000,
            "link": "https://example.com/call", "location": "Room 3",
        })

    def test_later_start_takes_over_then_yields_after_five_minutes(self):
        payload = {"events": [self.event("Later", 12), self.event("Review", 3), self.event("Planning")]}
        for minute, title in [(-1, "Planning"), (2, "Planning"), (3, "Review"), (7, "Review"), (8, "Later")]:
            with self.subTest(minute=minute):
                now = self.start + timedelta(minutes=minute)
                self.assertEqual(panels.next_appointment(payload, now)["title"], title)

    def test_simultaneous_starts_do_not_switch_when_the_minute_turns(self):
        payload = {"events": [self.event("Design"), self.event("Architecture")]}
        for when in (self.start - timedelta(minutes=1), self.start):
            self.assertEqual(panels.next_appointment(payload, when)["title"], "Architecture")

    def test_short_meeting_disappears_at_its_end(self):
        payload = {"events": [self.event("Quick question", minutes=2)]}
        self.assertIsNone(panels.next_appointment(payload, self.start + timedelta(minutes=2)))


class WeatherTests(unittest.TestCase):
    def setUp(self):
        self.payload = {
            "current": {
                "weather_code": 3, "temperature_2m": -2.3, "wind_speed_10m": 12, "wind_direction_10m": 270,
                "snow_depth": 0.02, "cloud_cover": 100,
            },
            "daily": {
                "time": ["2026-12-01", "2026-12-02"], "weather_code": [3, 71],
                "temperature_2m_max": [1, 0], "temperature_2m_min": [-4, -5],
            },
        }

    def test_units_and_local_daily_dates(self):
        self.assertEqual(weather.weather_report(self.payload, 1234567890000), {
            "updatedAt": 1234567890000, "code": 3, "temperature": -2.3, "windSpeed": 12,
            "windDirection": 270, "snowDepth": 0.02, "cloudCover": 100, "error": "",
            "daily": [
                {"date": "2026-12-01", "code": 3, "max": 1, "min": -4},
                {"date": "2026-12-02", "code": 71, "max": 0, "min": -5},
            ],
        })

    def test_reject_partial_forecasts_and_missing_values(self):
        self.payload["daily"]["time"].pop()
        with self.assertRaises(ValueError):
            weather.weather_report(self.payload, 1000)
        self.payload["daily"]["time"].append("2026-12-02")
        self.payload["current"]["snow_depth"] = None
        with self.assertRaises(ValueError):
            weather.weather_report(self.payload, 1000)

    def test_failed_fetch_preserves_values_and_original_timestamp(self):
        with tempfile.TemporaryDirectory() as folder:
            output = Path(folder) / "weather.json"
            previous = weather.weather_report(self.payload, 1000)
            output.write_text(json.dumps(previous))
            with mock.patch.object(weather, "urlopen", side_effect=TimeoutError("Timed out")):
                weather.refresh(output)
            stale = json.loads(output.read_text())
            self.assertIn("Timed out", stale["error"])
            self.assertEqual(stale | {"error": ""}, previous)


class AlertTests(unittest.TestCase):
    def alert(self, name, severity="critical", day=2, **status):
        return {
            "labels": {"alertname": name, "severity": severity},
            "status": {"state": "active", **status}, "startsAt": f"2026-12-{day:02d}T12:00:00Z",
            "annotations": {"summary": f"Failure on day {day}"},
        }

    def test_ignore_heartbeat_inhibitors_and_suppressed_alerts(self):
        alerts = [
            self.alert("Watchdog"), self.alert("InfoInhibitor"), self.alert("Silent", silencedBy=["id"]),
            self.alert("Inhibited", inhibitedBy=["id"]), self.alert("Waiting", state="unprocessed"),
            self.alert("Suppressed", state="suppressed"), self.alert("SpaceLow", "warning"),
        ]
        report = panels.alert_summary(panels.firing_alerts(alerts, ""))
        self.assertEqual(report["count"], 0)
        self.assertEqual([row["name"] for row in report["alerts"]], ["SpaceLow"])

    def test_group_by_rule_with_oldest_start_and_all_instances_in_grafana(self):
        alerts = [
            self.alert("Slow", "warning"), self.alert("Down"), self.alert("Notice", "info"),
            self.alert("Down", day=1), self.alert("Failed", "page"), self.alert("Broken", "error"),
        ]
        report = panels.alert_summary(panels.firing_alerts(alerts, "grafana.example.com"))
        self.assertEqual(report["count"], 4)
        sections = report["panel"]["sections"]
        self.assertEqual([(s["title"], s["note"]) for s in sections], [("Critical", 4), ("Warnings", 1), ("Other", 1)])
        self.assertEqual([row["title"] for row in sections[0]["rows"]], ["Down ×2", "Failed", "Broken"])
        row = sections[0]["rows"][0]
        self.assertEqual(row["detail"], "Failure on day 1")
        first = datetime.fromisoformat("2026-12-01T12:00:00Z").astimezone()
        self.assertEqual(row["meta"], f"Since {first:%-d %b, %H:%M}")
        url = urlsplit(row["command"][2])
        self.assertEqual(url.hostname, "grafana.example.com")
        panes = json.loads(parse_qs(url.query)["panes"][0])
        self.assertEqual(panes["a"]["queries"][0]["expr"], 'ALERTS{alertname="Down",alertstate="firing"}')


if __name__ == "__main__":
    unittest.main()
