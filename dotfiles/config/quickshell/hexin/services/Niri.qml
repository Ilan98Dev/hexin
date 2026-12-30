pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import qs.config

// Live Niri IPC client powered by `niri msg -j event-stream`.
// Stays completely dormant unless running inside a Niri session ($NIRI_SOCKET),
// so Hyprland sessions incur zero overhead.
Singleton {
    id: root

    readonly property bool active: {
        const s = Quickshell.env("NIRI_SOCKET");
        return s !== null && s.length > 0;
    }

    // ~/.config/niri/settings.kdl — included by ~/.config/niri/config.kdl
    readonly property string confPath: (Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")) + "/niri/settings.kdl"

    property var workspaces: []
    property var windows: []
    property var outputs: []
    property bool overviewOpen: false

    readonly property var focusedWorkspace: {
        for (let i = 0; i < workspaces.length; i++) {
            const w = workspaces[i];
            if (w && w.is_focused)
                return w;
        }
        return null;
    }

    readonly property var activeWindow: {
        for (let i = 0; i < windows.length; i++) {
            const w = windows[i];
            if (w && w.is_focused)
                return w;
        }
        return null;
    }

    readonly property string focusedOutputName: {
        if (focusedWorkspace && focusedWorkspace.output)
            return String(focusedWorkspace.output);
        if (activeWindow && activeWindow.workspace_id !== undefined) {
            const ws = workspaceById(activeWindow.workspace_id);
            if (ws && ws.output)
                return String(ws.output);
        }
        if (outputs.length > 0 && outputs[0].name)
            return String(outputs[0].name);
        return "";
    }

    // Map of workspace.id -> true when at least one window sits on it.
    readonly property var occupiedWorkspaceIds: {
        const map = {};
        for (let i = 0; i < windows.length; i++) {
            const w = windows[i];
            if (w && w.workspace_id !== undefined && w.workspace_id !== null)
                map[String(w.workspace_id)] = true;
        }
        return map;
    }

    function workspaceById(id) {
        for (let i = 0; i < workspaces.length; i++) {
            if (workspaces[i] && workspaces[i].id === id)
                return workspaces[i];
        }
        return null;
    }

    function workspacesForOutput(outputName) {
        const list = [];
        for (let i = 0; i < workspaces.length; i++) {
            const w = workspaces[i];
            if (!w)
                continue;
            if (!outputName || outputName === "" || w.output === outputName)
                list.push(w);
        }
        list.sort((a, b) => (a.idx || 0) - (b.idx || 0));
        return list;
    }

    function activeWorkspaceFor(outputName) {
        const list = workspacesForOutput(outputName);
        for (let i = 0; i < list.length; i++) {
            if (list[i].is_active || list[i].is_focused)
                return list[i];
        }
        return list.length > 0 ? list[0] : null;
    }

    function isWorkspaceOccupied(wsId) {
        return !!occupiedWorkspaceIds[String(wsId)];
    }

    // ───────────── event stream handling ─────────────
    function handleLine(line) {
        const text = String(line || "").trim();
        if (text === "")
            return;
        let ev;
        try {
            ev = JSON.parse(text);
        } catch (e) {
            return;
        }
        if (!ev || typeof ev !== "object")
            return;

        if (ev.WorkspacesChanged && Array.isArray(ev.WorkspacesChanged.workspaces)) {
            workspaces = ev.WorkspacesChanged.workspaces.slice().sort((a, b) => (a.idx || 0) - (b.idx || 0));
        } else if (ev.WorkspaceActivated) {
            const id = ev.WorkspaceActivated.id;
            const focused = !!ev.WorkspaceActivated.focused;
            let targetOutput = "";
            for (let i = 0; i < workspaces.length; i++) {
                if (workspaces[i].id === id) {
                    targetOutput = workspaces[i].output || "";
                    break;
                }
            }
            workspaces = workspaces.map(w => {
                const copy = Object.assign({}, w);
                if (copy.output === targetOutput)
                    copy.is_active = (copy.id === id);
                if (focused)
                    copy.is_focused = (copy.id === id);
                return copy;
            });
        } else if (ev.WorkspaceActiveWindowChanged) {
            const wsId = ev.WorkspaceActiveWindowChanged.workspace_id;
            const winId = ev.WorkspaceActiveWindowChanged.active_window_id;
            workspaces = workspaces.map(w => {
                if (w.id !== wsId)
                    return w;
                const copy = Object.assign({}, w);
                copy.active_window_id = winId;
                return copy;
            });
        } else if (ev.WorkspaceUrgencyChanged) {
            const wsId = ev.WorkspaceUrgencyChanged.id;
            const urgent = !!ev.WorkspaceUrgencyChanged.urgent;
            workspaces = workspaces.map(w => {
                if (w.id !== wsId)
                    return w;
                const copy = Object.assign({}, w);
                copy.is_urgent = urgent;
                return copy;
            });
        } else if (ev.WindowsChanged && Array.isArray(ev.WindowsChanged.windows)) {
            windows = ev.WindowsChanged.windows.slice();
        } else if (ev.WindowOpenedOrChanged && ev.WindowOpenedOrChanged.window) {
            const incoming = ev.WindowOpenedOrChanged.window;
            const next = windows.slice();
            let found = false;
            for (let i = 0; i < next.length; i++) {
                if (next[i].id === incoming.id) {
                    next[i] = incoming;
                    found = true;
                } else if (incoming.is_focused && next[i].is_focused) {
                    const copy = Object.assign({}, next[i]);
                    copy.is_focused = false;
                    next[i] = copy;
                }
            }
            if (!found)
                next.push(incoming);
            windows = next;
        } else if (ev.WindowClosed) {
            const closedId = ev.WindowClosed.id;
            windows = windows.filter(w => w.id !== closedId);
        } else if (ev.WindowFocusChanged) {
            const focusId = ev.WindowFocusChanged.id;
            windows = windows.map(w => {
                const want = (focusId !== null && focusId !== undefined && w.id === focusId);
                if (!!w.is_focused === want)
                    return w;
                const copy = Object.assign({}, w);
                copy.is_focused = want;
                return copy;
            });
        } else if (ev.WindowUrgencyChanged) {
            const winId = ev.WindowUrgencyChanged.id;
            const urgent = !!ev.WindowUrgencyChanged.urgent;
            windows = windows.map(w => {
                if (w.id !== winId)
                    return w;
                const copy = Object.assign({}, w);
                copy.is_urgent = urgent;
                return copy;
            });
        } else if (ev.OverviewOpenedOrClosed) {
            overviewOpen = !!ev.OverviewOpenedOrClosed.is_open;
        }
    }

    // ───────────── actions ─────────────
    function focusWorkspace(ref) {
        if (!active)
            return;
        if (ref === "e+1") {
            Quickshell.execDetached(["niri", "msg", "action", "focus-workspace-down"]);
        } else if (ref === "e-1") {
            Quickshell.execDetached(["niri", "msg", "action", "focus-workspace-up"]);
        } else {
            Quickshell.execDetached(["niri", "msg", "action", "focus-workspace", String(ref)]);
        }
    }

    function focusWindow(id) {
        if (!active || id === undefined || id === null)
            return;
        Quickshell.execDetached(["niri", "msg", "action", "focus-window", "--id", String(id)]);
    }

    function toggleOverview() {
        if (!active)
            return;
        Quickshell.execDetached(["niri", "msg", "action", "toggle-overview"]);
    }

    function dpms(on) {
        if (!active)
            return;
        Quickshell.execDetached(["niri", "msg", "action", on ? "power-on-monitors" : "power-off-monitors"]);
    }

    function reload() {
        if (!active)
            return;
        Quickshell.execDetached(["niri", "msg", "action", "load-config-file"]);
    }

    function logout() {
        if (!active)
            return;
        Quickshell.execDetached(["niri", "msg", "action", "quit", "--skip-confirmation"]);
    }

    function refreshOutputs() {
        if (!active || outputsProc.running)
            return;
        outputsProc.running = true;
    }

    // ───────────── settings.kdl writer (Settings > Niri) ─────────────
    function colorHex(c) {
        return String(c || "#c4b5fd");
    }

    function settingsContent() {
        const n = Config.niri;
        const lines = [
            "// Generated by Hexin Settings > Niri — edits here are overwritten when Manage from hexin is on.",
            "",
            "layout {",
            "    gaps " + Math.round(n.gaps),
            "    center-focused-column \"" + String(n.centerFocusedColumn || "never") + "\"",
            "",
            "    default-column-width {",
            "        proportion " + Number(n.defaultColumnWidth || 0.5).toFixed(2),
            "    }",
            "",
            "    focus-ring {",
            "        width " + Math.round(n.border_size)
        ];

        if (n.accentBorders) {
            lines.push("        active-gradient from=\"" + colorHex(Theme.primary) + "\" to=\"" + colorHex(Theme.secondary) + "\" angle=45");
        } else {
            lines.push("        active-color \"#6b7280\"");
        }
        lines.push("        inactive-color \"#44464f77\"");
        lines.push("        urgent-color \"" + colorHex(Theme.tertiary) + "\"");
        lines.push("    }");
        lines.push("");

        if (n.shadow) {
            const range = Math.max(1, Math.round(n.shadowRange));
            lines.push("    shadow {");
            lines.push("        on");
            lines.push("        softness " + range);
            lines.push("        spread " + Math.max(1, Math.round(range / 4)));
            lines.push("        offset x=0 y=3");
            lines.push("        color \"#00000070\"");
            lines.push("    }");
        } else {
            lines.push("    shadow {");
            lines.push("        off");
            lines.push("    }");
        }
        lines.push("}");
        lines.push("");

        if (!n.animations) {
            lines.push("animations {");
            lines.push("    off");
            lines.push("}");
            lines.push("");
        }

        lines.push("window-rule {");
        lines.push("    geometry-corner-radius " + Math.round(n.rounding));
        lines.push("    clip-to-geometry true");
        lines.push("}");

        const activeOp = Number(n.activeOpacity);
        const inactiveOp = Number(n.inactiveOpacity);
        if (activeOp < 0.999) {
            lines.push("");
            lines.push("window-rule {");
            lines.push("    match is-active=true");
            lines.push("    opacity " + activeOp.toFixed(2));
            lines.push("}");
        }
        if (inactiveOp < 0.999) {
            lines.push("");
            lines.push("window-rule {");
            lines.push("    match is-active=false");
            lines.push("    opacity " + inactiveOp.toFixed(2));
            lines.push("}");
        }

        lines.push("");
        if (n.blur) {
            lines.push("blur {");
            lines.push("    passes " + Math.max(1, Math.min(4, Math.round(n.blurPasses))));
            lines.push("    offset " + Math.max(1.0, Number(n.blurOffset || 3.0)).toFixed(1));
            lines.push("    noise 0.0");
            lines.push("    saturation 1.1");
            lines.push("}");
            lines.push("");
            lines.push("// Blur only Quickshell panels (launcher, spotlight, clipboard, keybinds, calendar, …).");
            lines.push("layer-rule {");
            lines.push("    match namespace=r#\"^qs-panels$\"#");
            lines.push("    background-effect {");
            lines.push("        blur true");
            lines.push("        xray false");
            lines.push("    }");
            lines.push("}");
        } else {
            lines.push("blur {");
            lines.push("    off");
            lines.push("}");
            lines.push("");
            lines.push("layer-rule {");
            lines.push("    match namespace=r#\"^qs-panels$\"#");
            lines.push("    background-effect {");
            lines.push("        blur false");
            lines.push("    }");
            lines.push("}");
        }

        return lines.join("\n") + "\n";
    }

    function applySettings() {
        if (!Config.niri.manage)
            return;
        saveTimer.restart();
    }

    function writeSettingsNow() {
        if (!Config.niri.manage)
            return;
        const content = settingsContent();
        const reloadCmd = active ? " && niri msg action load-config-file >/dev/null 2>&1 || true" : "";
        Quickshell.execDetached(["sh", "-c",
            'mkdir -p "$(dirname "$2")" && printf %s "$1" > "$2.hexin-tmp" && mv "$2.hexin-tmp" "$2"' + reloadCmd,
            "sh", content, confPath]);
    }

    Timer {
        id: saveTimer
        interval: 220
        onTriggered: root.writeSettingsNow()
    }

    Connections {
        target: Theme
        function onPrimaryChanged() {
            if (root.active && Config.niri.manage && Config.niri.accentBorders)
                root.applySettings();
        }
        function onSecondaryChanged() {
            if (root.active && Config.niri.manage && Config.niri.accentBorders)
                root.applySettings();
        }
    }

    // ───────────── processes ─────────────
    Process {
        id: streamProc
        running: root.active
        command: ["niri", "msg", "-j", "event-stream"]

        stdout: SplitParser {
            onRead: line => root.handleLine(line)
        }

        onExited: (code, status) => {
            if (root.active)
                reconnectTimer.restart();
        }
    }

    Timer {
        id: reconnectTimer
        interval: 1500
        onTriggered: {
            if (root.active && !streamProc.running)
                streamProc.running = true;
        }
    }

    Process {
        id: outputsProc
        command: ["niri", "msg", "-j", "outputs"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const parsed = JSON.parse(text);
                    if (Array.isArray(parsed)) {
                        root.outputs = parsed;
                    } else if (parsed && typeof parsed === "object") {
                        root.outputs = Object.values(parsed);
                    }
                } catch (e) {
                    root.outputs = [];
                }
            }
        }
    }

    Component.onCompleted: {
        if (active)
            refreshOutputs();
    }
}
