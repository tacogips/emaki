# Implementation Plan: Emaki GPUI PDF & Page-Image Viewer (`pdf-viewer-00-overview`)

- **Design Reference**: `design-docs/specs/design-pdf-viewer.md`
- **Status**: Native scope accepted (session-999, 2026-11-30; integration-review comm-026299, 0 blocking findings). Sub-plans `pdfstrip-01` … `pdfstrip-15` are archived under `impl-plans/completed/`. This overview stays in `active/` because the WASM items are deferred and the native interactive checks were not observed.
- **Executable plan set (2026-11-30)**: `impl-plans/active/pdfstrip-00-index.md` (plans `pdfstrip-01..15`; TASK-PDF-002 → 05, 003 → 03, 004 → 07, 005 → 08, 006 → 09, 007 → 12, 008 → 13, 009 → 06 + 14; demo and final gates → 15). The bare-cargo commands in V2/V3 below are superseded by the mise gates in design §16. WASM is deferred.
- **Non-Goal**: No note saving/persistence inside the viewer crate; hosts own storage and interact via `PageHighlight` inputs and `SelectionExtracted` callbacks.

## Phase 0: Lean 4 Specification & Design (Completed)

### TASK-PDF-001: Lean 4 Formal Spec (`proofs/Emaki/PageView.lean`)
- **Deliverables**: `proofs/Emaki/PageView.lean`, `proofs/Emaki.lean`, `proofs/README.md`, `design-docs/specs/design-pdf-viewer.md`
- **Completion Criteria**:
  - [x] `NormRect.toPx_in_bounds` (scale-invariant highlight projection for any card/page size)
  - [x] `expandToSentence_contains` (Latin + Japanese sentence expansion encloses raw lasso hit within bounds)
  - [x] `PageSourceKind.supportsTextSelection` (PDF + scanned image with/without companion OCR)
  - [x] `mise run formal:verify` passes with 0 warnings, 0 `sorry`/`admit`/`native_decide`/custom `axiom`

## Phase 1: Hayro + GPUI Validation Spike

### TASK-PDF-002: Hayro 0.9 Custom `Device` Extraction & GPUI Memory Spike
- **Parallelizable**: No (validates upstream `hayro 0.9` + `hayro-interpret` + `gpui-pre 0.3.14` API surface)
- **Deliverables**:
  - Custom `hayro_interpret::Device` prototype extracting positioned glyph boxes (`draw_glyph_run`) and painted image boxes + clips (`draw_image`), verified on overlay-alignment fixtures: (a) rotated & cropped PDF page, (b) CJK PDF with missing `ToUnicode` mappings, (c) repeated image inside a transformed Form XObject.
  - Background-thread RGBA -> BGRA `RenderImage` pipeline measuring CPU bytes, in-flight rasters, and per-window `window.drop_image` GPU residency separately under repeated scroll, zoom, and document close.
  - Catalog Browse vs explicit Lasso/Select gesture prototype at 120px mixed-aspect cards.

## Phase 2: Pure-Rust Core & Companion OCR (`crates/emaki-page-core`, `crates/emaki-page-images`)

### TASK-PDF-003: `emaki-page-core` (Zero-External-Dep Page Model Reusing `emaki-core::lasso`)
- **Parallelizable**: Yes
- **Deliverables**: `crates/emaki-page-core/{Cargo.toml, src/{coords,model,selection,lib}.rs}` (reuses `emaki-core::{lasso, sentence}` as single source of truth)
- **Verification**:
  - Scale-invariant `NormRect -> PxRect` tests across 120px card to 4000px zoomed page (positive-area preservation).
  - Normalized-coordinate lasso hit-test + block-scoped per-hit sentence expansion & intra-block merge gated on a 2-column PDF and an OCR block with repeated words.

### TASK-PDF-004: `emaki-page-images` (Scanned Page Deck + Companion OCR Sidecar)
- **Parallelizable**: Yes (depends on TASK-PDF-003)
- **Deliverables**: `crates/emaki-page-images/{Cargo.toml, src/{deck,ocr,lib}.rs}`
- **Verification**:
  - Load scanned page image sets without OCR (image-only viewing + lasso crop).
  - Attach `OcrPageLayer` JSON sidecar (`version: 1`) -> enables search, highlight overlays on cards, and freehand lasso + sentence selection.
  - Round-trip serialization/deserialization tests for companion OCR sidecars.

## Phase 3: Pure-Rust Hayro PDF Backend (`crates/emaki-pdf-hayro`)

