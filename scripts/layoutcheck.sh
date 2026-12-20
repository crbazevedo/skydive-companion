#!/bin/bash
# Headless check of the box: text wrapping, no sideways scroll, reset after clear, the speech
# highlight, and the header (button sizes, overlap, clicks under the transparent title bar).
# Compiles TextArea, Theme and BoxHeader with Tests/LayoutCheck/main.swift; nothing is shown on screen.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/layoutcheck
swiftc -O -o .build/layoutcheck/layoutcheck Sources/SkydiveCompanion/TextArea.swift \
    Sources/SkydiveCompanion/Theme.swift Sources/SkydiveCompanion/BoxHeader.swift Tests/LayoutCheck/main.swift
.build/layoutcheck/layoutcheck
