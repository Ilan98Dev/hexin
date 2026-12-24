import QtQuick
import QtQuick.Layouts
import qs.config
import qs.components

// The centered chat field. Enter sends, Shift+Enter inserts a newline.
Rectangle {
    id: root

    property alias text: editor.text
    property bool busy: false
    property bool canStop: true
    property string hint: ""
    property string modelLabel: ""
    property var attachments: []
    readonly property bool hasAttachments: attachments && attachments.length > 0

    signal send(string text)
    signal stop()
    signal attachRequested()
    signal pasteRequested()
    signal removeAttachment(int index)

    implicitWidth: 760
    // Enough room for attached thumbnails, the text, then the control row.
    // Without the control row in the maths the editor used to be squeezed to
    // a few pixels and the placeholder text was clipped by the top border.
    readonly property int controlRowHeight: 30
    readonly property int attachmentRowHeight: hasAttachments ? 62 : 0
    readonly property int verticalPadding: 9
    implicitHeight: Math.min(260, Math.max(72, editor.contentHeight + controlRowHeight + attachmentRowHeight + verticalPadding * 2 + 4))

    radius: Theme.radius + 4
    color: Theme.glassSurface
    border.width: 1
    border.color: editor.activeFocus ? Theme.accent : Theme.glassBorder

    Behavior on border.color {
        ColorAnimation {
            duration: Theme.animFast
        }
    }

    // Soft accent glow behind the field.
    Rectangle {
        anchors.fill: parent
        anchors.margins: -5
        radius: parent.radius + 5
        color: "transparent"
        border.width: 1
        border.color: Theme.accent
        opacity: editor.activeFocus ? 0.22 : (hover.hovered ? 0.08 : 0)
        z: -1

        Behavior on opacity {
            NumberAnimation {
                duration: Theme.anim
                easing.type: Easing.OutCubic
            }
        }
    }

    HoverHandler {
        id: hover
    }

    ColumnLayout {
        anchors {
            fill: parent
            leftMargin: 16
            rightMargin: 10
            topMargin: root.verticalPadding
            bottomMargin: root.verticalPadding
        }
        spacing: 4

        // Picked images wait here until the message is sent.
        Flow {
            visible: root.hasAttachments
            Layout.fillWidth: true
            Layout.preferredHeight: root.attachmentRowHeight
            spacing: 6

            Repeater {
                model: root.attachments || []

                delegate: Rectangle {
                    required property string modelData
                    required property int index

                    width: 54
                    height: 54
                    radius: 8
                    color: Theme.bgSolid
                    border.width: 1
                    border.color: Theme.glassBorder
                    clip: true

                    Image {
                        anchors.fill: parent
                        anchors.margins: 2
                        source: "file://" + modelData
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        cache: false
                        smooth: true
                    }

                    Rectangle {
                        anchors {
                            top: parent.top
                            right: parent.right
                            margins: 3
                        }
                        width: 18
                        height: 18
                        radius: 9
                        color: removeMa.containsMouse ? Theme.red : Qt.alpha("#000000", 0.62)

                        Glyph {
                            anchors.centerIn: parent
                            text: Icons.close
                            color: Theme.onAccent
                            font.pixelSize: 8
                        }
                        MouseArea {
                            id: removeMa
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.removeAttachment(index)
                        }
                    }
                }
            }
        }

        TextEdit {
            id: editor

            Layout.fillWidth: true
            Layout.fillHeight: true
            textFormat: TextEdit.PlainText
            wrapMode: TextEdit.Wrap
            selectByMouse: true
            clip: true
            color: Theme.text
            selectionColor: Theme.accentSoft
            selectedTextColor: Theme.text
            font.family: Theme.font
            font.pixelSize: Theme.fontSize + 1
            cursorVisible: activeFocus

            Text {
                anchors.fill: parent
                visible: editor.text.length === 0
                text: "Ask HexinAgent anything… (paste or use the clip for images)"
                color: Theme.subtext
                font.family: Theme.font
                font.pixelSize: Theme.fontSize + 1
                wrapMode: Text.Wrap
                opacity: 0.75
            }

            Keys.onPressed: event => {
                if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                    if (event.modifiers & Qt.ShiftModifier) {
                        // let the editor insert a newline
                        return;
                    }
                    event.accepted = true;
                    root.submit();
                    return;
                }
                // Ctrl+V / Shift+Insert may carry an image rather than text.
                // Ask ChatView to inspect the clipboard; when it only holds
                // text, ChatView calls pasteText() to insert it normally.
                if ((event.key === Qt.Key_V
                        && (event.modifiers & Qt.ControlModifier) !== 0
                        && (event.modifiers & Qt.AltModifier) === 0)
                        || (event.key === Qt.Key_Insert
                        && (event.modifiers & Qt.ShiftModifier) !== 0
                        && (event.modifiers & Qt.ControlModifier) === 0)) {
                    event.accepted = true;
                    root.pasteRequested();
                    return;
                }
                if (event.key === Qt.Key_Escape) {
                    event.accepted = true;
                    editor.focus = false;
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 8

            // Attach images button.
            Rectangle {
                width: 28
                height: 28
                radius: 8
                color: attachMa.containsMouse ? Theme.hover : "transparent"
                border.width: 1
                border.color: root.hasAttachments ? Theme.accent : Theme.glassBorder

                Glyph {
                    anchors.centerIn: parent
                    text: Icons.paperclip
                    color: root.hasAttachments ? Theme.accent : Theme.subtext
                    font.pixelSize: Theme.fontSmall + 1
                }

                MouseArea {
                    id: attachMa
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.attachRequested()
                }
            }

            Txt {
                text: root.hint.length
                    ? root.hint
                    : (root.hasAttachments && !root.text.trim().length
                        ? root.attachments.length + (root.attachments.length === 1 ? " image attached" : " images attached")
                        : (root.text.length ? root.text.split(/\s+/).filter(w => w.length).length + " words" : "Enter to send · Shift+Enter for a new line"))
                color: root.hint.length ? Theme.accent : Theme.subtext
                font.pixelSize: Theme.fontSmall - 1
                Layout.fillWidth: true
                elide: Text.ElideRight
            }

            Rectangle {
                visible: root.modelLabel.length > 0
                width: modelTxt.width + 16
                height: 20
                radius: 10
                color: Theme.accentSoft

                Txt {
                    id: modelTxt
                    anchors.centerIn: parent
                    text: root.modelLabel
                    color: Theme.accent
                    font.pixelSize: Theme.fontSmall - 1
                    elide: Text.ElideRight
                    width: Math.min(implicitWidth + 2, 200)
                }
            }

            // Send / stop button. While an approved command runs there is
            // nothing to stop (the daemon owns it), so show a spinner instead.
            Rectangle {
                width: 30
                height: 30
                radius: 15
                readonly property bool ready: root.text.trim().length > 0 || root.hasAttachments
                color: root.busy
                    ? (root.canStop ? Qt.alpha(Theme.red, 0.18) : Theme.accentSoft)
                    : (sendMa.containsMouse && ready ? Qt.lighter(Theme.accent, 1.12) : (ready ? Theme.accent : Theme.glassSurface))
                border.width: 1
                border.color: root.busy
                    ? (root.canStop ? Qt.alpha(Theme.red, 0.6) : Qt.alpha(Theme.accent, 0.5))
                    : (ready ? Theme.accent : Theme.glassBorder)

                Behavior on color {
                    ColorAnimation {
                        duration: Theme.animFast
                    }
                }

                // stop icon
                Rectangle {
                    visible: root.busy && root.canStop
                    anchors.centerIn: parent
                    width: 10
                    height: 10
                    radius: 2
                    color: Theme.red
                }

                // running a command: quiet spinner
                Glyph {
                    visible: root.busy && !root.canStop
                    anchors.centerIn: parent
                    text: Icons.refresh
                    color: Theme.accent
                    font.pixelSize: Theme.fontSmall + 1

                    RotationAnimator on rotation {
                        running: Theme.anim > 0 && root.busy && !root.canStop
                        loops: Animation.Infinite
                        from: 0
                        to: 360
                        duration: 1100
                    }
                }

                // arrow
                Text {
                    visible: !root.busy
                    anchors.centerIn: parent
                    text: "↑"
                    color: (root.text.trim().length > 0 || root.hasAttachments) ? Theme.onAccent : Theme.subtext
                    font.pixelSize: Theme.fontSize + 5
                    font.bold: true
                }

                MouseArea {
                    id: sendMa
                    anchors.fill: parent
                    enabled: !root.busy || root.canStop
                    hoverEnabled: true
                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: root.busy ? root.stop() : root.submit()
                }
            }
        }
    }

    function submit() {
        if (root.busy)
            return
        const value = root.text.trim()
        if (!value.length && !root.hasAttachments)
            return
        root.send(value)
        root.text = ""
        editor.text = ""
    }

    function focusEditor() {
        editor.forceActiveFocus();
    }

    // Called after an intercepted paste when the clipboard holds no image,
    // so text pastes exactly as it did before.
    function pasteText() {
        editor.paste();
    }
}
