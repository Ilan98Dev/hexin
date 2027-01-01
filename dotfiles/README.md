<p align="center">
  <img src="../assets/hexin-logo.png" width="112" alt="hexin logo">
</p>

<h1 align="center">hexin</h1>

<p align="center">
  A complete Quickshell desktop for <b>Hexin / Hyprland</b> — bar, control centre,
  notifications, launcher, lock screen, settings app and an AI agent, in one config.
</p>

---

hexin replaces the usual pile of desktop tools (waybar, fuzzel, swaync, wlogout,
hyprlock, …) with a single Quickshell configuration and a small, readable Hyprland
Lua config. It is built around the Hexin palette: dark violet surfaces, an orange
accent and purple highlights.

Everything is live-configurable from the built-in Settings app, scriptable over IPC,
and themed together. **HexinAgent** adds a chat window that can read files, run
commands, install packages and diagnose crashes — always behind an approval card.

## Features

- **Bar** — per monitor, top or bottom, floating or flush, in **Solid**, **Islands**
  or **Minimal** style. Launcher, workspace dots, window title, clock/calendar,
  MPRIS media controls, system tray with real menus, CPU/RAM, pending update
  badge, active Game Mode pill, and a volume · network · Bluetooth · battery ·
  notification cluster. Every item can be hidden or dragged into a different
  order in Settings → Bar.
- **Display management** — inspect connected outputs, pick an exact resolution and
  refresh rate (or `Preferred`), rotate in 90° steps, mirror another display,
  and switch per-display scale or multi-monitor layouts live (`hyprctl eval`).
  Monitor rules persist via `settings.lua` (`20-monitors.lua`) in
  Settings → Hyprland.
- **Control centre** — volume/brightness/mic sliders, stats, night light, caffeine,
  game mode, screen recording and power actions, with a solid rounded base and
  frosted glass cards/tiles stacked on top.
- **Music panel** — click the now-playing pill on the bar for cover art, track
  info, transport controls and synced lyrics from LRCLIB (plain lyrics or an
  instrumental note when no synced version exists).
- **Notification daemon** — popups, a persistent notification centre, Do Not Disturb,
  critical bypass, clickable actions and per-app icons.
- **Launcher and Spotlight** — `SUPER + Space` opens the app launcher in **List**,
  **Compact**, or **Grid** layout (configurable in Settings → Commands); `ALT + Space`
  searches apps, files in your home folders, quick maths, shell actions and the
  web. Web rows open DuckDuckGo in the browser set under Settings → Commands
  (defaults to `zen-browser`, falls back to `xdg-open`). No fuzzel or rofi.
- **Clipboard history** — native Quickshell panel, searchable.
- **Calendar** — click the clock.
- **Wallpaper layer** — bundled wallpaper, your own image, or none (let hyprpaper/swww
  show through), with a configurable scrim. `SUPER + W` opens the Showcase/Grid
  wallpaper picker with live search, sorting, random pick, gliding highlight ring
  and full keyboard navigation.
- **Lock screen** — a real `ext-session-lock` surface with PAM authentication.
- **Settings app** — grouped into Overview, Connectivity, Personalisation, Shell, System
  and Compositor. It covers Wi-Fi/Bluetooth/Ethernet/VPN, sound devices, displays and
  night light, keyboard/pointer/touchpad/cursor, appearance, wallpaper, bar, desktop
  widgets, notifications, control centre, commands, keybinds, power & idle, date/time,
  session/login commands and recordings, system dossier and HexinAgent. Changes apply live.
- **System dossier & update manager** — machine info, pending package updates with bar badge, systemd unit health, journal errors, diagnostics export (`hexin-diagnostics`) and Btrfs root snapshots (`hexin-snapshot`).
- **Power & idle management** — battery alerts (low/critical notifications), power profiles with optional Game Mode Performance boost, and automatic `hypridle.conf` generation for display dimming, screen locking, DPMS off and suspend.
- **Portable settings export & import** — export `settings.json` to a portable bundle and restore/validate imported settings in Settings → General.
- **Desktop widgets** — independently draggable on-screen widgets for clock, system metrics, battery and media playback, with snap-to-grid, per-monitor positions, three clock faces (horizontal, vertical, cookie) and per-widget sizes. The music widget is always visible, shows “Nothing playing” when idle, and carries a live cava equaliser.
- **Spotlight with window switching & package actions** — switch directly to open windows, run commands, search files, evaluate maths, or quickly install packages via `pkg <name>` or `#<name>`.
- **Theme presets** — Hexin, Catppuccin (Mocha/Latte), Tokyo Night, Gruvbox, Nord,
  Rosé Pine, Dracula, plus **Auto (Matugen)** to derive the palette from the wallpaper.
