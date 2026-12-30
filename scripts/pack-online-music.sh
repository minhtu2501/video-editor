#!/bin/bash
# Checks the songs that are to go online, and packs them for a GitHub Release: a new folder "build/online-music" with the list
# the app asks for, the licences and the songs. Publishes nothing.
#
#     scripts/pack-online-music.sh <songs>
#
# <songs> is a folder with catalog.json, LICENSES.md and one <id>.m4a per song. See the README for how they get there.
source "$(dirname "$0")/common.sh"

[ $# = 1 ] || fail "Say in which folder the songs are."
[[ "$1" = /* ]] && songs="$1" || songs="$OLDPWD/$1"
folder="$PWD/build"
make_folder "$folder"
packed="$folder/online-music"
! [ -e "$packed" ] && ! [ -L "$packed" ] || fail "“${packed}” is there already. Move it away first."

work="$(mktemp -d "$folder/.my-video.XXXXXX")"
trap 'rm -rf "$work"' EXIT
scripts/check-music.py --online "$songs" "$work/online-music" || fail "The songs were not packed."
# The app itself has the last word: it reads the list and listens to every song.
swiftc -O -swift-version 6 -target arm64-apple-macos14.0 Sources/EditorCore/*.swift scripts/prepare-music/main.swift -o "$work/check" 2>"$work/log" ||
    { cat "$work/log" >&2; fail "The tool could not be built."; }
"$work/check" --check "$work/online-music" || fail "The songs were not packed."
move new "$work/online-music" "$packed" || fail "“${packed}” is there already."
echo "Packed: $packed"
