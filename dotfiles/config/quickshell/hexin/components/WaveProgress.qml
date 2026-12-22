import QtQuick
import qs.config

// Sound-wave progress bar: the bars rise and fall while a track is playing,
// the played portion is filled with the accent colour, and clicking or
// dragging seeks like a normal slider.
Item {
    id: root

    property real from: 0
    property real to: 1
    property real value: 0
    property bool playing: false

    signal moved(real newValue)

    implicitWidth: 220
    implicitHeight: 36

    readonly property real ratio: to > from ? Math.max(0, Math.min(1, (value - from) / (to - from))) : 0
    readonly property int barWidth: 3
    readonly property int gap: 3
    property real phase: 0

    function emitFor(mx) {
        const r = Math.max(0, Math.min(1, mx / Math.max(1, width)));
        root.moved(from + r * (to - from));
    }

    function css(c, alpha) {
        const a = alpha === undefined ? c.a : alpha;
        return "rgba(" + Math.round(c.r * 255) + "," + Math.round(c.g * 255) + "," + Math.round(c.b * 255) + "," + a + ")";
    }

    // Deterministic pseudo-random wave height per bar so the shape looks
    // organic and does not reshuffle on every repaint.
    function levelFor(index, p) {
        const seed = Math.abs(Math.sin(index * 12.9898 + 4.1414) * 43758.5453);
        const base = 0.28 + 0.42 * (seed - Math.floor(seed));
        const speed = 0.9 + (index % 7) * 0.13;
        const wobble = 0.5 + 0.5 * Math.sin(p * speed + index * 0.73);
        const wobble2 = 0.5 + 0.5 * Math.sin(p * (speed * 0.57) - index * 0.41 + 1.7);
        return Math.max(0.14, Math.min(1, base * 0.45 + wobble * 0.35 + wobble2 * 0.2));
    }

    Timer {
        interval: 60
        repeat: true
        running: root.playing && root.visible
        onTriggered: {
            root.phase += 0.42;
            canvas.requestPaint();
        }
        onRunningChanged: canvas.requestPaint()
    }

    onWidthChanged: canvas.requestPaint()
    onHeightChanged: canvas.requestPaint()
    onValueChanged: canvas.requestPaint()
    onPlayingChanged: canvas.requestPaint()
    onRatioChanged: canvas.requestPaint()

    Canvas {
        id: canvas
        anchors.fill: parent
        onPaint: {
            const ctx = getContext("2d");
            const w = width;
            const h = height;
            ctx.clearRect(0, 0, w, h);
            if (w <= 0 || h <= 0)
                return;

            const step = root.barWidth + root.gap;
            const count = Math.max(1, Math.floor((w + root.gap) / step));
            const used = count * step - root.gap;
            const startX = (w - used) / 2;
            const midY = h / 2;
            const maxAmp = Math.max(2, h * 0.5 - 3);
            const filledUntil = startX + root.ratio * used;
            const active = root.css(Theme.accent, 1);
            const idle = root.css(Theme.text, 0.18);

            ctx.lineCap = "round";
            ctx.lineWidth = root.barWidth;
            for (let i = 0; i < count; i++) {
                const x = startX + i * step + root.barWidth / 2;
                const half = Math.max(1.5, root.levelFor(i, root.phase) * maxAmp);
                ctx.strokeStyle = x <= filledUntil ? active : idle;
                ctx.beginPath();
                ctx.moveTo(x, midY - half);
                ctx.lineTo(x, midY + half);
                ctx.stroke();
            }

            // Seek handle at the current position.
            const knobX = Math.max(6, Math.min(w - 6, startX + root.ratio * used));
            ctx.beginPath();
            ctx.arc(knobX, midY, 5, 0, Math.PI * 2);
            ctx.fillStyle = active;
            ctx.fill();
            ctx.lineWidth = 2;
            ctx.strokeStyle = root.css(Theme.surfaceLowest, 0.9);
            ctx.stroke();
        }
    }

    MouseArea {
        id: ma
        anchors.fill: parent
        cursorShape: Qt.PointingHandCursor
        onPressed: mouse => root.emitFor(mouse.x)
        onPositionChanged: mouse => {
            if (pressed)
                root.emitFor(mouse.x);
        }
    }
}
