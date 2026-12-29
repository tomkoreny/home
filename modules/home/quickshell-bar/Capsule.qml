import QtQuick

// A piece of glass in the bar. It closes to nothing while it has nothing to
// say, and loses its glass on the black bar above a lone window.
Rectangle {
    id: root

    default property alias content: row.data
    property bool flat: false
    property bool shown: true
    property alias padding: row.padding

    height: 30
    width: shown ? row.width : 0
    visible: width > 0.5
    radius: height / 2
    opacity: shown ? 1 : 0
    // While it opens or closes its contents are wider than the glass.
    clip: widthAnimation.running
    color: flat ? "transparent" : Look.glass
    border.width: flat ? 0 : 1
    border.color: Look.hair

    Behavior on width {
        NumberAnimation { id: widthAnimation; duration: 360; easing.type: Easing.OutQuint }
    }
    Behavior on opacity {
        NumberAnimation { duration: 240 }
    }
    Behavior on color {
        ColorAnimation { duration: 240 }
    }

    Row {
        id: row

        height: parent.height
        leftPadding: 4
        rightPadding: 4
    }
}
