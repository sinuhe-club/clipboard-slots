#!/bin/bash
set -euo pipefail
cd -- "$(dirname -- "$0")"
app='Clipboard Slots.app'
mkdir -p "$app/Contents/MacOS"
cp Info.plist "$app/Contents/Info.plist"
arch="$(uname -m)"
xcrun swiftc -O -target "${arch}-apple-macos13.0" -module-cache-path "${TMPDIR:-/tmp}/clipboard-slots-swift-cache" \
    -o "$app/Contents/MacOS/ClipboardSlots" Sources/*.swift
codesign --force --sign - "$app"
