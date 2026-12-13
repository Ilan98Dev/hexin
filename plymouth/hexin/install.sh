#!/usr/bin/env bash
# Install the Hexin Plymouth theme from this directory.
#
#   ./install.sh              copy the theme and rebuild the initramfs
#   ./install.sh --no-initrd  copy the theme only
#
# Re-runs itself through pkexec when it is not root.
set -euo pipefail

SRC="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
THEME_DIR="${HEXIN_PLYMOUTH_DIR:-/usr/share/plymouth/themes/hexin}"
NO_INITRD=0

for arg in "$@"; do
  case "$arg" in
    --no-initrd) NO_INITRD=1 ;;
    -h|--help)
      sed -n '2,9p' "$0"
      exit 0
      ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done

if [ "$(id -u)" -ne 0 ]; then
  if [ -t 0 ] && command -v sudo >/dev/null 2>&1; then
    exec sudo -- "$0" "$@"
  fi
  if command -v pkexec >/dev/null 2>&1; then
    exec pkexec --keep-cwd "$0" "$@"
  fi
  echo "hexin-plymouth: run as root (pkexec/sudo) to install the theme" >&2
  exit 1
fi

if ! command -v plymouth-set-default-theme >/dev/null 2>&1; then
  echo "hexin-plymouth: plymouth-set-default-theme not found; install plymouth first" >&2
  exit 1
fi

install -d -m 0755 "$THEME_DIR"
install -m 0644 "$SRC"/*.png "$SRC"/*.script "$SRC"/*.plymouth "$THEME_DIR"/

if [ "$NO_INITRD" -eq 1 ]; then
  plymouth-set-default-theme hexin
  echo "Hexin Plymouth theme installed; run 'plymouth-set-default-theme -R hexin' to rebuild the initramfs."
else
  plymouth-set-default-theme -R hexin
  echo "Hexin Plymouth theme installed and the initramfs was rebuilt."
fi
