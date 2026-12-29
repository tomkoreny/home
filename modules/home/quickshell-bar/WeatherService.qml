import Quickshell
import Quickshell.Io
import QtQuick

Scope {
    id: root

    property var report: ({})
    readonly property bool available: report.updatedAt > 0
    readonly property int code: report.code ?? -1
    readonly property real temperature: report.temperature ?? 0
    readonly property string words: describe(code)
    readonly property var daily: report.daily ?? []
    readonly property string error: report.error ?? ""
    readonly property string text: available ? `${Math.round(temperature)} °C, ${words}` : ""

    function describe(code: int): string {
        if (code < 0) return "";
        if (code <= 1) return "clear";
        if (code === 2) return "partly cloudy";
        if (code === 3) return "overcast";
        if (code <= 48) return "fog";
        if (code <= 57) return "drizzle";
        if (code <= 67 || (code >= 80 && code <= 82)) return "rain";
        if (code <= 86) return "snow";
        return "thunderstorms";
    }

    FileView {
        id: cache
        path: "@weatherFile@"
        printErrors: false
        watchChanges: true
        onFileChanged: reload()
        onLoaded: root.report = JSON.parse(text())
    }

    // The timer's first run can come after the bar starts, before there
    // is even a directory for the file watcher to follow.
    Timer {
        interval: 60000
        running: !cache.loaded
        repeat: true
        onTriggered: cache.reload()
    }
}
