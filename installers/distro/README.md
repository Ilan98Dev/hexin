# hexin-installer

Terminal installer for **Hexin** (Arch-based · Hyprland + Quickshell · HexinAgent).
Built with Bubble Tea v2, Lip Gloss v2, `sahilm/fuzzy` and `harmonica`.

The Go program is the front-end. The disk work lives in `hexin-install.sh`,
which is embedded into the binary at build time.

## Build & run

    go mod tidy
    go build -o hexin-installer .
    ./hexin-installer --sim                     # safe UI preview, nothing is written
    HEXIN_SIM_FAIL=1 ./hexin-installer --sim    # preview the failure screen
    ./hexin-installer                           # runs the embedded backend
    ./hexin-installer --print-backend > /tmp/hexin-install.sh   # inspect the backend

`HEXIN_BACKEND=/path/to/hexin-install.sh` points the front-end at a backend that
does not sit beside the binary (useful while developing the script). Otherwise
the binary is self-contained; the ISO only needs `hexin-installer` plus its
payload.

## Wizard

1. Keyboard layout, timezone, locale
2. Target disk
3. Btrfs layout: swapfile, LUKS2, `@snapshots`
4. LUKS passphrase (only when encryption is on)
5. Graphics driver (auto / Intel / AMD / NVIDIA / none)
6. Extras (AUR packages)
7. Hostname, admin user, password
8. Review, then type `ERASE` to confirm

The installer always installs the full Hexin desktop. The backend still accepts
`HEXIN_DESKTOP=minimal|bare` when run by hand, but the front-end never sets it.

Desktop installs include `plymouth` and `sddm`. After `pacstrap` the backend
adds the `[hexin]` repository to the target (copying the live `pacman.conf`
first when the target lacks one), installs the `hexin` package when possible,
selects `/usr/share/plymouth/themes/hexin` before generating the initramfs,
writes the Hexin SDDM theme selection when the theme is present, and adds
`splash` to the kernel command line when the Plymouth hook is present. Pass the
package with `HEXIN_EXTRA_PKG_FILES` or `HEXIN_EXTRA_PKGS=hexin` if your ISO is
offline.

The disk step shows the model, serial and flags (`LIVE MEDIA`, `removable`,
`mounted`). A real install refuses the live medium and mounted disks.

## Backend contract (`hexin-install.sh`)

Run directly if executable, otherwise via `bash`.

    HEXIN_KEYMAP       console keymap (e.g. us)
    HEXIN_TZ           timezone (e.g. Europe/Berlin)
    HEXIN_LOCALE       locale (e.g. en_US.UTF-8)
    HEXIN_DISK         whole disk, e.g. /dev/nvme0n1
    HEXIN_DISK_SERIAL  serial to re-verify before erasing
    HEXIN_DISK_BYTES   size in bytes to re-verify
    HEXIN_HOST         hostname
    HEXIN_USER         admin user (wheel + input)
    HEXIN_SWAP_GIB     0 disables the swapfile
    HEXIN_LUKS         0/1
    HEXIN_SNAPSHOTS    0/1
    HEXIN_GPU          auto | intel | amd | nvidia | none
    HEXIN_AUR          0/1
    HEXIN_USER_PASS_FILE   path to a 0600 file containing the user password
    HEXIN_LUKS_PASS_FILE   path to a 0600 file containing the LUKS passphrase
    HEXIN_SECRETS_DIR      private directory the front-end created (removed after)
    HEXIN_CONFIRM_ERASE=ERASE   required for a real install
    HEXIN_PAYLOAD_DIR  directory with config/ and bin/ to install as the dotfiles
    HEXIN_PAYLOAD_TAR  optional .tar (or .tar.zst) with config/ and bin/
    HEXIN_EXTRA_PKGS       space-separated repo packages, e.g. "hexin"
    HEXIN_EXTRA_PKG_FILES  space-separated local .pkg.tar.zst paths (prebuilt AUR)
    HEXIN_DRY_RUN=1    validate and print the plan, change nothing
    HEXIN_LOG          log path (default /var/log/hexin-install.log)
    HEXIN_ROOT         mount point (default /mnt)

Passwords are never placed in the environment. The front-end writes them to a
private directory with mode `0700`/`0600`; the backend reads and shreds them at
startup. `HEXIN_PASS` is still accepted for manual testing but prints a warning.

### Control lines

    ::step <label>       current phase
    ::progress <0-100>   progress bar
    ::warn <message>     non-fatal warning
    ::error <message>    reason the install failed

Anything else is shown in the log pane (ANSI stripped, password masked). A
non-zero exit shows the failure screen; `::error` supplies the sentence shown.
Ctrl+C during install cancels the backend, whose trap unmounts everything and
closes LUKS.

### What the backend does

