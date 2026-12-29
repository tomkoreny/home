import QtQuick

// One click target of a capsule. `open` says that its panel is showing, which
// also turns the shapes inside into numbers.
Item {
    id: root

    default property alias content: row.data
    property bool open: false
    property bool shown: true
    property string tooltip: ""
    property alias spacing: row.spacing
    property alias hovered: mouse.containsMouse
    signal clicked
    signal middleClicked
    signal scrolled(real steps)

    height: 30
    width: shown ? row.width + 18 : 0
    visible: width > 0.5
    opacity: shown ? 1 : 0
    clip: widthAnimation.running
    Accessible.role: Accessible.Button
    Accessible.name: tooltip
    Accessible.onPressAction: clicked()

    Behavior on width {
        NumberAnimation { id: widthAnimation; duration: 360; easing.type: Easing.OutQuint }
    }
    Behavior on opacity {
        NumberAnimation { duration: 200 }
    }

    Rectangle {
        anchors.verticalCenter: parent.verticalCenter
        width: parent.width
        height: 24
        radius: 12
        color: Look.hover
        opacity: mouse.containsMouse || root.open ? 1 : 0

        Behavior on opacity {
            NumberAnimation { duration: 160 }
        }
    }

    Row {
        id: row

        x: 9
        height: parent.height
        spacing: 6
    }

    MouseArea {
        id: mouse

        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.MiddleButton
        cursorShape: Qt.PointingHandCursor
        onClicked: event => event.button === Qt.MiddleButton ? root.middleClicked() : root.clicked()
        onWheel: wheel => root.scrolled(wheel.angleDelta.y / 120)

        HoverPopover {
            anchorItem: mouse
            hovered: mouse.containsMouse && !root.open
            text: root.tooltip
            alignRight: true
        }
    }
}
