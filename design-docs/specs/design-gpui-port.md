# Design Specification: Emaki GPUI Port (`emaki-gpui`)

> **Revision 2 (2026-11-30)**: Narrowed to the **native GPUI version only** and switched the kit to
> **self-implemented gpui elements** (no `gpui-component` dependency). §0 records the scope and §7 lists
> the corrections to Revision 1. Sections that Revision 1 wrote around `emaki-wasm` or the GPUI Kit
> `EditorState` are now marked *deferred* or *superseded*. They are kept only so the history stays readable.

## 0. Current Scope (Revision 2)

- **In scope**: `proofs/` (oracle subcommands, plus any spec deltas that the work needs), `crates/emaki-core`
  (the full engine, including the new `lasso`, `stream` and `protocol` modules), and `crates/emaki-gpui`
  (the composable kit parts and the demo binary).
- **Deferred**: `crates/emaki-wasm`, any browser/HTML Canvas frontend, the wasm half of TASK-009, the
  `wasm32-unknown-unknown` check (V2 wasm half), and the browser dispatch trace in TASK-003 spike (d).
  Nothing in `emaki-core` may *require* wasm32, and nothing may break it on purpose. wasm32 is simply not a gate.
- **Out of scope**: full VT/PTY terminal emulation (`emaki-core::term` and `emaki-gpui::term_view` stay
  untouched unless lints force a change), the PDF viewer and carousel strip companion plans (but
  `LassoOverlay` must stay attachable to them, see §3.6), and the legacy TypeScript (`src/`, `test/`, `examples/`).
- **Gates for this scope**: V1, V3 and V4 (§6). V2 is reduced to "core tests pass inside `mise run verify`".
  V5 (TS boundary) is not re-run because nothing in TS changes.

## 1. Core Mission & Focus

**`emaki` is a flexible Editor & Document View engine and composable UI kit.** It supports both
**editing (`Editor`)** and **read-only viewing (`DocumentView`)** of source code, Markdown and rich text,
and lets a host embed images, videos, an interactive drawing canvas and its own custom elements.

### Core Pillars
1. **Flexible Format View & Editor (`DocumentView` + `Editor`)**:
   - One engine serves both the **read-only Document View** (selection, copy, search, Vim/Hop navigation,
     embedded media/canvas, streaming append) and the **interactive Editor** (editing, IME, undo/redo,
     syntax highlighting, syntax formatting).
   - **Format & element model**:
     - **Source code**: `emaki-core::highlight` (our own incremental highlighter, `Emaki/Highlight.lean`)
       for `PlainText/Json/Rust/Markdown/TypeScript`, plus formatters that preserve semantics
       (`Emaki/Format.lean`). *Revision 1's Tree-sitter / `LanguageRegistry` path is superseded (see §3.2).*
     - **Rich text & Markdown**: inline styles, block layouts, and embedded elements anchored on `U+FFFC` (`Emaki/Rich.lean`).
     - **Embedded media & interactive elements**: Image, Video (playback + seek through a provider, with a poster fallback; see §3.5),
       Drawing Canvas (`Emaki/Canvas.lean`), and host-defined custom elements. PDF embedding belongs to the companion plan.
2. **Lean 4 specifications first (`proofs/Emaki/`)**: invariants are machine-checked (no
   `sorry`/`admit`/`native_decide`/custom `axiom`). A differential oracle (§3.8) checks Rust against the
   executable Lean definitions.
3. **Frontend/backend separation (`emaki-core` + `emaki-gpui`)**: `emaki-core` is zero-dependency `std`
   Rust and owns every piece of document and view state. `emaki-gpui` only does layout, paint and input,
   and adapts them to the core.
4. **Minimal Rust build**: the AGENTS.md mise tiers (L0–L4), `sccache`, nextest, and exact pins in root
   `[workspace.dependencies]`. Removing `gpui-component` (and with it `tree-sitter-*`) shrinks the dependency graph.

### Explicit Non-Goals
- Full VT/PTY terminal emulation (hosts compose their own terminal and may attach `emaki-core::{hop, vim}` as an overlay).
- App-specific networking or business logic (LLM clients, chat transports, file trees, app chrome).

## 2. Formal Specification Matrix

The "Proved in Lean" column lists what is machine-checked. The "Oracle-compared" column lists what
`lean_oracle.rs` checks against the Lean executable (§3.8). Anything outside both columns is **only
unit-tested in Rust**, and the docs must say so plainly.

