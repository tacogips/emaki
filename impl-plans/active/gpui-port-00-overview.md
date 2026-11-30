# Implementation Plan: Emaki GPUI Port (`gpui-port-00-overview`)

- **Design Reference**: `design-docs/specs/design-gpui-port.md`
- **Scope**: Dedicated **Editor & Document View** engine + composable GPUI Kit (`Code`, `Rich + Media + Canvas`, flexible custom formats, read-only `DocumentView`, plus `emaki-wasm` Canvas backend). Full VT/PTY terminal emulation is intentionally out of scope.
- **Status**: Phase 0 Complete (Lean + Plan Reviewed by Riela `gpt-6.1-terra`, Codex `gpt-6.2-sol`, and Gemini 4 Neon)
- **Review Gate**: Phase 1 validation spikes approved; Phase 2+ gated on Phase 1 spike outcomes and Lean oracle fixtures.

## Phase 0: Lean 4 Formal Specifications & Review (Completed)

### TASK-001: Core Editor & Document View Lean 4 Specs
- **Parallelizable**: Yes
- **Deliverables**: `proofs/Emaki/Doc.lean`, `History.lean`, `Heightmap.lean`, `Decor.lean`, `Highlight.lean`, `Diff.lean`, `Vim.lean`
- **Completion Criteria**:
  - [x] All 7 core modules compile cleanly with `mise run formal:verify`
  - [x] Zero `sorry` / `admit` / `native_decide` / custom `axiom`

### TASK-002: Flexible Format, Media, Canvas, Hop & Protocol Lean 4 Specs
- **Parallelizable**: Yes
- **Deliverables**: `proofs/Emaki/Rich.lean`, `Canvas.lean`, `Hop.lean`, `Format.lean`, `Chat.lean` (streaming feed), `Protocol.lean`, `proofs/Emaki.lean`, `proofs/README.md`
- **Completion Criteria**:
  - [x] All 81 Lake jobs compile cleanly with zero warnings
  - [x] Reviewed via `riela` (`gpt-6.1-terra`), Codex (`gpt-6.2-sol`), and Gemini 4 Neon
  - [x] P0/P1 findings fixed in Lean (`Doc.mapPos` 40,404-case CodeMirror parity, `RichDocWf` uniqueness, `Format.PreservesSemantics`, `Vim.replace -> underline`, `Hop.PairwisePrefixFree`, `History.live_undo_redo_roundtrip`, `Canvas.UniqueIds`, `Chat.appendStreamById_wf`)
  - [x] Terminal emulator mode decoupled; `emaki` focused exclusively on Editor & Document View

## Phase 1: Validation Spikes, Oracle Protocol & Minimal Build Baseline (Next)

### TASK-003: Cargo Workspace, `mise.toml`, & GPUI Kit Capability Spike
- **Parallelizable**: No (foundation for Phase 2+)
- **Deliverables**: `Cargo.toml`, `mise.toml`, `crates/emaki-core/Cargo.toml`, `crates/emaki-gpui/Cargo.toml`, `.gitignore`, `test/boundary.test.ts`
- **Requirements**:
  - Mirror `../noko` and `../ign-template/rust-v1` profiles (`debug = "line-tables-only"`, `split-debuginfo = "unpacked"`, `[profile.dev.package."*"] debug = 0`, release `lto = true`, `codegen-units = 1`, `panic = "abort"`, `strip = true`).
  - Configure `sccache`, `CARGO_TERM_QUIET=true`, `cargo-nextest` (with `cargo test` fallback), `formal:verify` (with axiom audit), `test-core`, `timings`, `ci`.
  - Keep `emaki-core` at **zero external dependencies** and `wasm32-unknown-unknown` compatible.
  - Pin `gpui-component = 0.11.0` (`default-features = false`, minimal `tree-sitter` subset) and `gpui-pre = 0.3.14`; measure clean vs incremental macOS build timings via `cargo build --timings`.
  - Spike-verify: (a) GPUI Kit `EditorState` undo-preserving edit APIs (`replace_text_in_range` / `InputEditsEvent`) for Format & Vim, (b) read-only prepaint geometry adapter for `LassoOverlay` returning clipped word/run rects + UTF-8 ranges + layout revision across wraps/folds/tabs/gutter/scroll/IME (since `gpui-component 0.11` keeps `LastLayout` `pub(super)`; define a narrow Kit hook if public API falls short), (c) cross-block rich selection / delete+undo / image loading / video playback & seek, (d) two independent Kit part instances + browser/WASM dispatch trace.

