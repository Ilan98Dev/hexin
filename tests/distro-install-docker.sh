#!/usr/bin/env bash
# Full-disk installer backend test inside a privileged Arch container.
#
#   ./tests/distro-install-docker.sh                     # auto: quick if cached
#   HEXIN_TEST_MODE=full ./tests/distro-install-docker.sh
#   HEXIN_TEST_MODE=quick ./tests/distro-install-docker.sh
#
# The container gets a fake UEFI, a loop disk and the newest local hexin
# package. A persistent Docker volume (hexin-distro-test-cache) holds both the
# pacman package cache and a snapshot of the freshly pacstrapped rootfs, so
# later runs restore that snapshot instead of reinstalling all packages. The
# first run, or HEXIN_TEST_MODE=full, performs a real pacstrap and refreshes
# the snapshot. Use HEXIN_TEST_VOLUME=name to use a different cache volume.
set -euo pipefail

if [ "${HEXIN_TEST_CONTAINER:-0}" != 1 ]; then
  ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
  SELF="$(readlink -f -- "${BASH_SOURCE[0]}")"
  command -v docker >/dev/null 2>&1 || { echo "docker not found" >&2; exit 1; }
  pkg="$(find "$ROOT/hexin-bin/hexin-build" -maxdepth 1 -name 'hexin-*.pkg.tar.zst' \
    -printf '%T@ %f\n' 2>/dev/null | sort -nr | head -n1 | cut -d' ' -f2-)"
  [ -n "$pkg" ] || { echo "build a package first: ./scripts/build-package.sh" >&2; exit 1; }
  volume="${HEXIN_TEST_VOLUME:-hexin-distro-test-cache}"
  docker volume create "$volume" >/dev/null
  exec docker run --rm --privileged --name "hexin-distro-test-$$" \
    -e HEXIN_TEST_CONTAINER=1 \
    -e "HEXIN_TEST_MODE=${HEXIN_TEST_MODE:-auto}" \
    -e "HEXIN_TEST_PACKAGE=$pkg" \
    -v "$volume:/cache" \
    -v "$SELF:/test.sh:ro" \
    -v "$ROOT/installers/distro/hexin-install.sh:/backend.sh:ro" \
    -v "$ROOT/hexin-bin/hexin-build:/run/hexin/packages:ro" \
    archlinux:latest bash /test.sh
fi

# ── container side ────────────────────────────────────────────────────
MODE="${HEXIN_TEST_MODE:-auto}"
export HEXIN_EXTRA_PKG_FILES="/run/hexin/packages/${HEXIN_TEST_PACKAGE:?missing package}"

echo "== tools"
mkdir -p /cache/pkg
mount --bind /cache/pkg /var/cache/pacman/pkg
cat >/etc/pacman.d/mirrorlist <<'MIRRORS'
Server = https://mirror.osbeck.com/archlinux/$repo/os/$arch
Server = https://archlinux.uk.mirror.allworldit.com/archlinux/$repo/os/$arch
Server = https://geo.mirror.pkgbuild.com/$repo/os/$arch
MIRRORS
sed -i '/^\[options\]/a DisableDownloadTimeout' /etc/pacman.conf
sed -i 's/^#\?ParallelDownloads = .*/ParallelDownloads = 10/' /etc/pacman.conf
pacman -Syu --noconfirm --needed \
  arch-install-scripts btrfs-progs dosfstools gptfdisk psmisc zstd pciutils >/dev/null

echo "== container stubs"
cat >/usr/local/bin/partprobe <<'EOS'
#!/bin/sh
dev="$1"
name="$(basename "$dev")"
for d in /sys/class/block/"${name}"p*; do
  [ -e "$d/dev" ] || continue
  node="/dev/$(basename "$d")"
  majmin="$(cat "$d/dev")"
  rm -f "$node"
  mknod "$node" b "${majmin%:*}" "${majmin#*:}"
done
EOS
chmod 0755 /usr/local/bin/partprobe
# The container has no systemd/localectl; keep the backend's keymap check
# deterministic if a future base image grows localectl.
if command -v localectl >/dev/null 2>&1; then
  cat >/usr/local/bin/localectl <<'EOS'
#!/bin/sh
[ "$1" = list-keymaps ] && { echo us; exit 0; }
exit 0
EOS
  chmod 0755 /usr/local/bin/localectl
fi

echo "== fake UEFI + loop disk"
mount -t tmpfs tmpfs /sys/firmware
mkdir -p /sys/firmware/efi
truncate -s 20G /tmp/hexin-disk.img
DISK=""
for n in 5 6 7 8 10 11 12 13 14 15 16 17 18 19 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40; do
  mknod "/dev/loop$n" b 7 "$n" 2>/dev/null || true
  if losetup -P "/dev/loop$n" /tmp/hexin-disk.img 2>/dev/null; then
    DISK="/dev/loop$n"
    break
  fi
