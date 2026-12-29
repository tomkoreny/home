import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import QtQuick
import QtQuick.Effects
import QtQuick.Shapes

PanelWindow {
    id: bar

    required property var shellRoot
    required property var clockService
    required property var headsetService
    required property var warningServices // [{ id, service }], the units and links that can fail
    required property var overlayController
    required property var panelController
    required property var agentService
    required property var headsetPopupController
    required property var volumePopupController
    required property var timerService
    required property var todoService
    required property var workService
    required property var usageService
    required property var captureService
    required property var mediaService
    required property var unreadService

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
    // A portrait screen, which hosts the status while a video fills the OLED,
    // has no room for a centre capsule or the machine's figures.
    readonly property bool compact: width < 1700
    // Whether anyone can see this bar move.
    readonly property bool live: statusHost && visible && (displayMonitor?.lastIpcObject.dpmsStatus ?? true)

    // How much of the row is folded away to keep it clear of the centre: 1
    // leaves only the signs of the warnings, whose words are in their tooltips
    // and panels, and 2 also puts the tray behind a button.
    property int fold: 0
    property bool trayOpen: false
    readonly property real room: compact ? width - workspaceIsland.width - 24 : width / 2 - 126

    // Judged once the widths have settled, from what the row would need with
    // nothing folded, so that folding does not undo itself.
    function refit(): void {
        let words = 0;
        for (let index = 0; index < warnings.count; ++index)
            words += warnings.itemAt(index)?.wordsWidth ?? 0;
        const trayWidth = Math.max(0, tray.implicitWidth - 40);
        const whole = statusRow.width + (fold > 0 ? words : 0) + (fold > 1 && !trayOpen ? trayWidth : 0);
        fold = whole <= room ? 0 : whole - words <= room ? 1 : 2;
    }

    Timer {
        id: refitSoon
        interval: 420
        running: bar.statusHost
        onTriggered: bar.refit()
    }
    onRoomChanged: refitSoon.restart()

    function numbers(widget: string): bool {
        return shellRoot.numbersAlways || panelController.isOpen(widget);
    }

    function updatePopupAnchors(): void {
        if (!statusHost)
            return;
        shellRoot.panelAnchors = {
            herdr: agentsButton,
            timers: timersButton,
            ai: aiButton,
            todos: todosButton,
            work: workButton,
            system: systemButton,
            fallback: statusRow
        };
        shellRoot.headsetAnchor = headsetButton;
        shellRoot.volumeAnchor = volumeButton;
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
            item: statusRow.visible ? statusRow : null
        }
    }

    component Glyph: Text {
        anchors.verticalCenter: parent?.verticalCenter
        font.family: Look.font
        font.pixelSize: 13
        font.weight: Font.DemiBold
    }

    component Label: Text {
        anchors.verticalCenter: parent?.verticalCenter
        color: Look.text
        font.family: Look.font
        font.pixelSize: 12
        font.weight: Font.DemiBold
    }

    // A battery with a level from 0 to 1.
    component Battery: Item {
        id: battery

        property real level: 0
        property color hue: Look.sound
        property bool charging: false

        width: 22
        height: 12
        anchors.verticalCenter: parent?.verticalCenter

        Rectangle {
            width: 19
            height: 12
            radius: 3.5
            color: "transparent"
            border.width: 1.2
            border.color: Look.tint(battery.hue, 0.6)

            Rectangle {
                x: 2.5
                y: 2.5
                width: Math.max(0, 14 * battery.level)
                height: 7
                radius: 1.5
                color: battery.hue
                opacity: battery.charging ? 0.55 : 1

                Behavior on width {
                    NumberAnimation { duration: 600; easing.type: Easing.OutQuint }
                }
            }
        }

        Rectangle {
            x: 20
            anchors.verticalCenter: parent.verticalCenter
            width: 1.6
            height: 4
            radius: 0.8
            color: Look.tint(battery.hue, 0.6)
        }
    }

    WorkspaceStrip {
        id: workspaceIsland

        bar: bar
        unreadService: bar.unreadService
    }

    Row {
        id: statusRow

        x: parent.width - width - 6
        y: 3
        height: 30
        spacing: 6
        visible: bar.statusHost
        onWidthChanged: refitSoon.restart()

        // Things that have gone wrong. Each stays closed until its service
        // needs attention.
        Repeater {
            id: warnings

            model: bar.warningServices

            Capsule {
                id: warning

                required property var modelData
                readonly property real wordsWidth: shown ? words.implicitWidth + 6 : 0

                flat: bar.singleWindowMode
                shown: modelData.service.needsAttention
                color: flat ? Look.tint(Look.alert, 0.18) : Qt.tint(Look.glass, Look.tint(Look.alert, 0.16))
                border.width: 1
                border.color: Look.tint(Look.alert, 0.55)

                CapsuleButton {
                    open: bar.panelController.isOpen(warning.modelData.id)
                    tooltip: [warning.modelData.service.panel.title].concat((warning.modelData.service.panel.lines ?? []).map(line => line.text)).join("\n")
                    onClicked: bar.panelController.toggle(warning.modelData.id, this)

                    Glyph {
                        text: String.fromCodePoint(0xF0026)
                        color: Look.alert
                    }
                    Label {
                        id: words

                        visible: bar.fold === 0
                        text: warning.modelData.service.text
                        color: Look.alert
                    }
                }
            }
        }

        Capsule {
            flat: bar.singleWindowMode

            CapsuleButton {
                id: agentsButton

                open: bar.panelController.isOpen("herdr")
                tooltip: bar.agentService.summary
                onClicked: bar.panelController.toggle("herdr", agentsButton)

                Glyph {
                    text: "π"
                    color: Look.agents
                    font.pixelSize: 14
                }

                ShapeOrNumber {
                    numbers: bar.numbers("herdr")

                    AgentDots {
                        id: dots

                        blocked: bar.agentService.blocked
                        working: bar.agentService.working
                        live: bar.live && !bar.numbers("herdr")
                    }

                    number: [
                        RollingText {
                            anchors.verticalCenter: parent?.verticalCenter
                            text: bar.agentService.counts === null ? "–" : String(bar.agentService.working)
                        },
                        AlertPill {
                            count: bar.agentService.blocked
                        }
                    ]
                }

                Connections {
                    target: bar.agentService

                    function onFinished(): void {
                        dots.celebrate();
                    }
                }
            }

            // Only while a timer exists; the launcher and Super+R start one.
            CapsuleButton {
                id: timersButton

                readonly property var timer: bar.timerService.nextTimer ?? bar.timerService.timers[0] ?? null

                shown: timer !== null
                open: bar.panelController.isOpen("timers")
                tooltip: timer ? `${timer.name}, ${bar.timerService.formatRemaining(bar.timerService.remaining(timer))}` : ""
                onClicked: bar.panelController.toggle("timers", timersButton)

                Shape {
                    width: 16
                    height: 16
                    anchors.verticalCenter: parent.verticalCenter
                    preferredRendererType: Shape.CurveRenderer

                    ShapePath {
                        strokeWidth: 2.5
                        strokeColor: Look.track
                        fillColor: "transparent"
                        PathAngleArc { centerX: 8; centerY: 8; radiusX: 6; radiusY: 6; startAngle: 0; sweepAngle: 360 }
                    }
                    ShapePath {
                        strokeWidth: 2.5
                        strokeColor: Look.agents
                        fillColor: "transparent"
                        capStyle: ShapePath.RoundCap
                        PathAngleArc {
                            centerX: 8; centerY: 8; radiusX: 6; radiusY: 6
                            startAngle: -90
                            sweepAngle: 360 * Math.min(1, bar.timerService.remaining(timersButton.timer) / (timersButton.timer?.durationMs ?? 1))
                        }
                    }
                }

                RollingText {
                    anchors.verticalCenter: parent.verticalCenter
                    text: timersButton.timer ? bar.timerService.formatRemaining(bar.timerService.remaining(timersButton.timer)) : "0:00"
                    duration: 180
                }

                Label {
                    visible: bar.timerService.activeCount > 1
                    text: `+${bar.timerService.activeCount - 1}`
                    color: Look.subdued
                }
            }
        }

        Capsule {
            flat: bar.singleWindowMode

            CapsuleButton {
                id: aiButton

                open: bar.panelController.isOpen("ai")
                tooltip: bar.shellRoot.aiUsageTooltip()
                onClicked: bar.panelController.toggle("ai", aiButton)

                AiUsageIndicator {
                    shellRoot: bar.shellRoot
                    numbers: bar.numbers("ai")
                }
            }
        }

        Capsule {
            flat: bar.singleWindowMode

            CapsuleButton {
                id: todosButton

                open: bar.panelController.isOpen("todos")
                tooltip: bar.todoService.stale ? `Notion tasks are out of date\n${bar.todoService.error}` : `${bar.todoService.overdueCount} overdue, ${bar.todoService.todayCount} today`
                onClicked: bar.panelController.toggle("todos", todosButton)

                Glyph {
                    text: String.fromCodePoint(0xF012C)
                    color: Look.tasks
                }
                RollingText {
                    anchors.verticalCenter: parent.verticalCenter
                    text: String(bar.todoService.todayCount)
                }
                AlertPill {
                    count: bar.todoService.overdueCount
                }
            }

            CapsuleButton {
                id: workButton

                shown: bar.workService.enabled && bar.workService.actionableCount > 0
                open: bar.panelController.isOpen("work")
                tooltip: @workProviderLabel@ + (bar.workService.stale
                    ? ` is out of date\n${bar.workService.error || "Waiting for refresh"}`
                    : `, ${bar.workService.actionableCount} tasks assigned to you`)
                onClicked: bar.panelController.toggle("work", workButton)

                Glyph {
                    text: String.fromCodePoint(0xF0B1)
                    color: bar.workService.stale ? Look.alert : Look.tasks
                }
                RollingText {
                    anchors.verticalCenter: parent.verticalCenter
                    text: String(bar.workService.actionableCount)
                }
            }
        }

        Capsule {
            flat: bar.singleWindowMode
            shown: !bar.compact

            CapsuleButton {
                id: systemButton

                open: bar.panelController.isOpen("system")
                tooltip: `CPU ${bar.usageService.cpuPercent}%, memory ${bar.usageService.memoryPercent}%`
                onClicked: bar.panelController.toggle("system", systemButton)

                SystemUsageIndicator {
                    service: bar.usageService
                    numbers: bar.numbers("system")
                    live: bar.live && !bar.compact
                }
            }
        }

        // What is playing: a click pauses it, a middle click skips.
        Capsule {
            flat: bar.singleWindowMode
            shown: bar.mediaService.active && !bar.compact

            CapsuleButton {
                tooltip: [bar.mediaService.title, bar.mediaService.artist, bar.mediaService.appName].filter(line => line).join("\n")
                onClicked: bar.mediaService.toggle()
                onMiddleClicked: bar.mediaService.next()

                Rectangle {
                    width: 20
                    height: 20
                    radius: 5
                    anchors.verticalCenter: parent.verticalCenter
                    color: Look.track

                    Image {
                        id: cover

                        anchors.fill: parent
                        source: bar.mediaService.art
                        sourceSize.width: 40
                        sourceSize.height: 40
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        visible: false
                    }
                    Rectangle {
                        id: coverShape

                        anchors.fill: parent
                        radius: 5
                        visible: false
                        layer.enabled: true
                    }
                    MultiEffect {
                        anchors.fill: parent
                        source: cover
                        visible: cover.status === Image.Ready
                        maskEnabled: true
                        maskSource: coverShape
                        opacity: bar.mediaService.playing ? 1 : 0.45
                    }
                    Glyph {
                        anchors.centerIn: parent
                        anchors.verticalCenter: undefined
                        visible: cover.status !== Image.Ready || !bar.mediaService.playing
                        text: String.fromCodePoint(bar.mediaService.playing ? 0xF075A : 0xF03E4)
                        color: Look.text
                    }
                }

                Gauge {
                    anchors.verticalCenter: parent.verticalCenter
                    width: 34
                    height: 4
                    level: bar.mediaService.progress
                    eased: false
                    hue: Look.sound
                }
            }
        }

        Capsule {
            flat: bar.singleWindowMode

            CapsuleButton {
                id: volumeButton

                open: bar.volumePopupController.shown
                tooltip: bar.shellRoot.audioMuted ? `Muted, ${bar.shellRoot.volumePercent}%` : `Volume ${bar.shellRoot.volumePercent}%`
                onClicked: bar.volumePopupController.toggle()
                onMiddleClicked: bar.shellRoot.toggleMute()
                onScrolled: steps => bar.shellRoot.changeVolume(steps * 0.04)

                Glyph {
                    text: bar.shellRoot.audioIcon()
                    color: bar.shellRoot.audioMuted ? Look.alert : Look.sound
                }

                ShapeOrNumber {
                    numbers: bar.shellRoot.numbersAlways || bar.volumePopupController.shown

                    Gauge {
                        anchors.verticalCenter: parent.verticalCenter
                        level: bar.shellRoot.volumePercent / 100
                        hue: bar.shellRoot.audioMuted ? Look.subdued : Look.sound
                    }

                    number: RollingText {
                        anchors.verticalCenter: parent?.verticalCenter
                        text: `${bar.shellRoot.volumePercent}%`
                    }
                }
            }

            // Arctis batteries on the base's own 4-bar scale: the headset
            // while it is on, then the spare charging in the base.
            CapsuleButton {
                id: headsetButton

                shown: bar.headsetService.showHeadsetBattery || bar.headsetService.showSpareBattery
                open: bar.headsetPopupController.shown
                tooltip: bar.headsetService.tooltip()
                onClicked: bar.headsetPopupController.toggle()

                ShapeOrNumber {
                    numbers: bar.shellRoot.numbersAlways || bar.headsetPopupController.shown

                    Battery {
                        visible: bar.headsetService.showHeadsetBattery
                        level: Math.max(0, bar.headsetService.headsetBars) / 4
                        hue: bar.headsetService.batteryLow() ? Look.alert : Look.sound
                    }
                    Battery {
                        visible: bar.headsetService.showSpareBattery
                        level: Math.max(0, bar.headsetService.spareBars) / 4
                        hue: Look.subdued
                        charging: true
                    }

                    number: [
                        Glyph {
                            text: String.fromCodePoint(0xF02CE)
                            color: Look.sound
                        },
                        Label {
                            visible: bar.headsetService.showHeadsetBattery
                            text: `${Math.max(0, bar.headsetService.headsetBars)}/4`
                        },
                        Label {
                            visible: bar.headsetService.showSpareBattery
                            text: `${bar.headsetService.spareBars}/4`
                            color: Look.subdued
                        }
                    ]
                }
            }
        }

        // Something is listening or watching the screen.
        Capsule {
            flat: bar.singleWindowMode
            shown: bar.captureService.microphone || bar.captureService.screen

            CapsuleButton {
                tooltip: bar.captureService.text
                onClicked: bar.volumePopupController.toggle()

                Rectangle {
                    width: 8
                    height: 8
                    radius: 4
                    anchors.verticalCenter: parent.verticalCenter
                    color: Look.warn
                }
                Glyph {
                    visible: bar.captureService.microphone
                    text: String.fromCodePoint(0xF036C)
                    color: Look.warn
                }
                Glyph {
                    visible: bar.captureService.screen
                    text: String.fromCodePoint(0xF1483)
                    color: Look.warn
                }
            }
        }

        // On a screen without a centre capsule the date stands here.
        Capsule {
            flat: bar.singleWindowMode
            shown: bar.compact && !bar.headsetService.displayConnected

            CapsuleButton {
                open: bar.panelController.isOpen("clock")
                onClicked: bar.panelController.toggle("clock", this)

                Label {
                    text: Qt.formatDateTime(bar.clockService.date, "ddd d MMM")
                    color: Look.subdued
                }
                RollingText {
                    anchors.verticalCenter: parent.verticalCenter
                    text: Qt.formatDateTime(bar.clockService.date, "HH:mm")
                    weight: Font.Bold
                }
            }
        }

        Capsule {
            flat: bar.singleWindowMode

            CapsuleButton {
                shown: bar.fold > 1 && tray.implicitWidth > 0
                tooltip: bar.trayOpen ? "Hide the tray icons" : "Show the tray icons"
                onClicked: bar.trayOpen = !bar.trayOpen

                Glyph {
                    text: String.fromCodePoint(bar.trayOpen ? 0xF0142 : 0xF0141)
                    color: Look.subdued
                }
            }

            // The capsule animates its own width.
            Item {
                width: bar.fold < 2 || bar.trayOpen ? tray.implicitWidth : 0
                height: parent.height
                visible: width > 0

                TrayArea {
                    id: tray

                    height: parent.height
                    leftPadding: 6
                    overlays: bar.overlayController
                }
            }

            CapsuleButton {
                tooltip: "Session"
                onClicked: {
                    bar.overlayController.dismissAll();
                    Quickshell.execDetached(["@qs@", "-c", "tom-osd", "ipc", "call", "session", "reveal"]);
                }

                Glyph {
                    text: String.fromCodePoint(0xF0425)
                    color: Look.subdued
                    font.pixelSize: 14
                }
            }
        }
    }
}
