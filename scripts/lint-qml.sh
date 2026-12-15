#!/usr/bin/env bash
# Lint every shell QML file except shell.qml (qmllint rejects its IpcHandler
# `: void` annotations).
#
#   ./scripts/lint-qml.sh
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

if ! command -v qmllint >/dev/null 2>&1; then
  echo "lint-qml: qmllint not found" >&2
  exit 1
fi

find "$ROOT/dotfiles/config/quickshell/hexin" -name '*.qml' ! -name 'shell.qml' \
  -print0 | xargs -0 -r -n1 qmllint
