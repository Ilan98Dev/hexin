import QtQuick
import QtQuick.Layouts
import qs.config
import qs.services
import qs.components

SettingsPage {
    id: page

    title: "Niri"
    subtitle: "Tune the compositor from here. Changes apply live and are saved to the file config.kdl includes."

    SettingRow {
        title: "Manage from hexin"
        description: "When on, the controls below save to " + Niri.confPath + " and reload Niri."

        Toggle {
            checked: Config.niri.manage
            onToggled: v => Config.niri.manage = v
        }
    }

    SectionLabel {
        text: "Layout"
    }

    SettingRow {
        title: "Gaps"
        description: "Niri uses one gap setting between columns, windows and screen edges."

        ValueSlider {
            from: 0
            to: 60
            step: 1
            suffix: " px"
            value: Config.niri.gaps
            onMoved: v => {
                Config.niri.gaps = Math.round(v);
                Niri.applySettings();
            }
        }
    }
    SettingRow {
        title: "Focus ring width"

        ValueSlider {
            from: 0
            to: 10
            step: 1
            suffix: " px"
            value: Config.niri.border_size
            onMoved: v => {
                Config.niri.border_size = Math.round(v);
                Niri.applySettings();
            }
        }
    }
    SettingRow {
        title: "Corner rounding"

        ValueSlider {
            from: 0
            to: 24
            step: 1
            suffix: " px"
            value: Config.niri.rounding
            onMoved: v => {
                Config.niri.rounding = Math.round(v);
                Niri.applySettings();
            }
        }
    }
    SettingRow {
        title: "Center focused column"

        Segmented {
            options: [
                {
                    label: "Never",
                    value: "never"
                },
                {
                    label: "Always",
                    value: "always"
                },
                {
                    label: "Overflow",
                    value: "on-overflow"
                }
            ]
            current: Config.niri.centerFocusedColumn
            onSelected: v => {
                Config.niri.centerFocusedColumn = v;
                Niri.applySettings();
            }
        }
    }
    SettingRow {
        title: "Default column width"

        Segmented {
            options: [
                {
                    label: "⅓",
                    value: "0.33"
                },
                {
                    label: "½",
                    value: "0.50"
                },
                {
                    label: "⅔",
                    value: "0.67"
                },
                {
                    label: "Full",
                    value: "1.00"
                }
            ]
            current: Number(Config.niri.defaultColumnWidth || 0.5).toFixed(2)
            onSelected: v => {
                Config.niri.defaultColumnWidth = parseFloat(v);
                Niri.applySettings();
            }
        }
    }

    SectionLabel {
        text: "Effects"
    }

    SettingRow {
        title: "Animations"

        Toggle {
            checked: Config.niri.animations
            onToggled: v => {
                Config.niri.animations = v;
                Niri.applySettings();
            }
        }
    }
    SettingRow {
        title: "Active opacity"

        ValueSlider {
            from: 0.5
            to: 1.0
            step: 0.05
            suffix: ""
            value: Config.niri.activeOpacity
            onMoved: v => {
                Config.niri.activeOpacity = Math.round(v * 100) / 100;
                Niri.applySettings();
            }
        }
    }
    SettingRow {
        title: "Inactive opacity"

        ValueSlider {
            from: 0.5
            to: 1.0
            step: 0.05
            suffix: ""
            value: Config.niri.inactiveOpacity
            onMoved: v => {
                Config.niri.inactiveOpacity = Math.round(v * 100) / 100;
                Niri.applySettings();
            }
        }
    }
    SettingRow {
        title: "Panel blur"
        description: "Blurs only Quickshell panels (qs-panels) behind launcher, spotlight, clipboard, keybinds and calendar."

        Toggle {
            checked: Config.niri.blur
            onToggled: v => {
                Config.niri.blur = v;
                Niri.applySettings();
            }
        }
    }
    SettingRow {
        title: "Blur offset"

        ValueSlider {
            from: 1
            to: 10
            step: 0.5
            suffix: " px"
            value: Config.niri.blurOffset
            onMoved: v => {
                Config.niri.blurOffset = Math.round(v * 2) / 2;
                Niri.applySettings();
            }
        }
    }
    SettingRow {
        title: "Blur passes"

        ValueSlider {
            from: 1
            to: 4
            step: 1
            value: Config.niri.blurPasses
            onMoved: v => {
                Config.niri.blurPasses = Math.round(v);
                Niri.applySettings();
            }
        }
    }
    SettingRow {
        title: "Shadows"

        Toggle {
            checked: Config.niri.shadow
            onToggled: v => {
                Config.niri.shadow = v;
                Niri.applySettings();
            }
        }
    }
    SettingRow {
        title: "Shadow range"

        ValueSlider {
            from: 1
            to: 40
            step: 1
            suffix: " px"
            value: Config.niri.shadowRange
            onMoved: v => {
                Config.niri.shadowRange = Math.round(v);
                Niri.applySettings();
            }
        }
    }
    SettingRow {
        title: "Accent-coloured focus ring"
        description: "Colour the active focus ring with the current theme accent."

        Toggle {
            checked: Config.niri.accentBorders
            onToggled: v => {
                Config.niri.accentBorders = v;
                Niri.applySettings();
            }
        }
    }

    SectionLabel {
        text: "Status"
    }

    Card {
        Layout.fillWidth: true
        spacing: 8

        RowLayout {
            Layout.fillWidth: true
            spacing: 10

            Rectangle {
                width: 8
                height: 8
                radius: 4
                color: Niri.active ? Theme.green : Theme.red
            }
            Txt {
                Layout.fillWidth: true
                text: Niri.active ? "Connected to a running Niri session." : "Not running under Niri — changes can't be applied live."
                color: Theme.subtext
                wrapMode: Text.Wrap
            }
            Rectangle {
                implicitWidth: reloadLbl.implicitWidth + 24
                implicitHeight: 30
                radius: Theme.radiusSmall
                color: reloadMa.containsMouse ? Theme.hover : Theme.surfaceHi
                opacity: Niri.active ? 1 : 0.4

                Txt {
                    id: reloadLbl
                    anchors.centerIn: parent
                    text: "Reload config"
                }
                MouseArea {
                    id: reloadMa
                    anchors.fill: parent
                    enabled: Niri.active
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: Niri.writeSettingsNow()
                }
            }
        }
    }

    Card {
        Layout.fillWidth: true
        spacing: 4

        Txt {
            text: "Where these are saved"
            font.bold: true
        }
        Txt {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            color: Theme.subtext
            text: "config.kdl includes this one file, so the values survive a reload and your next login:"
        }
        Txt {
            Layout.fillWidth: true
            wrapMode: Text.WrapAnywhere
            color: Theme.accent
            font.family: "monospace"
            font.pixelSize: Theme.fontSmall + 1
            text: Niri.confPath
        }
    }
}
