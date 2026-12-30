#!/usr/bin/env bash
# =====================================================================
#  hexin-install.sh — installation backend for hexin-installer
#
#  This is the only part of the installer that touches disks. The Go
#  front-end collects the answers and streams this script's output.
#
#  Contract
#    env  HEXIN_KEYMAP HEXIN_TZ HEXIN_LOCALE HEXIN_DESKTOP HEXIN_DISK
#         HEXIN_DISK_SERIAL HEXIN_DISK_BYTES HEXIN_HOST HEXIN_USER
#         HEXIN_SWAP_GIB HEXIN_LUKS HEXIN_SNAPSHOTS HEXIN_GPU HEXIN_AUR
#         HEXIN_USER_PASS_FILE HEXIN_LUKS_PASS_FILE
#         HEXIN_PAYLOAD_DIR | HEXIN_PAYLOAD_TAR
#         HEXIN_REPO_URL              (optional; the [hexin] pacman repo)
#         HEXIN_CONFIRM_ERASE=ERASE   (required unless HEXIN_DRY_RUN=1)
#    out  "::step <label>"       current phase
#         "::progress <0-100>"   progress bar
#         "::warn <message>"     non-fatal warning
#         "::error <message>"    reason the install failed
#         anything else          log pane
#    exit 0 = success, non-zero = failure
#
#  Safety
#    * UEFI + x86_64 only.
#    * Refuses without HEXIN_CONFIRM_ERASE=ERASE.
#    * Re-verifies the disk serial and size before erasing.
#    * Refuses a mounted disk and the live medium.
#    * A trap unmounts everything and closes LUKS on failure or Ctrl+C.
#
#  Test without touching a disk:
#    HEXIN_DRY_RUN=1 HEXIN_DISK=/dev/nvme0n1 HEXIN_HOST=hexin \
#      HEXIN_USER=hexin ./hexin-install.sh
# =====================================================================
set -Eeuo pipefail

ROOT="${HEXIN_ROOT:-/mnt}"
DRY="${HEXIN_DRY_RUN:-0}"

: "${HEXIN_DISK:?HEXIN_DISK not set}"
: "${HEXIN_HOST:?HEXIN_HOST not set}"
: "${HEXIN_USER:?HEXIN_USER not set}"

KEYMAP="${HEXIN_KEYMAP:-us}"
TZ_NAME="${HEXIN_TZ:-UTC}"
LOCALE="${HEXIN_LOCALE:-en_US.UTF-8}"
DESKTOP="${HEXIN_DESKTOP:-full}"
SWAP_GIB="${HEXIN_SWAP_GIB:-0}"
LUKS="${HEXIN_LUKS:-0}"
SNAPSHOTS="${HEXIN_SNAPSHOTS:-0}"
GPU="${HEXIN_GPU:-auto}"
AUR="${HEXIN_AUR:-0}"
CONFIRM="${HEXIN_CONFIRM_ERASE:-}"
PAYLOAD_DIR="${HEXIN_PAYLOAD_DIR:-}"
PAYLOAD_TAR="${HEXIN_PAYLOAD_TAR:-}"
EXTRA_PKGS="${HEXIN_EXTRA_PKGS:-}"
EXTRA_PKG_FILES="${HEXIN_EXTRA_PKG_FILES:-}"

# ISO convention: /run/hexin/payload (dotfiles) and /run/hexin/packages/*.pkg.tar.zst
# (hexin CLI + prebuilt AUR packages). A wrapper is not required.
if [ -z "$PAYLOAD_DIR" ] && [ -z "$PAYLOAD_TAR" ]; then
  for payload_candidate in /run/hexin/payload /usr/share/hexin/payload; do
    if [ -d "$payload_candidate" ]; then
      PAYLOAD_DIR="$payload_candidate"
      break
    fi
  done
