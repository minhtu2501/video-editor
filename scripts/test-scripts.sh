#!/bin/bash
# Checks that installing and sharing never lose a working copy or write anywhere else.
# Runs on a temporary copy of the project with a temporary home folder, never on the real ones.
set -uo pipefail
cd "$(dirname "$0")/.."

box=$(mktemp -d)
server=""
trap '[ -z "$server" ] || { kill "$server"; wait "$server"; } 2>/dev/null; rm -rf "$box"' EXIT
mkdir -p "$box/home" "$box/project" "$box/elsewhere"
cp -R Package.swift README.md install.sh Sources Tests scripts "$box/project/"
cd "$box/project"
# Two made-up songs, so that there is something to pack. Nobody plays them.
music=Sources/VideoEditor/Resources/Music
rm -rf "$music"; mkdir "$music"
add_song() { python3 - "$music" "$1" "$2" <<'EOF_SONG'
import hashlib, json, pathlib, sys
folder, name, sound = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3].encode() * 5000
file = folder / "catalog.json"
songs = json.loads(file.read_text())["songs"] if file.exists() else []
(folder / f"{name}.m4a").write_bytes(sound)
songs.append({"id": name, "title": {"en": "Sea", "vi": "Biển"}, "mood": {"en": "Calm", "vi": "Êm đềm"}, "author": "Nobody",
              "licence": "CC0 1.0 Universal", "licenceURL": "https://creativecommons.org/publicdomain/zero/1.0/",
              "source": "https://example.com/sea", "work": "La mer", "archive": "https://example.org/sea", "download": "https://example.com/sea.wav",
              "downloadSHA256": "0" * 64, "verified": "2026-12-30", "loudness": -16.5, "peak": 0.9, "sha256": hashlib.sha256(sound).hexdigest()})
file.write_text(json.dumps({"songs": songs}, ensure_ascii=False, indent=2))
EOF_SONG
}
add_song sea one; add_song old-boat two
scripts/check-music.py --write >/dev/null
apps="$box/home/Applications"
app="$apps/My Video.app"
version="$(plutil -extract CFBundleShortVersionString raw Sources/VideoEditor/Resources/Info.plist)"
release="build/release-$version"
zip="$release/My-Video.zip"
failures=0

# Runs a script with the temporary home, and with the commands in $box/broken failing.
# Python would keep notes of its own in the home folder.
try() { HOME="$box/home" PYTHONDONTWRITEBYTECODE=1 PATH="$box/broken:$PATH" "$@" >"$box/log" 2>&1; }
check() {
    if eval "$2" && ! grep -q "unbound variable\|syntax error" "$box/log"; then echo "ok    $1"; else echo "FAIL  $1"; sed 's/^/      /' "$box/log"; failures=$((failures + 1)); fi
}
# A stand-in for an app: make_app <where> <identifier> <version> <what its marker says>.
make_app() {
    mkdir -p "$1/Contents"
    plutil -create xml1 "$1/Contents/Info.plist"
    plutil -insert CFBundleIdentifier -string "$2" "$1/Contents/Info.plist"
    plutil -insert CFBundleShortVersionString -string "$3" "$1/Contents/Info.plist"
    echo "$4" > "$1/Contents/marker"
}
put_app() { rm -rf "$apps"; make_app "$app" "$1" "${2:-0.1}" old; }
break_command() { mkdir -p "$box/broken"; printf '#!/bin/bash\n%s\n' "$2" > "$box/broken/$1"; chmod +x "$box/broken/$1"; }
# Whether the real app is open on this Mac has nothing to do with these checks, so as a rule they see that it is not.
app_is_closed() { break_command pgrep 'exit 1'; }
repair() { rm -rf "$box/broken"; app_is_closed; }
repair
old_is_there='[ "$(cat "$app/Contents/marker")" = old ]'
nothing_left='[ -z "$(find "$apps" build -maxdepth 1 -name ".*" -mindepth 1 2>/dev/null)" ]'

