import QtQuick
import QtQuick.Effects

// What is left of each AI account's limits: a level for every window, with a
// notch for the time until it resets.
Row {
    id: root

    required property var shellRoot
    required property bool numbers

    readonly property var logos: ({
        "openai-codex": "@openaiLogo@",
        "anthropic": "@anthropicLogo@"
    })
    readonly property var spans: ({ "5h": 5 * 3600000, "7d": 7 * 86400000 })

    function timeLeft(limit: var): real {
        if (typeof limit.resetsAt !== "number")
            return -1;
        return Math.max(0, Math.min(1, (limit.resetsAt - shellRoot.now) / spans[limit.windowId]));
    }

    function hue(limit: var): color {
        if (typeof limit.remaining !== "number")
            return Look.subdued;
        if (limit.remaining <= 10)
            return Look.alert;
        return limit.remaining / 100 < timeLeft(limit) ? Look.warn : Look.ai;
    }

    height: 30
    spacing: 11

    Repeater {
        model: root.shellRoot.aiBarAccounts()

        Row {
            id: account

            required property var modelData

            height: parent.height
            spacing: 6

            Item {
                width: 14
                height: 14
                anchors.verticalCenter: parent.verticalCenter

                Image {
                    id: logo

                    anchors.fill: parent
                    source: root.logos[account.modelData.providerId] ?? ""
                    sourceSize.width: 28
                    sourceSize.height: 28
                    visible: false
                }

                MultiEffect {
                    anchors.fill: logo
                    source: logo
                    colorization: 1
                    colorizationColor: Look.ai
                }
            }

            ShapeOrNumber {
                numbers: root.numbers

                Column {
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 4

                    Repeater {
                        model: account.modelData.barLimits

                        Gauge {
                            required property var modelData

                            level: (modelData.remaining ?? 0) / 100
                            notch: root.timeLeft(modelData)
                            hue: root.hue(modelData)
                        }
                    }
                }

                number: Repeater {
                    model: account.modelData.barLimits

                    RollingText {
                        required property var modelData

                        anchors.verticalCenter: parent?.verticalCenter
                        text: root.shellRoot.aiRemainingText(modelData)
                        color: (modelData.remaining ?? 100) <= 10 ? Look.alert : Look.text
                    }
                }
            }
        }
    }

    Text {
        anchors.verticalCenter: parent.verticalCenter
        visible: root.shellRoot.aiUsageStale
        text: String.fromCodePoint(0xF0156)
        color: Look.alert
        font.family: Look.font
        font.pixelSize: 11
    }
}
