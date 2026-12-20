import QtQuick
import qs.config

// A lightweight frosted surface for floating layers and top cards
// (control centre cards, notification popups, launcher, desktop widgets).
//
// It is deliberately simple: a translucent tonal fill with a subtle 1px
// glassy border. No gradient rim, no sheen, no blur shader and no drop
// shadow. The compositor's layer blur does the frosting on floating panels;
// the translucent body keeps 13px monospace readable on low-end hardware.
//
//   elevation      0 = canvas, 1 = container, 2 = floating panel,
//                  3 = high-emphasis hero
//   tint           optional colour override; transparent = auto tonal frost
//   padding        inset for the content slot
Rectangle {
    id: root

    property int elevation: 2
    property color tint: "transparent"
    property int padding: 0

    default property alias content: inner.data

    readonly property color tonal: elevation <= 0 ? Theme.surfaceLowest
        : elevation === 1 ? Theme.surfaceLow
        : elevation === 2 ? Theme.surfaceContainer
        : elevation === 3 ? Theme.surfaceHigh
        : Theme.surfaceHighest
    readonly property color glassColor: tint.a > 0
        ? (Theme.glass ? Qt.alpha(tint, Theme.glassOpacity) : tint)
        : (Theme.glass
            ? Qt.alpha(Theme.mix(Theme.glassBase, tonal, elevation <= 1 ? 0.22 : (elevation === 2 ? 0.34 : 0.46)), Theme.glassOpacity)
            : tonal)

    radius: Theme.radius
    color: glassColor
    border.width: 1
    border.color: Theme.glassBorder
    antialiasing: true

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

    Item {
        id: inner
        anchors.fill: parent
        anchors.margins: root.padding
    }
}
