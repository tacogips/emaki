# Design Specification: Emaki GPUI Port (`emaki-gpui`)

## 1. Core Mission & Focus

**`emaki` specializes exclusively in being a flexible Editor & Document View engine and composable UI Kit** — supporting both **editing (`Editor`)** and **read-only viewing (`DocumentView`)** across arbitrary formats (source code, Markdown, rich text, structured documents) with native **image, video, interactive drawing canvas, and host-defined custom element** embedding.

### Core Pillars
1. **Flexible Format View & Editor (`DocumentView` + `Editor`)**:
   - Unified engine serving both **read-only Document View** (selection, copy, search, Vim/Hop navigation, embedded media/canvas, streaming append) and **interactive Editor** (full editing, IME, undo/redo, syntax highlighting, syntax formatting).
   - **Pluggable Format & Element Model**:
     - **Source Code**: GPUI Kit `Editor` + Zed-style Tree-sitter per-language syntax (`LanguageRegistry`, `highlights.scm`, `injections.scm`, `locals.scm`, `language_config`) + semantic-preserving syntax formatters (`Emaki/Format.lean`).
     - **Rich Text & Markdown**: Inline styles (`bold`, `italic`, `underline`, `strike`, `fontSize 1..400`, `color`, `highlight`), block layouts (`align`, `indent/spacing 0..4000`, headings `0..6`, markers/callouts), and `U+FFFC`-anchored embedded elements (`Emaki/Rich.lean`).
     - **Embedded Media & Interactive Elements**: Built-in **Image**, **Video** (poster, play/pause, timeline scrubber, seek), **PDF Page / PDF Book** (with 1-based page or page-range specification, e.g. `#page=12`, `#pages=10-25&view=catalog`, via `emaki-pdf-gpui`), and **Nodetto-style Drawing Canvas** (`Emaki/Canvas.lean`), plus a **custom element extension point** so host apps can render domain-specific formats inside any view/editor.
2. **Lean 4 Specifications First (`proofs/Emaki/`)**:
   - All core invariants are machine-checked in Lean 4 (zero `sorry`/`admit`/`native_decide`/custom `axiom`, standard axioms only) and reviewed via `riela` (`gpt-6.1-terra`), Codex (`gpt-6.2-sol`), and Gemini 4 Neon before implementation.
3. **Strict Frontend / Backend Separation (`emaki-core` + `emaki-gpui` + `emaki-wasm`)**:
   - `emaki-core` is a **zero-dependency, `wasm32-unknown-unknown`-ready Rust backend** owning document/view state, heightmap, decorations, Vim/Hop, formatters, rich/media/canvas models, stream history, and the deterministic `FrontendCommand → RenderFrame / StatePatch` protocol (`Emaki/Protocol.lean`).
   - `emaki-gpui` is a **reusable GPUI Kit library** whose parts external Rust apps can compose directly (including building Chat screens by combining `DocumentViewPart` + `RichEditorPart`/`CodeEditorPart`).
   - `emaki-wasm` is a thin `wasm32` bridge so browser HTML Canvas frontends delegate domain logic to `emaki-core` and only paint returned frames.
4. **Minimal Rust Build (`Cargo.toml`, `mise.toml`)**:
   - Modeled on `../noko` and `../ign-template/rust-v1`: workspace split (`emaki-core` = 0 deps, sub-second tests), `debug = "line-tables-only"`, `split-debuginfo = "unpacked"`, `[profile.dev.package."*"] debug = 0`, release `lto = true` / `strip = true`, `sccache`, `CARGO_TERM_QUIET = "true"`, `cargo-nextest` (with `cargo test` fallback), selective `tree-sitter-*` features.

### Explicit Non-Goals (Out of Scope)
- **Full VT/PTY Terminal Emulation**: Decoupled from `emaki`. Host GPUI apps that need a terminal should compose an independent terminal emulator (e.g., `alacritty_terminal`, `libghostty-vt`, or a standalone `emaki-term` crate built on `proofs/Emaki/{Parser,Screen,Term}.lean`) and optionally attach `emaki-core::{hop, vim}` as a read-only Copy/Jump overlay.
- **Application-Specific Networking / Business Logic**: LLM API clients, chat transports, file-tree explorers, and app chrome belong to host applications that embed `emaki`'s Kit parts.

## 2. Formal Specification Matrix (`proofs/Emaki/`)

