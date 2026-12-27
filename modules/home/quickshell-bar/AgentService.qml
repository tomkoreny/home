import Quickshell
import Quickshell.Io
import QtQuick

// The agents of both Herdrs and Tern: the agents panel's model and how many are
// in each state, from a `bar-panels watch` that prints them whenever something
// changes.
Scope {
    id: root

    property var model: ({ title: "Agents", empty: "Looking for agents…" })
    // By state (see AGENT_SECTIONS in panels.py); null while neither runs.
    property var counts: null
    readonly property int working: counts?.working ?? 0
    readonly property int blocked: counts?.blocked ?? 0

    readonly property string summary: {
        if (counts === null)
            return "Neither Herdr nor Tern is running";
        const parts = [
            [counts.blocked, "waiting for you"],
            [counts.working, "working"],
            [counts.unread, "finished, not seen yet"],
            [counts.idle, "idle"]
        ].filter(part => part[0] > 0).map(part => part.join(" "));
        return parts.length > 0 ? parts.join("\n") : "No agents";
    }

    // An agent has finished and nobody was looking at it.
    signal finished

    Process {
        id: watcher

        command: ["@barPanels@", "watch"]
        running: true
        stdout: SplitParser {
            onRead: line => {
                const news = JSON.parse(line);
                root.model = news.model;
                root.counts = news.counts;
                if (news.finished)
                    root.finished();
            }
        }
        onExited: restart.start()
    }

    Timer {
        id: restart

        interval: 10000
        onTriggered: watcher.running = true
    }
}