| Lean module | Proved in Lean | Oracle-compared (V3) | Rust module | Rust-only (tested, not proved) |
| --- | --- | --- | --- | --- |
| `Doc.lean` | `applyEdit_length`, `mapPos_*`, `Selection.clamp_wf`, `readonly_rejects_user_edit`, `Range.mapThrough_wf` | `applyEdit`, `mapPos`, `Selection.clamp`, `Range.mapThrough` | `doc` | UTF-8 byte ↔ char mapping, grapheme boundaries |
| `History.lean` | `trim_le_budget`, `push_le_budget`, `undo_redo_roundtrip`, `live_undo_redo_roundtrip` | push/undo/redo/trim sequences | `history` | — |
| `Heightmap.lean` | `lineTop_strict_mono`, `lineAtHeight_*`, `visibleRange_wf` | `lineTop`, `lineAtHeight`, `visibleRange`, `clampScroll` | `heightmap` | — |
| `Decor.lean` | `mapMark_wf`, `resolve*Color_mark_wins`, `combineOpacity_le` | `mapMark`, `combineOpacity` | `decor` | — |
| `Highlight.lean` | `incremental_tokens_eq_full`, `converge_checkpoint` | — (the proof is abstract over the lexer) | `highlight` | concrete per-language lexers |
| `Diff.lean` | `applyDiff_sound`, `alignHunk_balanced` | `applyDiff`, `alignHunk` | `diff` | Myers diff optimality |
| `Vim.lean` | `escape_returns_normal`, `blur_clears_operator_pending`, `cursorShape_replace_underline`, `clampNormalCol_wf` | `cursorShapeOf`, `clampNormalCol`, escape/blur transitions | `vim` | motions/operators beyond the model |
| `Hop.lean` | `narrowLabels_preserves_prefixFree`, `feedChar_*`, `feedKeys_jump_in_bounds` | `feedKeys` on label sets | `hop` | label assignment ordering |
| `Format.lean` | `trimTrailingWs_*`, `PreservesSemantics` (abstract) | `trimTrailingWs` | `format` | strict JSON parser, fence/literal-aware Markdown/Rust/TS normalisers |
| `Rich.lean` | `clampMetrics_wf`, `mapRichSpan_wf`, `clampBlockLayout_wf`, `RichDocWf` | `clampMetrics`, `clampBlockLayout`, `mapRichSpan` | `rich` | `emaki-doc-v1` JSON round-trip |
| `Canvas.lean` | `BBox.fromCorners_wf`, `Camera.clamp_wf`, `hitTest_mem`, `UniqueIds`, `add/deleteShape_undo_roundtrip` | `fromCorners`, `Camera.clamp`, `screenToWorld`, `hitTest` | `canvas` | live gesture preview |
| `Chat.lean` | `editComposer_preserves_history`, `submitComposer_wf`, `appendStreamById_*`, `navigateHistory_readOnly` | command sequences over `ChatState` | **`stream`** (§3.9) | — |
| `Protocol.lean` | `wire_eq_direct`, `wire_snapshot_eq_direct`, `runDirect_append` (generic over backend/codec) | — (generic theorem; Rust instantiates it) | **`protocol`** (§3.9) | concrete codec `decode ∘ encode = id` (property test) |
| `Lasso.lean` + `PageView.expandToSentence` | `filterHits_degenerate_empty`, `filterHits_subset`, `extractMediaIds_mem`, `expandBlockHit_sound` | `filterHits` (with the Rust overlap predicate's decisions fed in), `extractMediaIds`, `expandBlockHit` | **`lasso`** | polygon/box overlap predicate (even-odd, vertex-in-box, edge intersection) |
| `PageView`, `CarouselStrip` | (unchanged) | — | companion plans | — |
| Terminal modules (`Parser`, `Screen`, `Term`, …) | unchanged | the existing `run/atlas/segments/shade/wire/pad/gen` subcommands are kept byte-for-byte | out of scope | — |

**Lean deltas this scope needs**: none in the theorems. The only Lean change is new oracle subcommands
in `proofs/Main.lean` (§3.8). If porting turns up a disagreement between Lean and the existing Rust,
the fix goes into Rust unless the Lean model is wrong. A Lean change is spec-first: edit, run
`mise run formal:verify`, then port.

## 3. Architectural Decisions

### 3.1 Single State Owner: `emaki-core` for Every Part (supersedes Revision 1's "GPUI Kit Adapter Exception")
- **Every kit part, `CodeEditorPart` included, keeps its authoritative state in `emaki-core`**:
  `EditorEngine` (doc + selection + `History` + `IncrementalHighlighter` + `DecorationStore` +
  `Heightmap`) for text parts, `RichStore` for rich, `CanvasDoc` for canvas, and `StreamState` for stream feeds.
- The GPUI side holds only derived, rebuildable view state: shaped lines, the layout snapshot, scroll
  pixels, the focus handle, and the IME marked range mirror.
- Every mutation (typing, IME commit, paste, Vim/Hop/Format commands, undo/redo) goes through a core API
  that records history. Format and Vim edits therefore preserve undo by construction. This closes TASK-003 spike (a).
- Parts drive the core directly through Rust method calls, with no in-process wire hop. `protocol` (§3.9) is
  the lossless command/frame boundary. Its in-tree consumer is the `StreamComposer`/demo test path, and
  external hosts can use it too. Native parts are not required to go through it.

### 3.2 Syntax Highlighting (supersedes Revision 1's Tree-sitter/`gpui-component::highlighter` plan)
- `CodeEditorPart` and `DocumentViewPart` use `emaki-core::highlight::IncrementalHighlighter`
  (`LanguageId::{PlainText, Json, Rust, Markdown, TypeScript}`).
- **Painting is visible-first and the lexer state is propagated across the whole document**. Painting is
  limited to the viewport, but tokenisation is not limited to visible lines:
  1. Each frame calls `tokens_for_lines(doc, first_visible, last_visible)`. That call resumes from the
     nearest valid checkpoint at or before `first_visible` and advances lexer state through the preceding
     offscreen lines, up to `max_lines_per_frame` lines per frame.
  2. If the advance does not reach `first_visible` within that budget, the call returns *approximate* tokens
     (`approximate == true`). These are painted, but no checkpoints are recorded from them.
  3. While the result is approximate, or `catch_up(doc)` reports remaining work, the part calls `catch_up`
     on later frames (one `cx.notify()`-driven pass per frame) and re-requests the visible tokens. It keeps
     doing this until the result is exact. Final visible tokens must equal full tokenisation.
  4. An edit at line `L` invalidates every checkpoint after `L` (`invalidate_from`). This holds even when
     `L` is above the viewport, so a block-comment opener inserted or removed offscreen recolours
     unchanged visible text after catch-up.
- Proof versus test: `Highlight.lean` proves `incremental_tokens_eq_full` / `converge_checkpoint` over an
  abstract lexer. The concrete lexers and the catch-up loop are **tested only**. TASK-004 adds a
  `verify:fast` test in which an offscreen multiline edit (inserting and then removing `/*` above a
  viewport) and a scroll jump past the last checkpoint both converge to the full-tokenisation result.
- Token colours come from `emaki-core::palette`. No Tree-sitter, `LanguageRegistry`, injections or
  `language_config` in this scope. Auto-closing pairs and indentation rules are limited to what
  `EditorEngine` already offers.
- Rationale: it removes the only reason for `gpui-component` and `tree-sitter-*`, keeps the highlighting
  invariant Lean-backed, and stays within the accepted language set.

### 3.3 Coordinate Unit Contract (unchanged; boundary made explicit)
- **Lean**: Unicode scalar (`Char`) indices.
- **`emaki-core`**: UTF-8 byte offsets on char boundaries.
- **GPUI IME (`EntityInputHandler`)**: UTF-16 code units, converted only in `emaki-gpui::kit::input`.
- **Oracle**: `lean_oracle.rs` converts byte ↔ char indices before it compares. The test generators
  include multi-byte, emoji and `U+FFFC` text so that this conversion is exercised.
- **Lasso geometry**: integer viewport-local logical pixels (`i32`), matching `SurfacePt : Int`. The GPUI adapter rounds `Pixels` to integers.

### 3.4 Syntax Formatter Semantic Contract (unchanged)
- JSON uses a strict parser plus pretty printer. Invalid input (such as `1 2`) is returned unchanged with a diagnostic.
- Rust/TS normalisation is aware of strings, raw strings, template literals and comments.
- Markdown normalisation is fence-aware and keeps 2-space hard breaks.
- Applied through `EditorEngine` as one undoable transaction (`Cmd+Shift+F` / `:format`).

### 3.5 Media & Persistence (narrowed)
- **Images**: gpui `img(...)` with a fallback card for a missing asset.
- **Video (real playback and seek, with a poster fallback)**:
  - **Core model** (`emaki-core::rich`, pure): `MediaPlayback { state: Unloaded|Loading|Ready|Playing|Paused|Ended|Unavailable(reason), position_slot: u64, rate: u32, last_slot: u64, position_ms, duration_ms }`.
    `position_slot` is the authoritative position. `position_ms = floor(position_slot * 1000 / rate)` is
    derived from it for display only, and is never converted back into a slot.
    Its transitions are `play`, `pause`, `seek(ms)` (mapped to a slot and clamped to `0..=last_slot`, see below), `presented(slot)`
    (sets `position_slot`), `stream_ended` (sets `Ended` and keeps the last presented slot), `loaded(duration, rate)`
    (computes `last_slot`) and `failed(reason)`.
    All of these are unit-tested; none has a Lean model.
  - **Playback provider** (`emaki-gpui::kit::media`): the trait
    `VideoFrameSource { fn probe(&self, src) -> Result<VideoInfo{w,h,rate,duration_ms}>; fn open(&self, src, start_slot: u64, out_size) -> Result<Box<dyn FrameStream>> }`
    with `FrameStream::next_frame() -> Option<Result<RgbaFrame{w,h,bytes,slot,pts_ms}>>`. Hosts can supply their own.
    **Contract**: positions are addressed by slot on the provider's constant grid (`rate` slots per second).
    The first frame after `open(src, start_slot, ..)` has `slot == start_slot`, and each later frame
    increments the slot by 1. `pts_ms = floor(slot * 1000 / rate)` is derived for display only.
    Callers convert a millisecond target to a slot exactly once, at `seek(t)`.
  - **Default provider `FfmpegFrameSource`**: uses `std::process::Command` only, so it needs no `unsafe`
    and no FFI crate. `ffprobe` (JSON output, parsed by a small hand-written reader) gives `VideoInfo`.
    The binaries are looked up on `PATH`, and a host can override the path.
    - **Timing policy (constant output rate, because the rawvideo pipe carries no timestamps)**: output
      rate `R = clamp(round(avg_frame_rate from ffprobe), 1, 30)`, or `R = 30` when ffprobe reports none.
      **Resample first, then trim.** There is no input-side `-ss`: an input seek drops the source frame
      that covers a target sitting inside a variable-rate gap. Decoding runs
      `ffmpeg -nostdin -i <src> -map 0:v:0 -an -vf "fps=<R>:round=up,trim=start_frame=<k>,setpts=PTS-STARTPTS,scale=<w>:<h>" -fps_mode cfr -f rawvideo -pix_fmt rgba pipe:1`.
      Only the first video stream (`0:v:0`) is decoded, and every probe value refers to that same stream.
      The `fps` filter first maps the whole source onto the constant grid of slots `n·1000/R` ms. Each
      slot shows the latest source frame whose pts is at or before the slot time, so frames are duplicated
      across gaps and dropped when they come too densely. Only then does `trim` discard the slots before `k`.
      Slot `k` therefore shows exactly what continuous playback shows at that slot.
      **`round=up` is mandatory.** Playback, seek and final-frame recovery all use the same `fps=<R>:round=up`
      filter. With its default `near` rounding, the `fps` filter puts an off-grid source frame in the *nearest*
      slot, so a source frame at 140 ms would be shown in the 100 ms slot, which means pixels from the future.
      Rounding up puts it in the 200 ms slot, and the 0 ms frame keeps covering the 100 ms slot. This was
      verified with FFmpeg 9.0.2 in design review S3-P08-VFR-GRID.
    - **Slot range (an estimate, then corrected)**: `duration_ms` is the duration of the selected video
      stream (`ffprobe -select_streams v:0 -show_entries stream=duration`). The container `format=duration`
      is used only when the stream has no duration, so an audio tail does not count. Then
      `last_slot = max(0, ceil(duration_ms * R / 1000) - 1)`, so a 1 s clip at `R = 10` gives 9. This is
      treated as an **estimate**, flagged `last_slot_exact = false`, until a decode actually observes the
      end of the stream (below). After that it becomes exact.
    - **Seek origin = presented grid slot**: for a target `t`, `k = min(floor(t * R / 1000), last_slot)`
      and `origin_ms = floor(k * 1000 / R)`. That is the start of the slot that contains `t`, which also
      covers targets between slots, and it is the slot whose pixels arrive first. A seek to (or past) the
      duration selects `last_slot`. The core `seek(t)` sets `position_slot = k`, not `t`, so the scrubber
      shows the slot actually presented.
    - **Immediate EOF at the requested slot** (clean exit with status 0 and zero frames, for `k > 0`): the
      estimate overshot by some unknown number of slots. The provider runs **final-frame recovery**, a
      sequential decode of the same command without `trim` (`fps=<R>:round=up` from slot 0). It keeps only the most
      recent complete `w*h*4` frame and its slot index `s`, discarding the rest, until EOF. It then presents
      that frame as slot `s`, sets `last_slot = s` with `last_slot_exact = true`, and enters `Ended` with
      `position_slot = s`. Recovery costs one full decode, and the exact `last_slot` is cached for the
      session so it runs at most once per source. During recovery the state is `Loading` and the
      previous frame or poster stays visible.
    - **Error and empty cases are kept separate**: a non-zero ffmpeg exit (decode failure) or a truncated
      final chunk goes to the existing `Unavailable(reason)` path, which keeps the poster and disables the
      controls. If recovery finds no video frame at all, the result is `Unavailable("no video frames")`
      with the poster.
    - Any normal decode that reaches EOF after presenting slot `s` also sets `last_slot = s` and marks it exact.
    - **End state**: when the stream ends after the frame at slot `s` was presented (whether through
      playback or a seek to the end), the state becomes `Ended` with `position_slot = s`. That frame stays
      on screen. `play` from `Ended` restarts at slot 0.
    - **Derived timestamps**: frames are read as fixed `w*h*4` chunks and counted from `i = 0`. Each frame
      gets `pts_ms = floor((k + i) * 1000 / R)`, so `i = 0` gives `pts_ms == origin_ms`.
      `timing_resolution_ms = ceil(1000 / R)`. The first frame after any seek reports its own slot time and
      shows the source frame visible at that slot. A short read at EOF ends the stream.
    - **Seek** kills the child process and reopens it with the new `k`. **Pause** stops presenting, keeps
      the last frame and kills the child. Each presented frame carries its slot index (`k + i`), and
      `position_slot` is set from that index. **Resume** reopens at `k = position_slot`, the exact slot of
      the frame on screen. It is never reconstructed from milliseconds. (At `R = 3`, slot 1 shows as
      333 ms, and reconstructing from 333 ms would give slot 0.) Resuming re-presents the paused frame as
      `i = 0`, so playback does not rewind or skip.
    - **Cost (accepted trade-off)**: without an input seek, ffmpeg decodes from the start of the file up to
      slot `k`, so seek latency grows with the target position. The fallback states still apply while it
      decodes: the previous frame or the poster stays visible and the state is `Loading`. A faster
      keyframe pre-roll is not designed here, because a correct pre-roll needs the pts of the covering
      source frame, which a variable-rate gap makes unbounded.
  - **Data flow**: RichEditorPart Play, Pause and scrubber controls go to the core `MediaPlayback`
    transition and then to the provider. A gpui background task (`cx.background_spawn`) reads frames and
    hands each one back through `entity.update`. The frame is wrapped as `Arc<gpui::RenderImage>`
    (`RenderImage::new(vec![image::Frame::new(rgba_buffer)])`) and painted with `img(ImageSource::Render(..))`.
    **Presentation clock**: on play, resume or seek the part records a monotonic `Instant` `t0` and the
    stream origin `origin_ms`. A decoded frame is shown when `now - t0 >= pts_ms - origin_ms`. A frame
    that is more than one `timing_resolution_ms` late is dropped unless it is the newest one available.
    `MediaPlayback.position_slot` is set to the shown frame's slot index (never derived from wall-clock
    time), so the scrubber and the displayed image always agree. When the stream ends, the End-state
    rule above applies.
  - **Fallback**: the poster (or a placeholder card) is shown in `Unloaded`/`Loading`/`Unavailable`. A
    missing `ffmpeg`/`ffprobe`, a probe failure or a decode error gives
    `Unavailable(reason)`: the poster stays, a reason label is shown, and the controls are disabled.
    Nothing panics.
  - **Dependency**: `RenderImage::new` takes `image::Frame`, and gpui-pre does not re-export `image`. Add
    `image = { version = "=0.25.10", default-features = false }` to root `[workspace.dependencies]`.
    That is the version already resolved in `Cargo.lock` through gpui-pre, so nothing new is built.
    Audio is out of scope (video frames only). The default provider needs `ffmpeg` at runtime, recorded
    as a non-blocking confirmation in `design-docs/user-qa/gpui-port-qa.md` Q1.
  - **Tests**: argument construction, choice of `R`, the slot and `pts_ms` derivation (`k = min(floor(t*R/1000), last_slot)`, `pts_ms = floor((k+i)*1000/R)`, including between-slot targets),
    `last_slot` computation, **resume from slot 1 at `R = 3` reopens at slot 1** (and never slot 0), the
    choosing the video-stream duration over the container duration, the decision tree for clean-EOF recovery,
    decode errors and no-frame sources (using a fake `FrameStream`), keeping the last frame during recovery,
    the End state and play-from-Ended,
    frame-size arithmetic, ffprobe parsing, presentation-clock decisions (with an injected clock) and state
    transitions are all unit-tested without a display or ffmpeg.
    A provider integration test runs only when `EMAKI_FFMPEG_TESTS=1` is set; without it the test prints
    a diagnostic and passes. Fixtures are generated into a temporary directory with ffmpeg from lavfi, so no media is committed:
    (i) **VFR**: a temp file made from `testsrc=size=2x2:rate=10:duration=1` with `select` keeping source
    frames 0, 1 and 9 (pts 0, 100 and 900 ms), written with `-fps_mode passthrough -c:v ffv1` to `.mkv`.
    It is opened through the provider with `R` forced to 10 (a host override of the rate cap). Assert 10 frames with `pts_ms` 0, 100, …, 900, where frames 2–8
    duplicate the source frame at 100 ms (pixel-equal) and frame 9 differs.
    (ii) **Seek into the VFR gap**: on the same VFR fixture with `R = 10`, `seek(500)` (→ `open(.., start_slot = 5)`).
    Assert the first frame has `pts_ms == 500` and its pixels equal continuous-playback frame 5 from test
    (i), which is the 100 ms source frame and not the 900 ms frame. Subsequent frames have `pts_ms` 600,
    700, 800 and 900, and the frame at 900 equals the 900 ms source frame. A between-slot target of
    `seek(550)` maps to slot 5 (`origin_ms == 500`) with the same pixels. The same assertions are run through
    the paused-seek path (seek while `Paused`, then read one frame) and the playing-seek path.
    (iii) **Nonzero seek, CFR**: `seek(500)` (slot 5) on a temp CFR `testsrc` file (rate 10, 1 s, ffv1). Assert the first frame has
    `pts_ms == 500` and its pixels equal a reference decode from continuous playback (`fps=10:round=up`, no trim) frame 5; the next
    frame has `pts_ms == 600`.
    (iv) **Seek to the end**: on the 1 s VFR fixture (and the CFR fixture) with `R = 10`, `seek(1000)`.
    Assert slot 9 is selected (or reached through final-frame recovery if probing overshoots), one
    frame is presented with `pts_ms == 900` and pixels equal to continuous frame 9, and the state is then
    `Ended` with `position_slot == 9` and that frame still shown.
    (v) **Exact resume**: on a temp CFR fixture at rate 3 (2 s) with `R = 3`, play until slot 1 is
    presented, pause, then resume. Assert the first frame after resume is slot 1 (`pts_ms == 333`, pixels
    equal continuous frame 1) and the next is slot 2.
    (vi) **Audio tail longer than the video**: a temp `.mkv` made from `testsrc=size=16x16:rate=10:duration=1`
    (`-c:v ffv1`) plus `sine=frequency=440:duration=2.2` (`-c:a pcm_s16le`), so the container duration
    is about 2.2 s and the video lasts 1.0 s. With `R = 10`:
    (a) `seek(2200)` presents video slot 9 (pixels equal continuous frame 9), the state is `Ended` with
    `position_slot == 9`, and `last_slot == 9` is exact.
    (b) An injected probe that reports only the container duration (estimate slot 21, which is more than
    two slots past the real end) still reaches slot 9 through final-frame recovery, with the same assertions.
    (c) A second `seek(2200)` uses the cached exact `last_slot` and needs no recovery decode.
    (vii) **Off-grid VFR (rounding)**: a temp ffv1 `.mkv` that keeps source frames 0, 14 and 90 of
    `testsrc=size=16x16:rate=100:duration=1` (pts 0, 140 and 900 ms), with `R = 10`. In continuous playback,
    the pixels of slot 1 (100 ms) equal the 0 ms source frame and the pixels of slot 2 (200 ms) equal the
    140 ms source frame. `seek(100)` (slot 1) presents pixels equal to continuous slot 1, and the next frame
    equals continuous slot 2. The test fails under the default `near` rounding, so it guards against regression.
    Observable playback and seek are evidenced by a manual demo
    run on macOS after `mise run build`, with a local sample passed to the demo (`--video <path>`; no media is committed).
