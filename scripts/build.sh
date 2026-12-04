#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
binary_dir="$(swift build -c release --show-bin-path)"
app="dist/剪贴环.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$binary_dir/ClipRing" "$app/Contents/MacOS/ClipRing"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/ClipRing.icns "$app/Contents/Resources/ClipRing.icns"
codesign --force --sign "${CLIPRING_SIGN_IDENTITY:--}" --identifier local.clipring.app "$app"
codesign --verify --strict "$app"
echo "$PWD/$app"
