#!/bin/bash
# Builds "Skydive Companion.app" into ./build using only the local Swift toolchain.
# No packages are fetched (the project has no dependencies).
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product SkydiveCompanion
swift build -c release --product CompanionChecks
BIN="$(swift build -c release --show-bin-path)"

APP="build/Skydive Companion.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/SkydiveCompanion" "$APP/Contents/MacOS/SkydiveCompanion"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/kokoro_helper.py "$APP/Contents/Resources/kokoro_helper.py"
# Local ad-hoc signature so macOS treats the bundle consistently. Not notarized.
codesign --force --sign - "$APP" >/dev/null 2>&1 || echo "note: ad-hoc codesign skipped"

echo "Built: $PWD/$APP"
echo "Logic checks: $BIN/CompanionChecks"