### TASK-PDF-005: `HayroPdfSource` & 2-Tier LOD Raster Pipeline
- **Parallelizable**: Yes (depends on TASK-PDF-002, TASK-PDF-003)
- **Deliverables**: `crates/emaki-pdf-hayro/{Cargo.toml, src/{document,raster,extract,lib}.rs}`
- **Verification**:
  - Background worker pool with cancellation token on zoom/scroll change.
  - Thumbnail LOD vs HiDPI page LOD rasterization tests.
  - Text extraction + embedded image bbox extraction tests on sample English & Japanese PDFs.

## Phase 4: GPUI-Optimized Viewer Kit (`crates/emaki-pdf-gpui`)

### TASK-PDF-006: `PageBitmapCache` & Scale-Invariant Overlay Painter
- **Parallelizable**: Yes (depends on TASK-PDF-003)
- **Deliverables**: `crates/emaki-pdf-gpui/src/{cache,overlay}.rs`
- **Requirements**:
  - Bounded LRU `RenderImage` cache calling `window.drop_image` on eviction.
  - Paints `PageHighlight` overlays (saved-note colored regions) and active freehand lasso `PathBuilder` strokes at any page scale.

### TASK-PDF-007: `PageCatalogView` (Photo-Catalog Card Grid)
- **Parallelizable**: Yes (depends on TASK-PDF-006)
- **Deliverables**: `crates/emaki-pdf-gpui/src/catalog_view.rs`
- **Requirements**:
  - Virtualized responsive card grid with adjustable card size (`120px..360px`).
  - Displays saved-note highlights directly on miniature cards AND supports text selection / lasso / highlight coloring at any card size.
  - Emits `SelectionExtracted` and `PageActivated(page_idx)` events to host.

### TASK-PDF-008: `PageReaderView` (Continuous/Single Reader + Freehand Lasso)
- **Parallelizable**: Yes (depends on TASK-PDF-006)
- **Deliverables**: `crates/emaki-pdf-gpui/src/reader_view.rs`
- **Requirements**:
  - Virtualized page scrolling backed by `emaki-core::Heightmap`.
  - Progressive LOD swap (instant thumbnail -> crisp HiDPI tile).
  - Switchable Text Drag / Freehand Lasso tools with live sentence-expansion preview and image/crop extraction callback to host.

### TASK-PDF-009: Markdown / Rich Document Embedding (`PdfPageEmbed`, `PdfBookEmbed`)
- **Parallelizable**: Yes (depends on TASK-PDF-007, TASK-PDF-008)
- **Deliverables**: `crates/emaki-pdf-gpui/src/embed.rs` + integration hook in `emaki-gpui` `DocumentViewPart` / `RichEditorPart`
- **Requirements**:
  - Parse and validate 1-based page specifiers (`#page=N`, `#pages=M-N`, `&view=catalog|reader`, positive-area crop) against loaded page count, with explicit fallback UI for missing PDFs or invalid selectors.
  - Render single-page PDF embeds and bounded-viewport PDF book embeds inside Markdown viewers and rich editors, sharing `PageBitmapCache` and `PageHighlight` overlays.
  - Enforce single gesture owner (outer lasso treats embed as atomic media; inner lasso emits full-page normalized rects + `(source_rev, abs_page, embed_id)`).
  - Gate on: two embeds of the same PDF, nested scrolling, and deleting + undoing a PDF's `U+FFFC` anchor.

## Phase 5: Verification Gates

- **V1 (Lean)**: `mise run formal:verify` passes with 0 warnings and 0 `sorry`/`admit`/`native_decide`/custom `axiom`.
- **V2 (Core & OCR Tests)**: `cargo nextest run -p emaki-page-core -p emaki-page-images` passes in < 0.5s.
- **V3 (PDF Backend & GPUI)**: `cargo clippy --workspace --all-targets -- -D warnings`, `cargo nextest run`, and `cargo build` pass.
- **V4 (Memory & Perf)**: 500-page catalog scroll keeps GPU atlas memory bounded via `drop_image` eviction.

## Native integration progress (2026-11-30)

Plans 01–14 supply the native page model, backends, cache, viewer and embed components; plan 15 integrates the demo. `mise run verify` passed 214/214 tests, `mise run formal:verify` passed, the required oracle compared pageview (260 cases, zero mismatches), and `mise run build` passed. Native interactive behavior remains unobserved; see [plan 15 progress](../progress/pdfstrip-15-demo-integration.md). WASM work is deferred. Integration review accepted the native scope (comm-026299).
