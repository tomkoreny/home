pragma Singleton
import Quickshell
import QtQuick

// The clock behind motion that goes on for as long as something is happening:
// working agents, a waiting one, the processor graph. An ordinary QML animation
// would redraw the bar at the screen's own rate, 240 times a second on the
// OLED; this one ticks 20 times, and only while somebody holds it. Measured on
// 29 December 2026: every redraw of the bar also makes Hyprland compose the
// screen again, which costs more than the bar itself.
Singleton {
    id: root

    property int holders: 0
    // Seconds, 20 steps in each.
    property real time: 0

    // The same for what moves by about a pixel a second, 4 steps in each.
    property int slowHolders: 0
    property real slowTime: 0

    Timer {
        interval: 50
        repeat: true
        running: root.holders > 0
        onTriggered: root.time += interval / 1000
    }

    Timer {
        interval: 250
        repeat: true
        running: root.slowHolders > 0
        onTriggered: root.slowTime += interval / 1000
    }
}
