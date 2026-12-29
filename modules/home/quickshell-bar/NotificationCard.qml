import Quickshell
import Quickshell.Services.Notifications
import QtQuick

// One notification, without a frame of its own: it lies on the glass of the
// centre or of the calendar panel.
Item {
    id: card

    required property var entry
    property bool banner: false
    readonly property var notification: entry ? entry.notification : null
    readonly property bool critical: notification !== null && notification.urgency === NotificationUrgency.Critical
    readonly property var actions: notification ? notification.actions.filter(action => action.identifier !== "default") : []
    readonly property var defaultAction: notification ? notification.actions.find(action => action.identifier === "default") ?? null : null
    readonly property string iconSource: {
        if (!notification)
            return "";
        if (notification.image !== "")
            return notification.image;
        const named = notification.appIcon || DesktopEntries.heuristicLookup(notification.desktopEntry || notification.appName)?.icon || "";
        return named !== "" ? Quickshell.iconPath(named, true) : "";
    }

    signal closeRequested

    implicitHeight: Math.max(38, words.height) + (banner ? 26 : 14)

    Rectangle {
        anchors.fill: parent
        anchors.margins: 5
        radius: 14
        color: Look.hover
        opacity: whole.containsMouse && card.defaultAction !== null ? 1 : 0

        Behavior on opacity {
            NumberAnimation { duration: 140 }
        }
    }

    MouseArea {
        id: whole

        anchors.fill: parent
        hoverEnabled: true
        cursorShape: card.defaultAction !== null ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: card.defaultAction?.invoke()
    }

    Rectangle {
        id: mark

        x: 14
        y: card.banner ? 10 : 6
        width: 38
        height: 38
        radius: 11
        color: Look.tint(card.critical ? Look.alert : Look.accent, 0.2)

        Image {
            id: picture

            anchors.centerIn: parent
            width: 30
            height: 30
            source: card.iconSource
            sourceSize.width: 60
            sourceSize.height: 60
            fillMode: Image.PreserveAspectFit
            visible: status === Image.Ready
        }

        Text {
            anchors.centerIn: parent
            visible: !picture.visible
            text: card.notification?.appName.toLowerCase() === "omp" ? "π" : String.fromCodePoint(card.critical ? 0xF0026 : 0xF009A)
            color: card.critical ? Look.alert : Look.accent
            font.family: Look.font
            font.pixelSize: 18
        }
    }

    Column {
        id: words

        x: mark.x + mark.width + 12
        y: mark.y
        width: card.width - x - 44
        spacing: 1

        Text {
            width: parent.width
            text: card.notification?.appName ?? ""
            color: card.critical ? Look.alert : Look.subdued
            elide: Text.ElideRight
            textFormat: Text.PlainText
            font.family: Look.font
            font.pixelSize: 11
        }
        Text {
            width: parent.width
            text: card.notification?.summary ?? ""
            color: Look.text
            elide: Text.ElideRight
            textFormat: Text.PlainText
            font.family: Look.font
            font.pixelSize: 14
            font.weight: Font.DemiBold
        }
        Text {
            width: parent.width
            visible: text !== ""
            text: card.notification?.body ?? ""
            color: Look.text
            wrapMode: Text.Wrap
            maximumLineCount: card.banner ? 4 : 6
            elide: Text.ElideRight
            textFormat: Text.PlainText
            font.family: Look.font
            font.pixelSize: 13
        }

        Flow {
            width: parent.width
            topPadding: 8
            spacing: 7
            visible: card.actions.length > 0

            Repeater {
                model: card.actions

                Rectangle {
                    id: button

                    required property var modelData

                    width: Math.min(label.implicitWidth + 24, words.width)
                    height: 27
                    radius: 9
                    color: buttonMouse.containsMouse ? Look.accent : Look.hover

                    Behavior on color {
                        ColorAnimation { duration: 140 }
                    }

                    Text {
                        id: label

                        anchors.centerIn: parent
                        width: Math.min(implicitWidth, words.width - 24)
                        text: button.modelData.text
                        color: buttonMouse.containsMouse ? Look.ink : Look.text
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        font.family: Look.font
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                    }

                    MouseArea {
                        id: buttonMouse

                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: button.modelData.invoke()
                    }
                }
            }
        }
    }

    Rectangle {
        x: card.width - width - 12
        y: mark.y
        width: 24
        height: 24
        radius: 8
        color: closeMouse.containsMouse ? Look.hover : "transparent"

        Text {
            anchors.centerIn: parent
            text: String.fromCodePoint(0xF0156)
            color: closeMouse.containsMouse ? Look.text : Look.subdued
            font.family: Look.font
            font.pixelSize: 13
        }

        MouseArea {
            id: closeMouse

            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: card.closeRequested()
        }
    }
}
