#!/usr/bin/env bash
# Run the repository checks: shell syntax, installer smoke test, Plymouth
# script syntax, Go tests and the Rust CLI tests.
#
#   ./scripts/check.sh
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

echo "== shell syntax and installer smoke test"
find "$ROOT/scripts" "$ROOT/plymouth" "$ROOT/installers" "$ROOT/dotfiles/bin" "$ROOT/tests" \
  -type f \( -name '*.sh' -o -path '*/bin/*' \) -print0 |
  xargs -0 -r -n1 bash -n
"$ROOT/tests/install-smoke.sh"

echo "== Plymouth script syntax"
if command -v node >/dev/null 2>&1; then
  tmp="$(mktemp --suffix=.js)"
  trap 'rm -f "$tmp"' EXIT
  sed -e 's/\bfun /function /g' -e 's/\bNULL\b/null/g' \
    "$ROOT/plymouth/hexin/hexin.script" >"$tmp"
  node --check "$tmp"
else
  echo "node not found; skipping"
fi

echo "== Go installers"
for dir in installers/distro installers/shell; do
  echo "-- $dir"
  (cd "$ROOT/$dir" && go test ./...)
done

echo "== Rust CLI"
(cd "$ROOT/hexin-bin/cli" && cargo test --locked)

echo "== HexinAgent Python tests"
python3 -m unittest discover -s "$ROOT/tests" -p 'test_*.py'

echo "All checks passed."
