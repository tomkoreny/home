import Quickshell
import Quickshell.Services.Mpris
import QtQuick

Scope {
    id: root

    // Time each player separately. Switching to another player and back
    // must not give an old paused track another five minutes on the bar.
    Variants {
        id: players
        model: Mpris.players.values
        delegate: Scope {
            id: entry
            required property var modelData
            readonly property bool paused: modelData.playbackState === MprisPlaybackState.Paused
            property bool expired: false
            onPausedChanged: expired = false

            Timer {
                interval: 5 * 60000
                running: entry.paused
                onTriggered: entry.expired = true
            }
        }
    }

    // Match the media OSD's priority among players still on the bar.
    readonly property var player: {
        const live = players.instances.filter(item => !item.expired
            && item.modelData.playbackState !== MprisPlaybackState.Stopped).map(item => item.modelData);
        return live.find(player => player.dbusName.startsWith("org.mpris.MediaPlayer2.mpv.JellyfinMPVShim"))
            ?? live.find(player => player.isPlaying)
            ?? live.find(player => player.trackTitle !== "")
            ?? live[0]
            ?? null;
    }
    readonly property bool active: player !== null
    readonly property bool playing: player?.isPlaying ?? false
    readonly property string title: player?.trackTitle ?? ""
    readonly property string artist: player?.trackArtist ?? ""
    readonly property string art: player?.trackArtUrl ?? ""
    readonly property string appName: player?.identity ?? ""
    readonly property string text: title || appName
    readonly property real progress: player?.positionSupported && player.length > 0
        ? Math.max(0, Math.min(1, player.position / player.length)) : 0

    Timer {
        interval: 1000
        repeat: true
        running: root.playing && root.player.positionSupported && root.player.length > 0
        onTriggered: root.player.positionChanged()
    }

    function toggle(): void {
        if (player?.canTogglePlaying)
            player.togglePlaying();
    }

    function next(): void {
        if (player?.canGoNext)
            player.next();
    }

    function previous(): void {
        if (player?.canGoPrevious)
            player.previous();
    }

    function raise(): void {
        if (player?.canRaise)
            player.raise();
    }
}