# The file the app names as its icon is there, and is the one from the project. Follows the path of an app.
has_icon() { cmp -s "$1/Contents/Resources/$(plutil -extract CFBundleIconFile raw "$1/Contents/Info.plist").icns" Sources/VideoEditor/Resources/AppIcon.icns; }
nothing_elsewhere='[ -z "$(ls -A "$box/elsewhere")" ]'
# All the songs of the project are in it, with what is known about them, and nothing else.
has_music() { [ "$(ls "$1/Contents/Resources/Music")" = "$(ls "$music")" ] && cmp -s "$1/Contents/Resources/Music/sea.m4a" "$music/sea.m4a" && cmp -s "$1/Contents/Resources/Music/LICENSES.md" "$music/LICENSES.md"; }

try scripts/install.sh
check "installs into an empty home, with its icon and its music" '[ $? = 0 ] && codesign --verify "$app" && has_icon "$app" && has_music "$app" && '"$nothing_left"

# Songs only get in with a complete record. `change` is Python that is given the list of them as `songs`.
cp -R "$music" "$box/music"
bad_music() {
    python3 -c 'import json, sys
songs = json.load(open(sys.argv[1]))["songs"]
exec(sys.argv[2])
json.dump({"songs": songs}, open(sys.argv[1], "w"), ensure_ascii=False)' "$music/catalog.json" "$2"
    [ -z "${3:-}" ] || eval "$3"
    [ "${4:-}" = "not written again" ] || scripts/check-music.py --write >/dev/null 2>&1
    try scripts/check-music.py
    check "music: refuses $1" '[ $? != 0 ] && grep -q "The music cannot go into the app" "$box/log"'
    rm -rf "$music"; cp -R "$box/music" "$music"
}
try scripts/check-music.py
check "music: accepts songs with a complete record" '[ $? = 0 ] && grep -q "Songs that come with the app: 2" "$box/log" && grep -q "Nobody" "$music/LICENSES.md"'
for field in id title mood author work licence licenceURL source archive download downloadSHA256 verified loudness peak sha256; do
    bad_music "a song without “${field}”" "del songs[0]['$field']"
done
bad_music "a song with an empty author" 'songs[1]["author"] = " "'
bad_music "a song without a Vietnamese title" 'del songs[0]["title"]["vi"]'
bad_music "a song under another licence" 'songs[0]["licence"] = "CC BY 4.0"; songs[0]["licenceURL"] = "https://creativecommons.org/licenses/by/4.0/"'
bad_music "a song from nowhere in particular" 'songs[0]["source"] = "a friend"'
bad_music "a song that was verified on no real day" 'songs[0]["verified"] = "2026-02-30"'
bad_music "a song whose name is a path" 'songs[0]["id"] = "../sea"'
bad_music "two songs with the same name" 'songs.append(songs[0])'
bad_music "a song with another checksum" 'songs[0]["sha256"] = "0" * 64'
bad_music "a song that was changed" '' 'printf x >> "$music/sea.m4a"'
bad_music "a song whose file is missing" '' 'rm "$music/sea.m4a"'
bad_music "a file that nobody knows" '' 'echo sound > "$music/other.mp3"'
bad_music "licences that say something else" 'songs[0]["author"] = "Somebody"' '' "not written again"
bad_music "a list that is damaged" '' 'echo "{" > "$music/catalog.json"'

# A song that is prepared is a whole one, and the record is about the file that is really there.
python3 - "$box/tone.wav" <<'EOF_TONE'
import array, math, sys, wave
with wave.open(sys.argv[1], "wb") as file:
    file.setnchannels(1); file.setsampwidth(2); file.setframerate(44100)
    file.writeframes(array.array("h", (int(9000 * math.sin(index * 0.06)) for index in range(6 * 44100))).tobytes())
