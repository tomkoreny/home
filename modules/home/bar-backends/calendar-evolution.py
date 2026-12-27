#!/usr/bin/env python3
"""Collect the events of Evolution's calendars for the bar's clock panel.

    bar-calendar OUTPUT MONTHS LINK_PATTERN_FILE

Reads the calendars ticked in Evolution, which holds the accounts, from the
start of last month until MONTHS months after this one and writes them to
OUTPUT in the shape calendar-macos.m writes on the Mac. LINK_PATTERN_FILE holds
the expression that finds a call's link in an event.
"""

import json
import re
import sys
from datetime import date, datetime
from pathlib import Path

import gi

gi.require_version("ECal", "2.0")
gi.require_version("EDataServer", "1.2")
gi.require_version("ICalGLib", "3.0")
from gi.repository import ECal, EDataServer, GLib  # noqa: E402

# Nothing tells when a refresh is done. The calendars on this machine showed up
# to date well within this.
SYNC_SECONDS = 20
DO_NOT_WAIT = 0xFFFFFFFF


def month_start(day: date, months: int) -> date:
    index = day.year * 12 + day.month - 1 + months
    return date(index // 12, index % 12 + 1, 1)


def local_text(moment) -> str:
    """An iCalendar time as a local date, or date and time."""
    if moment.is_date():
        return f"{moment.get_year():04}-{moment.get_month():02}-{moment.get_day():02}"
    return datetime.fromtimestamp(moment.as_timet_with_zone(moment.get_timezone())).isoformat()


def read_events(client, calendar: str, start: int, end: int, link: re.Pattern) -> list[dict]:
    events = []

    def add(component, first, last, *_) -> bool:
        source = component.as_ical_string().replace("\r\n ", "")
        found = link.search(source)
        events.append(
            {
                "title": component.get_summary() or "",
                "start": local_text(first),
                "end": local_text(last),
                "allDay": first.is_date(),
                "calendar": calendar,
                "location": component.get_location() or "",
                "link": found.group() if found else "",
            }
        )
        return True

    client.generate_instances_sync(start, end, None, add)
    return events


def calendar_name(registry, source) -> str:
    """The calendar's name, or its account's when it is just called Calendar."""
    name = source.get_display_name()
    account = registry.ref_source(source.get_parent()) if source.get_parent() else None
    return account.get_display_name() if account and name == "Calendar" else name


def main() -> None:
    output, months, pattern_file = Path(sys.argv[1]), int(sys.argv[2]), Path(sys.argv[3])
    link = re.compile(pattern_file.read_text().strip())
    today = date.today()
    start, end = (
        int(datetime.combine(month_start(today, shift), datetime.min.time()).timestamp()) for shift in (-1, months + 1)
    )

    registry = EDataServer.SourceRegistry.new_sync(None)
    clients, failed = [], []
    for source in registry.list_enabled(EDataServer.SOURCE_EXTENSION_CALENDAR):
        if not source.get_extension(EDataServer.SOURCE_EXTENSION_CALENDAR).get_selected():
            continue
        try:
            client = ECal.Client.connect_sync(source, ECal.ClientSourceType.EVENTS, DO_NOT_WAIT, None)
            if client.check_refresh_supported():
                client.refresh_sync(None)
            clients.append((source, client))
        except GLib.Error as error:
            print(f"{source.get_display_name()}: {error.message}", file=sys.stderr)
            failed.append(source)

    loop = GLib.MainLoop()
    GLib.timeout_add_seconds(SYNC_SECONDS, loop.quit)
    loop.run()

    events = []
    for source, client in clients:
        events += read_events(client, calendar_name(registry, source), start, end, link)
        # A calendar that cannot be reached still answers from its cache.
        if source.get_connection_status() != EDataServer.SourceConnectionStatus.CONNECTED:
            failed.append(source)

    result: dict = {"events": sorted(events, key=lambda event: event["start"])}
    if failed:
        accounts = {registry.ref_source(source.get_parent()) if source.get_parent() else source for source in failed}
        names = ", ".join(sorted({account.get_display_name() for account in accounts}))
        result["error"] = f"Evolution could not refresh {names}"
    output.parent.mkdir(parents=True, exist_ok=True)
    unfinished = output.with_suffix(".tmp")
    unfinished.touch(mode=0o600)
    unfinished.write_text(json.dumps(result, ensure_ascii=False))
    unfinished.replace(output)


if __name__ == "__main__":
    main()