fi
if [ -z "$EXTRA_PKG_FILES" ]; then
  shopt -s nullglob
  iso_pkgs=(/run/hexin/packages/*.pkg.tar.zst)
  shopt -u nullglob
  if [ "${#iso_pkgs[@]}" -gt 0 ]; then
    EXTRA_PKG_FILES="${iso_pkgs[*]}"
  fi
fi

MOUNTED=0
LUKS_OPEN=0
PAYLOAD_WORK=""

# ── output ────────────────────────────────────────────────────────────
LOG="${HEXIN_LOG:-/var/log/hexin-install.log}"
if ! touch "$LOG" 2>/dev/null; then
  LOG="${TMPDIR:-/tmp}/hexin-install.log"
fi

log() { printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$LOG" 2>/dev/null || true; }
step() {
  printf '::step %s\n' "$*"
  log "==> $*"
}
progress() { printf '::progress %s\n' "$1"; }
warn() {
  printf '::warn %s\n' "$*"
  log "WARN: $*"
}
die() {
  local msg="${1:-installation failed}"
  local code="${2:-1}"
  printf '::error %s\n' "$msg"
  log "ERROR: $msg"
  exit "$code"
}

# Run a command, echoing it first. Never runs in a dry run.
run() {
  printf '%s\n' "\$ $*"
  [ "$DRY" = 1 ] && return 0
  "$@"
}

cleanup() {
  local rc=$?
  trap - EXIT INT TERM
  set +e
  if [ "$MOUNTED" = 1 ]; then
    umount -R "$ROOT" 2>/dev/null
  fi
  if [ "$LUKS_OPEN" = 1 ] && [ -e /dev/mapper/cryptroot ]; then
    cryptsetup close cryptroot 2>/dev/null
  fi
  if [ -n "$PAYLOAD_WORK" ] && [ -d "$PAYLOAD_WORK" ]; then
    rm -rf -- "$PAYLOAD_WORK"
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

human_size() {
  local bytes="${1:-0}"
  if [ "$bytes" = "0" ]; then
    echo "unknown"
    return
  fi
  awk -v b="$bytes" 'BEGIN { split("B K M G T P", u, " "); i=1; while (b >= 1024 && i < 6) { b/=1024; i++ } printf "%.0f%s", b, u[i] }'
}

# ── preflight ─────────────────────────────────────────────────────────
step "Preflight"
progress 2

if [ "$DRY" != 1 ]; then
  [ "$(id -u)" -eq 0 ] || die "run the installer as root (or set HEXIN_DRY_RUN=1)" 10
  [ "$CONFIRM" = "ERASE" ] || die "refusing to erase $HEXIN_DISK without HEXIN_CONFIRM_ERASE=ERASE" 11
fi

if [ ! -d /sys/firmware/efi ]; then
  if [ "$DRY" = 1 ]; then warn "not booted in UEFI mode (dry run continues)"; else die "UEFI boot is required; BIOS is not supported yet" 12; fi
fi
if [ "$(uname -m)" != "x86_64" ]; then
  die "hexin supports x86_64 only (found $(uname -m))" 13
fi
if [ ! -f /etc/arch-release ]; then
  if [ "$DRY" = 1 ]; then warn "not an Arch environment (dry run continues)"; else die "this backend must run from an Arch live environment" 14; fi
fi

missing=()
for tool in sgdisk mkfs.fat mkfs.btrfs pacstrap arch-chroot genfstab blkid lsblk findmnt udevadm; do
  command -v "$tool" >/dev/null 2>&1 || missing+=("$tool")
done
if [ "$LUKS" = 1 ] && ! command -v cryptsetup >/dev/null 2>&1; then
  missing+=(cryptsetup)
fi
case "$PAYLOAD_TAR" in
  *.zst | *.tzst) command -v zstd >/dev/null 2>&1 || missing+=(zstd) ;;
esac
if [ "${#missing[@]}" -gt 0 ]; then
  if [ "$DRY" = 1 ]; then
    warn "missing tools (dry run continues): ${missing[*]}"
  else
    die "missing install tools: ${missing[*]}" 15
  fi
fi

case "$DESKTOP" in full | minimal | bare) ;; *) die "unknown desktop profile: $DESKTOP" 16 ;; esac
case "$GPU" in auto | intel | amd | nvidia | none) ;; *) die "unknown GPU profile: $GPU" 16 ;; esac
if [ -n "$EXTRA_PKG_FILES" ]; then
  # Fail before the disk is touched, not after.
  for pkgfile in $EXTRA_PKG_FILES; do
    [ -f "$pkgfile" ] || die "local package not found: $pkgfile" 19
  done
fi
if [ -n "$PAYLOAD_TAR" ]; then
  [ -f "$PAYLOAD_TAR" ] || die "payload tarball not found: $PAYLOAD_TAR" 19
  PAYLOAD_TAR="$(readlink -f -- "$PAYLOAD_TAR")"
fi
if [ -n "$PAYLOAD_DIR" ]; then
  PAYLOAD_DIR="$(readlink -f -- "$PAYLOAD_DIR" 2>/dev/null || printf '%s' "$PAYLOAD_DIR")"
  if [ ! -d "$PAYLOAD_DIR/config" ] && [ ! -d "$PAYLOAD_DIR/dotfiles/config" ]; then
    die "payload directory has no config/ tree: $PAYLOAD_DIR" 19
  fi
fi
if [ -n "$EXTRA_PKG_FILES" ]; then
  # Make the paths absolute so later chdir/chroot calls cannot lose them.
  resolved=""
  for pkgfile in $EXTRA_PKG_FILES; do
    resolved+=" $(readlink -f -- "$pkgfile")"
  done
  EXTRA_PKG_FILES="${resolved# }"
fi
[[ "$HEXIN_HOST" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || die "invalid hostname: $HEXIN_HOST" 17
[[ "$HEXIN_USER" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "invalid username: $HEXIN_USER" 17
[ "$HEXIN_USER" != "root" ] || die "the admin user cannot be root" 17
[ -e "/usr/share/zoneinfo/$TZ_NAME" ] || die "unknown timezone: $TZ_NAME" 18
if [ -f /usr/share/i18n/SUPPORTED ]; then
  if ! awk -v loc="$LOCALE" '$1 == loc { found = 1 } END { exit found ? 0 : 1 }' /usr/share/i18n/SUPPORTED; then
    die "unknown locale: $LOCALE" 18
  fi
fi
if command -v localectl >/dev/null 2>&1; then
  if ! localectl list-keymaps --no-pager 2>/dev/null | grep -x -- "$KEYMAP" >/dev/null; then
    die "unknown keyboard layout: $KEYMAP" 18
  fi
fi

# ── disk identity and safety ──────────────────────────────────────────
DISK="$HEXIN_DISK"
[ -b "$DISK" ] || die "not a block device: $DISK" 20

if [ -n "${HEXIN_DISK_SERIAL:-}" ]; then
  want="$(printf '%s' "$HEXIN_DISK_SERIAL" | tr -d '[:space:]')"
  have="$(lsblk -dno SERIAL "$DISK" 2>/dev/null | tr -d '[:space:]' || true)"
  if [ "$want" != "$have" ]; then
    die "disk identity changed: expected serial '$want', found '${have:-none}'" 21
  fi
fi
if [ -n "${HEXIN_DISK_BYTES:-}" ] && [ "$HEXIN_DISK_BYTES" != "0" ]; then
  have_bytes="$(blockdev --getsize64 "$DISK")"
  if [ "$have_bytes" != "$HEXIN_DISK_BYTES" ]; then
    die "disk size changed: expected $HEXIN_DISK_BYTES bytes, found $have_bytes" 21
  fi
fi

mounted="$(lsblk -rno MOUNTPOINT "$DISK" 2>/dev/null | tr -d '[:space:]' || true)"
if [ -n "$mounted" ]; then
  if [ "$DRY" = 1 ]; then
    warn "the target disk is mounted (dry run continues; a real install would refuse)"
  else
    die "refusing to erase a mounted disk: $DISK" 22
  fi
fi

rm_flag="$(lsblk -dno RM "$DISK" 2>/dev/null | tr -d '[:space:]' || true)"
if [ "$rm_flag" = "1" ]; then
  warn "the target is removable media"
fi

live_src="$(findmnt -n -o SOURCE /run/archiso/bootmnt 2>/dev/null || true)"
if [ -n "$live_src" ]; then
  live_disk="$(lsblk -no PKNAME "$live_src" 2>/dev/null | head -n1 | tr -d '[:space:]' || true)"
  if [ -n "$live_disk" ]; then live_disk="/dev/$live_disk"; else live_disk="$live_src"; fi
  if [ "$live_disk" = "$DISK" ]; then
    if [ "$DRY" = 1 ]; then warn "the target is the live medium (dry run continues)"; else die "refusing to install onto the live medium: $DISK" 23; fi
  fi
fi

if [ -d "$ROOT" ] && mountpoint -q "$ROOT" 2>/dev/null; then
  die "$ROOT is already mounted; unmount it first" 24
fi

if [[ "$DISK" =~ [0-9]$ ]]; then part_suffix="p"; else part_suffix=""; fi
ESP_PART="${DISK}${part_suffix}1"
ROOT_PART="${DISK}${part_suffix}2"

# ── secrets ───────────────────────────────────────────────────────────
read_secret() {
  local file="$1" value=""
  [ -n "$file" ] && [ -f "$file" ] || return 1
  IFS= read -r -d '' value <"$file" || true
  printf '%s' "$value"
}

USER_PASS=""
if [ -n "${HEXIN_USER_PASS_FILE:-}" ]; then
  USER_PASS="$(read_secret "$HEXIN_USER_PASS_FILE")" || die "cannot read the user password file" 30
elif [ -n "${HEXIN_PASS:-}" ]; then
  warn "HEXIN_PASS is set in the environment; prefer HEXIN_USER_PASS_FILE"
  USER_PASS="$HEXIN_PASS"
fi

LUKS_PASS=""
if [ "$LUKS" = 1 ]; then
  if [ -n "${HEXIN_LUKS_PASS_FILE:-}" ]; then
    LUKS_PASS="$(read_secret "$HEXIN_LUKS_PASS_FILE")" || die "cannot read the LUKS passphrase file" 30
  fi
fi

if [ "$DRY" != 1 ]; then
  [ -n "$USER_PASS" ] || die "no user password supplied" 31
  if [ "$LUKS" = 1 ] && [ -z "$LUKS_PASS" ]; then
    die "LUKS is enabled but no passphrase was supplied" 31
  fi
fi

# Shred the secrets as soon as they are in memory.
if [ "$DRY" != 1 ]; then
  for f in "${HEXIN_USER_PASS_FILE:-}" "${HEXIN_LUKS_PASS_FILE:-}"; do
    if [ -n "$f" ] && [ -f "$f" ]; then
      shred -u -- "$f" 2>/dev/null || rm -f -- "$f"
    fi
  done
  if [ -n "${HEXIN_SECRETS_DIR:-}" ]; then
    rmdir -- "$HEXIN_SECRETS_DIR" 2>/dev/null || true
  fi
fi

# ── dry run ───────────────────────────────────────────────────────────
if [ "$DRY" = 1 ]; then
  step "Dry run"
  printf 'disk        %s (%s, %s)\n' "$DISK" "$(human_size "${HEXIN_DISK_BYTES:-0}")" "${HEXIN_DISK_SERIAL:-no serial}"
  printf 'layout      ESP %s, root %s, btrfs @ @home @log @pkg%s\n' "$ESP_PART" "$ROOT_PART" "$([ "$SNAPSHOTS" = 1 ] && echo ' @snapshots')"
  printf 'encryption  %s\n' "$([ "$LUKS" = 1 ] && echo LUKS2 || echo off)"
  printf 'profile     %s, GPU %s, swap %s GiB, AUR %s\n' "$DESKTOP" "$GPU" "$SWAP_GIB" "$AUR"
  printf 'system      %s, %s, %s\n' "$KEYMAP" "$LOCALE" "$TZ_NAME"
  printf 'identity    %s@%s\n' "$HEXIN_USER" "$HEXIN_HOST"
  [ -n "$PAYLOAD_DIR" ] && printf 'payload     %s\n' "$PAYLOAD_DIR"
  [ -n "$PAYLOAD_TAR" ] && printf 'payload     %s\n' "$PAYLOAD_TAR"
  [ -n "$EXTRA_PKG_FILES" ] && printf 'local pkgs  %s\n' "$EXTRA_PKG_FILES"
  [ -n "$EXTRA_PKGS" ] && printf 'extra pkgs  %s\n' "$EXTRA_PKGS"
  progress 100
  step "Dry run complete"
  exit 0
fi

# ── partition ─────────────────────────────────────────────────────────
step "Partitioning $DISK"
progress 6
run sgdisk --zap-all "$DISK"
run sgdisk --clear \
  --new=1:0:+1G --typecode=1:ef00 --change-name=1:ESP \
  --new=2:0:0 --typecode=2:8300 --change-name=2:hexin \
  "$DISK"
if command -v partprobe >/dev/null 2>&1; then
  run partprobe "$DISK"
elif command -v partx >/dev/null 2>&1; then
  run partx -u "$DISK"
else
  run udevadm settle
fi

for _ in $(seq 1 25); do
  [ -b "$ESP_PART" ] && [ -b "$ROOT_PART" ] && break
  sleep 0.2
done
[ -b "$ESP_PART" ] || die "ESP partition did not appear: $ESP_PART" 40
[ -b "$ROOT_PART" ] || die "root partition did not appear: $ROOT_PART" 40

# ── LUKS ──────────────────────────────────────────────────────────────
CRYPT_DEV="$ROOT_PART"
if [ "$LUKS" = 1 ]; then
  step "Encrypting $ROOT_PART"
  progress 12
  printf '%s' "$LUKS_PASS" | run cryptsetup luksFormat --type luks2 --batch-mode --key-file - "$ROOT_PART"
  printf '%s' "$LUKS_PASS" | run cryptsetup open --key-file - "$ROOT_PART" cryptroot
  LUKS_OPEN=1
  CRYPT_DEV="/dev/mapper/cryptroot"
fi

# ── filesystems ───────────────────────────────────────────────────────
step "Creating the Btrfs layout"
progress 18
run mkdir -p "$ROOT"
run mkfs.fat -F32 -n ESP "$ESP_PART"
run mkfs.btrfs -f -L hexin "$CRYPT_DEV"
run mount "$CRYPT_DEV" "$ROOT"
for sub in @ @home @log @pkg; do
  run btrfs subvolume create "$ROOT/$sub"
done
if [ "$SNAPSHOTS" = 1 ]; then
  run btrfs subvolume create "$ROOT/@snapshots"
fi
run umount "$ROOT"

run mount -o compress=zstd:3,noatime,subvol=@ "$CRYPT_DEV" "$ROOT"
MOUNTED=1
run mkdir -p "$ROOT/home" "$ROOT/var/log" "$ROOT/var/cache/pacman/pkg" "$ROOT/.snapshots" "$ROOT/boot" "$ROOT/swap"
run mount -o compress=zstd:3,noatime,subvol=@home "$CRYPT_DEV" "$ROOT/home"
run mount -o compress=zstd:3,noatime,subvol=@log "$CRYPT_DEV" "$ROOT/var/log"
run mount -o compress=zstd:3,noatime,subvol=@pkg "$CRYPT_DEV" "$ROOT/var/cache/pacman/pkg"
if [ "$SNAPSHOTS" = 1 ]; then
  run mount -o compress=zstd:3,noatime,subvol=@snapshots "$CRYPT_DEV" "$ROOT/.snapshots"
fi
run mount "$ESP_PART" "$ROOT/boot"

if [ "$SWAP_GIB" -gt 0 ]; then
  step "Creating the swapfile"
  progress 22
  run btrfs filesystem mkswapfile --size "${SWAP_GIB}g" "$ROOT/swap/swapfile"
  run swapon "$ROOT/swap/swapfile"
fi

# ── packages ──────────────────────────────────────────────────────────
PKGS=(base linux linux-firmware btrfs-progs sudo nano man-db networkmanager)

case "$(grep -m1 '^vendor_id' /proc/cpuinfo 2>/dev/null | awk '{print $3}' || true)" in
  GenuineIntel) PKGS+=(intel-ucode) ;;
  AuthenticAMD) PKGS+=(amd-ucode) ;;
esac

if [ "$GPU" = "auto" ]; then
  if command -v lspci >/dev/null 2>&1; then
    if lspci | grep -i nvidia >/dev/null; then GPU=nvidia
    elif lspci | grep -Ei 'amd|ati' >/dev/null; then GPU=amd
    elif lspci | grep -i intel >/dev/null; then GPU=intel
    else GPU=none
    fi
  else
    GPU=none
  fi
fi

case "$GPU" in
  nvidia) PKGS+=(nvidia nvidia-utils nvidia-settings) ;;
  intel) PKGS+=(mesa vulkan-intel intel-media-driver) ;;
  amd) PKGS+=(mesa vulkan-radeon libva-mesa-driver) ;;
  none) PKGS+=(mesa vulkan-icd-loader) ;;
esac

SESSION=(
  pipewire pipewire-alsa pipewire-pulse wireplumber
  xdg-desktop-portal xdg-desktop-portal-gtk
  xdg-utils polkit gnome-keyring libnotify upower
  wl-clipboard cliphist brightnessctl grim slurp
  ttf-jetbrains-mono-nerd ttf-fantasque-nerd noto-fonts noto-fonts-emoji
  bluez bluez-utils pacman-contrib git
  quickshell matugen python lua ydotool kitty qt6ct
  cava plymouth
  sddm
)
case "${HEXIN_COMPOSITOR:-both}" in
  both)     SESSION+=(hyprland xdg-desktop-portal-hyprland hypridle hyprpolkitagent hyprsunset hyprpicker niri xwayland-satellite) ;;
  hyprland) SESSION+=(hyprland xdg-desktop-portal-hyprland hypridle hyprpolkitagent hyprsunset hyprpicker) ;;
  niri)     SESSION+=(niri xwayland-satellite) ;;
  *) die "unknown compositor selection: ${HEXIN_COMPOSITOR}" 16 ;;
esac
EXTRA=(nautilus pavucontrol spotify-launcher gpu-screen-recorder)

if [ "$DESKTOP" != "bare" ]; then
  PKGS+=("${SESSION[@]}")
  if [ "$DESKTOP" = "full" ]; then
    PKGS+=("${EXTRA[@]}")
  fi
fi
if [ "$SNAPSHOTS" = 1 ]; then
  PKGS+=(snapper snap-pac)
fi
if [ "$AUR" = 1 ]; then
  PKGS+=(base-devel)
fi

step "Installing the base system"
progress 28
printf '$ pacstrap -K %s %s\n' "$ROOT" "${PKGS[*]}"
pacstrap -K "$ROOT" "${PKGS[@]}"
progress 50

# Local packages shipped on the ISO (the hexin CLI, prebuilt AUR packages).
# Word splitting is intentional: these are space-separated lists.
if [ -n "$EXTRA_PKG_FILES" ]; then
  step "Installing local packages"
  printf '$ pacstrap -K -U %s %s\n' "$ROOT" "$EXTRA_PKG_FILES"
  # shellcheck disable=SC2086
  pacstrap -K -U "$ROOT" $EXTRA_PKG_FILES
fi
if [ -n "$EXTRA_PKGS" ]; then
  step "Installing extra packages"
  printf '$ pacstrap -K %s %s\n' "$ROOT" "$EXTRA_PKGS"
  # shellcheck disable=SC2086
  pacstrap -K "$ROOT" $EXTRA_PKGS
fi
progress 52

# ── fstab ─────────────────────────────────────────────────────────────
step "Writing fstab"
printf '$ genfstab -U %s > %s/etc/fstab\n' "$ROOT" "$ROOT"
: >"$ROOT/etc/fstab"
genfstab -U "$ROOT" >>"$ROOT/etc/fstab"
if [ "$SWAP_GIB" -gt 0 ] && ! grep -qE '[[:space:]]swap[[:space:]]' "$ROOT/etc/fstab"; then
  printf '/swap/swapfile none swap defaults 0 0\n' >>"$ROOT/etc/fstab"
fi
cp /etc/resolv.conf "$ROOT/etc/resolv.conf" 2>/dev/null || true
progress 56

# pacstrap does not copy the live pacman.conf into the new root, and pacman
# may skip installing its own config inside a --root transaction. Make sure
# the target has a working config and mirrorlist before it is used.
for f in etc/pacman.conf etc/pacman.d/mirrorlist; do
  if [ ! -e "$ROOT/$f" ] && [ -e "/$f" ]; then
    install -Dm644 "/$f" "$ROOT/$f"
    printf '  restored /%s from the live environment\n' "$f"
  fi
done

# Add the Hexin repository here so the CLI and the shipped configs stay
# upgradable with plain `pacman -Syu`.
HEXIN_REPO_URL="${HEXIN_REPO_URL:-https://raw.githubusercontent.com/Ilan98Dev/hexin-bin/repo/\$arch}"
if [ -f "$ROOT/etc/pacman.conf" ] && ! grep -qE '^[[:space:]]*\[hexin\][[:space:]]*$' "$ROOT/etc/pacman.conf"; then
  printf '\n[hexin]\nSigLevel = Optional TrustAll\nServer = %s\n' "$HEXIN_REPO_URL" >>"$ROOT/etc/pacman.conf"
  printf '  added the [hexin] repository to %s/etc/pacman.conf\n' "$ROOT"
fi

# The theme and the shipped configs live in the hexin package. Prefer a local
# package from the ISO, then fall back to the [hexin] repository.
if [ "$DESKTOP" != "bare" ]; then
  if arch-chroot "$ROOT" pacman -Q hexin >/dev/null 2>&1; then
    printf '  the hexin package is already installed\n'
  else
    step "Installing the Hexin package"
    if arch-chroot "$ROOT" pacman -Sy --noconfirm; then
      arch-chroot "$ROOT" pacman -S --needed --noconfirm hexin ||
        warn "could not install hexin from [hexin]; ship it as a local package"
    else
      warn "could not sync the target package databases; ship hexin as a local package"
    fi
  fi
fi

# ── chroot configuration ──────────────────────────────────────────────
step "Configuring the system"
progress 58

mkdir -p "$ROOT/root"
cat >"$ROOT/root/hexin-setup.sh" <<'CHROOT'
set -euo pipefail
warn() { echo "::warn $*" >&2; }

ln -sf "/usr/share/zoneinfo/${HEXIN_TZ}" /etc/localtime
hwclock --systohc || warn "could not write the hardware clock"

# Locale
if [ -f /etc/locale.gen ]; then
  if grep -qE "^#\s*${HEXIN_LOCALE}\s" /etc/locale.gen; then
    sed -i "s/^#\s*${HEXIN_LOCALE}\s.*/${HEXIN_LOCALE} UTF-8/" /etc/locale.gen
  elif ! grep -qE "^${HEXIN_LOCALE}\s" /etc/locale.gen; then
    printf '%s UTF-8\n' "$HEXIN_LOCALE" >>/etc/locale.gen
  fi
fi
locale-gen
printf 'LANG=%s\n' "$HEXIN_LOCALE" >/etc/locale.conf

# Console + hostname
printf 'KEYMAP=%s\n' "$HEXIN_KEYMAP" >/etc/vconsole.conf
printf '%s\n' "$HEXIN_HOST" >/etc/hostname
cat >/etc/hosts <<EOF
127.0.0.1   localhost
::1         localhost
127.0.1.1   ${HEXIN_HOST}.localdomain ${HEXIN_HOST}
EOF

# sudo for the wheel group
install -d -m 0755 /etc/sudoers.d
printf '%%wheel ALL=(ALL:ALL) ALL\n' >/etc/sudoers.d/10-wheel
chmod 0440 /etc/sudoers.d/10-wheel

# Admin user
if ! id -u "$HEXIN_USER" >/dev/null 2>&1; then
  useradd -m -G wheel,input -s /bin/bash "$HEXIN_USER"
fi

# ydotool needs /dev/uinput
printf 'uinput\n' >/etc/modules-load.d/uinput.conf

# Initramfs: btrfs module; encrypt hook when the root is encrypted
if [ -f /etc/mkinitcpio.conf ]; then
  if grep -q '^MODULES=' /etc/mkinitcpio.conf; then
    if ! grep -qE '^MODULES=\([^)]*\bbtrfs\b' /etc/mkinitcpio.conf; then
      # Keep whatever the package put there (e.g. NVIDIA modules) and append.
      sed -i -E 's/^MODULES=\(([^)]*)\)/MODULES=(\1 btrfs)/' /etc/mkinitcpio.conf
      sed -i 's/^MODULES=( /MODULES=(/' /etc/mkinitcpio.conf
    fi
  fi
  if [ -f /usr/lib/initcpio/install/plymouth ]; then
    if [ "$HEXIN_LUKS" = 1 ]; then
      sed -i 's/^HOOKS=.*/HOOKS=(base udev autodetect microcode modconf kms keyboard keymap consolefont plymouth block encrypt filesystems fsck)/' /etc/mkinitcpio.conf
    elif ! grep -qE '^HOOKS=\([^)]*\bplymouth\b' /etc/mkinitcpio.conf; then
      sed -i -E '/^HOOKS=\(/ s/\bfilesystems\b/plymouth filesystems/' /etc/mkinitcpio.conf
    fi
  elif [ "$HEXIN_LUKS" = 1 ]; then
    sed -i 's/^HOOKS=.*/HOOKS=(base udev autodetect microcode modconf kms keyboard keymap consolefont block encrypt filesystems fsck)/' /etc/mkinitcpio.conf
  fi
fi
if [ -f /usr/share/plymouth/themes/hexin/hexin.plymouth ]; then
  plymouth-set-default-theme hexin || warn "could not select the Hexin Plymouth theme"
fi
mkinitcpio -P

# Bootloader
if [ -d /sys/firmware/efi/efivars ]; then
  bootctl install
else
  warn "efivars are unavailable; installing systemd-boot without EFI variables"
  bootctl --no-variables install
fi
install -d -m 0755 /boot/loader/entries
cat >/boot/loader/loader.conf <<EOF
default  hexin.conf
timeout  3
editor   0
EOF

UCODE=""
for f in /boot/intel-ucode.img /boot/amd-ucode.img; do
  if [ -f "$f" ]; then
    UCODE="$(basename "$f")"
    break
  fi
done

SPLASH=""
if [ -f /usr/lib/initcpio/install/plymouth ]; then
  SPLASH=" splash"
fi

if [ "$HEXIN_LUKS" = 1 ]; then
  OPTIONS="cryptdevice=UUID=${HEXIN_LUKS_UUID}:cryptroot root=/dev/mapper/cryptroot rw rootflags=subvol=@ quiet${SPLASH} loglevel=3"
else
  OPTIONS="root=UUID=${HEXIN_ROOT_UUID} rw rootflags=subvol=@ quiet${SPLASH} loglevel=3"
fi

{
  printf 'title   Hexin\n'
  printf 'linux   /vmlinuz-linux\n'
  if [ -n "$UCODE" ]; then printf 'initrd  /%s\n' "$UCODE"; fi
  printf 'initrd  /initramfs-linux.img\n'
  printf 'options %s\n' "$OPTIONS"
} >/boot/loader/entries/hexin.conf

# Services
systemctl enable NetworkManager.service || warn "could not enable NetworkManager"
systemctl enable bluetooth.service || warn "could not enable bluetooth"
systemctl enable fstrim.timer || warn "could not enable fstrim.timer"

if [ "$HEXIN_DESKTOP" != "bare" ]; then
  install -d -m 0755 /etc/sddm.conf.d
  if [ -d /usr/share/sddm/themes/hexin ]; then
    printf '[Theme]\nCurrent=hexin\n' >/etc/sddm.conf.d/hexin-theme.conf
  else
    warn "the Hexin SDDM theme is missing; SDDM will use its default theme"
  fi
  systemctl enable sddm.service || warn "could not enable sddm"
fi

# ydotool user unit: systemctl --user does not work in a chroot
USER_HOME="/home/${HEXIN_USER}"
if [ -f /usr/lib/systemd/user/ydotool.service ]; then
  install -d -m 0755 "$USER_HOME/.config/systemd/user/default.target.wants"
  ln -sf /usr/lib/systemd/user/ydotool.service "$USER_HOME/.config/systemd/user/default.target.wants/ydotool.service"
fi

# snapper is best effort: the .snapshots subvolume already exists (it is a
# separate subvolume mounted there), so create-config cannot create it. Keep
# snapper local (there is no dbus in the chroot); when .snapshots is already
# mounted, use snapper's default template, which snapshots the root subvolume.
if [ "$HEXIN_SNAPSHOTS" = 1 ] && command -v snapper >/dev/null 2>&1; then
  if mountpoint -q /.snapshots && [ -f /usr/share/snapper/config-templates/default ]; then
    install -d -m 0755 /etc/snapper/configs
    install -m 0644 /usr/share/snapper/config-templates/default /etc/snapper/configs/root
  else
    snapper --no-dbus -c root create-config / || warn "could not create the snapper config"
  fi
fi
CHROOT
chmod 0700 "$ROOT/root/hexin-setup.sh"

ROOT_UUID="$(blkid -s UUID -o value "$CRYPT_DEV")"
[ -n "$ROOT_UUID" ] || die "could not read the root filesystem UUID" 50
LUKS_UUID=""
if [ "$LUKS" = 1 ]; then
  LUKS_UUID="$(blkid -s UUID -o value "$ROOT_PART")"
  [ -n "$LUKS_UUID" ] || die "could not read the LUKS UUID" 50
fi

arch-chroot "$ROOT" env \
  HEXIN_KEYMAP="$KEYMAP" HEXIN_TZ="$TZ_NAME" HEXIN_LOCALE="$LOCALE" \
  HEXIN_HOST="$HEXIN_HOST" HEXIN_USER="$HEXIN_USER" \
  HEXIN_DESKTOP="$DESKTOP" HEXIN_LUKS="$LUKS" HEXIN_SNAPSHOTS="$SNAPSHOTS" \
  HEXIN_ROOT_UUID="$ROOT_UUID" HEXIN_LUKS_UUID="$LUKS_UUID" \
  /bin/bash /root/hexin-setup.sh
rm -f "$ROOT/root/hexin-setup.sh"
progress 72

printf '%s\n' '$ chpasswd  (password supplied on stdin)'
printf '%s:%s\n' "$HEXIN_USER" "$USER_PASS" | arch-chroot "$ROOT" chpasswd
printf '%s\n' '$ passwd -l root'
arch-chroot "$ROOT" passwd -l root >/dev/null 2>&1 || warn "could not lock the root account"

# ── dotfiles ──────────────────────────────────────────────────────────
step "Installing the Hexin desktop"
progress 74

if [ -n "$PAYLOAD_TAR" ] && [ -f "$PAYLOAD_TAR" ]; then
  printf '$ tar -xf %s\n' "$PAYLOAD_TAR"
  PAYLOAD_WORK="$(mktemp -d)"
  case "$PAYLOAD_TAR" in
    *.zst | *.tzst) tar --zstd -xf "$PAYLOAD_TAR" -C "$PAYLOAD_WORK" ;;
    *) tar -xf "$PAYLOAD_TAR" -C "$PAYLOAD_WORK" ;;
  esac
  if [ -d "$PAYLOAD_WORK/dotfiles/config" ]; then
    PAYLOAD_DIR="$PAYLOAD_WORK/dotfiles"
  elif [ -d "$PAYLOAD_WORK/config" ]; then
    PAYLOAD_DIR="$PAYLOAD_WORK"
  else
    warn "the payload tarball has no config/ directory"
  fi
