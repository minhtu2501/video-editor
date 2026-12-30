# Video Editor — Product & Technical Plan

## 1. Product, Installation & User Flow

A self-contained Mac app built for **older, non-technical people** on **Apple Silicon Macs (M1 and newer, macOS 14+)**. **Once the app is on their Mac, users can edit and save videos already there without internet** (only updates need it)—no Terminal, no separate downloads, no developer tools, no accounts, and no settings screens in the app.

### Chosen Installation Path: One `curl` Command and Updates From Inside the App, Without an Apple Developer Account (Decided)

There is no Apple Developer account, so the app is ad-hoc signed and there is no Developer ID signing, notarization or `.pkg`. The project is public on GitHub, and each version is a GitHub Release with a zip and its SHA-256 checksum, packed by `scripts/release.sh` and published by hand.

- **Installing on any Apple Silicon Mac**: one line in Terminal runs `install.sh` from the project. The line runs the script only once it has arrived whole. The script downloads the latest release over HTTPS, compares it with the checksum, looks through the zip before unpacking it, and puts the app in `~/Applications`, replacing an earlier copy only once the new one is complete and never with an older version. No password, no developer tools. A family member who is comfortable with computers can paste the line; after that nobody needs Terminal again.
- **Why `curl`**: a file from a browser or a message carries a download mark. With it, macOS 27.3 blocked the app and asked for **System Settings > Privacy & Security > Open Anyway** and an administrator's password or Touch ID. A file fetched by `curl` has no such mark, and the app opened with no question on the one Mac where it was tried.
- **Updating**: at every launch (until 1.1 at most once a day, which hid a release that came out later the same day) the app asks GitHub for the latest release. A newer one is offered on the start screen with *"Cập nhật"* and *"Để sau"*, never during an edit or a save, and nothing is downloaded before the user presses the button. The app checks the checksum, the contents of the zip, its own identity, the version, the processor, the needed macOS and that the signature is intact, exchanges itself in one step and opens the new version. The earlier version is kept until the new one has opened, and gets its place back if it does not, with a plain message. The update can be stopped while it is under way (1.2). No network means silence and another try at the next start.
- **What this protects against**: broken downloads and changes on the way, not a compromised GitHub account. See the README.
- **For development**: `scripts/install.sh` builds the app from the source and installs it the same way.
- **Before the M2 trial**: try the `curl` line and one update on a second Mac, with a standard account, and on macOS 14. If macOS blocks the app there, the owner decides again (see §6). Developer ID signing and notarization, which need an Apple Developer account, are the way Apple provides for this.

### Accessibility & Simplicity Rules

- **Large, readable UI**: Large high-contrast text and buttons with clear action labels (never icon-only mystery buttons), proper keyboard focus/navigation, and VoiceOver labels.
- **Comfort (1.2)**: One set of colours for light and dark appearance with measured contrast. One filled main button per screen, all others outlined, and buttons that cannot be pressed still readable. Files that need attention are marked with a sign, words and an amber ground. The text follows the text size chosen for the Mac, as far as the window has room. Movement is left out when the Mac is set to reduce it. Return and Space both press the button with the focus. Space on the bar, **⌘P** and a click on the video play and pause. VoiceOver goes on to the next item after one is removed, and says how far a save has come.
- **App icon (1.2)**: a photo and, in front of it, a video with a play sign, drawn by `scripts/draw-icon.swift`.
- **Action-labeled flow**: Clear buttons labeled by what they do (*"Choose Photos and Videos"*, *"Keep From Here"*, *"Stop Keeping Here"*, *"Watch Preview"*, *"Save Finished Video"*), with **Undo** for destructive-looking actions and a plain progress label (*"Saving your video…"*—no guessed countdown seconds).
- **Zero technical jargon**: Users never see file paths, `fps`, `codec`, `resolution`, `VFR`, file sizes in figures, or script syntax. Times appear only the way every player shows them (*"0:12 / 0:59"*), and are never typed.
- **Calm, plain-language errors & safe recovery**: Unreadable or cloud-only files show everyday guidance instead of error codes. Original videos are never modified; if saving fails, the app keeps the current edit intact, shows again where the video would go, and only saves once **Save Finished Video** is pressed again.
- **Closing loses nothing (1.1)**: unfinished work is kept automatically. At the next start the app asks one question, *"Do you want to carry on with your last video?"*, with **Carry On** and **Start a New Video**. Since 1.2 it shows a few pictures of that video, how many items it has and how long it will be. If a photo or video has been moved or deleted meanwhile, the app names it, keeps everything else, and takes it back once the file is where it was, or once the user finds it with **Choose It Again**. The same button helps when macOS does not let the app open a file. If a different video has the name by now, the marks are dropped and the app says so. If it is a different photo, the app names it and does not use it until the user has chosen the photo they want, which keeps its place and its time. Work that cannot be opened again is never deleted. Closing only asks first while a video is being saved, or if the work could not be kept, which the list also says.

