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
is_there() { [ -e "$1" ] || [ -L "$1" ]; }
# Tells this very item from any other, whatever its name. Does not follow links.
identity() { stat -f %d:%i "$1" 2>/dev/null; }

hold_lock "$@"

make_folder "$folder"
! is_there "$app" || is_ours "$app" || fail "“${app}” is a different app."

work="$(mktemp -d "$folder/.my-video.XXXXXX")"
new="${work}/new/My Video.app"
new_identity=""
old_identity=""
finish() {
    # From the moment of the exchange, `new` may hold something that belongs to someone else. Only delete what is
    # certainly the app just built or the earlier copy it took the place of.
    if [ -n "$new_identity" ] && is_there "$new"; then
        local found; found="$(identity "$new")" || found=unknown
        if [ "$found" != "$new_identity" ] && ! { [ "$found" = "$old_identity" ] && is_ours "$new"; }; then
            echo "Something else had the name “${app}”. It is safe in “${work}/new”." >&2
            exit 1
        fi
    fi
    rm -rf "$work"
    [ "${complete:-}" = yes ] || exit 1 # bash may otherwise end some errors as a success
}
trap finish EXIT

scripts/check-music.py
swift build -c release --arch arm64 --product VideoEditor
binary="$(swift build -c release --arch arm64 --product VideoEditor --show-bin-path)/VideoEditor"

mkdir -p "$new/Contents/MacOS" "$new/Contents/Resources"
cp "$binary" "$new/Contents/MacOS/"
cp Sources/VideoEditor/Resources/Info.plist "$new/Contents/"
cp Sources/VideoEditor/Resources/AppIcon.icns "$new/Contents/Resources/"
for catalog in Localizable InfoPlist; do
    xcrun xcstringstool compile "Sources/VideoEditor/Resources/$catalog.xcstrings" --output-directory "$new/Contents/Resources"
done
scripts/check-music.py "$new/Contents/Resources/Music"
codesign --force --sign - "$new"
codesign --verify --strict "$new"
is_ours "$new"

if is_there "$app"; then
    old_identity="$(identity "$app")"
    is_ours "$app" || fail "“${app}” is a different app."
    new_identity="$(identity "$new")"
    move swap "$new" "$app" || fail "The new app could not take the place of the earlier one."
    if [ "$(identity "$new")" != "$old_identity" ] || ! is_ours "$new"; then
        # Something else took the name just before. Put it back, unless the name has changed hands yet again.
        [ "$(identity "$app")" = "$new_identity" ] && move swap "$new" "$app" || exit 1
        [ "$(identity "$new")" = "$new_identity" ] || exit 1
        fail "Something else took the name “${app}”."
    fi
else
    new_identity="$(identity "$new")"
    move new "$new" "$app" || fail "The new app could not be put in place."
fi
complete=yes
echo "Built $app"
