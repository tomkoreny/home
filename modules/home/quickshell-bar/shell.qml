import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.Pipewire
import QtQuick

ShellRoot {
    id: root

    readonly property var outputs: @outputs@
    readonly property string primaryOutput: @primaryOutput@
    readonly property string videoStatusOutput: @videoStatusOutput@
    readonly property string headsetFallbackSink: @headsetFallbackSink@
    readonly property int barHeight: 36
    readonly property bool videoMode: videoPolicy.active
        && Quickshell.screens.some(screen => screen.name === root.videoStatusOutput)
    readonly property string statusOutput: videoMode ? videoStatusOutput : primaryOutput

    onStatusOutputChanged: overlays.dismissAll()

    VideoBarPolicy {
        id: videoPolicy
        primaryOutput: root.primaryOutput
        statusOutput: root.videoStatusOutput
        barHeight: root.barHeight
    }
    readonly property var audioNode: Pipewire.defaultAudioSink
    readonly property var audio: audioNode ? audioNode.audio : null
    readonly property bool audioMuted: audio ? audio.muted : false
    readonly property int volumePercent: audio ? Math.round(audio.volume * 100) : 0
    property bool showSeconds: false
    property string foregroundAppId: ""
    property var aiUsageAccounts: []
    property bool aiUsageStale: false
    property real aiUsageUpdatedAt: 0
    property var panelAnchors: ({})
    property var headsetAnchor: null
    property var volumeAnchor: null

    // Numbers instead of shapes everywhere, not only in the item whose panel
    // is open: `qs -c tom-bar ipc call panel numbers`.
    property bool numbersAlways: false
    readonly property real now: clock.date.getTime()

    function toggleMute(): void {
        if (audio)
            audio.muted = !audio.muted;
    }

    function changeVolume(by: real): void {
        if (audio)
            audio.volume = Math.max(0, Math.min(1, audio.volume + by));
    }

    Connections {
        target: Hyprland

        function onRawEvent(event): void {
            // Quickshell 0.3 updates membership, but not these IPC-only window states.
            // Group selection only emits a focus event, so refresh grouped focus changes.
            switch (event.name) {
            case "openwindow":
            case "closewindow":
            case "changefloatingmode":
            case "movewindowv2":
            case "togglegroup":
            case "moveintogroup":
            case "moveoutofgroup":
                Hyprland.refreshToplevels();
                break;
            case "activewindowv2":
                if ((Hyprland.activeToplevel?.lastIpcObject.grouped?.length ?? 0) > 1)
                    Hyprland.refreshToplevels();
                break;
            }
        }
    }

    // Looking at an agent in Herdr's own terminal window dismisses its
    // notification, so Herdr is only asked while there is one.
    function refreshHerdr(): void {
        if (notifications.hasOmpCompletion && !activeWindowSnapshot.running && !herdrSnapshot.running)
            activeWindowSnapshot.running = true;
    }

    function updateForeground(payload: string): void {
        try {
            foregroundAppId = JSON.parse(payload).class ?? "";
        } catch (error) {
            foregroundAppId = "";
        }
        herdrSnapshot.running = true;
    }

    function updateHerdr(payload: string): void {
        try {
            notifications.reconcileHerdr(
                JSON.parse(payload).result.snapshot,
                foregroundAppId === "com.mitchellh.ghostty"
            );
        } catch (error) {
            // Herdr's server is not running.
        }
    }

    function refreshAiUsage(force: bool): void {
        if (aiUsageSnapshot.running || aiUsageInvalidator.running)
            return;
        if (force)
            aiUsageInvalidator.running = true;
        else
            aiUsageSnapshot.running = true;
    }

    readonly property var aiProviders: [
        { id: "openai-codex", label: "OpenAI Codex", windowIds: ["7d"] },
        { id: "anthropic", label: "Claude", windowIds: ["5h", "7d"] }
    ]

    function aiPlaceholderLimits(provider: var): var {
        return provider.windowIds.map(windowId => ({
            windowId: windowId,
            remaining: null,
            resetsAt: null
        }));
    }

    function updateAiUsage(payload: string): void {
        try {
            const snapshot = JSON.parse(payload);
            const accounts = [];
            (snapshot.reports ?? []).forEach((report, index) => {
                const provider = aiProviders.find(candidate => candidate.id === report.provider);
                if (!provider)
                    return;
                const limits = (report.limits ?? []).filter(
                    limit => limit.amount && typeof limit.amount.remaining === "number"
                );
                if (limits.length === 0)
                    return;

                const barLimits = provider.windowIds.map(windowId => {
                    const limit = limits.find(candidate =>
                        candidate.scope
                        && candidate.scope.windowId === windowId
                        && !candidate.scope.tier
                        && !candidate.scope.modelId
                    ) ?? null;
                    return {
                        windowId: windowId,
                        remaining: limit === null ? null : limit.amount.remaining,
                        resetsAt: limit === null || !limit.window
                            ? null
                            : limit.window.resetsAt ?? null
                    };
                });

                // One report per authenticated account; the same provider can
                // appear several times, so identify accounts, not providers.
                const metadata = report.metadata ?? {};
                const email = typeof metadata.email === "string" ? metadata.email : "";
                const accountId = typeof metadata.accountId === "string" ? metadata.accountId : "";
                accounts.push({
                    id: `${provider.id}:${accountId || email || index}`,
                    providerId: provider.id,
                    label: email ? `${provider.label} · ${email}` : provider.label,
                    email: email,
                    // A window without a limit says nothing, unless it is all there is.
                    barLimits: barLimits.some(limit => limit.remaining !== null)
                        ? barLimits.filter(limit => limit.remaining !== null)
                        : barLimits.slice(0, 1),
                    limits: limits
                });
            });

            if (accounts.length === 0)
                throw new Error("No supported provider limits");

            const providerOrder = aiProviders.map(provider => provider.id);
            accounts.sort((a, b) =>
                providerOrder.indexOf(a.providerId) - providerOrder.indexOf(b.providerId)
                || a.email.localeCompare(b.email)
            );
            aiUsageAccounts = accounts;
            aiUsageUpdatedAt = snapshot.generatedAt ?? Date.now();
            aiUsageStale = false;
        } catch (error) {
            aiUsageStale = true;
            console.warn(`Unable to parse AI usage: ${error}`);
        }
    }

    // Bar entries: every known account, or one placeholder per provider until
    // the first snapshot arrives.
    function aiBarAccounts(): var {
        if (aiUsageAccounts.length > 0)
            return aiUsageAccounts;
        return aiProviders.map(provider => ({
            id: provider.id,
            providerId: provider.id,
            label: provider.label,
            email: "",
            barLimits: aiPlaceholderLimits(provider),
            limits: []
        }));
    }

    function aiRemainingText(limit: var): string {
        return typeof limit.remaining === "number"
            ? `${Math.round(limit.remaining)}%`
            : "--";
    }

    function relativeDuration(milliseconds: real): string {
        const totalMinutes = Math.max(0, Math.floor(milliseconds / 60000));
        const days = Math.floor(totalMinutes / 1440);
        const hours = Math.floor((totalMinutes % 1440) / 60);
        const minutes = totalMinutes % 60;
        if (days > 0)
            return hours > 0 ? `${days}d ${hours}h` : `${days}d`;
        if (hours > 0)
            return minutes > 0 ? `${hours}h ${minutes}m` : `${hours}h`;
        return `${minutes}m`;
    }

    function aiUsageTooltip(): string {
        if (aiUsageAccounts.length === 0)
            return aiUsageStale ? "AI limits · unavailable" : "AI limits · loading";

        const now = clock.date.getTime();
        const updated = relativeDuration(now - aiUsageUpdatedAt);
        const lines = [`AI limits · updated ${updated} ago${aiUsageStale ? " · stale" : ""}`];
        for (const account of aiUsageAccounts) {
            lines.push(account.label);
            for (const limit of account.limits) {
                const remaining = `${Math.round(limit.amount.remaining)}%`;
                if (!limit.window || typeof limit.window.resetsAt !== "number") {
                    lines.push(`  ${limit.label} · ${remaining} · reset unavailable`);
                    continue;
                }
                const reset = new Date(limit.window.resetsAt);
                const relative = relativeDuration(limit.window.resetsAt - now);
                const exact = Qt.formatDateTime(reset, "ddd d MMM HH:mm");
                lines.push(`  ${limit.label} · ${remaining} · resets in ${relative} (${exact})`);
            }
        }
        return lines.join("\n");
    }

    Process {
        id: activeWindowSnapshot
        command: ["@hyprctl@", "activewindow", "-j"]
        stdout: StdioCollector {
            onStreamFinished: root.updateForeground(this.text)
        }
    }

    Process {
        id: herdrSnapshot
        command: ["@herdr@", "api", "snapshot"]
        stdout: StdioCollector {
            onStreamFinished: root.updateHerdr(this.text)
        }
    }

    Process {
        id: aiUsageSnapshot
        command: ["@omp@", "usage", "--json"]
        stdout: StdioCollector {
            onStreamFinished: root.updateAiUsage(this.text)
        }
        onExited: (exitCode, exitStatus) => {
            if (exitCode !== 0)
                root.aiUsageStale = true;
        }
    }

    Process {
        id: aiUsageInvalidator
        command: ["@omp@", "usage", "invalidate"]
        onExited: (exitCode, exitStatus) => {
            if (exitCode !== 0)
                root.aiUsageStale = true;
            aiUsageSnapshot.running = true;
        }
    }

    Timer {
        interval: 2000
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: root.refreshHerdr()
    }

    Timer {
        interval: 300000
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: root.refreshAiUsage(false)
    }

    // The glass gets denser as the sky behind it brightens: the height of the
    // sun over Prague, as in modules/home/sky-wallpaper.
    Binding {
        target: Look
        property: "daylight"
        value: {
            const rad = Math.PI / 180, days = root.now / 86400000 - 10957.5;
            const anomaly = (357.529 + 0.98560028 * days) * rad, tilt = 23.439 * rad;
            const longitude = (280.459 + 0.98564736 * days + 1.915 * Math.sin(anomaly) + 0.02 * Math.sin(2 * anomaly)) * rad;
            const ascension = Math.atan2(Math.cos(tilt) * Math.sin(longitude), Math.cos(longitude));
            const declination = Math.asin(Math.sin(tilt) * Math.sin(longitude));
            const hour = ((18.697374558 + 24.06570982441908 * days) * 15 + 14.43) * rad - ascension;
            const height = Math.asin(Math.sin(50.08 * rad) * Math.sin(declination)
                + Math.cos(50.08 * rad) * Math.cos(declination) * Math.cos(hour)) / rad;
            return Math.max(0, Math.min(1, (height + 9) / 14));
        }
    }

    // Hyprland announces no change of a monitor's power, and the bar stands
    // still on one that is off.
    Timer {
        interval: 20000
        repeat: true
        running: true
        onTriggered: Hyprland.refreshMonitors()
    }

    function audioIcon(): string {
        if (audioMuted)
            return "󰖁";
        if (volumePercent < 34)
            return "󰕿";
        if (volumePercent < 67)
            return "󰖀";
        return "󰕾";
    }

    PwObjectTracker {
        objects: [Pipewire.defaultAudioSink]
    }

    SystemClock {
        id: clock
        precision: root.showSeconds ? SystemClock.Seconds : SystemClock.Minutes
    }

    Notifications {
        id: notifications
        centerVisible: barPanel.isOpen("clock")
    }
    OverlayController {
        id: overlays
    }
    TimerService {
        id: timers
    }
    HeadsetService {
        id: headset
    }
    HeadsetAudioSwitch {
        headset: headset
        fallbackSink: root.headsetFallbackSink
    }
    HeadsetDisplayFeed {
        headset: headset
    }
    UnitStatusService {
        id: upgradeStatus
        // The timer is hourly with up to ten minutes of jitter, so three hours
        // after boot without any record means the upgrade has never reported.
        missingGraceSeconds: 3 * 60 * 60
    }
    UnitStatusService {
        id: backupStatus
        statusFile: "/var/lib/desktop-backup/status.json"
        subject: "Desktop backup"
        label: "backup"
        unit: "restic-backups-desktop.service"
        // Nightly, with a catch-up at boot: two missed nights mean it stalled.
        staleSeconds: 50 * 60 * 60
    }
    SystemUsageService {
        id: systemUsage
        watching: barPanel.isOpen("system")
    }
    AgentService {
        id: agents
    }
    GraphicsCardService {
        id: graphicsCard
        watching: barPanel.isOpen("system")
    }
    AppointmentService {
        id: appointments
    }
    CaptureService {
        id: capture
    }
    ConnectionService {
        id: connection
    }
    HomelabAlertService {
        id: homelab
    }
    MediaService {
        id: media
    }
    WeatherService {
        id: weather
    }
    UnreadService {
        id: unread
        notificationService: notifications
    }

    Connections {
        target: overlays

        function onDismissRequested(except: string): void {
            if (except !== "")
                Quickshell.execDetached([
                    "@qs@", "-c", "tom-osd", "ipc", "call", "session", "close"
                ]);
        }
    }
    TodoService {
        id: todos
    }

    TodoPanel {
        service: todos
    }
    TodoManager {
        id: todoManager

        widgetService: todos
        overlayController: overlays
    }
    WorkTaskService {
        id: workTasks
        enabled: @workTasksEnabled@
    }
    WorkTaskManager {
        id: workManager
        service: workTasks
        overlayController: overlays
    }
    BarPanel {
        id: barPanel

        overlayController: overlays
        anchors: root.panelAnchors
        barHeight: root.barHeight
        notificationService: notifications
        weatherService: weather
        clockService: clock
        ownModels: ({
            herdr: agents.model,
            upgrade: upgradeStatus.panel,
            backup: backupStatus.panel,
            connection: connection.panel,
            homelab: homelab.panel,
            system: systemUsage.panel(graphicsCard)
        })
        warnings: ({
            todos: todos.stale && todos.error !== "" ? `Notion did not answer: ${todos.error}` : "",
            work: workTasks.stale && workTasks.error !== "" ? `${@workProviderLabel@} did not answer: ${workTasks.error}` : ""
        })
        onUpdateRequested: widget => {
            if (widget === "timers")
                timers.refresh();
            else if (widget === "ai")
                root.refreshAiUsage(false);
            else if (widget === "todos")
                todos.refresh();
            else if (widget === "work")
                workTasks.refresh();
        }
        onOwnCommand: (widget, action) => {
            const service = widget === "backup" ? backupStatus : upgradeStatus;
            if (action === "htop")
                systemUsage.openMonitor();
            else if (action === "log")
                service.openLog();
            else
                service.retry();
        }
    }
    // The tasks' panels are read from what these services last fetched.
    Connections {
        target: todos

        function onUpdatedAtChanged(): void {
            barPanel.refresh("todos");
        }
    }
    Connections {
        target: workTasks

        function onItemsChanged(): void {
            barPanel.refresh("work");
        }
    }
    HeadsetSettingsPopup {
        id: headsetPopup

        service: headset
        overlayController: overlays
        anchorItem: root.headsetAnchor
    }
    VolumePopup {
        id: volumePopup

        overlayController: overlays
        anchorItem: root.volumeAnchor
    }



    Launcher {
        id: launcher
        timerService: timers
        overlayController: overlays
    }

    IpcHandler {
        target: "launcher"

        function toggle(): bool {
            launcher.toggle();
            return launcher.visible;
        }

        function ai(): bool {
            launcher.toggleMode("ai");
            return launcher.visible;
        }

        function clipboard(): bool {
            launcher.toggleMode("clipboard");
            return launcher.visible;
        }

        function herdr(): bool {
            launcher.toggleMode("herdr");
            return launcher.visible;
        }

        function cameras(): bool {
            launcher.toggleMode("cameras");
            return launcher.visible;
        }
    }
    IpcHandler {
        target: "panel"

        // herdr, timers, ai, todos, work, clock, system, upgrade, backup,
        // connection or homelab
        function toggle(widget: string): bool {
            const known = ["herdr", "timers", "ai", "todos", "work", "clock", "system", "upgrade", "backup", "connection", "homelab"].includes(widget);
            if (known)
                barPanel.toggle(widget, null);
            return known;
        }

        function numbers(): bool {
            root.numbersAlways = !root.numbersAlways;
            return root.numbersAlways;
        }
    }
    IpcHandler {
        target: "headset"

        function settings(): bool {
            headsetPopup.toggle();
            return headsetPopup.shown;
        }
    }
    IpcHandler {
        target: "volume"

        function popup(): bool {
            volumePopup.toggle();
            return volumePopup.shown;
        }
    }
    IpcHandler {
        target: "todos"

        function toggle(): bool {
            todoManager.toggle();
            return todoManager.visible;
        }

        function capture(): bool {
            todoManager.capture();
            return todoManager.visible;
        }
    }
    IpcHandler {
        target: "workTasks"

        function toggle(): bool {
            if (workTasks.enabled)
                workManager.toggle();
            return workManager.visible;
        }
    }



    IpcHandler {
        target: "notifications"

        function toggle(): bool {
            barPanel.toggle("clock", null);
            return notifications.centerVisible;
        }

    }

    IpcHandler {
        target: "overlays"

        function close(): void {
            overlays.dismissAll();
        }
    }

    Variants {
        id: bars
        model: Quickshell.screens.filter(screen => root.outputs.includes(screen.name))

        DesktopBar {
            shellRoot: root
            clockService: clock
            headsetService: headset
            warningServices: [
                { id: "connection", service: connection },
                { id: "homelab", service: homelab },
                { id: "upgrade", service: upgradeStatus },
                { id: "backup", service: backupStatus }
            ]
            captureService: capture
            mediaService: media
            unreadService: unread
            overlayController: overlays
            panelController: barPanel
            agentService: agents
            headsetPopupController: headsetPopup
            volumePopupController: volumePopup
            timerService: timers
            todoService: todos
            workService: workTasks
            usageService: systemUsage
        }
    }

    CentreIsland {
        targetScreen: Quickshell.screens.find(screen => screen.name === root.statusOutput) ?? null
        bar: bars.instances.find(bar => bar.statusHost) ?? null
        clockService: clock
        headsetService: headset
        notificationService: notifications
        appointmentService: appointments
        panelController: barPanel
        showSeconds: root.showSeconds
        onSecondsToggled: root.showSeconds = !root.showSeconds
    }
}
