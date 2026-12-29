# Video Editor — Product & Technical Plan

## 1. Product, Installation & User Flow

A self-contained Mac app built for **older, non-technical people** on **Apple Silicon Macs (M1 and newer, macOS 14+)**. **After the one download, users can edit and save videos already on their Mac without internet**—no Terminal, no separate downloads, no developer tools, no accounts, and no settings screens.

### Chosen Installation Path: Password-Free Home-Domain `.pkg` Installer (Decided)

Users must be able to install unaided on a standard Mac account **without entering any Mac password**. Ship **one signed, notarized, and stapled `.pkg` installer configured for the current user's home domain** (`~/Applications`, fixed destination, no optional checkboxes, no administrator approval):

1. Download the `.pkg` file and double-click it to open Apple's standard Installer.
2. Click **Continue** -> **Install** *(no password prompt)* -> **Close**.
3. Open the app from **Launchpad** or the user's home **Applications** folder (`~/Applications`), clicking **Open** if macOS shows its ordinary first-launch confirmation for a downloaded app.

- **Why home-domain `.pkg` over a directly launched `.app`:** Installing into `~/Applications` gives older users a permanent home for the app (visible in Launchpad and Spotlight) rather than leaving it stranded in `Downloads` under macOS App Translocation. Prototype this package first on an untouched macOS 14 standard account to verify exact click-through screens, zero password prompt, and Launchpad visibility; fall back to a signed, notarized, stapled directly launched `.app` only if macOS 14 Installer introduces unexpected friction.
- **Signing & notarization (release prerequisite, using the owner's Apple Developer team):** Sign the `.app` and any nested executables with **Developer ID Application** (hardened runtime); sign the `.pkg` with **Developer ID Installer**; notarize and staple the release artifact.

### Accessibility & Simplicity Rules

- **Large, readable UI**: Large high-contrast text and buttons with clear action labels (never icon-only mystery buttons), proper keyboard focus/navigation, and VoiceOver labels.
- **Action-labeled flow**: Clear buttons labeled by what they do (*"Choose Videos"*, *"Keep From Here"*, *"Stop Keeping Here"*, *"Watch Preview"*, *"Save Finished Video"*), with **Undo** for destructive-looking actions and a plain progress label (*"Saving your video…"*—no guessed countdown seconds).
- **Zero technical jargon**: Users never see file paths, timestamps, `fps`, `codec`, `resolution`, `VFR`, or script syntax.
- **Calm, plain-language errors & safe recovery**: Unreadable or cloud-only files show everyday guidance instead of error codes. Original videos are never modified; if saving fails, the app keeps the current edit intact and offers **Try Again**.

### End-to-End Flow (What the User Sees)

1. **Choose Your Videos**: Click one large **"Choose Videos"** button (using the default picker matching where users store videos—Finder folders or local Apple Photos, decided in §6). If Photos is enabled and an item is stored only in iCloud while offline, show a calm message explaining it is not on this Mac yet with a **"Choose another video"** button (preserving the current edit). Selected clips appear as large thumbnail cards with plain length (*"2 min 15 sec"*) and labeled **Move Up**, **Move Down**, and **Remove** buttons.
2. **Pick the Parts to Keep**: Watch each clip and mark the moments to keep (see §2), with clear **Undo** on every change.
3. **Watch Preview**: Built-in large player (**Play / Pause**, **Start Over**) lets the user watch the assembled moments *without exporting first*, showing a plain loading indicator while the preview prepares.
4. **Save Finished Video**: One big **"Save Finished Video"** button saves automatically under a unique friendly name in `Movies` (e.g., `My Video 2026-12-29.mp4`), with a friendly optional **"Save Somewhere Else"** button if the user wants another folder. When complete, the screen displays **"Your video is ready!"** with **"Watch Video"** and **"Show in Finder"**.

---

## 2. First-Release Editing Workflow: Visual Keep / Skip Selection (Decided)

The first release uses **visual selection by watching**—no written scripts, no transcripts, and no speech recognition.

- **Single user action**: While watching a clip, tap **"Keep From Here"** where a good moment starts and **"Stop Keeping Here"** where it ends (skipping everything outside kept moments), then adjust clip order with **Move Up / Move Down** or reverse any change with **Undo**.
- **Simple keep/skip states**: Each completed kept moment appears as a visible, replayable selection with a plain **Remove** button (reversible with **Undo**). Unmarked clips stay kept in full by default (clearly labeled *"Whole clip kept"*); if a user marks *"Keep From Here"* and moves on without tapping *"Stop Keeping Here"*, the moment runs to the end of that clip (visible and editable/undoable). Multiple moments from one clip stay in source order; clips are reordered with **Move Up / Move Down**.
- **Concrete example**: Pick 3 family video clips -> watch each clip and tap **"Keep From Here"** and **"Stop Keeping Here"** around the 10 smiling seconds in each -> preview and save one clean 30-second keepsake video.
- **Why this fits v1**: 100% offline, tiny app size, instant on any Apple Silicon Mac, works identically on talking and silent family/travel videos, and produces zero AI-cutting surprises.
- **Later possibilities (out of v1 scope)**: Transcript-based cutting, written-script matching, or natural-language editing could be explored in a future version only if users later ask for them.

---

## 3. Hidden Engine & Mac Tech Stack

The user never sees edit files or technical settings. Underneath the UI, kept moments and clip order live in a simple in-memory **`Codable` Edit Plan** (deferring persisted autosave, crash recovery, Redo, and drag-and-drop until observed user need).

### Stack Choice: Native Swift + SwiftUI + AVFoundation

- **Chosen stack**: **Native Swift + SwiftUI + AVFoundation**, targeting **Apple Silicon Macs (macOS 14+)**.
  - Pure Apple system frameworks: **no bundled FFmpeg dependency** and **no bundled speech/AI models** (if a future release ever ships FFmpeg or third-party media runtimes, review the exact build components and distribution arrangement before making license claims).
  - Enables a **shared composition and video layout** (`AVMutableComposition` + `AVVideoComposition`) for both in-app preview (*watch without exporting first*) and export, plus native macOS VoiceOver, keyboard navigation, and Dynamic Type support.

### Target Clip Profiles & Hidden Engine Rules

- **M1 target clip profile**: Matching landscape 8-bit SDR `.mp4`/`.mov` (`H.264` or 8-bit `HEVC`) CFR clips with optional mono/stereo AAC or PCM audio and no rotation. Unsupported inputs fail cleanly with plain-language guidance.
- **M2 expanded clip profile**: Mixed portrait and landscape clips, iPhone VFR, rotation metadata, and real iPhone HDR converted to SDR `.mp4`.
- **Automatic defaults**: `.mp4` (H.264 + stereo 48 kHz AAC), `1920x1080` landscape (or `1080x1920` portrait in M2) at `30 fps` CFR, with aspect-fit padding (`fit: pad`) so nothing is accidentally cropped. Playback is verified on named target destinations (macOS QuickTime/Photos plus whichever sharing app the owner names in §6).
- **Cut precision, A/V sync & export path**:
  - Half-open `[start, end)` intervals in rational `CMTime` on the first non-attached video track (with rotation applied in M2) and default/first audio track, anchored to a shared source time origin (`0` at first presented video picture after edit lists), with silence inserted for gaps or video-only clips.
  - Prototype `AVAssetExportSession` on target clips to verify actual output format and timing; if exact frame or PCM sample guarantees require tighter control than export presets provide, use **`AVAssetReader` + `AVAssetWriter`** with explicit frame/sample scheduling and always verify **decoded** output.
- **Safe atomic saving**: Export to a temporary `.mp4` in the destination folder, delete the temp file on cancel/failure, never overwrite any source file (checked by file identity), and publish with atomic no-replace by default (generating a unique filename in `Movies`; replacing only when the user explicitly confirms in the optional *"Save Somewhere Else"* sheet).

---

## 4. App Language

The **app's own copy** (every app button, label, and error message) uses warm, everyday **Vietnamese** (e.g., *"Chọn video"*, *"Giữ từ đây"*, *"Dừng giữ ở đây"*, *"Xem thử"*, *"Lưu video"*, *"Hoàn tác"*), avoiding literal tech translations. Implement via Apple String Catalogs (`Localizable.xcstrings`) with English alongside for development/testing. Because macOS system screens (Installer, file picker, optional Save dialog) follow each Mac's system language, verify those real screens in the language trial participants use on their Macs and match the observed button wording in the download instructions.

---

## 5. Milestones

**Release progression (decided):** **M1** is the internal engineering slice on the narrow SDR CFR profile, and **M2** is the **first audience release** hosting the first uncoached older-adult trial on team-recorded representative phone/Mac footage (iPhone portrait and landscape, VFR, rotation, HDR). *(Real sample clips from the owner are welcome any time before M2.)*

1. **M1 — Core End-to-End Engineering Slice & Cold-Install Verification**
   - **Delivers**: Signed, notarized, stapled home-domain `.pkg` installer (`~/Applications`, Apple Silicon, macOS 14+, zero password required) containing the SwiftUI app: one default video picker (Finder, or local Photos per §6—including the offline iCloud-only message with *"Choose another video"* and no-edit-loss recovery if Photos ships in M1), thumbnail cards with labeled **Move Up / Move Down / Remove**, visual **Keep From Here / Stop Keeping Here** marking (with visible replayable kept selections, unmarked-clip/unfinished-mark defaults, and **Undo**), shared-composition preview (*watch without exporting first* with plain loading state), and one-click automatic-name save to `Movies` (+ *"Watch Video"*, *"Show in Finder"*, optional *"Save Somewhere Else"*, and failed-save recovery). Supports the M1 SDR CFR clip profile on the hidden `Codable` + `AVFoundation` engine.
   - **Verification**:
     - *Engine & edit-state tests*: Headless Swift tests on synthetic fixtures (distinct frame markers, non-keyframe cut, reordered clips, two separated moments from one clip, a missed end mark, Undo, short segment, timed audio tone + one silent clip, source-alias guard, atomic no-replace and failed-save recovery) asserting decoded frame count, frame markers, and A/V alignment.
     - *Cold-install & offline check*: Download the quarantined `.pkg` via browser onto an **untouched standard account** on macOS 14, **disconnect networking before installation**, then run first install (**confirming zero password prompt**) and first launch from **Launchpad / `~/Applications`**—confirming zero extra downloads, zero accounts, zero Terminal, zero security bypasses, and recording any ordinary macOS prompts.
     - *Accessibility & system-screen check*: Verify keyboard focus/navigation, VoiceOver labels, readable text sizing, and Installer/picker wording in the participants' Mac language on macOS 14.

2. **M2 — Real iPhone & Mac Footage Hardening (First Audience Release & Older-Adult Trial)**
   - **Delivers**: Expands the hidden engine to typical phone/Mac footage (iPhone portrait and landscape clips, VFR, rotation metadata, real iPhone HDR converted to SDR `.mp4`), plus Photos offline-item recovery if Photos is introduced here rather than M1.
   - **Verification**:
     - *Real-footage & HDR tests*: Team-recorded representative iPhone/Mac fixtures (portrait + landscape, VFR, rotation, and a **real iPhone HDR clip**), verifying SDR output, visual color result, portrait orientation, preview-vs-export consistency, and A/V sync on local footage; verify playback on the owner's named external sharing destinations separately.
     - *First uncoached older-adult acceptance trial*: Observe 1–2 representative older adults install, select, mark (including two separated moments and Undo), preview, save, and reopen their finished edit using original local phone/Mac clips without coaching, and confirm calm recovery on an unreadable (or iCloud-only Photos) file without losing the edit.

3. **M3 — One-Tap Polish & Observed Needs *(Post-v1, if prioritized)***
   - **Delivers**: Only features confirmed useful after M1–M2: optional one-tap smooth fade between clips, soft background music picker, and UI conveniences (drag-and-drop, autosave, Redo) only if observed needed.
   - **Verification**: Automated tests for each added feature plus usability check confirming single plain controls with Undo and zero technical parameters.

4. **M4 — Optional Wider Trial & Copy Refinement**
   - **Delivers**: Optional broader trial with additional older adults after M2/M3 to polish Vietnamese wording and any remaining hesitation points.

---

## 6. Open Questions for the Owner

*(Already decided: Apple Silicon Macs only on macOS 14+, visual keep/skip selection by watching with no speech recognition/transcripts in v1, offline editing after the one download, a password-free signed & notarized home-domain `.pkg` install for standard accounts, and M2 as the first audience release & older-adult trial using representative iPhone/Mac footage. Owner sample clips are welcome any time before M2.)*

1. **Where do your users keep their videos, and where do they share the finished video?**
   - *Choices*: Folders/Desktop in Finder, Apple Photos (which may store older clips only in iCloud), or both — and where they play/send the finished video (e.g., QuickTime, Zalo, Facebook, YouTube).
   - **Recommendation**: Start M1 with **Finder folders** (simplest offline path) unless your users keep all videos in Apple Photos, and test playback on QuickTime + your #1 sharing app.

2. **Apple Developer account for release signing**
   - Do you have (or plan to use) an **Apple Developer account** so macOS opens the downloaded installer and app without security warnings?
   - **Recommendation**: Yes — required to sign, notarize, and staple the password-free installer so older users never hit Gatekeeper blocks.

3. **Which language do your users read most comfortably?**
   - **Recommendation**: **Vietnamese** for all app screens (verifying macOS Installer and picker screens in whatever system language the trial Macs use).

4. **One must-have extra (if any) & M2 trial participants**
   - Is there **one** extra capability (such as gentle fades between clips or soft background music) that would make the first release unusable if missing, and do you have 1–2 older adults available for the M2 uncoached trial?
   - **Recommendation**: Keep fades and background music for M3 unless one is essential on day one, and run the M2 trial on a base M1 Mac (macOS 14).
