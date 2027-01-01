#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p build/compare-memory
sed '/^@main/,/^}/d' Sources/App.swift >build/compare-memory/Support.swift
xcrun swiftc -O Sources/{Capture,History,Pin,Marks}.swift build/compare-memory/Support.swift Tests/Memory/main.swift -o "build/compare-memory/${1:-probe}"
