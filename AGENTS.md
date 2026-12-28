# Hexin — Agent Guide

Stable project context for every coding agent (OpenCode, Antigravity CLI, …).
Progress, bugs and open work live in **`HANDOFF.md`** (local, git-ignored), not here.

## What this is

**Hexin** is an Arch-based Linux distribution built around a single Hyprland +
Quickshell desktop. It ships its own shell (bar, launcher, control centre,
notifications, lock screen, settings app), a Hyprland Lua config, an AI chat
agent (**HexinAgent**), a Rust CLI (`hexin`), a full-disk installer, a shell
installer that adds Hexin to an existing Arch install, an SDDM greeter and a
Plymouth boot splash.

Always write **"Hexin"**, never "Hexin OS".

This directory is the canonical monorepo. The older standalone repositories
(`Hyprunity`/`hexin-configs`, `hexin-bin`, `hexin-installer`,
`hexin-shell-installer`) are mirrors/archives; make changes here first.

## Layout

```
~/Projects/Hexin/
├── AGENTS.md                 # this file — stable project facts
├── HANDOFF.md                # local progress log (git-ignored)
├── README.md                 # monorepo overview
├── LICENSE                   # GPL-3.0-or-later
├── dotfiles/
│   ├── config/               # → ~/.config (quickshell/hexin, hypr, hexin, matugen)
│   ├── bin/                  # → ~/.local/bin (hexin-theme-sync, hexin-plymouth, …)
│   └── README.md             # full shell feature and keybind docs
├── hexin-bin/
│   ├── cli/                  # Rust CLI source (Cargo.toml, src/{main,shell,controls,config_cmd,system,util}.rs)
│   ├── hexin-build/          # PKGBUILD + makepkg output (ignored)
│   └── repo/                 # optional local mirror of the published repo branch
├── installers/
│   ├── distro/               # Go/Bubble Tea full-disk installer (embeds hexin-install.sh)
│   └── shell/                # hexin-shell-installer (embeds hexin-shell-install.sh)
│                             # + install.sh, the one-command web bootstrap
├── sddm/hexin/               # SDDM greeter (Main.qml, theme.conf, assets)
├── plymouth/hexin/           # Plymouth boot splash (hexin.script, PNG sprites)
├── assets/                   # wolf master + HexinAgent star
├── scripts/                  # package, installer bundle, publish, SDDM helpers
└── tests/                    # installer smoke test
```

## Stack

| Part | Tech |
|---|---|
| Desktop shell | QML / Qt 6 via Quickshell (`qs`), Hyprland 0.55+ Lua config |
| Helper scripts | Bash (`hexin-snapshot`, `hexin-diagnostics`, `hexin-theme-sync`, `hexin-plymouth`, …) |
| CLI | Rust (`clap`), grouped subcommands `shell`, `panel`, `desktop`, `agent`, `config`, `system`; aliases `update`, `materialize`, `doctor`, `backup`, `restore` |
| Installers | Go + Bubble Tea v2 / Lip Gloss v2 TUI, Bash backends |
| Greeter | SDDM / QML |
| Boot splash | Plymouth `script` plugin (sprite-based) |
| Packaging | Arch `PKGBUILD` → `makepkg` → `repo-add`, published on the `repo` branch |
| Agent daemon | Python (`hexinagentd.py`, `hexinagent-listen.py`) |

Key runtime paths: configs in `~/.config/{hypr,quickshell,hexin,matugen}`,
helpers in `~/.local/bin`, state/logs in `~/.local/state/hexin`, settings in
`~/.config/hexin/settings.json` (kept outside the Quickshell dir so edits do not
restart the shell). System themes live in `/usr/share/sddm/themes/hexin` and
`/usr/share/plymouth/themes/hexin`.

## Build & test

```bash
./scripts/check.sh                              # shell syntax, smoke, Go + Rust tests
./scripts/lint-qml.sh                           # qmllint every QML file except shell.qml
./scripts/build.sh                              # Rust CLI + both Go installers

# shell on the current system (existing Arch)
./scripts/build.sh
sudo ./installers/shell/hexin-shell-installer  # embeds hexin-shell-install.sh

# one-command web installer bundle (dist/install.sh + binary + sha256)
./scripts/build-installer.sh
HEXIN_INSTALLER_URL=file://$PWD/dist/hexin-shell-installer bash dist/install.sh --sim

# live shell (inside Hyprland)
qs -c hexin
qs ipc -c hexin call shell reload
qmllint path/to/Changed.qml

# Rust CLI
cd hexin-bin/cli && cargo test --locked && cargo clippy --all-targets

# Installers (Go; both embed their Bash backend)
cd installers/distro && go build -o hexin-installer . && ./hexin-installer --sim
cd installers/shell  && go build -o hexin-shell-installer . && ./hexin-shell-installer --sim
HEXIN_SIM_FAIL=1 ./hexin-installer --sim
HEXIN_SIM_FAIL=1 ./hexin-shell-installer --sim

# Package
./scripts/build-package.sh                      # uses PKGBUILD pkgrel
./scripts/publish-repo.sh --yes                 # publishes hexin-bin repo branch

# Optional full-disk backend test in a privileged container (cached rootfs)
./tests/distro-install-docker.sh
```

