#!/bin/bash
# Headless check of the app's real main menu (shortcut mapping, e.g. ⌥⌘↩) and of focus return.
# Compiles the app's sources (without its main.swift) with Tests/MenuCheck/main.swift.
# Nothing is shown on screen and no other app is activated.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product CompanionChecks >/dev/null
mkdir -p .build/menucheck
swiftc -Onone -suppress-warnings -module-name MenuCheck -I .build/release/Modules \
    $(ls Sources/SkydiveCompanion/*.swift | grep -v '/main.swift$') Tests/MenuCheck/main.swift \
    .build/release/CompanionCore.build/*.o -o .build/menucheck/menucheck
.build/menucheck/menucheck
