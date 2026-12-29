import QtQuick

// Bake only when sun or weather changes. Motion then costs one textured quad
// for the entire landscape, even during twilight or on partly cloudy days.
ShaderEffectSource {
    id: landscape
    required property var climate
    required property string part
    required property real scaleFactor
    required property bool active
    live: false
    hideSource: true
    textureSize: Qt.size(Math.round(width * scaleFactor), Math.round(height * scaleFactor))
    sourceItem: paint

    readonly property bool snowOnly: climate.white === 1 && Math.max(climate.cover, climate.snow) === 1
    readonly property bool dry: !snowOnly && (climate.cover < 1 || climate.ground < 1)
    readonly property bool wet: !snowOnly && climate.cover > 0
    readonly property bool snowy: climate.white > 0
    readonly property bool ready: day.ready && dusk.ready && night.ready && wetDay.ready
        && wetNight.ready && snowDay.ready && snowNight.ready

    // Keep the last complete frame until the decoder has all its replacements.
    function updateScene(): void {
        if (ready && active)
            scheduleUpdate();
    }
    onReadyChanged: Qt.callLater(updateScene)
    onActiveChanged: Qt.callLater(updateScene)
    onTextureSizeChanged: Qt.callLater(updateScene)

    component Picture: Image {
        required property string scene
        required property bool needed
        readonly property bool ready: !needed || status === Image.Ready
        visible: false
        asynchronous: true
        cache: false
        sourceSize: landscape.textureSize
        source: needed ? `scenes/${landscape.part}-${scene}.jpg` : ""
    }
    Picture { id: day; scene: "day"; needed: landscape.dry && climate.day > 0 }
    Picture { id: dusk; scene: "dusk"; needed: landscape.dry && climate.day < 1 && climate.dusk > 0 }
    Picture { id: night; scene: "night"; needed: landscape.dry && climate.dusk < 1 }
    Picture { id: wetDay; scene: "wet-day"; needed: landscape.wet && climate.light > 0 }
    Picture { id: wetNight; scene: "wet-night"; needed: landscape.wet && climate.light < 1 }
    Picture { id: snowDay; scene: "snow-day"; needed: landscape.snowy && climate.light > 0 }
    Picture { id: snowNight; scene: "snow-night"; needed: landscape.snowy && climate.light < 1 }

    ShaderEffect {
        id: paint
        anchors.fill: parent
        blending: false
        property var clearDay: day
        property var clearDusk: dusk
        property var clearNight: night
        property var rainDay: wetDay
        property var rainNight: wetNight
        property var whiteDay: snowDay
        property var whiteNight: snowNight
        property vector4d sun: Qt.vector4d(climate.day, climate.dusk, climate.light, climate.dimming)
        property vector4d weather: Qt.vector4d(climate.cover, climate.ground, climate.white,
            Math.max(climate.cover, climate.snow))
        // The middle panel meets the taller portraits 376 logical pixels below their tops.
        property vector2d pavement: landscape.part === "centre" ? Qt.vector2d(0.74, 0.84)
            : Qt.vector2d(0.65, 0.715)
        onSunChanged: Qt.callLater(landscape.updateScene)
        onWeatherChanged: Qt.callLater(landscape.updateScene)
        fragmentShader: "landscape.frag.qsb"
    }
}
