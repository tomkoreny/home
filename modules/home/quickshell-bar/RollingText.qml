import QtQuick

// A short text whose digits roll to their new value.
Row {
    id: root

    property string text: ""
    property color color: Look.text
    property int size: 12
    property int weight: Font.DemiBold
    // Shorter for a text that changes every second.
    property int duration: 480
    readonly property real lineHeight: Math.ceil(size * 1.25)

    height: lineHeight
    Accessible.role: Accessible.StaticText
    Accessible.name: text

    TextMetrics {
        id: digitSize
        text: "0"
        font.family: Look.font
        font.pixelSize: root.size
        font.weight: root.weight
        font.features: ({ tnum: 1 })
    }

    Repeater {
        model: root.text.length

        Item {
            id: cell

            required property int index
            readonly property string character: root.text.charAt(index)
            readonly property bool digit: character >= "0" && character <= "9"

            width: digit ? digitSize.advanceWidth : mark.implicitWidth
            height: root.lineHeight
            clip: digit

            Text {
                id: mark
                visible: !cell.digit
                height: parent.height
                verticalAlignment: Text.AlignVCenter
                text: cell.digit ? "" : cell.character
                color: root.color
                font: digitSize.font
            }

            Column {
                visible: cell.digit
                y: cell.digit ? -Number(cell.character) * root.lineHeight : 0

                Behavior on y {
                    NumberAnimation { duration: root.duration; easing.type: Easing.OutQuint }
                }

                Repeater {
                    model: cell.digit ? 10 : 0

                    Text {
                        required property int index

                        width: cell.width
                        height: root.lineHeight
                        verticalAlignment: Text.AlignVCenter
                        horizontalAlignment: Text.AlignHCenter
                        text: index
                        color: root.color
                        font: digitSize.font
                    }
                }
            }
        }
    }
}