EOF_TONE
try scripts/prepare-music.sh "$box/tone.wav" tone
check "music: prepares a song, and says what is needed for its record" '[ $? = 0 ] && grep -q "6.0 seconds, from 0.00 to 6.00 of 6.00" "$box/log" && grep -q "\"peak\": 0.2" "$box/log" && grep -q "$(shasum -a 256 < "$music/tone.m4a" | cut -c1-64)" "$box/log"'
cp "$music/tone.m4a" "$box/tone.m4a"
try scripts/prepare-music.sh "$box/tone.wav" tone
check "music: never prepares a song over another one" '[ $? != 0 ] && ! grep -q sha256 "$box/log" && cmp -s "$music/tone.m4a" "$box/tone.m4a"'
rm "$music/tone.m4a"
# Somebody puts a file there while the song is being prepared.
break_command swift "[ \"\$1\" != scripts/move.swift ] || echo other > '$PWD/$music/tone.m4a'; exec /usr/bin/swift \"\$@\""
try scripts/prepare-music.sh "$box/tone.wav" tone
check "music: gives no record for a song that could not get its place" '[ $? != 0 ] && ! grep -q sha256 "$box/log" && [ "$(cat "$music/tone.m4a")" = other ]'
repair; rm "$music/tone.m4a"
try scripts/prepare-music.sh "$music/sea.m4a" tone
check "music: prepares nothing from a file that is not a song" '[ $? != 0 ] && ! grep -q sha256 "$box/log" && [ ! -e "$music/tone.m4a" ]'

# The songs that are to go online have a folder of their own, and the same rules. One made-up song is enough here.
online="$box/online"; packed=build/online-music
mkdir "$online"
try scripts/prepare-music.sh "$box/tone.wav" tone "$online"
check "online music: prepares a song in its own folder, with its size and length" '[ $? = 0 ] && [ ! -e "$music/tone.m4a" ] && grep -q "\"size\": $(stat -f %z "$online/tone.m4a")$\|\"size\": $(stat -f %z "$online/tone.m4a")," "$box/log" && grep -q "\"seconds\": 6.0" "$box/log"'
python3 - "$box/log" "$online/catalog.json" <<'EOF_ONLINE'
import json, sys
text = open(sys.argv[1]).read()
song = json.loads(text[text.index("{"):text.rindex("}") + 1])
song.update(title={"en": "Tone", "vi": "Âm"}, mood="gentle", author="Nobody", work="A", source="https://example.com/tone", archive="https://example.org/tone",
            download="https://example.com/tone.wav", verified="2026-12-30")
json.dump({"songs": [song]}, open(sys.argv[2], "w"), ensure_ascii=False)
EOF_ONLINE
try scripts/check-music.py --online "$online" --write
check "online music: accepts a complete record, and writes the licences" '[ $? = 0 ] && grep -q "Songs to go online: 1" "$box/log" && grep -q "Nobody" "$online/LICENSES.md"'
cp -R "$online" "$box/online-good"
bad_online() {
    python3 -c 'import json, sys
songs = json.load(open(sys.argv[1]))["songs"]
exec(sys.argv[2])
json.dump({"songs": songs}, open(sys.argv[1], "w"), ensure_ascii=False)' "$online/catalog.json" "$2"
    [ -z "${3:-}" ] || eval "$3"
    scripts/check-music.py --online "$online" --write >/dev/null 2>&1
    reason="${4:-The music cannot go online}"
    try scripts/pack-online-music.sh "$online"
    check "online music: refuses $1" '[ $? != 0 ] && grep -q "$reason" "$box/log" && [ ! -e "$packed" ] && '"$nothing_left"
    rm -rf "$online"; cp -R "$box/online-good" "$online"
}
for field in id title mood author work licence licenceURL source archive download downloadSHA256 verified loudness peak sha256 size seconds; do
    bad_online "a song without “${field}”" "del songs[0]['$field']"
