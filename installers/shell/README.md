# hexin-convert

Terminal tool that converts an **existing Arch Linux install** into Hexin
(Hyprland + Quickshell + HexinAgent). Same look and feel as `hexin-installer`,
but nothing is reinstalled: it adds packages and configs on top of what you have.

## Build & run

    go mod tidy        # resolves dependencies and writes go.sum
    go build -o hexin-convert .
    sudo ./hexin-convert     # the backend needs root for the pacman repo
    ./hexin-convert --sim    # force the built-in simulation (no root needed)
    HEXIN_SIM_FAIL=1 ./hexin-convert --sim   # preview the failure screen

The real backend opens `/etc/pacman.conf`, so run the converter with `sudo`
(or run `sudo -v` first and then `./hexin-convert`). `--sim` never runs it.

## Flow

1. **System check** — Arch present, pacman, network, free space (>= 10 GiB), filesystem, bootloader.
   A failed check blocks the conversion (`r` re-runs them).
2. **Desktop profile** — full / minimal / core only
3. **Target user** — detected from `/etc/passwd` (UID 1000+, real shell)
4. **Existing configs** — back up & replace / merge / packages only
5. **Options** — update first, Btrfs safety snapshot (only on Btrfs), login/boot theme, AUR helper
6. **Review** — Yes/No, then type `CONVERT`

The backend adds the `[hexin]` repository to `/etc/pacman.conf` before it
installs packages.

On a non-Linux machine (dev) the probe uses sample data so you can try the UI anywhere.

## Backend contract (`./hexin-convert.sh`)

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
dotfiles, NetworkManager/BlueZ enabling, and a verification pass that checks the
shell, Hyprland config and settings file are in place before running
`hexin doctor`.

* **Snapshot** only runs when `/` is Btrfs *and* `/.snapshots` is a subvolume
  (the installer's layout). Otherwise it says so and continues; `pkexec
  hexin-snapshot` can be used later.
* **Configs** — `backup` copies `~/.config/hypr`, `~/.config/quickshell/hexin` and
  `~/.config/hexin` to `~/.hexin-backup/<stamp>` before materializing; `merge`
  keeps existing files and only fills gaps; `skip` leaves them alone (and then
  the verification pass is skipped).
* **Theme** selects the Hexin Plymouth splash with `-R` (rebuilding the
  initramfs) when the theme is installed, and selects the Hexin SDDM greeter
  when `/usr/share/sddm/themes/hexin` and `sddm` are present. Both themes ship
  in the `hexin` package.

Run the backend on its own with `HEXIN_SIM=1` to preview every step without
touching the system (and `HEXIN_DUMMY_FAIL=1` to preview the failure screen).

stdout and stderr stream into the log pane. Optional control lines:
`::step <label>` and `::progress <0-100>`. Non-zero exit shows the failure screen.
The converter itself never changes the system.
