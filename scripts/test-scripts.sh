#!/bin/bash
# Checks that installing and sharing never lose a working copy or write anywhere else.
# Runs on a temporary copy of the project with a temporary home folder, never on the real ones.
set -uo pipefail
cd "$(dirname "$0")/.."

box=$(mktemp -d)
server=""
trap '[ -z "$server" ] || kill "$server"; rm -rf "$box"' EXIT
mkdir -p "$box/home" "$box/project" "$box/elsewhere"
cp -R Package.swift install.sh Sources Tests scripts "$box/project/"
cd "$box/project"
apps="$box/home/Applications"
app="$apps/My Video.app"
zip="build/My-Video.zip"
failures=0

# Runs a script with the temporary home, and with the commands in $box/broken failing.
try() { HOME="$box/home" PATH="$box/broken:$PATH" "$@" >"$box/log" 2>&1; }
check() {
    if eval "$2" && ! grep -q "unbound variable\|syntax error" "$box/log"; then echo "ok    $1"; else echo "FAIL  $1"; sed 's/^/      /' "$box/log"; failures=$((failures + 1)); fi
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

# In the checks below another program changes the name, or a step fails, just before the given step of the script.
before() { break_command swift 'case "$*" in '"$1"') '"$2"';; esac; exec /usr/bin/swift "$@"'; }
mkdir -p "$box/theirs/Contents"
plutil -create xml1 "$box/theirs/Contents/Info.plist"
plutil -insert CFBundleIdentifier -string com.example.other "$box/theirs/Contents/Info.plist"
echo theirs > "$box/theirs/Contents/marker"
they_take_the_name="mv '$app' '$box/moved'; cp -R '$box/theirs' '$app'"
theirs_is_there='[ "$(cat "$app/Contents/marker")" = theirs ] && [ "$(cat "$box/moved/Contents/marker")" = old ]'

before '*move.swift\ swap*' 'exit 1'
try scripts/install.sh
check "keeps the earlier copy when exchanging it fails" '[ $? != 0 ] && '"$old_is_there && $nothing_left"

before '*--show-bin-path*' "$they_take_the_name"
try scripts/install.sh
check "leaves alone another app that takes the name during the build" '[ $? != 0 ] && '"$theirs_is_there && $nothing_left"
rm -rf "$box/moved"; put_app com.minhtu2501.video-editor

before '*move.swift\ swap*' "[ -e '$box/moved' ] || { $they_take_the_name; }"
try scripts/install.sh
check "puts back another app that takes the name at the last moment" '[ $? != 0 ] && '"$theirs_is_there && $nothing_left"
rm -rf "$box/moved"; put_app com.minhtu2501.video-editor

before '*move.swift\ swap*' "[ ! -e '$box/moved' ] || exit 1; $they_take_the_name"
try scripts/install.sh
check "keeps another app and says where when it cannot be put back" '[ $? != 0 ] && [ "$(cat "$apps"/.my-video.*/new/*/Contents/marker)" = theirs ] && grep -q "\.my-video\..*/new" "$box/log"'
rm -rf "$box/moved"; put_app com.minhtu2501.video-editor
theirs_is_kept='[ "$(cat "$apps"/.my-video.*/new/*/Contents/marker)" = theirs ] && grep -q "\.my-video\..*/new" "$box/log"'

before '*move.swift\ swap*' "[ -e '$box/new' ] || { $they_take_the_name; /usr/bin/swift \"\$@\"; mv '$app' '$box/new'; mkdir '$app'; echo later > '$app/marker'; exit 0; }"
try scripts/install.sh
check "keeps both when the name changes hands again before putting back" '[ $? != 0 ] && [ "$(cat "$app/marker")" = later ] && '"$theirs_is_kept"
rm -rf "$box/moved" "$box/new"; put_app com.minhtu2501.video-editor

before '*move.swift\ swap*' "$they_take_the_name; /usr/bin/swift \"\$@\"; kill -TERM \$PPID; exit 0"
try scripts/install.sh
check "keeps another app when stopped right after the exchange" '[ $? != 0 ] && '"$theirs_is_kept"
rm -rf "$box/moved"; put_app com.minhtu2501.video-editor

before '*move.swift\ swap*' "[ -e '$box/moved' ] || { cp -R '$app' '$box/moved'; mv '$app' '$box/first'; mv '$box/moved' '$app'; mv '$box/first' '$box/moved'; echo second > '$app/Contents/marker'; }"
try scripts/install.sh
check "puts back a different copy of this app too" '[ $? != 0 ] && [ "$(cat "$app/Contents/marker")" = second ] && '"$nothing_left"
rm -rf "$box/moved" "$apps"; mkdir "$apps"

before '*move.swift\ new*' "mkdir '$app'"
try scripts/install.sh
check "leaves alone an empty folder that takes the name during a first install" '[ $? != 0 ] && [ -d "$app" ] && [ -z "$(ls -A "$app")" ] && '"$nothing_left"
repair
put_app com.minhtu2501.video-editor

mv "$apps" "$box/kept"; ln -s "$box/elsewhere" "$apps"
try scripts/install.sh
check "refuses an Applications folder that points elsewhere" '[ $? != 0 ] && '"$nothing_elsewhere"
rm "$apps"; mv "$box/kept" "$apps"

mkdir -p build; mv build "$box/kept"; ln -s "$box/elsewhere" build
for script in build-app release; do
    try scripts/$script.sh
    check "$script refuses a build folder that points elsewhere" '[ $? != 0 ] && '"$nothing_elsewhere"
done
rm build; mv "$box/kept" build

ln -s "$box/elsewhere" "$box/link"
for script in build-app release install; do
    for place in "$box/elsewhere" "$box/link/deeper" "$box/elsewhere/../elsewhere"; do
        try scripts/$script.sh "$place"
        check "$script refuses to be sent to ${place#"$box/"}" '[ $? != 0 ] && '"$nothing_elsewhere && $old_is_there"
        rm -rf "$box/elsewhere"; mkdir "$box/elsewhere"
    done
done

lockf -k "$(getconf DARWIN_USER_TEMP_DIR)com.minhtu2501.video-editor.lock" sleep 5 &
sleep 0.5
try scripts/install.sh
check "refuses while another run is busy" '[ $? != 0 ] && '"$old_is_there && $nothing_left"
wait

echo old > "$zip"
break_command ditto 'exit 1'
try scripts/release.sh
check "keeps the earlier zip when packing fails" '[ $? != 0 ] && [ "$(cat "$zip")" = old ] && '"$nothing_left"
repair

break_command ditto "mkdir -p '$box/tmp'; env -u MY_VIDEO_LOCKED TMPDIR='$box/tmp' scripts/build-app.sh && touch '$box/got-in'; exec /usr/bin/ditto \"\$@\""
try scripts/release.sh
check "lets no other build in while packing" '[ $? = 0 ] && [ ! -e "$box/got-in" ] && '"$nothing_left"
repair

try scripts/release.sh
check "packs a zip that unpacks to a sound app" '[ $? = 0 ] && (cd build && shasum -c My-Video.zip.sha256) && ditto -x -k "$zip" "$box/unpacked" && codesign --verify "$box/unpacked/My Video.app" && '"$nothing_left"

mkdir -p "$box/github/release"; cp "$zip" "$zip.sha256" "$box/github/release/"
rm "$zip"; mkdir "$zip"
try scripts/release.sh
check "refuses a folder with the name of the zip" '[ $? != 0 ] && [ -z "$(ls -A "$zip")" ] && '"$nothing_left"

rmdir "$zip"; echo old > "$box/elsewhere/file"; ln -s "$box/elsewhere/file" "$zip"
try scripts/release.sh
check "refuses a link with the name of the zip" '[ $? != 0 ] && [ -L "$zip" ] && [ "$(cat "$box/elsewhere/file")" = old ] && '"$nothing_left"

# The folder only appears once the zip is ready.
rm "$zip"
break_command codesign '/usr/bin/codesign "$@" || exit 1; case "$*" in *unpacked*) mkdir "build/My-Video.zip";; esac'
try scripts/release.sh
check "does not put the zip inside a folder that appears late" '[ $? != 0 ] && [ -d "$zip" ] && [ -z "$(ls -A "$zip")" ] && '"$nothing_left"
repair

# Installing from the internet, with a server on this Mac that plays GitHub. The script itself runs unchanged: only
# `curl` is told to look for every address there and to trust the server's own certificate.
github="$box/github"
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=stand-in -keyout "$github/key.pem" -out "$github/cert.pem" \
    -config <(printf '[req]\ndistinguished_name=n\nx509_extensions=e\n[n]\n[e]\nsubjectAltName=DNS:github.com,DNS:release-assets.githubusercontent.com,DNS:example.com\n') 2>/dev/null
: > "$github/mode"
python3 scripts/stand-in-server.py "$github" 2>/dev/null &
server=$!
for _ in $(seq 50); do [ -s "$github/port" ] && break; sleep 0.1; done
use_stand_in() { repair; break_command curl "exec /usr/bin/curl --connect-to ::127.0.0.1:$(cat "$github/port") --cacert '$github/cert.pem' \"\$@\""; }
from_internet() { : > "$github/requests"; try sh -c 'cat install.sh | sh'; }
nothing_asked='[ ! -s "$github/requests" ]'
nothing_else='[ "$(ls -A "$box/home")" = Applications ] && '"$nothing_left"
use_stand_in

rm -rf "$apps"
for length in $(seq 1 150 "$(($(wc -c < install.sh) - 12))"); do head -c "$length" install.sh | HOME="$box/home" PATH="$box/broken:$PATH" sh >/dev/null 2>&1; done
check "curl install: a script that was cut off does nothing" '[ -z "$(ls -A "$box/home")" ] && '"$nothing_asked"

from_internet
check "curl install: into an empty home" '[ $? = 0 ] && codesign --verify --strict "$app" && [ -z "$(xattr -r "$app" | grep quarantine)" ] && '"$nothing_else"

put_app com.minhtu2501.video-editor
from_internet
check "curl install: replaces an earlier copy" '[ $? = 0 ] && [ ! -e "$app/Contents/marker" ] && codesign --verify "$app" && '"$nothing_else"

put_app com.minhtu2501.video-editor
for mode in "cut off" foreign unencrypted; do
    echo "$mode" > "$github/mode"
    from_internet
    check "curl install: refuses a download that is $mode" '[ $? != 0 ] && '"$old_is_there && $nothing_else"' && ! grep -q "^example.com" "$github/requests"'
done
: > "$github/mode"

cp "$github/release/My-Video.zip" "$box/good.zip"; printf x >> "$github/release/My-Video.zip"
from_internet
check "curl install: refuses a download that does not match its checksum" '[ $? != 0 ] && '"$old_is_there && $nothing_else"

mkdir "$box/wrong"; cp -R "$box/theirs" "$box/wrong/My Video.app"
ditto -c -k --keepParent "$box/wrong/My Video.app" "$github/release/My-Video.zip"
cp "$github/release/My-Video.zip.sha256" "$box/good.sha256"
(cd "$github/release" && shasum -a 256 My-Video.zip > My-Video.zip.sha256)
from_internet
check "curl install: refuses a release that contains another app" '[ $? != 0 ] && '"$old_is_there && $nothing_else"
mv "$box/good.zip" "$github/release/My-Video.zip"; mv "$box/good.sha256" "$github/release/My-Video.zip.sha256"

for kind in "sysctl echo 0" "sw_vers echo 13.7.2" "id echo 0" "pgrep exit 0"; do
    break_command "${kind%% *}" "${kind#* }"
    from_internet
    check "curl install: asks for nothing when “${kind}” rules it out" '[ $? != 0 ] && '"$old_is_there && $nothing_else && $nothing_asked"
    rm "$box/broken/${kind%% *}"
done

put_app com.example.other
from_internet
check "curl install: refuses to replace another app with the same name" '[ $? != 0 ] && '"$old_is_there && $nothing_else && $nothing_asked"

rm -rf "$apps"; mkdir "$apps"; echo mine > "$app"
from_internet
check "curl install: leaves alone a file with the same name" '[ $? != 0 ] && [ "$(cat "$app")" = mine ] && '"$nothing_else"

rm -rf "$apps"; ln -s "$box/elsewhere" "$apps"; rm -rf "$box/elsewhere"; mkdir "$box/elsewhere"
from_internet
check "curl install: refuses an Applications folder that points elsewhere" '[ $? != 0 ] && '"$nothing_elsewhere"
rm "$apps"; put_app com.minhtu2501.video-editor

break_command osascript 'exit 1'
from_internet
check "curl install: keeps the earlier copy when exchanging it fails" '[ $? != 0 ] && '"$old_is_there && $nothing_else"

rm -rf "$box/moved"
break_command osascript "[ -e '$box/moved' ] || { $they_take_the_name; }; exec /usr/bin/osascript \"\$@\""
from_internet
check "curl install: puts back another app that takes the name at the last moment" '[ $? != 0 ] && '"$theirs_is_there && $nothing_else"
rm -rf "$box/moved"; put_app com.minhtu2501.video-editor

break_command osascript "$they_take_the_name; /usr/bin/osascript \"\$@\"; kill -TERM \$PPID; exit 0"
from_internet
check "curl install: keeps another app when stopped right after the exchange" '[ $? != 0 ] && '"$theirs_is_kept"
rm -rf "$box/moved" "$apps"; mkdir "$apps"

break_command osascript "mkdir '$app'; exec /usr/bin/osascript \"\$@\""
from_internet
check "curl install: leaves alone an empty folder that takes the name" '[ $? != 0 ] && [ -d "$app" ] && [ -z "$(ls -A "$app")" ] && '"$nothing_left"
repair

[ "$failures" = 0 ] && echo "All checks passed." || { echo "$failures failed."; exit 1; }