done
bad_online "a song under another licence" 'songs[0]["licence"] = "CC BY 4.0"'
bad_online "a title that is too long" 'songs[0]["title"]["vi"] = "a" * 101'
bad_online "a title with something in it that nobody sees" 'songs[0]["title"]["en"] = "Tone\u202e"'
bad_online "too many songs" 'songs = [dict(songs[0], id=f"tone-{number}") for number in range(201)]' '' "there are 201 songs"
bad_online "a list that is too long for the app" 'songs[0]["work"] = "a" * 500000' '' "The app could not use this"
bad_online "a song that is not as long as it says" 'songs[0]["seconds"] = 600' '' "The app could not use this"
bad_online "a mood the app does not know" 'songs[0]["mood"] = "sad"'
bad_online "a song that is too large" 'songs[0]["size"] = 15000001'
bad_online "a song that is not as large as it says" 'songs[0]["size"] += 1'
bad_online "a song that was changed" '' 'printf x >> "$online/tone.m4a"'
bad_online "a file that nobody knows" '' 'echo sound > "$online/other.mp3"'
bad_online "a song that is not as loud as it says" 'songs[0]["loudness"] = -9' '' "The app could not use this"
try scripts/pack-online-music.sh "$online"
check "online music: packs the list, the licences and the song, and nothing else" '[ $? = 0 ] && [ "$(ls "$packed" | tr "\n" " ")" = "music-catalog.json music-licenses.md tone.m4a " ] && cmp -s "$packed/tone.m4a" "$online/tone.m4a" && grep -q "$(shasum -a 256 < "$packed/tone.m4a" | cut -c1-64)" "$packed/music-catalog.json" && '"$nothing_left"
echo mine > "$packed/mine"
try scripts/pack-online-music.sh "$online"
check "online music: leaves alone what was packed before" '[ $? != 0 ] && [ "$(cat "$packed/mine")" = mine ] && '"$nothing_left"
rm -rf "$packed"

rm -rf "$apps"; put_app com.minhtu2501.video-editor; printf x >> "$music/sea.m4a"
try scripts/install.sh
check "music: keeps the earlier copy, and builds nothing, when a song was changed" '[ $? != 0 ] && '"$old_is_there && $nothing_left"
rm -rf "$music"; cp -R "$box/music" "$music"
rm -rf "$apps"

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
make_app "$box/theirs" com.example.other 1.0 theirs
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

old_release='[ "$(cat "$zip")" = old ] && [ "$(cat "$zip.sha256")" = sum ]'
mkdir -p "$release"; echo old > "$zip"; echo sum > "$zip.sha256"
break_command ditto 'exit 1'
try scripts/release.sh
check "keeps the earlier release when packing fails" '[ $? != 0 ] && '"$old_release && $nothing_left"
repair

before '*move.swift\ swap*release*' 'exit 1'
try scripts/release.sh
check "keeps the earlier zip and checksum together when exchanging them fails" '[ $? != 0 ] && '"$old_release && $nothing_left"
repair

break_command ditto "mkdir -p '$box/tmp'; env -u MY_VIDEO_LOCKED TMPDIR='$box/tmp' scripts/build-app.sh && touch '$box/got-in'; exec /usr/bin/ditto \"\$@\""
try scripts/release.sh
check "lets no other build in while packing" '[ $? = 0 ] && [ ! -e "$box/got-in" ] && '"$nothing_left"
repair

rm -rf "$release"
try scripts/release.sh
check "packs a zip that unpacks to a sound app with its icon and its music" '[ $? = 0 ] && (cd "$release" && shasum -c My-Video.zip.sha256) && ditto -x -k "$zip" "$box/unpacked" && codesign --verify --strict "$box/unpacked/My Video.app" && has_icon "$box/unpacked/My Video.app" && has_music "$box/unpacked/My Video.app" && [ "$(ls "$release" | wc -l)" -eq 2 ] && '"$nothing_left"
mkdir -p "$box/github"; cp -R "$release" "$box/github/release"

