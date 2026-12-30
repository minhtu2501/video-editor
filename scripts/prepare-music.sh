#!/bin/bash
# Turns a song into the kind of file that comes with the app, and says what `catalog.json` needs to know about it:
#
#     scripts/prepare-music.sh <song> <id>
#
# The file goes to the app's music, as <id>.m4a. Silence before the song, and an end that can hardly be heard any more, are left
# away. How loud it is gets noted, not changed: the app brings all songs to one level.
# Complete the record, add it to catalog.json, and run scripts/check-music.py --write.
source "$(dirname "$0")/common.sh"

[ $# = 2 ] && [[ "$2" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] || fail "Say which song, and a name for it of small letters, numbers and dashes."
target="Sources/VideoEditor/Resources/Music/$2.m4a"
! [ -e "$target" ] || fail "“${target}” is there already."
[[ "$1" = /* ]] && song="$1" || song="$OLDPWD/$1"
[ -f "$song" ] || fail "There is no song “${song}”."

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
# Together with the engine, so that both measure the same way.
swiftc -O -swift-version 6 -target arm64-apple-macos14.0 Sources/EditorCore/*.swift scripts/prepare-music/main.swift -o "$work/prepare" 2>"$work/log" ||
    { cat "$work/log" >&2; fail "The tool could not be built."; }
"$work/prepare" "$song" "$work/song.m4a" "$2" > "$work/record" || fail "The song is not in the app."
# Fails if somebody else has put something there in the meantime. Only what is really there gets a record.
move new "$work/song.m4a" "$target" || fail "“${target}” is there already."
[[ "$(cat "$work/record")" = *"$(shasum -a 256 < "$target" | cut -c1-64)"* ]] || fail "“${target}” is not the song that was prepared."
cat "$work/record"
