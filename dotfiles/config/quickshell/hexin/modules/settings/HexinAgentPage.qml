import QtQuick
import QtQuick.Layouts
import qs.config
import qs.services
import qs.components

// Settings > HexinAgent.
//
// The universal switch and the per-feature policy live here, in the shell
// settings app — not inside the agent's own window. The daemon receives the
// same feature map with every request and removes or refuses the matching
// tools, so turning a feature off here is a real limit, not just hidden UI.
SettingsPage {
    id: root

    readonly property var ua: Config.hexinAgent
    readonly property bool agentOn: ua.enabled

    title: "HexinAgent"
    subtitle: "The built-in assistant: one master switch and the powers it is allowed to use."

    SectionLabel {
        text: "Agent"
    }

    SettingRow {
        title: "Enable HexinAgent"
        description: "Universal switch. When off, the agent will not answer, run tools or show its neon frame, and SUPER + T only reminds you that it is off. Everything below stays configured for when you turn it back on."

        Toggle {
            checked: root.ua.enabled
            onToggled: v => root.ua.enabled = v
        }
    }

    SettingRow {
        opacity: root.agentOn ? 1 : 0.55
        title: "Neon lights"
        description: "Animated neon frame around the screen edges while the agent window is open. Turn off if you prefer a calmer desktop."

        Toggle {
            checked: root.ua.neon
            onToggled: v => root.ua.neon = v
        }
    }

    SettingRow {
        title: "Model & API key"
        description: HexinAgent.modelReady
            ? (HexinAgent.provider ? HexinAgent.provider.name : "Provider") + " · " + (HexinAgent.settings.model || "no model")
            : "Not ready — open the agent settings to pick a provider, model and key."

        Rectangle {
            implicitWidth: modelLbl.implicitWidth + 24
            implicitHeight: 32
            radius: Theme.radiusSmall
            color: modelMa.containsMouse ? Theme.accent : Theme.surfaceHi

            Behavior on color {
                ColorAnimation {
                    duration: Theme.animFast
                }
            }

            Txt {
                id: modelLbl
                anchors.centerIn: parent
                text: "Open agent settings"
                color: modelMa.containsMouse ? Theme.onAccent : Theme.text
            }
            MouseArea {
                id: modelMa
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    Panels.settingsOpen = false;
                    HexinAgent.open();
                    HexinAgent.showSettings();
                }
            }
        }
    }

    SectionLabel {
        text: "Features"
    }

    Txt {
        Layout.fillWidth: true
        Layout.bottomMargin: 2
        text: root.agentOn
            ? "Each switch removes a tool from the agent. The model is told what is off, and the daemon refuses it even if the model asks anyway."
            : "HexinAgent is off. These switches keep their values and take effect when you turn the agent back on."
        color: Theme.subtext
        font.pixelSize: Theme.fontSmall + 1
        wrapMode: Text.Wrap
        opacity: 0.9
    }

    SettingRow {
        opacity: root.agentOn ? 1 : 0.55
        title: "Coding projects"
        description: "Create projects under ~/Projects/HexinAgent and build or test them with a project working directory."

        Toggle {
            checked: root.ua.projects
            onToggled: v => root.ua.projects = v
        }
    }

    SettingRow {
        opacity: root.agentOn ? 1 : 0.55
        title: "Run shell commands"
        description: "The run_command tool. Whether commands ask for approval first is set under Approval below."

        Toggle {
            checked: root.ua.commands
            onToggled: v => root.ua.commands = v
        }
    }

    SettingRow {
        opacity: root.agentOn ? 1 : 0.55
        title: "File changes"
        description: "Write and edit files. Read-only file access stays available either way."

        Toggle {
            checked: root.ua.files
            onToggled: v => root.ua.files = v
        }
    }

    SettingRow {
        opacity: root.agentOn ? 1 : 0.55
        title: "Package management"
        description: "Install, remove or upgrade packages with pacman, yay, paru and similar tools. Non-package commands are unaffected."

        Toggle {
            checked: root.ua.packages
            onToggled: v => root.ua.packages = v
        }
    }

    SettingRow {
        opacity: root.agentOn ? 1 : 0.55
        title: "Web access"
        description: "Fetch pages and search the web."

        Toggle {
            checked: root.ua.web
            onToggled: v => root.ua.web = v
        }
    }

    SettingRow {
        opacity: root.agentOn ? 1 : 0.55
        title: "Screen capture"
        description: "Take a screenshot when a visual check helps."

        Toggle {
            checked: root.ua.screenshots
            onToggled: v => root.ua.screenshots = v
        }
    }

    SettingRow {
        opacity: root.agentOn ? 1 : 0.55
        title: "Keyboard & mouse control"
        description: "See the screen, move the pointer, click, drag, scroll, type text and press key combinations with ydotool. By default it runs without asking; turn on approval below if you want to approve input first. Requires the ydotool service."

        Toggle {
            checked: root.ua.mouse
            onToggled: v => root.ua.mouse = v
        }
    }

    SectionLabel {
        text: "Approval"
    }

    Txt {
        Layout.fillWidth: true
        Layout.bottomMargin: 2
        text: root.agentOn
            ? "Choose which actions pause and show an approval card. Turn a switch off to let that kind of action run immediately; feature switches above still apply."
            : "HexinAgent is off. Approval choices keep their values and take effect when you turn the agent back on."
        color: Theme.subtext
        font.pixelSize: Theme.fontSmall + 1
        wrapMode: Text.Wrap
        opacity: 0.9
    }

    SettingRow {
        opacity: root.agentOn ? 1 : 0.55
        title: "Ask before running shell commands"
        description: "run_command waits for you to approve each command before it starts."

        Toggle {
            checked: root.ua.approveCommands
            onToggled: v => root.ua.approveCommands = v
        }
    }

    SettingRow {
        opacity: root.agentOn ? 1 : 0.55
        title: "Ask before changing files"
        description: "write_file and edit_file wait for approval. Reading files never asks."

        Toggle {
            checked: root.ua.approveFiles
            onToggled: v => root.ua.approveFiles = v
        }
    }

    SettingRow {
        opacity: root.agentOn ? 1 : 0.55
        title: "Ask before creating projects"
        description: "create_project waits for approval before making a folder under ~/Projects/HexinAgent."

        Toggle {
            checked: root.ua.approveProjects
            onToggled: v => root.ua.approveProjects = v
        }
    }

    SettingRow {
        opacity: root.agentOn ? 1 : 0.55
        title: "Ask before mouse clicks, dragging and keyboard input"
        description: "mouse_click, mouse_drag, keyboard_type and keyboard_key wait for approval. Off by default: keyboard and mouse control can run without approval. Moving and scrolling the pointer never asks."

        Toggle {
            checked: root.ua.approveInput
            onToggled: v => root.ua.approveInput = v
        }
    }

    SectionLabel {
        text: "System errors"
    }

    SettingRow {
        opacity: root.agentOn ? 1 : 0.55
        title: "Fix crashes and failed services with AI"
        description: "Watch for application crashes (coredumps) and failed systemd units. A notification appears with a Fix with AI button that opens the chat with the crash details already filled in. Nothing is run or changed without your approval."

        Toggle {
            checked: root.ua.systemErrors
            onToggled: v => root.ua.systemErrors = v
        }
    }

    SectionLabel {
        text: "Notes"
    }

    Txt {
        Layout.fillWidth: true
        Layout.bottomMargin: 8
        text: "Policy is enforced by the agent daemon. Read-only tools, pointer movement and scrolling always run immediately; the approval switches above decide the rest. Keyboard and mouse input is allowed without approval by default. API keys and chat history stay in the agent's own state folder and are never stored in the shell settings."
        color: Theme.subtext
        font.pixelSize: Theme.fontSmall + 1
        wrapMode: Text.Wrap
        opacity: 0.85
    }
}