- **System error watcher** — notices new `coredumpctl` crashes and failed systemd units,
  with a **Fix with AI** button that opens HexinAgent with the details filled in.
- **HexinAgent** — provider-agnostic chat (OpenAI, Google, custom OpenAI-compatible
  endpoints), tool use with approvals, projects under `~/Projects/HexinAgent`,
  web fetch/search, screenshots, ydotool mouse control and package management.
- **Extras** — keybind cheatsheet (`SUPER + K`), first-run tour, OSD, screen recording,
  night light, caffeine mode, game mode and the **Game Bar** (`qs ipc call actions gameBar`
  or click the active `GAME` pill for live CPU/GPU thermals, fan RPM, power draw,
  power profile switcher, DND, caffeine and capture actions).

## Requirements

- **Arch Linux** (or an Arch-based distro) on **x86_64**
- **Hyprland 0.55+** — this repo uses the Lua configuration format (`hyprland.lua`)
- **Quickshell 0.3.2+**
- A PipeWire session, NetworkManager, BlueZ and UPower for the bar indicators
- A Nerd Font for the text and icons (defaults: `Departure Mono` text,
  `FantasqueSansM Nerd Font` icons; falls back to `JetBrainsMono Nerd Font`)

`hexin-shell-installer` installs all of this for you. The full list:

| Official repositories | AUR |
|---|---|
| `hyprland`, `quickshell`, `hypridle`, `hyprpolkitagent`, `hyprsunset`, `hyprpicker` | `zen-browser-bin` |
| `xdg-desktop-portal`, `-hyprland`, `-gtk`, `xdg-utils`, `gnome-keyring`, `polkit` | `bibata-cursor-theme-bin` |
| `wl-clipboard`, `cliphist`, `brightnessctl`, `grim`, `slurp` | `adw-gtk3` |
| `pipewire`, `pipewire-pulse`, `wireplumber` (skipped if already present) | `otf-departure-mono` |
| `networkmanager`, `bluez`, `bluez-utils`, `upower`, `libnotify` | |
| `kitty`, `nautilus`, `pavucontrol`, `spotify-launcher`, `neovim` | |
| `matugen`, `python`, `lua`, `ydotool`, `gpu-screen-recorder`, `cava`, `pacman-contrib` | |
| `ttf-jetbrains-mono-nerd`, `ttf-fantasque-nerd`, `qt6ct`, `git`, `base-devel` | |

