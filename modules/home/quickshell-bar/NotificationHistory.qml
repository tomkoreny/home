import QtQuick

// Past notifications, beside the calendar in the centre's panel.
Item {
    id: root

    required property var service

    component Button: Rectangle {
        id: button

        property string text: ""
        property bool on: false
        signal pressed

        width: label.implicitWidth + 22
        height: 27
        radius: 9
        opacity: enabled ? 1 : 0.45
        color: on || mouse.containsMouse ? Look.accent : Look.hover
        Accessible.role: Accessible.Button
        Accessible.name: text

        Text {
            id: label

            anchors.centerIn: parent
            text: button.text
            color: button.on || mouse.containsMouse ? Look.ink : Look.text
            font.family: Look.font
            font.pixelSize: 12
            font.weight: Font.DemiBold
        }

        MouseArea {
            id: mouse

            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: button.pressed()
        }
    }

    Item {
        id: header

        width: parent.width
        height: 27

        Text {
            x: 14
            anchors.verticalCenter: parent.verticalCenter
            text: "Notifications"
            color: Look.text
            font.family: Look.font
            font.pixelSize: 15
            font.weight: Font.DemiBold
        }

        Row {
            anchors.right: parent.right
            spacing: 7

            Button {
                text: "Do not disturb"
                on: root.service.doNotDisturb
                onPressed: root.service.toggleDoNotDisturb()
            }
            Button {
                text: "Clear all"
                enabled: root.service.entries.length > 0
                onPressed: root.service.clearAll()
            }
        }
    }

    Flickable {
        y: header.height + 8
        width: parent.width
        height: parent.height - y
        contentHeight: column.height
        boundsBehavior: Flickable.StopAtBounds
        clip: true

        Column {
            id: column

            width: parent.width

            Repeater {
                model: root.service.entries

                NotificationCard {
                    required property var modelData

                    width: column.width
                    entry: modelData
                    onCloseRequested: modelData.notification.dismiss()
                }
            }
        }
    }

    Text {
        x: 14
        y: header.height + 14
        width: parent.width - 28
        visible: root.service.entries.length === 0
        text: root.service.doNotDisturb
            ? "Nothing new. New ones wait here quietly while Do not disturb is on."
            : "Nothing new. Messages, finished agents and timers show up here."
        color: Look.subdued
        wrapMode: Text.Wrap
        font.family: Look.font
        font.pixelSize: 13
    }
}
