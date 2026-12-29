#!/bin/bash
# Checks the quick-paste timing rules without touching the clipboard or the line.
set -euo pipefail
cd "$(dirname "$0")/.."
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
swiftc Sources/Tendedero/QuickPasteTracker.swift Tests/QuickPaste/main.swift -o "$WORK/test-quick-paste"
"$WORK/test-quick-paste"