- **Persistence**: `emaki-doc-v1` JSON envelope written and read by a hand-written zero-dependency codec
  in `emaki-core::rich` (split into a `rich/persist.rs` submodule). It carries format metadata, spans,
  block layouts, media refs, custom element payloads, and `CanvasDoc`. Round-trip tests only; there is no Lean model.

### 3.6 Shared Freehand Lasso (unchanged contract; adapter concretised)
- **`emaki-core::lasso`** ports `Lasso.lean`: `HitBox`, `LassoTarget { kind: TextSpan{block_id, from, to} | MediaElement{id} }`,
  `is_valid_polygon` (`< 3` vertices ⇒ no hits), `overlaps(poly, box)` (box corner/centre in the even-odd
  polygon, ∨ polygon vertex in box, ∨ edge crossing), `filter_hits`, `extract_media_ids`, block-grouped
  `expand_block_hit` through a Rust port of `PageView.expandToSentence` (Latin `. ! ? \n`, Japanese `。！？\n`),
  and a `select(poly, targets, block_text) -> SelectionExtracted { text_ranges, expanded_text, media_elements, crop_box }`.
- **`emaki-gpui::kit::LassoSurface` trait** (the only attachment contract):
  `fn lasso_frame(&self, cx) -> Option<LassoFrame>`, where `LassoFrame { revision: u64, targets: Vec<LassoTarget> }`
  holds clipped, surface-local integer px (§3.7.1). It returns `None` while the published geometry is
  invalid, meaning a relayout is pending. The trait also has
  `fn block_text(&self, block_id, revision, cx) -> Option<String>`, which returns `None` unless `revision`
  is the surface's currently valid revision. Geometry and text therefore always come from the same
  document state. `DocumentViewPart`, `CodeEditorPart` and
  `RichEditorPart` implement it from their layout snapshot (§3.7). PDF and carousel views can implement it
  later without changing `LassoOverlay`.
- **`LassoOverlay`** is a generic overlay entity. It owns the stroke (`PathBuilder::stroke`), shows a live
  hit preview, and emits `LassoEvent::SelectionExtracted`. The kit persists nothing.

### 3.7 Self-Implemented GPUI Architecture (new)
Every part is built directly on `gpui-pre 0.3.14` primitives (`Element`, `Render`, `EntityInputHandler`,
`Window::text_system`, `PathBuilder`, `img`, `uniform_list`-style virtualised painting through `Heightmap`).

| Part (public, `emaki_gpui::kit::*`) | Core state | GPUI responsibilities | Primary references (approach only, no bulk copying) |
| --- | --- | --- | --- |
| `TextElement` (internal, shared) | `EditorEngine` / read-only `Document` | Shapes visible lines (`TextSystem::shape_line` with highlight runs), paints selection, cursor and decorations, and records the `LayoutSnapshot` (§3.7.1) during prepaint for hit-testing, lasso and IME bounds | `gpui-pre/examples/input.rs`, `text_layout.rs`, `text_wrapper.rs`; Zed `crates/editor/src/element.rs` (layout/paint split); `gpui-base/src/input/editor/display_map` (wrap mapping) |
| `kit::input` (internal) | — | `EntityInputHandler` impl: UTF-16 ↔ UTF-8, marked (IME) text, `bounds_for_range` from the `LayoutSnapshot`, key → core command mapping | `gpui-pre/examples/input.rs`; Zed `crates/editor` `EntityInputHandler` |
| `CodeEditorPart` | `EditorEngine` + `VimController` + `HopSession` | `TextElement` + gutter + Vim cursor shape + Hop label overlay + format command; live Vim toggle (§3.7.3); emits `CodeEditorEvent::{Changed, Submitted, FormatDiagnostic, VimStateChanged}` | Zed editor gutter/cursor approach; `gpui-base/src/input/editor/mod.rs` |
| `DocumentViewPart` | read-only `EditorEngine` (`readonly_rejects_user_edit`) or `RichStore`, and for streams `StreamState` | selection, copy, search highlight, Vim/Hop navigation, append without losing scroll anchor, image/video/canvas/custom blocks | same as above |
| `RichEditorPart` | `RichStore` | block layout of spans and `U+FFFC` elements, inline toolbar (own `kit::widgets::button`), cross-block selection/delete + undo, Image/Video/Canvas/Custom insertion | `gpui-component/src/text` (rich text layout approach) |
| `DrawCanvasPart` | `CanvasDoc` | tools (Pen/Rect/Ellipse/Line/Arrow/Select), dot grid, pan/zoom, live preview, 1-gesture-1-undo (migrated from the current `draw_canvas.rs`) | `gpui-pre/examples/painting.rs` |
| `LassoOverlay` | `lasso` | §3.6 | `gpui-pre/examples/painting.rs` |
| `StreamComposer` | `StreamState` | composes `DocumentViewPart` (history, ID-addressed streaming append) and a `CodeEditorPart`/`RichEditorPart` composer; emits `StreamComposerEvent::Submitted { id, text }`, where `id` is the new user entry ID returned by `submit_composer` (empty text is a no-op and emits nothing); to stream a response, the host calls `start_stream()` and uses the stream ID it returns, which is distinct from the user entry ID, for `append_stream(id, chunk)` / `finish_stream(id)`; no networking (plan 14) | — |
| `kit::widgets` (internal) | — | small button, toolbar row and scrollbar built on `div()`, which replace `gpui_component::{Button, Root}` | `gpui-component/src/button` (styling idea only) |
| `CustomElementRenderer` (public trait) | element payload in `RichStore` | host registers a `kind → fn(&payload, window, cx) -> AnyElement` | — |

