# Video Editor — Product & Technical Plan

## 1. What the Tool Does & v1 Release Boundary

A macOS command-line tool that turns a plain-text **edit script** and local **source footage** into a finished video—no manual timeline work.

**Proposed v1 acceptance flow (approve or revise in §6):**
An **explicit YAML edit list + local CLI** that handles **cut, reorder, preserve source audio, and export** into a finished `.mp4`. Polish features (transitions, background music, captions) and narrative/transcript-driven drafting are deferred to post-v1 milestones unless prioritized as v1 requirements by the owner.

**End-to-end flow:**

1. **Input**: Local source video files plus a single YAML edit script (`edit.yaml`) listing the segments to keep and their order.
2. **Validate & plan**: The tool validates schema, paths, FFmpeg capabilities, and timestamps against each source's selected video stream. `--dry-run` prints the quantized timeline, total duration, and planned FFmpeg command without encoding.
3. **Render**: The tool cuts the requested segments, keeps audio and video in sync, normalizes streams to the target output profile, and writes atomically to the destination `.mp4` (H.264 + AAC).

Because the edit lives in a plain-text file, edit decisions are repeatable under a specified tool/encoder configuration, diffable in Git, and easy to generate programmatically later.

---

## 2. Script Format (v1 Contract)

### Minimal Worked Example (`edit.yaml`)

```yaml
output:
  path: out/demo.mp4
  resolution: 1920x1080
  fps: 30
  fit: pad              # pad (default, no cropping) | crop

sources:
  intro: raw/intro.mov
  screen: raw/screen-recording.mp4

timeline:
  - source: intro
    start: "00:00:02.5"
    end: "00:00:10.0"

  - source: screen
    start: 75.0
    end: 92.0

  - source: intro
    start: "00:00:45.0"
    end: "00:00:52.0"
```

*This is a full v1 (M2) example; assuming valid inputs and the cut rules below, it produces **945 frames (31.5 seconds)** at 30 fps (`225 + 510 + 210` frames).*

### Core Field Contract

| Field | Required | Type | Default & Limits |
|---|---|---|---|
| `output.path` | Yes | String (path) | Resolved relative to YAML directory; `.mp4` destination; must not alias any existing source file (checked by file identity, covering symlinks and hard links); refuses to overwrite an existing file unless `--overwrite` is passed. |
| `output.resolution` | No | `"WxH"` string | Default `1920x1080`; positive even integers `W`, `H` (e.g., `1280x720`, `1920x1080`, `1080x1920`). |
| `output.fps` | No | Integer enum | Default `30`; allowed v1 output rates: `24`, `25`, `30`, or `60` (all divide 48,000 Hz evenly; VFR and fractional-rate inputs still convert to these output rates). |
| `output.fit` | No | Enum (`pad` \| `crop`) | Default `pad` (letterbox/pillarbox to preserve full frame). Output-level only in v1. |
| `sources` | Yes | Map (`alias: path`) | Non-empty map; paths resolved relative to the YAML file's directory. |
| `timeline` | Yes | YAML sequence | Non-empty ordered list; sequence order defines output playback order. |
| `timeline[].source` | Yes | String | Must match a key in `sources`. |
| `timeline[].start`, `end` | Yes | Quoted `"HH:MM:SS.mmm"` or decimal seconds | Nonnegative finite values; strictly `end > start`; parsed as exact decimal seconds. |

### Cut, Audio Sync, Input & Safety Rules

