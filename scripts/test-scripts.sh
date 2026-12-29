#!/bin/bash
# Checks that installing and sharing never lose a working copy. Uses a temporary home folder, never the real one.
set -uo pipefail
cd "$(dirname "$0")/.."

box=$(mktemp -d)
trap 'rm -rf "$box"' EXIT
apps="$box/home/Applications"
app="$apps/My Video.app"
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
nothing_left='[ -z "$(find "$apps" "$box/out" -maxdepth 1 -name ".*" -mindepth 1 2>/dev/null)" ]'

mkdir -p "$box/home" "$box/out"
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
break_command mv 'case "$1" in *new/*) exit 1;; esac; exec /bin/mv "$@"'
try scripts/install.sh
check "brings the earlier copy back when putting the new one in place fails" '[ $? != 0 ] && '"$old_is_there && $nothing_left"
repair

mv "$apps" "$box/elsewhere"; ln -s "$box/elsewhere" "$apps"
try scripts/install.sh
check "refuses an Applications folder that points elsewhere" '[ $? != 0 ] && '"$old_is_there"
rm "$apps"; mv "$box/elsewhere" "$apps"

lockf -k "${TMPDIR:-/tmp}/com.minhtu2501.video-editor.lock" sleep 5 &
sleep 0.5
try scripts/install.sh
check "refuses while another run is busy" '[ $? != 0 ] && '"$old_is_there && $nothing_left"
wait

echo old > "$box/out/My Video.zip"
break_command ditto 'exit 1'
try scripts/share.sh "$box/out"
check "keeps the earlier zip when packing fails" '[ $? != 0 ] && [ "$(cat "$box/out/My Video.zip")" = old ] && '"$nothing_left"
repair

try scripts/share.sh "$box/out"
check "packs a zip that unpacks to a sound app" '[ $? = 0 ] && ditto -x -k "$box/out/My Video.zip" "$box/unpacked" && codesign --verify "$box/unpacked/My Video.app" && '"$nothing_left"

[ "$failures" = 0 ] && echo "All checks passed." || { echo "$failures failed."; exit 1; }
