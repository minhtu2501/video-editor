#!/bin/bash
# Builds the Release app into build/My Video.app and signs it for local use (no Apple account needed).
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --arch arm64 --product VideoEditor
binary="$(swift build -c release --arch arm64 --product VideoEditor --show-bin-path)/VideoEditor"

app="build/My Video.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/"
cp Sources/VideoEditor/Resources/Info.plist "$app/Contents/"
for catalog in Localizable InfoPlist; do
    xcrun xcstringstool compile "Sources/VideoEditor/Resources/$catalog.xcstrings" --output-directory "$app/Contents/Resources"
done
codesign --force --sign - "$app"
echo "Built $PWD/$app"
