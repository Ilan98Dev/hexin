import QtQuick
import qs.config

// A lightweight frosted surface for floating / transient layers only
// (control centre, notification popups, launcher, draggable desktop widgets).
//
// It is deliberately simple: a translucent tonal fill, no gradient rim, no
// sheen, no blur shader and no drop shadow. The compositor's layer blur does
// the frosting; the translucent body just lets it show through while keeping
// 13px monospace text readable on low-end hardware.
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
        ? Qt.alpha(tint, Theme.glassOpacity)
        : Qt.alpha(Theme.mix(tonal, Theme.accent, 0.04), Theme.glassOpacity)

    color: glassColor
    border.width: 0
    antialiasing: true

    Behavior on color {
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
