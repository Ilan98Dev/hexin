import QtQuick
import QtQuick.Layouts
import qs.config
import qs.services
import qs.components

// The visible task list written by the agent's update_plan tool. One card per
// user request; later updates replace the steps in place so the checklist
// ticks off live while the agent works through it.
Item {
    id: root

    property var message: ({})
    property int index: 0
    property bool showTime: false
    property bool stagger: true

    readonly property var steps: {
        const raw = Array.isArray(message.steps) ? message.steps : []
        return raw.filter(s => s && String(s.title || "").length > 0)
    }
    readonly property int total: steps.length
    readonly property int done: steps.filter(s => normalizeStatus(s.status) === "completed").length
    readonly property bool working: steps.some(s => normalizeStatus(s.status) === "in_progress")
    readonly property real progress: total > 0 ? done / total : 0

    implicitHeight: layout.implicitHeight
    Layout.fillWidth: true

    transform: Translate {
        id: shift
        y: 14
    }
    opacity: 0

    Component.onCompleted: {
        if (Theme.anim <= 0) {
            root.opacity = 1;
            shift.y = 0;
        } else {
            entry.start();
        }
    }

    SequentialAnimation {
        id: entry

        PauseAnimation {
            duration: root.stagger ? Math.max(0, Math.min(root.index, 7)) * 32 : 0
        }
        ParallelAnimation {
            NumberAnimation {
                target: root
                property: "opacity"
                to: 1
                duration: Math.max(120, Theme.anim + 60)
                easing.type: Easing.OutCubic
            }
            NumberAnimation {
                target: shift
                property: "y"
                to: 0
                duration: Math.max(160, Theme.anim + 90)
                easing.type: Easing.OutCubic
            }
        }
    }

    RowLayout {
        id: layout
        width: parent.width
        spacing: 12

        Rectangle {
            Layout.alignment: Qt.AlignTop
            Layout.topMargin: 1
            Layout.preferredWidth: 30
            Layout.preferredHeight: 30
            radius: 10
            color: Theme.accentSoft
            border.width: 1
            border.color: Qt.alpha(Theme.accent, 0.45)

            Glyph {
                anchors.centerIn: parent
                text: Icons.bars
                color: Theme.accent
                font.pixelSize: Theme.fontSmall + 1
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignTop
            spacing: 6

            RowLayout {
                Layout.fillWidth: true
                spacing: 6

                Txt {
                    text: "HexinAgent"
                    color: Theme.accent
                    font.pixelSize: Theme.fontSmall
                    font.bold: true
                }

                Txt {
                    text: "· Task list"
                    color: Theme.subtext
                    font.pixelSize: Theme.fontSmall
                }

                Txt {
                    visible: root.showTime && (root.message.ts || 0) > 0
                    text: "· " + Time.formatTime(new Date(root.message.ts || 0), false)
                    color: Theme.subtext
                    font.pixelSize: Theme.fontSmall - 1
                }

                Item {
                    Layout.fillWidth: true
                }
            }

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: planCol.implicitHeight + 24
                radius: Theme.radius + 2
                color: Theme.card
                border.width: 1
                border.color: root.total > 0 && root.done === root.total
                    ? Qt.alpha(Theme.green, 0.36)
                    : Qt.alpha(Theme.accent, 0.32)

                ColumnLayout {
                    id: planCol
                    x: 12
                    y: 12
                    width: parent.width - 24
                    spacing: 10

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 8

                        Glyph {
                            text: Icons.bars
                            color: Theme.accent
                            font.pixelSize: Theme.fontSmall + 1
                        }

                        Txt {
                            Layout.fillWidth: true
                            text: "Task list"
                            color: Theme.accent
                            font.bold: true
                            font.pixelSize: Theme.fontSmall + 1
                        }

                        Txt {
                            text: root.done + " / " + root.total + " done"
                            color: root.total > 0 && root.done === root.total ? Theme.green : Theme.subtext
                            font.pixelSize: Theme.fontSmall - 1
                            font.bold: root.working || (root.total > 0 && root.done === root.total)
                        }
                    }

                    Rectangle {
                        visible: root.total > 0
                        Layout.fillWidth: true
                        Layout.preferredHeight: 4
                        radius: 2
                        color: Theme.outlineSoft

                        Rectangle {
                            width: parent.width * root.progress
                            height: parent.height
                            radius: parent.radius
                            color: root.total > 0 && root.done === root.total ? Theme.green : Theme.accent

                            Behavior on width {
                                NumberAnimation {
                                    duration: Theme.animFast
                                    easing.type: Easing.OutCubic
                                }
                            }
                        }
                    }

                    Repeater {
                        model: root.steps

                        delegate: RowLayout {
                            id: stepRow

                            required property var modelData

                            readonly property string status: root.normalizeStatus(modelData && modelData.status)

                            Layout.fillWidth: true
                            spacing: 10

                            Item {
                                Layout.alignment: Qt.AlignTop
                                Layout.topMargin: 1
                                Layout.preferredWidth: 18
                                Layout.preferredHeight: 18

                                // Completed: checked badge.
                                Rectangle {
                                    anchors.centerIn: parent
                                    visible: stepRow.status === "completed"
                                    width: 16
                                    height: 16
                                    radius: 5
                                    color: Qt.alpha(Theme.green, 0.16)
                                    border.width: 1
                                    border.color: Qt.alpha(Theme.green, 0.55)

                                    Glyph {
                                        anchors.centerIn: parent
                                        text: Icons.check
                                        color: Theme.green
                                        font.pixelSize: Theme.fontSmall - 2
                                    }
                                }

                                // In progress: accent ring with a pulsing dot.
                                Rectangle {
                                    anchors.centerIn: parent
                                    visible: stepRow.status === "in_progress"
                                    width: 16
                                    height: 16
                                    radius: 8
                                    color: "transparent"
                                    border.width: 2
                                    border.color: Theme.accent

                                    Rectangle {
                                        anchors.centerIn: parent
                                        width: 6
                                        height: 6
                                        radius: 3
                                        color: Theme.accent

                                        SequentialAnimation on opacity {
                                            running: Theme.anim > 0 && stepRow.status === "in_progress"
                                            loops: Animation.Infinite
                                            NumberAnimation {
                                                to: 0.35
                                                duration: 620
                                                easing.type: Easing.InOutSine
                                            }
                                            NumberAnimation {
                                                to: 1
                                                duration: 620
                                                easing.type: Easing.InOutSine
                                            }
                                        }
                                    }
                                }

                                // Pending: empty ring.
                                Rectangle {
                                    anchors.centerIn: parent
                                    visible: stepRow.status === "pending"
                                    width: 16
                                    height: 16
                                    radius: 8
                                    color: "transparent"
                                    border.width: 1
                                    border.color: Qt.alpha(Theme.subtext, 0.55)
                                }
                            }

                            Txt {
                                Layout.fillWidth: true
                                text: String(modelData && modelData.title || "")
                                color: status === "completed" ? Theme.subtext
                                    : (status === "in_progress" ? Theme.text : Theme.subtext)
                                font.pixelSize: Theme.fontSize
                                font.bold: status === "in_progress"
                                font.strikeout: status === "completed"
                                opacity: status === "pending" ? 0.82 : 1
                                wrapMode: Text.Wrap

                                Behavior on color {
                                    ColorAnimation {
                                        duration: Theme.animFast
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    function normalizeStatus(status) {
        const s = String(status || "").toLowerCase();
        if (s === "completed" || s === "complete" || s === "done")
            return "completed";
        if (s === "in_progress" || s === "inprogress" || s === "active")
            return "in_progress";
        return "pending";
    }
}
