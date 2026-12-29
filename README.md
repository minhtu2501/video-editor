# My Video

A small Mac app for people who are not comfortable with computers. Choose some videos, mark the parts worth keeping while watching them, and save one finished video. It works offline and never changes the original files. The app speaks Vietnamese; English is included for development.

Works on Macs with Apple silicon and macOS 14 or newer. See [docs/plan.md](docs/plan.md) for the product plan.

## Install on this Mac

```sh
scripts/install.sh
```

Builds the app and puts it in `~/Applications`, replacing any earlier copy. Then open **My Video** from Launchpad (called Apps since macOS 26), Spotlight or that folder. No password, no security question.

## Give it to a family member

```sh
scripts/share.sh
```

This makes one file, `build/My Video.zip`.

**The easiest way is a USB stick.** Unpack the zip on this Mac first and copy the app itself, **My Video**, onto the stick. On the other Mac:

1. Drag **My Video** from the stick into **Applications**.
2. Open it.

**If you send the file over the internet** (mail, chat, a download link), macOS blocks the first opening. On the other Mac:

1. Double-click the zip, then drag **My Video** into **Applications**.
2. Open it. macOS says it was "Not Opened". Click **Done**. Do not click the blue **Move to Trash** button.
3. Open **System Settings**, then **Privacy & Security**. Scroll down to **Security** and click **Open Anyway** next to "My Video".
4. Click **Open Anyway** again, then use the fingerprint reader or type the Mac's administrator password.

This is needed once for each new version. After that the app opens normally.

## Develop

Needs Xcode (tested with 27.3). There is nothing else to install.

```sh
swift build                  # build
swift test                   # run the tests; they make their own small videos
scripts/build-app.sh         # make build/My Video.app
open "build/My Video.app"    # run it
open -n "build/My Video.app" --args -AppleLanguages "(en)"   # run it in English
```

- `Sources/EditorCore`: the engine, without any screens. The edit plan, checking chosen files, joining the kept parts, writing the `.mp4` and saving it safely.
- `Sources/VideoEditor`: the SwiftUI app. Its texts are in `Resources/Localizable.xcstrings`.
- `Tests/EditorCoreTests`: save real files and check every decoded picture and the timing of the sound.

### Why the engine writes the file itself

`AVAssetExportSession` with the 1920x1080 preset was tried first, on the decoded output. Its pictures were exact, but its sound followed the source: 44.1 kHz stayed 44.1 kHz, mono stayed mono, a video without sound got no audio track, and sound stopped early when the last clip was silent. The plan asks for 48 kHz stereo with silence in the gaps, so `MovieWriter` uses `AVAssetReader` and `AVAssetWriter` instead.