- **Strict YAML parsing**: Reject unknown keys and duplicate keys (custom `SafeLoader` check so typos or repeated keys never fail silently).
- **Stream selection & time origin**: Select the first non-attached video stream (excluding cover art / `attached_pic`) and the default audio stream, falling back to the first audio stream (ties broken by stream order). Define source time `0` as the first presented picture of the selected video after container edit lists, and express audio timestamps relative to that same origin. Measure video bounds through the end of the last presented frame, and fail with a clear error if that end cannot be established reliably.
- **Cut semantics & CFR quantization**: Treat `[start, end)` as a half-open interval on the source presentation timeline, selecting source media by presentation timestamp *before* CFR conversion. Define segment time `0` at the requested `start`. Quantize each segment's output frame count as `N = round((end - start) * fps)` (exact decimal arithmetic, half-away-from-zero) and reject any span with `N < 1` or no decoded video frame. On the CFR output grid, emit the most recent retained picture at or before each output tick, backfilling leading ticks with the first retained picture and holding the last picture as needed to emit exactly `N` frames. `--dry-run` prints quantized segment and total durations.
- **Audio preservation & sync**: Keep audio anchored to the requested `start` relative to source time `0`, inserting silence for any leading gap. Normalize audio to stereo 48 kHz. For each segment, trim or silence-pad audio—or generate full silence when a source has no audio stream—to an exact integer sample count of `N × (48,000 / fps)` before AAC encoding, and reset segment A/V timestamps to `0` before joining segments together via `concat`.
- **Target SDR input profile (verified in M2)**: 8-bit SDR video (`H.264`, 8-bit `HEVC`) in `.mp4`/`.mov` containers, with optional mono/stereo AAC or PCM audio. Unsupported media (e.g., HDR, 10-bit inputs unless explicitly added later, audio-only or image-only timeline entries, unreadable streams) fails fast with an actionable error.
- **Safe atomic publication**: Render to a temporary file in the target output directory (forcing `-f mp4` regardless of temp filename) and remove the temp file on any failure. Publish using atomic **no-replace** semantics by default (so a destination created after preflight is never overwritten) and atomic replacement only when `--overwrite` is passed.

### Scope: v1 vs. Later

| Scope | Operations |
|---|---|
| **v1 (initial release)** | Cut/trim by `[start, end)`, reorder and join clips from multiple sources, preserve & sync source audio (handling silent clips), normalize resolution/aspect (`pad` \| `crop`), VFR-to-CFR and rotation, preflight validation, `--dry-run`, atomic MP4 export. |
| **Post-v1 (prioritized by owner)** | Transitions (`crossfade`, `fade`), per-clip `mute`/`volume` and background music, captions/subtitles, narrative/transcript-driven script drafting, benchmarked hardware encoding, PiP/effects/speed ramps, GUI wrapper. |

---

## 3. Shape of the Software on macOS

| Option | Pros | Cons |
|---|---|---|
| **Command-line tool (CLI)** (`vidcut render edit.yaml`) | Fastest to build and verify; fits script-driven and automated workflows; zero UI boilerplate; easy automated end-to-end tests. | No visual preview or drag-and-drop. |
| **Native SwiftUI macOS app** | Familiar macOS window, file pickers, AVPlayer preview. | Much higher upfront build cost; harder to test headlessly; risks drifting into another manual timeline GUI. |
| **CLI first, optional GUI later** | Delivers the core script-driven workflow immediately while keeping internal code modular enough to wrap later if needed. | GUI is deferred until the CLI workflow is proven. |

**Recommendation: CLI-first with clean internal Python modules** (parser, planner, renderer, CLI). Defer any public library API or SwiftUI wrapper until the CLI has been used on real edits.

---

## 4. Tech Choices

### Rendering Engine: FFmpeg vs. AVFoundation

- **FFmpeg (`ffmpeg` + `ffprobe`)** *(Recommended)*
  - **Pros**: Strong support for our target 8-bit SDR input profile (`.mp4`/`.mov` with H.264 and 8-bit HEVC, screen recordings, VFR, rotation metadata); explicit filtergraph control over A/V trim/pad/concat; inspectable render commands; cross-platform bonus.
  - **Cons**: External binary dependency (`brew install ffmpeg`); filtergraph generation requires thorough automated tests; bundling FFmpeg later requires reviewing codec/FFmpeg licensing obligations (e.g., GPL when `libx264` is enabled).
- **AVFoundation** (`AVMutableComposition` / `AVAssetExportSession`)
  - **Pros**: Built into macOS with zero external dependencies; strong integration if building a native SwiftUI app with live preview.
  - **Cons**: Narrower format tolerance and higher boilerplate for A/V padding, caption rendering, and filter pipelines; macOS-only and harder to inspect than an explicit FFmpeg command.

### Encoder Baseline & Capability Checks

- **v1 encoder baseline**: Use explicit **`libx264` + AAC** for the developer CLI to ensure consistent quality and predictable testing. Validate required FFmpeg encoders and filters at startup and fail with an actionable error if missing.
- **Hardware encoding (`h264_videotoolbox`)**: Deferred. VideoToolbox does not automatically retry through `libx264` and does not accelerate filters or repeated-source decode costs. Only add an explicit CLI encoder option (and any explicit CLI-level retry policy) after benchmarking representative multi-cut footage.

### Language: Python vs. Swift vs. TypeScript

- **Python 3.11+ (managed with `uv`)** *(Recommended)*
  - **Pros**: Minimal boilerplate for strict YAML parsing, schema validation, FFmpeg orchestration, and `pytest` verification; strong ecosystem if Phase 2 adds local transcription or drafting helpers.
  - **Cons**: Standalone `.app` packaging is heavier than Swift (CLI installation via `uv` is trivial).
