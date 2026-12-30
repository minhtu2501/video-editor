#!/usr/bin/env python3
"""Makes sure that every song that comes with the app may be used, and that it is the file it is said to be.

    scripts/check-music.py            checks the songs, and fails if anything is missing or different
    scripts/check-music.py --write    writes LICENSES.md again after a change to catalog.json, then checks
    scripts/check-music.py <folder>   checks, then puts the songs into this new folder; for scripts/build-app.sh

`catalog.json` has all there is to know about each song, and the song itself is next to it, called `<id>.m4a`.

With `--online <songs>` in front, all of this is about the songs in the folder <songs>, which the app offers online. They are
held to the same rules. The new folder is then what goes online, see scripts/pack-online-music.sh.
"""
import datetime, hashlib, json, pathlib, re, sys, unicodedata

arguments = sys.argv[1:]
is_online = arguments[:1] == ["--online"]
if is_online and len(arguments) < 2:
    sys.exit(__doc__)
music = pathlib.Path(arguments[1]).resolve() if is_online else pathlib.Path(__file__).resolve().parent.parent / "Sources/VideoEditor/Resources/Music"
arguments = arguments[2:] if is_online else arguments
# What they are called where the app looks for them, `OnlineMusic` in the engine.
list_name, licenses_name = ("music-catalog.json", "music-licenses.md") if is_online else ("catalog.json", "LICENSES.md")
# The owner's decision: nothing else, because these ask for nothing, not even for a name in the video.
licence, licence_url = "CC0 1.0 Universal", "https://creativecommons.org/publicdomain/zero/1.0/"

problems = []
refusal = "The music cannot go online" if is_online else "The music cannot go into the app"


def is_words(value):
    return isinstance(value, str) and value.strip() == value != "" and "\n" not in value


def is_day(value):
    try:
        return isinstance(value, str) and str(datetime.date.fromisoformat(value)) == value <= str(datetime.date.today())
    except ValueError:
        return False


in_both = lambda value: isinstance(value, dict) and set(value) == {"en", "vi"} and all(map(is_words, value.values()))
is_page = lambda value: is_words(value) and re.fullmatch(r"https://[^\s/<>|]+\.[^\s/<>|]+/[^\s<>|]*", value) is not None
is_sum = lambda value: isinstance(value, str) and re.fullmatch(r"[0-9a-f]{64}", value) is not None
fields = {
    "id": lambda value: isinstance(value, str) and re.fullmatch(r"[a-z0-9]+(-[a-z0-9]+)*", value) is not None,
    "title": in_both,
    "mood": in_both,
    "author": is_words,
    "work": is_words,  # what the author calls it
    "licence": lambda value: value == licence,
    "licenceURL": lambda value: value == licence_url,
    "source": is_page,
    "archive": is_page,  # that page as somebody else has kept it
    "download": is_page,  # what `sha256` was made of
    "downloadSHA256": is_sum,
    "verified": is_day,
    "loudness": lambda value: type(value) in (int, float) and -60 < value < 0,
    "peak": lambda value: type(value) in (int, float) and 0 < value < 2,
    "sha256": is_sum,
}
if is_online:
    # The app says these in its own words, and lets people choose by them.
    fields["mood"] = lambda value: value in ("gentle", "happy", "peaceful", "nostalgic", "festive")
    # Nothing that cannot be seen, and nothing longer than a row can show.
    fields["title"] = lambda value: in_both(value) and all(len(text) <= 100 and not any(unicodedata.category(letter) in ("Cc", "Cf", "Zl", "Zp") for letter in text) for text in value.values())
    # More than this the app does not download. `OnlineSong` in OnlineMusic.swift has the same limits.
    fields["size"] = lambda value: type(value) is int and 0 < value <= 15_000_000
    fields["seconds"] = lambda value: type(value) in (int, float) and 5 <= value <= 900


