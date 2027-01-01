#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p build
sed '/^@main/,/^}/d' Sources/App.swift >build/TestSupport.swift
xcrun swiftc -O Sources/{Capture,History,Pin,Marks}.swift build/TestSupport.swift Tests/main.swift -o build/KitlyTests
build/KitlyTests "$@"
if [[ "${1:-}" == "--quality" ]]; then
  xcrun swiftc -O -parse-as-library Sources/{Capture,History,Pin,Marks}.swift build/TestSupport.swift Tests/CaptureQuality.swift -o build/CaptureQuality
  build/CaptureQuality
fi