#### 3.7.2 Rich Canvas Delivery and Rich Layout Rules (continuation run 3)
These rules are GPUI rendering only. `Rich.lean` already models `fontSize` (clamped to 1..400) and
`BlockAlign.justify` as data, and none of the rules below changes that data or its invariants. So no Lean
update is needed: they are tested, not proved.
- **Canvas delivery (`DocumentViewPart`, plan 12 Amendment A1)**: `DocumentSource::Rich { text, store, canvases: Vec<CanvasDoc> }`
  carries canvases the same way `DocEnvelope.canvases` does, and `impl From<DocEnvelope> for DocumentSource` builds it.
  A `MediaKind::Canvas { canvas_id, title }` element resolves to the `CanvasDoc` with that id. If no canvas has
  the id, it falls back to `CanvasDoc::new(canvas_id, title)`, the same fallback `RichEditorPart` uses in
  `kit/rich_editor/blocks.rs`. The canvas renders through `DrawCanvasPart::new(doc, false, cx)`, which is read-only and rejects
  `CanvasAction::Edit`. Tests: a resolved id shows the supplied document, and a missing id shows an empty fallback with the given title.
- **Embedded blocks at anchors (`RichEditorPart`)**: Image/Video/Canvas/Custom elements are block-level.
  - *Valid anchors*: for a paragraph `[start, end)`, an element's anchor `a` counts as valid only when the
    checked lookup below succeeds:
    `start <= a`; `a.checked_add(3)` gives `Some(e)` with `e <= end`; and `text.get(a..e) == Some("\u{FFFC}")`.
    `str::get` checks the UTF-8 boundary at both ends. Any failure counts as invalid: arithmetic overflow, an
    out-of-paragraph range, a non-boundary start or end (`get` returns `None`), or a range that is not the marker.
    Plain `text[..]` slicing with an unchecked offset is forbidden, so no anchor value can panic. The check is needed because the `emaki-doc-v1` reader
    (`rich/persist.rs`) keeps numeric offsets without validating them and stores elements in input order. If two elements
    claim the same marker, only the first in store order takes it. The rest count as invalid.
  - *Segmentation*: sort the valid anchors by ascending byte offset, whatever their store order. Walk the
    paragraph once, emitting alternately each text segment between markers and one full-width block row per marker.
    Each marker is consumed once, and each text byte is emitted exactly once. A text segment that is empty (an
    adjacent anchor, or an anchor at the paragraph start or end) produces no row. Rows are stacked so that `y`
    strictly increases in byte order.
  - *Invalid anchors* play no part in block placement. Their bytes stay ordinary text: a stray `U+FFFC` is shaped
    as text, and the document data is not modified.
  - *Geometry*: a valid marker's glyph is not painted. Its 3-byte range maps to the block rect for hit-testing,
    caret, selection, IME and `LayoutSnapshot`/lasso media geometry.
  - *Marker caret* (continuation run 4; core stores one caret head byte `h`, `emaki-core/src/doc.rs`):
    - **One owner per byte.** Resolve `h` in this order, and paint exactly one caret:
      1. If a valid marker *starts* at `h`, that marker's start edge owns it.
      2. Otherwise, if a valid marker *ends* at `h` (`h = a + 3`), that marker's end edge owns it.
      3. Otherwise, the text row that contains `h` owns it (the existing `caret_in_row` path).
      A marker edge always wins over a neighbouring text segment's endpoint. Text-row caret painting skips any `h`
      owned by rule 1 or 2. So in `A\u{FFFC}\u{FFFC}B`, byte 4 is painted only on the second block's start edge.
      No caret position is ever produced inside `(a, a + 3)`.
    - **Visible stroke inside the block.** Let `w` be the caret stroke width for the current cursor shape. Both
      edges take the full block height. A start edge paints `[rect.x, rect.x + w)`, and an end edge paints
      `[rect.x + rect.w − w, rect.x + rect.w)`. So the end caret stays inside a full-width block and is not cut
      off at the viewport's right edge. The existing viewport clipping is unchanged.
    - **Pointer.** A point inside a block rect maps to that marker's start byte `a`. This is the existing `view.rs`
      media hit-test.
    - **IME coordinates.** Geometry is stored internally in UTF-8. A marker's geometry range is the bytes
      `a..a+3`. The IME handler (`EntityInputHandler::bounds_for_range`) receives **UTF-16** offsets. It converts
      them through the unchanged `kit::input::bounds_for_utf16_range` → `utf16_range_to_bytes`. The marker's IME
      range is therefore `u..u+1`, where `u` is the UTF-16 length of `text[..a]`. That range maps to bytes `a..a+3`
      and resolves to the block rect, clipped as usual. UTF-8 offsets are never passed to the UTF-16 API.
    - *Tests (display-free)*:
      - (f) Isolated marker: `A\u{FFFC}B` with a valid anchor at 1. The caret at 1 is at `x = rect.x`, and the
        caret at 4 is at `x = rect.x + rect.w − w`. Both have block height and lie inside the rect, including for a
        full-width block. A point inside the rect maps to 1.
      - (g) Adjacent markers: `A\u{FFFC}\u{FFFC}B` with valid anchors at 1 and 4. `h = 4` gives exactly one caret,
        on block 2's start edge. Neither block 1's end edge nor a text row paints at 4. `h = 1` gives one caret, on
        block 1's start edge, and the `A` row's end does not paint. A click inside block 2 gives 4, and a click
        inside block 1 gives 1.
      - (h) Multibyte prefix: `😀😀\u{FFFC}B` with a valid anchor at 8. UTF-16 `4..5` resolves to bytes `8..11` and
        returns the block rect.
  - *Tests (display-free)*: (a) `A\u{FFFC}B\u{FFFC}C` with the two elements stored in reverse anchor order gives the
    rows A, block1, B, block2, C, each once, with strictly increasing `y`. (b) Adjacent anchors `\u{FFFC}\u{FFFC}` give
    two block rows with no empty text row between them. (c) Text `A😀Z` with an anchor at byte 2 (invalid start),
    and an anchor pointing at a non-marker byte, both lay out all the text with no block row and no panic.
    (d) Text `A😀Z` (UTF-8 boundaries 0, 1, 5, 6) with an anchor at byte 1: the start is a boundary, but end 4 is
    not, so the anchor is invalid; all text stays visible, with no block and no panic. (e) An anchor of `usize::MAX`
    fails `checked_add` and is invalid; all text stays visible, with no block and no panic.
- **Justified alignment**:
  - In a `Justify` block, each visual row widens to the wrap width, except the last row of a segment. A segment
    ends at a paragraph end, a hard break or an embedded block. The slack `wrap_width - row_width` is split evenly
    across the row's inter-word whitespace gaps, and any integer-px remainder goes to the leftmost gaps. A row
    with no gap, and the last row of a segment, paint left-aligned.
  - *One coordinate mapping*: the justified x positions come from a single per-row byte↔x mapping, computed
    once per layout. Every geometry consumer of `RichEditorPart` reads that mapping: glyph paint, selection rects,
    caret, pointer-to-byte hit-testing (`rich_editor/view.rs`), IME `bounds_for_range`/UTF-16 ranges, and
    `LayoutSnapshot` run rects for lasso. No consumer goes back to the natural shaped x. This changes only the
    rich editor's own code. The shared Plan 07 `layout`/`input` APIs and lasso freshness/clipping are unchanged.
  - *Tests (display-free)*: a non-final row has natural width 50 px, one gap and a 70 px wrap width. The
    second word's paint x, selection rect, IME bounds and lasso run rect all shift by 20 px, and a point inside the
    painted word maps back to that word's bytes. The final row and gapless rows keep their natural positions.
- **Persisted font sizes in shaping**:
  - Core clamps sizes in `RichStore::add_span`, but the `emaki-doc-v1` reader assigns spans directly, so a loaded
    store can hold any finite size. The rich shaping path therefore resolves an effective size: an explicit
    `font_size` is clamped to `1..=400` (`sz.clamp(1.0, 400.0)`, matching core and `Rich.lean` `clampFontSize`), and
    `None` falls back to the part's base size.
  - This resolution applies to live and loaded spans alike. It is applied only at shaping, so the stored values are
    never rewritten and a save writes back what was loaded.
  - The effective size sets the run font size. A row's height is the largest line height among its runs.
  - *Mixed-size shaping* (continuation run 4): `TextSystem::shape_line` takes one font size per call, so the
    production path (`kit/rich_editor/sized_shape.rs`, registered in `rich_editor.rs`) splits each text segment at
    effective-size boundaries and shapes each fragment at its own size. Wrapping and the row's natural x stops are the
    fragments' advances laid end to end. The per-row `RowXMap` (`row_map.rs`) is built over those concatenated
    stops, so justification, paint, selection, caret, IME and lasso read the same x for mixed-size rows.
  - *Per-range isolation before shaping*: each persisted size range is checked on its own, **in source (document)
    byte coordinates, before any conversion**. The order is:
    1. Clip the range to the source segment `[seg_start, seg_end)`. The segment bounds are char boundaries.
    2. The range is unusable if it is reversed, if it is empty after clipping, or if `source.get(start..end)` is
       `None`, meaning either endpoint is off a UTF-8 boundary.
    3. Only a usable range is converted to expanded-tab (display) coordinates. The conversion is an **exact**
       lookup: each source endpoint must appear as a source offset in the `ExpandedTabs` boundary table. If it
       does not, the range is unusable.
    The flooring `ExpandedTabs::display` (`rich_text_element.rs`) must not be used to convert or validate a size
    range. A rounded display offset never validates a source endpoint. For example, source `2..4` in `A猫B` would
    floor to display `1..4`.
    An unusable range is left out of the shaping size list for that layout pass, and **only** that range. Every other override keeps
    its effective size. Bytes the dropped range covered take the next valid override in store order, or the base
    size. Style runs, alignment and the shared `RowXMap` are not affected, and the stored span is unchanged. A
    later save writes it back as it was loaded. So size checking never makes the whole segment fail.
  - *Defensive recovery* (not a size-range path): if shaping still fails after the size list has been filtered,
    which can only happen when style-run coverage is inconsistent (`clipped_runs` returns `None`), that segment is
    shaped through the existing single-size path at the base size, with its style runs. Its row still builds its
    `RowXMap` from the resulting stops, so justification and every geometry consumer keep the shared mapping. This
    is never a fallback to left alignment.
  - *Tests (display-free)*:
    - A loaded span with `fontSize` 0 resolves to 1, and one with 800 resolves to 400. A fractional 14.5 is kept.
    - A larger effective size makes the run larger and the row taller.
    - A live span and the same span persisted and reloaded resolve to the same sizes.
    - Mixed valid and invalid: `A猫B` (UTF-8 boundaries 0, 1, 4, 5) at base 16, with persisted overrides `24 @ 0..1`
      and `800 @ 2..4`. Byte 2 is inside `猫`, so that range is unusable. `A` shapes at 24 and `猫B` at 16, and the
      row height is at least the 24 px line height. Both stored spans are unchanged (`0..1 / 24` and `2..4 / 800`).
      The test exercises the production conversion path. It goes from the store spans through the same function that
      prepaint uses to build the `SizeRange` list, including the source-to-display conversion. It does not call
      `size_fragments` with hand-built display ranges. The `猫` run must not resolve to 400.
