import Quickshell.Services.SystemTray
import QtQuick
import QtQuick.Effects

Item {
    id: root

    required property var item
    // Komai's pinned tooltip carries its attention-room count, not unread messages.
    // Unknown/localized formats and counts too wide for this badge remain native.
    readonly property int komaiAttentionCount: {
        if (item.id.toLowerCase() !== "komai")
            return -1;
        const title = item.tooltipTitle;
        const description = item.tooltipDescription;
        const tooltip = description ? `${title}\n${description}` : title;
        const match = /^Komai(?: \| [A-Za-z_][A-Za-z0-9_-]*)?(?:\n([1-9][0-9]?) room(?:\(s\)|s)? needs? attention)?$/.exec(tooltip);
        return match ? (match[1] ? Number(match[1]) : 0) : -1;
    }
    readonly property bool tesseract: item.id === "Tesseract"
    // What the replaced icon said besides its logo: 0 nothing, 1 unread, 2 a
    // mention. -1 where that is not known, which keeps the native icon.
    readonly property int mark: {
        if (tesseract)
            return dotReader.item?.mark ?? -1;
        if (item.id === "io.github.c9dev.PenguinMail") {
            const match = /^Penguin Mail(: .+ unread messages?)?$/.exec(item.title);
            return match ? Number(match[1] !== undefined) : -1;
        }
        return -1;
    }
    readonly property string customSource: {
        if (item.status !== Status.Active)
            return "";
        if (komaiAttentionCount >= 0)
            return "file://@komaiIcon@";
        if (mark >= 0)
            return tesseract ? "file://@tesseractIcon@" : "file://@penguinMailIcon@";
        // White on clear already, so its own drawing only needs the colour.
        if (item.id === "so.stencil.tern")
            return item.icon;

        const id = item.id.toLowerCase();
        const nativeSource = item.icon;
        // Only Steam's ordinary named icon is replaceable. Notification,
        // offline and composed bitmap variants keep their native artwork.
        const plainSteam = id === "steam" && nativeSource.split("?")[0] === "image://icon/steam_tray_mono";
        // The pinned Jellyfin tray publishes a single static logo via pystray.
        // Do not apply this rule to opaque pixmaps or other applications.
        const plainJellyfin = id === "jellyfin-mpv-shim" && nativeSource.startsWith("image://icon//tmp/jms-tray-");
        if (plainSteam)
            return "file://@steamIcon@";
        if (plainJellyfin)
            return "file://@jellyfinIcon@";
        return "";
    }

    implicitWidth: 17
    implicitHeight: 17

    // Tesseract tells of messages only with a dot painted into its icon, at the
    // place and in the colours of `badge_dot_px` in its tray_icon.h.
    Loader {
        id: dotReader

        active: root.tesseract
        sourceComponent: Canvas {
            property int mark: -1
            readonly property string icon: root.item.icon

            width: 16
            height: 16
            opacity: 0
            onIconChanged: loadImage(icon)
            onImageLoaded: requestPaint()
            onPaint: {
                if (!isImageLoaded(icon))
                    return;
                const context = getContext("2d");
                // The middle of the dot, 50/64 along both sides, over the whole
                // canvas: getImageData counts in the screen's own pixels.
                const side = 40 * width;
                context.clearRect(0, 0, width, height);
                context.drawImage(icon, width / 2 - side * 50 / 64, height / 2 - side * 50 / 64, side, side);
                const pixel = context.getImageData(4, 4, 1, 1).data;
                const red = pixel[0], green = pixel[1], blue = pixel[2];
                mark = red > 180 && green < 100 && blue < 100 ? 2 : red < 40 && green > 100 && blue > 220 ? 1 : 0;
            }
        }
    }

    Image {
        id: customImage

        anchors.fill: parent
        source: root.customSource
        sourceSize.width: width
        sourceSize.height: height
        fillMode: Image.PreserveAspectFit
        visible: false
    }

    MultiEffect {
        anchors.fill: customImage
        source: customImage
        colorization: 1
        colorizationColor: "@accent@"
        visible: customImage.status === Image.Ready
    }

    Image {
        anchors.fill: parent
        source: customImage.status === Image.Ready ? "" : root.item.icon
        sourceSize.width: width
        sourceSize.height: height
        fillMode: Image.PreserveAspectFit
        visible: customImage.status !== Image.Ready
    }

    Rectangle {
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: -1
        width: 7
        height: 7
        radius: 3.5
        color: root.mark === 2 ? "#f38ba8" : "#fab387"
        border.width: 1
        border.color: "#11111b"
        visible: root.mark > 0 && customImage.status === Image.Ready
    }

    Rectangle {
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.rightMargin: -2
        anchors.bottomMargin: -1
        width: Math.max(10, countLabel.implicitWidth + 4)
        height: 10
        radius: 5
        color: "#f38ba8"
        border.width: 1
        border.color: "#11111b"
        visible: root.komaiAttentionCount > 0 && customImage.status === Image.Ready

        Text {
            id: countLabel
            anchors.centerIn: parent
            text: root.komaiAttentionCount
            color: "#11111b"
            font.family: "@fontFamily@"
            font.pixelSize: 8
            font.weight: Font.Bold
        }
    }
}
