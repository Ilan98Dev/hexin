-- =====================================================================
--  hexin — layer rules (the shell's own surfaces)
-- =====================================================================

-- Frost the shell's own floating layers only. Hyprland 0.57's layer rules
-- have no per-rule blur size/passes, so keep the global decoration blur
-- lightweight (size 4–5, passes 2) and restrict WHICH layers get frosted here:
--   hl.config({ decoration = { blur = {
--       enabled = true, size = 5, passes = 2,
--       new_optimizations = true, ignore_opacity = true,
--   } } })
-- Named namespaces are set on the PanelWindow / WlrLayershell surfaces in QML:
--   qs-bar · qs-panels (control centre, launcher, music, calendar, …)
--   qs-notifications · qs-osd
-- Desktop widgets (qs-desktop-widgets) deliberately keep compositor blur off;
-- their glass rim/sheen is painted in QML so the full-output bottom layer stays
-- cheap. Wallpaper there covers the whole output, so it is never blurred here.
-- `ignore_alpha` keeps the frost inside the card instead of the transparent
-- layer rectangle behind it.
for _, ns in ipairs({ "qs-bar", "qs-panels", "qs-notifications", "qs-osd" }) do
	hl.layer_rule({
		name = "hexin-blur-" .. ns,
		match = { namespace = "^" .. ns .. "$" },
		blur = true,
		ignore_alpha = 0.3,
	})
end

-- The wallpaper rides the background layer; a popin would read as a flicker,
-- so fade it instead (image <-> solid colour crossfades cleanly).
hl.layer_rule({
	name = "wallpaper-fade",
	match = { namespace = "^qs-wallpaper$" },
	animation = "fade",
})
