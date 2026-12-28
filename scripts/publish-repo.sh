#!/usr/bin/env bash
# Publish the built Hexin package to the [hexin] pacman repository.
#
#   ./scripts/publish-repo.sh --yes
#
# This clones the `repo` branch of Ilan98Dev/hexin-bin into a temporary
# directory, adds the newest package to the database, replaces the database
# symlinks with regular gzip files (GitHub raw cannot serve symlinks), and
# pushes. It never touches the working tree in hexin-bin/repo.
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/hexin-bin/hexin-build"
REMOTE="${HEXIN_REPO_REMOTE:-git@github.com:Ilan98Dev/hexin-bin.git}"
VERSION="$(tr -d '[:space:]' <"$ROOT/VERSION")"
ASSUME_YES=0

for arg in "$@"; do
  case "$arg" in
    --yes|-y) ASSUME_YES=1 ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    *) echo "publish-repo: unknown argument: $arg" >&2; exit 2 ;;
  esac
done

PKG="$(ls -1t "$BUILD"/hexin-*.pkg.tar.zst 2>/dev/null | head -n1 || true)"
if [ -z "$PKG" ]; then
  echo "publish-repo: no package in $BUILD; run ./scripts/build-package.sh first" >&2
  exit 1
fi
PKG_NAME="$(basename "$PKG")"
PKG_REL="$(printf '%s\n' "$PKG_NAME" | sed -n 's/^hexin-\(.*\)-x86_64\.pkg\.tar\.zst$/\1/p')"
[ -n "$PKG_REL" ] || { echo "publish-repo: unexpected package name: $PKG_NAME" >&2; exit 1; }
echo "Publishing $PKG_NAME to $REMOTE (repo branch)"

if [ "$ASSUME_YES" -ne 1 ]; then
  printf 'Continue? [y/N] '
  read -r reply
  case "$reply" in [yY]*) ;; *) echo "aborted"; exit 1 ;; esac
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/hexin-repo.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

git clone --depth 1 --branch repo "$REMOTE" "$WORK/repo"
cd "$WORK/repo"
[ -d x86_64 ] || { echo "publish-repo: x86_64 missing in repo branch" >&2; exit 1; }

cp -f "$PKG" "x86_64/$PKG_NAME"
cd x86_64

repo-add hexin.db.tar.gz "$PKG_NAME"

# repo-add makes these symlinks; GitHub raw would serve the link text.
# Replace them with real gzip copies.
rm -f hexin.db hexin.files
cp -f hexin.db.tar.gz hexin.db
cp -f hexin.files.tar.gz hexin.files

cd "$WORK/repo"
git add -A
git -c user.name="${GIT_AUTHOR_NAME:-Ilan}" \
    -c user.email="${GIT_AUTHOR_EMAIL:-ilhanzafar85@gmail.com}" \
    commit -m "hexin: $PKG_REL"
git push origin repo
echo "Published $PKG_NAME (hexin.db and hexin.files are regular gzip files)."
