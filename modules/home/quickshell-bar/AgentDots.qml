import QtQuick

// One dot for each agent: a red one calls for an answer, blue ones breathe
// while they work, and one that has just finished turns green for a moment.
Row {
    id: root

    required property int blocked
    required property int working
    required property bool live
    // More than this many dots stop being countable; the number says the rest.
    readonly property int most: 7
    readonly property int shown: Math.min(most, blocked + working)
    property bool celebrating: false

    function celebrate(): void {
        celebrating = true;
        celebration.restart();
    }

    height: 30
    spacing: 4

    Timer {
        id: celebration
        interval: 1600
        onTriggered: root.celebrating = false
    }

    PulseHold {
        active: root.live && root.shown > 0
    }

    Repeater {
        model: root.shown

        Item {
            id: dot

            required property int index
            readonly property bool calls: index < root.blocked
            // Each dot is a little behind the one before it.
            readonly property real breath: (1 - Math.cos(2 * Math.PI * (Pulse.time / 2.6 + index * 0.17))) / 2
            readonly property real call: (Pulse.time / 2) % 1

            width: 7
            height: 7
            anchors.verticalCenter: parent.verticalCenter

            Rectangle {
                anchors.centerIn: parent
                width: 7 + 9 * dot.call
                height: width
                radius: width / 2
                visible: dot.calls
                color: "transparent"
                border.width: 1.5
                border.color: Look.alert
                opacity: 1 - dot.call
            }

            Rectangle {
                anchors.fill: parent
                radius: 3.5
                color: dot.calls ? Look.alert : Look.agents
                scale: dot.calls ? 1 : 1 - 0.36 * dot.breath
                opacity: dot.calls ? 1 : 1 - 0.42 * dot.breath
            }
        }
    }

    Rectangle {
        anchors.verticalCenter: parent.verticalCenter
        width: root.celebrating ? 11 : 0
        height: 11
        radius: 5.5
        visible: width > 0.5
        color: Look.tasks

        Behavior on width {
            NumberAnimation { duration: 340; easing.type: Easing.OutBack; easing.overshoot: 2.2 }
        }
    }

    Text {
        anchors.verticalCenter: parent.verticalCenter
        visible: root.blocked + root.working > root.most
        text: `+${root.blocked + root.working - root.most}`
        color: Look.text
        font.family: Look.font
        font.pixelSize: 11
        font.weight: Font.DemiBold
    }

    // Nobody at work: a faint dot, so that the place does not look broken.
    Rectangle {
        anchors.verticalCenter: parent.verticalCenter
        width: 7
        height: 7
        radius: 3.5
        visible: root.shown === 0 && !root.celebrating
        color: Look.track
    }
}
