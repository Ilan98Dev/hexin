import QtQuick
import QtQuick.Layouts
import qs.config

// Rounded M3 tonal surface; children are stacked in a column.
Rectangle {
    id: root

    default property alias content: lay.data
    property int padding: 12
    property alias spacing: lay.spacing
    // Desktop widgets sit directly on the wallpaper, so they can opt into a
    // denser surface instead of the usual translucent container.
    property bool strong: false

    implicitHeight: lay.implicitHeight + padding * 2
    radius: Theme.radiusSmall + 4
    color: strong ? Theme.surfaceHigh : Theme.glassTint
    border.width: 1
    border.color: Theme.glassBorder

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
    Behavior on border.color {
        ColorAnimation {
            duration: Theme.animMicro
        }
    }

    ColumnLayout {
        id: lay
        anchors {
            left: parent.left
            right: parent.right
            top: parent.top
            margins: root.padding
        }
        spacing: 8
    }
}