| Module | Key Invariants Proved | Target Rust Module |
| --- | --- | --- |
| `Emaki/Doc.lean` | `applyEdit_length`, `mapPos_replace_endpoints` (40,404-case CodeMirror parity), `mapPos_le_newLen`, `mapPos_mono`, `Selection.clamp_wf`, `readonly_rejects_user_edit`, `Range.mapThrough_wf` | `emaki-core::doc` |
| `Emaki/History.lean` | `trim_le_budget`, `push_le_budget`, `undo_redo_roundtrip`, `live_undo_redo_roundtrip`, `reset_empty` | `emaki-core::history` |
| `Emaki/Heightmap.lean` | `lineStart_strict_mono`, `lineTop_strict_mono`, `lineAtHeight_lineTop`, `lineAtHeight_lt`, `visibleRange_wf` | `emaki-core::heightmap` |
| `Emaki/Decor.lean` | `mapMark_wf`, `resolvePlainColor_mark_wins`, `resolveRichColor_mark_wins`, `combineOpacity_le` | `emaki-core::decor` |
| `Emaki/Highlight.lean` | `invalidateFrom_valid`, `advanceFrom_eq_full`, `incremental_tokens_eq_full`, `converge_checkpoint` | `emaki-core::highlight` |
| `Emaki/Diff.lean` | `applyDiff_sound`, `alignHunk_balanced` | `emaki-core::diff` |
| `Emaki/Vim.lean` | `escape_returns_normal`, `docBoundary_returns_normal`, `blur_clears_operator_pending`, `cursorShape_replace_underline`, `clampNormalCol_wf` | `emaki-core::vim` |
| `Emaki/Rich.lean` | `clampMetrics_wf`, `mapRichSpan_wf`, `clampBlockLayout_wf`, `mapRichElement_wf`, `RichDocWf` (unique IDs & U+FFFC anchors), `resolveOptBool_explicit_false` | `emaki-core::rich` |
| `Emaki/Canvas.lean` | `BBox.fromCorners_wf`, `ShapeKind.bbox_wf`, `Camera.clamp_wf`, `Camera.screenToWorld`, `hitTest_mem`, `CanvasDoc.UniqueIds`, `addShape_undo_roundtrip`, `deleteShape_undo_roundtrip` | `emaki-core::canvas` |
| `Emaki/Hop.lean` | `PairwisePrefixFree`, `narrowLabels_preserves_prefixFree`, `feedChar_jump_in_bounds`, `feedChar_pending_wf`, `feedKeys_jump_in_bounds` | `emaki-core::hop` |
| `Emaki/Format.lean` | `trimTrailingWs_length_le`, `trimTrailingWs_idempotent`, `trimTrailingWs_preserves_nonWs`, `PreservesSemantics` | `emaki-core::format` |
| `Emaki/Chat.lean` | `editComposer_preserves_history`, `submitComposer_wf`, `appendStreamById_preserves_composer_and_finalized`, `appendStreamById_wf`, `navigateHistory_readOnly` (reusable streaming document-feed pattern) | `emaki-core::stream` |
| `Emaki/Protocol.lean` | `wire_eq_direct`, `wire_snapshot_eq_direct`, `runDirect_append` | `emaki-core::protocol` / `emaki-wasm` |
| `Emaki/Lasso.lean` | `filterHits_degenerate_empty`, `extractMediaIds_mem`, `expandBlockHit_sound` (shared freehand lasso + sentence expansion across Text/Markdown/Rich/PDF) | `emaki-core::lasso` |
| `Emaki/PageView.lean` | `NormRect.toPx_in_bounds`, `NormRect.toPx_pos_area`, `expandToSentence_exact_sentence`, `expandToSentence_contains`, `scanned_with_ocr_enables_text_selection` | `emaki-page-core` |
| `Emaki/CarouselStrip.lean` | `colLeft_strict_mono`, `targetCameraX_never_visible`, `targetCameraX_always_visible`, `insertColumnAfter_wf`, `consumeRightIntoFocused_wf`, `expelActiveFromFocused_wf`, `visibleColumns_sound` | `emaki-core::strip` / `emaki-gpui::kit::CarouselStripView` |
| Existing `Parser`, `Screen`, `ScreenProofs`, `Sgr`, `Term`, `Width`, `Snapshot`, `Render`, `Flow`, `Gpu`, `Shader` | Retained intact for existing `src/term` / future standalone `emaki-term` crate (81 total Lake jobs) | separate `emaki-term` / TS oracle |

