import QtQuick

// A level from 0 to 1. The notch, where there is one, marks how much time is
// left: a level shorter than its notch runs out before the reset.
Rectangle {
    id: root

    property real level: 0
    property real notch: -1
    property color hue: Look.text
    // Off for a level that creeps, where easing every step never ends.
    property bool eased: true

    width: 42
    height: 5
    radius: height / 2
    color: Look.track

    Rectangle {
        width: Math.max(parent.height, parent.width * Math.max(0, Math.min(1, root.level)))
        height: parent.height
        radius: parent.radius
        visible: root.level > 0
        color: root.hue

        Behavior on width {
            enabled: root.eased
            NumberAnimation { duration: 700; easing.type: Easing.OutQuint }
        }
        Behavior on color {
            ColorAnimation { duration: 400 }
        }
    }

    Rectangle {
        x: parent.width * Math.max(0, Math.min(1, root.notch)) - 1
        y: -2
        width: 2
        height: parent.height + 4
        radius: 1
        visible: root.notch >= 0
        color: Look.text
    }
}
