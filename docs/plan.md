# Video Editor — Product & Technical Plan

## 1. Product & User Flow

A simple, self-contained **Mac app** built for **older, non-technical people** on **Apple Silicon Macs (M1 and newer, macOS 14+)**.

### Zero-Friction Installation (Decided)

The user receives **one signed and Apple-notarized installer** (`.dmg` or `.pkg`). Opening it sets up everything automatically—no Terminal, no separate downloads, no choices to make, no accounts, and no macOS *"unidentified developer"* security workarounds. Every dependency (including the local speech model when added) is bundled inside the app or installed automatically by the installer.

### Accessibility & Simplicity Rules

- **Large, readable UI**: Large text and buttons (high contrast, generous spacing), always with clear text labels—never mystery icon-only buttons.
- **One step per screen**: A simple 4-step flow with one obvious primary button ("Continue") and always-visible **Back** and **Undo** buttons.
- **Zero technical jargon**: Users never see file paths, timestamps, `fps`, `codec`, `resolution`, `VFR`, or script syntax.
- **Calm, plain-language errors**: If a file cannot be opened, the app explains what to do in everyday words (e.g., *"This video couldn't be opened. Please choose another video from Photos or Finder."*).
- **Safe by default**: Original videos are never modified or overwritten.

### End-to-End Flow (What the User Sees)

1. **Step 1 — Choose Your Videos**
   - Big **"Choose Videos"** button (opens the standard Mac file/Photos picker) plus a large drop area (*"Drop your videos here"*).
   - Selected videos appear as large picture cards showing a thumbnail, friendly title, and plain length (*"2 min 15 sec"*). Big **Move Up**, **Move Down**, and **Remove** buttons let the user set the order.
2. **Step 2 — Pick What to Keep (Your Script)**
   - The app listens to the videos and displays what was spoken as large, readable sentences (details in §2).
   - The user simply **clicks any sentence to cross it out** (remove it), clicks **"Remove Long Pauses"** if desired, or moves sections up/down. Every action has an immediate **Undo** button.
   - For clips with no speech (e.g., family or travel clips), the user keeps the whole clip or uses simple **Trim Start / Trim End** buttons while watching.
3. **Step 3 — Watch Your Preview**
   - A large built-in video player with big **Play / Pause** and **Start Over** buttons lets the user watch the finished cut immediately—no waiting to export first—with a **Go Back & Change** button if anything needs tweaking.
4. **Step 4 — Save Your Video**
   - One big **"Save Finished Video"** button opens the standard Mac Save dialog (defaulting to the Movies folder with a friendly name like `My Video 2026-12-29.mp4`).
   - A clear progress bar shows *"Putting your video together… about 20 seconds left"*.
   - When finished, the screen says **"Your video is ready!"** with two large buttons: **"Watch Video"** and **"Show in Finder"** so the user never loses where the file was saved.

---

## 2. What "Script" Means for Non-Technical Users

For older users, a "script" must feel like paper and pen—not code or timelines.

| Option | How the user uses it | Where it runs & cost | Trade-offs |
|---|---|---|---|
| **A. Edit by spoken words (Transcript Script)** *(Recommended for v1)* | The app transcribes the videos into big readable sentences. Users tap sentences to remove them, tap one button to cut long pauses, or drag sections to reorder. Silent clips fall back to simple Trim buttons. | **100% on the Mac** (local `whisper.cpp` CoreML/Metal model). Free, private, works offline, no accounts or API keys. | Feels like crossing out lines on paper; supports Vietnamese and English accurately; adds ~150–500 MB for the local speech model; best for clips with speech. |
| **B. Guided Keep/Skip + Story Cards** | User taps **"Start Keeping"** / **"Stop Keeping"** while watching, or fills a simple story card list (*Opening -> Main Story -> Ending*). | **100% on the Mac**, zero AI models, tiny app size. | Works equally well on silent family/travel videos with zero AI mistakes, but requires watching through clips manually rather than cutting from text. |
| **C. Plain-language instructions** | User types or speaks *"keep the garden story, cut pauses, put the beach clip last"*. | Needs an **online AI service** (managed by you, with internet + ongoing API cost, since users must never handle keys/accounts) or a heavy local LLM. | Most conversational, but slower, costs money per use (or needs a high-RAM Mac), and unpredictable AI cuts are hard for older users to fix. |

**Recommendation:** Build **M1** with simple visual Pick/Trim/Reorder so older users get a working Mac app immediately, then add **Option A (On-device Transcript Script)** in **M2** as the headline automatic script-cutting experience. Keep **written-script matching** (paste a script, auto-select the best spoken takes) for **M3**.