## 3. Architectural Decisions (Resolved via Riela & Codex Reviews)

### 3.1 Single State Owner per Mode (Explicit Ownership Boundary)
- **Native GPUI Code Mode (`kit::CodeEditorPart` — GPUI Kit Adapter Exception)**: GPUI Kit's `EditorState` is the sole authoritative owner of the interactive rope, selection, undo stack, tree-sitter highlighting, and IME state. `emaki-core` supplies pure stateless services (`format_document`, `HopSession`, `VimController` command translation, `Diff`) that apply edits through GPUI Kit's undo-recording APIs (`replace_text_in_range` / `InputEditsEvent`), NEVER `EditorState::set_value`.
- **Shared Backend Modes (`DocumentView`, `RichEditor`, `DrawCanvas`, `StreamFeed`, and `Canvas/WASM` Code Mode)**: `emaki-core` is the sole authoritative state owner, driven through the deterministic `FrontendCommand → BackendEngine::dispatch → RenderFrame / StatePatch` protocol (`Emaki/Protocol.lean`).

### 3.2 Per-Language Syntax Architecture (Zed & GPUI Kit Model)
1. **`LanguageRegistry` + `LanguageConfig`**: Maps file extensions / filenames / fence info to `tree_sitter::Language` + `highlights.scm` / `injections.scm` / `locals.scm` (`highlighter::LanguageRegistry`) and separate per-language editing rules (`input::language_config::set_language_config` for `AutoClosingPair`, `BracketPair`, `IndentationRules`).
2. **Incremental `Rope` + `Tree`**: `tree_sitter::InputEdit` incrementally updates the CST; only visible byte ranges are queried.
3. **Nested Language Injections**: Handled by `gpui_component::highlighter` and verified through its public capture/style APIs.
4. **Minimal-Build Language Strategy**: `gpui-component = "0.11.0"` with `default-features = false` and curated core features (`tree-sitter`, `tree-sitter-rust`, `tree-sitter-typescript`, `tree-sitter-markdown`, `tree-sitter-json`), plus optional `all-languages`. Note that `gpui-component` transitively unifies `gpui-pre` defaults (`wayland`, `x11`, `windows-manifest`); Phase 1 measures actual macOS clean/incremental build times via `cargo build --timings`.

### 3.3 Coordinate Unit Contract
- **Lean 4 specs**: Unicode scalar (`Char`) indices (`List Char`) with exact CodeMirror replacement-endpoint `mapPos` semantics.
- **`emaki-core` (Rust)**: UTF-8 byte offsets with char-boundary and grapheme-cluster invariants (for Vim motions and Hop targets).
- **GPUI / macOS IME**: UTF-16 code units converted at the `EntityInputHandler` boundary.

### 3.4 Syntax Formatter Semantic Contract
- **JSON**: Strict structural parser + pretty-printer; invalid JSON returns unchanged input + diagnostic (never silently merges tokens like `1 2 -> 12`).
- **Rust / TypeScript**: String-, raw-string-, template-literal-, and comment-aware indentation & whitespace normalization; optional external formatter hook (`rustfmt` / `biome`).
- **Markdown**: Fence-aware normalization preserving fenced code blocks and intentional 2-space hard line breaks.

### 3.5 Media Backends & Document Persistence
- **Images**: GPUI built-in `img(...)` decoding (PNG/JPEG/WebP/SVG) with missing-asset fallback card.
- **Video**: Native macOS `AVFoundation` / frame-decoder spike with explicit poster + timeline scrubber fallback.
- **Persistence**: Versioned JSON document envelope (`emaki-doc-v1`) storing format metadata, text/rich spans, block layouts, media references (image/video), custom element payloads, and `CanvasDoc` shapes/camera.

### 3.6 Shared Freehand Lasso Selection (Text Editor / Markdown Viewer / Rich Editor / PDF Viewer)
Freehand lasso selection is implemented **once** in `emaki-core::lasso` (`Emaki/Lasso.lean`) + `emaki-gpui::kit::LassoOverlay` and shared across every Emaki surface (`CodeEditorPart`, `DocumentViewPart`, `RichEditorPart`, `PageCatalogView`, `PageReaderView`):
- **Unified `LassoSurface` Adapter**: Each surface exports its visible `Vec<LassoTarget>` in viewport-local coordinates:
  - **Text / Markdown / Rich surfaces**: Shaped word/run bounding boxes grouped by `blockId` (paragraph / Markdown block / code block) as `TargetKind::TextSpan`, plus embedded `Image`, `Video`, `DrawCanvas`, and `PdfPage`/`PdfBook` layout rects as `TargetKind::MediaElement`.
  - **PDF / Scanned-Image surfaces**: Projected `WordBox`es and `ImageRegion`s via `NormRect::to_px`.
