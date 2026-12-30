<p align="center">
  <img src="assets/hexin-logo.png" width="112" alt="Hexin wolf mark">
</p>

<h1 align="center">hexin</h1>

<p align="center">
  An Arch-based Linux distribution built around one Hyprland + Quickshell
  desktop: bar, launcher, control centre, notifications, lock screen, settings,
  HexinAgent, boot splash and greeter — all in one repository.
</p>

---

This is the Hexin monorepo. It replaces the older split between
`Hyprunity`, `hexin-bin`, `hexin-installer`, `hexin-shell-installer` and the
loose `sddm/` directory. Every component needed to install, theme and package
the desktop lives here.

## Layout

| Path | What it is |
| --- | --- |
| `dotfiles/config/` | Shell configs copied to `~/.config` (`quickshell/hexin`, `hypr`, `niri`, `hexin`, `matugen`) |
| `dotfiles/bin/` | Helper scripts copied to `~/.local/bin` (`hexin-switch`, `hexin-session-start`, `hexin-theme-sync`, `hexin-snapshot`, `hexin-plymouth`, …) |
| `hexin-bin/cli/` | Rust CLI: grouped `shell`, `panel`, `desktop`, `agent`, `config`, `system` commands (plus `update`/`materialize`/`doctor`/`backup`/`restore` aliases) |
| `hexin-bin/hexin-build/` | `PKGBUILD` used to build the `hexin` pacman package |
| `installers/distro/` | Go/Bubble Tea full-disk installer with an embedded Bash backend |
| `installers/shell/` | `hexin-shell-installer` plus `install.sh`, the one-command web bootstrap |
| `sddm/hexin/` | SDDM greeter theme (clock, account, password field, session picker) |
| `plymouth/hexin/` | Plymouth boot splash (wolf mark, LUKS password field, boot progress) |
| `assets/` | The main wolf mark and the HexinAgent star |
| `scripts/` | Package, web-installer bundle, repository and system-theme helpers |
| `tests/` | Installer smoke test |

## Quick start

### Install the desktop on an existing Arch system

```bash
cd installers/shell
go build -o hexin-shell-installer .
sudo ./hexin-shell-installer
```

The installer checks the platform, adds the `[hexin]` repository, installs the
packages the shell needs, backs up the files it replaces, and lays down the
Hexin configs, SDDM greeter and Plymouth splash. It never touches your wallpaper
folder.

The Go binary embeds the Bash backend, so a single downloaded file is enough.
The hosted bootstrap is:

```bash
curl -fsSL https://hexin.dev/install.sh | sudo bash
curl -fsSL https://hexin.dev/install.sh | sudo bash -s -- --sim   # preview
```

It checks Arch/x86_64, downloads `hexin-shell-installer`, verifies its bundled
SHA-256 and runs it. Build the two files to upload with:

```bash
./scripts/build-installer.sh   # dist/install.sh + dist/hexin-shell-installer
```

### Install Hexin from scratch

The full-disk installer is in `installers/distro/`:

```bash
cd installers/distro
go build -o hexin-installer .
./hexin-installer --sim                # safe UI preview, nothing is written
HEXIN_SIM_FAIL=1 ./hexin-installer --sim
sudo ./hexin-installer                 # runs the embedded hexin-install.sh
```

Both backends keep the `--sim` / failure-preview contract. See
`installers/distro/README.md` and `installers/shell/README.md` for the full
environment contract and disk-safety notes.

## Boot splash and greeter

### Plymouth (`plymouth/hexin/`)

The theme is fully sprite-based: the wolf mark, password field, bullets,
caps-lock hint and progress bar are pre-rendered PNGs. That means the
initramfs never needs a font, and the LUKS prompt looks the same on every
machine.

- A rounded password field with a lock mark, accent bullets and a blinking caret.
- A caps-lock warning below the field.
- A slim wipe bar at the bottom: the accent fill grows left to right, then the
  left edge sweeps right to clear it, and repeats.
- The mark glides up and the field fades in when Plymouth asks for a password.

Install it from the repository:

```bash
./plymouth/hexin/install.sh              # copy + rebuild the initramfs
./plymouth/hexin/install.sh --no-initrd  # copy only
hexin-plymouth --status                  # anything installed by the package
hexin-plymouth --enable                  # set hexin and rebuild
```

`hexin-plymouth` is shipped with the package and also lands in
`~/.local/bin`.

### SDDM (`sddm/hexin/`)

