import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import QtQuick

ShellRoot {
    id: sky

    readonly property var outputs: (@outputs@)
    property string choice: "live"
    property int minutes: -1
    property var report: null
    readonly property bool fresh: report !== null && clock.date.getTime() - report.updatedAt < 3 * 3600000
    readonly property string weather: choice !== "live" ? choice : fresh ? kindOf(report.code) : "clear"
    property bool reducedMotion: false
    readonly property bool moving: !reducedMotion && windows.instances.some(w => w.open)
    readonly property bool inView: !reducedMotion && windows.instances.some(w => w.exposed)

    SystemClock {
        id: clock
        precision: SystemClock.Minutes
        onDateChanged: cache.reload()
    }

    FileView {
        id: cache
        path: @weatherFile@
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoadFailed: sky.report = null
        onLoaded: {
            try {
                const data = JSON.parse(text());
                sky.report = Number.isFinite(data?.updatedAt) && Number.isFinite(data.code)
                    && Number.isFinite(data.windDirection) && Number.isFinite(data.windSpeed)
                    && Number.isFinite(data.snowDepth) ? data : null;
            } catch (error) {
                sky.report = null;
            }
        }
    }

    // The sums from here to `drift` are in mac-bar/page/sky.js too; change both.
    // Solar altitude over Prague. The day count starts at noon UTC on 1 January 2000.
    function sunHeight(time: real): real {
        const rad = Math.PI / 180;
        const d = time / 86400000 - 10957.5;
        const g = (357.529 + 0.98560028 * d) * rad;
        const tilt = 23.439 * rad;
        const lon = (280.459 + 0.98564736 * d + 1.915 * Math.sin(g) + 0.02 * Math.sin(2 * g)) * rad;
        const ascension = Math.atan2(Math.cos(tilt) * Math.sin(lon), Math.cos(lon));
        const declination = Math.asin(Math.sin(tilt) * Math.sin(lon));
        const hour = (18.697374558 + 24.06570982441908 * d) * 15 * rad + 14.43 * rad - ascension;
        const lat = 50.08 * rad;
        return Math.asin(Math.sin(lat) * Math.sin(declination)
            + Math.cos(lat) * Math.cos(declination) * Math.cos(hour)) / rad;
    }

    function ease(low: real, high: real): real {
        const t = Math.max(0, Math.min(1, (altitude - low) / (high - low)));
        return t * t * (3 - 2 * t);
    }

    readonly property real altitude: sunHeight(minutes < 0 ? clock.date.getTime()
        : new Date(clock.date).setHours(0, minutes, 0, 0))
    readonly property real day: ease(1, 8)
    readonly property real dusk: ease(-10, -2)
    readonly property real light: ease(-9, 5)
    readonly property real dimming: 0.12 + 0.25 * ease(0, 8)

    function kindOf(code: int): string {
        if (code <= 1) return "clear";
        if (code === 2) return "partly";
        if (code === 3) return "cloudy";
        if (code <= 48) return "fog";
        if (code <= 57) return "drizzle";
        if (code <= 67 || (code >= 80 && code <= 82)) return "rain";
        if (code <= 86) return "snow";
        return "storm";
    }

    readonly property var presets: ({
        clear: {},
        partly: {cover: 0.45},
        cloudy: {cover: 1},
        drizzle: {cover: 1, ground: 1, rain: 0.35},
        rain: {cover: 1, ground: 1, rain: 1, wind: 16},
        storm: {cover: 1, ground: 1, rain: 1.8, storm: 1, wind: 42},
        snow: {cover: 1, ground: 0.6, snow: 1, white: 1, wind: 8},
        settled: {white: 1},
        fog: {cover: 0.85, ground: 0.2, fog: 1, wind: 3}
    })
    readonly property var aim: {
        const target = Object.assign({cover: 0, ground: 0, rain: 0, snow: 0, white: 0,
            fog: 0, storm: 0, wind: 10}, presets[weather]);
        if (choice === "live" && fresh) {
            // Wind is named after where it comes from. A west wind blows right.
            target.wind = -Math.sin(report.windDirection * Math.PI / 180) * report.windSpeed;
            target.white = Number(report.snowDepth >= 0.01);
        }
        return target;
    }
    property real cover: 0
    property real ground: 0
    property real rain: 0
    property real snow: 0
    property real white: 0
    property real fog: 0
    property real storm: 0
    property real wind: 10
    property bool changing: false
    onAimChanged: changing = true

    function drift(step: real): void {
        let pending = false;
        for (const key in aim) {
            const gap = aim[key] - sky[key];
            if (!inView || Math.abs(gap) < 0.002) {
                sky[key] = aim[key];
            } else {
                sky[key] += gap * step * (key === "white" ? 0.6 : 1.3);
                pending = true;
            }
        }
        changing = pending;
    }

    // Integrate the wind as well as time so a gust doesn't teleport every petal.
    property real elapsed: 0
    property real travel: 0
    property real gust: 0
    property real bolt: 0
    property real nextBolt: 0
    Timer {
        id: frame
        property real last: 0
        interval: 33
        repeat: true
        running: sky.moving || sky.changing
        onRunningChanged: last = Date.now()
        onTriggered: {
            const now = Date.now();
            const step = Math.max(0, Math.min(0.05, (now - last) / 1000));
            last = now;
            if (sky.changing)
                sky.drift(step);
            if (!sky.moving)
                return;
            sky.elapsed += step;
            sky.travel += step * sky.wind;
            sky.gust += step * Math.abs(sky.wind);
            if (sky.storm > 0.5 && sky.elapsed > sky.nextBolt) {
                if (sky.nextBolt > 0)
                    sky.bolt = 1;
                sky.nextBolt = sky.elapsed + 7 + Math.random() * 8;
            } else if (sky.storm <= 0.5) {
                sky.nextBolt = 0;
            }
            if (sky.bolt > 0)
                sky.bolt = Math.max(0, sky.bolt - step * 1.6);
        }
    }

    // Quickshell 0.3 updates membership but not all IPC-only window flags.
    Connections {
        target: Hyprland
        function onRawEvent(event): void {
            switch (event.name) {
            case "openwindow":
            case "closewindow":
            case "changefloatingmode":
            case "fullscreen":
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
            case "dpms":
                Hyprland.refreshMonitors();
                break;
            }
        }
    }
    // Some compositors send no event for a change of power state.
    Timer {
        interval: 5000
        running: Hyprland.monitors.values.length > 0
        repeat: true
        onTriggered: Hyprland.refreshMonitors()
    }

    Variants {
        id: windows
        model: Quickshell.screens.filter(s => sky.outputs[s.name] !== undefined)
        SkyWindow { climate: sky }
    }

    IpcHandler {
        target: "sky"

        function preview(weather: string, minutes: int): void {
            if ((weather !== "live" && !Object.prototype.hasOwnProperty.call(sky.presets, weather))
                    || minutes < -1 || minutes >= 1440)
                return;
            sky.minutes = minutes;
            sky.choice = weather;
        }
        function live(): void {
            sky.choice = "live";
            sky.minutes = -1;
        }
        function setReducedMotion(enabled: bool): void {
            sky.reducedMotion = enabled;
        }
        function status(): string {
            return JSON.stringify({choice: sky.choice, minutes: sky.minutes, altitude: sky.altitude,
                weather: sky.weather, white: sky.white, wind: sky.wind, changing: sky.changing,
                reducedMotion: sky.reducedMotion, outputs: windows.instances.map(w => ({
                    name: w.modelData.name, exposed: w.exposed, open: w.open, ready: w.ready
                }))});
        }
    }
}
