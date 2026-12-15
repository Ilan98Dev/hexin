# hexin-shell-installer

Terminal tool that adds the **Hexin desktop to an existing Arch Linux install**
(Hyprland + Quickshell + HexinAgent). Same look and feel as `hexin-installer`,
but nothing is repartitioned: it adds packages and configs on top of what you
have.

## Build & run

    go mod tidy        # resolves dependencies and writes go.sum
    go build -o hexin-shell-installer .
    sudo ./hexin-shell-installer     # the backend needs root for the pacman repo
    ./hexin-shell-installer --sim    # force the built-in simulation (no root needed)
    HEXIN_SIM_FAIL=1 ./hexin-shell-installer --sim   # preview the failure screen

The real backend opens `/etc/pacman.conf`, so run the installer with `sudo`
(or run `sudo -v` first and then `./hexin-shell-installer`). `--sim` never runs
it. `--print-backend` writes the bundled backend script to stdout, which is
useful for inspection and tests.

## One-file distribution

The Go program embeds `hexin-shell-install.sh` at build time. A downloaded
`hexin-shell-installer` binary therefore works on its own — no separate `.sh`
download and no source checkout. An external `HEXIN_BACKEND` or a local
`./hexin-shell-install.sh` still takes precedence, which keeps development and
hot-fixing easy.

`install.sh` is the hosted bootstrap:

    curl -fsSL https://hexin.dev/install.sh | sudo bash
    curl -fsSL https://hexin.dev/install.sh | sudo bash -s -- --sim

It verifies Arch Linux / x86_64, downloads the one binary, checks the SHA-256
baked in at build time and runs it with the terminal attached. Build both files
for the website with `./scripts/build-installer.sh` (output in `dist/`).

## Flow

1. **System check** — Arch present, pacman, network, free space (>= 10 GiB), filesystem, bootloader.
   A failed check blocks the installation (`r` re-runs them).
2. **Desktop profile** — full / minimal / core only
3. **Target user** — detected from `/etc/passwd` (UID 1000+, real shell)
4. **Existing configs** — back up & replace / merge / packages only
5. **Options** — update first, Btrfs safety snapshot (only on Btrfs), login/boot theme, AUR helper
6. **Review** — Yes/No, then type `INSTALL`

The backend adds the `[hexin]` repository to `/etc/pacman.conf` before it
installs packages.

On a non-Linux machine (dev) the probe uses sample data so you can try the UI anywhere.

## Backend contract (`hexin-shell-install.sh`)

Environment: `HEXIN_USER HEXIN_DESKTOP HEXIN_CONFIGS HEXIN_UPDATE HEXIN_SNAPSHOT
HEXIN_THEME HEXIN_AUR` (`HEXIN_CONFIGS` = `backup|merge|skip`; the rest `0`/`1`).

The repository step is real and idempotent: it appends

    [hexin]
    SigLevel = Optional TrustAll
    Server = https://raw.githubusercontent.com/Ilan98Dev/hexin-bin/repo/$arch

to `/etc/pacman.conf` once and backs the file up to
`/etc/pacman.conf.hexin-backup`. Override the server with `HEXIN_REPO_URL`, point
at another file with `HEXIN_PACMAN_CONF` (testing), or preview with
`HEXIN_REPO_DRY_RUN=1`.

Everything after the repository is real too: the optional system update, the AUR
helper, the package set for the chosen profile, `hexin materialize` for the
dotfiles, NetworkManager/BlueZ/ydotool setup, and a verification pass that
checks the shell config and settings file before running `hexin doctor`.

* **Snapshot** only runs when `/` is Btrfs *and* `/.snapshots` is a subvolume
  (the installer's layout). Otherwise it says so and continues; `pkexec
  hexin-snapshot` can be used later.
* **Configs** — `backup` copies `~/.config/{hypr,quickshell/hexin,hexin,matugen}`
  to `~/.hexin-backup/<stamp>` and then materializes the shipped tree; `merge`
  keeps existing files and only fills gaps; `skip` leaves them alone (and then
  the desktop verification pass is skipped). The installed package configs are
  materialized with `--no-reload`, because no session is running yet.
* **Theme** installs `sddm` and `plymouth`, selects the Hexin Plymouth splash
  with `-R` (rebuilding the initramfs) and writes the Hexin SDDM selection when
  those themes are present. Both themes ship in the `hexin` package.
  `HEXIN_PLYMOUTH_REBUILD=0` selects the splash without rebuilding.

Run the backend on its own with `HEXIN_SIM=1` to preview every step without
touching the system (and `HEXIN_DUMMY_FAIL=1` to preview the failure screen).

stdout and stderr stream into the log pane. Optional control lines:
`::step <label>` and `::progress <0-100>`. Non-zero exit shows the failure screen.
The Go front-end never runs the commands itself; the embedded backend does.
