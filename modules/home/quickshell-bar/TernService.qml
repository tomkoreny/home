import Quickshell
import Quickshell.Io
import QtQuick

// Agents in Tern, counted every two seconds by the bar backends' tern-agents,
// which prints nothing while Tern is not running.
Scope {
    id: root

    property bool enabled: true

    property bool running: false
    property int working: 0
    property int blocked: 0
    property int idle: 0

    function update(payload: string): void {
        let counts = null;
        try {
            if (payload.trim() !== "")
                counts = JSON.parse(payload);
        } catch (error) {
            console.warn(`Unable to parse Tern agents: ${error}`);
        }
        running = counts !== null;
        working = counts?.working ?? 0;
        blocked = counts?.blocked ?? 0;
        idle = counts?.idle ?? 0;
    }

    Process {
        id: reader
        command: ["@ternAgents@"]
        stdout: StdioCollector {
            onStreamFinished: root.update(this.text)
        }
    }

    Timer {
        interval: 2000
        repeat: true
        running: root.enabled
        triggeredOnStart: true
        onTriggered: reader.running = true
    }
}
