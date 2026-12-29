import Quickshell
import Quickshell.Services.Notifications
import QtQuick

// The notification server and what it has received. CentreIsland.qml shows new
// ones, NotificationHistory.qml the past ones beside the calendar.
Scope {
    id: root

    // Whether the past ones are on screen; new ones then join them there.
    required property bool centerVisible

    property var entries: []
    property bool doNotDisturb: false
    property int unreadCount: 0
    readonly property var bannerEntries: entries
        .filter(entry => entry.bannerVisible)
        .slice(0, 5)
    readonly property bool hasOmpCompletion: entries.some(entry =>
        entry.notification.summary.toLowerCase() === "omp finished"
    )

    onCenterVisibleChanged: {
        if (!centerVisible)
            return;
        markAllRead();
        hideAllBanners();
    }

    function herdrContext(agent, snapshot): string {
        const workspaces = snapshot.workspaces ?? [];
        const workspace = workspaces.find(candidate =>
            candidate.workspace_id === agent.workspace_id
        );
        if (!workspace)
            return "";

        let context = `${workspace.label} · ${workspace.number}`;
        const tabs = (snapshot.tabs ?? []).filter(candidate =>
            candidate.workspace_id === workspace.workspace_id
        );
        if (tabs.length > 1) {
            const tab = tabs.find(candidate => candidate.tab_id === agent.tab_id);
            if (tab && tab.label)
                context += ` · ${tab.label}`;
        }
        return context;
    }

    function reconcileHerdr(snapshot, userViewingHerdr): void {
        if (!userViewingHerdr)
            return;

        const focusedAgents = (snapshot.agents ?? []).filter(agent =>
            agent.agent === "omp" && agent.focused
        );
        for (const agent of focusedAgents) {
            const context = herdrContext(agent, snapshot);
            if (context === "")
                continue;
            for (const entry of entries.slice()) {
                const notification = entry.notification;
                if (notification.summary.toLowerCase() === "omp finished"
                        && notification.body === context)
                    notification.dismiss();
            }
        }
    }

    function isCritical(notification): bool {
        return notification.urgency === NotificationUrgency.Critical;
    }

    function addNotification(notification): void {
        notification.tracked = true;

        const carriedOver = notification.lastGeneration;
        const entry = {
            notification: notification,
            receivedAt: Date.now(),
            unread: !carriedOver && !centerVisible,
            bannerVisible: !carriedOver && !centerVisible
                && (!doNotDisturb || isCritical(notification))
        };

        notification.closed.connect(() => root.removeNotification(notification));
        const next = [entry].concat(entries);
        const removed = next.slice(50);
        entries = next.slice(0, 50);

        if (entry.unread)
            unreadCount += 1;
        for (const oldEntry of removed)
            oldEntry.notification.dismiss();
    }

    function entryFor(notification) {
        return entries.find(entry => entry.notification === notification) ?? null;
    }

    function removeNotification(notification): void {
        const entry = entryFor(notification);
        if (!entry)
            return;
        if (entry.unread)
            unreadCount = Math.max(0, unreadCount - 1);
        entries = entries.filter(candidate => candidate !== entry);
    }

    function hideBanner(notification): void {
        const entry = entryFor(notification);
        if (!entry || !entry.bannerVisible)
            return;
        entry.bannerVisible = false;
        entries = entries.slice();
    }

    function hideAllBanners(): void {
        let changed = false;
        for (const entry of entries) {
            if (!entry.bannerVisible)
                continue;
            entry.bannerVisible = false;
            changed = true;
        }
        if (changed)
            entries = entries.slice();
    }

    function markAllRead(): void {
        for (const entry of entries)
            entry.unread = false;
        unreadCount = 0;
    }

    function clearAll(): void {
        const removed = entries.slice();
        entries = [];
        unreadCount = 0;
        for (const entry of removed)
            entry.notification.dismiss();
    }

    function toggleDoNotDisturb(): void {
        doNotDisturb = !doNotDisturb;
        if (!doNotDisturb)
            return;

        let changed = false;
        for (const entry of entries) {
            if (entry.bannerVisible && !isCritical(entry.notification)) {
                entry.bannerVisible = false;
                changed = true;
            }
        }
        if (changed)
            entries = entries.slice();
    }

    NotificationServer {
        id: server

        actionsSupported: true
        bodySupported: true
        bodyImagesSupported: false
        bodyMarkupSupported: false
        imageSupported: true
        keepOnReload: true
        persistenceSupported: true

        onNotification: notification => root.addNotification(notification)
    }
}
