import QtQuick

Item {
    id: air
    required property var climate
    required property string part
    readonly property real light: climate.light
    readonly property color mist: Qt.rgba((70 + 140 * light) / 255, (72 + 143 * light) / 255,
        (100 + 122 * light) / 255, 1)
    readonly property color water: light > 0.4 ? "#dfe7f5" : "#aebbe6"
    readonly property vector4d clock: visible
        ? Qt.vector4d(climate.elapsed, climate.travel, climate.gust, climate.wind) : Qt.vector4d(0, 0, 0, 0)

    component Field: ShaderEffect {
        width: air.width
        height: air.height
        required property real kind
        required property real capacity
        required property real amount
        required property color hue
        property vector4d motion: visible ? air.clock : Qt.vector4d(0, 0, 0, 0)
        property vector2d area: Qt.vector2d(width, height)
        property real light: air.light
        property real seed: air.part === "left" ? 53 : air.part === "right" ? 251 : 0
        property real ground: air.part === "centre" ? 0.83 : 0.72
        visible: amount > 0.01
        mesh: Qt.size(4 * capacity - 1, 1)
        vertexShader: "weather.vert.qsb"
        fragmentShader: "weather.frag.qsb"
    }

    // Unlike small particles, a bank crossing a bezel needs the same position
    // and density on both sides. Use the panorama as a single coordinate space.
    Rectangle {
        width: air.width
        height: air.part === "centre" ? air.height * 2048 / 1296 : air.height
        anchors.verticalCenter: parent.verticalCenter
        opacity: climate.fog
        visible: opacity > 0.01
        gradient: Gradient {
            GradientStop { position: 0; color: Qt.alpha(air.mist, 0.04) }
            GradientStop { position: 376 / 2048; color: Qt.alpha(air.mist, 0.12) }
            GradientStop { position: 1348 / 2048; color: Qt.alpha(air.mist, 0.62) }
            GradientStop { position: 1672 / 2048; color: Qt.alpha(air.mist, 0.5) }
            GradientStop { position: 1; color: Qt.alpha(air.mist, 0.42) }
        }
    }
    Field {
        kind: 0 // Fog banks
        width: air.width * (air.part === "centre" ? 2 : 4)
        height: width * 1296 / 4608
        x: air.part === "left" ? 0 : air.part === "centre" ? -width / 4 : -3 * width / 4
        anchors.verticalCenter: parent.verticalCenter
        seed: 0
        capacity: 14
        amount: capacity
        opacity: climate.fog
        visible: opacity > 0.01
        hue: air.mist
    }
    Field {
        kind: 1 // Drops
        capacity: 420
        amount: 230 * climate.rain
        hue: air.water
    }
    Field {
        kind: 2 // Ripples
        capacity: 46
        amount: capacity * Math.min(1, climate.rain)
        hue: air.water
    }
    Field {
        kind: 3 // Flakes
        capacity: 480
        amount: capacity * climate.snow
        hue: air.light > 0.4 ? "white" : "#d5dcf5"
    }
    Rectangle {
        anchors.fill: parent
        color: "#cdd4ff"
        opacity: 0.3 * climate.bolt * climate.bolt
        visible: opacity > 0
    }
    Field {
        kind: 4 // Petals
        capacity: 26
        amount: capacity * (1 - 0.6 * Math.min(1, climate.rain)) * (1 - climate.snow)
        hue: climate.dusk < 0.5 ? "#e58bb0" : "#f7a3b5"
    }
}
