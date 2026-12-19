pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import qs.config
import qs.services

// Lyrics for the currently playing MPRIS track, looked up on LRCLIB.
//
// Synced lyrics (LRC) are parsed into timestamped lines so the music panel can
// highlight the current line and scroll with playback. Results are kept in
// memory for the session, keyed by the metadata that produced them.
Singleton {
    id: root

    property string status: "idle"   // idle | loading | synced | plain | instrumental | notfound | error
    property var lines: []           // synced lines: [{ t: seconds, text: "..." }]
    property var plainLines: []      // unsynced lines: ["..."]
    property string startedKey: ""
    property var cache: ({})

    readonly property string userAgent: "Hexin/0.2.2 (https://github.com/Ilan98Dev/hexin)"

    readonly property string title: Media.title
    readonly property string artist: Media.artist
    readonly property string album: Media.player ? (Media.player.trackAlbum || "") : ""
    readonly property int duration: {
        const p = Media.player;
        if (!p || !p.length || !isFinite(p.length))
            return 0;
        return Math.round(p.length);
    }

    readonly property string queryKey: {
        if (!Media.player || title.trim() === "")
            return "";
        return [title, artist, album, String(duration)].join("\u001f").toLowerCase();
    }

    onQueryKeyChanged: root.trackChanged()
    Component.onCompleted: root.trackChanged()

    Timer {
        id: requestTimer
        interval: 280
        repeat: false
        onTriggered: root.startFetch()
    }

    function clearLyrics() {
        lines = [];
        plainLines = [];
    }

    function setEntry(entry) {
        plainLines = entry.plain || [];
        lines = entry.lines || [];
        status = entry.status;
    }

    function remember(key, entry) {
        if (key === "")
            return;
        cache[key] = entry;
        const keys = Object.keys(cache);
        if (keys.length > 64)
            delete cache[keys[0]];
    }

    function trackChanged() {
        startedKey = "";
        const key = queryKey;
        if (key === "") {
            requestTimer.stop();
            clearLyrics();
            status = "idle";
            return;
        }
        const hit = cache[key];
        if (hit) {
            requestTimer.stop();
            setEntry(hit);
            return;
        }
        clearLyrics();
        status = "loading";
        requestTimer.restart();
    }

    function retry() {
        const key = queryKey;
        if (key === "")
            return;
        delete cache[key];
        startedKey = "";
        clearLyrics();
        status = "loading";
        requestTimer.restart();
    }

    function buildUrl() {
        let url = "https://lrclib.net/api/search?track_name=" + encodeURIComponent(title.trim());
        if (artist.trim() !== "")
            url += "&artist_name=" + encodeURIComponent(artist.trim());
        if (album.trim() !== "")
            url += "&album_name=" + encodeURIComponent(album.trim());
        return url;
    }

    function startFetch() {
        const key = queryKey;
        if (key === "")
            return;
        const hit = cache[key];
        if (hit) {
            setEntry(hit);
            return;
        }
        if (fetchProc.running)
            return;
        startedKey = key;
        fetchProc.reqKey = key;
        fetchProc.reqTitle = title.trim().toLowerCase();
        fetchProc.reqAlbum = album.trim().toLowerCase();
        fetchProc.reqDuration = duration;
        fetchProc.command = [
            "curl", "-fsSL", "--max-time", "10",
            "-H", "User-Agent: " + userAgent,
            buildUrl()
        ];
        status = "loading";
        fetchProc.running = true;
    }

    function resumeFetch() {
        if (queryKey === "" || status !== "loading")
            return;
        if (startedKey === queryKey || requestTimer.running)
            return;
        startFetch();
    }

    function finishFetch(code) {
        const key = fetchProc.reqKey;
        if (key === "")
            return;
        if (code === 0 && fetchOut.text.trim() !== "") {
            parseAndApply(key, fetchOut.text, fetchProc.reqTitle, fetchProc.reqAlbum, fetchProc.reqDuration);
        } else if (key === queryKey) {
            clearLyrics();
            status = "error";
        }
        fetchProc.reqKey = "";
        resumeFetch();
    }

    function parseAndApply(key, body, reqTitle, reqAlbum, reqDuration) {
        let entry;
        try {
            const data = JSON.parse(body);
            if (Array.isArray(data)) {
                const row = pickResult(data, reqTitle, reqAlbum, reqDuration);
                entry = row ? entryFromRow(row) : { status: "notfound", lines: [], plain: [] };
            } else {
                entry = { status: "notfound", lines: [], plain: [] };
            }
        } catch (e) {
            entry = { status: "error", lines: [], plain: [] };
        }
        if (entry.status !== "error")
            remember(key, entry);
        if (key === queryKey)
            setEntry(entry);
    }

    function pickResult(list, wantTitle, wantAlbum, wantDuration) {
        let best = null;
        let bestScore = -Infinity;
        for (let i = 0; i < list.length; i++) {
            const row = list[i];
            if (!row || typeof row !== "object")
                continue;
            const synced = typeof row.syncedLyrics === "string" ? row.syncedLyrics.trim() : "";
            const plain = typeof row.plainLyrics === "string" ? row.plainLyrics.trim() : "";
            const instrumental = row.instrumental === true;
            if (synced === "" && plain === "" && !instrumental)
                continue;
            let score = 0;
            const rowTitle = String(row.trackName || "").trim().toLowerCase();
            if (wantTitle !== "" && rowTitle === wantTitle)
                score += 20;
            const rowAlbum = String(row.albumName || "").trim().toLowerCase();
            if (wantAlbum !== "" && rowAlbum !== "" && rowAlbum === wantAlbum)
                score += 25;
            const rowDuration = Number(row.duration) || 0;
            if (wantDuration > 0 && rowDuration > 0) {
                const diff = Math.abs(rowDuration - wantDuration);
                if (diff <= 2)
                    score += 60;
                else if (diff <= 5)
                    score += 35;
                else if (diff <= 15)
                    score += 10;
                score -= Math.min(diff, 120) * 0.25;
            }
            if (synced !== "")
                score += 15;
            else if (plain !== "")
                score += 8;
            if (score > bestScore) {
                bestScore = score;
                best = row;
            }
        }
        return best;
    }

    function entryFromRow(row) {
        const synced = typeof row.syncedLyrics === "string" ? row.syncedLyrics.trim() : "";
        const plain = typeof row.plainLyrics === "string" ? row.plainLyrics.trim() : "";
        if (synced !== "") {
            const parsed = parseLrc(synced);
            if (parsed.length > 0)
                return { status: "synced", lines: parsed, plain: [] };
        }
        if (plain !== "") {
            const arr = plain.split(/\r?\n/).map(line => line.trim());
            while (arr.length > 0 && arr[0] === "")
                arr.shift();
            while (arr.length > 0 && arr[arr.length - 1] === "")
                arr.pop();
            if (arr.length > 0)
                return { status: "plain", lines: [], plain: arr };
        }
        if (row.instrumental === true)
            return { status: "instrumental", lines: [], plain: [] };
        return { status: "notfound", lines: [], plain: [] };
    }

    function parseLrc(raw) {
        const out = [];
        const rows = raw.split(/\r?\n/);
        const stamp = /\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]/g;
        for (let i = 0; i < rows.length; i++) {
            const row = rows[i];
            if (row.indexOf("[") < 0)
                continue;
            const times = [];
            let lastEnd = 0;
            let m;
            stamp.lastIndex = 0;
            while ((m = stamp.exec(row)) !== null) {
                if (row.slice(lastEnd, m.index).trim() !== "")
                    break;
                const min = parseInt(m[1], 10);
                const sec = parseInt(m[2], 10);
                let frac = 0;
                if (m[3])
                    frac = parseInt(m[3], 10) / Math.pow(10, m[3].length);
                times.push(min * 60 + sec + frac);
                lastEnd = stamp.lastIndex;
            }
            if (times.length === 0)
                continue;
            const text = row.slice(lastEnd).replace(/<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>/g, "").trim();
            // Keep empty timed entries: they mark instrumental gaps and let
            // the panel clear the active-line highlight until singing resumes.
            for (let j = 0; j < times.length; j++)
                out.push({ t: times[j], text: text });
        }
        out.sort((a, b) => a.t - b.t);
        return out;
    }

    Process {
        id: fetchProc
        property string reqKey: ""
        property string reqTitle: ""
        property string reqAlbum: ""
        property int reqDuration: 0
        running: false

        stdout: StdioCollector {
            id: fetchOut
            waitForEnd: true
        }
        stderr: StdioCollector {
            waitForEnd: true
        }

        onExited: (code, exitStatus) => root.finishFetch(code)
    }
}
