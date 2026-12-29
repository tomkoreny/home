import QtQuick

// A small drawing that folds away while its numbers fold out.
Item {
    id: root

    default property alias shape: shapeRow.data
    property alias number: numberRow.data
    property bool numbers: false
    property real progress: numbers ? 1 : 0

    height: 30
    width: shapeRow.width * (1 - progress) + numberRow.width * progress
    clip: progress > 0 && progress < 1

    Behavior on progress {
        NumberAnimation { duration: 360; easing.type: Easing.OutQuint }
    }

    Row {
        id: shapeRow

        height: parent.height
        spacing: 7
        visible: opacity > 0
        opacity: 1 - root.progress
    }

    Row {
        id: numberRow

        height: parent.height
        spacing: 7
        visible: opacity > 0
        opacity: root.progress
    }
}
