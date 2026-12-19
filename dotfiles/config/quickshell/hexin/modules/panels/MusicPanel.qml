import QtQuick
import QtQuick.Layouts
import qs.config
import qs.services
import qs.components

// Now-playing panel opened from the bar's media pill. The left section holds
// the cover, track identity and transport controls; the right section shows
// lyrics from LRCLIB, highlighting and scrolling along with synced tracks.
Rectangle {
    id: root

    property int maxHeight: 800
    property bool autoScrollPaused: false
    property bool autoScrolling: false

    readonly property var p: Media.player
    readonly property int coverSize: Math.max(120, Math.min(186, root.height - 250))
    readonly property int activeLine: {
        if (Lyrics.status !== "synced" || !Lyrics.lines || Lyrics.lines.length === 0)
            return -1;
        const pos = root.p ? root.p.position : 0;
        for (let i = Lyrics.lines.length - 1; i >= 0; i--) {
            if (pos + 0.15 >= Lyrics.lines[i].t)
                return i;
        }
        return -1;
    }

    function scrollToActive(animate) {
        if (Lyrics.status !== "synced" || root.activeLine < 0)
            return;
        const item = lineRepeater.itemAt(root.activeLine);
        if (!item)
            return;
        const viewH = lyricFlick.height;
        if (viewH <= 0)
            return;
        const itemY = lyricCol.y + item.y;
        const maxY = Math.max(0, lyricFlick.contentHeight - viewH);
        const target = Math.max(0, Math.min(maxY, itemY - (viewH - item.height) / 2));
        if (Math.abs(target - lyricFlick.contentY) < 1)
            return;
        root.autoScrolling = true;
        autoScrollGuard.restart();
        if (!animate || Theme.anim === 0) {
            lyricFlick.contentY = target;
            return;
        }
        scrollAnim.stop();
        scrollAnim.from = lyricFlick.contentY;
        scrollAnim.to = target;
        scrollAnim.restart();
    }

    function pauseAutoScroll() {
        root.autoScrolling = false;
        if (scrollAnim.running)
            scrollAnim.stop();
        root.autoScrollPaused = true;
        resumeScrollTimer.restart();
    }

    implicitWidth: 640
    implicitHeight: Math.min(maxHeight, 436)
    radius: Theme.radius
    color: Theme.bg
    border.width: 1
    border.color: Theme.border
    clip: true

    Behavior on color {
        ColorAnimation {
            duration: Theme.anim
        }
    }
    Behavior on border.color {
        ColorAnimation {
            duration: Theme.anim
        }
    }

    onActiveLineChanged: {
        if (Lyrics.status === "synced" && root.activeLine >= 0 && !root.autoScrollPaused)
            root.scrollToActive(true);
    }

    onVisibleChanged: {
        if (visible && root.p)
            root.p.positionChanged();
    }

    // MPRIS doesn't push position updates; poll while the panel is visible and
    // playing so the progress bar and lyric line stay in step.
    Timer {
        id: positionTimer
        interval: 250
        repeat: true
        running: root.visible && root.p !== null && root.p.isPlaying
        onTriggered: if (root.p)
            root.p.positionChanged()
    }

    Timer {
        id: autoScrollGuard
        interval: 60
        repeat: false
        onTriggered: root.autoScrolling = false
    }

    Timer {
        id: resumeScrollTimer
        interval: 5000
        repeat: false
        onTriggered: {
            if (lyricFlick.dragging) {
                resumeScrollTimer.restart();
                return;
            }
            root.autoScrollPaused = false;
            root.scrollToActive(true);
        }
    }

    NumberAnimation {
        id: scrollAnim
        target: lyricFlick
        property: "contentY"
        duration: 360
        easing.type: Easing.OutCubic
        onFinished: root.autoScrolling = false
    }

    Connections {
        target: Lyrics
        function onStatusChanged() {
            if (Lyrics.status === "synced") {
                root.autoScrollPaused = false;
                lyricFlick.contentY = 0;
                Qt.callLater(root.scrollToActive, false);
            } else if (Lyrics.status === "plain") {
                root.autoScrollPaused = false;
                plainFlick.contentY = 0;
            } else {
                root.autoScrollPaused = false;
            }
        }
        function onLinesChanged() {
            if (Lyrics.status === "synced") {
                root.autoScrollPaused = false;
                lyricFlick.contentY = 0;
                Qt.callLater(root.scrollToActive, false);
            }
        }
        function onPlainLinesChanged() {
            if (Lyrics.status === "plain")
                plainFlick.contentY = 0;
        }
    }

    // swallow clicks so they don't reach the click-outside layer
    MouseArea {
        anchors.fill: parent
    }

    RowLayout {
        anchors.fill: parent
        anchors.margins: 14
        spacing: 14

        // ───────────── left: cover, track, controls ─────────────
        ColumnLayout {
            Layout.preferredWidth: root.coverSize
            Layout.fillHeight: true
            spacing: 10

            Rectangle {
                Layout.alignment: Qt.AlignHCenter
                Layout.preferredWidth: root.coverSize
                Layout.preferredHeight: root.coverSize
                radius: Theme.radiusSmall
                color: Theme.card
                border.width: 1
                border.color: Theme.border
                clip: true

                Image {
                    id: cover
                    anchors.fill: parent
                    source: Media.art
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    visible: status === Image.Ready
                    opacity: visible ? 1 : 0

                    Behavior on opacity {
                        NumberAnimation {
                            duration: Theme.anim
                        }
                    }
                }
                Glyph {
                    anchors.centerIn: parent
                    visible: cover.status !== Image.Ready
                    text: Icons.music
                    color: Theme.subtext
                    font.pixelSize: Math.round(root.coverSize * 0.24)
                    opacity: 0.5
                }
                Rectangle {
                    anchors.fill: parent
                    radius: Theme.radiusSmall
                    color: "transparent"
                    border.width: 1
                    border.color: Theme.border
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2

                Txt {
                    Layout.fillWidth: true
                    text: Media.title !== "" ? Media.title : "Nothing playing"
                    font.pixelSize: Theme.fontSize + 3
                    font.bold: true
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                }
                Txt {
                    Layout.fillWidth: true
                    visible: text !== ""
                    text: Media.artist !== "" ? Media.artist : (root.p ? root.p.identity : "")
                    color: Theme.subtext
                    elide: Text.ElideRight
                }
                Txt {
                    Layout.fillWidth: true
                    visible: text !== ""
                    text: root.p ? (root.p.trackAlbum || "") : ""
                    color: Theme.subtext
                    font.pixelSize: Theme.fontSmall
                    elide: Text.ElideRight
                }
            }

            Item {
                Layout.fillHeight: true
                Layout.minimumHeight: 0
            }

            ColumnLayout {
                Layout.fillWidth: true
                visible: root.p !== null && root.p.length > 0
                spacing: 2

                SliderBar {
                    Layout.fillWidth: true
                    Layout.preferredHeight: 20
                    enabled: root.p !== null && root.p.canSeek
                    opacity: enabled ? 1 : 0.65
                    from: 0
                    to: root.p ? Math.max(1, root.p.length) : 1
                    value: root.p ? Math.max(0, Math.min(root.p.length, root.p.position)) : 0
                    onMoved: v => {
                        if (root.p && root.p.canSeek)
                            root.p.position = v;
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Txt {
                        text: root.p ? Time.duration(root.p.position) : "0:00"
                        color: Theme.subtext
                        font.pixelSize: Theme.fontSmall
                    }
                    Item {
                        Layout.fillWidth: true
                    }
                    Txt {
                        text: root.p ? Time.duration(root.p.length) : "0:00"
                        color: Theme.subtext
                        font.pixelSize: Theme.fontSmall
                    }
                }
            }

            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                Layout.topMargin: 2
                spacing: 12

                IconButton {
                    glyph: Icons.prev
                    glyphSize: Theme.fontSize + 3
                    size: 34
                    enabled: root.p !== null && root.p.canGoPrevious
                    opacity: enabled ? 1 : 0.35
                    onClicked: if (root.p && root.p.canGoPrevious)
                        root.p.previous()
                }

                Rectangle {
                    id: playButton
                    implicitWidth: 46
                    implicitHeight: 46
                    radius: 23
                    color: Theme.accent
                    opacity: root.p !== null && root.p.canTogglePlaying ? 1 : 0.4
                    scale: playMa.pressed ? 0.9 : (playMa.containsMouse ? 1.05 : 1)

                    Behavior on opacity {
                        NumberAnimation {
                            duration: Theme.animFast
                        }
                    }
                    Behavior on scale {
                        NumberAnimation {
                            duration: Theme.animFast
                            easing.type: Easing.OutCubic
                        }
                    }

                    Glyph {
                        anchors.centerIn: parent
                        text: Media.playing ? Icons.pause : Icons.play
                        color: Theme.onAccent
                        font.pixelSize: Theme.fontSize + 5
                    }
                    MouseArea {
                        id: playMa
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: if (root.p && root.p.canTogglePlaying)
                            root.p.togglePlaying()
                    }
                }

                IconButton {
                    glyph: Icons.next
                    glyphSize: Theme.fontSize + 3
                    size: 34
                    enabled: root.p !== null && root.p.canGoNext
                    opacity: enabled ? 1 : 0.35
                    onClicked: if (root.p && root.p.canGoNext)
                        root.p.next()
                }
            }
        }

        // ───────────── vertical divider ─────────────
        Rectangle {
            Layout.fillHeight: true
            Layout.minimumWidth: 1
            Layout.maximumWidth: 1
            Layout.preferredWidth: 1
            color: Theme.border
        }

        // ───────────── right: lyrics ─────────────
        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 8

            RowLayout {
                Layout.fillWidth: true
                spacing: 8

                Txt {
                    text: "Lyrics"
                    font.pixelSize: Theme.fontSize + 2
                    font.bold: true
                }
                Item {
                    Layout.fillWidth: true
                }
                Txt {
                    visible: Lyrics.status === "synced" || Lyrics.status === "plain"
                    text: Lyrics.status === "synced" ? "Synced" : "Plain"
                    color: Theme.subtext
                    font.pixelSize: Theme.fontSmall
                }
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 1
                color: Theme.border
            }

            Item {
                id: lyricArea
                Layout.fillWidth: true
                Layout.fillHeight: true

                // ── idle ──
                ColumnLayout {
                    anchors.centerIn: parent
                    visible: Lyrics.status === "idle"
                    spacing: 8

                    Glyph {
                        Layout.alignment: Qt.AlignHCenter
                        text: Icons.music
                        color: Theme.surfaceHi
                        font.pixelSize: 28
                    }
                    Txt {
                        Layout.alignment: Qt.AlignHCenter
                        text: "Nothing playing"
                        color: Theme.subtext
                    }
                    Txt {
                        Layout.alignment: Qt.AlignHCenter
                        text: "Start a track to see its lyrics here."
                        color: Theme.subtext
                        font.pixelSize: Theme.fontSmall
                        opacity: 0.75
                    }
                }

                // ── loading ──
                ColumnLayout {
                    anchors.centerIn: parent
                    visible: Lyrics.status === "loading"
                    spacing: 8

                    Glyph {
                        Layout.alignment: Qt.AlignHCenter
                        text: Icons.refresh
                        color: Theme.accent
                        font.pixelSize: Theme.fontLarge + 1

                        RotationAnimation on rotation {
                            running: Lyrics.status === "loading" && Theme.anim > 0
                            loops: Animation.Infinite
                            from: 0
                            to: 360
                            duration: 1200
                        }
                    }
                    Txt {
                        Layout.alignment: Qt.AlignHCenter
                        text: "Looking up lyrics…"
                        color: Theme.subtext
                    }
                }

                // ── instrumental ──
                ColumnLayout {
                    anchors.centerIn: parent
                    visible: Lyrics.status === "instrumental"
                    spacing: 8

                    Glyph {
                        Layout.alignment: Qt.AlignHCenter
                        text: Icons.music
                        color: Theme.subtext
                        font.pixelSize: 26
                    }
                    Txt {
                        Layout.alignment: Qt.AlignHCenter
                        text: "Instrumental"
                        font.bold: true
                    }
                    Txt {
                        Layout.alignment: Qt.AlignHCenter
                        text: "No lyrics for this track."
                        color: Theme.subtext
                        font.pixelSize: Theme.fontSmall
                    }
                }

                // ── not found ──
                ColumnLayout {
                    anchors.centerIn: parent
                    visible: Lyrics.status === "notfound"
                    spacing: 8

                    Glyph {
                        Layout.alignment: Qt.AlignHCenter
                        text: Icons.info
                        color: Theme.surfaceHi
                        font.pixelSize: 28
                    }
                    Txt {
                        Layout.alignment: Qt.AlignHCenter
                        text: "No lyrics found"
                        color: Theme.subtext
                    }
                    Txt {
                        Layout.alignment: Qt.AlignHCenter
                        text: "LRCLIB has no match for this track."
                        color: Theme.subtext
                        font.pixelSize: Theme.fontSmall
                        opacity: 0.75
                    }
                }

                // ── error ──
                ColumnLayout {
                    anchors.centerIn: parent
                    visible: Lyrics.status === "error"
                    spacing: 8

                    Glyph {
                        Layout.alignment: Qt.AlignHCenter
                        text: Icons.warning
                        color: Theme.yellow
                        font.pixelSize: 26
                    }
                    Txt {
                        Layout.alignment: Qt.AlignHCenter
                        text: "Couldn't load lyrics"
                        color: Theme.subtext
                    }
                    Rectangle {
                        Layout.alignment: Qt.AlignHCenter
                        implicitWidth: retryTxt.implicitWidth + 24
                        implicitHeight: 30
                        radius: Theme.radiusSmall
                        color: retryMa.containsMouse ? Theme.hover : Theme.card
                        border.width: 1
                        border.color: Theme.border

                        Txt {
                            id: retryTxt
                            anchors.centerIn: parent
                            text: "Try again"
                            color: Theme.accent
                            font.pixelSize: Theme.fontSmall + 1
                        }
                        MouseArea {
                            id: retryMa
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: Lyrics.retry()
                        }
                    }
                }

                // ── synced lyrics ──
                Flickable {
                    id: lyricFlick
                    anchors.fill: parent
                    visible: Lyrics.status === "synced"
                    clip: true
                    contentWidth: width
                    contentHeight: lyricCol.implicitHeight + lyricCol.y + Math.max(20, height * 0.38)
                    boundsBehavior: Flickable.StopAtBounds
                    flickableDirection: Flickable.VerticalFlick

                    onHeightChanged: {
                        if (visible && !root.autoScrollPaused && root.activeLine >= 0)
                            Qt.callLater(root.scrollToActive, false);
                    }
                    onMovementStarted: {
                        if (root.autoScrolling || scrollAnim.running)
                            return;
                        root.pauseAutoScroll();
                    }
                    onMovementEnded: {
                        if (root.autoScrollPaused)
                            resumeScrollTimer.restart();
                    }
                    onDraggingChanged: {
                        if (dragging) {
                            root.pauseAutoScroll();
                        } else if (root.autoScrollPaused) {
                            resumeScrollTimer.restart();
                        }
                    }

                    Column {
                        id: lyricCol
                        x: 0
                        y: 6
                        width: lyricFlick.width - 12
                        spacing: 7

                        Repeater {
                            id: lineRepeater
                            model: Lyrics.lines

                            delegate: Item {
                                id: lineItem
                                required property var modelData
                                required property int index

                                readonly property bool active: index === root.activeLine

                                width: lyricCol.width
                                height: lineText.implicitHeight

                                Txt {
                                    id: lineText
                                    width: parent.width
                                    text: lineItem.modelData.text
                                    font.bold: lineItem.active
                                    color: lineItem.active ? Theme.accent : (lineItem.index < root.activeLine ? Qt.alpha(Theme.subtext, 0.62) : Theme.text)
                                    wrapMode: Text.Wrap
                                    lineHeight: 1.0
                                }
                            }
                        }
                    }
                }

                // ── plain lyrics ──
                Flickable {
                    id: plainFlick
                    anchors.fill: parent
                    visible: Lyrics.status === "plain"
                    clip: true
                    contentWidth: width
                    contentHeight: plainCol.implicitHeight + 12
                    boundsBehavior: Flickable.StopAtBounds
                    flickableDirection: Flickable.VerticalFlick

                    Column {
                        id: plainCol
                        x: 0
                        y: 6
                        width: plainFlick.width - 12
                        spacing: 5

                        Repeater {
                            model: Lyrics.plainLines

                            delegate: Txt {
                                required property var modelData

                                width: plainCol.width
                                text: modelData !== "" ? modelData : " "
                                color: Theme.text
                                wrapMode: Text.Wrap
                                lineHeight: 1.0
                            }
                        }
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 6

                Item {
                    Layout.fillWidth: true
                }
                Txt {
                    text: "Lyrics via LRCLIB"
                    color: Theme.subtext
                    font.pixelSize: Theme.fontSmall
                    opacity: 0.7
                }
            }
        }
    }
}