echo mine > "$release/notes"
try scripts/release.sh
check "refuses a release folder that holds something else" '[ $? != 0 ] && [ "$(cat "$release/notes")" = mine ] && '"$nothing_left"

rm -rf "$release"; echo mine > "$box/elsewhere/file"; ln -s "$box/elsewhere" "$release"
try scripts/release.sh
check "refuses a link with the name of the release folder" '[ $? != 0 ] && [ -L "$release" ] && [ "$(ls "$box/elsewhere")" = file ] && '"$nothing_left"

# A folder that only appears once the release is ready.
rm "$release"
break_command codesign '/usr/bin/codesign "$@" || exit 1; case "$*" in *unpacked*) mkdir "build/release-'"$version"'"; echo mine > "build/release-'"$version"'/notes";; esac'
try scripts/release.sh
check "puts back a release folder that appears late and holds something else" '[ $? != 0 ] && [ "$(ls -A "$release")" = notes ] && [ "$(cat "$release/notes")" = mine ] && '"$nothing_left"
repair

# Installing from the internet, with a server on this Mac that plays GitHub. The line from the README and the script run
# unchanged: only `curl` is told to look for every address there and to trust the server's own certificate.
github="$box/github"
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=stand-in -keyout "$github/key.pem" -out "$github/cert.pem" \
    -config <(printf '[req]\ndistinguished_name=n\nx509_extensions=e\n[n]\n[e]\nsubjectAltName=DNS:raw.githubusercontent.com,DNS:github.com,DNS:release-assets.githubusercontent.com,DNS:example.com\n') 2>/dev/null
: > "$github/mode"
cp install.sh "$github/"
python3 scripts/stand-in-server.py "$github" "$version" 2>/dev/null &
server=$!
for _ in $(seq 50); do [ -s "$github/port" ] && break; sleep 0.1; done
# The first argument stays the first, because only there `-q` keeps the user's own settings for curl out.
stand_in="--connect-to ::127.0.0.1:$(cat "$github/port") --cacert '$github/cert.pem'"
use_stand_in() { repair; break_command curl "first=\$1; shift; exec /usr/bin/curl \"\$first\" $stand_in \"\$@\""; }
# Like the curl of macOS 14.0, which only looks at the size a server admits to.
use_old_curl() {
    break_command curl "a=(); while [ \$# != 0 ]; do if [ \"\$1\" = --max-filesize ]; then shift; else a+=(\"\$1\"); fi; shift; done
        exec /usr/bin/curl \"\${a[0]}\" $stand_in \"\${a[@]:1}\""
}
# Another program does something just before the installer gives the app its name.
on_exchange() { break_command osascript "case \"\$*\" in *renamex_np*) $1;; esac; exec /usr/bin/osascript \"\$@\""; }
line="$(grep -m 1 'https://raw.githubusercontent.com/.*/install.sh' README.md)"
from_internet() { : > "$github/requests"; mkdir -p "$box/tmp"; TMPDIR="$box/tmp" try zsh -c "$line"; }
no_files_asked='! grep -q "My-Video" "$github/requests"'
no_temporary_files='[ -z "$(ls -A "$box/tmp")" ]'
nothing_else='[ "$(ls -A "$box/home")" = Applications ] && '"$nothing_left && $no_temporary_files"
home_is_empty='[ -z "$(ls -A "$box/home")" ] && '"$no_temporary_files"
# Puts another release on the server, for as long as the check needs it.
publish() { cp "$1" "$github/release/My-Video.zip"; (cd "$github/release" && shasum -a 256 My-Video.zip > My-Video.zip.sha256); }
cp "$github/release/My-Video.zip" "$box/good.zip"
use_stand_in

check "curl install: the README and the script name the same line" '[ -n "$line" ] && grep -qF "#   $line" install.sh'

