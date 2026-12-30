import QtQuick
import QtQuick.Layouts
import Quickshell.Wayland
import qs.config
import qs.services
import qs.components

Txt {
    readonly property var activeWindow: ToplevelManager.activeToplevel
    readonly property string niriTitle: Compositor.isNiri && Niri.activeWindow && Niri.activeWindow.title ? String(Niri.activeWindow.title) : ""

    text: (activeWindow && activeWindow.title) ? activeWindow.title : (niriTitle !== "" ? niriTitle : "Desktop")
    elide: Text.ElideRight
    color: Theme.subtext
    maximumLineCount: 1
    Layout.maximumWidth: Config.bar.windowTitleWidth
}
