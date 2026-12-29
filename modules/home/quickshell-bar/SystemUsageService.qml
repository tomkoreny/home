import Quickshell
import Quickshell.Io
import QtQuick

// CPU and memory use of the whole machine, read from /proc every two seconds.
// Which programs account for it is only worked out while `watching` (the panel
// is open): that walks every process, about 150 ms of work each time.
Scope {
    id: root

    property bool watching: false
    // After each reading, also when the numbers are the same as before.
    signal sampled

    property int cpuPercent: 0
    property int memoryPercent: 0
    property real memoryUsedKib: 0
    property real memoryTotalKib: 0
    property real swapUsedKib: 0
    // Rows of system-usage.py, kept from the last hover until the next reading.
    property var topMemory: []
    property var topCpu: []

    // /proc/stat counts since boot; use is the change between two readings.
    property real lastCpuTotal: 0
    property real lastCpuIdle: 0

    function update(payload: string): void {
        const memory = {};
        for (const line of payload.split("\n")) {
            if (line.startsWith("cpu ")) {
                // user nice system idle iowait irq softirq steal
                const counts = line.trim().split(/\s+/).slice(1, 9).map(Number);
                const total = counts.reduce((sum, count) => sum + count, 0);
                const idle = counts[3] + counts[4];
                if (lastCpuTotal > 0 && total > lastCpuTotal)
                    cpuPercent = Math.round(100 * (1 - (idle - lastCpuIdle) / (total - lastCpuTotal)));
                lastCpuTotal = total;
                lastCpuIdle = idle;
                continue;
            }
            const field = line.match(/^(MemTotal|MemAvailable|SwapTotal|SwapFree):\s+(\d+) kB/);
            if (field)
                memory[field[1]] = Number(field[2]);
        }
        if (!(memory.MemTotal > 0))
            return;
        memoryTotalKib = memory.MemTotal;
        memoryUsedKib = memory.MemTotal - (memory.MemAvailable ?? 0);
        memoryPercent = Math.round(100 * memoryUsedKib / memoryTotalKib);
        sampled();
        swapUsedKib = (memory.SwapTotal ?? 0) - (memory.SwapFree ?? 0);
    }

    function updatePrograms(payload: string): void {
        try {
            const programs = JSON.parse(payload);
            topMemory = programs.memory ?? [];
            topCpu = programs.cpu ?? [];
        } catch (error) {
            console.warn(`Unable to parse program usage: ${error}`);
        }
    }

    function size(kib: real): string {
        return kib >= 1048576 ? `${(kib / 1048576).toFixed(1)} GB` : `${Math.round(kib / 1024)} MB`;
    }

    function label(program: var): string {
        return program.count > 1 ? `${program.name} ×${program.count}` : program.name;
    }

    // The panel behind the bar item (BarPanel.qml draws it). `card` is the
    // GraphicsCardService, read only while the panel is open.
    function panel(card: var): var {
        const figure = (id, title, fraction, meta, detail) => ({
            id: id, title: title, fraction: Math.max(0, Math.min(1, fraction)), meta: meta, detail: detail,
            tone: fraction >= 0.9 ? "muted" : "accent"
        });
        const swap = swapUsedKib >= 102400 ? `, and ${size(swapUsedKib)} of swap` : "";
        const rows = [
            figure("cpu", "Processor", cpuPercent / 100, `${cpuPercent}%`, ""),
            figure("memory", "Memory", memoryPercent / 100, `${memoryPercent}%`, `${size(memoryUsedKib)} of ${size(memoryTotalKib)}${swap}`)
        ];
        if (card.memoryTotalMib > 0)
            rows.push(figure("graphics", "Graphics card", card.percent / 100, `${card.percent}%, ${card.temperature} °C`,
                `${size(card.memoryUsedMib * 1024)} of ${size(card.memoryTotalMib * 1024)}, ${Math.round(card.watts)} W`));
        const programs = (title, list, note, text) => ({
            title: title, note: note,
            rows: list.slice(0, 4).map(program => ({ id: `${title} ${program.name}`, title: label(program), meta: text(program), tone: "subdued" }))
        });
        return {
            title: "This computer",
            sections: [
                { rows: rows },
                programs("Most processor", topCpu, "100% is one core", program => `${program.percent}%`),
                programs("Most memory", topMemory, "", program => size(program.kib)),
                { rows: [{ id: "htop", icon: String.fromCodePoint(0xF018D), title: "Open htop", command: ["system", "htop"], closes: true }] }
            ].filter(section => section.rows.length > 0)
        };
    }

    function openMonitor(): void {
        Quickshell.execDetached(["@uwsm@", "app", "--", "@ghostty@", "-e", "@htop@"]);
    }

    Process {
        id: reader
        command: ["@cat@", "/proc/stat", "/proc/meminfo"]
        stdout: StdioCollector {
            onStreamFinished: root.update(this.text)
        }
    }

    Timer {
        interval: 2000
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: reader.running = true
    }

    Process {
        id: programReader
        command: ["@python@", "@usageHelper@"]
        stdout: StdioCollector {
            onStreamFinished: root.updatePrograms(this.text)
        }
    }

    Timer {
        interval: 3000
        repeat: true
        running: root.watching
        triggeredOnStart: true
        onTriggered: programReader.running = true
    }
}
