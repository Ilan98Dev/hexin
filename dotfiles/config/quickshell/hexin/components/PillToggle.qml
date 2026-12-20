import QtQuick
import qs.config

// Tactile M3 pill rocker switch. The knob overshoots slightly (OutBack) so
// the control feels physical without a heavy animation.
Item {
    id: root

    property bool checked: false
    property bool interactive: true
    property color activeColor: Theme.primary
    property color inactiveColor: Theme.surfaceHighest
    property color knobOn: Theme.onPrimary
    property color knobOff: Theme.subtext

    signal toggled(bool value)

    implicitWidth: 52
    implicitHeight: 28

    Rectangle {
        id: track
        anchors.fill: parent
        radius: height / 2
        color: root.checked ? root.activeColor : root.inactiveColor
        border.width: 1
        border.color: root.checked ? Qt.alpha(root.knobOn, 0.14) : Theme.outlineSoft

        Behavior on color {
            ColorAnimation {
                duration: Theme.animMicro
            }
        }
        Behavior on border.color {
            ColorAnimation {
                duration: Theme.animMicro
            }
        }
    }

    Rectangle {
        id: knob
        width: parent.height - 8
        height: width
        radius: width / 2
        y: 4
        x: root.checked ? parent.width - width - 4 : 4
        color: root.checked ? root.knobOn : root.knobOff
        scale: ma.pressed ? 0.9 : 1

        Behavior on x {
            NumberAnimation {
                duration: Theme.animSnappy
                easing.type: Theme.easeOutBack
            }
        }
        Behavior on color {
            ColorAnimation {
                duration: Theme.animMicro
            }
        }
        Behavior on scale {
            NumberAnimation {
                duration: Theme.animMicro
                easing.type: Theme.easeOutQuart
            }
        }
    }

    MouseArea {
        id: ma
        anchors.fill: parent
        enabled: root.interactive
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.toggled(!root.checked)
    }
}