rm -rf "$apps"; mkdir -p "$box/tmp"; : > "$github/requests"
for length in $(seq 1 150 "$(($(wc -c < install.sh) - 12))"); do HOME="$box/home" TMPDIR="$box/tmp" PATH="$box/broken:$PATH" sh -c "$(head -c "$length" install.sh)" >/dev/null 2>&1; done
check "curl install: a script that was cut off does nothing" "$home_is_empty"' && [ ! -s "$github/requests" ]'

use_old_curl
for mode in "installer cut off" "installer moved" "installer too long"; do
    echo "$mode" > "$github/mode"
    from_internet
    check "curl install: does nothing with an ${mode/installer/installer that was}" '[ $? != 0 ] && '"$home_is_empty"' && [ "$(wc -l < "$github/requests")" -eq 1 ]'
done
use_stand_in
: > "$github/mode"

printf 'user-agent = "from-curlrc"\nremote-name-all\n' > "$box/home/.curlrc"
from_internet
check "curl install: into an empty home, without the settings the user has for curl" '[ $? = 0 ] && codesign --verify --strict "$app" && [ -z "$(xattr -r "$app" | grep quarantine)" ] && [ "$(wc -l < "$github/requests")" -eq 6 ] && ! grep -q from-curlrc "$github/requests" && [ "$(ls "$box/home")" = Applications ] && '"$nothing_left && $no_temporary_files"
rm "$box/home/.curlrc"

put_app com.minhtu2501.video-editor
from_internet
check "curl install: replaces an earlier copy, which had no icon" '[ $? = 0 ] && [ ! -e "$app/Contents/marker" ] && has_icon "$app" && codesign --verify "$app" && '"$nothing_else"

put_app com.minhtu2501.video-editor "$version"
from_internet
check "curl install: repairs a copy of the same version" '[ $? = 0 ] && [ ! -e "$app/Contents/marker" ] && codesign --verify "$app" && '"$nothing_else"

put_app com.minhtu2501.video-editor "$version.1"
from_internet
check "curl install: does not go back to an older version" '[ $? != 0 ] && '"$old_is_there && $nothing_else"

put_app com.minhtu2501.video-editor
for mode in "of another project" "without a version" "not there yet"; do
    echo "$mode" > "$github/mode"
    from_internet
    check "curl install: refuses a release that is $mode" '[ $? != 0 ] && '"$old_is_there && $nothing_else && $no_files_asked"
done
for mode in "cut off" foreign unencrypted "from another project" "from another port" "with a login"; do
    echo "$mode" > "$github/mode"
    from_internet
    check "curl install: refuses a download that is $mode" '[ $? != 0 ] && '"$old_is_there && $nothing_else"' && ! grep -qE "^example.com|/other/" "$github/requests"'
done

echo endless > "$github/mode"
use_old_curl
break_command shasum "find '$box/tmp' '$apps' -size +1000k > '$box/large'; exec /usr/bin/shasum \"\$@\""; : > "$box/large"
from_internet
check "curl install: stops a download that never ends" '[ $? != 0 ] && [ ! -s "$box/large" ] && ! grep -q "My-Video.zip " "$github/requests" && '"$old_is_there && $nothing_else"
: > "$github/mode"; use_stand_in

rm -rf "$apps"; printf x >> "$github/release/My-Video.zip"
from_internet
check "curl install: refuses a download that does not match its checksum, and leaves no folder" '[ $? != 0 ] && '"$home_is_empty"
put_app com.minhtu2501.video-editor

