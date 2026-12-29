import Quickshell
import Quickshell.Io
import QtQuick

Scope {
    id: root

    property var next: null
    property real now: clock.date.getTime()
    readonly property bool soon: next !== null && now >= next.start - 10 * 60000
        && now < next.start + 5 * 60000 && now < next.end
    readonly property string text: {
        if (!soon)
            return "";
        const title = next.title.replace(/\s+/g, " ").trim();
        const short = title.length > 24 ? title.slice(0, 23).trim() + "…" : title;
        const minutes = Math.ceil((next.start - now) / 60000);
        return minutes > 0 ? `${short} in ${minutes} min` : `${short} now`;
    }

    function join(): void {
        if (next?.link)
            Quickshell.execDetached(["@barPanels@", "clock", "open", next.link]);
    }

    // Align countdowns to the wall clock, including after suspend. The
    // collector is separate: this only reads its local file.
    SystemClock {
        id: clock
        precision: SystemClock.Minutes
        onDateChanged: reader.running = true
    }

    Process {
        id: reader
        command: ["@barPanels@", "appointment"]
        running: true
        stdout: SplitParser {
            onRead: line => root.next = JSON.parse(line).next
        }
    }
}
