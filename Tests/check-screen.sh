#!/bin/bash
# Explicitly test the installed bundle's own authorization, without prompting.
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/build/Release/Kitly.app"
log=$(mktemp -t kitly-screen)
trap 'rm -f "$log"' EXIT
codesign --verify --deep --strict "$app"
open -W -n --stdout "$log" "$app" --args --check-frame
cat "$log"
grep -q '^ScreenCapture sample 2 16 16$' "$log"
