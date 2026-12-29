# My Video

A small Mac app for people who are not comfortable with computers. Choose some photos and videos, mark the parts of the videos worth keeping while watching them, and save one finished video. It works offline and never changes the original files. The app speaks Vietnamese; English is included for development.

Works on Macs with Apple silicon and macOS 14 or newer. See [docs/plan.md](docs/plan.md) for the product plan.

## Install on this Mac

```sh
scripts/install.sh
```

Builds the app and puts it in `~/Applications`. An earlier copy is replaced only once the new one is complete. Then open **My Video** from Launchpad (called Apps since macOS 26), Spotlight or that folder; they may need a moment to notice it. On the one Mac where this was tried (macOS 27.3) it opened without a password or a security question.

## Giving it to someone else: not ready yet

```sh
scripts/share.sh
```

This packs the app into `build/My Video.zip`. Treat that file as something to test with, not as a way to deliver the app to family. The app is not signed with an Apple Developer ID or checked by Apple, and there is no tested way yet for an older person to open it without help.

What was seen so far, on a single Mac (Apple silicon, macOS 27.3, administrator account):

- **A copy that arrived as a download** was blocked with "“My Video” Not Opened". Opening it took **Done**, then **System Settings > Privacy & Security > Open Anyway**, a second **Open Anyway**, and an administrator's password or fingerprint. See [Apple's guidance](https://support.apple.com/en-us/102445).
- **A copy from an external disk image** opened without any question.

Other Macs, macOS versions, standard accounts and managed Macs may behave differently, and a new version may have to be allowed again. Before anyone gets the app, the chosen way has to be tried on a second Mac, with a standard account, and on macOS 14. See section 1 of the [plan](docs/plan.md).

## Develop

Needs Xcode (tested with 27.3). There is nothing else to install.

```sh
swift build                  # build
swift test                   # run the tests; they make their own small videos and photos
scripts/test-scripts.sh      # check installing and packing, in a temporary home folder
scripts/build-app.sh         # make build/My Video.app
open "build/My Video.app"    # run it
open -n "build/My Video.app" --args -AppleLanguages "(en)"   # run it in English
```

- `Sources/EditorCore`: the engine, without any screens. The edit plan, checking chosen files, joining the kept parts, writing the `.mp4` and saving it safely.
- `Sources/VideoEditor`: the SwiftUI app. Its texts are in `Resources/Localizable.xcstrings`.
- `Tests/EditorCoreTests`: save real files and check every decoded picture and the timing of the sound; stop and fail saves on purpose.

### Why the engine draws the pictures itself

`Composer` turns, fits and colours every picture for preview and saving alike. The compositor of AVFoundation would do, but on macOS 27.3 it left the first picture after each change of clip unconverted whenever HDR was involved, which showed as a flash. It also has no way to show a photo without first making a movie of it.

### Why the engine writes the file itself

`AVAssetExportSession` with the 1920x1080 preset was tried first, on the decoded output. Its pictures were exact, but its sound followed the source: 44.1 kHz stayed 44.1 kHz, mono stayed mono, a video without sound got no audio track, and sound stopped early when the last clip was silent. The plan asks for 48 kHz stereo with silence in the gaps, so `MovieWriter` uses `AVAssetReader` and `AVAssetWriter` instead.
