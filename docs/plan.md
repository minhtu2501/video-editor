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

### Core Field Contract

| Field | Required | Type | Default & Limits |
|---|---|---|---|
| `output.path` | Yes | String (path) | Resolved relative to YAML directory; must not alias any source path; refuses to overwrite an existing file unless `--overwrite` is passed. |
| `output.resolution` | No | `"WxH"` string | Default `1920x1080`; positive even integers `W`, `H` (e.g., `1280x720`, `1920x1080`, `1080x1920`). |
| `output.fps` | No | Positive number | Default `30`; finite positive frame rate (e.g., `24`, `25`, `30`, `60`). |
| `output.fit` | No | Enum (`pad` \| `crop`) | Default `pad` (letterbox/pillarbox to preserve full frame). Output-level only in v1. |
| `sources` | Yes | Map (`alias: path`) | Non-empty map; paths resolved relative to the YAML file's directory. |
| `timeline` | Yes | YAML sequence | Non-empty ordered list; sequence order defines output playback order. |
| `timeline[].source` | Yes | String | Must match a key in `sources`. |
| `timeline[].start`, `end` | Yes | Quoted `"HH:MM:SS.mmm"` or decimal seconds | Nonnegative finite values; strictly `end > start`; parsed as exact decimal seconds. |

### Cut, Audio Sync, Input & Safety Rules

- **Strict YAML parsing**: Reject unknown keys and duplicate keys (custom `SafeLoader` check so typos or repeated keys never fail silently).
- **Timeline & quantization**: Treat `[start, end)` as a half-open interval on the source **presentation timeline** with a shared time origin for video and audio. Select source media by presentation timestamp *before* any CFR conversion. Quantize each segment's output frame count as `N = round((end - start) * fps)` (exact decimal arithmetic, half-away-from-zero) for a quantized segment duration of `N / fps`. Reject any span with `N < 1` or no decoded video frame. `--dry-run` prints quantized segment and total durations.
- **Stream validation**: Validate `[start, end)` against the selected video stream's actual timeline bounds (via `ffprobe`), not only container duration.
- **Audio preservation & sync**: Anchor audio and video to the same source time origin and preserve their relative offset using silence where needed. Normalize audio to a fixed output format (stereo, 48 kHz). For each segment, trim/pad audio—or generate silence when a source has no audio stream—to match its exact quantized video duration (`N / fps`), and reset segment A/V timestamps to `0` before joining segments together via `concat`.
- **Supported SDR input profile**: 8-bit SDR video (`H.264`, `HEVC`, `ProRes`) in `.mp4`/`.mov` containers, with optional mono/stereo AAC or PCM audio. Unsupported media (e.g., HDR/10-bit, audio-only or image-only timeline entries, unreadable streams) fails fast with an actionable error.
- **Atomic output publishing**: Render to a temporary file in the target output directory and atomically rename to `output.path` only after FFmpeg exits cleanly.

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
  - **Pros**: Proven support for our tested SDR input profile (`.mp4`/`.mov` with H.264/HEVC/ProRes, screen recordings, VFR, rotation metadata); explicit filtergraph control over A/V trim/pad/concat; inspectable render commands; cross-platform bonus.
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
   - **Delivers**: `vidcut render <script.yaml>`, strict YAML schema, basic source/bounds checks, path-aliasing and existing-output guards (`--overwrite` required to replace an existing file), hard-cut and concat on matching SDR CFR clips (fixed output profile), shared A/V source-time anchoring with relative offset preserved via silence, normalized stereo 48 kHz audio, per-segment audio trim/pad (silence for video-only clips), zero-based segment timestamps before `concat`, explicit `libx264`+AAC encoding, and atomic output write.
   - **Verification**: Automated `pytest` suite using synthetic fixtures with distinct per-source/per-frame visual markers, a non-keyframe cut, reordered clips, a timed audio tone/impulse, and one silent (video-only) segment. Separately assert decoded frame count, interior and boundary frame markers, and decoded A/V alignment.

2. **M2 — Mixed inputs, full preflight validation & `--dry-run` (complete v1)**
   - **Delivers**: Normalization for mixed dimensions (`output.fit: pad | crop`), VFR-to-CFR conversion (selecting by source presentation timestamp first), and rotation metadata; full selected-video-stream `ffprobe` validation and startup FFmpeg capability check; `--dry-run` (prints quantized segment/total durations and FFmpeg command without encoding).
   - **Verification**: Unit tests for every invalid-script, unsupported-media, path-aliasing, and existing-output error plus `--dry-run` (confirming no output written); integration test on a representative mixed-dimension/VFR/rotated fixture checking frame count, frame order, and A/V sync.

3. **M3 — Transitions & audio controls *(post-v1, if prioritized)***
   - **Delivers**: `crossfade` (A/V overlap on the common CFR grid; rejected on the first clip or when exceeding available segment material), `fade` (through-black outgoing/incoming fade split around the join with no overlap), per-clip `mute` (overrides `volume`) and `volume`, plus one optional background music track (trim, loop, or silence-pad to final timeline duration, fades at timeline edges, explicit clipping/headroom policy).
   - **Verification**: Automated tests verify transition pixels (crossfade blend and black midpoint on fade), expected duration change on crossfade vs. unchanged duration on fade, and timed source/background tone levels including mute and fades.

4. **M4 — Captions & subtitles *(post-v1, if prioritized)***
   - **Delivers**: First caption release accepts **either** inline segment captions **or** an external `.srt` timed to the final timeline (mutually exclusive; inline overlap ownership defined before build). Supports soft MP4 subtitles (`mov_text`) or burned-in captions (requires `ffmpeg-full` / `libass`-enabled build with startup `subtitles` filter capability check).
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
   - *Why it matters*: Ranking transitions (M3), audio mixing (M3), captions (M4), and narrative drafting (M5) sets the roadmap; one real sample clip set + expected cut order ensures M2 fixtures match your real footage (VFR, rotation, dimensions, audio layout).
   - **Recommendation**: Ship M1–M2 (cut/reorder/audio-preserving export) first, then add M3/M4 based on real usage.

3. **FFmpeg dependency, macOS/CPU targets, and distribution**
   - *Why it matters*: Determines packaging and licensing. Standard `brew install ffmpeg` covers v1 and soft `mov_text` captions, while burned-in captions require `ffmpeg-full` (or another `libass`-enabled build). Bundling FFmpeg in a standalone app requires reviewing FFmpeg/codec licensing (e.g., GPL for `libx264`) beforehand.
   - **Recommendation**: Developer/local CLI targeting Apple Silicon macOS (macOS 14+) with user-installed Homebrew FFmpeg.

4. **Language — Python or Swift?**
   - *Why it matters*: Sets repo layout, tooling, and packaging path.
   - **Recommendation**: **Python 3.11+ (`uv`)**; pick **Swift** only if a native macOS `.app` or AVFoundation is a firm requirement.

5. **Default output profile (`resolution`, `fps`, `fit`)**
   - *Why it matters*: Sets defaults when mixing 16:9 screen recordings with 9:16 phone clips.
   - **Recommendation**: `1920x1080` at `30fps` with output-level `fit: pad` (avoids unintended cropping), overridable per script (`fit: crop`).

6. **Captions (if M4 is prioritized) — soft `mov_text` or burned-in?**
   - *Why it matters*: Soft `mov_text` works with standard Homebrew `ffmpeg`; burned-in captions need a `libass`-enabled build (`ffmpeg-full`) and default styling rules.
   - **Recommendation**: Start with **soft `mov_text`** unless burned-in social-style captions are a hard requirement.
