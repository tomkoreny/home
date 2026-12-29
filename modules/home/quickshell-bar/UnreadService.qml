import Quickshell
import Quickshell.Services.SystemTray
import QtQuick

Scope {
    id: root

    required property var notificationService

    function app(value: string): string {
        const name = value.toLowerCase().replace(/\.desktop$/, "");
        if (name.startsWith("cc.etke.komai.profile."))
            return "komai";
        switch (name) {
        case "komai": case "cc.etke.komai": return "komai";
        case "element": case "element-desktop": case "element desktop": return "element";
        case "betterbird": return "betterbird";
        case "io.github.c9dev.penguinmail": case "penguin-mail": case "penguin mail": return "penguin";
        case "tesseract": case "tesseract-matrix": case "tesseract-matrix-gtk": return "tesseract";
        case "slack": return "slack";
        case "teams-for-linux": case "teams for linux": case "teams": case "microsoft teams": return "teams";
        case "discord": return "discord";
        default: return "";
        }
    }

    function sender(notification: var): string {
        return app(notification.desktopEntry ?? "") || app(notification.appName ?? "");
    }

    readonly property var counts: {
        const result = {};
        // markAllRead updates the total without replacing the entries array.
        if (notificationService.unreadCount === 0)
            return result;
        for (const entry of notificationService.entries) {
            if (!entry.unread)
                continue;
            const key = sender(entry.notification);
            if (key)
                result[key] = (result[key] ?? 0) + 1;
        }
        return result;
    }

    // Komai reports rooms needing attention, not individual messages. Don't
    // add the two counts together or a room would be counted twice.
    readonly property int attention: {
        const item = SystemTray.items.values.find(item => item.id.toLowerCase() === "komai");
        if (!item)
            return 0;
        const description = item.tooltipDescription;
        const tooltip = description ? `${item.tooltipTitle}\n${description}` : item.tooltipTitle;
        const match = /^Komai(?: \| [A-Za-z_][A-Za-z0-9_-]*)?\n([1-9][0-9]?) room(?:\(s\)|s)? needs? attention$/.exec(tooltip);
        return match ? Number(match[1]) : 0;
    }
    property int seenRooms: 0
    onAttentionChanged: seenRooms = Math.min(seenRooms, attention)

    function countFor(windowClass: string): int {
        const key = app(windowClass);
        const count = counts[key] ?? 0;
        return key === "komai" ? Math.max(count, attention - seenRooms) : count;
    }

    function seen(windowClass: string): void {
        const key = app(windowClass);
        if (!key)
            return;
        if (key === "komai")
            seenRooms = attention;
        let read = 0;
        for (const entry of notificationService.entries) {
            if (entry.unread && sender(entry.notification) === key) {
                entry.unread = false;
                ++read;
            }
        }
        if (read > 0) {
            notificationService.unreadCount -= read;
            notificationService.entries = notificationService.entries.slice();
        }
    }
}
