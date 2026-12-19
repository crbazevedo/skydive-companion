#!/bin/bash
# Builds "Skydive Companion.app" into ./build using only the local Swift toolchain.
# No packages are fetched (the project has no dependencies).
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product SkydiveCompanion
swift build -c release --product CompanionChecks
BIN="$(swift build -c release --show-bin-path)"

APP="${APP_DIR:-build}/Skydive Companion.app"  # APP_DIR=build-test keeps a running copy in build/ untouched
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/SkydiveCompanion" "$APP/Contents/MacOS/SkydiveCompanion"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/kokoro_helper.py "$APP/Contents/Resources/kokoro_helper.py"
# Local ad-hoc signature so macOS treats the bundle consistently. Not notarized.
codesign --force --sign - "$APP" >/dev/null 2>&1 || echo "note: ad-hoc codesign skipped"

echo "Built: $PWD/$APP"
echo "Logic checks: $BIN/CompanionChecks"

# A copy that is already running keeps running the OLD build, and `open` only brings it forward.
running=$(pgrep -f "Skydive Companion.app/Contents/MacOS/SkydiveCompanion" | tr '\n' ' ' || true)
if [ -n "$running" ]; then
    echo "Note: Skydive Companion is already running (PID $running) with an older build."
    echo "      Quit it (⌘Q) and open it again to use this build."
fi
