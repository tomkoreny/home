import Quickshell
import Quickshell.Io
import QtQuick

Scope {
    id: root

    property string state: "ok"
    property real latency: -1
    property var vpns: []
    property bool vpnDown: false
    readonly property bool needsAttention: state !== "ok" || vpnDown
    readonly property string text: state === "offline" ? "Offline"
        : state === "slow" ? `Slow, ${Math.round(latency)} ms` : vpnDown ? "VPN down" : ""
    readonly property var panel: ({
        title: "Connection",
        status: state === "offline" ? "Offline" : latency >= 0 ? `${Math.round(latency)} ms` : "Checking…",
        sections: [{ title: "VPNs", rows: vpns.map(vpn => ({
            id: vpn.id, title: vpn.label, meta: vpn.up ? "Up" : "Down", tone: vpn.up ? "text" : "muted"
        })) }],
        footer: "VPN status shows local routes, not whether a peer is answering."
    })

    // Starlink can briefly lose a packet or add tens of milliseconds. Require
    // three consecutive samples in either direction and a lower recovery
    // threshold. On a miss try a different network at the next interval.
    property string pending: ""
    property int streak: 0
    property int replies: 0
    property int vpnStreak: 0
    property bool alternate: false

    function sample(ms: real): void {
        if (ms < 0)
            alternate = !alternate;
        const candidate = ms < 0 ? "offline" : ms >= (state === "slow" ? 85 : 120) ? "slow" : "ok";
        streak = candidate === pending ? streak + 1 : 1;
        pending = candidate;
        // Even a mix of fast and slow replies proves we're back online.
        replies = state === "offline" && ms >= 0 ? replies + 1 : 0;
        if (streak >= 3)
            state = candidate;
        else if (replies >= 3)
            state = "ok";
        // Don't label the first fast reply during recovery as a slow one.
        if (candidate === state || (state === "ok" && ms >= 0))
            latency = ms;
    }

    function routesChanged(routes: var): void {
        // strongSwan installs both split routes in table 220 only while the
        // child SA is up. Checking its systemd unit would just find charon.
        const ready = routes.filter(route => (!route.type || route.type === "unicast")
            && !route.flags.includes("linkdown"));
        const wireguard = ready.some(route => route.dev === "wg0");
        const ipsec = ["10.10.3.0/24", "10.20.0.0/24"].every(prefix =>
            ready.some(route => Number(route.table) === 220 && route.dst === prefix));
        const yggdrasil = ready.some(route => route.dev === "tun0" && route.dst === "200::/7");
        if (vpns[0]?.up !== wireguard || vpns[1]?.up !== ipsec || vpns[2]?.up !== yggdrasil) {
            vpns = [
                { id: "wg0", label: "WireGuard", up: wireguard },
                { id: "tmobile", label: "T-Mobile IPsec", up: ipsec },
                { id: "tun0", label: "Yggdrasil", up: yggdrasil }
            ];
        }
        const down = !wireguard || !ipsec || !yggdrasil;
        vpnStreak = down === vpnDown ? 0 : vpnStreak + 1;
        if (vpnStreak >= 3) {
            vpnDown = down;
            vpnStreak = 0;
        }
    }

    Process {
        id: ping
        command: ["@ping@", "-n", "-q", "-c1", "-W2", "-s16", root.alternate ? "9.9.9.9" : "1.1.1.1"]
        environment: ({ LC_ALL: "C" })
        stdout: StdioCollector {
            onStreamFinished: {
                const roundTrip = /= ([0-9.]+)\//.exec(this.text);
                root.sample(roundTrip ? Number(roundTrip[1]) : -1);
            }
        }
    }

    Process {
        id: routes
        command: ["@ip@", "-j", "route", "show", "table", "all"]
        stdout: StdioCollector {
            onStreamFinished: if (this.text) root.routesChanged(JSON.parse(this.text))
        }
    }

    Timer {
        interval: 8000
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: {
            ping.running = true;
            routes.running = true;
        }
    }
}