fi

if [ -n "$PAYLOAD_DIR" ]; then
  if [ -d "$PAYLOAD_DIR/dotfiles/config" ]; then
    PAYLOAD_DIR="$PAYLOAD_DIR/dotfiles"
  fi
  if [ ! -d "$PAYLOAD_DIR/config" ]; then
    die "payload directory has no config/ tree: $PAYLOAD_DIR" 60
  fi

  printf '$ install the config tree into /home/%s/.config\n' "$HEXIN_USER"
  install -d -m 0755 "$ROOT/home/$HEXIN_USER/.config" "$ROOT/home/$HEXIN_USER/.local/bin"
  cp -a "$PAYLOAD_DIR/config/." "$ROOT/home/$HEXIN_USER/.config/"
  if [ -d "$PAYLOAD_DIR/bin" ]; then
    cp -a "$PAYLOAD_DIR/bin/." "$ROOT/home/$HEXIN_USER/.local/bin/"
    find "$ROOT/home/$HEXIN_USER/.local/bin" -type f -exec chmod 0755 {} +
  fi

  # Hyprland prefers hyprland.conf over hyprland.lua; never leave a dead one.
  HYPR="$ROOT/home/$HEXIN_USER/.config/hypr"
  if [ -f "$HYPR/hyprland.conf" ] && [ -f "$HYPR/hyprland.lua" ]; then
    mv "$HYPR/hyprland.conf" "$HYPR/hyprland.conf.hexin-backup"
    warn "moved hyprland.conf aside (Hexin uses hyprland.lua)"
  fi
