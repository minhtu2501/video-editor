# Video Editor — Product & Technical Plan

## 1. What the Tool Does

A macOS tool that turns a plain-text **edit script** and local **source footage** into a finished video—no manual timeline dragging.

**End-to-end flow:**

1. **Input**: One or more local media files (screen recordings, camera clips, audio tracks) plus a single edit script (`edit.yaml`) describing which segments to keep, their order, and basic polish.
2. **Validate & plan**: The tool checks that every source file exists, timestamps fall within each clip's actual duration, and settings are valid. An optional `--dry-run` prints the planned timeline and total duration before encoding.
3. **Render**: The tool cuts the requested segments, normalizes mismatched resolutions/frame rates, applies transitions, audio levels, and captions, and encodes the result.
4. **Output**: A single finished `.mp4` (H.264 + AAC) playable across macOS, web, and mobile.

Because the edit lives in a plain text file, edits are repeatable, diffable in Git, easy to tweak, and easy to generate programmatically later.

---

## 2. Script Format

### Proposed Format: Declarative YAML Edit List

Use a **YAML edit list** as the canonical script format. YAML is concise, readable by humans, supports inline `# comments` for scene notes, and is a clean target if natural-language or transcript-driven editing is added later.

#### Worked Example (`demo.yaml`)

```yaml
output:
  path: out/demo.mp4
  resolution: 1920x1080
  fps: 30
  fit: pad            # pad (default, no cropping) | crop

sources:
  intro: raw/intro.mov
  screen: raw/screen-recording.mp4
  bgm: raw/music.mp3

timeline:
  - source: intro
    start: "00:00:02.5"
    end: "00:00:10.0"
    caption: "Welcome to the quick demo."

  - source: screen
    start: "00:01:15.0"
    end: "00:01:32.0"
    transition_in:
      type: crossfade
      duration: 0.5
    volume: 1.0

  - source: intro
    start: "00:00:45.0"
    end: "00:00:52.0"
    mute: true
    transition_in:
      type: fade
      duration: 0.5

audio:
  background:
    source: bgm
    volume: 0.15
    fade_in: 1.0
    fade_out: 2.0
    loop: true

captions:
  burn_in: true       # bake captions into video (false = soft subtitle track)
  srt: raw/extra.srt  # optional external .srt instead of/in addition to inline captions
```

### Operations in v1 vs. Later

| Scope | Supported Operations |
|---|---|
| **v1 (initial release)** | • Cut/trim clips by `start` / `end` timestamp (`HH:MM:SS.mmm` or seconds)<br>• Reorder and concatenate segments from multiple source files<br>• Auto-normalize resolution, aspect ratio (`pad` or `crop`), pixel format, and frame rate<br>• Basic transitions: hard cut (default), `fade` (through black), and `crossfade`<br>• Audio controls: per-clip `mute` / `volume`, plus one optional background music track (`volume`, `fade_in`, `fade_out`, `loop`)<br>• Captions: inline per-segment text or external `.srt` file, burned in or embedded<br>• Preflight validation and `--dry-run` timeline summary |
| **Later (v2+)** | • **Transcript / spoken-script editing**: transcribe footage, delete/reorder sentences, auto-map back to timestamps<br>• **Natural-language editing**: turn a prose prompt into a YAML edit list via an LLM<br>• Automatic silence and filler-word removal<br>• Picture-in-picture, split-screen, speed ramps, keyframes, color grading/LUTs, automatic audio ducking<br>• Interactive visual timeline or live preview player |

---

## 3. Shape of the Software on macOS

| Option | Pros | Cons |
|---|---|---|
| **Command-line tool (CLI)** (`vidcut render edit.yaml`) | Fastest to build and verify; ideal for script-driven & automated workflows; zero UI boilerplate; easy automated end-to-end testing. | No visual preview or drag-and-drop; less approachable for non-terminal users. |
| **Native SwiftUI macOS app** | Familiar macOS window, file pickers, AVPlayer preview, progress UI. | Much higher upfront complexity; harder to automate/test headlessly; risks drifting into building another manual timeline GUI. |
| **Mix: CLI + core library first, thin SwiftUI wrapper later** | Delivers a working, testable tool immediately; keeps parsing/rendering decoupled from UI; lets a lightweight GUI (open script, preview output, click Render) be added later without a rewrite. | Requires keeping engine logic separate from CLI argument parsing from day one (negligible effort). |

