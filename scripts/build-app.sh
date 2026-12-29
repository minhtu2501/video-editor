#!/bin/bash
# Builds the Release app, signed for local use (no Apple account needed), as "build/My Video.app".
# With --install it goes to the current user's Applications folder instead; use scripts/install.sh for that.
# An earlier copy stays until the new one is complete.
source "$(dirname "$0")/common.sh"

case "$*" in
    "") folder="$PWD/build" ;;
    --install) folder="$(cd ~ && pwd -P)/Applications" ;;
    *) fail "This only builds into “build”, or into your Applications folder with --install." ;;
esac
app="$folder/My Video.app"
id=com.minhtu2501.video-editor

is_ours() { [ ! -L "$1" ] && [ "$(plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist" 2>/dev/null)" = "$id" ]; }

# Everything below runs while holding a lock, which the system lets go of however this ends.
if [ "${MY_VIDEO_LOCKED:-}" != yes ]; then
    status=0
    MY_VIDEO_LOCKED=yes lockf -ks -t 0 "${TMPDIR:-/tmp}/$id.lock" "$PWD/scripts/build-app.sh" "$@" || status=$?
    [ "$status" != 75 ] || fail "Another build or installation is still running."
    exit "$status"
fi

make_folder "$folder"
[ ! -e "$app" ] && [ ! -L "$app" ] || is_ours "$app" || fail "“$app” is a different app."

work="$(mktemp -d "$folder/.my-video.XXXXXX")"
finish() {
    # Stopped halfway through the swap: bring the earlier copy back.
    if [ -e "$work/old" ] && [ "${swapped:-}" != yes ]; then
        rename_to "$work/old" "$app" || { echo "The earlier copy is safe in “$work/old”." >&2; return; }
    fi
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

if [ -e "$app" ]; then rename_to "$app" "$work/old"; fi
rename_to "$new" "$app"
swapped=yes
echo "Built $app"