elif [ -d "$ROOT/usr/share/hexin/configs" ] && [ "$DESKTOP" != "bare" ]; then
  if arch-chroot "$ROOT" /bin/bash -c 'command -v hexin' >/dev/null 2>&1; then
    printf '$ hexin materialize --src /usr/share/hexin/configs\n'
    arch-chroot "$ROOT" env HOME="/home/$HEXIN_USER" \
      hexin materialize --force --no-reload \
      --src /usr/share/hexin/configs --bin-src /usr/share/hexin/bin ||
      warn "hexin materialize failed; run it again after the first boot"
  else
    warn "the hexin package is not installed in the target, so its configs were not materialized"
    warn "add the hexin package with HEXIN_EXTRA_PKGS or HEXIN_EXTRA_PKG_FILES"
  fi
elif [ "$DESKTOP" != "bare" ]; then
  warn "no dotfiles payload found; the desktop packages are installed but the Hexin configs are not"
  warn "set HEXIN_PAYLOAD_DIR (a directory with config/ and bin/) or HEXIN_PAYLOAD_TAR"
fi

if [ "$DESKTOP" != "bare" ]; then
  # kitty only reads the generated palette when its config includes it.
  KITTY="$ROOT/home/$HEXIN_USER/.config/kitty"
  install -d -m 0755 "$KITTY"
  if [ ! -f "$KITTY/kitty.conf" ]; then
    printf '# Generated by the Hexin installer\ninclude hexin-theme.conf\n' >"$KITTY/kitty.conf"
  elif ! grep -qE '^[[:space:]]*include[[:space:]]+hexin-theme' "$KITTY/kitty.conf"; then
    printf '\n# Hexin palette\ninclude hexin-theme.conf\n' >>"$KITTY/kitty.conf"
  fi

  install -d -m 0755 \
    "$ROOT/home/$HEXIN_USER/.local/state/hexin" \
    "$ROOT/home/$HEXIN_USER/.local/state/quickshell/user/generated" \
    "$ROOT/home/$HEXIN_USER/.config/gtk-3.0" \
    "$ROOT/home/$HEXIN_USER/.config/gtk-4.0"

  if [ "$GPU" = "nvidia" ]; then
    envfile="$ROOT/home/$HEXIN_USER/.config/hypr/hexin/30-environment.lua"
    if [ -f "$envfile" ] && grep -q 'AQ_NO_MODIFIERS' "$envfile"; then
      warn "the desktop config sets AQ_NO_MODIFIERS (Intel-only); review it on NVIDIA"
    fi
  fi
