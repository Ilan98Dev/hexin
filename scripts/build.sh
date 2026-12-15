#!/usr/bin/env bash
# Build the Rust CLI and both Go installers.
#
#   ./scripts/build.sh
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

echo "== Rust CLI"
(cd "$ROOT/hexin-bin/cli" && cargo build --release --locked)

echo "== distro installer"
(cd "$ROOT/installers/distro" && go build -o hexin-installer .)

echo "== shell installer"
(cd "$ROOT/installers/shell" && go build -o hexin-shell-installer .)
