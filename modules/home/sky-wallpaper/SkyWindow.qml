import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import QtQuick

PanelWindow {
    id: window
    required property var modelData
    required property var climate
    readonly property string part: climate.outputs[modelData.name]
    readonly property var monitor: Hyprland.monitors.values.find(m => m.name === modelData.name)
    readonly property var workspace: monitor?.activeWorkspace
    readonly property bool exposed: {
        if (monitor?.lastIpcObject.dpmsStatus === false || workspace?.hasFullscreen)
            return false;
        if (!workspace)
            return true;
        let tiled = 0;
        for (const toplevel of workspace.toplevels.values) {
            const client = toplevel.lastIpcObject;
            if (!client.mapped || client.hidden)
                continue;
            if (client.fullscreen === 2)
                return false;
            if (client.floating === false)
                tiled++;
        }
        return tiled !== 1;
    }
    // Behind windows only the gaps would show petals or rain, while every step
    // makes Hyprland compose the whole screen again: measured on 29 December
    // 2026, about a quarter of the graphics card. So they move on an empty
    // workspace only; the scene itself follows the sun and weather regardless.
    readonly property bool open: exposed && !(workspace?.toplevels.values.some(toplevel =>
        toplevel.lastIpcObject.mapped && !toplevel.lastIpcObject.hidden) ?? false)
    readonly property bool ready: landscape.ready

    screen: modelData
    anchors { left: true; top: true; right: true; bottom: true }
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "tom-sky"
    WlrLayershell.layer: WlrLayer.Background
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
    mask: Region {}
    color: "black"

    Landscape {
        id: landscape
        anchors.fill: parent
        climate: window.climate
        part: window.part
        active: window.exposed
        scaleFactor: window.devicePixelRatio
    }
    Weather {
        anchors.fill: parent
        climate: window.climate
        part: window.part
        visible: window.open && window.climate.moving
    }
}