### End-to-End Flow (What the User Sees)

The four steps are always shown at the top. Those that are done have a check mark and lead back (1.2); going on is only done with the main button of each screen, and while a video is being saved the only way back is **Stop Saving**.

1. **Choose Your Photos and Videos**: Click one large **"Choose Photos and Videos"** button (using the default picker matching where users store videos—Finder folders or local Apple Photos, decided in §6). If Photos is enabled and an item is stored only in iCloud while offline, show a calm message explaining it is not on this Mac yet with a **"Choose another video"** button (preserving the current edit). Selected clips appear as large thumbnail cards with plain length (*"2 min 15 sec"*) and labeled **Move Up**, **Move Down**, and **Remove** buttons. New ones come in the order of their names, with numbers in their natural order (9 before 10). To change the order, a card can also be dragged to its new place, and there are **Sort by Name** and **Sort by Date Taken** (the date noted by the camera; anything without one goes to the end). **Undo** covers all of it. A photo's card says how long it is shown (*"Shown for 5 seconds"*) and has **Shorter** and **Longer** buttons. Cards are numbered by their place in the list (*"1. Photo"*, *"2. Video"*). Since 1.2 the top of the list says how many items there are and how long the video will be, a video's card has **Pick the Parts**, which goes straight to it, a handle shows that cards can be dragged, **Remove** stands apart from the other buttons, and a file that cannot be used has a button that shows it in Finder.
2. **Pick the Parts to Keep**: Watch each clip and mark the moments to keep (see §2), with clear **Undo** on every change. Photos have nothing to mark, so this step only shows the videos, and with photos alone the app goes straight to the preview. The screen says which one of the whole list this is (*"Number 2 of 5 in your list"*), photos included, and with photos in the list also which video it is (*"Video 1 of 2"*). In a small window only the name and the latter are left. **Keep From Here** and **Stop Keeping Here** stay in sight in every window.
3. **Watch Preview**: Built-in large player (**Play / Pause**, **From Start**, **Previous Part**, **Next Part**) lets the user watch the assembled moments *without exporting first*, showing a plain loading indicator while the preview prepares. A seek bar with the time so far and in total shows where each part begins. It is reached with Tab, moved with the arrow keys, and spoken by VoiceOver. The same bar is on the screen for picking parts. (*"Start Over"* was renamed because it sounded like throwing the work away.)
4. **Save Finished Video**: One big **"Save Finished Video"** button saves automatically under a unique friendly name in `Movies` (e.g., `My Video 2026-12-29.mp4`). Folder and name are shown above the button beforehand, next to an optional **"Choose Another Folder"**. The name is already filled in and can be changed (1.2): whatever a file name cannot hold is quietly replaced, an empty name means the suggested one, and a taken one still gets the next free number. When complete, the screen displays **"Your video is ready!"**, says the folder and name again, and offers **"Watch Video"**, **"Send Video"** (the choices macOS has for sending a file, 1.2) and **"Show in Finder"**. As Zalo and other chat apps are usually not among those choices, a line below says how to drag the video into a chat. If the video was moved, renamed, changed, deleted or replaced in the meantime, none of the three opens another file in its place: the screen says that the video is no longer where it was saved, and offers to save it again. **"Make Another Video"** asks first, because it empties the list.

---

## 2. First-Release Editing Workflow: Visual Keep / Skip Selection (Decided)

The first release uses **visual selection by watching**—no written scripts, no transcripts, and no speech recognition.

