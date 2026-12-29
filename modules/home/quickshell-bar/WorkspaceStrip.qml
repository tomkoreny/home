import Quickshell
import Quickshell.Hyprland
import QtQuick
import QtQuick.Effects

// The workspaces of one monitor, each with the logos of the programs on it.
// The highlight glides to the active one.
Rectangle {
    id: root

    required property var bar
    required property var unreadService

    // Outline icons by window class, drawn in the bar's own style. A program
    // without one shows its regular icon.
    readonly property var outlineIcons: @appIcons@
    readonly property var workspaces: Hyprland.workspaces.values.filter(workspace =>
        workspace.id > 0 && workspace.monitor !== null && workspace.monitor.name === bar.modelData.name)
    readonly property string focusedClass: Hyprland.activeToplevel?.lastIpcObject.class ?? ""

    // The programs on a workspace, each once, in the order their windows opened.
    function programs(workspace: var): var {
        const classes = [];
        for (const toplevel of workspace.toplevels.values) {
            const name = toplevel.lastIpcObject.class ?? toplevel.wayland?.appId ?? "";
            if (name !== "" && !classes.includes(name))
                classes.push(name);
        }
        return classes;
    }

    x: 6
    y: 3
    width: strip.width + 8
    height: 30
    radius: 15
    color: bar.singleWindowMode ? "transparent" : Look.glass
    border.width: bar.singleWindowMode ? 0 : 1
    border.color: Look.hair

    Behavior on width {
        NumberAnimation { duration: 320; easing.type: Easing.OutQuint }
    }
    Behavior on color {
        ColorAnimation { duration: 240 }
    }

    onFocusedClassChanged: if (focusedClass !== "") unreadService.seen(focusedClass)

    Rectangle {
        id: glide

        readonly property Item target: {
            for (let index = 0; index < repeater.count; ++index) {
                const item = repeater.itemAt(index);
                if (item?.active)
                    return item;
            }
            return null;
        }

        x: strip.x + (target?.x ?? 0)
        y: 4
        width: target?.width ?? 0
        height: 22
        radius: 11
        visible: target !== null
        color: Look.tint(Look.accent, 0.3)
        border.width: 1
        border.color: Look.accent

        Behavior on x {
            NumberAnimation { duration: 420; easing.type: Easing.OutBack; easing.overshoot: 1.1 }
        }
        Behavior on width {
            NumberAnimation { duration: 420; easing.type: Easing.OutBack; easing.overshoot: 1.1 }
        }
    }

    Row {
        id: strip

        x: 4
        height: parent.height

        Repeater {
            id: repeater

            model: root.workspaces

            Item {
                id: button

                required property var modelData
                readonly property bool active: modelData.active
                readonly property var classes: root.programs(modelData)

                width: number.implicitWidth + logos.width + 18
                height: parent.height
                Accessible.role: Accessible.Button
                Accessible.name: `Workspace ${modelData.id}`

                Text {
                    id: number

                    x: 9
                    anchors.verticalCenter: parent.verticalCenter
                    text: button.modelData.id
                    color: button.active ? Look.text : Look.subdued
                    font.family: Look.font
                    font.pixelSize: 11
                    font.weight: button.active ? Font.Bold : Font.Medium
                }

                Row {
                    id: logos

                    anchors.left: number.right
                    height: parent.height

                    Repeater {
                        // Keyed by class, so that a logo stays while others come and go.
                        model: ScriptModel {
                            values: button.classes
                        }

                        Item {
                            id: logo

                            required property string modelData
                            readonly property string outline: root.outlineIcons[modelData.toLowerCase()] ?? ""
                            readonly property bool focused: button.active && modelData === root.focusedClass
                            readonly property int unread: root.unreadService.countFor(modelData)

                            width: 21
                            height: parent.height
                            opacity: focused || mouse.containsMouse ? 1 : button.active ? 0.85 : 0.68

                            // Pops in when its program opens.
                            scale: 0.2
                            Component.onCompleted: scale = 1
                            Behavior on scale {
                                NumberAnimation { duration: 340; easing.type: Easing.OutBack; easing.overshoot: 1.8 }
                            }
                            Behavior on opacity {
                                NumberAnimation { duration: 200 }
                            }

                            Image {
                                id: picture

                                x: 5
                                anchors.verticalCenter: parent.verticalCenter
                                width: 16
                                height: 16
                                sourceSize.width: 32
                                sourceSize.height: 32
                                source: logo.outline !== "" ? `file://${logo.outline}`
                                    : Quickshell.iconPath(DesktopEntries.heuristicLookup(logo.modelData)?.icon ?? "", "application-x-executable")
                                visible: logo.outline === ""
                            }

                            MultiEffect {
                                anchors.fill: picture
                                source: picture
                                visible: logo.outline !== ""
                                colorization: 1
                                colorizationColor: logo.focused ? Look.accent : Look.text
                            }

                            Rectangle {
                                x: 16
                                y: 6
                                width: 7
                                height: 7
                                radius: 3.5
                                color: Look.alert
                                scale: logo.unread > 0 ? 1 : 0

                                Behavior on scale {
                                    NumberAnimation { duration: 340; easing.type: Easing.OutBack; easing.overshoot: 2.4 }
                                }
                            }
                        }
                    }
                }

                MouseArea {
                    id: mouse

                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: button.modelData.activate()

                    HoverPopover {
                        anchorItem: mouse
                        hovered: mouse.containsMouse
                        text: [`Workspace ${button.modelData.id}`].concat(button.classes.map(name => {
                            const count = root.unreadService.countFor(name);
                            const program = DesktopEntries.heuristicLookup(name)?.name ?? name;
                            return count > 0 ? `${program}, ${count} unread` : program;
                        })).join("\n")
                    }
                }
            }
        }
    }
}
