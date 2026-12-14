#!/usr/bin/env bash
# Build the one-command web installer bundle.
#
#   ./scripts/build-installer.sh
#
# Writes to dist/:
#   hexin-shell-installer          static Go binary with the Bash backend embedded
#   install.sh                     bootstrap with the binary's SHA-256 baked in
#   hexin-shell-installer.sha256   checksum for manual verification
#
# Upload the first two files to the URL used by install.sh (hexin.dev).
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${HEXIN_DIST:-$ROOT/dist}"
VERSION="$(tr -d '[:space:]' <"$ROOT/VERSION")"

mkdir -p "$OUT"
(cd "$ROOT/installers/shell" &&
  CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' \
    -o "$OUT/hexin-shell-installer" .)
install -m 0755 "$ROOT/installers/shell/install.sh" "$OUT/install.sh"

SHA="$(sha256sum "$OUT/hexin-shell-installer" | cut -d' ' -f1)"
sed -i "s/^readonly BUILTIN_SHA256=.*/readonly BUILTIN_SHA256=\"$SHA\"/" "$OUT/install.sh"
printf '%s  hexin-shell-installer\n' "$SHA" >"$OUT/hexin-shell-installer.sha256"

printf 'Built Hexin %s web installer:\n' "$VERSION"
printf '  %s\n' "$OUT/hexin-shell-installer"
printf '  %s\n' "$OUT/install.sh"
printf '  %s\n' "$OUT/hexin-shell-installer.sha256"
printf 'Upload install.sh and hexin-shell-installer to hexin.dev.\n'
