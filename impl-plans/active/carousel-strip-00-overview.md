# Implementation Plan: Niri-Style Horizontal Carousel Strip (`emaki-strip`)

> **Status**: Native scope accepted (session-999, 2026-11-30; integration-review comm-026299, 0 blocking findings). Sub-plans `pdfstrip-01` … `pdfstrip-15` are archived under `impl-plans/completed/`. This overview stays in `active/` because the interactive observations in §7 are outstanding and the V-STRIP-2 wasm32 check is deferred.
> **Executable plan set (2026-11-30)**: `impl-plans/active/pdfstrip-00-index.md`. TASK-STRIP-001 maps to `pdfstrip-02` (Lean) + `pdfstrip-04` (Rust core), TASK-STRIP-002 to `pdfstrip-10` + `pdfstrip-11`, and TASK-STRIP-003 to `pdfstrip-11`. The demo is `pdfstrip-15`. The V-STRIP-2 wasm32 check and the serde feature are **deferred or dropped** (design Revision 2).
> **Companion Specs**:
> - [design-carousel-strip.md](../../design-docs/specs/design-carousel-strip.md)
> - [CarouselStrip.lean](../../proofs/Emaki/CarouselStrip.lean)
> - [design-gpui-port.md](../../design-docs/specs/design-gpui-port.md)
> - [design-pdf-viewer.md](../../design-docs/specs/design-pdf-viewer.md)

## Phase 1: Pure Core Strip Engine (`emaki-core::strip`)

### TASK-STRIP-001: Port `Emaki/CarouselStrip.lean` to `crates/emaki-core/src/strip.rs`
- **Dependencies**: `emaki-core` workspace setup (`TASK-001`)
- **Deliverables**: `crates/emaki-core/src/strip.rs`, unit tests + property tests
- **Requirements**:
  - 1:1 port of `PaneKind`, `WidthSpec`, `Column`, `CenterMode`, `StripMode`, `StripState`, `col_width`, `col_left`, `col_right`, `strip_width`, `target_camera_x`, `visible_columns`.
  - Implement deterministic `StripCommand` reducer: `InsertColumnAfter`, `ClosePane`, `FocusStep`, `FocusColumn`, `FocusPaneStep`, `SwapColumns`, `CycleWidthPreset`, `ToggleMaximize`, `ConsumeRightIntoFocused`, `ExpelActiveFromFocused`, `SetCenterMode`, `ToggleOverview`, `SetCameraX`.
  - Zero external dependencies (`std` only, `wasm32-unknown-unknown` compatible); optional `serde` feature for host layout serialization.
  - Exhaustive tests covering `CenterMode::{Never, Always, OnOverflow}`, zero-jitter stability, column width clamping, consume/expel empty-column cleanup, and `visible_columns` boundary edge cases.

## Phase 2: GPUI Carousel View & Virtualization (`emaki-gpui::kit::carousel_strip`)

### TASK-STRIP-002: `CarouselStripView` Layout, Spring Camera & Virtualization
- **Dependencies**: `TASK-STRIP-001`, `TASK-005` (`DocumentViewPart`), `TASK-006` (`CodeEditorPart`)
- **Deliverables**: `crates/emaki-gpui/src/kit/carousel_strip.rs`
- **Requirements**:
  - `PaneRegistry` hosting heterogeneous GPUI `AnyView` panes (`CodeEditorPart`, `DocumentViewPart`, `RichEditorPart`, `PdfReaderView`, `PdfCatalogView`, `PageImagesView`, `DrawCanvasPart`, host custom views).
  - Virtualized horizontal strip rendering: paint only `visible_columns(cam - overscan, cam + viewport + overscan)` and notify panes of `VisibilityTier::{Active, Overscan, Offscreen}` so off-screen PDF/image panes release GPU atlas pressure (`PageRenderCache` cooperation).
  - Critically-damped spring `visual_camera_x` animator driven by GPUI animation frames, interruptible on any new focus/gesture event.
  - Vertical pane splitter/stack renderer inside multi-pane columns with active-pane indicator and smooth consume/expel transitions.

### TASK-STRIP-003: Trackpad Gestures, Keyboard Actions & Overview Mode
- **Dependencies**: `TASK-STRIP-002`
- **Deliverables**: Gesture/input router & Overview mode in `crates/emaki-gpui/src/kit/carousel_strip.rs`
- **Requirements**:
  - Horizontal trackpad swipe / wheel routing with clean disambiguation against inner-pane horizontal scroll and `LassoOverlay` active drags (lasso drag suppresses strip pan).
  - Configurable post-swipe behavior (`Free` vs `SnapToColumn`).
  - Niri-style `Overview` mode (`20%..100%` zoom): click column to focus & exit overview, drag column to reorder (`SwapColumns`), PDF panes stay crisp with scale-invariant `NormRect` highlights.
  - Host action hooks for `OpenAdjacent` (e.g., clicking a Markdown PDF citation opens/focuses the PDF pane in the next column) and cross-pane lasso routing (`SelectionExtracted` → target note pane).

## Phase 3: Verification Gates

- **V-STRIP-1 (Lean)**: `mise run formal:verify` passes with `Emaki.CarouselStrip` included and 0 `sorry`/`admit`/`native_decide`/custom `axiom`.
- **V-STRIP-2 (Core & WASM)**: Native core tests passed within `mise run verify` (214 workspace tests); the wasm32 check is **deferred**.
- **V-STRIP-3 (Interactive Demo)**: Thin demo binary hosts Text Editor + Markdown Viewer + PDF Reader/Catalog + Draw Canvas simultaneously on a `CarouselStripView` and verifies smooth sliding, width cycling (`1/3 → 1/2 → 2/3 → 1.0`), consume/expel, Overview zoom, and off-screen virtualization.

## Native integration progress (2026-11-30)

`mise run formal:verify` passed, the strip oracle compared 247 cases with zero mismatches, `mise run verify` passed 214/214 tests, and `mise run build` passed. The demo is composed on the strip. The manual checks in §7 are all **not observed**; see [plan 15 progress](../progress/pdfstrip-15-demo-integration.md). WASM is deferred. Integration review accepted the native scope (comm-026299).
