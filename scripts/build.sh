#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
binary_dir="$(swift build -c release --show-bin-path)"
app="dist/PasteBack.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$binary_dir/PasteBack" "$app/Contents/MacOS/PasteBack"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/PasteBack.icns "$app/Contents/Resources/PasteBack.icns"
for localization in en zh-Hans zh-Hant; do
    mkdir -p "$app/Contents/Resources/$localization.lproj"
    install -m 644 "Resources/$localization.lproj/InfoPlist.strings" "$app/Contents/Resources/$localization.lproj/InfoPlist.strings"
    install -m 644 "Sources/PasteBack/Localization/$localization.lproj/Localizable.strings" "$app/Contents/Resources/$localization.lproj/Localizable.strings"
done
# A bundle from the transitional build can still contain the old binary and icon.
rm -f "$app/Contents/MacOS/ClipRing" "$app/Contents/Resources/ClipRing.icns"
codesign --force --sign "${PASTEBACK_SIGN_IDENTITY:-${CLIPRING_SIGN_IDENTITY:--}}" --identifier local.clipring.app "$app"
codesign --verify --strict "$app"
echo "$PWD/$app"
