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
loose `sddm/` directory. Every component needed to install, convert, theme and
package the desktop lives here.

## Layout

| Path | What it is |
| --- | --- |
| `dotfiles/config/` | Shell configs copied to `~/.config` (`quickshell/hexin`, `hypr`, `hexin`, `matugen`) |
| `dotfiles/bin/` | Helper scripts copied to `~/.local/bin` (`hexin-theme-sync`, `hexin-snapshot`, `hexin-plymouth`, …) |
| `hexin-bin/cli/` | Rust CLI: `hexin materialize`, `update`, `doctor`, `backup`, `restore` |
| `hexin-bin/hexin-build/` | `PKGBUILD` used to build the `hexin` pacman package |
| `installers/distro/` | Go/Bubble Tea full-disk installer and its Bash backend |
| `installers/shell/` | Go/Bubble Tea Arch → Hexin converter and its Bash backend |
| `sddm/hexin/` | SDDM greeter theme (clock, account, password field, session picker) |
| `plymouth/hexin/` | Plymouth boot splash (wolf mark, LUKS password field, boot progress) |
| `assets/` | The main wolf mark and the HexinAgent star |
| `scripts/` | Package, repository and system-theme helpers |
| `tests/` | Installer smoke test |

## Quick start

### Install the desktop on an existing Arch system

```bash
./install.sh
```

The installer checks the platform, installs the packages the shell needs, backs
up the files it replaces, copies `dotfiles/config` into `~/.config` and
`dotfiles/bin` into `~/.local/bin`, and — when SDDM or Plymouth is already
installed — lays down the matching Hexin theme and selects it. It never touches
your wallpaper folder.

Useful switches (environment):

```bash
HEXIN_THEMES=0 ./install.sh              # skip SDDM/Plymouth integration
HEXIN_PLYMOUTH_REBUILD=0 ./install.sh    # set the splash without rebuilding the initramfs
```

### Install Hexin from scratch

The full-disk installer is in `installers/distro/`:

```bash
cd installers/distro
go build -o hexin-installer .
./hexin-installer --sim                # safe UI preview, nothing is written
HEXIN_SIM_FAIL=1 ./hexin-installer --sim
sudo ./hexin-installer                 # runs ./hexin-install.sh
```

### Convert an existing Arch install

```bash
cd installers/shell
go build -o hexin-convert .
./hexin-convert --sim                  # safe preview
HEXIN_DUMMY_FAIL=1 ./hexin-convert --sim
sudo ./hexin-convert                   # needs root for the pacman repo
```

Both backends keep the `--sim` / failure-preview contract. See
`installers/distro/README.md` and `installers/shell/README.md` for the full
environment contract and disk-safety notes.

## Boot splash and greeter

### Plymouth (`plymouth/hexin/`)

The theme is fully sprite-based: the wolf mark, wordmark, password field,
bullets, caps-lock hint and progress bar are pre-rendered PNGs. That means the
initramfs never needs a font, and the LUKS prompt looks the same on every
machine.

- A rounded password field with a lock mark, accent bullets and a blinking caret.
- A caps-lock warning below the field.
- A slim progress bar at the bottom; while boot progress is still zero it shows
  a moving accent head instead of an empty track.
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

## Packaging

Build the package from this tree (no network source checkout needed):

```bash
./scripts/build-package.sh
sudo pacman -U hexin-bin/hexin-build/hexin-*.pkg.tar.zst
```

The package installs:

- `/usr/bin/hexin`
- `/usr/share/hexin/configs` and `/usr/share/hexin/bin` (used by `hexin materialize`)
- `/usr/share/sddm/themes/hexin`
- `/usr/share/plymouth/themes/hexin`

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
make check        # shell syntax, installer smoke test, Go tests, Rust tests
make lint-qml     # qmllint every shell QML file except shell.qml
make build        # Rust CLI + both Go installers
make package      # build the pacman package
```

Live shell (inside Hyprland):

```bash
qs -c hexin
qs ipc -c hexin call shell reload
qmllint path/to/Changed.qml
```

More detail:

- [`dotfiles/README.md`](dotfiles/README.md) — full shell and keybind documentation
- [`plymouth/hexin/README.md`](plymouth/hexin/README.md) — boot-splash design and asset notes
- [`sddm/hexin/README.md`](sddm/hexin/README.md) — greeter layout and theming
- [`AGENTS.md`](AGENTS.md) — stable project facts for coding agents
- `HANDOFF.md` — current work, done items and next steps

## Safety

- Never write to `~/Pictures/Wallpapers`.
- Do not touch `~/unityos-iso` or create ISOs; the user owns packaging and ISO builds.
- Always write **Hexin**, never “Hexin OS”.
- Keep the `[hexin]` pacman block above unchanged.
- `hexin materialize` must keep asking before replacing `~/.config/hypr`
  (`[y/N]`, default **N**); `--force` must not bypass that prompt.
- `hexin update` must always run `hexin materialize --force` last.

## License

GPL-3.0-or-later. See `hexin-bin/cli/LICENSE`.
