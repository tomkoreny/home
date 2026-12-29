import Quickshell
import Quickshell.Io
import QtQuick

Scope {
    id: root

    property var snapshot: ({})
    readonly property var alerts: snapshot.alerts ?? []
    // Only urgent targets light the bar. The panel groups all firing
    // targets by rule, including long-lived capacity warnings.
    readonly property int count: snapshot.count ?? 0
    readonly property bool needsAttention: count > 0
    readonly property string text: needsAttention ? `${count} homelab alert${count === 1 ? "" : "s"}` : ""
    readonly property string error: snapshot.error ?? ""
    readonly property var panel: snapshot.panel ?? ({ title: "Homelab alerts" })

    Process {
        id: reader
        command: ["@barPanels@", "alerts"]
        stdout: SplitParser {
            onRead: line => root.snapshot = JSON.parse(line)
        }
        onExited: code => {
            if (code !== 0)
                root.snapshot = { error: "Could not read the homelab alerts" };
        }
    }

    Timer {
        interval: 120000
        triggeredOnStart: true
        running: true
        repeat: true
        onTriggered: reader.running = true
    }
}