- **Swift (SwiftPM)** *(Runner-up)*: Single native binary and natural fit if a SwiftUI app or AVFoundation is required from day one, at the cost of more CLI/schema ceremony.
- **TypeScript / Node**: Adds a Node runtime without native macOS or local media/ML advantages.

### Where Narrative / Transcript Drafting Fits (Phase 2, Optional)

Keep core rendering **100% offline and free of API keys**. If narrative or transcript-based editing is added in Phase 2, it lives as an upstream drafting step that emits the same `edit.yaml` (using whatever mechanism fits the workflow—e.g., existing transcripts/SRTs, local speech-to-text such as `mlx-whisper`, and/or an LLM—without assuming every workflow needs both Whisper and an LLM).

### Recommended Stack & Dependencies

- **Language & tooling**: Python 3.11+, managed with `uv`
- **Media engine**: User-installed `ffmpeg` + `ffprobe` via Homebrew (`brew install ffmpeg` for v1; if burned-in captions ship in M4, requires `ffmpeg-full` or an equivalent `libass`-enabled build providing the `subtitles` filter)
- **Runtime dependencies**: `PyYAML` (with duplicate-key rejection), `pydantic`, stdlib `argparse`
- **Testing**: `pytest`, generating synthetic fixtures on the fly via `ffmpeg -f lavfi` (no binary media committed to Git)

---

## 5. Milestones

Each milestone is small and independently verifiable.

1. **M1 — Minimal hard-cut & join on matching SDR CFR inputs (first real video)**
   - **Delivers**: `vidcut render <script.yaml>` supporting a single fixed profile (**`1920x1080`, `30 fps`, matching 8-bit SDR CFR inputs with no rotation**) and explicitly rejecting scripts or sources that require M2 normalization (`fit: crop`, non-default resolution/fps, mismatched dimensions/fps, VFR, or rotation). Includes strict YAML schema validation, stream selection and bounds checks, file-identity source/output aliasing guard, atomic no-replace publication by default (`--overwrite` for atomic replace) with temp-file cleanup and explicit `-f mp4` muxing, shared A/V source-time anchoring with leading silence where needed, stereo 48 kHz normalization to exact integer sample counts `N × (48,000 / fps)`, silence generation for video-only clips, zero-based segment timestamps before `concat`, and explicit `libx264`+AAC encoding.
   - **Verification**: Automated `pytest` suite using synthetic fixtures with distinct per-source/per-frame visual markers, a non-keyframe cut, reordered clips, a one-frame (or very short) segment join, a timed audio tone/impulse, one silent (video-only) segment, and a destination file created after preflight (verifying its bytes are preserved without `--overwrite`). Separately assert decoded frame count, interior and boundary frame markers, and decoded A/V alignment.

2. **M2 — Mixed inputs, full preflight validation & `--dry-run` (complete v1)**
   - **Delivers**: Normalization for mixed dimensions (`output.fit: pad | crop`), supported integer output rates (`24`, `25`, `30`, `60`), VFR-to-CFR conversion (selecting by source presentation timestamp before CFR grid assignment), and rotation metadata; full selected-video-stream `ffprobe` validation and startup FFmpeg capability check; `--dry-run` (prints quantized segment/total durations and FFmpeg command without encoding).
   - **Verification**: Unit tests for every invalid-script, unsupported-media, path-aliasing, and existing-output error plus `--dry-run` (confirming no output written); integration test on a representative mixed-dimension/VFR/rotated fixture that includes an off-grid cut, distinctive frame markers, and an audio stream with a known nonzero relative start, checking frame count, frame order, and A/V sync.

