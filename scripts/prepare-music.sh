#!/bin/bash
# Turns a song into the kind of file that comes with the app, and says what `catalog.json` needs to know about it:
#
#     scripts/prepare-music.sh <song> <id> [<folder>]
#
# The file goes to the app's music, as <id>.m4a, or to the folder with the songs that are to go online. Silence before the song, and an end that can hardly be heard any more, are left
# away. How loud it is gets noted, not changed: the app brings all songs to one level.
# Complete the record, add it to catalog.json, and run scripts/check-music.py --write, for online songs with --online <folder>.
source "$(dirname "$0")/common.sh"

{ [ $# = 2 ] || [ $# = 3 ]; } && [[ "$2" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] || fail "Say which song, and a name for it of small letters, numbers and dashes."
folder="${3:-$PWD/Sources/VideoEditor/Resources/Music}"
[[ "$folder" = /* ]] || folder="$OLDPWD/$folder"
[ -d "$folder" ] || fail "There is no folder “${folder}”."
target="$folder/$2.m4a"
! [ -e "$target" ] || fail "“${target}” is there already."
[[ "$1" = /* ]] && song="$1" || song="$OLDPWD/$1"
[ -f "$song" ] || fail "There is no song “${song}”."

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# Together with the engine, so that both measure the same way.
swiftc -O -swift-version 6 -target arm64-apple-macos14.0 Sources/EditorCore/*.swift scripts/prepare-music/main.swift -o "$work/prepare" 2>"$work/log" ||
    { cat "$work/log" >&2; fail "The tool could not be built."; }
"$work/prepare" "$song" "$work/song.m4a" "$2" ${3:+online} > "$work/record" || fail "The song was not prepared."
# Fails if somebody else has put something there in the meantime. Only what is really there gets a record.
move new "$work/song.m4a" "$target" || fail "“${target}” is there already."
[[ "$(cat "$work/record")" = *"$(shasum -a 256 < "$target" | cut -c1-64)"* ]] || fail "“${target}” is not the song that was prepared."
cat "$work/record"
