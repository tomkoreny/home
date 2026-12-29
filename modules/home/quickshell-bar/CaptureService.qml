import Quickshell
import Quickshell.Hyprland
import Quickshell.Services.Pipewire
import QtQuick

Scope {
    id: root

    // A monitor of a sink also feeds an input stream. Only follow links
    // coming from a source, and bind the links themselves to get live state.
    readonly property var links: Pipewire.links.values.filter(link => link.source && link.target
        && !link.source.isSink && !link.source.isStream)
    PwObjectTracker {
        objects: {
            const tracked = new Set();
            for (const link of root.links) {
                tracked.add(link);
                tracked.add(link.source);
                tracked.add(link.target);
            }
            return Array.from(tracked);
        }
    }

    function recordings(candidates: var, video: bool): var {
        const names = new Set();
        for (const link of candidates) {
            if (link.state !== PwLinkState.Active || !link.source.ready || !link.target.ready)
                continue;
            const source = link.source.properties;
            const stream = link.target.properties;
            if (video) {
                // The portal is a Video/Source too; don't count webcams.
                if (source["media.class"] !== "Video/Source" || !(source["media.role"] === "Screen"
                        || link.source.name.startsWith("xdph-streaming-")
                        || (source["media.name"] ?? "").startsWith("xdph-streaming-")
                        || source["application.name"] === "xdg-desktop-portal-hyprland"))
                    continue;
            } else {
                if (source["media.class"] !== "Audio/Source" || stream["media.class"] !== "Stream/Input/Audio")
                    continue;
                // Level meters and session managers are permanent observers,
                // not recordings. Don't restrict recorders to known clients:
                // dictation and command-line recorders count too.
                if (["Monitor", "Manager"].includes(stream["media.category"]) || stream["media.name"] === "Peak detect")
                    continue;
            }
            names.add(stream["application.name"] || link.target.description || link.target.name || "Unknown app");
        }
        return Array.from(names);
    }

    readonly property var micApps: recordings(links, false)
    readonly property var screenApps: recordings(links, true)
    readonly property bool microphone: micApps.length > 0
    readonly property bool screen: screenApps.length > 0 || screencasts > 0
    readonly property var apps: Array.from(new Set(micApps.concat(screenApps)))
    readonly property string text: {
        if (!microphone && !screen)
            return "";
        const what = microphone ? (screen ? "Microphone and screen" : "Microphone") : "Screen";
        return apps.length ? `${what}: ${apps.join(", ")}` : "Sharing screen";
    }

    // Direct Wayland screencopies bypass PipeWire. Hyprland sends a pair
    // of events per client but doesn't identify the recording application.
    property int screencasts: 0
    Connections {
        target: Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE") ? Hyprland : null
        function onRawEvent(event): void {
            if (event.name === "screencast")
                root.screencasts = Math.max(0, root.screencasts + (event.data.startsWith("1,") ? 1 : -1));
        }
    }
}