3. **M3 — Transitions & audio controls *(post-v1, if prioritized)***
   - **Delivers**: `crossfade` (A/V overlap on the common CFR grid; rejected on the first clip, when exceeding available segment material, or when a middle segment's incoming and outgoing overlaps exceed its duration), `fade` (through-black outgoing/incoming fade split around the join with no overlap), per-clip `mute` (overrides `volume`) and `volume`, plus one optional background music track (trim, loop, or silence-pad to final timeline duration, fades at timeline edges). If promoted into v1, lock the exact mix gain/clipping policy (headroom vs. limiter) before building.
   - **Verification**: Automated tests verify transition pixels (crossfade blend and black midpoint on fade), expected duration change on crossfade vs. unchanged duration on fade, and timed source/background tone levels including mute and fades.

4. **M4 — Captions & subtitles *(post-v1, if prioritized)***
   - **Delivers**: First caption release accepts **either** inline segment captions **or** an external `.srt` timed to the final timeline (mutually exclusive). If M4 ships independently of M3, define hard-cut cue timing first and add overlap cue ownership when transitions land; if promoted alongside M3, define which inline cue owns an overlap window before building. Supports soft MP4 subtitles (`mov_text`) or burned-in captions (requires `ffmpeg-full` / `libass`-enabled build with startup `subtitles` filter capability check).
   - **Verification**: Automated tests verify `mov_text` cue text and timestamps for soft subtitles, and compare decoded frames against an uncaptioned control inside and outside the cue window for burn-in.

5. **M5 — Narrative / transcript-driven drafting *(Phase 2, if prioritized)***
   - **Delivers**: Upstream drafting subcommand that converts a written/spoken script edit into `edit.yaml` consumed by M1–M2.
   - **Verification**: Run on a fixture with known spoken phrases, labeled intervals, expected cut ordering, and a declared boundary tolerance; verify generated `edit.yaml` selects the requested intervals in order and renders cleanly.

6. **Optional Optimization — Hardware encoding benchmark *(post-v1)***
   - **Delivers**: Benchmark `h264_videotoolbox` against `libx264` on representative footage with repeated nonadjacent cuts (wall time, memory, output quality). If justified, add an explicit CLI encoder option (and explicit CLI-level retry behavior) with separate tests for selection, failure handling, and output validity.

---

## 6. Open Questions for the Owner

Decisions needed before writing code:

1. **First release workflow — explicit YAML edit list or narrative/spoken script?**
   - *Why it matters*: Approving a YAML edit list lets M1–M2 ship immediately with no AI/transcription stack; if you want narrative/spoken-script editing on day one, please describe that workflow and how source moments should match the script.
   - **Recommendation**: Approve **explicit YAML edit list + local CLI** delivering **cut, reorder, preserve source audio, and export** as v1.

2. **Which post-v1 features (if any) are v1 requirements, plus one representative clip set?**
   - *Why it matters*: Ranking transitions (M3), audio mixing (M3), captions (M4), and narrative drafting (M5) sets the roadmap; one real sample clip set + expected cut order ensures M2 fixtures match your real footage (VFR, rotation, dimensions, audio layout). If your sample footage uses 10-bit SDR ProRes 422, we will explicitly add 10-bit SDR ProRes 422 -> 8-bit conversion and a fixture (HDR remains out of scope unless approved separately).
   - **Recommendation**: Ship M1–M2 (cut/reorder/audio-preserving export) first, then add M3/M4 based on real usage.

3. **FFmpeg dependency, macOS/CPU targets, and distribution**
   - *Why it matters*: Determines packaging, install path, and licensing. Standard `brew install ffmpeg` covers v1 and soft `mov_text` captions on Homebrew-supported macOS versions (Apple Silicon bottles currently start at macOS 15), while burned-in captions require `ffmpeg-full` (or another `libass`-enabled build). Supporting macOS 14 would require a separate documented, tested FFmpeg install path and an acceptance render on macOS 14. Bundling FFmpeg in a standalone app requires reviewing FFmpeg/codec licensing (e.g., GPL for `libx264`) beforehand.
   - **Recommendation**: Developer/local CLI targeting **Apple Silicon macOS 15+** with user-installed Homebrew FFmpeg, verified with an install-and-render smoke test on the oldest supported macOS version.

4. **Language — Python or Swift?**
   - *Why it matters*: Sets repo layout, tooling, and packaging path.
   - **Recommendation**: **Python 3.11+ (`uv`)**; pick **Swift** only if a native macOS `.app` or AVFoundation is a firm requirement.

5. **Default output profile (`resolution`, `fps`, `fit`)**
   - *Why it matters*: Sets defaults when mixing 16:9 screen recordings with 9:16 phone clips.
   - **Recommendation**: `1920x1080` at `30fps` with output-level `fit: pad` (avoids unintended cropping), overridable per script (`fit: crop`).

6. **Captions (if M4 is prioritized) — soft `mov_text` or burned-in?**
   - *Why it matters*: Soft `mov_text` works with standard Homebrew `ffmpeg`; burned-in captions need a `libass`-enabled build (`ffmpeg-full`) and default styling rules.
   - **Recommendation**: Start with **soft `mov_text`** unless burned-in social-style captions are a hard requirement.
