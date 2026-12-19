#!/bin/bash
# Headless check of the box text area: wrapping, no sideways scroll, reset after clear.
# Compiles TextArea.swift with Tests/LayoutCheck/main.swift; nothing is shown on screen.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/layoutcheck
swiftc -O -o .build/layoutcheck/layoutcheck Sources/SkydiveCompanion/TextArea.swift Tests/LayoutCheck/main.swift
.build/layoutcheck/layoutcheck
