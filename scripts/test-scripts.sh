#!/bin/bash
# Checks that installing and sharing never lose a working copy or write anywhere else.
# Runs on a temporary copy of the project with a temporary home folder, never on the real ones.
set -uo pipefail
cd "$(dirname "$0")/.."

box=$(mktemp -d)
trap 'rm -rf "$box"' EXIT
mkdir -p "$box/home" "$box/project" "$box/elsewhere"
cp -R Package.swift Sources Tests scripts "$box/project/"
cd "$box/project"
apps="$box/home/Applications"
app="$apps/My Video.app"
zip="build/My Video.zip"
failures=0

# Runs a script with the temporary home, and with the commands in $box/broken failing.
try() { HOME="$box/home" PATH="$box/broken:$PATH" "$@" >"$box/log" 2>&1; }
check() {
    if eval "$2"; then echo "ok    $1"; else echo "FAIL  $1"; sed 's/^/      /' "$box/log"; failures=$((failures + 1)); fi
}
# A stand-in for an app that is already installed.
put_app() {
    rm -rf "$apps"; mkdir -p "$app/Contents"
    plutil -create xml1 "$app/Contents/Info.plist"
    plutil -insert CFBundleIdentifier -string "$1" "$app/Contents/Info.plist"
    echo old > "$app/Contents/marker"
}
break_command() { mkdir -p "$box/broken"; printf '#!/bin/bash\n%s\n' "$2" > "$box/broken/$1"; chmod +x "$box/broken/$1"; }
repair() { rm -rf "$box/broken"; }
old_is_there='[ "$(cat "$app/Contents/marker")" = old ]'
nothing_left='[ -z "$(find "$apps" build -maxdepth 1 -name ".*" -mindepth 1 2>/dev/null)" ]'

nothing_elsewhere='[ -z "$(ls -A "$box/elsewhere")" ]'

try scripts/install.sh
check "installs into an empty home" '[ $? = 0 ] && codesign --verify "$app" && '"$nothing_left"

put_app com.minhtu2501.video-editor
try scripts/install.sh
check "replaces an earlier copy" '[ $? = 0 ] && [ ! -e "$app/Contents/marker" ] && codesign --verify "$app" && '"$nothing_left"

put_app com.example.other
try scripts/install.sh
check "refuses to replace another app with the same name" '[ $? != 0 ] && '"$old_is_there && $nothing_left"

put_app com.minhtu2501.video-editor
break_command codesign 'exit 1'
try scripts/install.sh
check "keeps the earlier copy when building fails" '[ $? != 0 ] && '"$old_is_there && $nothing_left"
repair

# Lets the earlier copy be moved away and then fails to put the new one in its place.
break_command perl 'case "$3" in *new/*) exit 1;; esac; exec /usr/bin/perl "$@"'
try scripts/install.sh
check "brings the earlier copy back when putting the new one in place fails" '[ $? != 0 ] && '"$old_is_there && $nothing_left"
repair

break_command perl 'case "$3" in *new/*) mkdir -p "$4/theirs";; esac; exec /usr/bin/perl "$@"'
try scripts/install.sh
check "keeps both when something else takes the name in the middle" '[ $? != 0 ] && [ "$(ls "$app")" = theirs ] && [ -z "$(ls "$app/theirs")" ] && [ "$(cat "$apps"/.my-video.*/old/Contents/marker)" = old ]'
repair
put_app com.minhtu2501.video-editor

mv "$apps" "$box/kept"; ln -s "$box/elsewhere" "$apps"
try scripts/install.sh
check "refuses an Applications folder that points elsewhere" '[ $? != 0 ] && '"$nothing_elsewhere"
rm "$apps"; mv "$box/kept" "$apps"

mkdir -p build; mv build "$box/kept"; ln -s "$box/elsewhere" build
for script in build-app share; do
    try scripts/$script.sh
    check "$script refuses a build folder that points elsewhere" '[ $? != 0 ] && '"$nothing_elsewhere"
done
rm build; mv "$box/kept" build

ln -s "$box/elsewhere" "$box/link"
for script in build-app share install; do
    for place in "$box/elsewhere" "$box/link/deeper" "$box/elsewhere/../elsewhere"; do
        try scripts/$script.sh "$place"
        check "$script refuses to be sent to ${place#"$box/"}" '[ $? != 0 ] && '"$nothing_elsewhere && $old_is_there"
        rm -rf "$box/elsewhere"; mkdir "$box/elsewhere"
    done
done

lockf -k "${TMPDIR:-/tmp}/com.minhtu2501.video-editor.lock" sleep 5 &
sleep 0.5
try scripts/install.sh
check "refuses while another run is busy" '[ $? != 0 ] && '"$old_is_there && $nothing_left"
wait

echo old > "$zip"
break_command ditto 'exit 1'
try scripts/share.sh
check "keeps the earlier zip when packing fails" '[ $? != 0 ] && [ "$(cat "$zip")" = old ] && '"$nothing_left"
repair

try scripts/share.sh
check "packs a zip that unpacks to a sound app" '[ $? = 0 ] && ditto -x -k "$zip" "$box/unpacked" && codesign --verify "$box/unpacked/My Video.app" && '"$nothing_left"

rm "$zip"; mkdir "$zip"
try scripts/share.sh
check "refuses a folder with the name of the zip" '[ $? != 0 ] && [ -z "$(ls -A "$zip")" ] && '"$nothing_left"

rmdir "$zip"; echo old > "$box/elsewhere/file"; ln -s "$box/elsewhere/file" "$zip"
try scripts/share.sh
check "refuses a link with the name of the zip" '[ $? != 0 ] && [ -L "$zip" ] && [ "$(cat "$box/elsewhere/file")" = old ] && '"$nothing_left"

# The folder only appears once the zip is ready.
rm "$zip"
break_command codesign '/usr/bin/codesign "$@" || exit 1; case "$*" in *unpacked*) mkdir "build/My Video.zip";; esac'
try scripts/share.sh
check "does not put the zip inside a folder that appears late" '[ $? != 0 ] && [ -d "$zip" ] && [ -z "$(ls -A "$zip")" ] && '"$nothing_left"
repair

[ "$failures" = 0 ] && echo "All checks passed." || { echo "$failures failed."; exit 1; }
