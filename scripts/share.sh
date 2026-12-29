#!/bin/bash
# Builds the app and packs it into "build/My Video.zip". An earlier zip stays until the new one is complete.
source "$(dirname "$0")/common.sh"

[ $# = 0 ] || fail "This always packs into “build”."
hold_lock # until the zip is in place, so that no other build changes the app while it is packed
folder="$PWD/build"
zip="$folder/My Video.zip"
make_folder "$folder"
[ ! -L "$zip" ] && { [ ! -e "$zip" ] || [ -f "$zip" ]; } || fail "“${zip}” is not a file."

scripts/build-app.sh
work="$(mktemp -d "$folder/.my-video.XXXXXX")"
trap 'rm -rf "$work"' EXIT
ditto -c -k --keepParent "$folder/My Video.app" "$work/new.zip"
ditto -x -k "$work/new.zip" "$work/unpacked"
codesign --verify --strict "$work/unpacked/My Video.app"
move replace "$work/new.zip" "$zip"
echo "Packed $zip"