- **Single user action**: While watching a clip, tap **"Keep From Here"** where a good moment starts and **"Stop Keeping Here"** where it ends (skipping everything outside kept moments), then adjust clip order with **Move Up / Move Down** or reverse any change with **Undo**.
- **Simple keep/skip states**: Each completed kept moment appears as a visible, replayable selection with a plain **Remove** button (reversible with **Undo**). Someone who pressed a moment too early or too late uses **Adjust Start and End** (1.2): **Earlier** and **Later** move either edge by one second, and the video shows the picture there. An edge stops at the ends of the video and at the next part, and half a second always stays. Unmarked clips stay kept in full by default (clearly labeled *"Whole clip kept"*); if a user marks *"Keep From Here"* and moves on without tapping *"Stop Keeping Here"*, the moment runs to the end of that clip (visible and editable/undoable). Multiple moments from one clip stay in source order; clips are reordered with **Move Up / Move Down**.
- **Concrete example**: Pick 3 family video clips -> watch each clip and tap **"Keep From Here"** and **"Stop Keeping Here"** around the 10 smiling seconds in each -> preview and save one clean 30-second keepsake video.
- **Photos (M2, owner requirement)**: a photo (JPEG, HEIC, PNG and whatever else macOS can open) is a clip like any other: chosen in the same window, ordered, removed and undone the same way, and part of preview and saved video, upright and whole, with silence. It is shown for 5 seconds. The only control is **Shorter** / **Longer**, one second at a time between 2 and 15 seconds, without numbers to type. A selection of photos only also makes a finished video.
- **Why this fits v1**: 100% offline, tiny app size, instant on any Apple Silicon Mac, works identically on talking and silent family/travel videos, and produces zero AI-cutting surprises.
- **Later possibilities (out of v1 scope)**: Transcript-based cutting, written-script matching, or natural-language editing could be explored in a future version only if users later ask for them.

---

## 3. Hidden Engine & Mac Tech Stack

The user never sees edit files or technical settings. Underneath the UI, kept moments and clip order live in a simple **`Codable` Edit Plan**. It is written to a small file after every change (1.1), with links to the originals and never a copy of them. Redo is deferred until observed user need.

### Stack Choice: Native Swift + SwiftUI + AVFoundation

- **Chosen stack**: **Native Swift + SwiftUI + AVFoundation**, targeting **Apple Silicon Macs (macOS 14+)**.
  - Pure Apple system frameworks: **no bundled FFmpeg dependency** and **no bundled speech/AI models** (if a future release ever ships FFmpeg or third-party media runtimes, review the exact build components and distribution arrangement before making license claims).
  - Enables a **shared composition and video layout** (`AVMutableComposition` + `AVVideoComposition` with one compositor of the app's own) for both in-app preview (*watch without exporting first*) and export (which since 1.2 hands the pictures to that compositor itself, see the README), plus native macOS VoiceOver and keyboard navigation. (macOS has no Dynamic Type for apps like this one; the README says how the text follows the Mac's setting.)

### Target Clip Profiles & Hidden Engine Rules

- **M1 target clip profile**: Matching landscape 8-bit SDR `.mp4`/`.mov` (`H.264` or 8-bit `HEVC`) CFR clips with optional mono/stereo AAC or PCM audio and no rotation. Unsupported inputs fail cleanly with plain-language guidance.
- **M2 expanded clip profile**: Mixed portrait and landscape clips, iPhone VFR, rotation metadata, and real iPhone HDR converted to SDR `.mp4`.
- **Photos (M2)**: a `photo` case of the Edit Plan's media, with a duration that can change and no moments. The app's compositor draws it straight from the file, turned the way its EXIF orientation says and converted to Rec. 709; no temporary movie is made of it. A composition only lasts as long as there is video in it, so a tiny blank movie takes up the time. Photos count for the orientation of the finished video as long as they are shown.
- **HDR to SDR (M2)**: 8-bit and 10-bit HEVC, HLG (including the Dolby Vision profile 8.4 of iPhones) and PQ are converted to Rec. 709 with Apple's own converter (VideoToolbox, the same result as `AVAssetExportSession` on generated files), in one compositor used by preview and saving. The built-in compositor is not used because on macOS 27.3 it left the first picture after every change of clip unconverted. Of Dolby Vision only the HLG, HDR10 or SDR picture underneath is used, without Dolby's own adjustments, so a clip can look a little different from the Photos app. Files without a matching fallback are turned down with the plain message. Tried with public sample files recorded on an iPhone 12 Pro and 17 Pro (Dolby Vision 8.4); still to be tried on macOS 14.
- **Which way round the finished video is (M2)**: the app never asks. The video is portrait when upright pictures fill more than half of its time (counting only the kept parts, as long as they are really on screen), and otherwise landscape. Pictures of the other orientation are shown whole with black beside them. While picking parts, each clip is shown in its own orientation.
- **Automatic defaults**: `.mp4` (H.264 + stereo 48 kHz AAC), `1920x1080` landscape (or `1080x1920` portrait in M2) at `30 fps` CFR and 3.5 Mbit/s (about 27 MB a minute, chosen by measuring; see the README), with aspect-fit padding (`fit: pad`) so nothing is accidentally cropped. Playback is verified on named target destinations (macOS QuickTime/Photos plus whichever sharing app the owner names in §6).
- **Cut precision, A/V sync & export path**:
  - Half-open `[start, end)` intervals in rational `CMTime` on the first video track (with rotation applied in M2) and first audio track that are switched on in the file, as a player would choose, ignoring attached stills, anchored to a shared source time origin (`0` at first presented video picture after edit lists), with silence inserted for gaps or video-only clips.
  - Newer iPhones store their sound twice: as spatial sound, which is switched on but which few apps can play, and as plain stereo in the same track group. The app uses the stereo one.
  - Phones do not space their pictures evenly, so the app reads when every single picture appears. A mark lands on the start of the picture on screen at that moment (while playing, 30 per second are shown, so in a faster clip some never appear and are never chosen), and each of the result's pictures is the one the source would show at that time. Slow motion or holes written into a file's own timing are still turned down with the plain message.
  - Every kept part starts on one of the result's 30 pictures per second and lasts a whole number of them, rounded up (a leftover of 2 ms or less is file rounding and is ignored). Picture and sound always change together, nothing after the end mark is heard, and when a part ends between two pictures (possible with 24, 25, 29.97 or 60 per second sources) the rest of its last picture, under 1/30 s, is silent.
  - Prototype `AVAssetExportSession` on target clips to verify actual output format and timing; if exact frame or PCM sample guarantees require tighter control than export presets provide, use **`AVAssetReader` + `AVAssetWriter`** with explicit frame/sample scheduling and always verify **decoded** output.