- **Exact Polygon-Box Hit Test**: Matches a `HitBox` if (a) its center/corners lie inside the even-odd polygon, (b) any lasso vertex lies inside the `HitBox` (handles small lassos wholly inside a large image or paragraph), or (c) any polygon edge intersects a box edge. Degenerate polygons (`< 3` vertices) cancel cleanly.
- **Block-Scoped Sentence Expansion**: Disjoint hits are grouped by `blockId` so multi-column/multi-paragraph selections never pull in unrelated text between blocks. Within each touched block, `[minFrom, maxTo)` expands via `expand_to_sentence` (`Emaki/PageView.lean`: Latin `. ! ? \n` + Japanese `。！？\n`; optional `LineOrStatement` mode for source code).
- **Host-Agnostic Output (No Persistence in Lib)**: Emits `SelectionExtracted { text_ranges, expanded_text, media_elements, crop_box }` so the host app can save to notes, quote into chat, or feed back saved-region highlights (`Mark` / `PageHighlight`).

## 4. Workspace & Composable Kit Architecture

```
emaki (Cargo Workspace)
├── proofs/                    # Lean 4 source of truth (zero sorry/admit/axiom)
├── crates/emaki-core/         # Pure std, ZERO deps, native + wasm32 backend
│   ├── doc, history, heightmap, palette, decor, highlight, diff, vim, hop, format
│   ├── rich                   # Flexible rich/structured document + Image/Video/Canvas/Custom elements
│   ├── canvas                 # Nodetto-style vector drawing canvas model
│   ├── stream                 # Append-only streaming document feed (ID-addressed chunks + composer)
│   └── protocol               # FrontendCommand, RenderFrame, StatePatch, lossless wire codec
├── crates/emaki-wasm/         # Thin wasm32 bridge for browser HTML Canvas frontend
└── crates/emaki-gpui/         # Reusable GPUI Editor & Document View Kit + thin demo bin
    ├── kit::DocumentViewPart  # Flexible read-only viewer (Code/MD/Rich/Image/Video/Canvas/Custom + Vim/Hop)
    ├── kit::CodeEditorPart    # GPUI Kit code editor + per-language syntax + format + Vim/Hop
    ├── kit::RichEditorPart    # Rich document editor + Image/Video/Canvas/Custom element embedding
    ├── kit::DrawCanvasPart    # Embeddable Nodetto-style vector drawing canvas
    ├── kit::CarouselStripView # Niri-style horizontal sliding carousel strip for Text/MD/Rich/PDF/Canvas panes (see design-carousel-strip.md)
    └── kit::StreamComposer    # Optional composition helper (DocumentViewPart + EditorPart for Chat/Log UIs)
```

## 5. Boundary & Compatibility Guarantees
- TypeScript core (`src/`, `package.json`) remains completely untouched and independent of Rust/GPUI.
- `test/boundary.test.ts` continues to enforce core independence while allowing `Cargo.toml`, `Cargo.lock`, `crates/`, and ignoring `target/` and `.mise/`.

## 6. Future Design Candidates (Just Idea / Non-Committed)
- **Vello 2D Vector Backend for `DrawCanvasPart`**:
  - Keep `emaki-core::canvas` renderer-agnostic so future high-complexity vector scenes (SVG, gradients, blend modes, crisp AA) can optionally plug in Vello without changing the document model.
  - **Candidate A (`vello_cpu` → `RenderImage` / `Window::paint_image`)**: Multi-threaded SIMD software rasterizer with no `wgpu` dependency; preserves minimal builds and can be shared with `wasm32`.
  - **Candidate B (opt-in `vello-gpu` feature → `Window::paint_surface`)**: Zero-copy `wgpu`/Metal `IOSurface`/`CVPixelBuffer` compositing for very large Nodetto-scale canvases, gated behind a Cargo feature flag so default builds stay minimal.
