import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import QtQuick

PanelWindow {
    id: bar
    required property var shellRoot
    required property var clockService
    required property var notificationService
    required property var headsetService
    required property var upgradeStatusService
    required property var backupStatusService
    required property var overlayController
    required property var panelController
    required property var agentService
    required property var headsetPopupController
    required property var volumePopupController
    required property var timerService
    required property var todoService
    required property var workService
    required property var usageService

    required property var modelData
    readonly property var displayMonitor: Hyprland.monitors.values.find(monitor => monitor.name === modelData.name) ?? null
    readonly property var displayWorkspace: displayMonitor ? displayMonitor.activeWorkspace : null
    readonly property bool singleWindowMode: {
        if (displayWorkspace === null)
            return false;
        let tiledCount = 0;
        for (const toplevel of displayWorkspace.toplevels.values) {
            const state = toplevel.lastIpcObject;
            if (state.mapped === true && state.hidden === false && state.floating === false)
                tiledCount++;
        }
        return tiledCount === 1;
    }
    readonly property bool primary: modelData.name === shellRoot.primaryOutput
    readonly property bool statusHost: modelData.name === shellRoot.statusOutput
    readonly property bool videoHidden: primary && shellRoot.videoMode

    function updatePopupAnchors(): void {
        if (!statusHost)
            return;
        shellRoot.panelAnchors = {
            herdr: herdrHost,
            timers: timerHost,
            ai: aiHost,
            todos: todoHost,
            work: workIndicator,
            clock: barClock,
            fallback: statusIsland
        };
        shellRoot.headsetAnchor = headsetBatteries;
        shellRoot.volumeAnchor = volumeText;
    }
    onStatusHostChanged: updatePopupAnchors()
    Component.onCompleted: updatePopupAnchors()

    screen: modelData
    visible: !videoHidden
    color: singleWindowMode ? "#000000" : "transparent"
    implicitHeight: shellRoot.barHeight
    exclusiveZone: videoHidden ? 0 : shellRoot.barHeight
    aboveWindows: true

    anchors.top: true
    anchors.left: true
    anchors.right: true

    WlrLayershell.namespace: `tom-bar-${modelData.name}`
    WlrLayershell.layer: WlrLayer.Top
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

    mask: Region {
        Region {
            item: workspaceIsland
            radius: workspaceIsland.radius
        }
        Region {
            item: statusIsland.visible ? statusIsland : null
            radius: statusIsland.radius
        }
    }

    WorkspaceStrip {
        id: workspaceIsland
        bar: bar
    }
    Rectangle {
        id: statusIsland

        x: parent.width - width - 6
        y: 3
        width: statusRow.implicitWidth + 12
        height: 30
        radius: bar.singleWindowMode ? 0 : 8
        visible: bar.statusHost
        color: bar.singleWindowMode ? "transparent" : "@surface@"
        border.width: bar.singleWindowMode ? 0 : 1
        border.color: "@border@"

        Row {
            id: statusRow

            anchors.centerIn: parent
            height: 26
            spacing: 3

            // One indicator per watched unit. Each stays hidden until its unit
            // fails or stops reporting, or, where the service sets a grace
            // period, has not reported at all that long after boot; the last
            // two both read `no <label>`.
            Repeater {
                model: [upgradeStatusService, backupStatusService]

                Row {
                    id: attention
                    required property var modelData

                    visible: modelData.needsAttention
                    height: statusRow.height
                    spacing: statusRow.spacing

                    Item {
                        width: attentionText.implicitWidth + 12
                        height: parent.height

                        Text {
                            id: attentionText
                            anchors.centerIn: parent
                            text: attention.modelData.failed ? `󰀦 ${attention.modelData.label}` : `󰀦 no ${attention.modelData.label}`
                            color: "@muted@"
                            font.family: "@fontFamily@"
                            font.pixelSize: 12
                            font.weight: Font.DemiBold
                        }

                        MouseArea {
                            id: attentionMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: panelController.toggle(attention.modelData.label, attentionMouse)

                            HoverPopover {
                                anchorItem: attentionMouse
                                hovered: attentionMouse.containsMouse && !panelController.isOpen(attention.modelData.label)
                                text: [attention.modelData.panel.title].concat(attention.modelData.panel.lines.map(line => line.text)).join("\n")
                                alignRight: true
                            }
                        }
                    }
                    Rectangle {
                        width: 1
                        height: 16
                        anchors.verticalCenter: parent.verticalCenter
                        color: "@border@"
                    }
                }
            }

            Item {
                id: herdrHost

                width: herdrText.implicitWidth + 12
                height: parent.height

                // Lit for a moment when an agent has finished.
                Rectangle {
                    id: agentHighlight

                    anchors.centerIn: parent
                    width: parent.width
                    height: 22
                    radius: 6
                    color: "@accent@"
                    opacity: 0

                    SequentialAnimation {
                        id: agentFinished

                        NumberAnimation { target: agentHighlight; property: "opacity"; to: 1; duration: 330; easing.type: Easing.InOutSine }
                        PauseAnimation { duration: 5000 }
                        NumberAnimation { target: agentHighlight; property: "opacity"; to: 0; duration: 330; easing.type: Easing.InOutSine }
                    }

                    Connections {
                        target: agentService

                        function onFinished(): void {
                            agentFinished.restart();
                        }
                    }
                }

                Text {
                    id: herdrText

                    anchors.centerIn: parent
                    text: agentService.counts === null ? "π –" : agentService.blocked > 0 ? `π ${agentService.working}  󰅖 ${agentService.blocked}` : `π ${agentService.working}`
                    color: agentHighlight.opacity > 0.5 ? "#11111b" : agentService.blocked > 0 ? "@muted@" : agentService.working > 0 ? "@accent@" : "@subdued@"
                    font.family: "@fontFamily@"
                    font.pixelSize: 12
                    font.weight: Font.DemiBold
                }

                MouseArea {
                    id: herdrMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: panelController.toggle("herdr", herdrHost)

                    HoverPopover {
                        anchorItem: herdrMouse
                        hovered: herdrMouse.containsMouse && !panelController.isOpen("herdr")
                        text: agentService.summary
                        alignRight: true
                    }
                }
            }
            Rectangle {
                width: 1
                height: 16
                anchors.verticalCenter: parent.verticalCenter
                color: "@border@"
            }

            Item {
                id: timerHost

                width: timerText.implicitWidth + 12
                height: parent.height

                Text {
                    id: timerText

                    anchors.centerIn: parent
                    text: timerService.nextTimer ? `󰔛 ${timerService.formatRemaining(timerService.remaining(timerService.nextTimer))}${timerService.activeCount > 1 ? ` +${timerService.activeCount - 1}` : ""}` : "󰔛"
                    color: timerService.nextTimer ? "@accent@" : "@subdued@"
                    font.family: "@fontFamily@"
                    font.pixelSize: 12
                    font.weight: Font.DemiBold
                }

                MouseArea {
                    id: timerMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: panelController.toggle("timers", timerHost)

                    HoverPopover {
                        anchorItem: timerMouse
                        hovered: timerMouse.containsMouse && !panelController.isOpen("timers")
                        text: timerService.nextTimer ? `${timerService.nextTimer.name} · ${timerService.formatRemaining(timerService.remaining(timerService.nextTimer))}` : "Create a timer"
                        alignRight: true
                    }
                }
            }

            Rectangle {
                width: 1
                height: 16
                anchors.verticalCenter: parent.verticalCenter
                color: "@border@"
            }

            AiUsageIndicator {
                id: aiHost

                root: shellRoot
                panelController: bar.panelController
            }
            Rectangle {
                width: 1
                height: 16
                anchors.verticalCenter: parent.verticalCenter
                color: "@border@"
            }

            Item {
                id: todoHost

                width: todoText.implicitWidth + 12
                height: parent.height

                Text {
                    id: todoText

                    anchors.centerIn: parent
                    text: todoService.overdueCount > 0 ? `󰄬 ${todoService.todayCount}  󰅖 ${todoService.overdueCount}` : `󰄬 ${todoService.todayCount}`
                    color: todoService.overdueCount > 0 ? "@muted@" : todoService.todayCount > 0 ? "@accent@" : "@subdued@"
                    font.family: "@fontFamily@"
                    font.pixelSize: 12
                    font.weight: Font.DemiBold
                }

                MouseArea {
                    id: todoMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: panelController.toggle("todos", todoHost)

                    HoverPopover {
                        anchorItem: todoMouse
                        hovered: todoMouse.containsMouse && !panelController.isOpen("todos")
                        text: todoService.stale ? `Notion tasks · stale · ${todoService.error}` : `${todoService.overdueCount} overdue · ${todoService.todayCount} today`
                        alignRight: true
                    }
                }
            }

            Rectangle {
                visible: workIndicator.visible
                width: 1
                height: 16
                anchors.verticalCenter: parent.verticalCenter
                color: "@border@"
            }

            Item {
                id: workIndicator
                visible: workService.enabled && workService.actionableCount > 0
                width: workText.implicitWidth + 12
                height: parent.height

                Text {
                    id: workText
                    anchors.centerIn: parent
                    text: ` ${workService.actionableCount}${workService.stale ? " !" : ""}`
                    color: workService.stale ? "@muted@" : "@accent@"
                    font.family: "@fontFamily@"
                    font.pixelSize: 12
                    font.weight: Font.DemiBold
                }

                MouseArea {
                    id: workMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: panelController.toggle("work", workIndicator)

                    HoverPopover {
                        anchorItem: workMouse
                        hovered: workMouse.containsMouse && !panelController.isOpen("work")
                        text: @workProviderLabel@ + (workService.stale
                            ? ` · stale · ${workService.error || "Waiting for refresh"}`
                            : ` · ${workService.actionableCount} actionable tasks assigned to you`)
                        alignRight: true
                    }
                }
            }

            Rectangle {
                width: 1
                height: 16
                anchors.verticalCenter: parent.verticalCenter
                color: "@border@"
            }

            SystemUsageIndicator {
                service: usageService
            }
            Rectangle {
                width: 1
                height: 16
                anchors.verticalCenter: parent.verticalCenter
                color: "@border@"
            }

            Item {
                width: audioRow.implicitWidth + 12
                height: parent.height

                Row {
                    id: audioRow

                    anchors.centerIn: parent
                    spacing: 5

                    Text {
                        id: volumeText
                        text: `${shellRoot.audioIcon()}  ${shellRoot.volumePercent}%`
                        color: shellRoot.audioMuted ? "@muted@" : "@text@"
                        font.family: "@fontFamily@"
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                    }

                    // Arctis batteries on the base's own 4-bar scale: the
                    // headset while it is on, then the spare charging in the
                    // base. Clicking them opens the headset settings.
                    Row {
                        id: headsetBatteries

                        // Bind to service state: a child's `visible` turns
                        // false with its parent's and would latch this off.
                        visible: headsetService.showHeadsetBattery || headsetService.showSpareBattery
                        spacing: 3

                        Text {
                            id: headsetBattery
                            visible: headsetService.showHeadsetBattery
                            text: headsetService.batteryIcon()
                            color: headsetService.batteryLow() ? "@muted@" : "@text@"
                            font.family: "@fontFamily@"
                            font.pixelSize: 12
                            font.weight: Font.DemiBold
                        }

                        Text {
                            id: spareBattery
                            visible: headsetService.showSpareBattery
                            text: headsetService.spareIcon()
                            color: "@subdued@"
                            font.family: "@fontFamily@"
                            font.pixelSize: 12
                            font.weight: Font.DemiBold
                        }
                    }
                }

                MouseArea {
                    id: audioMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.LeftButton | Qt.MiddleButton
                    cursorShape: Qt.PointingHandCursor
                    onClicked: mouse => {
                        if (mouse.button === Qt.MiddleButton) {
                            shellRoot.toggleMute();
                            return;
                        }
                        const point = headsetBatteries.mapFromItem(audioMouse, mouse.x, mouse.y);
                        if (headsetBatteries.visible && headsetBatteries.contains(point))
                            headsetPopupController.toggle();
                        else
                            volumePopupController.toggle();
                    }

                    HoverPopover {
                        anchorItem: audioMouse
                        hovered: audioMouse.containsMouse && !headsetPopupController.shown && !volumePopupController.shown
                        text: (shellRoot.audioMuted ? `Muted · ${shellRoot.volumePercent}%` : `Volume · ${shellRoot.volumePercent}%`)
                            + (headsetService.displayConnected || headsetService.status === "error" ? `\n${headsetService.tooltip()}` : "")
                        alignRight: true
                    }
                }
            }

            Rectangle {
                width: 1
                height: 16
                anchors.verticalCenter: parent.verticalCenter
                visible: trayRow.visible
                color: "@border@"
            }

            TrayArea {
                id: trayRow
                overlays: overlayController
            }
            Rectangle {
                visible: barClock.visible
                width: 1
                height: 16
                anchors.verticalCenter: parent.verticalCenter
                color: "@border@"
            }

            Item {
                id: barClock
                // The Arctis base's OLED shows the clock while it answers.
                visible: !headsetService.displayConnected
                width: clockRows.implicitWidth + 12
                height: parent.height

                Column {
                    id: clockRows

                    anchors.centerIn: parent
                    spacing: -1

                    Text {
                        text: `󰥔 ${Qt.formatDateTime(clockService.date, shellRoot.showSeconds ? "HH:mm:ss" : "HH:mm")}`
                        color: "@text@"
                        font.family: "@fontFamily@"
                        font.pixelSize: 9
                        font.weight: Font.DemiBold
                    }

                    Text {
                        text: `󰃭 ${Qt.formatDateTime(clockService.date, "ddd d MMM")}`
                        color: "@text@"
                        font.family: "@fontFamily@"
                        font.pixelSize: 9
                        font.weight: Font.DemiBold
                    }
                }

                MouseArea {
                    id: clockMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.LeftButton | Qt.MiddleButton
                    cursorShape: Qt.PointingHandCursor
                    onClicked: mouse => {
                        if (mouse.button === Qt.MiddleButton)
                            shellRoot.showSeconds = !shellRoot.showSeconds;
                        else
                            panelController.toggle("clock", barClock);
                    }

                    HoverPopover {
                        anchorItem: clockMouse
                        hovered: clockMouse.containsMouse && !panelController.isOpen("clock")
                        text: Qt.formatDateTime(clockService.date, "dddd, d MMMM yyyy")
                        alignRight: true
                    }
                }
            }

            Rectangle {
                width: 1
                height: 16
                anchors.verticalCenter: parent.verticalCenter
                color: "@border@"
            }

            Item {
                id: notificationBell

                width: 34
                height: parent.height

                Text {
                    anchors.centerIn: parent
                    text: notificationService.doNotDisturb ? "󰂛" : "󰂚"
                    color: notificationService.doNotDisturb ? "@muted@" : notificationService.unreadCount > 0 ? "@accent@" : "@text@"
                    font.family: "@fontFamily@"
                    font.pixelSize: 15
                }

                Rectangle {
                    anchors.top: parent.top
                    anchors.right: parent.right
                    anchors.topMargin: 1
                    anchors.rightMargin: 1
                    visible: notificationService.unreadCount > 0
                    width: Math.max(14, unreadLabel.implicitWidth + 6)
                    height: 14
                    radius: 7
                    color: "@accent@"

                    Text {
                        id: unreadLabel

                        anchors.centerIn: parent
                        text: notificationService.unreadCount
                        color: "#11111b"
                        font.family: "@fontFamily@"
                        font.pixelSize: 9
                        font.weight: Font.Bold
                    }
                }

                MouseArea {
                    id: notificationMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: notificationService.toggleCenter()

                    HoverPopover {
                        anchorItem: notificationMouse
                        hovered: notificationMouse.containsMouse && !notificationService.centerVisible
                        text: notificationService.doNotDisturb ? `Do Not Disturb · ${notificationService.unreadCount} unread` : `${notificationService.unreadCount} unread notifications`
                        alignRight: true
                    }
                }
            }

            Rectangle {
                width: 1
                height: 16
                anchors.verticalCenter: parent.verticalCenter
                color: "@border@"
            }

            Item {
                width: 28
                height: parent.height

                Text {
                    anchors.centerIn: parent
                    text: "󰐥"
                    color: "@muted@"
                    font.family: "@fontFamily@"
                    font.pixelSize: 14
                }

                MouseArea {
                    id: sessionMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        overlayController.dismissAll();
                        Quickshell.execDetached(["@qs@", "-c", "tom-osd", "ipc", "call", "session", "reveal"]);
                    }

                    HoverPopover {
                        anchorItem: sessionMouse
                        hovered: sessionMouse.containsMouse
                        text: "Session"
                        alignRight: true
                    }
                }
            }
        }
    }
}
