pragma Singleton
import Quickshell
import QtQuick

// Colours and timings of the bar, its centre and its panels. The glass is only
// a translucent fill here: Hyprland blurs what is behind it (the layer rules
// in modules/home/hyprland).
Singleton {
    id: root

    // 0 at night, 1 by day; the glass gets denser over a bright sky.
    property real daylight: 0

    readonly property string font: "@fontFamily@"
    readonly property color text: "#e3e8fb"
    readonly property color subdued: "#b4bcdc"
    readonly property color accent: "@accent@"
    readonly property color alert: "#ff97b2"
    readonly property color warn: "#fab387"
    readonly property color ink: "#11111b"

    // One hue for each subject.
    readonly property color agents: accent
    readonly property color ai: "#d0b0fa"
    readonly property color tasks: "#a6e3a1"
    readonly property color machine: "#94e2d5"
    readonly property color sound: "#f9e2af"

    readonly property color glass: Qt.rgba(0.078, 0.071, 0.133, 0.56 + 0.13 * daylight)
    readonly property color sheet: Qt.rgba(0.078, 0.071, 0.133, 0.82)
    readonly property color hair: Qt.rgba(0.89, 0.91, 0.984, 0.14)
    readonly property color track: Qt.rgba(0.89, 0.91, 0.984, 0.22)
    readonly property color hover: Qt.rgba(0.89, 0.91, 0.984, 0.1)

    function tint(hue: color, opacity: real): color {
        return Qt.rgba(hue.r, hue.g, hue.b, opacity);
    }
}
