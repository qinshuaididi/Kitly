# Kitly

[![Latest release](https://img.shields.io/github/v/release/qinshuaididi/Kitly)](https://github.com/qinshuaididi/Kitly/releases/latest)
[![Build Kitly](https://github.com/qinshuaididi/Kitly/actions/workflows/build.yml/badge.svg)](https://github.com/qinshuaididi/Kitly/actions/workflows/build.yml)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000)
![Swift](https://img.shields.io/badge/Swift-native-F05138)
[![License: MIT](https://img.shields.io/badge/License-MIT-brightgreen)](LICENSE)

**A lightweight, native macOS menu bar toolbox for clipboard history, screenshots, annotation, and pinned images.**

English · [简体中文](docs/README.zh-CN.md)

Kitly brings everyday clipboard and capture tools together in one native menu bar app. It uses Swift, AppKit, SwiftUI, ScreenCaptureKit, and Core Graphics, with no third-party runtime dependencies.

## Features

- **Clipboard history** — search and reuse recent text and images; deduplicate identical items.
- **Area and window capture** — choose a region or select a visible window on the current display.
- **Annotation** — rectangle, arrow, text, freehand drawing, mosaic, undo, and color controls.
- **Pin images** — keep annotated captures visible in floating, draggable, zoomable windows.
- **Local-first** — clipboard history is session-scoped; temporary images are cached locally and cleaned on exit or next launch.

Kitly runs in the menu bar without a Dock icon. There is no account or cloud service required.

## Requirements & installation

- macOS 14 or later
- Apple Silicon or Intel Mac

Download **Kitly-macOS-universal.zip** from the [latest release](https://github.com/qinshuaididi/Kitly/releases/latest). Extract the ZIP and move `Kitly.app` to Applications. Development builds are also available from [GitHub Actions](https://github.com/qinshuaididi/Kitly/actions/workflows/build.yml). The CI build is ad-hoc signed, not Apple-notarized.

On first capture, macOS may request Screen Recording permission. Clipboard access can also prompt for permission. Grant only what your device policy allows. The app can still use clipboard features without screen recording. See the [Chinese guide](docs/README.zh-CN.md) for additional troubleshooting.

## Shortcuts

| Shortcut | Action |
| --- | --- |
| ⇧⌘C | Open clipboard history |
| ⌃⇧S | Capture an area or visible window |
| ⌘C | Copy the current capture |
| ⌘S | Save a PNG |
| ⌘Z | Undo an annotation |
| Esc | Cancel capture or dismiss a panel |

The screenshot editor also offers selection resizing, annotation colors, and pinning. Capturing or cancelling does not overwrite the clipboard; explicit Copy does.

## Build from source

Install Xcode and run from the repository root:

```sh
xcrun swift Tools/Icon.swift
./build.sh
./test.sh
open build/Release/Kitly.app
```

`build.sh` uses a local signing identity generated on the Mac. Do not share or commit this identity. GitHub Actions uses an independent ad-hoc signature and compiles a universal app; it packages the app as a ZIP with a SHA-256 checksum. Interactive capture, permission prompts, and performance measurements must be verified on a physical Mac.

## Privacy & data handling

Clipboard text is held in memory; temporary images are stored in the Kitly session cache. Defaults are 50 history entries, up to 8 MiB of text and 256 MiB of image files. These are storage limits, not a measured process-memory limit.

Kitly skips known concealed/temporary clipboard types and file references, but ordinary copied passwords or sensitive text can still enter history. Mosaic is visual obfuscation: inspect images before sharing. No data collection or network service is implemented by Kitly itself.

## Development

- [Contributing](CONTRIBUTING.md)
- [Security reporting](SECURITY.md)
- [Changelog](CHANGELOG.md)
- [Code of conduct](CODE_OF_CONDUCT.md)

Please share reproducible examples using synthetic content. Never include actual clipboard contents, screenshots of sensitive information, signing credentials, or private local logs in public issues.

## License

Kitly is distributed under the [MIT License](LICENSE).
