# My Video

A small Mac app for people who are not comfortable with computers. Choose some photos and videos, mark the parts of the videos worth keeping while watching them, and save one finished video. It works offline, apart from looking for a new version of itself, and never changes the original files. The app speaks Vietnamese; English is included for development.

Works on Macs with Apple silicon and macOS 14 or newer. See [docs/plan.md](docs/plan.md) for the product plan.

## Install

Open **Terminal**, paste this line and press Return. It needs no password and no developer tools. It works once the first release is published.

```sh
s=$(curl -qfsS --max-time 60 --max-filesize 100000 https://raw.githubusercontent.com/minhtu2501/video-editor/main/install.sh) && sh -c "$s"
```

[install.sh](install.sh) downloads the latest [release](https://github.com/minhtu2501/video-editor/releases), compares it with its checksum and puts the app in `~/Applications`. An earlier copy is replaced only once the new one is complete. Then open **My Video** (shown as **Video của tôi** on a Mac in Vietnamese) from Launchpad (called Apps since macOS 26), Spotlight or that folder; they may need a moment to notice it.

macOS blocks apps that come from a web browser or a message unless Apple has checked them, and this one is not. Files fetched by `curl` do not get the mark that causes this. On the one Mac where it was tried (Apple silicon, macOS 27.3, administrator account) the app opened at once, without a question or a password. Not tried yet: a second Mac, a standard account, a managed Mac, macOS 14. Do not send the zip from the release by mail or chat, because it would be blocked.

## Updates

When the app starts, at most once a day, it asks GitHub whether there is a newer release. If so, the start screen says **Ứng dụng có bản mới**, with the buttons **Cập nhật** (Update) and **Để sau** (Later). Nothing is downloaded before the user presses **Cập nhật**. The app then checks the new version, takes its place and opens again. If anything goes wrong, the current version stays and the screen says so. Without internet the app says nothing. The message never appears once the user has chosen photos or videos.

## What protects a download

The app has no Apple Developer ID. What vouches for a download is the encrypted connection to GitHub and the checksum published in the same release. That protects against a download that is broken or changed on its way. It does **not** protect against someone who gets into the GitHub account, because they could replace the app and its checksum together. Both the installer and the app only ask this one repository, only over HTTPS, only follow redirects to GitHub's own hosts, limit the size of a download, and start nothing from it except the checked app.

## Publish a release

1. Raise `CFBundleShortVersionString` in `Sources/VideoEditor/Resources/Info.plist`, for example to `1.1`, and commit. Installed apps only offer a release with a higher number.
2. Run the tests (see below), then `scripts/release.sh`. It builds the app and writes `build/My-Video.zip` and `build/My-Video.zip.sha256`. It publishes nothing.
3. Push the commit, then publish. The tag has to be `v` and the same version number, and the two files have to keep their names.

```sh
version="$(plutil -extract CFBundleShortVersionString raw Sources/VideoEditor/Resources/Info.plist)"
gh release create "v$version" build/My-Video.zip build/My-Video.zip.sha256 \
    --repo minhtu2501/video-editor --target "$(git rev-parse HEAD)" --title "My Video $version" --notes "What is new"
```

From that moment new installations get this version, and installed apps offer it within a day of being opened. Drafts and pre-releases are not offered to anyone.

## Develop

Needs Xcode (tested with 27.3). There is nothing else to install.

```sh
swift build                  # build
swift test                   # run the tests; they make their own small videos and photos
scripts/test-scripts.sh      # check installing and packing, in a temporary home folder and without the internet
scripts/install.sh           # build the app and put it in ~/Applications
scripts/build-app.sh         # make build/My Video.app
open "build/My Video.app"    # run it
open -n "build/My Video.app" --args -AppleLanguages "(en)"   # run it in English
```

- `Sources/EditorCore`: the engine, without any screens. The edit plan, checking chosen files, joining the kept parts, writing the `.mp4` and saving it safely, and replacing the app with a newer release.
- `Sources/VideoEditor`: the SwiftUI app. Its texts are in `Resources/Localizable.xcstrings`.
- `Tests/EditorCoreTests`: save real files and check every decoded picture and the timing of the sound; stop and fail saves on purpose.

### Why the engine draws the pictures itself

`Composer` turns, fits and colours every picture for preview and saving alike. The compositor of AVFoundation would do, but on macOS 27.3 it left the first picture after each change of clip unconverted whenever HDR was involved, which showed as a flash. It also has no way to show a photo without first making a movie of it.

### Why the engine writes the file itself

`AVAssetExportSession` with the 1920x1080 preset was tried first, on the decoded output. Its pictures were exact, but its sound followed the source: 44.1 kHz stayed 44.1 kHz, mono stayed mono, a video without sound got no audio track, and sound stopped early when the last clip was silent. The plan asks for 48 kHz stereo with silence in the gaps, so `MovieWriter` uses `AVAssetReader` and `AVAssetWriter` instead.