The greeter mirrors the in-session lock screen. Its wallpaper and palette come
from `theme.conf`; Settings → Lockscreen writes them through
`hexin-sddm-theme` (pkexec). Install or select it with:

```bash
./scripts/install-sddm.sh
```

The theme is copied to `/usr/share/sddm/themes/hexin` and selected in
`/etc/sddm.conf.d/hexin-theme.conf`.

## Switching between Hyprland and Niri

Hexin ships modular configs for both **Hyprland** (`dotfiles/config/hypr/`) and
**Niri** (`dotfiles/config/niri/`). Shared desktop components—Quickshell,
Matugen dynamic theming, Kitty, wallpapers, keybind conventions, and
autostart apps (`hexin-session-start`)—are reused across both compositors.

- **From SDDM:** pick **Hyprland** or **Niri** in the session selector on the login screen.
- **From a terminal:**
  ```bash
  hexin-switch status            # show active, preferred, and installed compositors
  hexin-switch niri              # validate config & set Niri as next session
  hexin-switch hyprland          # set Hyprland as next session
  hexin-switch toggle --logout   # validate, switch, and log out cleanly
  ```
- **Validate Niri config:** `niri validate -c ~/.config/niri/config.kdl`
- **Installer selection:** both installers default to `HEXIN_COMPOSITOR=both`
  (installing Hyprland, Niri, and `xwayland-satellite`); pass
  `HEXIN_COMPOSITOR=hyprland` or `HEXIN_COMPOSITOR=niri` to install only one.

## Packaging

Build the package from this tree (no network source checkout needed):

```bash
./scripts/build-package.sh
sudo pacman -U hexin-bin/hexin-build/hexin-*.pkg.tar.zst
```

The package installs:

- `/usr/bin/hexin`
- `/usr/share/hexin/configs` and `/usr/share/hexin/bin` (used by `hexin system materialize`)
- `/usr/share/sddm/themes/hexin`
- `/usr/share/plymouth/themes/hexin`

`hexin materialize` only writes `~/.config` and `~/.local/bin`. The locally
customisable system theme files—the recolourable Plymouth sprites and SDDM's
`theme.conf` / `background.jpg` under `/usr/share/sddm/themes/hexin`—are listed
in the package's `backup=()` array, so local palette/wallpaper changes survive
package upgrades (modified files are kept and new defaults arrive as
`.pacnew`).

To publish the built package to the `[hexin]` repository:

```bash
./scripts/publish-repo.sh --yes
```

The repo block on installed systems must stay exactly:

```ini
[hexin]
SigLevel = Optional TrustAll
Server = https://raw.githubusercontent.com/Ilan98Dev/hexin-bin/repo/$arch
```

`hexin.db` and `hexin.files` must be regular gzip copies, not symlinks.
`scripts/publish-repo.sh` handles that and never removes older tarballs.

## Development

```bash
./scripts/check.sh        # shell syntax, installer smoke test, Go tests, Rust tests
./scripts/lint-qml.sh     # qmllint every shell QML file except shell.qml
./scripts/build.sh        # Rust CLI + both Go installers
./scripts/build-installer.sh  # web installer bundle in dist/
./scripts/build-package.sh    # build the pacman package
```

Live shell (inside Hyprland):

```bash
hexin shell run            # detached; logs to ~/.local/state/hexin/shell.log
hexin shell run --foreground  # keep it attached to this terminal
hexin shell status
hexin shell reload         # same as SUPER+Shift+B
qmllint path/to/Changed.qml
```

Raw Quickshell commands still work (`qs -c hexin`,
`qs ipc -c hexin call shell reload`, or via `hexin shell ipc ...`).

More detail:

- [`dotfiles/README.md`](dotfiles/README.md) — full shell and keybind documentation
- [`plymouth/hexin/README.md`](plymouth/hexin/README.md) — boot-splash design and asset notes
- [`sddm/hexin/README.md`](sddm/hexin/README.md) — greeter layout and theming
- [`AGENTS.md`](AGENTS.md) — stable project facts for coding agents

## Safety

- Never write to `~/Pictures/Wallpapers`.
- Do not touch `~/unityos-iso` or create ISOs; the user owns packaging and ISO builds.
- Always write **Hexin**, never “Hexin OS”.
- Keep the `[hexin]` pacman block above unchanged.
- `hexin materialize` must keep asking before replacing an existing
  `~/.config/hypr` (`[y/N]`, default **N**); `--force` must not bypass it.
- `hexin update` must always run `hexin materialize --force` last.

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).
