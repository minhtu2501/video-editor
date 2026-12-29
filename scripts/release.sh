#!/bin/bash
# Builds the app and packs it for a GitHub Release: a folder "build/release-<version>" with the zip and its checksum.
# Publishes nothing. An earlier folder stays until the new one is complete.
source "$(dirname "$0")/common.sh"

[ $# = 0 ] || fail "This always packs into “build”."
hold_lock # until the release is in place, so that no other build changes the app while it is packed
folder="$PWD/build"
make_folder "$folder"
version="$(plutil -extract CFBundleShortVersionString raw Sources/VideoEditor/Resources/Info.plist)"
[[ "$version" =~ ^[0-9]+(\.[0-9]+)*$ ]] || fail "“${version}” is not a version number."
release="$folder/release-$version"

is_there() { [ -e "$1" ] || [ -L "$1" ]; }
is_release() { [ -d "$1" ] && [ ! -L "$1" ] && [ -z "$(ls -A "$1" | grep -vxE 'My-Video\.zip(\.sha256)?')" ]; }
! is_there "$release" || is_release "$release" || fail "“${release}” holds something else."
! git rev-parse --git-dir >/dev/null 2>&1 || [ -z "$(git status --porcelain)" ] ||
    fail "There are changes that are not committed. A release has to match a commit."

scripts/build-app.sh
work="$(mktemp -d "$folder/.my-video.XXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir "$work/release" "$work/unpacked"
ditto -c -k --norsrc --keepParent "$folder/My Video.app" "$work/release/My-Video.zip"

# The same rules as for everyone who installs it.
eval "$(sed -n '/^is_bounded() {/,/^}/p' install.sh)"
cp "$work/release/My-Video.zip" "$work/"
is_bounded "$work/My-Video.zip" || fail "The installer would refuse this zip."
tar -xf "$work/My-Video.zip" -C "$work/unpacked"
codesign --verify --strict "$work/unpacked/My Video.app"

(cd "$work/release" && shasum -a 256 My-Video.zip > My-Video.zip.sha256)
if is_there "$release"; then
    move swap "$work/release" "$release"
    is_release "$work/release" || { move swap "$work/release" "$release"; fail "“${release}” holds something else."; }
else
    move new "$work/release" "$release"
fi
echo "Packed version $version: $release"
