import Quickshell
import Quickshell.Io
import QtQuick

// Outcome of a scheduled system unit, read from the status file its stop hook
// rewrites after every run. The bar only surfaces it when something needs
// attention. The defaults describe the hourly NixOS auto-upgrade, except
// missingGraceSeconds, which an instance has to set to opt in.
Scope {
    id: root

    property string statusFile: "/var/lib/nixos-upgrade-status/status.json"
    property string subject: "NixOS auto-upgrade"
    // The word on the bar item.
    property string label: "upgrade"
    property string unit: "nixos-upgrade.service"
    // A unit that has not finished a run for this long has stalled.
    property int staleSeconds: 24 * 60 * 60
    // A missing or unreadable record means the unit has never reported. Once
    // the machine has been up this long, that is a warning as well; at 0 such
    // a record stays hidden. Counted from boot, not from the bar's start,
    // because every deploy restarts the bar.
    property int missingGraceSeconds: 0

    property string result: ""
    property string error: ""
    property real finishedAt: 0
    property real lastSuccessAt: 0
    // The commit the last run was for. A record from before the recorder named
    // one has no revision field and shows none; a null field means the run
    // stopped before it resolved one.
    property bool revisionRecorded: false
    property string revision: ""
    property real bootedAt: 0
    property real now: Date.now() / 1000
    property bool notifiedFailure: false
    // Started from the panel and still running.
    readonly property bool retrying: starter.running

    readonly property bool known: finishedAt > 0
    readonly property bool failed: known && result !== "success"
    readonly property bool stale: known && now - finishedAt > staleSeconds
    readonly property bool unreported: !known && missingGraceSeconds > 0 && bootedAt > 0 && now - bootedAt > missingGraceSeconds
    readonly property bool needsAttention: failed || stale || unreported
    // The words on the bar item; the last two cases both read `no <label>`.
    readonly property string text: failed ? label : `no ${label}`

    function age(seconds: real): string {
        if (seconds <= 0)
            return "never";
        const minutes = Math.floor((now - seconds) / 60);
        if (minutes < 60)
            return `${minutes} min ago`;
        const hours = Math.floor(minutes / 60);
        if (hours < 48)
            return `${hours} h ago`;
        return `${Math.floor(hours / 24)} days ago`;
    }

    function revisionText(): string {
        if (!revisionRecorded)
            return "";
        return revision === "" ? "revision unknown" : `revision ${revision.slice(0, 7)}`;
    }

    // What the unit's panel shows (BarPanel.qml), worded like status_warning
    // in the macOS bar's widgets.py.
    readonly property var panel: {
        const revisionSuffix = revisionRecorded ? `, ${revisionText()}` : "";
        const lastSuccess = { text: `Last successful ${label}: ${age(lastSuccessAt)}`, tone: "subdued" };
        let title = `${subject} has not reported`;
        let when = `Booted ${age(bootedAt)}`;
        let lines = [{ text: `No record in ${statusFile}` }];
        if (known && !needsAttention) {
            title = subject;
            when = "";
            lines = [lastSuccess];
        } else if (failed) {
            title = `${subject} failed`;
            when = `${age(finishedAt)}${revisionSuffix}`;
            lines = [{ text: error || "No error was recorded" }, lastSuccess];
        } else if (known) {
            title = `${subject} has not run`;
            when = `Last run ${age(finishedAt)}${revisionSuffix}`;
            lines = [lastSuccess];
        }
        return {
            title: title,
            status: retrying ? "Running now" : "",
            tone: "accent",
            lines: (when === "" ? [] : [{ text: when, tone: "muted" }]).concat(lines),
            sections: [{
                rows: (retrying ? [] : [
                    { id: "retry", icon: "󰑐", title: "Run it again", command: [label, "retry"] }
                ]).concat([
                    { id: "log", icon: "󰈙", title: `Open the ${label} log`, command: [label, "log"], closes: true }
                ])
            }]
        };
    }

    // Tom may start any unit without a password (security.sudo.extraRules in
    // the host's configuration). This returns once the unit has finished.
    function retry(): void {
        starter.running = true;
    }

    function openLog(): void {
        Quickshell.execDetached([
            "@uwsm@", "app", "--", "@ghostty@", "-e",
            "@journalctl@", "--unit", unit, "--lines", "300", "--pager-end"
        ]);
    }

    function update(payload: string): void {
        try {
            const status = JSON.parse(payload);
            result = status.result ?? "";
            error = status.error ?? "";
            finishedAt = status.finishedAt ?? 0;
            lastSuccessAt = status.lastSuccessAt ?? 0;
            revisionRecorded = "revision" in status;
            revision = status.revision ?? "";
        } catch (parseError) {
            // No run has finished since the recorder was deployed.
            finishedAt = 0;
        }
        now = Date.now() / 1000;
        // Retries keep failing the same way; notify once per failure streak.
        if (failed && !notifiedFailure)
            Quickshell.execDetached([
                "@notifySend@", "-a", "NixOS", "-u", "critical",
                `${subject} failed`, [revisionText(), error].filter(part => part !== "").join(" · ")
            ]);
        notifiedFailure = failed;
    }

    Process {
        id: reader
        command: ["@cat@", root.statusFile]
        stdout: StdioCollector {
            onStreamFinished: root.update(this.text)
        }
    }

    Process {
        id: starter
        command: ["/run/wrappers/bin/sudo", "-n", "/run/current-system/sw/bin/systemctl", "start", root.unit]
        onExited: reader.running = true
    }

    // When the machine booted, from the kernel's btime. Read once: it only
    // moves when the wall clock is stepped.
    Process {
        command: ["@cat@", "/proc/stat"]
        running: root.missingGraceSeconds > 0
        stdout: StdioCollector {
            onStreamFinished: {
                const match = /^btime (\d+)$/m.exec(this.text);
                root.bootedAt = match ? Number(match[1]) : 0;
            }
        }
    }

    Timer {
        interval: 60000
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: reader.running = true
    }
}