Optional extras: `btrfs-progs` enables the snapshot button in Settings → System
(the installer's Btrfs layout already mounts `@snapshots`), and `polkit`/`pkexec`
is used to create snapshots from the shell. Everything else degrades quietly when
missing: without `checkupdates` the update count falls back to `pacman -Qu`, and
machines without a battery simply hide the battery controls.

The AUR packages are optional: without them the shell still runs, but the default
browser (`zen-browser`) and cursor theme will be missing.

## Installation

```bash
git clone https://github.com/Ilan98Dev/Hexin.git
cd Hexin/installers/shell
go build -o hexin-shell-installer .
sudo ./hexin-shell-installer
```

Or use the hosted bootstrap: `curl -fsSL https://hexin.dev/install.sh | sudo
bash`. The single Go binary embeds the Bash backend, so nothing else has to be
downloaded.

The installer:

1. checks that it is running on Arch Linux / x86_64 and finds your user;
2. asks for the desktop profile (`full`, `minimal`, `bare`), whether to update
   first, create a Btrfs safety snapshot, select the Hexin themes, and install
   the optional AUR helper;
3. adds the `[hexin]` repository, installs the official packages with `pacman`,
   then the AUR packages with `paru`/`yay` if requested;
4. backs up your current `~/.config/{hypr,quickshell/hexin,hexin,matugen}` and
   runs `hexin system materialize` (`--force --no-reload` after a backup) to lay down
   the configs and helpers;
5. adds the palette include to `~/.config/kitty/kitty.conf`;
6. enables `NetworkManager`, `bluetooth` and the user `ydotool.service`, and
   selects the Hexin SDDM greeter and Plymouth splash when themes were chosen;
7. runs `hexin system doctor` and reports anything still missing.

It **never touches your wallpaper folder**. The default wallpaper is bundled with
the shell; Settings → Wallpaper points at `~/Pictures/Wallpapers` only when you
choose an image of your own.

If you already have a `~/.config/hypr/hyprland.conf`, it is moved into the backup
folder: Hyprland uses `hyprland.lua` when it exists, and the old file would
otherwise be silently ignored anyway.

After the installer, **log out and back in** (or start Hyprland if you have not yet).
The first-run tour opens on first launch.

Re-running the installer is safe when backups are on (the default): it moves what
it replaces into the backup folder, so your previous configs stay there. If you
turn backups off, replaced files are deleted instead. Note that it ships the
default `~/.config/hexin/settings.json`, so a reinstall resets the shell
settings to those defaults (your old file is in the backup).

### Manual installation

Copy the trees yourself if you prefer:

```bash
cp -a dotfiles/config/.  ~/.config/
install -Dm755 dotfiles/bin/* ~/.local/bin/
```

Then make sure `~/.config/hypr/hyprland.lua` is the config Hyprland loads (remove or
rename an existing `hyprland.conf`), and start the shell with `qs -c hexin`.

## Keybindings

The full, always-current list is in the shell: **`SUPER + K`** opens a searchable
cheatsheet generated from `~/.config/hypr/hexin/90-keybinds.lua`.

| Key | Action |
|---|---|
| `SUPER + C` / `SUPER + Esc` | control centre |
| `SUPER + N` | notification centre |
| `SUPER + T` | HexinAgent |
| `SUPER + K` | keybind cheatsheet |
| `SUPER + ,` | settings |
| `SUPER + W` | wallpaper picker |
| `SUPER + Space` | app launcher |
| `ALT + Space` | Spotlight: apps, files, maths, actions and the web |
| `SUPER + V` | clipboard history |
| `SUPER + L` | lock |
| `SUPER + Shift + N` | do not disturb |
| `SUPER + Shift + B` | reload the shell |
| `SUPER + Return` | terminal (kitty) |
| `SUPER + B` | browser (Zen) |
| `SUPER + E` | files (Nautilus) |
| `SUPER + Shift + D` | messages (Vesktop) |
| `SUPER + Shift + M` | music (Spotify) |
| `SUPER + Q` / `F` / `A` / `P` / `J` | close / fullscreen / float / pseudo / split |
| `SUPER + arrows` | focus · `SUPER + Alt + arrows` move · `SUPER + Ctrl + arrows` resize |
| `SUPER + 1…0` | workspaces · `SUPER + Alt + 1…0` move window |
| `SUPER + S` / `D` / `M` | scratchpads (magic / Discord / music) |
| `SUPER + Shift + S` | screenshot a region |
| `Print` | screenshot the whole screen |
| `SUPER + Ctrl + S` / `Shift + Print` | record region / whole screen |
| `SUPER + Shift + C` | colour picker |
| `SUPER + Shift + G` | game mode |
| `XF86Audio*`, `XF86MonBrightness*` | volume, mic, media and brightness (with OSD) |

## Configuration

| What | Where |
|---|---|
| Shell settings (all Settings pages) | `~/.config/hexin/settings.json` |
| Hyprland values the Settings app owns | `~/.config/hypr/hexin/settings.lua` |
| Hyprland config (monitors, binds, rules, autostart) | `~/.config/hypr/hyprland.lua` + `~/.config/hypr/hexin/*.lua` |
| Idle / lock / suspend behaviour | `~/.config/hypr/hypridle.conf` |
| HexinAgent daemon | `~/.config/hexin/scripts/hexinagentd.py` |
| Matugen templates (Auto palette) | `~/.config/matugen/` |
| Runtime state and logs | `~/.local/state/hexin/` |

`settings.json` lives outside the Quickshell config directory on purpose: Quickshell
reloads whenever a file inside its config directory changes, so keeping settings
there would restart the shell on every slider movement. The file is watched, so
hand edits apply live.

The Hyprland Lua config is split by topic. `hyprland.lua` is a small loader; it reads
`settings.lua` and passes the values to `50-look-and-feel.lua`, then loads the rest
with `pcall` so a broken file names itself in the log. Settings → Hyprland only ever
rewrites `settings.lua`.

### HexinAgent

Open **Settings → HexinAgent** and choose a provider, model and API key. The key is
stored in the agent's own state folder (`~/.local/state/hexin/hexinagent/`), not
in this repository and not in `settings.json`.

The daemon starts with the session when the universal switch is on. Read-only tools
(listing, reading, searching, web fetch, screenshots) run immediately; project
creation, file writes, package installs, shell commands and mouse clicks show an
approval card first. Per-feature switches in Settings → HexinAgent remove the
matching tools.

With **Mouse control** on, the agent can see the screen with `screenshot` and drive
the pointer with `ydotool`: move, scroll, and click (moves and scrolling run
immediately, clicks ask for approval). The installer installs `ydotool`, adds you
to the `input` group and enables the user service; if you set it up by hand, run
`sudo usermod -aG input "$USER"` and `systemctl --user enable --now ydotool.service`.

**FastAct** lets the agent run a whole sequence of mouse, keyboard, wait and
verification-screenshot actions locally in one step (`run_actions`), without an
AI round-trip between actions. The Rust engine is a persistent service
(`hexin agent fastact serve|run|status|cancel`) that writes input events straight
to ydotoold's socket, validates every action before approval, supports
cancellation and timeouts, and reports dispatch / input / screenshot / total
timings (also emitted as `metrics` events and appended to
`~/.local/state/hexin/agent-metrics.jsonl`). Steps marked `"sensitive": true`
always require an approval card, even when input approval is off.

### Auto (Matugen) palette

Choose **Appearance → Preset → Auto (Matugen)**. Changing the wallpaper re-runs
`matugen`, which writes `colors.json` for the shell and `gtk.css` for GTK apps. The
helper scripts `hexin-matugen-apply` and `hexin-theme-sync` keep kitty, GTK
and the Hyprland border colour in step. This needs `matugen` (installed by the
installer); without it, use one of the static presets.

### Material 3 surfaces & Liquid Glass

The shell uses **Material 3 tonal elevation** as its structure: the base canvas
(`Theme.surfaceLowest`) steps up through tonal containers to the high-emphasis
pill (`Theme.surfaceHighest` / `Theme.primary`) used by toggle tiles, sliders and
workspace indicators. Floating and transient layers — the bar, control centre,
Settings, notification centre/popups, HexinAgent window, launcher and draggable
desktop widgets — add a restrained **Liquid Glass** accent on top.

The glass is deliberately lightweight for Intel HD 520 / 8 GB machines:

- In the control centre the **bottom layer is a solid rounded panel** (`Theme.surfaceLow`,
  `Theme.radius` corners) and only the **top layer** — cards, toggle tiles, power
  buttons — is frosted glass. Other floating panels, notification toasts and the
  draggable desktop widgets use glass on their root surface.
- The **solid-base / glass-top** rule applies across the shell: the control
  centre, Settings, notification centre and HexinAgent window paint an opaque
  tonal base (`Theme.surfaceLow` / `surfaceLowest`), while their cards, rows,
  tiles, power buttons and the chat composer are frosted glass layers on top.
  The bar uses the same frosted fill and 1px edge as the desktop widgets.
- `components/LiquidGlassCard.qml` is plain translucent glass: a dark neutral
  charcoal tonal fill at `Theme.glassOpacity` (0.78) anchored to the canvas
  (`Theme.glassBase`, matching the kitty terminal's `#131318` background in the
  active palette) with a subtle 1px `Theme.glassBorder` edge, and no gradient
  rim, no sheen, no QML Gaussian blur, no heavy shader and no drop shadow. The
  compositor's light blur does the frosting. `elevation`, `tint`, `padding` and
  `radius` are configurable; `components/GlassCard.qml` wraps it with the
  column layout API used by control-centre cards and desktop widgets.
- **Appearance → Glassmorphic design** toggles the frosted surfaces live. Turn it
  off to fall back to flat Material 3 tonal containers (`Theme.glass = false`)
  while keeping the same solid bases and layout.
- Text stays 13 px `Departure Mono` (icons: `FantasqueSansM Nerd Font`; the Mono
  variant ships tiny 9 px glyphs) so it remains crisp at 1366×768 over the
  frosted surface. The installers ship `ttf-fantasque-nerd` from the official
  repos and `otf-departure-mono` as an optional AUR extra; when a configured
  family is missing `Theme` falls back to the always-installed
  `JetBrainsMono Nerd Font`.
- Motion uses 180–250 ms micro-animations: `Theme.animMicro`,
  `Theme.animSnappy`, `Theme.easeOutBack` and `Theme.easeOutQuart`. Hover and
  colour glides use `animMicro`; knobs, pills and tiles use `animSnappy`.

Hyprland 0.57 has no per-layer blur size/passes field on `hl.layer_rule`, so keep
the compositor blur light globally and restrict frosting to Quickshell layer
namespaces in `hypr/hexin/99-layer-rules.lua`. The exact snippet is:

```lua
hl.config({
    decoration = {
        blur = {
            enabled = true,
            size = 5,        -- 4 or 5 for low-end iGPUs
            passes = 2,
            new_optimizations = true,
            ignore_opacity = true,
        },
    },
})

-- Only the shell's own layers get compositor frost.
for _, ns in ipairs({ "qs-bar", "qs-panels", "qs-notifications", "qs-osd", "qs-desktop-widgets" }) do
    hl.layer_rule({
        name = "hexin-blur-" .. ns,
        match = { namespace = "^" .. ns .. "$" },
        blur = true,
        ignore_alpha = 0.3,
    })
end
```

`qs-wallpaper` is never blurred. Reload with `hyprctl reload` after editing.

### System, updates and maintenance

**Settings → System** is the maintenance page. It reads the machine (distribution,
kernel, host, uptime, CPU, GPU, memory, root disk, session, Hexin version) and the
same update check the CLI uses (`hexin system update --check`: repository, AUR and
Flatpak). While packages are waiting, a count pill appears in the bar; clicking it
opens this page.

The page also shows failed systemd units (system and user), recent journal errors,
config backups from `hexin system backup`, and Btrfs snapshots. Actions run in your
configured terminal, so an update or the full journal can ask for a password or
page normally. **Copy diagnostics** runs `hexin-diagnostics` and puts a read-only
report on the clipboard — useful when filing an issue.

The background check can run every *N* hours (1–24, default 6) or on a **daily**,
**weekly** (every Sunday) or **monthly** (the 1st) schedule. It only counts lines,
so it never touches the package databases and does not need root. Turn the
notification or the bar badge off independently if you prefer silence.

### Power and idle

**Settings → Power** controls the power profile (power-profiles-daemon), low and
critical battery notifications, and the idle chain. Battery alerts fire once per
discharge cycle: the warning at the threshold you set (default 25%), then a critical
alert below it (default 10%). Both reset when the charger is connected.

The idle timers (dim → lock → panel off → suspend) are written to
`~/.config/hypr/hypridle.conf` only while **Manage idle timers from Hexin** is on.
Off by default, so a hand-written file is never overwritten; turn it off again to
take the file back. Saving restarts `hypridle`.

### Desktop widgets

**Settings → Desktop** places independent widgets on the wallpaper: clock, date,
CPU/memory/disk readings, now playing, and the battery on machines that have one.
Each widget is its own draggable block — grab one and drop it where you want it.
Positions are saved per monitor in `settings.json`, and **Reset positions** puts
the clock, readings and battery back in the bottom-right corner and the music
widget bottom-centre.

With **Snap to grid** on, a grid appears while you drag and the widget snaps to it
on release; the grid spacing is configurable. The music widget is always on the
desktop (unless you hide it) and shows **Nothing playing** when no player has a
track; a compact **cava** equaliser runs along its top and follows system audio.
The clock aligns its text to the
nearest side of the screen as you move it, and has three faces: **Horizontal**
(classic digital), **Vertical** (the Pixel clock — four oversized digits in a
2×2 block) and **Cookie** (the Material You analog face). Global scale, per-widget sizes, opacity and the clock
face are all in Settings, and right-clicking a widget opens the same controls
plus reset-position and hide. The global 12/24-hour clock format lives in
Settings → Date & Time and applies to the bar, desktop clock, lock screen,
calendar and timestamps. The widgets follow the active palette, including
Auto (Matugen).

They live on their own layer between the wallpaper and normal windows. The layer
accepts pointer input for dragging, while the bar and normal windows sit above it
and receive clicks first — so drag them with the desktop exposed.

### CLI and IPC

The `hexin` CLI groups desktop commands by area:

```bash
hexin shell status | reload | restart | kill | logs -f
hexin panel toggle control | notifications | music | launcher | spotlight
hexin panel toggle clipboard | wallpaper | keybinds | settings | agent
hexin panel close | lock
hexin desktop notify "Title" "Body"
hexin desktop audio up | down | mute | mic-mute
hexin desktop brightness up | down
hexin desktop media play-pause | next | previous
hexin desktop notifications dnd | clear
hexin desktop gamemode | gamebar | caffeine | nightlight | screenshot
hexin desktop record region | fullscreen | stop | toggle
hexin desktop welcome open | close | dismiss | reset
hexin config settings path | show | get <key> | set <key> <value>
hexin config theme list | current | set <preset> | sync
hexin config wallpaper list | current | set <path> | default | none | random
hexin agent toggle | open | hide | ask "What is using port 8080?"
hexin system update [--check] | materialize | doctor | backup | restore
hexin system diagnostics | snapshot list
```

`hexin --help` and `hexin <group> --help` list every command. The older
top-level `hexin update`, `materialize`, `doctor`, `backup` and `restore`
commands remain as aliases for installers and scripts.

Everything is also directly scriptable over Quickshell IPC:

```bash
qs ipc -c hexin call panels toggle control
qs ipc -c hexin call panels toggle notifications
qs ipc -c hexin call panels toggle music
qs ipc -c hexin call panels toggle launcher
qs ipc -c hexin call panels toggle spotlight
qs ipc -c hexin call panels toggle clipboard
qs ipc -c hexin call panels toggle wallpaper
qs ipc -c hexin call settings toggle
qs ipc -c hexin call audio up | down | mute | micMute
qs ipc -c hexin call brightness up | down
qs ipc -c hexin call notifications toggleDnd | clear
qs ipc -c hexin call media playPause | next | previous
qs ipc -c hexin call actions notify "Title" "Body"
qs ipc -c hexin call actions gameMode | screenshot | caffeine | nightLight
qs ipc -c hexin call hexinagent ask "What is using port 8080?"
qs ipc -c hexin call shell reload | lock
```

`qs ipc -c hexin show` lists every target and function, and
`hexin shell ipc <target> <method> [args...]` is a shortcut that uses Hexin's
config automatically.

## Project structure

```
installers/shell/hexin-shell-installer  shell installer (Arch / x86_64)
tests/install-smoke.sh             installer test (stubbed, changes nothing)
dotfiles/
├── bin/
│   ├── hexin-matugen-apply    wallpaper -> palette (shell + GTK + kitty + borders)
│   ├── hexin-theme-sync       active preset -> kitty / GTK / border colour
│   ├── hexin-diagnostics      read-only support report (System -> Copy)
│   └── hexin-snapshot         read-only Btrfs root snapshot (pkexec)
└── config/
    ├── quickshell/hexin/      the shell
    │   ├── shell.qml              surfaces, IPC, global shortcuts
    │   ├── config/                Theme, Config, Icons, Models
    │   ├── services/              audio, network, media, notifications, System, Power, …
    │   ├── components/            shared widgets
    │   └── modules/               bar, panels, notifications, osd, lock,
    │                              settings, wallpaper, desktop, welcome, hexinagent
    ├── hypr/
    │   ├── hyprland.lua           loader
    │   ├── hypridle.conf          idle / lock / suspend
    │   └── hexin/             topic files + settings.lua + keybinds dump
    ├── hexin/
    │   ├── settings.json          default shell settings
    │   └── scripts/               HexinAgent daemon + FIFO reader
    └── matugen/                   Auto palette templates
```

## Testing

The installer has a smoke test that runs it against a throwaway `HOME` with
`pacman`, `sudo`, `systemctl`, `hyprctl` and `qs` stubbed out:

```bash
bash tests/install-smoke.sh
```

It changes nothing on the real system and covers a fresh install, a reinstall
over existing files (including backups), and the in-session reload path.

## Switching between Hyprland and Niri

Both **Hyprland** (`~/.config/hypr/hyprland.lua`) and **Niri**
(`~/.config/niri/config.kdl`) share the same Quickshell shell, Matugen palette,
Kitty styling, wallpapers, and autostart logic:

```bash
hexin-switch status
hexin-switch niri            # validates ~/.config/niri/config.kdl first
hexin-switch hyprland
hexin-switch toggle --logout # ends the current session cleanly for SDDM
```

You can also pick **Hyprland** or **Niri** directly from the SDDM session menu.
Niri's config is split into small `.kdl` includes (`layout.kdl`, `colors.kdl`,
`input.kdl`, `animations.kdl`, `rules.kdl`, `autostart.kdl`, `binds.kdl`) with
no heavy blur or shadows so it stays fast on Intel iGPUs (HD 520 / 8 GB /
1366×768). Validate changes with:

