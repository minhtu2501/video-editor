#!/bin/bash
# Builds the app and packs it for a GitHub Release: "build/My-Video.zip" and its checksum. Publishes nothing.
# Earlier files stay until the new ones are complete.
source "$(dirname "$0")/common.sh"

[ $# = 0 ] || fail "This always packs into “build”."
hold_lock # until the zip is in place, so that no other build changes the app while it is packed
folder="$PWD/build"
zip="$folder/My-Video.zip"
make_folder "$folder"
for file in "$zip" "$zip.sha256"; do
    [ ! -L "$file" ] && { [ ! -e "$file" ] || [ -f "$file" ]; } || fail "“${file}” is not a file."
done
! git rev-parse --git-dir >/dev/null 2>&1 || [ -z "$(git status --porcelain)" ] ||
    fail "There are changes that are not committed. A release has to match a commit."

version="$(plutil -extract CFBundleShortVersionString raw Sources/VideoEditor/Resources/Info.plist)"
[[ "$version" =~ ^[0-9]+(\.[0-9]+)*$ ]] || fail "“${version}” is not a version number."

scripts/build-app.sh
work="$(mktemp -d "$folder/.my-video.XXXXXX")"
trap 'rm -rf "$work"' EXIT
ditto -c -k --keepParent "$folder/My Video.app" "$work/My-Video.zip"
ditto -x -k "$work/My-Video.zip" "$work/unpacked"
codesign --verify --strict "$work/unpacked/My Video.app"
(cd "$work" && shasum -a 256 My-Video.zip > My-Video.zip.sha256)
move replace "$work/My-Video.zip" "$zip"
move replace "$work/My-Video.zip.sha256" "$zip.sha256"
echo "Packed version $version: $zip"
