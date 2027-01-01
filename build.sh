#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p build/Release
stage=$(mktemp -d "$PWD/build/.stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
xcodebuild -quiet -project Kitly.xcodeproj -target Kitly -configuration Release SYMROOT="$stage" OBJROOT="$stage/obj" CODE_SIGN_IDENTITY=- build
app="$stage/Release/Kitly.app"
Tools/sign-local.sh "$app"
if [[ -d build/Release/Kitly.app ]]; then
  mv build/Release/Kitly.app "$stage/previous.app"
fi
if ! mv "$app" build/Release/Kitly.app; then
  if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" build/Release/Kitly.app; fi
  exit 1
fi
codesign --verify --deep --strict build/Release/Kitly.app