- **Placement**: Plan 13's helpers live only in its granted paths, `crates/emaki-gpui/src/kit/rich_editor.rs` and
  `crates/emaki-gpui/src/kit/rich_editor/`. They are pure functions over measured widths, so they can be tested
  without a display. They *read* the shared Plan 07 geometry types (`kit/layout.rs`, `LayoutSnapshot`) but do not
  edit them. `emaki-core` is unchanged. Each file stays under 1000 lines (§3.11).

#### 3.7.1 `LayoutSnapshot` Contract (lasso, hit-testing, IME geometry)
- **Ownership and revision**: `TextElement` rebuilds the snapshot in every prepaint and stores it on the
  part entity. `LayoutSnapshot { revision: u64, doc_version: u64, scroll_y: i32, viewport: IRect, text_origin_x: i32, rows: Vec<VisualRow> }`.
  `revision` increases whenever any input to the painted geometry changes: doc version, scroll offset,
  viewport size, wrap width, font metrics, the fold set, or the IME marked range.
- **Visual rows, not logical lines**: `VisualRow { line, wrap_index, byte_range, rect: IRect, runs: Vec<GeomRun> }`.
  A logical line that wraps into N rows produces N `VisualRow`s, each holding the UTF-8 `byte_range` of
  its own row segment (on char boundaries). Lines hidden by a fold or a collapsed block produce no rows.
- **Runs**: `GeomRun { byte_range, rect: IRect }`. Each run is one word, or one maximal whitespace-free
  run, bounded by Unicode whitespace and by highlight-run boundaries. Its x-extent comes from the shaped
  glyph positions (`ShapedLine::x_for_index`). Each tab is measured as its expanded width, and its bytes
  belong to no word run.
- **Coordinates and clipping**: all rects are integer px, local to the surface and the viewport. The
  gutter width is already subtracted through `text_origin_x`, so gutter pixels never belong to a run.
  `scroll_y` is already applied. Rows and runs are **clipped to the text viewport rect**: a run that is
  fully outside is dropped; a run that is partly outside keeps its full `byte_range` but its `rect` is
  intersected with the viewport. Hidden text is therefore never selectable by its geometry.
- **IME**: while a marked (composing) range exists, the rows are laid out over the displayed text,
  composition included. Runs that overlap the marked range are flagged `composing` and excluded from
  `lasso_frame` targets. Any IME change invalidates the snapshot as described below.
- **Freshness and invalidation between prepaints**:
  - The snapshot records `LayoutInputs { doc_version, scroll_y, viewport, wrap_width, fold_version, font_key, ime_marked_range }`.
    These are the values it was built from.
  - Every part mutation that changes a layout input clears `snapshot_valid` **synchronously, inside the
    same input handler**, before it returns, and then calls `cx.notify()`. Such mutations are an edit, IME
    update or commit, scroll, resize, fold toggle or font change.
  - The next prepaint rebuilds the snapshot, sets `snapshot_valid = true` and assigns a new `revision`.
  - `lasso_frame` returns `None` unless `snapshot_valid` holds **and** the snapshot's `LayoutInputs`
    equal the part's live inputs. The second check is a backstop against any missed invalidation site.
  - `block_text(block_id, revision)` reads the live document only when `revision` is the current valid
    revision, which implies `doc_version` matches. Otherwise it returns `None`.
- **Overlay extraction protocol** (unchanged for host surfaces; PDF and carousel views implement the same
  validity rule with their own revision and inputs):
  1. At stroke start, the overlay records `start_revision` from `lasso_frame` (or `None`). The stroke
     polygon is kept in surface-local px.
  2. On mouse-up, the overlay calls `lasso_frame`.
     - If it is `None`, the overlay enters `PendingExtraction`. It keeps the polygon and emits nothing.
       **The deadline is counted in overlay UI frames, not in surface publications.** When it enters
       pending, the overlay requests its own next frames (`window.on_next_frame` /
       `request_animation_frame`). On frame 1 and frame 2 after release it retries step 2 (`lasso_frame`,
       then the revision-gated `block_text` of step 3). A surface notification (`cx.observe`) may trigger an
       extra retry early, but it never advances or resets the frame counter. The overlay emits
       `LassoEvent::Cancelled(StaleLayout)` exactly once if frame 2's retry still has no valid frame (or a
       `block_text` read misses), or if a new stroke starts. After it emits, cancels or the stroke is
       replaced, retries stop and the frame request and observation are dropped, so a later publication
       cannot emit for that stroke.
     - If a frame is available, the overlay hit-tests the polygon against **that frame's** targets. This
       holds whether or not the revision equals `start_revision`, so stale targets are never used.
  3. For each touched block it calls `block_text(block_id, frame.revision)`. Any `None` (the layout
     changed in the meantime) restarts step 2 under the same pending and cancel rule.
  4. Only when all reads succeed for one revision does it run `select(..)` and emit `SelectionExtracted`.
- **Projection**: `snapshot_to_targets(&LayoutSnapshot, block_of(line)) -> Vec<LassoTarget>` is a pure
  function. Each non-composing `GeomRun` becomes `TextSpan { block_id, from, to }` with block-relative
  byte offsets plus its clipped `HitBox`. Embedded element rects become `MediaElement { id }`.
- **Spike (b) assertions** (unit tests under `mise run verify`, no display, with hand-built snapshots
  that use fixed advance widths): (1) a long multi-byte line (CJK + emoji) containing a tab and drawn
  with a gutter wraps into 2 rows; a lasso around a word on row 2 returns exactly that word's UTF-8 range;
  (2) with row 1 scrolled partly above the viewport, a lasso over the clipped area returns only runs that
  are visible; (3) a lasso over the gutter returns nothing; (4) when a replacement snapshot has already
  been published by stroke end, the hit test runs against the new frame and stale targets are not
  emitted; (5) composing runs are excluded; (6) **edit, then mouse-up before the next prepaint**: insert
  multi-byte text before the target, then release. `lasso_frame` is `None`, nothing is emitted, and the
  overlay is `PendingExtraction`. After the rebuilt snapshot is published, extraction yields byte offsets
  that match the edited text. If no valid frame arrives within 2 overlay UI frames, the result is
  `Cancelled(StaleLayout)`. This holds even when the surface publishes nothing and sends no notification,
  and a later valid publication does not emit for the cancelled stroke. (7) `block_text` called with an old revision returns `None`, and same-revision
  extraction succeeds. (8) A snapshot whose `LayoutInputs` differ from the live inputs is rejected even
  if `snapshot_valid` was not cleared (backstop). These freshness rules are tested on a pure
  `SurfaceState` model (snapshot, live inputs, validity) and the overlay state machine, with no display.

**Public API shape**: each part is an `Entity<XPart>` built with `XPart::new(config, window, cx)`. It
implements `Render + Focusable + EventEmitter<XEvent>` and exposes its core state through `read_state`/`update_state` closures.
`lib.rs` re-exports `kit::*` so external crates can compose the parts. The demo binary (`main.rs` + `app.rs`)
uses *only* these public exports and puts two independent `CodeEditorPart` instances in one window
(TASK-003 spike (d), native half).

**Display tests**: GPUI part tests must not need a display. Logic that can be tested (UTF-16 mapping,
key → command mapping, `LayoutSnapshot` → `LassoTarget` projection, hit-testing) lives in pure functions
and is unit-tested. Interactive behaviour is checked through the demo (`mise run build`, then a manual run).

#### 3.7.3 `CodeEditorPart` Live Vim Editing and the Vim Status Bar (2026-12-11, revision 3)
Revision 2 addresses design review findings VIM-DESIGN-01 (input acceptance before dispatch), VIM-DESIGN-02
(core count display) and VIM-DESIGN-03 (adapter-level tests). Revision 3 narrows C1 to the display only:
command execution and cancellation keep their baseline behaviour (VIM-DESIGN-02 re-review).

**Scope and owners.**
- The GPUI adapter changes are in `crates/emaki-gpui`.
- One minimal, display-only `emaki-core` correction is in scope: `VimController` keeps the typed count digits
  in `pending` while a prefix is pending, and leaves command execution unchanged (rule C1 below). It is a separate plan unit, owned by `emaki-core`, and it lands before the status-bar work
  that displays it. The baseline plan `gpui-port-11-code-editor-part` gives no authority for core behaviour
  edits, so the forthcoming plan states this explicitly.
- `proofs/Emaki/Vim.lean` models `pending` and `count` as fields, but it models only the Escape, blur,
  document-boundary and tap transitions. It has no transition for count digits or prefixes. C1 changes only
  that unmodelled transition, so no Lean change is needed. `escape_returns_normal`, which says Escape clears
  `pending` and `count`, still holds and still covers how C1 cancels. If the plan finds that C1 touches a
  modelled transition after all, Lean-first applies: update the spec, run `mise run formal:verify`, then port.
- Everything else in this section is tested, not proved.