- **Safe atomic saving**: Export to a temporary `.mp4` in the destination folder, delete the temp file on stop/failure, and publish it in one atomic step that never replaces any file, source or not. A taken name gets the next free one (`My Video 2`), in `Movies` and in any other folder. **Choose Another Folder** asks only for a folder and so never offers to replace. **Stop Saving** counts until the file has its name; after that the video is saved and shown as ready. macOS can stop for good in any step of a save, without an error (see the README). A save without any sign of life for a minute therefore starts again by itself once, which the screen and VoiceOver say, and then fails with the usual message; **Stop Saving** and closing the app wait about two seconds at most for macOS, and a stop wins over starting again and over any other problem. The bar shows how much of the video is written; once all of it is, it only says that the video is being finished. Disks without an atomic no-replace rename (ExFAT and FAT32, so most USB sticks) are refused at once with a plain message to save in `Movies` and copy the file over.

---

## 4. App Language

The **app's own copy** (every app button, label, and error message) uses warm, everyday **Vietnamese** (e.g., *"Chọn ảnh và video"*, *"Ngắn hơn"* / *"Lâu hơn"* for how long a photo is shown, *"Giữ từ đây"*, *"Dừng giữ ở đây"*, *"Xem thử"*, *"Lưu video"*, *"Hoàn tác"*), avoiding literal tech translations. Implement via Apple String Catalogs (`Localizable.xcstrings`) with English alongside for development/testing. The file picker and Save dialog opened by the app follow the app's language. macOS's own security screens follow each Mac's system language, so check their wording in the language trial participants use and match it in the install steps.

---

## 5. Milestones

**Release progression (decided):** **M1** is the internal engineering slice on the narrow SDR CFR profile, and **M2** is the **first audience release** hosting the first uncoached older-adult trial on team-recorded representative phone/Mac footage (iPhone portrait and landscape, VFR, rotation, HDR). *(Real sample clips from the owner are welcome any time before M2.)*

1. **M1 — Core End-to-End Engineering Slice & Local Install**
   - **Delivers**: The one-command local install from §1, containing the SwiftUI app: one default video picker (Finder, or local Photos per §6—including the offline iCloud-only message with *"Choose another video"* and no-edit-loss recovery if Photos ships in M1), thumbnail cards with labeled **Move Up / Move Down / Remove**, visual **Keep From Here / Stop Keeping Here** marking (with visible replayable kept selections, unmarked-clip/unfinished-mark defaults, and **Undo**), shared-composition preview (*watch without exporting first* with plain loading state), and one-click automatic-name save to `Movies` (+ *"Watch Video"*, *"Show in Finder"*, optional *"Save Somewhere Else"*, and failed-save recovery). Supports the M1 SDR CFR clip profile on the hidden `Codable` + `AVFoundation` engine.
   - **Verification**:
     - *Engine & edit-state tests*: Headless Swift tests on synthetic fixtures (distinct frame markers, non-keyframe cut, reordered clips, two separated moments from one clip, a missed end mark, Undo, short segment, timed audio tone + one silent clip, source files never replaced under any alias, atomic no-replace, stopping at every stage and failed-save recovery) asserting decoded frame count, frame markers, and A/V alignment.
     - *Install check*: Run `scripts/install.sh` and open the installed app from `~/Applications` with no password or security prompt. Run `scripts/test-scripts.sh` to check that a failed install or packing never loses the earlier copy.
     - *Accessibility & system-screen check*: Verify keyboard focus/navigation, VoiceOver labels, readable text sizing, and picker and security-screen wording in the participants' Mac language on macOS 14.

