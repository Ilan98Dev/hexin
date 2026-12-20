import QtQuick
import QtQuick.Layouts
import qs.config

// Liquid-glass sibling of Card, used by the draggable desktop widgets.
// Same column layout API, but the surface is a floating glass layer.
LiquidGlassCard {
    id: root

    default property alias content: lay.data
    property int padding: 12
    property alias spacing: lay.spacing

    implicitHeight: lay.implicitHeight + padding * 2
    radius: Theme.radiusSmall + 4
    elevation: 2
    rimIntensity: 0.9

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