def described(songs):
    lines = ["# Music that the app offers online" if is_online else "# Music that comes with the app", "",
             f"Written by `scripts/check-music.py {'--online <songs> ' if is_online else ''}--write` from `catalog.json`{', which is published as `music-catalog.json`' if is_online else ''}. Do not change it by hand.", "",
             "Each song was offered under the licence below, on the page named as its source, on the day it was verified. The licence asks for no credit.",
             "Nothing else is claimed here. In particular, nobody has checked how other websites treat these songs."]
    if not songs:
        lines += ["", "There are no songs yet."]
    for song in songs:
        lines += ["", f"## {song['title']['en']} / {song['title']['vi']}", "",
                  f"- File: `{song['id']}.m4a`", f"- Mood: {song['mood'] if is_online else song['mood']['en'] + ' / ' + song['mood']['vi']}", f"- Author: {song['author']}", f"- Called by its author: {song['work']}",
                  f"- Licence: [{song['licence']}]({song['licenceURL']})", f"- Source: <{song['source']}>",
                  f"- The source as archived: <{song['archive']}>", f"- Verified: {song['verified']}",
                  f"- Made from: <{song['download']}>, SHA-256 `{song['downloadSHA256']}`", f"- SHA-256: `{song['sha256']}`"]
    return "\n".join(lines) + "\n"


def finish():
    if problems:
        sys.exit("\n".join([refusal + ":"] + [f"- {problem}" for problem in problems]))


if len(arguments) > 1:
    sys.exit(__doc__)
try:
    catalog = json.loads((music / "catalog.json").read_bytes())
    songs = catalog["songs"]
    assert set(catalog) == {"songs"} and isinstance(songs, list) and all(isinstance(song, dict) for song in songs)
except (OSError, ValueError, KeyError, TypeError, AssertionError) as error:
    sys.exit(f"{refusal}: catalog.json cannot be read ({error or 'it is not a list of songs'}).")

if is_online and len(songs) > 200:
    problems.append(f"there are {len(songs)} songs, and the app takes a list of 200")
files = {}
for number, song in enumerate(songs, 1):
    name = song.get("id") if fields["id"](song.get("id")) else f"song {number}"
    for field, is_right in fields.items():
        if field not in song:
            problems.append(f"{name}: “{field}” is missing")
        elif not is_right(song[field]):
            problems.append(f"{name}: “{field}” is not right: {song[field]!r}")
    problems += [f"{name}: nobody knows what “{field}” means" for field in song if field not in fields]
    if not fields["id"](song.get("id")):
        continue
    if name in files:
        problems.append(f"{name}: there are two of them")
    file = music / f"{name}.m4a"
    if file.is_symlink() or not file.is_file():
        problems.append(f"{name}: {file.name} is missing")
        continue
    files[name] = file.read_bytes()
    if hashlib.sha256(files[name]).hexdigest() != song.get("sha256"):
        problems.append(f"{name}: {file.name} is another file than the one that was verified")
    if is_online and len(files[name]) != song.get("size"):
        problems.append(f"{name}: {file.name} has {len(files[name])} bytes")
known = {"catalog.json", "LICENSES.md", ".DS_Store"} | {f"{name}.m4a" for name in files}
problems += [f"{file.name}: nothing is known about this file" for file in sorted(music.iterdir()) if file.name not in known]
finish()

licenses = music / "LICENSES.md"
if arguments == ["--write"]:
    licenses.write_text(described(songs), encoding="utf-8")
if not licenses.is_file() or licenses.read_text(encoding="utf-8") != described(songs):
    problems.append("LICENSES.md says something else than catalog.json. Run this with --write")
finish()

if arguments and arguments != ["--write"]:
    target = pathlib.Path(arguments[0])
    target.mkdir()
    (target / list_name).write_text(json.dumps(catalog, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    (target / licenses_name).write_text(described(songs), encoding="utf-8")
    for name, data in files.items():
        (target / f"{name}.m4a").write_bytes(data)
print(f"{'Songs to go online' if is_online else 'Songs that come with the app'}: {len(songs)}")
