#!/usr/bin/env bash
# Build the Hexin pacman package from this monorepo.
#
#   ./scripts/build-package.sh            # build using PKGBUILD pkgrel
#   PKGREL=3 ./scripts/build-package.sh   # override pkgrel
#
# The result is written to hexin-bin/hexin-build/.
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/hexin-bin/hexin-build"
VERSION="$(tr -d '[:space:]' <"$ROOT/VERSION")"
REL="${PKGREL:-$(sed -n 's/^pkgrel=//p' "$BUILD/PKGBUILD" | head -n1)}"
REL="${REL:-1}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/hexin-pkg.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

[ -n "$VERSION" ] || { echo "build-package: VERSION is empty" >&2; exit 1; }
[ -d "$ROOT/hexin-bin/cli" ] || { echo "build-package: missing hexin-bin/cli" >&2; exit 1; }
[ -d "$ROOT/dotfiles/config" ] || { echo "build-package: missing dotfiles/config" >&2; exit 1; }

stage="$WORK/hexin-$VERSION"
mkdir -p "$stage"
cp -a "$ROOT/hexin-bin/cli" "$stage/cli"
cp -a "$ROOT/dotfiles" "$stage/dotfiles"
cp -a "$ROOT/sddm" "$stage/sddm"
cp -a "$ROOT/plymouth" "$stage/plymouth"
cp -a "$ROOT/hexin-bin/cli/LICENSE" "$stage/LICENSE"
cp -a "$ROOT/README.md" "$stage/README.md"

mkdir -p "$BUILD"
rm -f "$BUILD/hexin-$VERSION.tar.gz"
tar -czf "$BUILD/hexin-$VERSION.tar.gz" -C "$WORK" "hexin-$VERSION"

sed -i \
  -e "s/^pkgver=.*/pkgver=$VERSION/" \
  -e "s/^pkgrel=.*/pkgrel=$REL/" \
  "$BUILD/PKGBUILD"

cd "$BUILD"
makepkg -f --nodeps --noconfirm
ls -1 "$BUILD"/*.pkg.tar.zst | tail -n 1
