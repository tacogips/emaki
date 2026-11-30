# gpui-port-09-draw-canvas-part

- **planId**: `gpui-port-09-draw-canvas-part` · **planPath**: `impl-plans/active/gpui-port-09-draw-canvas-part.md`
- **Wave**: 2 · **dependsOn**: `gpui-port-04-gpui-kit-skeleton`
- **Design**: §3.1 (`CanvasDoc` is the state owner), §3.7 row `DrawCanvasPart`; TASK-008 requirements in `impl-plans/active/gpui-port-00-overview.md`.

## Intent & Context
Migrate the existing `crates/emaki-gpui/src/draw_canvas.rs:DrawCanvasView` (499 lines, which uses `gpui_component::Button`) into the public kit part `kit::draw_canvas::DrawCanvasPart`, built on `kit::widgets` (plan 04) and `emaki_core::canvas::CanvasDoc`. It is used standalone and embedded read-only or editable by plans 12 and 13.

## Non-goals
- Do not delete or edit the legacy `src/draw_canvas.rs` (plan 15 removes it). No core edits (plan 06 owns parity fixes in `canvas.rs`). No Vello. No lasso support.

## Pinned contract
- `pub struct DrawCanvasPart` (gpui entity: `Render + Focusable + EventEmitter<DrawCanvasEvent>`)
- `pub fn new(doc: CanvasDoc, editable: bool, cx: &mut Context<Self>) -> Self`
- `pub fn doc(&self) -> &CanvasDoc`
- `pub fn set_editable(&mut self, bool)`
- `pub enum DrawCanvasEvent { Changed }`
- Tools: Pen, Rect, Ellipse, Line, Arrow, Select. Plus colours, stroke width, undo/redo, pan/zoom, dot grid, live drag preview, and one gesture = one undo entry.
- Pure helper for tests: `pub fn gesture_to_shape(tool: DrawTool, start: Pt, end: Pt, path: &[Pt]) -> Option<ShapeKind>`. A zero-size rect/ellipse gives `None`.

## File-level changes
- `crates/emaki-gpui/src/kit/draw_canvas.rs` only, replacing the placeholder. Split into `kit/draw_canvas/toolbar.rs` if it nears 1000 lines (declare it from `draw_canvas.rs`).

## Patterns to imitate
- The existing logic in `crates/emaki-gpui/src/draw_canvas.rs:DrawCanvasView` (port the behaviour, replacing `Button` with `kit::widgets::button`/`toggle_button`); `gpui-pre-0.3.14/examples/painting.rs` (`PathBuilder`).

## Pitfalls
- Coordinates go through `CanvasCamera::screen_to_world`/`world_to_screen`; hit-test in world space.
- Read-only mode (`editable == false`) must ignore pointer edits but still allow pan/zoom.
- Commit exactly one `add_shape` per completed gesture; no intermediate shapes during drag.
- Do not import `gpui_component`.

## Tests (input → expected)
- `gesture_to_shape(Rect, (0,0), (10,5), [])` → Rect bbox (0,0)-(10,5). Same start and end → `None`. Pen with fewer than 2 points → `None`.
- A pure undo grouping check through `CanvasDoc`: one gesture → one undo restores the prior shape count.

## Verification (each must exit 0)
- `mise run check-gpui`
- `mise x -- cargo nextest run -p emaki-gpui -E 'test(/kit::draw_canvas/)'`
- `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/draw_canvas.rs` (plus any `kit/draw_canvas/*.rs`) → no diff (blocking).
- `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings` → **advisory**. It blocks only on diagnostics in this plan's own writePaths. Diagnostics in other files are recorded as sibling drift and are not edited. The serial post-wave gate enforces the crate-wide result.
- `grep -n gpui_component crates/emaki-gpui/src/kit/draw_canvas.rs` → no output (grep exits 1).

## Done criteria
- Pinned API present. Tests pass. No `gpui_component` in the kit file. The progress log has hashes.

## Progress Log
(worker appends here)

- 2026-11-30: Implemented the pinned part and gesture helper with tools, editable gating, middle-button pan, zoom, preview, focus and change events. Focused nextest: 1 passed; check-gpui, scoped rustfmt and no-component check passed. Legacy canvas SHA-256 remains `323248800cf452c2b7b80ea046e1229f4505b5cf9d903db265b19bd21f3f7827`; kit source SHA-256 `3f0fad5dc6c9558617ac3ab512d0b11bf3606f4483762de90054331383f63252`. Logs and pre-hashes: `tmp/gpui-port-20261130/gpui-port-09-draw-canvas-part/`.
- Shared-tree clippy found a sibling `kit/layout.rs:84` diagnostic; workspace `mise run verify` stopped on formatting in sibling `emaki-core/src/rich/persist.rs`. Both require serial reconciliation; neither file is owned by this plan. Formal review and final integration remain downstream.
- Continuation: workspace formatting passed, but `mise run verify` and advisory GPUI clippy both stopped on the sibling `kit/layout.rs:84` collapsible-if diagnostic. Fresh logs: `continuation-verify.log`, `continuation-clippy.log`. The plan-owned canvas and legacy hashes remain unchanged; serial reconciliation must repair the sibling diagnostic and rerun the workspace gate.

- 2026-11-30 operator reconciliation after session-994: the sibling `kit/layout.rs:84` clippy diagnostic was fixed by plan 07 continuation 1. The combined working tree now passes `mise run verify` (fmt-check, workspace clippy -D warnings, 33/33 nextest) and `mise run formal:verify`. This plan's implementation is complete; only its formal test-integrity/adversarial review remains.
