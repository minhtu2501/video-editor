# My Video

A small Mac app for people who are not comfortable with computers. Choose some photos and videos, from folders or from the Photos app, mark the parts of the videos worth keeping while watching them, add music if you like, and save one finished video. It works offline, apart from looking for a new version of itself and from songs the user gets from the internet, and never changes the original files. Unfinished work is kept when the app is closed. The app speaks Vietnamese; English is included for development.

Works on Macs with Apple silicon and macOS 14 or newer. See [docs/plan.md](docs/plan.md) for the product plan.

## Install

Installing is the one time Terminal is needed. Open **Terminal**, paste this line and press Return. It asks for no password and needs no developer tools. It works once the first release is published.

```sh
(f=$(mktemp "${TMPDIR:-/tmp}/my-video.XXXXXX") && trap 'rm -f "$f"' EXIT && c=$(ulimit -f 200; curl -qfsS --max-time 60 -o "$f" -w '%{http_code}' https://raw.githubusercontent.com/minhtu2501/video-editor/main/install.sh) && [ "$c" = 200 ] && sh "$f")
```

The line fetches [install.sh](install.sh) into a temporary file and runs it only if it arrived whole and is not too large. The script downloads the latest [release](https://github.com/minhtu2501/video-editor/releases) into a temporary folder and compares it with its checksum. Only then does it put the app in `~/Applications`. An earlier copy is replaced only once the new one is complete, and never by an older version. The line also repairs a copy of the same version, and replaces the test version 0.1. Close the app first. Afterwards open **My Video** (shown as **Video của tôi** on a Mac in Vietnamese) from Launchpad (called Apps since macOS 26), Spotlight or that folder; they may need a moment to notice it.

macOS blocks apps that come from a web browser or a message unless Apple has checked them, and this one is not. Files fetched by `curl` do not get the mark that causes this. This was tried on one Mac only (Apple silicon, macOS 27.3, administrator account), where the app opened without a question or a password. How a second Mac, a standard account, a managed Mac or macOS 14 behaves is not known yet; an organisation may block such apps altogether. Do not send the zip from the release by mail or chat, because it would be blocked.

## Updates

Every time the app starts, it asks GitHub for the number of the latest release. That is one small request, and nothing else is downloaded before the user agrees. If GitHub cannot be reached, or gives no usable answer, the app says nothing and asks again at the next start. (Versions 1.0 and 1.1 ask at most once a day, so they may offer a new release only at the first start after a day has passed.)

If there is a newer release, the start screen says **Ứng dụng có bản mới**, with the buttons **Cập nhật** (Update) and **Để sau** (Later). The message never appears once the user has chosen photos or videos. **Để sau** puts it away until the next start. After **Cập nhật** the app downloads and checks the new version, puts it in its own place and opens it. The earlier version is kept until the new one has opened. If something goes wrong before that, the earlier version stays or gets its place back, and the screen says so. While it is under way, **Dừng cập nhật** (Stop Updating) leaves everything as it was. In the rare case that the earlier version cannot be put back, a button shows it in Finder, and the line above installs the app again.

## What protects a download

The app has no Apple Developer ID. What vouches for a download is the encrypted connection to GitHub and the checksum published in the same release. That protects against a download that is broken or changed on its way. It does **not** protect against someone who gets into the GitHub account, because they could replace the app and its checksum together.

Both the installer and the app

- only use HTTPS and the exact addresses of this project's releases, take the app and its checksum from the same release, and follow a download only to GitHub's own storage;
- limit the size of every download, and look through the zip before unpacking it: it may hold nothing but the app, as ordinary files, and not too many or too large;
- accept only this app, in the version the release says it is, with an intact signature, for Apple silicon and for the macOS it runs on;
- replace exactly the copy they looked at before, and only with a version that is not older. If another copy takes its place meanwhile, that one stays. The installer and the app also keep each other waiting, so only one of them replaces the app at a time.

## Publish a release

1. Raise `CFBundleShortVersionString` in `Sources/VideoEditor/Resources/Info.plist`, for example to `1.6`, add one to `CFBundleVersion`, and commit. Installed apps only offer a release with a higher number.
2. Run the tests (see below), then `scripts/release.sh`. It builds the app, checks the zip by the same rules as the installer, and writes the folder `build/release-<version>` with `My-Video.zip` and `My-Video.zip.sha256`. It publishes nothing.
3. Push the commit, then publish. The tag has to be `v` and the same version number, and the two files have to keep their names.

```sh
version="$(plutil -extract CFBundleShortVersionString raw Sources/VideoEditor/Resources/Info.plist)"
gh release create "v$version" "build/release-$version/My-Video.zip" "build/release-$version/My-Video.zip.sha256" \
    --repo minhtu2501/video-editor --target "$(git rev-parse HEAD)" --title "My Video $version" --notes "What is new"
```

From that moment new installations get this version, and installed apps offer it the next time they are started (versions 1.0 and 1.1 up to a day later). Drafts and pre-releases are not offered to anyone.

## What goes through the internet, and when

There are only these requests, all of them to GitHub, encrypted, and without an account, a cookie or a password:

| When | What is asked for | From |
| --- | --- | --- |
| at every start of the app | the number of the latest release | `api.github.com` |
| after **Cập nhật** (Update) | that release, see above | `github.com`, which passes it on to its storage |
| when the user opens **Nhạc trên mạng** (More Online) in the music window, once until the app is closed; again if there was nothing or if it failed, when they open it again or press **Thử lại** (Try Again) | the list of songs | the same |
| after **Nghe thử** (Listen), **Dùng bài này** (Use This Song), **Tải lại bài nhạc** (Download Again) or **Thử lại** at one of these songs, unless it is on this Mac already | that song | the same |

GitHub sees what every website sees: the address of the internet connection, which file is asked for (so also which of the songs on the list), and the name and version of the app and of parts of macOS, which macOS adds by itself. Nothing is sent about the user, their photos, videos or songs, and nothing is counted. Nobody who stays away from the online songs causes any request about music, not even if a song in unfinished work is missing: the app only says so and offers to get it.

The app has one single function that uses the network, `ReleaseServer.data` in `AppUpdate.swift`. A test goes through choosing, watching, saving and opening unfinished work with an online song that is gone, and makes sure that nothing is asked before the list is opened.

## Develop

Needs Xcode (tested with 27.3). There is nothing else to install.

```sh
swift build                  # build
swift test                   # run the tests; they make their own small videos and photos
scripts/test-scripts.sh      # check installing and packing, in a temporary home folder and without the internet
scripts/check-music.py       # check the songs that come with the app
scripts/pack-online-music.sh <songs>   # check and pack the songs that are to go online
scripts/install.sh           # build the app and put it in ~/Applications
scripts/build-app.sh         # make build/My Video.app
open "build/My Video.app"    # run it
open -n "build/My Video.app" --args -AppleLanguages "(en)"   # run it in English
open -n "build/My Video.app" --args -FontSizeCategory '{global = AX1;}'   # run it with larger text, up to AX5
swift scripts/draw-icon.swift Sources/VideoEditor/Resources/AppIcon.icns   # draw the icon again after changing the script
```

- `Sources/EditorCore`: the engine, without any screens. The edit plan, checking chosen files, joining the kept parts, writing the `.mp4` and saving it safely, keeping unfinished work, and replacing the app with a newer release.
- `Sources/VideoEditor`: the SwiftUI app. Its texts are in `Resources/Localizable.xcstrings`.
- In the engine, `Schedule` says when everything is on screen, `Assembly` turns that into tracks (`Lanes`) and `Scene`s, and `Composer` draws every picture of them. `Card` lays out the words. `MusicBed` says when the song plays and how loud it is, `SongFile` opens songs and listens to how loud they are, `OnlineMusic` gets songs from the internet, `PhotosCopies` takes what was picked in the Photos app, and `Accent` holds the drawings of the templates.
- `Tests/EditorCoreTests`: save real files and check every decoded picture and the timing of the sound; stop and fail saves on purpose.

### Larger text

macOS lets people choose a larger text size (System Settings > Accessibility > Display > Text size), but only applies it to some of Apple's own apps and offers other apps no way to ask for it. `TextScale` in `Style.swift` therefore reads that setting, and the app's text, which is large to begin with, grows by up to a half. In the smallest window it grows by up to a fifth, because otherwise the buttons would push each other out of sight; a larger window gives it all. Should macOS ever keep the setting in another way, the text simply stays at its usual size.

### Colours

All of them are in `Palette` in `Style.swift`, each for light and dark appearance. `StyleTests` measures them and prints the numbers: at least 7:1 for text, 4.5:1 for the label of a button that cannot be pressed, and 3:1 for the edges of things that can be used.

### Music that comes with the app

It is in `Sources/VideoEditor/Resources/Music`: one `.m4a` file per song, and `catalog.json` with all there is to know about each. Only songs under [CC0](https://creativecommons.org/publicdomain/zero/1.0/) may get in, because those ask for nothing, not even for a name in the video. To add one:

1. `scripts/prepare-music.sh <song> <id>` makes the `.m4a`, listens to all of it, and prints its record, with its checksum, how loud it is and its highest sample. It only prints one for a file that is really in its place. Silence before the song, and its end once that is 20 dB quieter than the song itself, are left away, because they would be heard as a hole when the song begins again.
2. Complete the record (titles and mood in English and Vietnamese, author and the author's own title, page it comes from and an archived copy of it, address of the file, day on which the licence was verified) and add it to `catalog.json`.
3. `scripts/check-music.py --write` writes `LICENSES.md` and checks everything.

`scripts/build-app.sh` runs the same check and builds nothing if a record is incomplete, a file is not the one that was verified, or there is a file nobody knows about. A test listens to all of the songs once more.

### Music that the app offers online

It is meant for a repository of its own, `minhtu2501/video-editor-music`, with one GitHub Release that has the tag `music-v1`. The installer and the updates ask `minhtu2501/video-editor` for its latest release, so nothing that is done with the music can come between them. The address is part of the app: once a version with it is published, it has to stay. **As long as there is no such release, or its list is empty, the app says that there are no more songs yet.** Which songs go online is the owner's decision. The rules are the same as above: CC0 only, with a complete record.

The songs are not in this repository. They are prepared in a folder of their own, anywhere else:

1. `scripts/prepare-music.sh <song> <id> <folder>` puts the song there and prints its record. In addition to the above it has the size in bytes and the length in seconds. The mood is one of `gentle`, `happy`, `peaceful`, `nostalgic` and `festive`; the app has the words for them.
2. Complete the record and add it to `catalog.json` in that folder (`{"songs": [ … ]}`).
3. `scripts/check-music.py --online <folder> --write` writes `LICENSES.md` there and checks everything.
4. `scripts/pack-online-music.sh <folder>` checks once more, has the app's own code read the list and listen to every song, and writes `build/online-music` with `music-catalog.json`, `music-licenses.md` and the songs. It publishes nothing.

To publish it for the first time (the first line makes the repository), and to add songs later (the list comes last, so that it never names a song that is not there yet):

```sh
gh repo create minhtu2501/video-editor-music --public --add-readme --description "Songs for My Video"
gh release create music-v1 --repo minhtu2501/video-editor-music --title "Music" --notes "Songs for My Video, all of them CC0" build/online-music/*

gh release upload music-v1 --repo minhtu2501/video-editor-music <new songs> &&
    gh release upload music-v1 --clobber --repo minhtu2501/video-editor-music build/online-music/music-licenses.md &&
    gh release upload music-v1 --clobber --repo minhtu2501/video-editor-music build/online-music/music-catalog.json
```

- A song that is online never changes, so only the list and the licences are uploaded with `--clobber`, which replaces a file. Another recording gets another id, because unfinished work remembers a song with its checksum. A song that is taken off the list should stay in the release for the same reason, unless it has to go.

What protects the user: only this address and GitHub's own storage, as for updates. The list may have 500 kB and 200 songs. An entry that is not right makes the whole list count as unreachable. A song may have exactly the size that the list says, at most 15 MB, and is only used if its checksum is right, if it is as long as the list says (5 seconds to 15 minutes, which is looked up before anything is played or read to the end), if its sound is in the file itself and not in another one, and if the app has listened to all of it, like to a song of the user's own; how loud it is played comes from that, not from the list. **Listen** plays exactly the part that was listened to then, like a video does, whatever else the file may hold. If nothing arrives for 20 seconds (or less than 4 kB), or if it takes longer than 10 minutes, the app gives up and says that the internet is too slow. The list has no checksum of its own, so, as with updates, none of this protects against someone who gets into the GitHub account.

Songs that were listened to or used stay in `~/Library/Application Support/com.minhtu2501.video-editor/Online Music`, each named after its checksum. All of them together may take 150 MB. Before a new one gets in, those go that were not used for the longest time, but never the one in the video, the one that is playing, the one in the unfinished work that is kept, or one that another open copy of the app has in use. If there is no room even so, or if it cannot be found out what is needed, the new one is not kept, and the app says so. Only one open copy of the app at a time changes this folder. While it does, it first looks at what the others have in use, and then at the unfinished work, which is written before an app closes. So a song that was just chosen is safe from the moment in which it arrives.

Nothing is played or saved from there. Each open copy of the app has a temporary folder of its own, with copies of the few songs that it uses, made from exactly what was checked. The others see there what is in use. Whatever happens to a file in the shared folder, the song in the video stays the one that was heard. The checksum is compared again every time before a song is used, and no more is ever read than the size that the list gave. If somebody has removed the song from the shared folder, it is put back there the next time it is used, as long as no other has to go for that. A folder whose app is gone is removed the next time an online song is used.

### How the music is mixed

The song lies on up to two sound tracks of its own under everything else, and the levels are part of the same assembly that preview and saving use.

- It comes within 1.5 seconds and goes within the last 2.5, less in very short videos. If the video is longer than the song, the song begins again 2 seconds before its end, and the two are mixed so that together they stay equally strong. Every round begins at a whole one of the 48,000 samples a second, counted from the start of the video, so nothing slides.
- Songs are recorded at very different levels. How loud one seems (ITU-R BS.1770, as radio stations measure it) is measured once, when it is chosen, and it is played at -16 LUFS, but never made more than twice as loud or quieter than about a seventh, and never so loud that its highest sample would not fit into a file. In the video it is then at 0.45 of that, and at 0.14 under clips that can be heard.
- A clip can be heard if the loudest second of what is kept of it is above -42 dB, or if any sample is above half of what a file can hold. The mean would not do: music would cover the one sentence of a long quiet clip. Seconds overlap by half, so that no word falls between two, and of a part that is shorter all of it counts. All of what is kept is read once for this, also to find its highest sample, and the result is remembered while the app is open. If it cannot be read to its end, nobody knows how high it gets: then there is no video with music until it can, and the app offers to try again or to go on without music. Photos, words, silent and muted clips do not count.
- The music is low by the time a clip is fully there (0.6 seconds) and begins to come back when the clip begins to go (1 second). Between two clips it only comes back if it can stay for at least a second.
- Clips can be as loud as a file can hold, and then there is no room left for music. So a video with music and with clips that have sound is turned down as a whole, by 0.9 to 2.5 dB, depending on how high the song gets, and further if a clip goes above what a file with whole numbers can hold, as compressed sound sometimes does. That is worked out for the worst moment there can be: a clip at its highest, and two rounds of the song that share one peak. Together they reach 0.9 at most, which leaves some room for compressing. Videos without music, and with music but no other sound, are not turned down.
- A volume ramp of macOS only takes hold after the first sample. Sound that comes in with a fade was therefore heard at full volume for one sample, a faint click, which in 1.3 also happened at the first change between two clips. Every track that begins with a fade is now silent from the start.

A song is listened to from beginning to end when it is chosen, by the same way that saving reads it, and is turned down if anything goes wrong, if macOS stops before the end or leaves something out, or if nothing moves for 15 seconds. The same limit holds whenever the file is looked at again, because a disk may not answer. If the user decides something else while a song is being listened to, that counts, and the song is forgotten. Songs that are locked by a music app, that are only stored online, or that last less than five seconds are turned down before that.

### How large a saved video is

About 27 MB a minute. Version 1.0 used 12 Mbit/s for the picture and 192 kbit/s for the sound, which is a lot to send to somebody. Now it is 3.5 Mbit/s and 128 kbit/s, still H.264 and AAC, because practically every phone and TV plays those. The trial video (2:13, seaside) went from 194.5 MB to 57.6 MB. That is below the 64 MB [WhatsApp](https://faq.whatsapp.com/823886715479103/) names for slower connections.

Likeness to the original in 1080p (SSIM, 1 is identical), measured on public sample videos:

| Picture, Mbit/s | 12 | 5 | 4 | 3 |
| --- | --- | --- | --- | --- |
| Waves | .986 | .961 | .948 | .926 |
| City street and tram (iPhone), much fine detail | .974 | .939 | .923 | .896 |
| Lights at night (iPhone) | .993 | .990 | .989 | .989 |

Side by side at twice the size, the saved trial video only differs from the larger one in slightly softer grain in sand and water. None of this says how it looks and sounds on a particular phone or TV; that still has to be tried. A choice of sizes would be one more question the user cannot answer, so there is none. HEVC at 4 looks like H.264 at 5, but older devices cannot play it. A fixed quality instead of a fixed size left busy videos as large as before.

### Photos and videos from the Photos app

**Từ ứng dụng Ảnh** opens the picker of macOS (`PHPickerViewController`). It is a program of its own, outside of the app, so the app never sees the library and asks for no access to it. It only gets what the user has picked. There is no code in the app that reads the library, and there must not be any: then macOS would ask for permission.

macOS lends each item for a moment, as a file that is deleted right after. So the app copies it (`PhotosCopies`), into `~/Library/Application Support/com.minhtu2501.video-editor/From Photos`. From then on it is a file like any other: it has a checksum, belongs to the unfinished work, and is opened again with it. On the same disk a copy takes no time and no extra room; where that is not possible, it is an ordinary one, and there must really be free space for all of it. What macOS itself puts aside while it fetches an item is not part of this: by the time the app learns how large an item is, macOS has it already.

- **How much**: all copies together may take 30 GB, and 2 GB of the disk are left alone. For a copy that takes no room, it is enough if macOS could make those 2 GB free; an ordinary copy needs them, and its own size, to be free right now. One item is fetched at a time, and while one open copy of the app adds something, the others wait, so both limits hold for all of them together. If it cannot be found out how much there is, nothing is added. If there is no room, the app says so and keeps what it has. It also says whether the item is too large by itself, or whether another video takes the room. If that is work which nobody goes on with any more (the last video after **Start a New Video**, or one that was set aside because it could not be opened), the user can throw it away right there and choose again. That is one video at a time: the app says which one, when it was last changed and how many copies are kept for it, and deletes just that one, if it is still as it was. If some of this work cannot be read, nobody knows whose the copies are, and nothing is offered.
- **When they go**: with **Make Another Video**, when other work takes their place, and when the app is closed, apart from those that the unfinished work needs. The copy of a clip that was removed stays until then, because **Undo** can bring it back; so do the copies of a video that was saved, because it can still be changed. After a crash, the next start tidies up. A folder that the disk cannot list at that moment stays as it is, and only an empty one is removed: up to 1.6.2 such a folder could be taken for empty and deleted with everything in it. Work that was set aside because it could not be opened keeps its copies, too. If any of this work cannot be read, nothing goes.
- **Several open copies of the app**: each has a folder of its own and holds a lock on it. Nobody touches the folder of another one that is open. What is needed is only looked up once it is certain that its app is closed. **Carry On** first takes the lock for all copies that the work needs, because Undo may need more of them than the saved work names. If the app before an update is still closing, it waits up to 10 seconds, and then says that the video is still open elsewhere.
- **Stored in iCloud only**: macOS fetches it first. The app shows how far that is, and **Stop** takes effect at once; what has arrived stays. That goes for opening an item that has arrived, too. If nothing moves for 2 minutes, if one item takes more than an hour, or if opening it takes more than a minute, it is given up, and after two in a row that do not answer the rest is not tried. The same minute goes for files from folders. A call that is stuck inside macOS cannot be ended; the app goes on without it, and throws away what still comes of it. Files from folders can be stopped in the same way. Looking for what takes the room and tidying up afterwards happen away from the window, and nobody waits for that longer than 10 seconds, or 5 when the app is closed. Throwing away another video is the same, with one difference: whoever has waited so long is told that it did not work, so from then on it must not begin any more. If it had begun already, the app says that it may or may not happen, says what became of it if the message is still open, offers nothing else and no update until then, and holds back what it would write to the same file. Without a connection, or if macOS hands over nothing, the app names each item and says what to do.

What becomes of each kind (the app always asks for the item as it was taken, not for a converted one):

| Picked | In the video |
| --- | --- |
| Photo as JPEG, PNG, HEIC, RAW and whatever else macOS opens | the photo, upright; an HDR photo in ordinary colours |
| Live Photo | its photo, without the movement and the sound |
| GIF | its first picture |
| Video in HDR (HLG, Dolby Vision 8.4, PQ) | in ordinary colours, like such a file from a folder |
| Slow motion, as a file with many pictures a second | at the speed at which it was filmed |
| Slow motion, as a file that says which part is slowed down | not possible, and the app says so |
| Very large ones | like any other, within the limits above |

### Templates

**Sinh nhật**, **Du lịch** and **Tết** (`Template`) are nothing but a set of choices that can also be made one by one: background, fades, movement in photos, a built-in song, a title and a drawing on the cards with words. Choosing one is a single change that **Undo** takes back. The plan remembers what a template has brought (`fromTemplate`): title, song and background. Only that is exchanged or taken away again, and an empty title or a song that nobody has chosen yet is filled in. As soon as the user types, presses a suggestion or chooses a song, it is theirs, even if it is the same as the template's, and so is **No Music**. For the song that a template has brought there is **Keep This Song** in the music window, because it is in the video already. Work that says nothing about it is all the user's own. Only choosing a template always sets the background. The drawings are made of lines and curves in `Accent.swift`; no picture or font was added for them.

Tet comes without a song. Of the five built-in ones, "Medieval Feast" is music for a feast in old Europe, and nobody would think of Tet when they hear it. (It was called "Festive" up to version 1.6. Its id still is `festive`, because that is what unfinished work says.) The window says so and points to **Add Music**.

### Where unfinished work is kept

In `~/Library/Application Support/com.minhtu2501.video-editor/unfinished.json`: which files were chosen, in which order, which parts are kept, which clips are silent, how the video looks with its words and its drawing, which music it has, and the name of the video if the user typed one. What version 1.2 or earlier has written says nothing about the look, so that work goes on with what a new video would have. In both, the movement in photos is off at first if the Mac is set to reduce motion. It never holds a photo, video or song. The file is written after every change and goes away once the video is saved.

- Only one open copy of the app uses it, the first one. A second one says in its list that the choices cannot be kept, and asks before it closes. Before an update opens the new version, the old one lets go of the file.
- A file that cannot be read, for example because it is damaged or from a later version of the app, is never replaced. The app says so, and renames it to `unfinished-unreadable-….json` once something new is chosen.
- For each photo and video it also notes a checksum, for large files of parts of the file. Only that decides whether it is still the same one, wherever it is and whatever its date. If another video has the name by now, its marks are dropped, the whole video is kept, and the app says so. If it is another photo, the app names it and neither shows nor saves it until the user has chosen a photo again.
- The same goes for a song of the user's own. If it is gone or another one by now, the app says so where the video is watched, and does not play or save it until the user has chosen a song again, or none.
- Of a song from the internet it notes everything that is needed to get it once more: id, titles, size and checksum. If its file is gone, the app says so in the same place, with a button that gets it again.
- A file that is only stored online is refused before anything is read, because reading it would wait for a download. The app names it and shows how to get it.
- To avoid reading every file each time, the app first looks at what the disk says about it: which file it is, its size, its date, and when anything about it last changed. Only if one of these is different does it compare the checksum.

### Why the engine draws the pictures itself

`Composer` turns, fits and colours every picture for preview and saving alike. The compositor of AVFoundation would do, but on macOS 27.3 it left the first picture after each change of clip unconverted whenever HDR was involved, which showed as a flash. It also has no way to show a photo without first making a movie of it.

Backgrounds, fades, the movement in photos and the words are drawn there, too, picture by picture, from nothing but the plan and the moment. That is why the preview shows what will be saved. Where one part turns into the next, both are needed at once, so there and only there the tracks change to a second pair; without fades a video has one track for pictures and one for sound, as before. The blurred background is made at a quarter of the size, which looks the same and is much faster.

### Why the engine writes the file itself

`AVAssetExportSession` with the 1920x1080 preset was tried first, on the decoded output. Its pictures were exact, but its sound followed the source: 44.1 kHz stayed 44.1 kHz, mono stayed mono, a video without sound got no audio track, and sound stopped early when the last clip was silent. The plan asks for 48 kHz stereo with silence in the gaps, so `MovieWriter` uses `AVAssetReader` and `AVAssetWriter` instead.

It reads the pictures of the clips as they are, each kept part with an `AVAssetReader` of its own, and has `Composer` draw them. The two simpler ways failed on macOS 27.3.1, without any code of this app taking part:

- `AVAssetReaderVideoCompositionOutput`, which hands over finished pictures, lost one about once in a thousand short videos while the Mac was very busy, and showed the next picture in its place. About half as often it stopped for good, without an error.
- One `AVAssetReaderTrackOutput` for the whole result stopped for good where two parts meet: in about 1 of 10 joined videos while the Mac was busy, and in 1 of 36 while it was not.

With a reader for each part, neither of these two happened in more than 5,000 tries.

The sound is read in one go, but it has a trap of its own. One video from the web states its times on a clock with 220,999 ticks a second. When sound was cut at such a time, the sound reader of macOS stopped for good after a third of a second, in every try, if the file had its sound scattered between the pictures; with sound of 44,100 samples a second it left out the last 16 ms instead. So since 1.2.1 the sound of every part is cut on the clock of the result: at the nearest of its 48,000 samples a second, and never beyond the sound the clip really has. That is off by about a sample at most, and never adds up, because each part begins with its picture. The clock of the clip's own sound would not do: parts would end between two samples of the result, and a little of 44,100 was still left out that way.

A second trap is sound with 44,100 samples a second, which many phones record, because macOS has to turn it into 48,000. It goes wrong in three places, and all three were measured without saving anything, by reading the mix as slowly as a save does. After a gap in a track (photos, words, silent clips) the sound comes too early or too late, and that adds up: in a video of two minutes made with 1.3 the voices were 28 ms late in one place. So gaps of a picture or more are filled with silence that is really there (`Silence.swift`). Where the number of samples a second changes within a track, macOS tears off the first 0.4 ms of what follows and plays it too early, mostly by a second or two, and the rest is up to 2.5 ms beside its place. Version 1.4 did that before nearly every such clip after a photo, because its silence always had 48,000 samples a second. So since 1.4.1 there is one track for each number of samples a second, with silence of the same kind (`Lanes.swift`). And after a fade to a volume of exactly 0, clips came back up to 14 ms beside their place, so fades end at a ten-thousandth instead. With all three, every clip was within a sample of its place in all that was tried. How macOS works inside is not known, so this is what was seen, not a promise.

Gaps of less than a picture, with which most parts end, stay as they are. They moved nothing, while a 13 ms piece of silence between two very short parts once cost the next part its first 72 ms in a test. Those clips had 48,000 samples a second, so it was none of the above. It happened once, while other tests were running, could not be made to happen again, and its cause is not known. Long gaps are never filled with a tiny piece at the end either.

Should macOS stop like this all the same, while reading or in any other step, nobody waits for it for good. Each try to save runs by itself as an `Attempt`. After a minute without any sign of life it is left behind, and the save starts over once and says so; after Stop Saving it is left behind within about two seconds. An input of the writer that never has room again counts as stuck too, even while the other one goes on. While the finished file is put together, a sign of life is that it grows, since that alone can take more than a minute for a long video on a slow disk. A try that was left behind only knows its own hidden folder, so it can neither give a file its name nor touch one that is there. Tidying up is not waited for longer than about two seconds either. From 1.2 to 1.6.1 a stop that came at the very moment a try ended could freeze the window for good; since 1.6.2 whoever waits is only woken once the lock of the `Attempt` is free.

The one exception is the rename that gives the finished file its name. Once it has been asked for, nobody but the disk knows whether the video is saved, so the app waits for the answer, even after Stop Saving: leaving it could mean saying "stopped" about a saved video, or saving it twice. If a disk stops answering at exactly that moment, the window keeps saying that the video is being finished.