### TASK-003b: Lean-to-Rust Differential Oracle & Parity Fixtures (Gates Phase 2)
- **Parallelizable**: Yes (depends on TASK-003)
- **Deliverables**: `proofs/Main.lean` oracle subcommands + `crates/emaki-core/tests/lean_oracle.rs`
- **Verification**: Randomized differential tests comparing `emaki-core` against `proofs/.lake/build/bin/oracle` on Unicode/emoji/grapheme/U+FFFC/streaming-feed/formatter semantic-preservation fixtures (invalid JSON `1 2`, Markdown fences & hard breaks, Rust raw strings, TS template literals).

## Phase 2: Pure-Rust Backend Engine (`crates/emaki-core`)

### TASK-004: Core Document, History, Heightmap, Decorations, Highlighter, Diff
- **Parallelizable**: Yes (depends on TASK-003)
- **Deliverables**: `crates/emaki-core/src/{doc,history,heightmap,palette,decor,highlight,diff,editor}.rs`
- **Verification**: Exact CodeMirror `map_pos` parity; unit tests < 0.2s with 0 external deps.

### TASK-005: Vim, Hop, Shared Freehand Lasso, & Semantic-Preserving Syntax Formatters
- **Parallelizable**: Yes (depends on TASK-004)
- **Deliverables**: `crates/emaki-core/src/{vim,hop,lasso,format}.rs`
- **Verification**:
  - Prefix-free Hop labels; Vim cursor-shape & operator parity.
  - Shared freehand lasso (`Emaki/Lasso.lean`): even-odd fill, vertex-in-box, edge-intersection, degenerate `< 3` guard, block-scoped Latin+Japanese sentence expansion (`"One. Two." [0,4) -> [0,4)`), media element ID extraction.
  - Strict JSON parser/formatter rejecting `1 2`, fence-aware Markdown & literal-aware Rust/TS formatters.

### TASK-006: Flexible Rich Document, Media/Custom Elements, Nodetto-Style Canvas, Stream & Protocol
- **Parallelizable**: Yes (depends on TASK-004, TASK-005)
- **Deliverables**: `crates/emaki-core/src/{rich,canvas,stream,protocol}.rs`
- **Verification**:
  - `U+FFFC` anchor uniqueness & preservation across edits/undo; Image/Video/Canvas/Custom element metrics clamping; `emaki-doc-v1` JSON save/load round-trip.
  - Canvas shape hit-testing, unique IDs, camera zoom/inverse mapping, 1-gesture 1-undo.
  - Streaming feed (`appendStreamById`) + lossless wire codec (`wire_eq_direct`); `cargo check --target wasm32-unknown-unknown -p emaki-core` passes.

## Phase 3: Reusable GPUI Editor & Document View Kit (`crates/emaki-gpui`) & WASM Bridge (`crates/emaki-wasm`)