2. **M2 — Real iPhone & Mac Footage Hardening (First Audience Release & Older-Adult Trial)**
   - **Delivers**: Expands the hidden engine to typical phone/Mac footage (iPhone portrait and landscape clips, VFR, rotation metadata, real iPhone HDR converted to SDR `.mp4`) and to still photos (JPEG, HEIC, PNG) as clips, including videos made only of photos, plus Photos offline-item recovery if Photos is introduced here rather than M1. Also the `curl` install and updates from inside the app from §1.
   - **Verification**:
     - *Generated fixtures*: Headless Swift tests with turned, mirrored and portrait sources whose pictures look different in every position and have marked corners; uneven picture times with a cut off the 1/30 s grid, a late sound start and a marker right after the end mark; HLG with Dolby Vision, PQ and SDR clips in one video, with the colours of every decoded picture checked; photos in all eight EXIF orientations, mixed with videos and alone; preview pictures compared with the saved file.
     - *Real-footage & HDR tests*: Team-recorded representative iPhone/Mac fixtures (portrait + landscape, VFR, rotation, and a **real iPhone HDR clip**), verifying SDR output, visual color result, portrait orientation, preview-vs-export consistency, and A/V sync on local footage; verify playback on the owner's named external sharing destinations separately.
     - *Install & update check*: Swift tests against a stand-in for GitHub (version comparison, wrong checksum, wrong app, older or equal version, another project or tag, cut-off download, offline, redirects to any other place, bad zips, a newer copy arriving meanwhile, a failing exchange, a new version that does not open), `scripts/test-scripts.sh` for `install.sh` against a local server, and by hand one `curl` install, one update from version A to version B and one to a version that does not open, in a test location.
     - *First uncoached older-adult acceptance trial*: Observe 1–2 representative older adults install, select, mark (including two separated moments and Undo), preview, save, and reopen their finished edit using original local phone/Mac clips without coaching, and confirm calm recovery on an unreadable (or iCloud-only Photos) file without losing the edit.

3. **M3 — One-Tap Polish & Observed Needs *(Post-v1, if prioritized)***
   - **Delivers**: Only features confirmed useful after M1–M2: optional one-tap smooth fade between clips, soft background music picker, and Redo only if observed needed. (Drag-and-drop and autosave came with 1.1, after the first user trial.)
   - **Verification**: Automated tests for each added feature plus usability check confirming single plain controls with Undo and zero technical parameters.

4. **M4 — Optional Wider Trial & Copy Refinement**
   - **Delivers**: Optional broader trial with additional older adults after M2/M3 to polish Vietnamese wording and any remaining hesitation points.

---

## 6. Open Questions for the Owner

*(Already decided: Apple Silicon Macs only on macOS 14+, visual keep/skip selection by watching with no speech recognition/transcripts in v1, offline editing once installed, a local install with no Apple Developer account, and M2 as the first audience release & older-adult trial using representative iPhone/Mac footage. Owner sample clips are welcome any time before M2.)*

1. **Where do your users keep their videos, and where do they share the finished video?**
   - *Choices*: Folders/Desktop in Finder, Apple Photos (which may store older clips only in iCloud), or both — and where they play/send the finished video (e.g., QuickTime, Zalo, Facebook, YouTube).
   - **Recommendation**: Start M1 with **Finder folders** (simplest offline path) unless your users keep all videos in Apple Photos, and test playback on QuickTime + your #1 sharing app.

2. **Which language do your users read most comfortably?**
   - **Recommendation**: **Vietnamese** for all app screens (verifying macOS security screens in whatever system language the trial Macs use).

3. **One must-have extra (if any) & M2 trial participants**
   - Is there **one** extra capability (such as gentle fades between clips or soft background music) that would make the first release unusable if missing, and do you have 1–2 older adults available for the M2 uncoached trial?
   - **Recommendation**: Keep fades and background music for M3 unless one is essential on day one, and run the M2 trial on a base M1 Mac (macOS 14).

4. **What if macOS blocks the app on some family Macs?**
   - The app is installed with the `curl` line and updates itself. This was only tried on one Mac.
   - *Choices, if a second Mac, a standard account or macOS 14 blocks it*: someone comfortable with computers allows it once on each Mac, or an Apple Developer account, so that the app can be signed and notarized.
   - **Recommendation**: Try it on those Macs before the M2 trial, and only then decide.
