#!/usr/bin/env bash
# Install the Hexin SDDM greeter theme and select it.
#
#   ./scripts/install-sddm.sh
#   ./scripts/install-sddm.sh --force   # overwrite modified theme files
#
# Modified theme files (for example a theme.conf applied from Settings) are
# kept unless --force is passed.
#
# Environment overrides (used by the smoke test):
#   HEXIN_SDDM_DIR    default /usr/share/sddm/themes/hexin
#   HEXIN_SDDM_CONF   default /etc/sddm.conf.d/hexin-theme.conf
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
SRC="$ROOT/sddm/hexin"
SDDM_DIR="${HEXIN_SDDM_DIR:-/usr/share/sddm/themes/hexin}"
SDDM_CONF="${HEXIN_SDDM_CONF:-/etc/sddm.conf.d/hexin-theme.conf}"
FORCE=0

for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) echo "install-sddm: unknown argument: $arg" >&2; exit 2 ;;
  esac
done

if [ "$(id -u)" -ne 0 ]; then
  if [ -t 0 ] && command -v sudo >/dev/null 2>&1; then
    exec sudo -- "$0" "$@"
  fi
  if command -v pkexec >/dev/null 2>&1; then
    exec pkexec --keep-cwd "$0" "$@"
  fi
  echo "install-sddm: run as root (sudo/pkexec)" >&2
  exit 1
fi

[ -d "$SRC" ] || { echo "install-sddm: missing $SRC" >&2; exit 1; }
install -d -m 0755 "$SDDM_DIR"
for src in "$SRC"/*; do
  [ -e "$src" ] || continue
  base="$(basename "$src")"
  dest="$SDDM_DIR/$base"
  if [ "$FORCE" -ne 1 ] && [ -e "$dest" ] && ! cmp -s "$src" "$dest"; then
    echo "install-sddm: keeping existing $dest (pass --force to replace)"
    continue
  fi
  cp -a "$src" "$dest"
done
install -d -m 0755 "$(dirname "$SDDM_CONF")"
printf '[Theme]\nCurrent=hexin\n' >"$SDDM_CONF"
echo "Hexin SDDM theme installed in $SDDM_DIR (Current=hexin)."
