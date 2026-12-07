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

    readonly property bool known: finishedAt > 0
    readonly property bool failed: known && result !== "success"
    readonly property bool stale: known && now - finishedAt > staleSeconds
    readonly property bool unreported: !known && missingGraceSeconds > 0 && bootedAt > 0 && now - bootedAt > missingGraceSeconds
    readonly property bool needsAttention: failed || stale || unreported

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

    function tooltip(): string {
        if (unreported)
            return [
                `${subject} has not reported at all · booted ${age(bootedAt)}`,
                `No record in ${statusFile}`,
                "Click to open the log"
            ].join("\n");
        const revisionSuffix = revisionRecorded ? ` · ${revisionText()}` : "";
        const lines = [];
        if (failed)
            lines.push(`${subject} failed · ${age(finishedAt)}${revisionSuffix}`, error);
        else
            lines.push(`${subject} has not run · last run ${age(finishedAt)}${revisionSuffix}`);
        lines.push(`Last success · ${age(lastSuccessAt)}`, "Click to open the log");
        return lines.join("\n");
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
