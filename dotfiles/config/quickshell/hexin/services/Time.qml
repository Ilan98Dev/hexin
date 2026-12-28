pragma Singleton

import QtQuick
import Quickshell
import qs.config

Singleton {
    id: root

    readonly property date date: clock.date
    readonly property bool clock24h: Config.general.clock24h

    function formatTime(when, seconds) {
        const d = when || date;
        if (clock24h)
            return Qt.formatDateTime(d, seconds ? "HH:mm:ss" : "HH:mm");
        return Qt.formatDateTime(d, seconds ? "h:mm:ss AP" : "h:mm AP");
    }

    function formatShortDateTime(when) {
        const d = when || date;
        return Qt.formatDateTime(d, clock24h ? "MMM d, HH:mm" : "MMM d, h:mm AP");
    }

    readonly property string timeString: formatTime(date, Config.bar.clockSeconds)
    readonly property string dateString: Qt.formatDateTime(date, Config.bar.dateFormat)

    SystemClock {
        id: clock
        precision: Config.bar.clockSeconds ? SystemClock.Seconds : SystemClock.Minutes
    }

    // "just now", "5m ago", "3h ago", "2d ago"
    function ago(d) {
        const s = Math.max(0, Math.floor((date.getTime() - d.getTime()) / 1000));
        if (s < 60)
            return "now";
        if (s < 3600)
            return Math.floor(s / 60) + "m ago";
        if (s < 86400)
            return Math.floor(s / 3600) + "h ago";
        return Math.floor(s / 86400) + "d ago";
    }

    // seconds or microseconds-safe mm:ss
    function duration(sec) {
        sec = Math.max(0, Math.floor(sec));
        const m = Math.floor(sec / 60);
        const s = sec % 60;
        return m + ":" + (s < 10 ? "0" : "") + s;
    }
}