```bash
niri validate -c ~/.config/niri/config.kdl
```

Quickshell auto-detects the running compositor (`$HYPRLAND_INSTANCE_SIGNATURE` vs
`$NIRI_SOCKET`) via `services/Compositor.qml` and `services/Niri.qml`, so bar
workspaces, active window titles, panels (launcher, Spotlight, clipboard
history, control centre, notifications, wallpaper picker), OSD/notification
focus, power/logout actions, and draggable desktop widgets work on both.
`hexin-theme-sync` and `hexin-matugen-apply` update `~/.config/niri/colors.kdl`
live alongside Hyprland.

`~/.local/bin/hexin-session-start` guards core daemons (`qs -c hexin`,
`cliphist`, keyring, polkit, `xwayland-satellite`, `hexinagentd.py`, and
`settings.json` autostart commands) so they never double-spawn.

## Troubleshooting

**The shell does not start.** Run it in a terminal and read the log:

```bash
qs -c hexin
cat ~/.local/state/hexin/shell.log
```

**Hyprland ignores the config.** Check that `~/.config/hypr/hyprland.lua` exists and
that no `hyprland.conf` is being loaded instead. Then:

```bash
hyprctl configerrors
hyprctl reload
```

**Two bars / two notification daemons.** Stop any other bar or notification daemon
(`waybar`, `swaync`, `dunst`, `mako`) before starting hexin.

**No icons or odd glyphs.** Install a Nerd Font (`ttf-jetbrains-mono-nerd`,
`ttf-fantasque-nerd`; `otf-departure-mono` from the AUR for the default text face)
and pick it in Settings → Appearance.

**Bluetooth / battery missing from the bar.** Make sure `bluetooth.service` is running
and `upower` is installed; the indicators hide themselves when the service is absent.

**HexinAgent says the key is missing.** Set it in Settings → HexinAgent. Keys are
per-user and are never stored in this repo.

**Reset the shell settings.** Delete `~/.config/hexin/settings.json` and reload;
the defaults are written on the next start. The old file is recreated with the values
currently in memory, so restart the shell (`qs kill -c hexin && qs -c hexin`)
for a true reset.

## Credits

Built on [Quickshell](https://quickshell.org) and [Hyprland](https://hyprland.org).
Some code snippets are adapted from [Ryoku](https://ryoku.dev). The Hexin
palette and branding belong to the Hexin project. Package names and defaults
target Arch Linux.

## License

GPL-3.0-or-later — see [LICENSE](../LICENSE).
