# Video Editor — Product & Technical Plan

## 1. Product, Installation & User Flow

A self-contained Mac app built for **older, non-technical people** on **Apple Silicon Macs (M1 and newer, macOS 14+)**. **After the one download, users can edit and save videos already on their Mac without internet**—no Terminal, no separate downloads, no developer tools, no accounts, and no settings screens.

### Installation Path (Conditional on §6 Question 2)

Ship **one signed, notarized, and stapled `.pkg` installer** (fixed destination, no optional checkboxes) so users click through Apple's standard Installer rather than dragging icons inside a disk image. Both branches sign the `.app` and any nested executables with **Developer ID Application** (hardened runtime), sign the `.pkg` with **Developer ID Installer**, and notarize and staple the release using the owner's Apple Developer team:

- **Branch A *(Recommended default — installer can approve an installation for this Mac)*:** System-domain `.pkg` installing to `/Applications`. Clicks: double-click `.pkg` -> **Continue** -> **Install** (approve with Mac credentials if macOS asks) -> **Close** -> open the app from `/Applications` (or Launchpad), clicking **Open** if macOS shows its ordinary first-launch confirmation.
- **Branch B *(If users must install unaided on a standard non-admin account without someone else's password)*:** Prototype a current-user home-domain `.pkg` installing to `~/Applications`, verifying its actual click-through screens and where users open the app (or use a direct-launch signed/notarized `.app` only if accepted by the owner and passing the same one-artifact test).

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

**Audience-release gate (conditional on §6 Question 4):** The owner's real sample clips determine which milestone is the first audience release:
- **If the owner's sample clips fit M1's narrow SDR CFR profile:** M1 is the first audience release and includes the uncoached older-adult trial on those original clips.
- **Otherwise *(Recommended default expectation for typical phone/Mac footage)*:** M1 is the working engineering slice on supported sample clips, and **M2 is the first audience release** hosting the uncoached older-adult trial on the owner's original clips.

1. **M1 — Core End-to-End Mac App & Cold-Install Verification**
   - **Delivers**: Signed, notarized, stapled `.pkg` installer matching the chosen §1 branch (Apple Silicon, macOS 14+) containing the SwiftUI app: one default video picker (Finder, or local Photos per §6—including the offline iCloud-only message with *"Choose another video"* and no-edit-loss recovery if Photos ships in M1), thumbnail cards with labeled **Move Up / Move Down / Remove**, visual **Keep From Here / Stop Keeping Here** marking (with visible replayable kept selections, unmarked-clip/unfinished-mark defaults, and **Undo**), shared-composition preview (*watch without exporting first* with plain loading state), and one-click automatic-name save to `Movies` (+ *"Watch Video"*, *"Show in Finder"*, optional *"Save Somewhere Else"*, and failed-save recovery). Supports the M1 SDR CFR clip profile on the hidden `Codable` + `AVFoundation` engine.
   - **Verification**:
     - *Engine & edit-state tests*: Headless Swift tests on synthetic fixtures (distinct frame markers, non-keyframe cut, reordered clips, two separated moments from one clip, a missed end mark, Undo, short segment, timed audio tone + one silent clip, source-alias guard, atomic no-replace and failed-save recovery) asserting decoded frame count, frame markers, and A/V alignment.
     - *Cold-install & offline check*: Download the quarantined `.pkg` via browser onto an untouched target account matching the chosen §1 branch on macOS 14, **disconnect networking before installation**, then run first install and first launch from the documented app location—confirming zero extra downloads, zero accounts, zero Terminal, zero security bypasses, and recording any ordinary macOS prompts.
     - *Accessibility & conditional early trial*: Verify keyboard focus/navigation, VoiceOver labels, readable text sizing, and Installer/picker wording in the participants' Mac language on macOS 14. If the owner's sample clips fit M1, run the uncoached older-adult trial here (install, pick local videos, mark two moments + undo, preview, save, reopen); otherwise run the trial in M2.

2. **M2 — Real iPhone & Mac Footage Hardening (First Audience Release if Samples Need Mixed/VFR/HDR)**
   - **Delivers**: Expands the hidden engine to mixed portrait + landscape clips, iPhone VFR, rotation metadata, real iPhone HDR converted to SDR `.mp4`, and Photos offline-item recovery if Photos is introduced here rather than M1.
   - **Verification**:
     - *Real-footage & HDR tests*: Mixed real iPhone/Mac fixture including a **real iPhone HDR clip**, verifying SDR output, visual color result, portrait orientation, preview-vs-export consistency, and A/V sync on local footage; verify playback on the owner's named external sharing destinations separately.
     - *Uncoached older-adult acceptance trial (when gated here)*: Observe 1–2 representative older adults install, select, mark (including two moments and Undo), preview, save, and reopen their finished edit using the original local clips as users already have them, plus confirming calm recovery on an unreadable (or iCloud-only Photos) file without losing the edit.

3. **M3 — One-Tap Polish & Observed Needs *(Post-v1, if prioritized)***
   - **Delivers**: Only features confirmed useful after M1–M2: optional one-tap smooth fade between clips, soft background music picker, and UI conveniences (drag-and-drop, autosave, Redo) only if observed needed.
   - **Verification**: Automated tests for each added feature plus usability check confirming single plain controls with Undo and zero technical parameters.

4. **M4 — Optional Wider Trial & Copy Refinement**
   - **Delivers**: Optional broader trial with additional older adults after M2/M3 to polish Vietnamese wording and any remaining hesitation points.

---

## 6. Open Questions for the Owner

*(Already decided: Apple Silicon Macs only on macOS 14+, visual keep/skip selection by watching with no speech recognition/transcripts in v1, 100% offline on the Mac, and a fully automated signed & notarized single installer with no separate downloads, no Terminal, and no technical steps.)*

1. **Where do your users keep their videos, and where do they share the finished video?**
   - *Choices*: Folders/Desktop in Finder, Apple Photos (which may store older clips only in iCloud), or both — and where they play/send the finished video (e.g., QuickTime, Zalo, Facebook, YouTube).
   - **Recommendation**: Start M1 with **Finder folders** (simplest offline path) unless your users keep all videos in Apple Photos, and test playback on QuickTime + your #1 sharing app.

2. **Who approves installation, and do you have an Apple Developer account?**
   - **Can the person installing the app approve an installation for this Mac, or do they need to install it on their own without someone else's password?**
   - Do you have (or plan to use) an **Apple Developer account** for release signing and notarization?
   - **Recommendation**: **Branch A** (system `.pkg` to `/Applications` with ordinary macOS approval + Apple Developer signing/notarization); switch to **Branch B** (per-user `~/Applications` `.pkg`) if users must install unaided on a standard non-admin account.

3. **Which language do your users read most comfortably?**
   - **Recommendation**: **Vietnamese** for all app screens (verifying macOS Installer and picker screens in whatever system language the trial Macs use).

4. **Real sample footage, trial setup & one must-have extra (if any)**
   - Please share **one real set of videos as users already have them** (without converting or preparing them) plus what the finished cut should look like, and tell us which Mac and 1–2 older adults can run the uncoached trial. The team will inspect the sample clips to determine whether the first audience release lands at M1 or M2.
   - Is there **one** extra capability (such as gentle fades between clips or soft background music) that would make the first release unusable if missing?
   - **Recommendation**: Expect **M2** as the first audience release for typical mixed iPhone/Mac family clips, run the trial on a base M1 Mac (macOS 14), and keep fades/music for M3 unless one is essential on day one.