mkdir "$box/bad"; python3 scripts/bad-zips.py "$box/good.zip" "$box/bad"
# That a file is larger than the list says only shows while unpacking. No more than the size on the list may be written.
break_command tar "/usr/bin/tar \"\$@\"; status=\$?; [ \"\$1\" != -xf ] || find '$apps' -name large -size +0 -size -2 > '$box/written'; exit \$status"
for file in "$box/bad/"*.zip; do
    name="$(basename "$file" .zip)"
    publish "$file"; rm -f "$box/written"
    unpacked_nothing='[ ! -e "$box/written" ]'
    [ "$name" != "larger than it says" ] || unpacked_nothing='[ -s "$box/written" ]'
    from_internet
    check "curl install: refuses to unpack a zip with: $name" '[ $? != 0 ] && '"$unpacked_nothing && $old_is_there && $nothing_else"' && [ ! -e /tmp/my-video-escaped ] && [ -z "$(find "$box" -name "escaped*")" ]'
done
rm "$box/broken/tar"

# The good app with one thing changed, properly signed again.
changed() {
    rm -rf "$box/changed"; mkdir "$box/changed"; ditto -x -k "$box/good.zip" "$box/changed"
    (cd "$box/changed/My Video.app/Contents" && eval "$2") && codesign --force --sign - "$box/changed/My Video.app" 2>/dev/null
    ditto -c -k --norsrc --keepParent "$box/changed/My Video.app" "$box/changed.zip"; publish "$box/changed.zip"
    from_internet
    check "curl install: refuses a release that $1" '[ $? != 0 ] && '"$old_is_there && $nothing_else"
}
changed "contains another app" 'plutil -replace CFBundleIdentifier -string com.example.other Info.plist'
changed "contains another version than it says" 'plutil -replace CFBundleShortVersionString -string 98.0 Info.plist'
changed "needs a newer macOS" 'plutil -replace LSMinimumSystemVersion -string 99.0 Info.plist'
changed "does not say which macOS it needs" 'plutil -remove LSMinimumSystemVersion Info.plist'
changed "says something odd about the macOS it needs" 'plutil -replace LSMinimumSystemVersion -string any Info.plist'
changed "is only for Intel" 'lipo /usr/bin/true -thin x86_64 -output MacOS/VideoEditor'
publish "$box/good.zip"

for kind in "sysctl echo 0" "sw_vers echo 13.7.2" "id echo 0" "pgrep exit 0"; do
    break_command "${kind%% *}" "${kind#* }"
    from_internet
    check "curl install: asks for nothing when “${kind}” rules it out" '[ $? != 0 ] && '"$old_is_there && $nothing_else && $no_files_asked"
    rm "$box/broken/${kind%% *}"
done
app_is_closed

put_app com.example.other
from_internet
check "curl install: refuses to replace another app with the same name" '[ $? != 0 ] && '"$old_is_there && $nothing_else && $no_files_asked"

rm -rf "$apps"; mkdir "$apps"; echo mine > "$app"
from_internet
check "curl install: leaves alone a file with the same name" '[ $? != 0 ] && [ "$(cat "$app")" = mine ] && '"$nothing_else"

rm -rf "$apps"; ln -s "$box/elsewhere" "$apps"; rm -rf "$box/elsewhere"; mkdir "$box/elsewhere"
from_internet
check "curl install: refuses an Applications folder that points elsewhere" '[ $? != 0 ] && '"$nothing_elsewhere"
rm "$apps"; put_app com.minhtu2501.video-editor

on_exchange 'exit 1'
from_internet
check "curl install: keeps the earlier copy when exchanging it fails" '[ $? != 0 ] && '"$old_is_there && $nothing_else"

# An update inside the app may finish while the installer is still busy.
make_app "$box/newer" com.minhtu2501.video-editor 99.0 newer
newer_arrives="[ -e '$box/moved' ] || { mv '$app' '$box/moved'; cp -R '$box/newer' '$app'; }"
newer_is_there='[ "$(cat "$app/Contents/marker")" = newer ]'
rm -rf "$box/moved"
break_command tar "$newer_arrives; exec /usr/bin/tar \"\$@\""
from_internet
check "curl install: keeps a newer version that arrives during the download" '[ $? != 0 ] && '"$newer_is_there && $nothing_else"
rm "$box/broken/tar"; rm -rf "$box/moved"; put_app com.minhtu2501.video-editor

