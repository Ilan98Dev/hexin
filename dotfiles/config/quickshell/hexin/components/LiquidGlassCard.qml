import QtQuick
import qs.config

// A lightweight "liquid glass" surface for floating / transient layers only
// (control centre, notification popups, launcher, draggable desktop widgets).
//
// It is deliberately fake glass: no blur, no shader, no drop shadow. A 1–2px
// diagonal specular rim plus a 1px top sheen sit behind a high-opacity tonal
// body, so 13px monospace text stays crisp on low-end hardware.
//
//   elevation      0 = canvas, 1 = container, 2 = floating panel,
//                  3 = high-emphasis hero (accent tint)
//   rimIntensity   0 = no rim, 1 = normal, >1 = brighter highlight
//   tint           optional colour override; transparent = auto tonal glass
//   padding        inset for the content slot
Rectangle {
    id: root

    property int elevation: 2
    property real rimIntensity: 1.0
    property bool sheen: true
    property color tint: "transparent"
    property int padding: 0

    default property alias content: inner.data

    readonly property int rimWidth: rimIntensity <= 0 ? 0 : Math.max(1, Math.min(2, Math.round(1.5 * rimIntensity)))
    readonly property color tonal: elevation <= 0 ? Theme.surfaceLowest
        : elevation === 1 ? Theme.surfaceLow
        : elevation === 2 ? Theme.surfaceContainer
        : elevation === 3 ? Theme.surfaceHigh
        : Theme.surfaceHighest
    // 82–90% opacity: sharp text, still reads as glass over a wallpaper.
    readonly property color glassColor: tint.a > 0
        ? Qt.alpha(tint, Theme.glassOpacity)
        : Qt.alpha(Theme.mix(tonal, Theme.accent, 0.05), Theme.glassOpacity)
    readonly property real rimAlpha: Math.max(0, Math.min(1.5, rimIntensity))

    color: "transparent"
    border.width: 0
    antialiasing: true

    // Diagonal specular rim. Two gradient fills sit behind the body: the
    // horizontal pass lights the top-left, the vertical pass lights the left
    // edge, and together they read as one diagonal highlight.
    Rectangle {
        id: rimH
        anchors.fill: parent
        radius: root.radius
        antialiasing: true
        visible: root.rimWidth > 0
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop {
                position: 0.0
                color: Qt.alpha(Theme.glassRim, 0.46 * root.rimAlpha)
            }
            GradientStop {
                position: 0.34
                color: Qt.alpha(Theme.glassRim, 0.16 * root.rimAlpha)
            }
            GradientStop {
                position: 0.62
                color: Qt.alpha(Theme.glassRim, 0.03 * root.rimAlpha)
            }
            GradientStop {
                position: 1.0
                color: Qt.alpha(Theme.glassRim, 0.20 * root.rimAlpha)
            }
        }
    }

    Rectangle {
        id: rimV
        anchors.fill: parent
        radius: root.radius
        antialiasing: true
        visible: root.rimWidth > 0
        opacity: 0.6
        gradient: Gradient {
            orientation: Gradient.Vertical
            GradientStop {
                position: 0.0
                color: Qt.alpha(Theme.glassRim, 0.34 * root.rimAlpha)
            }
            GradientStop {
                position: 0.30
                color: Qt.alpha(Theme.glassRim, 0.06 * root.rimAlpha)
            }
            GradientStop {
                position: 0.72
                color: Qt.alpha(Theme.glassRim, 0.02 * root.rimAlpha)
            }
            GradientStop {
                position: 1.0
                color: Qt.alpha(Theme.glassRim, 0.18 * root.rimAlpha)
            }
        }
    }

    // Glass body, inset so the gradient only shows as a hairline rim.
    Rectangle {
        id: body
        anchors.fill: parent
        anchors.margins: root.rimWidth
        radius: Math.max(0, root.radius - root.rimWidth)
        color: root.glassColor
        antialiasing: true

        Behavior on color {
            ColorAnimation {
                duration: Theme.animMicro
            }
        }
    }

    // 1px top inner sheen: the second half of the glass illusion.
    Rectangle {
        id: sheenLine
        visible: root.sheen && root.rimWidth > 0
        anchors {
            top: body.top
            left: body.left
            right: body.right
            topMargin: 1
            leftMargin: Math.max(8, Math.round(root.radius * 0.7))
            rightMargin: Math.max(8, Math.round(root.radius * 0.7))
        }
        height: 1
        radius: 0.5
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop {
                position: 0.0
                color: "transparent"
            }
            GradientStop {
                position: 0.30
                color: Qt.alpha(Theme.glassSheen, 0.30 * root.rimAlpha)
            }
            GradientStop {
                position: 0.58
                color: Qt.alpha(Theme.glassSheen, 0.18 * root.rimAlpha)
            }
            GradientStop {
                position: 1.0
                color: "transparent"
            }
        }
    }

    Item {
        id: inner
        anchors.fill: parent
        anchors.margins: root.padding
    }
}
