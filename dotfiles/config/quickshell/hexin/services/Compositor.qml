pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Hyprland

// Unified compositor facade so Quickshell surfaces (bar, notifications, OSD,
// welcome, Spotlight, power actions) talk to Hyprland IPC on Hyprland and
// `niri msg` / Niri's JSON event stream on Niri.
Singleton {
    id: root

    readonly property bool isHyprland: {
        const s = Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE");
        return s !== null && s.length > 0;
    }

    readonly property bool isNiri: {
        const s = Quickshell.env("NIRI_SOCKET");
        return !isHyprland && s !== null && s.length > 0;
    }

    readonly property string name: isHyprland ? "hyprland" : (isNiri ? "niri" : "unknown")
    readonly property string displayName: isHyprland ? "Hyprland" : (isNiri ? "Niri" : "Wayland")

    readonly property string focusedMonitorName: {
        if (isHyprland && Hyprland.focusedMonitor)
            return String(Hyprland.focusedMonitor.name || "");
        if (isNiri)
            return Niri.focusedOutputName;
        return Quickshell.screens.length > 0 ? String(Quickshell.screens[0].name || "") : "";
    }

    function isMonitorFocused(screen) {
        if (!screen)
            return false;
        const name = focusedMonitorName;
        if (name !== "")
            return String(screen.name || "") === name;
        return Quickshell.screens.length > 0 && screen === Quickshell.screens[0];
    }

    function focusWorkspace(target) {
        if (isHyprland) {
            const arg = typeof target === "number" ? target : JSON.stringify(String(target));
            Hyprland.dispatch("hl.dsp.focus({ workspace = " + arg + " })");
        } else if (isNiri) {
            Niri.focusWorkspace(target);
        }
    }

    function focusWindow(handle) {
        if (isHyprland) {
            Quickshell.execDetached(["hyprctl", "dispatch",
                'hl.dsp.focus({ window = "address:' + String(handle) + '" })']);
        } else if (isNiri) {
            Niri.focusWindow(handle);
        }
    }

    function toggleOverview() {
        if (isNiri)
            Niri.toggleOverview();
    }

    function dpms(on) {
        if (isHyprland) {
            const action = on ? "on" : "off";
            Quickshell.execDetached(["hyprctl", "dispatch", 'hl.dsp.dpms({ action = "' + action + '" })']);
        } else if (isNiri) {
            Niri.dpms(on);
        }
    }

    function reload() {
        if (isHyprland)
            Quickshell.execDetached(["hyprctl", "reload"]);
        else if (isNiri)
            Niri.reload();
    }

    function logout() {
        if (isHyprland)
            Quickshell.execDetached(["hyprctl", "dispatch", "hl.dsp.exit()"]);
        else if (isNiri)
            Niri.logout();
    }
}
