#!/bin/bash
# Builds the Release app, signed for local use (no Apple account needed), and puts "My Video.app" in the
# given folder, `build` unless told otherwise. An earlier copy stays until the new one is complete.
set -euo pipefail
cd "$(dirname "$0")/.."

folder="${1:-build}"
app="$folder/My Video.app"
id=com.minhtu2501.video-editor

fail() { echo "$1 Nothing was changed." >&2; exit 1; }
is_ours() { [ ! -L "$1" ] && [ "$(plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist" 2>/dev/null)" = "$id" ]; }

# Everything below runs while holding a lock, which the system lets go of however this ends.
if [ "${MY_VIDEO_LOCKED:-}" != yes ]; then
    status=0
    MY_VIDEO_LOCKED=yes lockf -ks -t 0 "${TMPDIR:-/tmp}/$id.lock" "$PWD/scripts/build-app.sh" "$folder" || status=$?
    [ "$status" != 75 ] || fail "Another build or installation is still running."
    exit "$status"
fi

[ ! -L "$folder" ] || fail "“$folder” points to another place."
[ ! -e "$app" ] && [ ! -L "$app" ] || is_ours "$app" || fail "“$app” is a different app."

mkdir -p "$folder"
work="$(mktemp -d "$folder/.my-video.XXXXXX")"
finish() {
    # Stopped halfway through the swap: bring the earlier copy back.
    if [ -e "$work/old" ] && [ ! -e "$app" ]; then /bin/mv "$work/old" "$app"; fi
    rm -rf "$work"
}
trap finish EXIT

swift build -c release --arch arm64 --product VideoEditor
binary="$(swift build -c release --arch arm64 --product VideoEditor --show-bin-path)/VideoEditor"

new="$work/new/My Video.app"
mkdir -p "$new/Contents/MacOS" "$new/Contents/Resources"
cp "$binary" "$new/Contents/MacOS/"
cp Sources/VideoEditor/Resources/Info.plist "$new/Contents/"
for catalog in Localizable InfoPlist; do
    xcrun xcstringstool compile "Sources/VideoEditor/Resources/$catalog.xcstrings" --output-directory "$new/Contents/Resources"
done
codesign --force --sign - "$new"
codesign --verify --strict "$new"
is_ours "$new"

if [ -e "$app" ]; then mv "$app" "$work/old"; fi
mv "$new" "$app"
echo "Built $app"
