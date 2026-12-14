#!/usr/bin/env bash
# =====================================================================
#  install.sh — one-command web installer for the Hexin desktop.
#
#  Usage:
#    curl -fsSL https://hexin.dev/install.sh | sudo bash
#    curl -fsSL https://hexin.dev/install.sh | sudo bash -s -- --sim
#
#  This is only the bootstrap. It checks that the machine is Arch Linux on
#  x86_64, downloads the self-contained hexin-shell-installer binary and runs
#  it. The Go binary already embeds its Bash backend, so no other file is
#  downloaded.
#
#  Environment:
#    HEXIN_INSTALLER_URL     override the binary URL
#                            (default: https://hexin.dev/hexin-shell-installer)
#    HEXIN_INSTALLER_SHA256  verify the download against this SHA-256 digest
#    HEXIN_INSTALLER_KEEP=1  keep the temporary download for inspection
# =====================================================================
set -euo pipefail

readonly DEFAULT_URL="https://hexin.dev/hexin-shell-installer"
readonly PROG="install.sh"
readonly BUILTIN_SHA256=""
URL="${HEXIN_INSTALLER_URL:-$DEFAULT_URL}"
SHA256="${HEXIN_INSTALLER_SHA256:-$BUILTIN_SHA256}"
KEEP="${HEXIN_INSTALLER_KEEP:-0}"
ARG_COUNT=$#
ARGS=("$@")

say() { printf '\033[1;36m::\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m::warn\033[0m %s\n' "$*" >&2; }
die() {
  printf '\033[1;31m::error\033[0m %s\n' "$*" >&2
  exit 1
}

usage() {
  cat <<'EOF'
install.sh — one-command web installer for the Hexin desktop.

Usage:
  curl -fsSL https://hexin.dev/install.sh | sudo bash
  curl -fsSL https://hexin.dev/install.sh | sudo bash -s -- --sim

Environment:
  HEXIN_INSTALLER_URL     override the binary URL
  HEXIN_INSTALLER_SHA256  verify the download against this SHA-256 digest
  HEXIN_INSTALLER_KEEP=1  keep the temporary download for inspection
EOF
}

need_root=1
for arg in "${ARGS[@]}"; do
  case "$arg" in
    -h | --help)
      usage
      exit 0
      ;;
    --sim)
      need_root=0
      ;;
  esac
done

# ── platform checks ────────────────────────────────────────────────────
[ "$(uname -s)" = "Linux" ] || die "Hexin installs on Linux only."
[ "$(uname -m)" = "x86_64" ] || die "Hexin currently supports x86_64 only (found $(uname -m))."
if [ ! -e /etc/arch-release ] && ! command -v pacman >/dev/null 2>&1; then
  die "This is not Arch Linux. The desktop installer supports Arch-based systems only."
fi

if [ "$need_root" = 1 ] && [ "$(id -u)" -ne 0 ]; then
  die "Run the bootstrap as root: curl -fsSL https://hexin.dev/install.sh | sudo bash"
fi

# The binary is a full-screen terminal UI. When this script was piped in,
# stdin is the pipe (already consumed), so hand the terminal back to it.
if [ ! -t 0 ]; then
  if [ -r /dev/tty ]; then
    exec </dev/tty
  else
    die "The Hexin installer needs an interactive terminal."
  fi
fi

command -v curl >/dev/null 2>&1 || command -v wget >/dev/null 2>&1 ||
  die "Install curl or wget first."

# ── download ───────────────────────────────────────────────────────────
WORK="$(mktemp -d "${TMPDIR:-/tmp}/hexin-install.XXXXXX")"
cleanup() {
  if [ "$KEEP" = "1" ]; then
    warn "keeping the download in $WORK"
  else
    rm -rf -- "$WORK"
  fi
}
trap cleanup EXIT INT TERM

BIN="$WORK/hexin-shell-installer"
say "Downloading the Hexin shell installer"

fetch() {
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --retry 3 --connect-timeout 15 -o "$BIN" "$URL"
  else
    wget -q --show-progress -O "$BIN" "$URL"
  fi
}
fetch || die "could not download $URL"

[ -s "$BIN" ] || die "the downloaded installer is empty"
if [ -n "$SHA256" ]; then
  printf '%s  %s\n' "$SHA256" "$BIN" | sha256sum -c - >/dev/null 2>&1 ||
    die "checksum mismatch for $URL"
fi
chmod 0755 "$BIN"

# ── run ────────────────────────────────────────────────────────────────
say "Starting the Hexin setup (${ARG_COUNT} extra argument(s))"
"$BIN" "${ARGS[@]}"