**Recommendation: CLI-first with a clean core library boundary (Mix path).**
The whole point of this tool is script-driven automation without timeline work. Starting as a CLI delivers 100% of that value with minimal code and full testability, while leaving the door open for a thin SwiftUI front end once the script schema and rendering pipeline are proven.

---

## 4. Tech Choices

### Rendering Engine: FFmpeg vs. AVFoundation

- **FFmpeg (`ffmpeg` + `ffprobe`)** *(Recommended)*
  - **Pros**: Handles virtually every input container and codec (iPhone HEVC, variable-frame-rate screen recordings, MKV, WebM) without format errors; mature filtergraph for scaling, `xfade`/`acrossfade`, audio mixing, and subtitle burn-in; supports macOS hardware encoding via `h264_videotoolbox` (with automatic `libx264` software fallback); every render reduces to an inspectable, reproducible command.
  - **Cons**: External binary dependency (`brew install ffmpeg`, or bundled later if packaged as an app); building `filter_complex` expressions requires disciplined unit tests.
- **AVFoundation** (`AVMutableComposition` / `AVAssetExportSession`)
  - **Pros**: Built into macOS with no external binaries; strong native Apple Silicon integration and live playback preview in SwiftUI.
  - **Cons**: Narrower input format support (struggles with MKV/WebM/unusual VFR files); crossfades, text burn-in, and multi-track audio mixing require significantly more boilerplate; macOS-only and harder to debug than an explicit FFmpeg pipeline.

### Language: Python vs. Swift vs. TypeScript

- **Python 3.11+ (managed with `uv`)** *(Recommended)*
  - **Pros**: Minimal code for YAML parsing, validation, FFmpeg orchestration, and `pytest` suites; first-class ecosystem for v2 local transcription (`mlx-whisper` on Apple Silicon) and LLM script generation.
  - **Cons**: Distributing as a standalone `.app` later requires extra packaging compared to a compiled Swift binary (though CLI install via `uv` is trivial).
- **Swift (SwiftPM)** *(Runner-up)*
  - **Pros**: Single native binary; seamless path if a SwiftUI app or AVFoundation is chosen early.
  - **Cons**: More ceremony for YAML/schema/CLI work and weaker local AI/transcription ergonomics.
- **TypeScript / Node**
  - **Cons**: Adds a Node runtime without gaining native macOS integration or local ML tooling.

### Where AI / Transcription Fits (v2, Decoupled)

Keep the **render engine 100% deterministic, offline, and free of API keys**. When natural-language or transcript-based editing is added in v2, it acts as an upstream compiler step:

```text
source video ──► transcribe (local mlx-whisper) ──► transcript / user prompt ──► compile edit.yaml ──► deterministic renderer
```

Because AI only generates or edits the YAML script, users can always inspect, tweak, and re-render deterministically without re-running models.

### Recommended Stack & Dependencies

- **Language & tooling**: Python 3.11+, managed with `uv`
- **Media engine**: `ffmpeg` + `ffprobe` (Homebrew)
- **Runtime dependencies (kept minimal)**:
  - `PyYAML` — parse YAML edit scripts
  - `pydantic` — strict schema validation with clear field-level error messages
  - `argparse` (stdlib) — CLI parsing without extra framework overhead
- **Testing**: `pytest`, generating tiny synthetic test clips on the fly with `ffmpeg -f lavfi` so the repo needs no committed binary media fixtures.

---

## 5. Milestones

Each milestone is small, produces runnable output, and is independently verifiable.

