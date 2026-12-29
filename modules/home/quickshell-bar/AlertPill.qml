import QtQuick

// A count that asks for something, the bar's only red shape for it. It pops in
// and takes no room at zero.
Rectangle {
    id: root

    property int count: 0
    // The last count, so that it does not read 0 while it shrinks away.
    property int drawn: 0

    anchors.verticalCenter: parent?.verticalCenter
    width: count > 0 ? Math.max(18, label.implicitWidth + 11) : 0
    height: 18
    radius: 6
    visible: width > 0.5
    scale: count > 0 ? 1 : 0.4
    opacity: count > 0 ? 1 : 0
    color: Look.alert

    onCountChanged: if (count > 0) drawn = count
    Component.onCompleted: drawn = count

    Behavior on width {
        NumberAnimation { duration: 260; easing.type: Easing.OutQuint }
    }
    Behavior on scale {
        NumberAnimation { duration: 340; easing.type: Easing.OutBack; easing.overshoot: 2 }
    }
    Behavior on opacity {
        NumberAnimation { duration: 180 }
    }

    Text {
        id: label

        anchors.centerIn: parent
        text: root.drawn
        color: Look.ink
        font.family: Look.font
        font.pixelSize: 11
        font.weight: Font.Bold
    }
}
