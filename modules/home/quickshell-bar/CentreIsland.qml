import Quickshell
import Quickshell.Wayland
import QtQuick

// The capsule in the middle of the bar. At rest it says what day and time it
// is, or shortly before an appointment, what comes next. Notifications grow
// out of it, and it shrinks back when they leave. The window is as large as
// the grown shape may get, so that only its contents ever resize; clicks pass
// through everywhere else.
PanelWindow {
    id: root

    required property var targetScreen
    required property var clockService
    required property var headsetService
    required property var notificationService
    required property var appointmentService
    required property var panelController
    required property var bar // the DesktopBar on the same screen
    required property bool showSeconds
    signal secondsToggled

    // Set while the calendar is open: its sheet covers this place and draws
    // the date itself.
    readonly property bool replaced: panelController.isOpen("clock")
    // The headset base's own display already shows the time and date.
    readonly property bool based: headsetService.displayConnected
    readonly property bool flat: bar?.singleWindowMode ?? false
    // The narrow screen shows the date in its bar.
    readonly property bool roomy: !(bar?.compact ?? false)
    readonly property var notes: notificationService.bannerEntries.slice(0, 3)
    readonly property bool grown: notes.length > 0
    readonly property bool urgent: notes.some(entry => notificationService.isCritical(entry.notification))
    readonly property bool restShown: roomy
    readonly property real headHeight: grown && (based || !roomy) ? 6 : 30

    readonly property alias restItem: shape

    screen: targetScreen ?? Quickshell.screens[0]
    visible: targetScreen !== null
    color: "transparent"
    implicitWidth: 460
    implicitHeight: 560
    exclusionMode: ExclusionMode.Ignore
    anchors.top: true

    WlrLayershell.namespace: "tom-centre"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

    mask: Region {
        item: shape.visible ? shape : null
        radius: shape.radius
    }

    Rectangle {
        id: shape

        readonly property real targetWidth: root.grown ? 430 : root.restShown ? rest.implicitWidth + 30 : 0
        readonly property real targetHeight: root.grown ? root.headHeight + noteColumn.height : 30

        anchors.horizontalCenter: parent.horizontalCenter
        // Without room in the bar, notifications come from just below it.
        y: root.roomy ? 3 : (root.bar?.height ?? 36) + 5
        width: targetWidth
        height: targetHeight
        visible: !root.replaced && width > 1
        radius: root.grown ? 20 : 15
        clip: true
        color: root.flat ? (root.grown ? "#000000" : "transparent") : root.grown ? Look.sheet : Look.glass
        border.width: root.flat && !root.grown ? 0 : 1
        border.color: root.urgent ? Look.tint(Look.alert, 0.45) : Look.hair

        Behavior on width {
            NumberAnimation { duration: 460; easing.type: Easing.OutQuint }
        }
        Behavior on height {
            NumberAnimation { duration: 460; easing.type: Easing.OutQuint }
        }
        Behavior on radius {
            NumberAnimation { duration: 300 }
        }
        Behavior on color {
            ColorAnimation { duration: 260 }
        }

        // The row at the top: spread to both ends while the shape is grown.
        Item {
            id: rest

            readonly property bool announcing: root.appointmentService.soon
            readonly property real gap: 10

            readonly property var parts: [bell.shown ? bell.implicitWidth : 0, left.text !== "" ? left.implicitWidth : 0, time.width, unread.width].filter(width => width > 0)

            implicitWidth: parts.reduce((sum, width) => sum + width, 0) + gap * Math.max(0, parts.length - 1)
            x: 15
            width: parent.width - 30
            height: 30
            opacity: root.grown && (root.based || !root.roomy) ? 0 : 1
            visible: opacity > 0

            Behavior on opacity {
                NumberAnimation { duration: 180 }
            }

            Text {
                id: bell

                // Not `visible`, which also turns false with the row's own.
                readonly property bool shown: (root.based && !rest.announcing) || root.notificationService.doNotDisturb

                anchors.verticalCenter: parent.verticalCenter
                visible: shown
                text: String.fromCodePoint(root.notificationService.doNotDisturb ? 0xF009B : 0xF009A)
                color: root.notificationService.doNotDisturb ? Look.alert : Look.subdued
                font.family: Look.font
                font.pixelSize: 13
            }

            Text {
                id: left

                x: bell.shown ? bell.implicitWidth + rest.gap : 0
                anchors.verticalCenter: parent.verticalCenter
                text: rest.announcing ? root.appointmentService.text
                    : root.based ? "" : Qt.formatDateTime(root.clockService.date, "ddd d MMM")
                color: rest.announcing ? Look.warn : Look.subdued
                font.family: Look.font
                font.pixelSize: 13
                font.weight: Font.DemiBold
            }

            RollingText {
                id: time

                x: unread.width > 0 ? unread.x - rest.gap - width : parent.width - width
                anchors.verticalCenter: parent.verticalCenter
                text: root.based ? "" : Qt.formatDateTime(root.clockService.date, root.showSeconds ? "HH:mm:ss" : "HH:mm")
                size: 13
                weight: Font.Bold
            }

            Rectangle {
                id: unread

                readonly property int count: root.notificationService.unreadCount

                x: parent.width - width
                anchors.verticalCenter: parent.verticalCenter
                width: count > 0 ? Math.max(17, unreadCount.width + 10) : 0
                height: 17
                radius: 8.5
                visible: count > 0
                color: Look.accent

                RollingText {
                    id: unreadCount

                    anchors.centerIn: parent
                    text: String(unread.count)
                    color: Look.ink
                    size: 11
                    weight: Font.Bold
                }
            }
        }

        MouseArea {
            id: restMouse

            width: parent.width
            height: root.headHeight
            hoverEnabled: true
            acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
            cursorShape: Qt.PointingHandCursor
            // An announced appointment joins its call; the right button always
            // opens the calendar.
            onClicked: event => {
                if (event.button === Qt.MiddleButton)
                    root.secondsToggled();
                else if (event.button === Qt.LeftButton && rest.announcing && root.appointmentService.next?.link)
                    root.appointmentService.join();
                else
                    root.panelController.toggle("clock", shape);
            }

            HoverPopover {
                anchorItem: restMouse
                hovered: restMouse.containsMouse && !root.grown
                text: rest.announcing && root.appointmentService.next
                    ? [root.appointmentService.next.title, root.appointmentService.next.location, root.appointmentService.next.link ? "Click to join the call" : ""].filter(line => line).join("\n")
                    : Qt.formatDateTime(root.clockService.date, "dddd, d MMMM yyyy")
            }
        }

        Column {
            id: noteColumn

            y: root.headHeight
            width: 430
            anchors.horizontalCenter: parent.horizontalCenter
            opacity: root.grown ? 1 : 0

            Behavior on opacity {
                NumberAnimation { duration: 220 }
            }
            move: Transition {
                NumberAnimation { properties: "y"; duration: 360; easing.type: Easing.OutQuint }
            }

            Repeater {
                model: ScriptModel {
                    values: root.notes
                }

                Item {
                    id: note

                    required property var modelData
                    readonly property bool critical: root.notificationService.isCritical(modelData.notification)
                    // 1 when it arrives, 0 once its time is up.
                    property real life: 1

                    width: noteColumn.width
                    height: 0
                    clip: true
                    Component.onCompleted: height = Qt.binding(() => card.implicitHeight)

                    Behavior on height {
                        NumberAnimation { duration: 360; easing.type: Easing.OutQuint }
                    }

                    NotificationCard {
                        id: card

                        width: parent.width
                        entry: note.modelData
                        banner: true
                        onCloseRequested: note.modelData.notification.dismiss()
                    }

                    HoverHandler {
                        id: pointer
                    }

                    // Pauses with the pointer on it, then goes on where it was.
                    NumberAnimation on life {
                        running: !note.critical
                        paused: running && pointer.hovered
                        to: 0
                        duration: 7000
                        onFinished: root.notificationService.hideBanner(note.modelData.notification)
                    }

                    Rectangle {
                        x: 14
                        y: parent.height - 5
                        width: (parent.width - 28) * note.life
                        height: 2
                        radius: 1
                        visible: !note.critical
                        color: Look.accent
                    }
                }
            }
        }
    }
}