1. **M1 — Minimal cut & join (first real video)**
   - **Delivers**: Core schema (`output`, `sources`, `timeline` with `start`/`end`), FFmpeg filtergraph builder that trims segments, normalizes resolution/fps (`pad` or `crop`), and concatenates them into a single MP4, exposed via `vidcut render <script.yaml>`.
   - **Verification**: Automated `pytest` test generates two synthetic test clips via FFmpeg, runs `vidcut render`, and asserts via `ffprobe` that the output is a valid H.264/AAC MP4 with the expected resolution, frame rate, and total duration (within ±0.1s).

2. **M2 — Validation, dry-run & Apple Silicon encoding**
   - **Delivers**: Preflight checks using `ffprobe` (missing files, `end <= start`, timestamps exceeding clip duration) with human-readable errors; `--dry-run` flag that prints the timeline summary, total duration, and exact FFmpeg command without encoding; `h264_videotoolbox` hardware encoding with automatic `libx264` fallback.
   - **Verification**: Unit tests covering each invalid script condition (non-zero exit, clear message) and `--dry-run` (verifies no output file created); smoke test on real macOS screen/camera footage verifying hardware encoding works.

3. **M3 — Transitions & audio controls**
   - **Delivers**: `fade` and `crossfade` transitions between segments, per-clip `mute` and `volume`, and the optional `audio.background` track (`volume`, `fade_in`, `fade_out`, `loop`).
   - **Verification**: Automated test renders a two-clip crossfade with background audio and verifies via `ffprobe` and FFmpeg `volumedetect` that total duration reflects the crossfade overlap, audio stream is valid, and output audio is non-silent.

4. **M4 — Captions & subtitles**
   - **Delivers**: Inline segment `caption` text (converted internally to a temporary `.srt`) and external `.srt` input, supporting both burned-in subtitles (sensible default styling) and soft subtitle embedding (`burn_in: false`).
   - **Verification**: Automated tests verify soft subtitle track presence via `ffprobe` and confirm burned-in caption rendering succeeds cleanly and visibly modifies frame pixels in the captioned time range.

5. **M5 — Transcript / natural-language script generation *(Phase 2, after v1 is proven)***
   - **Delivers**: `vidcut transcribe` (using local `mlx-whisper`) and a script-drafting step that turns a text script or cut instructions into a standard `edit.yaml` consumed by M1–M4.
   - **Verification**: Run against a short spoken test clip, confirm generated `edit.yaml` passes M2 validation and renders cleanly via M1.

---

## 6. Open Questions for the Owner

Only decisions that materially change the architecture or milestone order:

1. **Primary script style for v1 — explicit edit list or spoken/natural-language script?**
   - *Why it matters*: If you want to write plain English instructions ("cut pauses, keep the intro and demo") from day one, local transcription (`mlx-whisper`) and an LLM step must move from M5 into M2.
   - **Recommendation**: Start with the **YAML edit list** in v1 so the cutter/renderer is solid and fast first, then layer natural-language / transcript compilation on top in M5.

2. **Interface — CLI-first or macOS GUI app from the start?**
   - *Why it matters*: A GUI-first requirement changes the stack toward Swift/SwiftUI immediately.
   - **Recommendation**: **CLI-first**; decide on a thin SwiftUI wrapper only after using the CLI on real videos.

3. **Language — Python or Swift?**
   - *Why it matters*: Sets the repo layout, packaging, and ease of adding local Whisper/AI steps later.
   - **Recommendation**: **Python 3.11+ (`uv`)** + FFmpeg. Pick **Swift** instead only if a native macOS `.app` or AVFoundation is a firm goal.

4. **Default video orientation & aspect-ratio handling**
   - *Why it matters*: Screen recordings (16:9) vs. phone/social clips (9:16) behave differently when mixed.
   - **Recommendation**: Default to `1920x1080` at `30fps` with `fit: pad` (letterbox/pillarbox instead of cropping content), overridable per script or per clip.

5. **Caption default — burned-in or soft `.srt` track?**
   - *Why it matters*: Determines whether text styling defaults are needed in v1.
   - **Recommendation**: **Burned-in by default** (works reliably on every player and social platform), with `burn_in: false` to embed a soft track instead.
