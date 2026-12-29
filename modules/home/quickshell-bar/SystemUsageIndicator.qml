import QtQuick
import QtQuick.Shapes

// The last minute of processor use as a graph that keeps moving, and memory as
// a level.
ShapeOrNumber {
    id: root

    required property var service
    // Whether anyone can see the bar; the graph stands still otherwise.
    required property bool live

    readonly property int points: 26
    readonly property int graphWidth: 44
    readonly property real step: graphWidth / (points - 3)
    property var history: Array(points).fill(0)
    property real readAt: 0

    Connections {
        target: root.service

        function onSampled(): void {
            root.history = root.history.slice(1).concat([root.service.cpuPercent]);
            root.readAt = Pulse.slowTime;
        }
    }

    PulseHold {
        slow: true
        active: root.live && !root.numbers
    }

    Item {
        width: root.graphWidth
        height: 16
        anchors.verticalCenter: parent.verticalCenter
        clip: true

        Shape {
            id: graph

            // Slides by one step between two readings, two seconds apart.
            x: -root.step * Math.min(1, Math.max(0, (Pulse.slowTime - root.readAt) / 2))
            width: root.graphWidth + 2 * root.step
            height: 16
            preferredRendererType: Shape.CurveRenderer

            readonly property var line: root.history.map((value, index) =>
                Qt.point(index * root.step, 14.5 - value / 100 * 13))
            readonly property color hue: root.service.cpuPercent >= 90 ? Look.alert : Look.machine

            ShapePath {
                strokeWidth: 0
                strokeColor: "transparent"
                fillColor: Look.tint(graph.hue, 0.22)

                PathPolyline {
                    path: [Qt.point(0, 16)].concat(graph.line, [Qt.point((root.points - 1) * root.step, 16), Qt.point(0, 16)])
                }
            }

            ShapePath {
                strokeWidth: 1.4
                strokeColor: graph.hue
                fillColor: "transparent"
                joinStyle: ShapePath.RoundJoin

                PathPolyline {
                    path: graph.line
                }
            }
        }
    }

    Rectangle {
        width: 6
        height: 16
        anchors.verticalCenter: parent.verticalCenter
        radius: 3
        color: Look.track

        Rectangle {
            anchors.bottom: parent.bottom
            width: parent.width
            height: Math.max(width, parent.height * root.service.memoryPercent / 100)
            radius: 3
            color: root.service.memoryPercent >= 90 ? Look.alert : Look.machine

            Behavior on height {
                NumberAnimation { duration: 600; easing.type: Easing.OutQuint }
            }
        }
    }

    number: Repeater {
        model: [["CPU", root.service.cpuPercent], ["RAM", root.service.memoryPercent]]

        Row {
            id: figure

            required property var modelData

            anchors.verticalCenter: parent?.verticalCenter
            spacing: 4

            Text {
                height: value.height
                verticalAlignment: Text.AlignVCenter
                text: figure.modelData[0]
                color: Look.subdued
                font.family: Look.font
                font.pixelSize: 12
                font.weight: Font.DemiBold
            }

            RollingText {
                id: value

                text: `${figure.modelData[1]}%`
                color: figure.modelData[1] >= 90 ? Look.alert : Look.text
            }
        }
    }
}