`qmllint` on `shell.qml` fails on a known parser limitation with `IpcHandler`
`: void` annotations — lint the other files instead.

## Hard constraints

- **Pacman repo block must stay exactly:**
  ```ini
  [hexin]
  SigLevel = Optional TrustAll
  Server = https://raw.githubusercontent.com/Ilan98Dev/hexin-bin/repo/$arch
  ```
  The shell installer backend adds this block to `/etc/pacman.conf`. On the `repo` branch,
  `hexin.db` / `hexin.files` must be regular gzip copies, never symlinks
  (GitHub raw serves symlink text). Raw branch URLs cache ~300 s; verify new
  publishes through the commit-SHA URL. `repo-add` runs without `-R`.
- **Branding:** the main wolf mark is the Hexin logo; the older star is the
  HexinAgent logo. User-visible strings are `Hexin` / `hexin` / `HexinAgent`.
  Keep the three intentional `UnityOS` compatibility refs (two in `Config.qml`,
  one in `hexin-theme-sync`); no `hyprunity` references in deliverables.
- **Do not touch** `~/Pictures/Wallpapers`, `~/unityos-iso`, or create ISOs —
  the user owns packaging and ISO builds.
- **Installer safety:** `--sim` modes and `HEXIN_SIM_FAIL=1` /
  `HEXIN_DUMMY_FAIL=1` previews must keep working. The web bootstrap downloads
  one self-contained binary and runs it as root. The full-disk backend
  requires UEFI, x86_64 and `HEXIN_CONFIRM_ERASE=ERASE`; never bypass that.
- **`hexin materialize`** asks
  `Do you want to materialize ~/.config/hypr (your changes will be lost)? [y/N]`
  with **N** default whenever `~/.config/hypr` already exists. `--force` must
  not bypass the question; a missing tree is created without prompting.
- **`hexin update`** must always run `hexin materialize --force` last.
- `hexin materialize` only writes `~/.config` and `~/.local/bin`; never let it
  touch `/usr/share/{sddm,plymouth}/themes/hexin`. The locally customisable
  system theme files (recolourable Plymouth sprites, SDDM `theme.conf` and
  `background.jpg`) are listed in `PKGBUILD` `backup=()` so package upgrades
  preserve local edits.
- **`hexin shell run`** launches detached in the background (logged to
  `~/.local/state/hexin/shell.log`); `--foreground` keeps it attached, and
  `--daemon` remains a hidden compatibility alias.
- The grouped `hexin shell|panel|desktop|agent|config|system` CLI is the
  canonical command surface. Keep the top-level `update`, `materialize`,
  `doctor`, `backup` and `restore` aliases working — the installers and
  packaged helpers still call them.
- **Hyprland IPC:** Lua-configured Hyprland rejects `hyprctl keyword`; use
  `hyprctl eval 'hl.config(...)'`, `hl.monitor(...)` or
  `hyprctl dispatch 'hl.dsp.*(...)'`.
- Ryoku (`~/Downloads/ryoku-main`) is architecture reference only — never copy
  its QML wholesale.
- The Plymouth script is **not** Lua or QML. Use only the Plymouth script API
  (`Image`, `Sprite`, `Window`, `Plymouth.*`, `Math.*`); labels are
  pre-rendered PNGs so the initramfs needs no fonts.

## Working with other agents

1. **Before starting any task, read `HANDOFF.md`** to see what is done and what
   is left. Also read the relevant component `README.md`.
2. **Do not redo work marked as done** in `HANDOFF.md` unless the user asks.
3. **After finishing a task — or when the user says they are switching tools —
   update `HANDOFF.md`:**
   - move finished items to **Done** with date and agent name;
   - update **Current status**, **To do** and **Notes for the next agent**;
   - keep the four sections.
4. If `HANDOFF.md` does not exist, create it with those four sections before
   starting work.
5. Keep `AGENTS.md` free of progress, bug status and one-off decisions — those
   belong in `HANDOFF.md`.