on_exchange "$newer_arrives"
from_internet
check "curl install: puts back a newer version that arrives at the last moment" '[ $? != 0 ] && '"$newer_is_there && $nothing_else"
rm -rf "$box/moved"; put_app com.minhtu2501.video-editor

on_exchange "[ -e '$box/moved' ] || { $they_take_the_name; }"
from_internet
check "curl install: puts back another app that takes the name at the last moment" '[ $? != 0 ] && '"$theirs_is_there && $nothing_else"
rm -rf "$box/moved"; put_app com.minhtu2501.video-editor

they_replace_the_new="staged=\"\${@: -2:1}\"; mv \"\$staged\" '$box/moved'; cp -R '$box/theirs' \"\$staged\""
on_exchange "$they_replace_the_new"
from_internet
check "curl install: keeps the earlier copy and says where when the new one is replaced at the last moment" '[ $? != 0 ] && [ "$(cat "$apps"/.my-video.*/new/*/Contents/marker)" = old ] && grep -q "\.my-video\..*/new" "$box/log"'
rm -rf "$box/moved"; put_app com.minhtu2501.video-editor

on_exchange "$they_take_the_name; /usr/bin/osascript \"\$@\"; kill -TERM \$PPID; exit 0"
from_internet
check "curl install: keeps another app when stopped right after the exchange" '[ $? != 0 ] && '"$theirs_is_kept"
rm -rf "$box/moved" "$apps"; mkdir "$apps"

on_exchange "mkdir '$app'"
from_internet
check "curl install: leaves alone an empty folder that takes the name" '[ $? != 0 ] && [ -d "$app" ] && [ -z "$(ls -A "$app")" ] && '"$nothing_left"

rm -rf "$apps"; mkdir "$apps"
on_exchange "$they_replace_the_new"
from_internet
check "curl install: does not call it done when the new app is replaced at the last moment" '[ $? != 0 ] && [ "$(cat "$app/Contents/marker")" = theirs ] && ! grep -q "Đã cài xong" "$box/log" && '"$nothing_left"
rm -rf "$box/moved" "$app"

on_exchange "/usr/bin/osascript \"\$@\"; $they_take_the_name; exit 0"
from_internet
check "curl install: does not call it done when something else takes the name right after" '[ $? != 0 ] && [ "$(cat "$app/Contents/marker")" = theirs ] && ! grep -q "Đã cài xong" "$box/log" && '"$nothing_left"
rm -rf "$box/moved"; put_app com.minhtu2501.video-editor

# The installer and the app agree on locking the Applications folder itself.
take_lock="HOME='$HOME' python3 -c 'import fcntl, os, sys, time; fcntl.flock(os.open(sys.argv[1], os.O_RDONLY), fcntl.LOCK_EX | fcntl.LOCK_NB); open(sys.argv[2], \"w\"); time.sleep(float(sys.argv[3]))' '$apps' '$box/got-in'"
on_exchange "$take_lock 0"
from_internet
check "curl install: lets no update in while it exchanges the app" '[ $? = 0 ] && [ ! -e "$box/got-in" ] && codesign --verify "$app" && '"$nothing_else"

put_app com.minhtu2501.video-editor; use_stand_in
eval "$take_lock 60" 2>/dev/null & holder=$!
for _ in $(seq 50); do [ -e "$box/got-in" ] && break; sleep 0.1; done
from_internet
check "curl install: waits its turn while an update is under way" '[ $? != 0 ] && '"$old_is_there && $nothing_else"
{ kill "$holder"; wait "$holder"; } 2>/dev/null
repair

[ "$failures" = 0 ] && echo "All checks passed." || { echo "$failures failed."; exit 1; }