done
[ -n "$DISK" ] || { echo "no free loop device"; exit 1; }
echo "disk=$DISK"

echo "== cache mode"
PKG_INFO="$(sha256sum "$HEXIN_EXTRA_PKG_FILES" | cut -d' ' -f1):$(basename "$HEXIN_EXTRA_PKG_FILES")"
CACHE_KEY="$(printf '%s|%s|%s|%s\n' minimal none 2 "$PKG_INFO" | sha256sum | cut -d' ' -f1)"
printf '%s\n' "$CACHE_KEY" >/run/hexin-cache-key
have_cache=0
if [ -s /cache/rootfs.tar.zst ] && [ -s /cache/boot.tar.zst ] &&
   [ "$(cat /cache/rootfs.key 2>/dev/null || true)" = "$CACHE_KEY" ]; then
  have_cache=1
fi
if [ "$MODE" = auto ]; then
  if [ "$have_cache" = 1 ]; then MODE=quick; else MODE=full; fi
fi
if [ "$MODE" = quick ] && [ "$have_cache" != 1 ]; then
  echo "quick mode requested but the rootfs cache is missing or stale" >&2
  exit 2
fi
echo "mode=$MODE cache=$have_cache key=$CACHE_KEY"

if [ "$MODE" = full ]; then
  cat >/usr/local/bin/pacstrap <<'EOS'
#!/bin/bash
set -euo pipefail
is_local=0
root=""
for a in "$@"; do
  case "$a" in
    -U) is_local=1 ;;
    -*) ;;
    *) [ -z "$root" ] && root="$a" ;;
  esac
done
set +e
/usr/bin/pacstrap -c "$@"
rc=$?
set -e
if [ "$rc" -eq 0 ] && [ "$is_local" = 1 ] && [ -n "$root" ]; then
  # Snapshot the freshly pacstrapped rootfs (before the backend writes fstab,
  # configures the chroot or installs dotfiles) for fast subsequent runs.
  {
    tmp="/cache/rootfs.tar.zst.tmp"
    boottmp="/cache/boot.tar.zst.tmp"
    rm -f "$tmp" "$boottmp"
    tar --xattrs --xattrs-include='*' --acls --numeric-owner \
      --use-compress-program='zstd -1 -T0' \
      --exclude='./boot' --exclude='./boot/*' \
      --exclude='./swap' --exclude='./swap/*' \
      --exclude='./proc/*' --exclude='./sys/*' --exclude='./dev/*' \
      --exclude='./run/*' --exclude='./tmp/*' \
      --exclude='./var/cache/pacman/pkg/*' \
      -cf "$tmp" -C "$root" .
    tar --numeric-owner --use-compress-program='zstd -1 -T0' \
      -cf "$boottmp" -C "$root/boot" .
    sync
    mv -f "$tmp" /cache/rootfs.tar.zst
    mv -f "$boottmp" /cache/boot.tar.zst
    cp -f /run/hexin-cache-key /cache/rootfs.key
    echo "saved rootfs cache" >>/tmp/cache-save.log
  } || echo "cache save failed" >>/tmp/cache-save.log
fi
exit "$rc"
EOS
else
  cat >/usr/local/bin/pacstrap <<'EOS'
#!/bin/bash
# Restore the cached post-pacstrap rootfs once. Later pacstrap calls (local
# packages) are no-ops because the cached rootfs already has them installed.
set -euo pipefail
if [ -e /run/hexin-cache-restored ]; then exit 0; fi
root=""
skip=0
for a in "$@"; do
  if [ "$skip" = 1 ]; then skip=0; continue; fi
  case "$a" in
    -C) skip=1 ;;
    -*) ;;
    *) [ -z "$root" ] && root="$a" ;;
  esac
done
[ -n "$root" ] && [ -d "$root" ] || { echo "cache pacstrap: no root" >&2; exit 1; }
tar --xattrs --xattrs-include='*' --acls --numeric-owner \
  --use-compress-program='zstd -d -T0' \
  -xpf /cache/rootfs.tar.zst -C "$root"
tar --numeric-owner --no-same-owner --no-same-permissions \
  --use-compress-program='zstd -d -T0' \
  -xpf /cache/boot.tar.zst -C "$root/boot"
touch /run/hexin-cache-restored
EOS
fi
chmod 0755 /usr/local/bin/pacstrap