*Note on speech recognition:* Apple's built-in `SFSpeechRecognizer` has limited offline language availability (especially for Vietnamese) and server duration caps. Bundling/provisioning a local **`whisper.cpp`** model (accelerated by Apple Silicon CoreML/Metal) guarantees offline Vietnamese + English accuracy, handles long videos, and never requires user accounts or API keys.

---

## 3. Hidden Engine & Mac Tech Stack

The user never sees an edit file or technical setting, but underneath the UI, every action updates a clean **hidden internal Edit Plan** (Swift `Codable` model, serialized to JSON internally for autosave, Undo/Redo, crash recovery, and automated testing).

### Stack Decision: Native SwiftUI + AVFoundation vs. Bundled FFmpeg

| Option | Pros | Cons |
|---|---|---|
| **Native Swift + SwiftUI + AVFoundation** *(Recommended)* | Tiny self-contained Mac app; **instant live preview** (`AVPlayer` plays `AVMutableComposition` directly with zero export wait); built-in macOS Dynamic Type & VoiceOver accessibility; native iPhone/Mac video support (`.mov`/`.mp4`, H.264, HEVC, VFR, rotation, Photos library, hardware H.264/AAC export); **zero third-party GPL/LGPL licensing issues** for DMG or App Store distribution. | Less support for exotic containers (MKV, WebM, AVI) that older Mac/iPhone users rarely encounter. |
| **SwiftUI + Bundled FFmpeg** | Supports exotic containers and FFmpeg filtergraphs. | Bundling `libx264` brings **GPL obligations** (requiring open-sourcing the app or shipping an LGPL-only build); adds ~80–120 MB + complex binary signing/notarization; still needs `AVPlayer` for instant preview. |

