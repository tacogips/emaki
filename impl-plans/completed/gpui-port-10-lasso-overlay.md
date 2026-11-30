# gpui-port-10-lasso-overlay

- **planId**: `gpui-port-10-lasso-overlay` · **planPath**: `impl-plans/active/gpui-port-10-lasso-overlay.md`
- **Wave**: 2 (continuation session-995) · **dependsOn**: `gpui-port-07-gpui-text-foundation`
- **Design**: §3.6 (overlay contract), §3.7.1 "Overlay extraction protocol" steps 1–4 (`PendingExtraction`, 2-frame cancel, revision-gated `block_text`).

## Intent & Context
Implement `kit::lasso_overlay::LassoOverlay`, a generic overlay entity attachable to **any** `LassoSurface` (`DocumentViewPart`, `CodeEditorPart`, `RichEditorPart`, and later PDF/carousel views). It draws the freehand stroke, previews hits, and emits `SelectionExtracted` only when geometry and text come from one revision.

## Non-goals
- No persistence. No surface-specific code. No edits to the parts or to core.

## Pinned contract
- `pub struct LassoOverlay<S: LassoSurface + 'static>`, or an `AnyEntity`-based variant holding `Entity<S>`. Choose one and document it; plans 12/13/15 attach via `LassoOverlay::new(surface: Entity<S>, cx)`.
- `pub enum LassoEvent { SelectionExtracted(emaki_core::lasso::SelectionExtracted), Cancelled(CancelReason) }` with `pub enum CancelReason { StaleLayout, InvalidPolygon, Escape }`.
- A pure state machine for tests: `pub struct ExtractionMachine` with:
  - `on_stroke_start(start_revision: Option<u64>)`
  - `on_release(frame: Option<LassoFrame>) -> Step`
  - `on_frame_tick(frame: Option<LassoFrame>) -> Step`: called once per **overlay UI frame** while pending, with the current `lasso_frame` result. This is the only event that advances the deadline.
  - `on_surface_published(frame: Option<LassoFrame>) -> Step`: an optional early retry. It never advances or resets the frame counter.
  - `on_block_text_missing() -> Step`
  - `enum Step { Emit(SelectionExtracted), Pending, Cancel(CancelReason) }`
  - Deadline (design §3.7.1, review S3-P10-LASSO-TIMEOUT): it counts overlay UI frames after release. On frame 1 and frame 2 it retries (`lasso_frame`, then revision-gated `block_text`). If frame 2's retry has no valid frame or a `block_text` miss, it emits `Cancel(StaleLayout)` exactly once. A new stroke start cancels any pending extraction. After `Emit` or `Cancel`, or when the stroke is replaced, the machine is idle and every later event returns no step for that stroke.
- Overlay wiring: on entering pending, request the next frame (`window.on_next_frame` or `request_animation_frame`) and re-arm it for frame 2. Do not rely on a surface notification for the countdown. Drop the frame request and the `cx.observe` subscription when idle.
- The overlay calls `emaki_core::lasso::select(poly, &frame.targets, |id| surface.block_text(id, frame.revision, cx))`. A `None` from `select` → `on_block_text_missing` (restart step 2 under the same pending rule).
- Live preview: on pointer move, highlight boxes from `filter_hits` against the current frame (if any) using a translucent fill. Draw the stroke with `PathBuilder::stroke`.

## File-level changes
- `crates/emaki-gpui/src/kit/lasso_overlay.rs` only.

## Patterns to imitate
- `gpui-pre-0.3.14/examples/painting.rs` (pointer path + `PathBuilder`); `cx.observe(&surface, ...)` for retry after a publish.

## Pitfalls
- Never emit using targets from a revision other than the frame in hand. Never pair a frame revision with `block_text` from another revision.
- The polygon stays in surface-local px. Convert window coordinates using the surface bounds captured at paint.
- Escape cancels. Fewer than 3 points → `Cancelled(InvalidPolygon)`.
- Unsubscribe the observation when idle so that it does not leak.

## Tests (pure `ExtractionMachine`) (input → expected)
- Release with a valid frame and all `block_text` Some → `Emit` with the expected ranges.
- Release with `None` (edit before prepaint) → `Pending`. Then publish a valid frame → `Emit` with offsets from the new revision.
- `Pending`, then two frame ticks with `None` and **no** surface publication → `Cancel(StaleLayout)` exactly once on the second tick. A later valid `on_surface_published` or `on_frame_tick` → nothing is emitted for that stroke.
- `Pending`, then two `on_surface_published(None)` without frame ticks → still `Pending` (publications do not advance the deadline). Then two frame ticks with `None` → `Cancel(StaleLayout)`.
- `Pending`, then frame tick 1 with a valid same-revision frame and all `block_text` Some → `Emit` with fresh ranges.
- `block_text` missing once, then a valid publish → `Emit`.
- A new stroke while pending → the old extraction is cancelled.

## Verification (each must exit 0)
- `mise run check-gpui`
- `mise x -- cargo nextest run -p emaki-gpui -E 'test(/kit::lasso_overlay/)'`
- `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/lasso_overlay.rs` → no diff (blocking).
- `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings` → **advisory**. It blocks only on diagnostics in `kit/lasso_overlay.rs`. Other files' diagnostics are recorded as sibling drift and are not edited. The serial post-wave gate enforces the crate-wide result.

## Done criteria
- Pinned API present. The 7 machine tests pass. The progress log has hashes.

## Progress Log
(worker appends here)
- 2026-11-30: Partial implementation: added `ExtractionMachine`, cancellation/events and two deadline/replacement tests in `kit/lasso_overlay.rs`. `mise run check-gpui`, focused nextest (2 passed), scoped rustfmt and advisory GPUI clippy passed on the shared tree; logs are under `tmp/gpui-port-20261130/gpui-port-10-lasso-overlay/`. The generic overlay, pointer/paint/notification integration, revision-gated extraction and remaining required machine tests are not yet implemented. This plan is not complete. Pre/post hashes are recorded in the same evidence directory.
- 2026-11-30 continuation: Implemented generic `LassoOverlay<S>` with local-coordinate stroke, hit preview, Escape and invalid-polygon cancellation, revision-gated extraction, surface observation and independently scheduled two-frame deadline. The machine separates frame transitions from `extract`, which applies `select` and reads all text at the frame revision. Seven focused tests pass, including immediate and fresh-revision extraction, text-miss retry and second-frame cancellation. `mise run check-gpui`, focused nextest (7/7), scoped rustfmt, advisory GPUI clippy and `mise run verify` (72/72) passed on the shared tree; complete logs and hashes are under `tmp/gpui-port-20261130/gpui-port-10-lasso-overlay/`. Formal reviews and serial integration remain downstream.