**Baseline defects (HEAD 7b0555b plus the uncommitted `key_down_command` work).**
1. `CodeEditorPart::key_down` passes `self.config.vim`, the construction-time value. If a host enables Vim
   through `update_engine(|e| e.set_vim_enabled(true), cx)`, the engine is in Normal mode but keys are mapped
   as non-Vim, so every key is lost.
2. `key_down_command` maps `EditCommand::Escape` to `None`, so Insert and Replace mode never return to Normal.
3. `CodeEditorPart` inherits the default `EntityInputHandler::accepts_text_input`, which returns `true`. In
   `gpui-pre 0.3.14`, `ElementInputHandler` uses that value as the platform's "prefer the IME for printable
   keys" signal (`src/input.rs`). `gpui-pre-macos 0.3.14` (`src/window.rs` key-down path) then offers a
   printable key to the active input method *before* `key_down` runs, and can consume it there. So with a
   macOS IME selected, a Normal-mode `i` may never reach `key_down`. `stop_propagation` cannot help, because it
   runs only after dispatch.
4. There is no Vim state event and no part-level snapshot.
5. `VimController::handle_key` clears `pending` and `count` before the `g` and `d`/`c`/`y` arms run. Typing
   `2` then `g` gives the snapshot `pending` values `"2"` then `"g"`, so the bar cannot show `2g`. Prefixed
   commands also ignore the count, but that execution behaviour is baseline and stays out of scope (C1).

**C1: display-only pending retention (`crates/emaki-core/src/vim.rs`, emaki-core owner; revision 3).**
- **What changes.** When a key *starts* a prefix, the typed count digits stay in the `pending` string, and
  the prefix key is appended after them. The prefix keys are `g`, `d`, `c` and `y` in Normal mode, and `g` in
  Visual. So `pending` reads `2g` or `2d` instead of `g` or `d`.
- **What does not change.** The numeric execution field `count` is reset to `None` at prefix entry, exactly
  as today. Every branch that reads `count` therefore sees the same value as the baseline:
  - the `g` completion
  - the operator-pending branch, `apply_line_operator` and `motion_target`
  - the digit branch's `0` guard (`count.is_some()`)

  Command execution, edit ranges and cancellation are unchanged. Every other key clears `pending` as today.
- **Clearing.** Completing a prefix clears `pending`; this is already done by the `g` branch and the
  operator-pending branch. A non-matching second key also clears it, as today. Escape and blur clear it
  through `handle_escape`/`blur`, as today. The existing prefix detection still works with a digit-led
  string: `pending.ends_with('g')` matches, and `pending.chars().last()` is still the operator.
- **Out of scope.** No command is added. The `VimSnapshot` shape is unchanged. Counts are not applied to
  prefixed commands: `2gg` and `2dd` keep their baseline results. A count typed after the operator (`d2d`)
  keeps its current behaviour. Changing any of these needs an explicit scope amendment.
- **Core regression** (in the `vim.rs` test module; it moves to a `vim/` child module if `vim.rs` would reach
  1000 lines) uses live `VimController`/`EditorEngine` snapshots on `"one\ntwo\nthree"` with the caret on
  line 1:
  - **`2g` display.** `2` gives pending `"2"`. `g` gives `"2g"` (this fails on the current code, which gives
    `"g"`). A second `g` gives `""`, and the caret is at the start of line 1, the baseline `gg` target.
  - **`2d` display and baseline edit.** `2`, `d` gives pending `"2d"` in `OperatorPending` (this also fails
    today). `d` gives `""` in Normal, and the text is exactly `"two\nthree"`, the baseline single-line
    delete.
  - **`2d0i` cancellation.** `2`, `d`, `0` gives Normal with pending `""` and unchanged text: `0` cancels the
    operator, as today. `i` then gives Insert with pending `""`.
  - **Escape.** `2`, `g`, Escape gives Normal with pending `""`.
  - **Bare prefixes.** A bare `d` gives `"d"`, and a bare `gg` and `dd` behave as before.
  - A bare `d` gives `"d"`; a bare `gg` and `dd` behave as before.

  This regression fails on the current code.

**Adapter rules (`CodeEditorPart`).**
- **Single source of truth.** Key routing reads `engine.vim_enabled()` and `engine.allows_text_input()`.
  `CodeEditorConfig::vim` is only the value given to `EditorEngine::new`. `set_vim_enabled` keeps it in sync,
  but no routing reads it.
- **Input acceptance before dispatch (VIM-DESIGN-01).** `impl EntityInputHandler for CodeEditorPart`
  overrides the existing `accepts_text_input` hook to return `text_input_accepted(&engine)`, which is
  `engine.allows_text_input()`. The signature follows `gpui-pre 0.3.14`.
  - In Normal, Visual, operator-pending, prompt or read-only state it returns `false`. The platform then does
    not give the IME first refusal for printable keys: they reach `key_down` and are routed as `VimKey`.
  - In Insert and Replace it returns `true`. The IME keeps priority, so composition and commit work exactly as
    today.
  - The *same* predicate gates `replace_text_in_range` and `replace_and_mark_text_in_range`. Both existing
    gates stay, so the document cannot change outside Insert or Replace, whatever the platform delivers.
- **Two separate mechanisms.**
  1. *Before dispatch*, `accepts_text_input` decides whether the platform offers a printable key to the IME
     first.
  2. *After dispatch*, `cx.stop_propagation()` on every command handled in `key_down`, Vim keys included,
     suppresses the platform's text-insertion fallback for that keystroke. So the `i` that switches to Insert
     is not also inserted.
- **Vim Escape.** When Vim is enabled, `escape` and `Ctrl-[` map to `VimKey { key: "escape", ctrl: false }`
  in every mode, Insert and Replace included. With Vim off, Escape still maps to `None`. `input.rs` (979
  lines) and `map_keystroke` are not edited.
- **IME composition guard.** While `engine.composition()` is `Some`, Vim Escape is not routed: dispatch
  returns `Ignored` without `stop_propagation`. Marked text is only possible in Insert or Replace, where the
  IME has priority anyway. So the first Escape cancels the composition in the IME, and the next Escape, with
  no marked text, returns to Normal.
- **`CodeEditorEvent::VimStateChanged`** is a unit variant. It fires exactly when
  `(engine.vim_enabled(), engine.vim_snapshot())` differs before and after one of these:
  - a routed Vim key, Escape and `:format` included
  - `set_vim_enabled`
  - `update_engine`

  It fires after any `Changed` from the same action. It never fires for no-op state, such as a repeated
  enable or plain Insert typing. Non-Vim edit commands do not touch the Vim controller, so they need no
  comparison.
- **`pub fn set_vim_enabled(&mut self, enabled: bool, cx)`** sets `config.vim`, calls
  `engine.set_vim_enabled`, invalidates the surface, emits `VimStateChanged` under the rule above, and calls
  `cx.notify()`. It emits no `Changed`: the text is unchanged, even though the engine bumps its revision.
  `update_engine` keeps its existing `Changed`-on-revision behaviour.
- **`pub fn vim_snapshot(&self) -> Option<emaki_core::VimSnapshot>`** delegates to
  `EditorEngine::vim_snapshot`, so it is `Some` exactly when Vim is enabled.

**Shared event-producing path (VIM-DESIGN-03).** The production logic lives in a new child module,
`crates/emaki-gpui/src/kit/code_editor/dispatch.rs`. Its functions take the part's state: `&mut EditorEngine`,
`&mut SurfaceState`, the part's `CodeEditorConfig`, and an `emit: impl FnMut(CodeEditorEvent)` sink, the same
pattern as the existing `format_engine`. The GPUI methods are thin wrappers. They pass `|e| cx.emit(e)` and add
only `cx.notify()`, `cx.stop_propagation()` and the window text-input notifications.
- `dispatch_key(config, engine, surface, key, mods, emit) -> KeyDispatch { Ignored, Handled, Apply(EditCommand) }`:
  - `Handled` covers routed Vim keys. The function emits `Changed`/`VimStateChanged` itself and runs
    `format_engine` for `:format`.
  - `Apply` returns `Format` and the other edit commands to `key_down`. They need the GPUI clipboard, and
    `key_down` applies them exactly as today.
  - `Ignored` covers deferred printable keys and the composition-guarded Escape.
  - It receives `config` so that tests run with the same stored state as production. It must not read
    `config.vim`.
- `apply_engine_update(engine, surface, f, emit)` is the body of `update_engine`.
- `apply_vim_toggle(config, engine, surface, enabled, emit)` is the body of `set_vim_enabled`.
- `accept_text(engine, surface, range, text, emit) -> bool` and `accept_marked_text(...) -> bool` are the
  bodies of the two replace callbacks. They hold the `text_input_accepted` gate and emit `Changed`.
- `text_input_accepted(engine) -> bool` is the one predicate used by `accepts_text_input` and both gates.

**Status bar (`kit/vim_status.rs`, exported from `kit/mod.rs` and therefore from the `emaki_gpui` root).**
- The status bar is composed by the host (user-qa Q2 default, accepted). `CodeEditorConfig` gets no new flag,
  and the part's `render` is unchanged. A host puts `vim_status_bar(&snap, theme)` below the editor in a flex
  column, re-renders on `VimStateChanged`, and hides the bar when `vim_snapshot()` is `None`.
- `pub struct VimStatusTheme { background, border, text, badge_bg, badge_text, message_text, pending_text }`
  holds `Hsla` values. It derives `Debug, Clone, Copy` and implements `Default`, a neutral dark palette.
- `pub fn vim_status_line(&VimSnapshot) -> VimStatusLine { left, message: Option<String>, pending: Option<String> }`
  is pure:
  - `left` is the `PromptKind::prefix` plus the prompt text when `snapshot.prompt` is `Some`. Otherwise it is
    `-- {snapshot.label} --`, one of `NORMAL`, `INSERT`, `VISUAL`, `V-LINE`, `REPLACE` or `OP-PENDING`.
  - `message` and `pending` are `None` when empty.
- `pub fn vim_status_bar(snapshot: &VimSnapshot, theme: VimStatusTheme) -> Div` renders one row. It is full
  width, does not grow, and has a top border:
  - `left` on the left; a mode is drawn as a badge, a prompt as plain text
  - `message` in the middle, single line and clipped
  - `pending` on the right

  It holds no state.

**Demo host for the native check.** The demo binary gains a `--vim` flag (clap, `main.rs`). The flag enables
Vim on the demo `CodeEditorPart` *after* construction through
`update_engine(|e| e.set_vim_enabled(true), cx)`, so `config.vim` stays `false`, which is the original defect
path. The demo also renders `vim_status_bar` under that editor, driven by `VimStateChanged`. This is the
reference host composition.