**Recommendation: Native Swift + SwiftUI + AVFoundation**, targeting **Apple Silicon Macs only (macOS 14+)**, shipped as a **code-signed and Apple-notarized** single installer/app (using the owner's Apple Developer account for release signing). In M2, `whisper.cpp` (CoreML/Metal) and its quantized model are bundled directly inside the app/installer so setup stays 100% automatic with zero user prompts or separate downloads.

### Automatic Defaults & Hidden Engine Guarantees

Every technical choice is decided automatically so the user never sees a settings panel:

- **Automatic output format**: Standard `.mp4` (H.264 video + stereo 48 kHz AAC audio) playable on Mac, iPhone, iPad, Zalo, Facebook, YouTube, and TVs.
- **Automatic size & frame rate**: Picks `1920x1080` (landscape) or `1080x1920` (portrait) automatically from the user's clips, at `30 fps` CFR, using letterbox/pillarbox (`fit: pad`) so faces or captions are never accidentally cropped when mixing vertical and horizontal clips.
- **Exact cut & A/V sync rules (hidden engine)**:
  - Uses exact rational `CMTime` arithmetic on half-open `[start, end)` intervals on the selected video presentation timeline (selecting the first non-attached video track with rotation applied, and the default/first audio track).
  - Anchors audio and video to the same source time origin (`0` at the first presented video frame after container edit lists), preserves relative A/V offset, inserts silence for gaps or video-only clips, and pads/trims each segment's audio to match its exact quantized video duration (`N × (48,000 / 30)` = `N × 1,600` pre-AAC samples at `30 fps`) before joining segments.
  - Handles standard Mac/iPhone inputs (`.mov`/`.mp4`, H.264/HEVC, VFR, rotation metadata, SDR and iPhone HDR tone-mapped to SDR MP4). Unreadable, audio-only, or DRM-protected files fail cleanly with a plain-language message.
- **Safe atomic saving**: Exports to a temporary `.mp4` in the destination folder, cleans up on cancel/failure, and publishes safely (atomic no-replace unless the user explicitly confirmed Replace in the Mac Save dialog; never overwrites any source video, checked by file identity).

---

## 4. App Language

Because the intended users are likely Vietnamese-speaking older adults, the interface should use warm, everyday **Vietnamese** on every screen (e.g., *"Chọn video"*, *"Cắt bỏ đoạn này"*, *"Xem thử"*, *"Lưu video"*, *"Hoàn tác"*)—avoiding awkward translations of technical terms.

Build with Apple String Catalogs (`Localizable.xcstrings`) from day one so Vietnamese is the primary UI language and English is maintained alongside for development or optional switching (confirmed in §6).

---

## 5. Milestones

Reordered so **M1 is already a real double-click Mac app** an older person can use end to end. Every milestone verifies both technical correctness and zero-technical-knowledge usability.

1. **M1 — Usable Mac App: Download, Open, Pick, Trim/Reorder, Preview & Save (First End-to-End Release)**
   - **Delivers**: Signed and Apple-notarized single installer (`.dmg`/`.pkg`) containing the self-contained Apple Silicon SwiftUI `.app` with the 4-step large-text wizard: choose/drop videos, reorder with Up/Down buttons, simple visual Keep/Trim Start & End controls with Undo, instant `AVPlayer` preview, and one-click Save to `.mp4` (with *"Watch Video"* and *"Show in Finder"* finish screen). Built on the hidden `Codable` Edit Plan and `AVFoundation` engine with `CMTime` cut precision, A/V sync, silent-clip handling, automatic 1080p/30fps/aspect-fit defaults, and safe atomic saving.
   - **Verification**:
     - *Engine tests*: Headless Swift tests on synthetic fixtures (distinct frame markers, non-keyframe cut, reordered clips, short segment, timed audio tone + one silent clip, source-alias and no-overwrite guards) asserting decoded frame count, frame markers, and A/V alignment.
     - *Fresh-Mac usability check*: On a fresh Apple Silicon Mac (no developer tools), go **from downloading the installer to opening the app with zero Gatekeeper warnings to producing a finished `.mp4`** using only clicks—confirming zero Terminal steps, zero separate downloads, zero choices/settings, and plain-language error messages on an invalid file.

2. **M2 — Automatic Script Cutting (Edit by Spoken Words, 100% On-Device) + Real Footage Hardening**
   - **Delivers**: Bundled local `whisper.cpp` (CoreML/Metal) and speech model inside the single installer/app (zero extra setup or prompts). Displays spoken sentences in large text; users tap sentences to cross out/restore, click one-tap **"Remove Long Pauses"**, reorder sections, and watch immediate Preview updates with Undo (silent clips stay on M1's simple trim controls). Hardens automatic handling of real mixed iPhone/Mac clips (portrait + landscape, VFR, rotation, iPhone HDR -> SDR).
   - **Verification**:
     - *Accuracy & media tests*: Labeled spoken fixture (Vietnamese + English phrases with known intervals and boundary tolerance) verifying that crossing out/reordering sentences exports the right words in order; mixed real-world iPhone/Mac fixture asserting frame order, orientation, and A/V sync.
     - *Usability check*: On a fresh offline Mac, confirm speech reading works out of the box with only a friendly progress bar (no model download prompts, no accounts, no API keys) and removing a sentence updates Preview immediately with Undo.

3. **M3 — Written-Script Matching & One-Tap Polish *(Post-v1, if prioritized)***
   - **Delivers**: Optional features chosen by the owner: paste/load a written script to auto-pick matching spoken takes, a single **"Smooth transitions"** toggle (gentle fade between clips), a single **"Show large captions"** toggle (auto-generated from the transcript), and a simple soft background music picker.
   - **Verification**: Automated tests for multi-take script matching, transition frames/duration, and caption text/timing; usability check confirming every option is a single plain on/off toggle with Undo and zero sliders or technical parameters.

4. **M4 — Real-User Trial & Copy/Accessibility Polish**
   - **Delivers**: Guided trial with 2–3 real older users, finalized Vietnamese copy pass, readability/contrast adjustments, and fixes for any hesitation points or edge-case recovery flows observed.
   - **Verification**: Observe an older user go from downloading the installer to watching their finished saved video without coaching, confirming zero confusing labels or dead ends.

---

## 6. Open Questions for the Owner

*(Already decided: Apple Silicon Macs only, and a fully automated signed & notarized single installer with no separate downloads, no Terminal, and no user choices.)*

Remaining choices that genuinely change what we build:

1. **How will your users most often decide what to cut?**
   - **Option A (Recommended):** Videos where someone is talking—the app listens, shows the spoken words as big sentences, and the user taps sentences to cut them out or taps one button to remove long pauses (silent clips still have simple trim buttons).
   - **Option B:** Mostly silent family or travel videos—skip speech reading at first and focus on big visual *"Keep / Skip"* buttons and simple story templates.
   - **Option C:** Users type or speak free-form requests like *"make a 1-minute birthday highlight"*—requires internet and an online AI service that you run/pay for so users never touch accounts or keys.

2. **What language should the app show on screen?**
   - **Recommendation:** **Vietnamese** on every button and message (with English kept alongside for testing or optional switching).

3. **Should the app work completely offline with zero ongoing costs?**
   - **Recommendation:** **Yes — 100% offline on the Mac** (free forever, family videos stay private on their computer, no login needed). Only pick an online service if Option C above is essential.

4. **Are any extra touches required in the very first release?**
   - *Examples:* Automatic large captions on the video, gentle fades between clips, or soft background music.
   - **Recommendation:** Ship picking, cutting/reordering, previewing, and saving first (M1–M2), then add captions and gentle fades in M3 after real users try it.