Preflight (UEFI, x86_64, Arch, tools, disk identity) → GPT with a 1 GiB ESP →
optional LUKS2 → `mkfs.fat` + `mkfs.btrfs` + `@ @home @log @pkg` (`@snapshots`) →
mounts + swapfile → `pacstrap` → `genfstab` → add `[hexin]` and install the
`hexin` package → `arch-chroot` (locale, keymap, hostname, user, sudo,
`mkinitcpio`, systemd-boot, services, SDDM) → dotfiles → cleanup. The trap
unmounts on failure or cancellation. `bootctl install` uses `--no-variables`
when efivars are unavailable (containers and offline builds).

The dotfiles come from `HEXIN_PAYLOAD_DIR`/`HEXIN_PAYLOAD_TAR` when set.
Otherwise the backend uses the `hexin` package's `/usr/share/hexin/configs`
via `hexin materialize --force --no-reload`. If neither exists, the packages
are installed and a warning explains that the desktop configs are missing.

Local packages can be pulled in with `HEXIN_EXTRA_PKGS` (repo names) and
`HEXIN_EXTRA_PKG_FILES` (paths to `.pkg.tar.zst`). The latter installs through
`pacstrap -U`, so an offline ISO can ship `hexin` and the prebuilt AUR packages
without a helper. The same files are auto-detected in
`/run/hexin/packages/*.pkg.tar.zst`. The backend checks every listed file before
it touches the disk.

### ISO conventions

The backend looks in two places before falling back to env vars, so the ISO
needs no wrapper script:

    /run/hexin/payload/           # same layout as HEXIN_PAYLOAD_DIR
    /run/hexin/packages/*.pkg.tar.zst   # hexin CLI and prebuilt AUR packages

Environment variables still take precedence. Any other `HEXIN_*` variable set
when the front-end starts is inherited by the backend unchanged.

Payload layout:

    payload/
      config/        mirrors ~/.config  (hypr/, quickshell/, hexin/, kitty/, ...)
      bin/           copied to ~/.local/bin and made executable

## Testing

`--sim` only exercises the UI. A real test needs a VM: create a disk, boot the
ISO with OVMF, install to the virtual disk, then reboot and check SDDM →
Hyprland → bar → theme → audio/network. Never run the real backend against the
host disk.

On a machine that is not the live ISO, a non-destructive backend check is:

    HEXIN_DRY_RUN=1 HEXIN_DISK=/dev/nvme0n1 HEXIN_HOST=hexin HEXIN_USER=hexin \
      ./hexin-installer --print-backend > /tmp/hexin-install.sh
    HEXIN_DRY_RUN=1 HEXIN_DISK=/dev/nvme0n1 HEXIN_HOST=hexin HEXIN_USER=hexin \
      bash /tmp/hexin-install.sh

The real backend (partitioning, Btrfs layout, swapfile, pacstrap, chroot setup
and unmount) can be exercised in a privileged Docker container with a loop
disk, never touching host block devices. Build the local package first, then:

    ./scripts/build-package.sh
    ./tests/distro-install-docker.sh                    # auto: quick if cached

The first run performs a real `pacstrap` and saves the freshly pacstrapped
rootfs in the Docker volume `hexin-distro-test-cache` (alongside its pacman
package cache). Later runs restore that snapshot instead of reinstalling all
packages. Use `HEXIN_TEST_MODE=full` to refresh the snapshot and
`HEXIN_TEST_MODE=quick` to require it; `HEXIN_TEST_VOLUME=name` selects another
cache volume.

## Packaging (left to the ISO maintainer)

The installer expects the ISO to provide:

- `sgdisk`, `dosfstools`, `btrfs-progs`, `cryptsetup`, `arch-install-scripts`,
  `parted` (`partprobe`; `partx` from util-linux is the fallback), `pacman`,
  `networkmanager`/`iwd`, and `git`
- this single self-contained binary (the backend is embedded); extract it with
  `--print-backend` if you prefer to ship the script separately
- a dotfiles payload (`HEXIN_PAYLOAD_DIR`/`HEXIN_PAYLOAD_TAR`) or the `hexin`
  package with `/usr/share/hexin/configs`. The package is enough; the backend
  materializes it in the chroot.
- optionally prebuilt AUR packages (zen-browser, Bibata cursor, adw-gtk3) and a
  local `hexin` package for offline installs

The backend writes the Hexin package repository into the installed system's
`/etc/pacman.conf`, so upgrades work without a reinstall:

    [hexin]
    SigLevel = Optional TrustAll
    Server = https://raw.githubusercontent.com/Ilan98Dev/hexin-bin/repo/$arch

Override the server with `HEXIN_REPO_URL` when the ISO mirrors the repo
locally. `pacstrap` does not copy the live ISO's `pacman.conf`, so this step is
required even when the ISO already has the section.

The dotfiles tree must use the `hexin` names before it is packaged; the backend
copies the tree as-is and does not rewrite paths.