**Files and size.**

| File | Change | Size |
| --- | --- | --- |
| `code_editor.rs` | Thin wrappers, the two methods, `accepts_text_input`, and `mod dispatch; #[cfg(test)] mod vim_tests;` | 759 lines today, stays well under 1000 |
| `code_editor/dispatch.rs` | New: the shared path above | — |
| `code_editor/vim_tests.rs` | New: adapter tests | — |
| `vim_status.rs` | New: widget and its tests | — |
| `vim.rs` | C1 and its regression | 797 lines today |

The uncommitted changes in `code_editor.rs`, `input.rs`, `mod.rs` and `emaki-pdf-gpui` are kept and built upon.

**Deterministic tests (no display; `gpui` test-support is not enabled).** Every adapter test calls the
production `dispatch.rs` functions with a `Vec<CodeEditorEvent>` sink and asserts the exact event sequence.
1. **Runtime toggle with a stale config.** Start with `"one\ntwo"` and `config.vim == false`.
   1. `apply_engine_update(.., |e| e.set_vim_enabled(true), ..)` emits `[Changed, VimStateChanged]`, and
      `config.vim` is still `false`.
   2. `accept_text("q")` returns `false`: the text is unchanged and no event is emitted.
   3. `dispatch_key("i")` returns `Handled` and emits `[VimStateChanged]` (Insert). With `config.vim == false`,
      this fails if routing reads the config.
   4. `dispatch_key("x")` returns `Ignored`, then `accept_text("x")` emits `[Changed]`. The text is exactly
      `"xone\ntwo"`: inserted once.
   5. `dispatch_key("escape")` returns `Handled` and emits `[VimStateChanged]` (Normal).
   6. `dispatch_key("d")` emits `[VimStateChanged]` (`OperatorPending`, pending `d`).
   7. `dispatch_key("d")` emits `[Changed, VimStateChanged]`, and the text is exactly `"two"`.
2. **Convenience toggle.**
   - `apply_vim_toggle(true)` on a non-Vim editor emits `[VimStateChanged]` (no `Changed`) and sets
     `config.vim`.
   - A repeated `apply_vim_toggle(true)` emits nothing.
   - `apply_vim_toggle(false)` emits `[VimStateChanged]`, and `text_input_accepted` becomes `true`.
3. **Gates and acceptance.** `text_input_accepted` is `false` in Normal, Visual and prompt states and `true`
   in Insert and Replace. `accept_marked_text` is rejected in Normal.
4. **IME guard.** In Insert, `accept_marked_text` creates a composition. `dispatch_key("escape")` then returns
   `Ignored`, the mode stays Insert, and no event is emitted. After `unmark`, Escape returns `Handled` and the
   mode is Normal.
5. **Mapping.** With Vim off, `escape` still maps to `None` (the existing test is kept). `Ctrl-[` in Insert
   routes as Vim Escape.
6. **Status formatting.**
   - Normal, Insert and Visual from live engine snapshots
   - an Ex prompt `:wq` and a search prompt `/foo`
   - pending `d`
   - **`2g` taken from a live `EditorEngine` after `handle_vim_key("2")` and `("g")`**, so it depends on C1
   - a message (`Pattern not found: …` from a live failed search)

   One `vim_status_bar` call builds the `Div` without panicking.

**Native macOS check (manual, required before done).** Run `mise run build`, then the demo with `--vim`,
with a Japanese IME input source selected and the focus on the code editor with no marked text:
1. Press `i`. The editor enters Insert, no `i` is inserted, and the bar shows `-- INSERT --`.
2. Compose with the IME and commit. The text arrives once.
3. Start a composition and press Escape. The composition is cancelled and the mode stays Insert. Press Escape
   again: the mode is Normal.
4. Type `2g`. The bar shows `2g`. `g` completes it and the bar clears.
5. Repeat step 1 with an ASCII input source.

Record the results in the implementation report. If no GUI session is available, report this check as not
run. It is not a pass.

**Workspace pins.** In root `[workspace.dependencies]`, `serde` becomes `=1.0.230` (with `derive`) and
`serde_json` becomes `=1.0.157`. Refresh `Cargo.lock` through mise with
`cargo update -p serde --precise 1.0.230` and `cargo update -p serde_json --precise 1.0.157`, which moves
`serde_core`/`serde_derive` along. No crate is added.

**Verification.** Cargo commands run as `mise exec -- env RUSTC_WRAPPER="" CARGO_TERM_QUIET=true cargo …`:
- `cargo fmt -p emaki-gpui -- --check`
- `cargo clippy -p emaki-gpui --all-targets -- -D warnings`
- `cargo nextest run -p emaki-gpui -E 'test(code_editor) | test(vim_status)'`

Then:
- `mise run verify:fast` (emaki-core is touched by C1)
- `mise run formal:verify`, only if `Vim.lean` changes
- `mise run verify` (L3)
- `mise run build`, plus the native check above

### 3.8 Lean-to-Rust Differential Oracle (TASK-003b)
- **Executable**: extend the existing `lean_exe oracle` (`proofs/lakefile.toml`, root `Main`). It is built by
  `mise run formal:verify` and `formal:build` (`lake build Emaki oracle`) at `proofs/.lake/build/bin/oracle`.
  The existing terminal subcommands stay unchanged, because `test/term/oracle.test.ts` depends on them.
- **Protocol**: one subcommand per module family. They follow the existing `runLines` convention, which
  reads one case per stdin line as space-separated naturals/integers (text encoded as Unicode scalar values)
  and prints one result line per case. New subcommands: `doc`, `history`, `heightmap`, `decor`, `diff`,
  `vim`, `hop`, `format`, `rich`, `canvas`, `stream`, `lasso`. The exact line grammar of each is fixed in
  the implementation plan, and each is documented in a comment next to its Lean handler.
- **Rust test** (`crates/emaki-core/tests/lean_oracle.rs`, still zero dependencies): it finds the binary
  relative to `CARGO_MANIFEST_DIR` (`../../proofs/.lake/build/bin/oracle`).
  - **Binary present**: it generates cases with a fixed-seed xorshift generator (deterministic and
    reproducible; the seed is reported on failure), adds hand-picked fixtures (emoji, CJK, `U+FFFC`,
    empty doc, boundary positions), sends them in one batch per subcommand, and checks the output for an
    exact match. Each family test then prints one affirmative line to stdout:
    `lean_oracle: COMPARED family=<name> cases=<n> mismatches=0`. Each family has a minimum case count
    (at least 200 generated cases plus its fixtures), and the test fails if fewer cases are compared.
  - **Binary absent, ordinary run** (`mise run verify` / `test`): each test prints
    `lean_oracle: SKIPPED family=<name> — proofs/.lake/build/bin/oracle not found; run 'mise run formal:verify'`
    to stderr and returns successfully, so the inner loop never needs Lean. Under the default nextest
    profile this line is hidden (`success-output = "never"`). It is a diagnostic only and **never counts as V3 evidence**.
  - **Required-oracle mode**: when the environment variable `EMAKI_REQUIRE_ORACLE=1` is set, an absent
    or non-executable binary makes every oracle test **fail**. A subcommand that exits non-zero or
    returns the wrong number of result lines also fails (in both modes).
- **V3 evidence command** (an exact sequence; no changes to `mise.toml` or nextest config are needed):
  `mise run formal:verify && EMAKI_REQUIRE_ORACLE=1 mise run test-verbose`. `test-verbose` runs
  `cargo nextest run --workspace --no-capture`, so the `COMPARED` lines show up in the log. V3 passes
  only if that command exits 0 **and** the log contains one `lean_oracle: COMPARED family=<f> … mismatches=0`
  line for every family in {doc, history, heightmap, decor, diff, vim, hop, format, rich, canvas, stream, lasso},
  **and** it contains no `SKIPPED` line. An absent binary cannot satisfy V3: required mode turns it into a test failure.
- **Coverage beyond the 12 families** (plan 06 Amendment A1): extra oracle cases are added only for operations
  that the Lean model defines (doc selection/range mapping, diff application, Vim escape/blur, rich span mapping,
  and canvas camera projection/clamping where modeled). An operation with no Lean definition is recorded as
  *tested-only* (the §2 "Rust-only" column), never as oracle-compared, and it does not block. In particular, `format`
  compares only `trimTrailingWs`. The JSON/Markdown/Rust/TS formatters are tested-only, and no Lean formatter is added.

### 3.9 Stream and Protocol (TASK-006)
- **`stream`** ports `Chat.lean` one-to-one under domain-neutral names: `StreamState { entries, composer, next_id, … }`,
  `edit_composer`, `submit_composer`, `start_stream`, `append_stream_by_id`, `finish_stream_by_id`, `navigate_history`.
  The invariants (unique IDs; appends touch only their target entry and never the composer or finalized
  entries) are proved in Lean and oracle-compared. No new Lean model is needed.
- **`protocol`**: `FrontendCommand` (a closed enum over the editor/rich/canvas/stream/lasso operations the parts
  use), `BackendEngine::dispatch(&mut self, FrontendCommand) -> StatePatch`, `snapshot() -> RenderFrame`,
  and a line-oriented text wire codec (`encode`/`decode`, zero dependencies). Lean proves `wire_eq_direct`
  for any codec with `decode ∘ encode = some`. Rust provides that premise as a round-trip property test
  over generated commands, and adds a test that `run_via_wire == run_direct`. This is tested, not proved, for the concrete codec.

### 3.10 `gpui-component` Disposition (new)
- **Decision: remove `gpui-component` from the workspace entirely.** No piece is kept.
- Usage today is `Button`/`ButtonVariants`/`Sizable` (replaced by `kit::widgets`), `Root` + `gpui_component::init`
  (replaced by plain `Application` + `open_window`; the theme comes from `emaki-core::palette`), and
  `input::{Editor, EditorState, Position}` (replaced by `TextElement`/`CodeEditorPart`).
- Per-piece review: the code editor is self-implemented by policy. The highlighter goes with Tree-sitter
  (§3.2). Button, Root and theme are trivial on `div()`. Scrollbar is a small custom element. **No piece
  meets the "self-implementation brings no benefit" bar**, so there is no justification to record for keeping one.
- **Rollout**: remove the root `[workspace.dependencies]` entry and the `emaki-gpui` dependency in the
  same wave in which the last `gpui_component::` use disappears, so the build stays green at every commit.
  `gpui`/`gpui_platform` pins (`=0.3.14`, `default-features = false`) stay as they are.