fi

# Resolve the numeric IDs inside the target: the live environment does not
# know the new user, so `chown name:name` would fail here.
USER_UID="$(arch-chroot "$ROOT" id -u "$HEXIN_USER")" ||
  die "could not read the uid of $HEXIN_USER" 60
USER_GID="$(arch-chroot "$ROOT" id -g "$HEXIN_USER")" ||
  die "could not read the gid of $HEXIN_USER" 60
chown -R "$USER_UID:$USER_GID" "$ROOT/home/$HEXIN_USER"

# ── AUR ───────────────────────────────────────────────────────────────
if [ "$AUR" = 1 ]; then
  step "Checking AUR extras"

  # The names these packages take differ between AUR and prebuilt packages.
  aur_names=(zen-browser-bin bibata-cursor-theme-bin adw-gtk3 otf-departure-mono)
  aur_pats=('^zen-browser(-bin)?$' '^bibata-cursor-theme(-bin)?$' '^adw-gtk3(-theme)?$' '^otf-departure-mono(-nerd)?$')
  installed="$(arch-chroot "$ROOT" pacman -Qq 2>/dev/null || true)"
  missing=()
  for i in "${!aur_names[@]}"; do
    if ! printf '%s\n' "$installed" | grep -qE -- "${aur_pats[$i]}"; then
      missing+=("${aur_names[$i]}")
    fi
  done

  if [ "${#missing[@]}" -eq 0 ]; then
    printf 'AUR extras are already installed%s\n' "$([ -n "$EXTRA_PKG_FILES" ] && echo ' (local packages)' || true)"
  else
    helper=""
    for h in yay paru; do
      if arch-chroot "$ROOT" /bin/bash -c "command -v $h" >/dev/null 2>&1; then
        helper="$h"
        break
      fi
    done
    if [ -n "$helper" ]; then
      printf '$ %s -S --needed --noconfirm %s\n' "$helper" "${missing[*]}"
      arch-chroot "$ROOT" su -l "$HEXIN_USER" -c \
        "$helper -S --needed --noconfirm ${missing[*]}" ||
        warn "AUR package installation failed; install ${missing[*]} after the first boot"
    else
      warn "AUR requested but these are not installed: ${missing[*]}"
      warn "ship them as prebuilt packages on the ISO (HEXIN_EXTRA_PKG_FILES)"
    fi
  fi
fi

# ── finish ────────────────────────────────────────────────────────────
step "Finishing up"
progress 94
cp "$LOG" "$ROOT/var/log/hexin-install.log" 2>/dev/null || true

# pacstrap/pacman-key start a gpg-agent whose home is inside the target, and
# it keeps files open there, which would block the final unmount.
if command -v gpgconf >/dev/null 2>&1; then
  gpgconf --homedir "$ROOT/etc/pacman.d/gnupg" --kill gpg-agent 2>/dev/null || true
fi

if [ "$SWAP_GIB" -gt 0 ]; then
  swapoff "$ROOT/swap/swapfile" 2>/dev/null || true
fi
sync
umount -R "$ROOT"
MOUNTED=0
if [ "$LUKS_OPEN" = 1 ]; then
  cryptsetup close cryptroot
  LUKS_OPEN=0
fi

progress 100
step "Installation complete"
printf 'Hexin is installed on %s.\n' "$DISK"
printf 'Remove the installation media, then reboot.\n'
