// =====================================================================
//  Hexin SDDM greeter
//
//  Same composition as the in-session lock screen: clock in the top-left,
//  live status in the top-right, account + password near the bottom centre,
//  session picker bottom-left and power menu bottom-right.
//
//  Install the folder as /usr/share/sddm/themes/hexin and point
//  /etc/sddm.conf.d/hexin-theme.conf at it.
// =====================================================================
import QtQuick 2.15
import QtQuick.Window 2.15
import SddmComponents 2.0

Rectangle {
    id: root

    width: Screen.width
    height: Screen.height
    color: root.base

    // Scale the whole composition from the greeter height, exactly like the
    // lock screen does, so 768p and 1080p panels look the same.
    readonly property real s: Math.max(0.8, Math.min(1.5, root.height / 768))

    // ── theme.conf ──────────────────────────────────────────────────
    // SDDM exposes every [General] key in theme.conf as `config.<key>`.
    // Settings > Lockscreen writes these through the hexin-sddm-theme
    // helper; the fallbacks keep the stock Hexin palette when a key is
    // missing (for example on an older installed theme).
    readonly property color accent: (typeof config !== "undefined" && config.accent) ? String(config.accent) : "#F97316"
    readonly property color base: (typeof config !== "undefined" && config.base) ? String(config.base) : "#121118"
    readonly property color textColor: (typeof config !== "undefined" && config.text) ? String(config.text) : "#ffffff"
    readonly property color secondary: (typeof config !== "undefined" && config.secondary) ? String(config.secondary) : "#7C3AED"
    readonly property color danger: (typeof config !== "undefined" && config.danger) ? String(config.danger) : "#ef4444"
    readonly property color warning: (typeof config !== "undefined" && config.warning) ? String(config.warning) : "#f9e2af"
    readonly property real dim: {
        const v = (typeof config !== "undefined" && config.dim !== undefined) ? Number(config.dim) : 0.10;
        return isNaN(v) ? 0.10 : Math.max(0, Math.min(0.7, v));
    }
    readonly property color onAccent: (0.299 * accent.r + 0.587 * accent.g + 0.114 * accent.b) > 0.55 ? "#11111b" : "#ffffff"
    // A light type colour needs a dark scrim (and vice versa), so a light
    // custom palette stays readable over the wallpaper.
    readonly property color scrim: (0.299 * textColor.r + 0.587 * textColor.g + 0.114 * textColor.b) > 0.55 ? "#000000" : "#ffffff"

    function alpha(c, a) {
        return Qt.rgba(c.r, c.g, c.b, a);
    }

    readonly property bool hasSddm: typeof sddm !== "undefined"
    readonly property bool authenticating: root.hasSddm && sddm.authenticating === true
    readonly property bool capsLock: typeof keyboard !== "undefined" && keyboard.capsLock === true
    readonly property string hostName: (root.hasSddm && sddm.hostName) ? sddm.hostName : "hexin"

    // Font Awesome 4.7 glyphs, present in the Nerd Font family Hexin uses.
    readonly property string glyphLock: "\uf023"
    readonly property string glyphEye: "\uf06e"
    readonly property string glyphEyeSlash: "\uf070"
    readonly property string glyphDesktop: "\uf108"
    readonly property string glyphMoon: "\uf186"
    readonly property string glyphRefresh: "\uf021"
    readonly property string glyphPower: "\uf011"

    property int sessionIndex: (typeof sessionModel !== "undefined" && sessionModel.lastIndex >= 0) ? sessionModel.lastIndex : 0
    property int userIndex: {
        if (typeof userModel === "undefined" || userModel.rowCount() === 0)
            return 0;
        if (userModel.lastIndex !== undefined && userModel.lastIndex >= 0)
            return userModel.lastIndex;
        return 0;
    }

    property bool userMenuOpen: false
    property bool sessionMenuOpen: false
    property bool powerMenuOpen: false
    property bool revealPassword: false
    property string message: ""
    property real shakeX: 0
    property real ui: 0

    readonly property int userCount: userHelper.count

    readonly property string loginName: {
        if (userHelper.currentItem && userHelper.currentItem.login.length > 0)
            return userHelper.currentItem.login;
        return (typeof userModel !== "undefined" && userModel.lastUser) ? userModel.lastUser : "";
    }

    readonly property string realName: {
        if (userHelper.currentItem && userHelper.currentItem.real.length > 0)
            return userHelper.currentItem.real;
        if (userHelper.currentItem && userHelper.currentItem.login.length > 0)
            return userHelper.currentItem.login;
        return root.loginName;
    }

    readonly property string initials: {
        const parts = String(root.realName || root.loginName || "?").split(/\s+/).filter(p => p.length > 0);
        if (parts.length === 0)
            return "?";
        if (parts.length === 1)
            return parts[0].charAt(0).toUpperCase();
        return (parts[0].charAt(0) + parts[1].charAt(0)).toUpperCase();
    }

    readonly property string sessionName: {
        if (sessionHelper.currentItem && sessionHelper.currentItem.label.length > 0)
            return sessionHelper.currentItem.label;
        return "Session";
    }

    function closeMenus() {
        root.userMenuOpen = false;
        root.sessionMenuOpen = false;
        root.powerMenuOpen = false;
    }

    function doLogin() {
        if (!root.hasSddm || root.authenticating)
            return;
        if (passwordField.text.length === 0)
            return;
        root.message = "";
        sddm.login(root.loginName, passwordField.text, root.sessionIndex);
    }

    Component.onCompleted: {
        uiAnim.start();
        focusTimer.start();
    }

    Timer {
        id: focusTimer
        interval: 350
        running: false
        onTriggered: passwordField.forceActiveFocus()
    }

    // UserModel may not be populated when the theme is created. Once it is,
    // select the last logged-in user instead of whatever happens to be first.
    Timer {
        interval: 250
        running: true
        repeat: false
        onTriggered: {
            if (typeof userModel === "undefined")
                return;
            if (userModel.lastIndex !== undefined && userModel.lastIndex >= 0) {
                root.userIndex = userModel.lastIndex;
                return;
            }
            const last = userModel.lastUser || "";
            if (!last.length)
                return;
            for (let i = 0; i < userHelper.count; ++i) {
                const item = userHelper.itemAtIndex(i);
                if (item && item.login === last) {
                    root.userIndex = i;
                    return;
                }
            }
        }
    }

    // ── background ──────────────────────────────────────────────────
    Image {
        anchors.fill: parent
        source: Qt.resolvedUrl((typeof config !== "undefined" && config.background) ? String(config.background) : "background.jpg")
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        cache: true
        smooth: true
        mipmap: true
    }

    Rectangle {
        anchors.fill: parent
        color: root.scrim
        opacity: root.dim
    }

    Rectangle {
        anchors.fill: parent
        gradient: Gradient {
            GradientStop {
                position: 0.0
                color: root.alpha(root.scrim, 0.42)
            }
            GradientStop {
                position: 0.30
                color: root.alpha(root.scrim, 0.0)
            }
            GradientStop {
                position: 0.62
                color: root.alpha(root.scrim, 0.0)
            }
            GradientStop {
                position: 1.0
                color: root.alpha(root.scrim, 0.55)
            }
        }
    }

    // ── hidden model helpers ────────────────────────────────────────
    // Delegate properties are the portable way to read SDDM's models without
    // depending on Qt role numbers.
    ListView {
        id: userHelper
        model: typeof userModel !== "undefined" ? userModel : null
        currentIndex: root.userIndex
        opacity: 0
        width: 100
        height: 100
        z: -100
        interactive: false

        delegate: Item {
            property string login: model.name || ""
            property string real: model.realName || ""
        }
    }

    ListView {
        id: sessionHelper
        model: typeof sessionModel !== "undefined" ? sessionModel : null
        currentIndex: root.sessionIndex
        opacity: 0
        width: 100
        height: 100
        z: -100
        interactive: false

        delegate: Item {
            property string label: model.name || ""
        }
    }

    // ── clock (top-left) ────────────────────────────────────────────
    Column {
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.leftMargin: Math.round(root.width * 0.035)
        anchors.topMargin: Math.round(root.height * 0.05)
        spacing: Math.round(2 * root.s)
        opacity: root.ui

        Text {
            id: dateText
            text: Qt.formatDateTime(new Date(), "dddd, MMMM d")
            color: root.textColor
            font.family: "JetBrainsMono Nerd Font"
            font.pixelSize: Math.round(19 * root.s)
            font.weight: Font.DemiBold
            opacity: 0.92
        }

        Text {
            id: timeText
            text: Qt.formatDateTime(new Date(), "HH:mm")
            color: root.textColor
            font.family: "JetBrainsMono Nerd Font"
            font.pixelSize: Math.round(96 * root.s)
            font.weight: Font.Light
            font.letterSpacing: -2 * root.s
        }
    }

    Timer {
        interval: 1000
        running: true
        repeat: true
        onTriggered: {
            dateText.text = Qt.formatDateTime(new Date(), "dddd, MMMM d");
            timeText.text = Qt.formatDateTime(new Date(), "HH:mm");
        }
    }

    // ── status (top-right) ──────────────────────────────────────────
    Rectangle {
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.rightMargin: Math.round(root.width * 0.025)
        anchors.topMargin: Math.round(root.height * 0.045)
        width: statusRow.implicitWidth + Math.round(30 * root.s)
        height: Math.round(36 * root.s)
        radius: height / 2
        color: root.alpha(root.base, 0.5)
        opacity: root.ui

        Row {
            id: statusRow
            anchors.centerIn: parent
            spacing: Math.round(8 * root.s)

            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: root.glyphLock
                color: root.capsLock ? root.warning : root.textColor
                opacity: 0.9
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: Math.round(12 * root.s)
            }

            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: root.capsLock ? "Caps Lock" : root.hostName
                color: root.capsLock ? root.warning : root.textColor
                opacity: 0.9
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: Math.round(12 * root.s)
                font.weight: Font.Medium
                width: Math.min(implicitWidth, Math.round(200 * root.s))
                elide: Text.ElideRight
            }
        }
    }

    // ── account + password (bottom centre) ──────────────────────────
    Column {
        id: loginBlock

        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Math.round(root.height * 0.055)
        spacing: Math.round(10 * root.s)
        opacity: root.ui

        transform: Translate {
            x: root.shakeX
        }

        Item {
            id: avatar

            anchors.horizontalCenter: parent.horizontalCenter
            width: Math.round(54 * root.s)
            height: width
            scale: avatarHover.containsMouse ? 1.04 : 1.0

            Behavior on scale {
                NumberAnimation {
                    duration: 150
                    easing.type: Easing.OutCubic
                }
            }

            Rectangle {
                anchors.fill: parent
                radius: width / 2
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop {
                        position: 0.0
                        color: root.accent
                    }
                    GradientStop {
                        position: 1.0
                        color: root.secondary
                    }
                }

                Rectangle {
                    anchors.centerIn: parent
                    width: parent.width + Math.round(12 * root.s)
                    height: width
                    radius: width / 2
                    z: -1
                    color: root.alpha(root.accent, 0.16)
                }
            }

            Rectangle {
                anchors.centerIn: parent
                width: parent.width - Math.round(4 * root.s)
                height: width
                radius: width / 2
                color: root.base

                Text {
                    anchors.centerIn: parent
                    text: root.initials
                    color: root.textColor
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: Math.round(20 * root.s)
                    font.bold: true
                }
            }

            MouseArea {
                id: avatarHover
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: root.userCount > 1 ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: {
                    if (root.userCount > 1) {
                        const wasOpen = root.userMenuOpen;
                        root.closeMenus();
                        root.userMenuOpen = !wasOpen;
                    }
                }
            }
        }

        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            text: root.realName.length > 0 ? root.realName : root.loginName
            color: root.textColor
            font.family: "JetBrainsMono Nerd Font"
            font.pixelSize: Math.round(15 * root.s)
            font.weight: Font.Medium
            opacity: 0.95
        }

        Rectangle {
            id: field

            anchors.horizontalCenter: parent.horizontalCenter
            width: Math.round(345 * root.s)
            height: Math.round(44 * root.s)
            radius: height / 2
            color: root.alpha(root.base, 0.55)
            border.width: 1
            border.color: root.message.length > 0 ? root.alpha(root.danger, 0.8) : passwordField.activeFocus ? root.alpha(root.textColor, 0.62) : root.alpha(root.textColor, 0.24)

            Behavior on border.color {
                ColorAnimation {
                    duration: 150
                }
            }

            TextInput {
                id: passwordField

                anchors.left: parent.left
                anchors.leftMargin: Math.round(18 * root.s)
                anchors.right: revealButton.left
                anchors.rightMargin: Math.round(6 * root.s)
                anchors.verticalCenter: parent.verticalCenter
                echoMode: root.revealPassword ? TextInput.Normal : TextInput.Password
                passwordCharacter: "\u2022"
                color: root.textColor
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: Math.round(14 * root.s)
                selectionColor: root.accent
                selectedTextColor: root.onAccent
                passwordMaskDelay: 0
                clip: true
                focus: true
                enabled: !root.authenticating

                onAccepted: root.doLogin()
                onTextEdited: root.message = ""

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    visible: passwordField.text.length === 0
                    text: "Password"
                    color: root.textColor
                    opacity: 0.55
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: Math.round(14 * root.s)
                }
            }

            Text {
                id: revealButton

                anchors.right: parent.right
                anchors.rightMargin: Math.round(16 * root.s)
                anchors.verticalCenter: parent.verticalCenter
                text: root.revealPassword ? root.glyphEyeSlash : root.glyphEye
                color: root.textColor
                opacity: revealHover.containsMouse ? 0.95 : 0.55
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: Math.round(13 * root.s)

                MouseArea {
                    id: revealHover
                    anchors.fill: parent
                    anchors.margins: -8
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        root.revealPassword = !root.revealPassword;
                        passwordField.forceActiveFocus();
                    }
                }
            }
        }

        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            height: Math.round(17 * root.s)
            text: root.authenticating ? "Signing in\u2026" : root.message
            color: root.authenticating ? root.textColor : root.danger
            opacity: (root.authenticating || root.message.length > 0) ? 0.9 : 0
            font.family: "JetBrainsMono Nerd Font"
            font.pixelSize: Math.round(11 * root.s)
        }
    }

    // ── user picker (above the avatar) ──────────────────────────────
    Rectangle {
        id: userMenu

        anchors.horizontalCenter: loginBlock.horizontalCenter
        y: loginBlock.y + avatar.y - height - Math.round(10 * root.s)
        width: Math.round(230 * root.s)
        height: userMenuColumn.implicitHeight + Math.round(12 * root.s)
        radius: Math.round(12 * root.s)
        color: root.alpha(root.base, 0.96)
        border.width: 1
        border.color: root.alpha(root.textColor, 0.12)
        visible: root.userMenuOpen && root.userCount > 1
        z: 90

        Column {
            id: userMenuColumn
            anchors.fill: parent
            anchors.margins: Math.round(6 * root.s)
            spacing: Math.round(2 * root.s)

            Repeater {
                model: typeof userModel !== "undefined" ? userModel : null

                delegate: Rectangle {
                    width: userMenuColumn.width
                    height: Math.round(36 * root.s)
                    radius: Math.round(8 * root.s)
                    color: index === root.userIndex ? root.alpha(root.accent, 0.16) : (userHover.containsMouse ? root.alpha(root.textColor, 0.07) : "transparent")

                    Rectangle {
                        anchors.left: parent.left
                        anchors.leftMargin: Math.round(4 * root.s)
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.round(3 * root.s)
                        height: parent.height - Math.round(14 * root.s)
                        radius: width / 2
                        color: root.accent
                        visible: index === root.userIndex
                    }

                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: Math.round(12 * root.s)
                        anchors.verticalCenter: parent.verticalCenter
                        text: (model.realName && model.realName.length > 0) ? model.realName : (model.name || "")
                        color: root.textColor
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: Math.round(12 * root.s)
                    }

                    Text {
                        anchors.right: parent.right
                        anchors.rightMargin: Math.round(12 * root.s)
                        anchors.verticalCenter: parent.verticalCenter
                        text: model.name || ""
                        visible: model.realName !== undefined && model.realName.length > 0 && model.realName !== model.name
                        color: root.textColor
                        opacity: 0.45
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: Math.round(10 * root.s)
                    }

                    MouseArea {
                        id: userHover
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            root.userIndex = index;
                            root.userMenuOpen = false;
                            passwordField.forceActiveFocus();
                        }
                    }
                }
            }
        }
    }

    // ── session picker (bottom-left) ────────────────────────────────
    Item {
        id: sessionCorner

        anchors.left: parent.left
        anchors.bottom: parent.bottom
        anchors.leftMargin: Math.round(root.width * 0.03)
        anchors.bottomMargin: Math.round(root.height * 0.045)
        width: Math.round(42 * root.s)
        height: width
        opacity: root.ui
        z: 90

        Rectangle {
            id: sessionButton

            anchors.fill: parent
            radius: width / 2
            color: sessionHover.containsMouse || root.sessionMenuOpen ? root.alpha(root.textColor, 0.26) : root.alpha(root.base, 0.5)
            border.width: 1
            border.color: root.alpha(root.textColor, 0.14)

            Behavior on color {
                ColorAnimation {
                    duration: 150
                }
            }

            Text {
                anchors.centerIn: parent
                text: root.glyphDesktop
                color: root.textColor
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: Math.round(15 * root.s)
            }

            MouseArea {
                id: sessionHover
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    const wasOpen = root.sessionMenuOpen;
                    root.closeMenus();
                    root.sessionMenuOpen = !wasOpen;
                }
            }
        }

        Rectangle {
            id: sessionMenu

            anchors.left: sessionButton.left
            anchors.bottom: sessionButton.top
            anchors.bottomMargin: Math.round(10 * root.s)
            width: Math.round(220 * root.s)
            height: sessionMenuColumn.implicitHeight + Math.round(12 * root.s)
            radius: Math.round(12 * root.s)
            color: root.alpha(root.base, 0.96)
            border.width: 1
            border.color: root.alpha(root.textColor, 0.12)
            visible: root.sessionMenuOpen

            Column {
                id: sessionMenuColumn
                anchors.fill: parent
                anchors.margins: Math.round(6 * root.s)
                spacing: Math.round(2 * root.s)

                Repeater {
                    model: typeof sessionModel !== "undefined" ? sessionModel : null

                    delegate: Rectangle {
                        width: sessionMenuColumn.width
                        height: Math.round(36 * root.s)
                        radius: Math.round(8 * root.s)
                        color: index === root.sessionIndex ? root.alpha(root.accent, 0.16) : (sessionRowHover.containsMouse ? root.alpha(root.textColor, 0.07) : "transparent")

                        Rectangle {
                            anchors.left: parent.left
                            anchors.leftMargin: Math.round(4 * root.s)
                            anchors.verticalCenter: parent.verticalCenter
                            width: Math.round(3 * root.s)
                            height: parent.height - Math.round(14 * root.s)
                            radius: width / 2
                            color: root.accent
                            visible: index === root.sessionIndex
                        }

                        Text {
                            anchors.left: parent.left
                            anchors.leftMargin: Math.round(12 * root.s)
                            anchors.right: parent.right
                            anchors.rightMargin: Math.round(12 * root.s)
                            anchors.verticalCenter: parent.verticalCenter
                            text: model.name || ""
                            color: root.textColor
                            font.family: "JetBrainsMono Nerd Font"
                            font.pixelSize: Math.round(12 * root.s)
                            elide: Text.ElideRight
                        }

                        MouseArea {
                            id: sessionRowHover
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                root.sessionIndex = index;
                                root.sessionMenuOpen = false;
                                passwordField.forceActiveFocus();
                            }
                        }
                    }
                }
            }
        }
    }

    // ── power (bottom-right) ────────────────────────────────────────
    Item {
        id: powerCorner

        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.rightMargin: Math.round(root.width * 0.03)
        anchors.bottomMargin: Math.round(root.height * 0.045)
        width: Math.round(42 * root.s)
        height: width
        opacity: root.ui
        z: 90

        Rectangle {
            id: powerButton

            anchors.fill: parent
            radius: width / 2
            color: powerHover.containsMouse || root.powerMenuOpen ? root.alpha(root.textColor, 0.26) : root.alpha(root.base, 0.5)
            border.width: 1
            border.color: root.alpha(root.textColor, 0.14)

            Behavior on color {
                ColorAnimation {
                    duration: 150
                }
            }

            Text {
                anchors.centerIn: parent
                text: root.glyphPower
                color: root.textColor
                font.family: "JetBrainsMono Nerd Font"
                font.pixelSize: Math.round(15 * root.s)
            }

            MouseArea {
                id: powerHover
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    const wasOpen = root.powerMenuOpen;
                    root.closeMenus();
                    root.powerMenuOpen = !wasOpen;
                }
            }
        }

        Rectangle {
            id: powerMenu

            anchors.right: powerButton.right
            anchors.bottom: powerButton.top
            anchors.bottomMargin: Math.round(10 * root.s)
            width: Math.round(170 * root.s)
            height: powerMenuColumn.implicitHeight + Math.round(12 * root.s)
            radius: Math.round(12 * root.s)
            color: root.alpha(root.base, 0.96)
            border.width: 1
            border.color: root.alpha(root.textColor, 0.12)
            visible: root.powerMenuOpen

            Column {
                id: powerMenuColumn
                anchors.fill: parent
                anchors.margins: Math.round(6 * root.s)
                spacing: Math.round(2 * root.s)

                Rectangle {
                    width: parent.width
                    height: Math.round(36 * root.s)
                    radius: Math.round(8 * root.s)
                    color: suspendHover.containsMouse ? root.alpha(root.textColor, 0.10) : "transparent"

                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: Math.round(12 * root.s)
                        anchors.verticalCenter: parent.verticalCenter
                        text: root.glyphMoon
                        color: root.textColor
                        opacity: 0.8
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: Math.round(12 * root.s)
                    }

                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: Math.round(36 * root.s)
                        anchors.verticalCenter: parent.verticalCenter
                        text: "Suspend"
                        color: root.textColor
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: Math.round(12 * root.s)
                    }

                    MouseArea {
                        id: suspendHover
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            root.powerMenuOpen = false;
                            if (root.hasSddm)
                                sddm.suspend();
                        }
                    }
                }

                Rectangle {
                    width: parent.width
                    height: Math.round(36 * root.s)
                    radius: Math.round(8 * root.s)
                    color: restartHover.containsMouse ? root.alpha(root.textColor, 0.10) : "transparent"

                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: Math.round(12 * root.s)
                        anchors.verticalCenter: parent.verticalCenter
                        text: root.glyphRefresh
                        color: root.textColor
                        opacity: 0.8
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: Math.round(12 * root.s)
                    }

                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: Math.round(36 * root.s)
                        anchors.verticalCenter: parent.verticalCenter
                        text: "Restart"
                        color: root.textColor
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: Math.round(12 * root.s)
                    }

                    MouseArea {
                        id: restartHover
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            root.powerMenuOpen = false;
                            if (root.hasSddm)
                                sddm.reboot();
                        }
                    }
                }

                Rectangle {
                    width: parent.width
                    height: Math.round(36 * root.s)
                    radius: Math.round(8 * root.s)
                    color: shutdownHover.containsMouse ? root.alpha(root.textColor, 0.10) : "transparent"

                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: Math.round(12 * root.s)
                        anchors.verticalCenter: parent.verticalCenter
                        text: root.glyphPower
                        color: root.danger
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: Math.round(12 * root.s)
                    }

                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: Math.round(36 * root.s)
                        anchors.verticalCenter: parent.verticalCenter
                        text: "Shut down"
                        color: root.danger
                        font.family: "JetBrainsMono Nerd Font"
                        font.pixelSize: Math.round(12 * root.s)
                    }

                    MouseArea {
                        id: shutdownHover
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            root.powerMenuOpen = false;
                            if (root.hasSddm)
                                sddm.powerOff();
                        }
                    }
                }
            }
        }
    }

    // Dismiss any open menu by clicking elsewhere.
    MouseArea {
        anchors.fill: parent
        visible: root.userMenuOpen || root.sessionMenuOpen || root.powerMenuOpen
        z: 80
        onClicked: root.closeMenus()
    }

    // ── feedback ────────────────────────────────────────────────────
    Connections {
        target: root.hasSddm ? sddm : null

        function onLoginFailed() {
            root.message = "Incorrect password";
            passwordField.text = "";
            shakeAnim.restart();
            passwordField.forceActiveFocus();
        }

        function onLoginSucceeded() {
            root.message = "";
        }
    }

    SequentialAnimation {
        id: shakeAnim

        NumberAnimation {
            target: root
            property: "shakeX"
            to: -9
            duration: 45
        }
        NumberAnimation {
            target: root
            property: "shakeX"
            to: 8
            duration: 55
        }
        NumberAnimation {
            target: root
            property: "shakeX"
            to: -5
            duration: 55
        }
        NumberAnimation {
            target: root
            property: "shakeX"
            to: 4
            duration: 55
        }
        NumberAnimation {
            target: root
            property: "shakeX"
            to: 0
            duration: 55
            easing.type: Easing.OutCubic
        }
    }

    NumberAnimation {
        id: uiAnim
        target: root
        property: "ui"
        from: 0
        to: 1
        duration: 520
        easing.type: Easing.OutCubic
    }
}