### 3.11 File-Size Rule
- Split `highlight.rs` (979 lines) into `highlight/{mod.rs, <lexer modules>}` and `vim.rs` (868 lines) into
  `vim/{mod.rs, motions.rs, …}` **before** any feature edits to them. Public paths (`emaki_core::highlight::*`,
  `emaki_core::vim::*`) do not change. New modules split by feature as soon as they near 1000 lines.

## 4. Workspace & Composable Kit Layout (Revision 2)

```
emaki (Cargo workspace)
├── proofs/                          # Lean 4 source of truth; Main.lean = oracle (terminal + new editor subcommands)
├── crates/emaki-core/               # std only, zero deps
│   ├── src/{doc,history,heightmap,palette,decor,diff,editor,hop,format,canvas}.rs
│   ├── src/highlight/  src/vim/     # split per §3.11
│   ├── src/rich.rs (+ rich/persist.rs)
│   ├── src/{lasso,stream,protocol}.rs   # new
│   ├── src/term.rs                  # out of scope, untouched
│   └── tests/lean_oracle.rs         # new (V3)
└── crates/emaki-gpui/               # deps: emaki-core, gpui, gpui_platform, image (=0.25.10, for RenderImage frames)
    ├── src/lib.rs                   # pub mod kit; re-exports
    ├── src/kit/{mod,text_element,input,widgets,layout,custom_element,lasso_surface,document_view,code_editor,rich_editor,draw_canvas,lasso_overlay,stream_composer}.rs
    ├── src/kit/media/               # split from kit/media.rs (plan 08 A1); `kit::media::*` public path unchanged
    ├── src/{main,app}.rs            # demo composing `emaki_gpui::kit` public items only (plan 15)
    └── src/{color,term_view}.rs     # existing; term_view out of scope
```
The pre-kit modules `src/rich_view.rs` and `src/draw_canvas.rs` (the last `gpui_component` users, together with
`app.rs`/`main.rs`) are deleted in plan 15, and `lib.rs` stops exporting them. That is the wave that removes `gpui-component` (§3.10).
`crates/emaki-wasm` is **not created** (deferred).

## 5. Boundary & Compatibility Guarantees
- TypeScript (`src/`, `test/`, `examples/`) is untouched. `test/boundary.test.ts` already allows `Cargo.toml`, `crates/` and `target/`.
- Existing oracle subcommands keep byte-identical behaviour.
- `THIRD_PARTY_NOTICES.md` gains an entry for any function adapted from gpui-pre examples (Apache-2.0),
  gpui-component/gpui-base (Apache-2.0) or Zed (crate-specific GPL-3.0/Apache-2.0; **GPL code must not be
  adapted**, only studied). Module docs cite the referenced file whenever an approach is followed.

## 6. Verification Gates (this scope)
- **V1 (Lean)**: `mise run formal:verify` exits 0 (builds `Emaki` + `oracle`; placeholder grep is clean).
  The `formal:verify` scan covers only `proofs/Emaki` and `proofs/Emaki.lean`, so V1 also requires
  `rg -n '(^[[:space:]]*(private[[:space:]]+)?axiom\b|\b(sorry|admit|native_decide)\b)' proofs/Main.lean proofs/Emaki.lean proofs/Emaki`
  to exit 1 (no matches). Exit 0 (a match) or exit 2 (a scan error) fails V1.
- **V3 (Oracle parity)**: `mise run formal:verify && EMAKI_REQUIRE_ORACLE=1 mise run test-verbose`
  exits 0. The test command is captured by direct redirection (`> <log> 2>&1`, never a pipe), and its own
  exit status is recorded. The log is examined only after that status is 0. The complete log contains exactly one
  `lean_oracle: COMPARED family=<f> cases=<n≥min> mismatches=0` line for **each** of the 12 named families
  (doc, history, heightmap, decor, diff, vim, hop, format, rich, canvas, stream, lasso) and no `SKIPPED`
  line (§3.8). A total line count alone is not evidence. A plain `mise run verify` does not count as V3 evidence.
- **V4 (Lint, test & build)**: `mise run verify` (fmt-check + `clippy --workspace --all-targets -D warnings`
  + all nextest) and `mise run build` (links the `emaki-gpui` binary on macOS) both exit 0.
- Inner loop: `mise run check`, `check-gpui`, `verify:fast`.
- Deferred: the V2 wasm32 check. Not re-run: V5 (no TS changes).

## 7. Design Corrections vs Revision 1
1. Scope is native GPUI only. `emaki-wasm`, the wasm32 gate and the browser dispatch trace are deferred.
2. §3.1: the "GPUI Kit `EditorState` owns code mode" exception is withdrawn. `emaki-core` owns all state.
3. §3.2: Tree-sitter, `LanguageRegistry` and `gpui-component::highlighter` are dropped in favour of the Lean-backed `emaki-core::highlight`.
4. TASK-003 spikes are re-targeted: (a) undo-preserving Format/Vim edits are now a property of `EditorEngine`;
   (b) the lasso geometry adapter reads our own revisioned, viewport-clipped visual-row `LayoutSnapshot` (§3.7.1; the `LastLayout` `pub(super)` blocker no longer applies);
   (c) rich cross-block selection, delete + undo, image load, and video play/pause/seek with poster fallback run in `RichEditorPart`;
   (d) two independent part instances in the demo; the WASM trace is deferred.
5. Video decoding uses a safe `std::process` ffmpeg provider behind a `VideoFrameSource` trait, not AVFoundation FFI (which would conflict with `unsafe_code = deny`). Playback and seek stay in scope (§3.5). The provider derives timestamps from a constant output rate (`fps=R:round=up`, then `trim=start_frame=k`, with no input seek; `pts = floor((k+i)·1000/R)`). Variable-rate input is resampled onto that grid before trimming, so a seek into a gap shows the covering source frame, and the scrubber shows the slot that is actually presented. Position is stored as a slot index, so resume is exact. Seeks clamp to `last_slot`, estimated from the video-stream duration and corrected by a one-time sequential final-frame recovery on clean immediate EOF, and the end state is `Ended` holding the last presented frame. Audio is not covered.
6. `stream` is mapped explicitly to `Chat.lean`, and `protocol`'s concrete codec is tested rather than proved.
7. The lasso overlap predicate is documented as Rust-only (Lean's `filterHits` is generic over it).
8. `gpui-component` is removed (§3.10).
9. Highlighting is visible-first, with offscreen checkpoint propagation and refresh after catch-up (§3.2).
10. V3 evidence is affirmative: `COMPARED` lines under required-oracle mode (`EMAKI_REQUIRE_ORACLE=1 mise run test-verbose`). An absent-binary skip is diagnostic only (§3.8).
11. `LayoutSnapshot` is defined as revisioned, viewport-clipped visual rows and word/run rects with UTF-8 ranges (§3.7.1).
12. Lasso freshness: layout-input mutations invalidate the snapshot synchronously. `lasso_frame` returns `None` until a matching snapshot is republished, and `block_text` is revision-gated. Release before prepaint defers extraction, or cancels it after 2 overlay UI frames, counted independently of surface publications (§3.7.1).
13. Review corrections from session-995 design review S3 (2026-11-30). In the design: the ffmpeg grid uses `fps=<R>:round=up`, with off-grid test (vii) (§3.5); the lasso pending deadline is counted in overlay UI frames (§3.7.1); and V1/V3 evidence capture is tightened (§6). In the plans only: A1 boolean semantics (plan 07), and, in plan 13, one ordered, bounded `RichHistory` over text and formatting. Its `Text` entries pair with known core history pushes (no aggregate-counter detection), and its `Format` entries undo and redo inline style and block alignment without touching text.
14. Continuation run 2 (session-996, 2026-11-30): §4 now shows the `kit/media/` split (plan 08 A1), the existing `layout`, `custom_element` and `lasso_surface` kit modules, and the plan 15 deletion of the legacy `rich_view`/`draw_canvas` root modules. §3.8 records the plan 06 A1 coverage rule: oracle cases only for Lean-defined operations, and everything else is tested-only.
15. Continuation run 3 (session-997, 2026-11-30): §3.7.2 records the plan 12 Amendment A1 canvas delivery contract
    (`DocumentSource::Rich { canvases }`, fallback `CanvasDoc::new`, read-only `DrawCanvasPart`). It also records the
    remaining plan 13 rich layout rules: embedded blocks at mid-paragraph anchors, justified alignment, and persisted
    font sizes in shaping. These are GPUI-only and tested, not proved. No Lean change.
    Design review S3 revisions: checked multi-anchor segmentation, where an anchor is valid only through
    `checked_add` plus `str::get` (both UTF-8 endpoints checked, overflow-safe); effective font-size clamping at shaping, because
    the persistence reader does not clamp; one justified coordinate mapping shared by every geometry consumer;
    helpers placed only in Plan 13 paths; and `Submitted { id, text }` aligned with plan 14.
16. Continuation run 4 (session-998, 2026-11-30): §3.7.2 adds the marker caret rule and its test, and records that
    mixed font sizes are shaped per fragment (`sized_shape.rs`), with the shared `RowXMap` built over the concatenated
    fragment stops. GPUI-only; tested, not proved; no Lean change. Plans 14/15 contracts (§3.7 `StreamComposer`,
    §3.10, §4) are unchanged. Design review S3 revisions: marker carets have one owner per byte, with a start edge
    taking precedence at shared bytes and over text endpoints; the end stroke is drawn inside the block; IME requests
    are UTF-16 and converted to the UTF-8 geometry range (tests f–h). Unusable persisted size ranges are isolated per
    range before shaping. Base-size recovery applies only to a style-coverage failure and keeps the shared `RowXMap`.
    Round 3: size ranges are validated in source coordinates before an exact-boundary conversion to display
    coordinates. The flooring `ExpandedTabs::display` is never used for them. The A猫B regression runs through the
    production conversion path.

## 8. Future Design Candidates (non-committed)
- Vello backend for `DrawCanvasPart` (`vello_cpu` → `paint_image`, or an opt-in GPU surface feature). Keep `emaki-core::canvas` renderer-agnostic.
- Tree-sitter languages, behind an opt-in feature, if per-language needs ever exceed `emaki-core::highlight`.
- `emaki-wasm` bridge over `protocol` once the native kit is stable.
- An in-process native (AVFoundation) `VideoFrameSource`, plus audio playback.