### TASK-007: Composable Kit API, `DocumentViewPart`, & `CodeEditorPart`
- **Parallelizable**: No (depends on Phase 2)
- **Deliverables**: `crates/emaki-gpui/src/{kit/mod.rs, kit/document_view.rs, kit/code_editor.rs, app.rs, color.rs, lib.rs, main.rs}`
- **Requirements**:
  - Export standalone composable GPUI Kit parts (`DocumentViewPart`, `CodeEditorPart`, `RichEditorPart`, `DrawCanvasPart`, `LassoOverlay`, `StreamComposer`) callable from external Rust crates.
  - `LassoOverlay`: reusable freehand lasso overlay (`PathBuilder::stroke` + real-time sentence & media highlight preview + `SelectionExtracted` callback) attachable to `DocumentViewPart`, `CodeEditorPart`, `RichEditorPart`, and `emaki-pdf-gpui` views.
  - `DocumentViewPart`: flexible read-only viewer for Code, Markdown, Rich Text, Images, Videos, Drawing Canvases, and host-registered custom block/inline formats, with selection, copy, search, and Vim/Hop navigation.
  - `CodeEditorPart`: GPUI Kit `Editor` + Zed-style Tree-sitter per-language syntax (`LanguageRegistry` + `input::language_config`), undo-preserving `Format` (`Cmd+Shift+F` / `:format`), and Hop jump overlay.

### TASK-008: `RichEditorPart` (Image / Video / Custom Elements) & `DrawCanvasPart`
- **Parallelizable**: Yes (depends on TASK-006)
- **Deliverables**: `crates/emaki-gpui/src/kit/{rich_editor.rs, draw_canvas.rs}`
- **Requirements**:
  - Rich prose editing + inline/block formatting toolbar + media/custom element insertion (`+ Image`, `+ Video`, `+ Drawing Canvas`, host-defined elements).
  - Image block via GPUI `img(...)` + missing-asset fallback; Video block with Play/Pause, seek/scrubber, poster fallback.
  - Nodetto-style interactive drawing canvas (`Pen`, `Rect`, `Ellipse`, `Line`, `Arrow`, `Select`, colors, stroke width, undo/redo, pan/zoom, dot grid, live drag preview).

### TASK-009: `StreamComposer` (Chat / Log Composition Helper) & Thin WASM Canvas Bridge (`crates/emaki-wasm`)
- **Parallelizable**: Yes (depends on TASK-006, TASK-007)
- **Deliverables**: `crates/emaki-gpui/src/kit/stream_composer.rs`, `crates/emaki-wasm/{Cargo.toml, src/lib.rs}`
- **Requirements**:
  - `StreamComposer`: demonstrates composing `DocumentViewPart` (ID-addressed streaming history) + `RichEditorPart`/`CodeEditorPart` (composer) for Chat/Log host apps without hardcoding app-specific networking.
  - `emaki-wasm`: exports `FrontendCommand` batch dispatch & `RenderFrame` snapshot over `wasm32-unknown-unknown` so HTML Canvas frontends share 100% of `emaki-core`.

### Companion Plans
- **PDF & Scanned Page-Image Viewer Kit**: See [pdf-viewer-00-overview.md](./pdf-viewer-00-overview.md) (`TASK-PDF-001`..`TASK-PDF-006`).
- **Niri-Style Horizontal Carousel Strip**: See [carousel-strip-00-overview.md](./carousel-strip-00-overview.md) (`TASK-STRIP-001`..`TASK-STRIP-003`).

## Phase 4: Verification Gates

- **V1 (Lean)**: `mise run formal:verify` passes with 0 warnings, 0 `sorry`/`admit`/`native_decide`/custom `axiom`.
- **V2 (Core Tests & WASM)**: `mise run test-core` passes in < 0.5s (0 external deps) and `cargo check --target wasm32-unknown-unknown -p emaki-core` passes.
- **V3 (Oracle Parity)**: `crates/emaki-core/tests/lean_oracle.rs` passes differential tests against `proofs/.lake/build/bin/oracle`.
- **V4 (Lint & Build)**: `mise run lint` (`cargo fmt --check` + `cargo clippy --workspace --all-targets -- -D warnings`), `mise run test`, and `mise run build` pass.
- **V5 (TS Boundary)**: `npm test -- test/boundary.test.ts` passes 9/9.
