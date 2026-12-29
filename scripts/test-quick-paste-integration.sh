#!/bin/bash
# Exercises copying, removal, undo and cleanup with a private pasteboard,
# private preferences and a temporary home folder.
set -euo pipefail
cd "$(dirname "$0")/.."
WORK=$(mktemp -d /tmp/tendedero-quickpaste.XXXXXX)
WORK=$(cd "$WORK" && pwd -P)
trap 'rm -rf "$WORK"; defaults delete local.tendedero.quickpaste-checks >/dev/null 2>&1 || true' EXIT
APP="$WORK/QuickPasteChecks.app"
mkdir -p "$APP/Contents/MacOS" "$WORK/home/Library/Application Support" "$WORK/src"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.tendedero.quickpaste-checks</string>
<key>CFBundleExecutable</key><string>QuickPasteChecks</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST

# Redirect every general-pasteboard access in this temporary build only.
python3 - "$WORK/src" <<'PY'
from pathlib import Path
import sys
root = Path(sys.argv[1])
sources = [p for p in Path("Sources/Tendedero").glob("*.swift")
           if p.name not in ("main.swift", "AppDelegate.swift")]
sources.append(Path("Tests/QuickPasteIntegration/main.swift"))
for p in sources:
    (root / p.name).write_text(p.read_text().replace("NSPasteboard.general", "TestPasteboard.shared"))
(root / "TestPasteboard.swift").write_text(
    "import AppKit\nenum TestPasteboard { static let shared = NSPasteboard.withUniqueName() }\n")
PY
if [ -n "${SDKROOT:-}" ]; then
  swiftc -sdk "$SDKROOT" -module-name Tendedero -target "$(uname -m)-apple-macosx14.0" -parse-as-library \
    "$WORK"/src/*.swift -o "$APP/Contents/MacOS/QuickPasteChecks"
else
  swiftc -module-name Tendedero -target "$(uname -m)-apple-macosx14.0" -parse-as-library \
    "$WORK"/src/*.swift -o "$APP/Contents/MacOS/QuickPasteChecks"
fi

set +e
HOME="$WORK/home" CFFIXED_USER_HOME="$WORK/home" "$APP/Contents/MacOS/QuickPasteChecks" > "$WORK/result.log" 2>&1
RESULT=$?
set -e
cat "$WORK/result.log"
# Clean up only the uniquely named files this test sent to the Trash.
grep '^TEST_TRASH_PREFIX ' "$WORK/result.log" | cut -d ' ' -f 2- | while IFS= read -r name; do
  rm -f "$HOME/.Trash/$name" "$HOME/.Trash/$name.tendlink"
done
exit "$RESULT"
