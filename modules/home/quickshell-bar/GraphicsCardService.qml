import Quickshell
import Quickshell.Io
import QtQuick

Scope {
    id: root

    property bool watching: false
    property int percent: 0
    property int temperature: 0
    property int memoryUsedMib: 0
    property int memoryTotalMib: 0
    property real watts: 0

    // Use the utility from the running system, matching the loaded driver.
    Process {
        command: [
            "/run/current-system/sw/bin/nvidia-smi", "--id=0",
            "--query-gpu=utilization.gpu,temperature.gpu,memory.used,memory.total,power.draw",
            "--format=csv,noheader,nounits", "--loop=2"
        ]
        running: root.watching
        stdout: SplitParser {
            onRead: line => {
                const values = line.split(",").map(Number);
                if (values.length !== 5 || !values.every(Number.isFinite))
                    return;
                root.percent = values[0];
                root.temperature = values[1];
                root.memoryUsedMib = values[2];
                root.memoryTotalMib = values[3];
                root.watts = values[4];
            }
        }
    }
}