echo "== run backend"
mkdir -p /run/hexin/packages
printf 'testpass\n' >/tmp/hexin-user-pass
chmod 0600 /tmp/hexin-user-pass
export HEXIN_DISK="$DISK"
export HEXIN_HOST=hexin
export HEXIN_USER=hexin
export HEXIN_USER_PASS_FILE=/tmp/hexin-user-pass
export HEXIN_TZ=UTC
export HEXIN_LOCALE=en_US.UTF-8
export HEXIN_KEYMAP=us
export HEXIN_DESKTOP=minimal
export HEXIN_GPU=none
export HEXIN_SNAPSHOTS=1
export HEXIN_SWAP_GIB=2
export HEXIN_LUKS=0
export HEXIN_AUR=0
export HEXIN_CONFIRM_ERASE=ERASE
export HEXIN_ROOT=/mnt
export HEXIN_LOG=/tmp/hexin-install.log
set +e
bash /backend.sh
rc=$?
set -e
echo "== backend exit $rc"
[ -f /tmp/cache-save.log ] && cat /tmp/cache-save.log
if [ "$rc" -ne 0 ]; then
  echo "== mounts"; findmnt -R /mnt || true
  echo "== mountinfo"; grep ' /mnt' /proc/self/mountinfo || true
  echo "== holders"; fuser -vm /mnt 2>&1 || true
  echo "== swaps"; cat /proc/swaps || true
  echo "== cwds"; for p in /proc/[0-9]*; do
    c=$(readlink "$p/cwd" 2>/dev/null) || continue
    case "$c" in /mnt*) echo "${p##*/} $c $(tr '\0' ' ' < "$p/cmdline" 2>/dev/null)";; esac
  done
  echo "== open files"; for p in /proc/[0-9]*; do
    ls -l "$p/fd" 2>/dev/null | grep -q '/mnt' && echo "${p##*/} $(tr '\0' ' ' < "$p/cmdline" 2>/dev/null)"
  done
  exit "$rc"
fi

echo "== verify target"
mount -o subvol=@ "${DISK}p2" /mnt
mount -o subvol=@home "${DISK}p2" /mnt/home
mount -o subvol=@log "${DISK}p2" /mnt/var/log
mount -o subvol=@snapshots "${DISK}p2" /mnt/.snapshots
mount "${DISK}p1" /mnt/boot
test -x /mnt/usr/bin/hexin
chroot /mnt hexin --version
test -f /mnt/home/hexin/.config/quickshell/hexin/shell.qml
test -f /mnt/home/hexin/.config/hypr/hyprland.lua
test -f /mnt/home/hexin/.config/hexin/settings.json
test -f /mnt/home/hexin/.local/bin/hexin-theme-sync
test -f /mnt/usr/share/sddm/themes/hexin/Main.qml
test -f /mnt/usr/share/plymouth/themes/hexin/hexin.script
test -f /mnt/etc/sddm.conf.d/hexin-theme.conf
grep -qx 'Current=hexin' /mnt/etc/sddm.conf.d/hexin-theme.conf
test -f /mnt/etc/snapper/configs/root
chroot /mnt snapper --no-dbus -c root list >/dev/null
test -f /mnt/etc/pacman.conf
grep -qx '\[hexin\]' /mnt/etc/pacman.conf
grep -qx 'SigLevel = Optional TrustAll' /mnt/etc/pacman.conf
grep -qx 'Server = https://raw.githubusercontent.com/Ilan98Dev/hexin-bin/repo/\$arch' /mnt/etc/pacman.conf
grep -q 'include hexin-theme' /mnt/home/hexin/.config/kitty/kitty.conf
test "$(chroot /mnt id -u hexin)" = "1000"
test "$(stat -c %u /mnt/home/hexin)" = "1000"
test "$(stat -c %g /mnt/home/hexin)" = "1000"
test -f /mnt/boot/loader/entries/hexin.conf
grep -q 'rootflags=subvol=@' /mnt/boot/loader/entries/hexin.conf
grep -q 'splash' /mnt/boot/loader/entries/hexin.conf
root_uuid="$(blkid -s UUID -o value "${DISK}p2")"
[ -n "$root_uuid" ]
grep -qE "^(UUID=${root_uuid}|${DISK}p2)[[:space:]]+/[[:space:]]" /mnt/etc/fstab
grep -q 'subvol=/@' /mnt/etc/fstab
grep -q '^/swap/swapfile[[:space:]]\+none[[:space:]]\+swap[[:space:]]\+defaults[[:space:]]\+0 0$' /mnt/etc/fstab
test -f /mnt/var/log/hexin-install.log
test "$(cat /mnt/etc/hostname)" = "hexin"
test -f /mnt/etc/modules-load.d/uinput.conf
test -f /mnt/etc/sudoers.d/10-wheel
echo "== verification ok"
sync
umount -R /mnt
losetup -d "$DISK" || true

if [ "$MODE" = full ]; then
  test -s /cache/rootfs.tar.zst || { echo "rootfs cache was not saved" >&2; exit 1; }
  test "$(cat /cache/rootfs.key)" = "$CACHE_KEY"
  echo "== saved cache $(du -h /cache/rootfs.tar.zst /cache/boot.tar.zst | tr '\n' ' ')"
fi
echo "== done"
