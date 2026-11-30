# gpui-port-09-draw-canvas-part

- **planId**: `gpui-port-09-draw-canvas-part` · **planPath**: `impl-plans/active/gpui-port-09-draw-canvas-part.md`
- **Wave**: 1 (continuation session-995, **review-only**) · **dependsOn**: none (accepted dependency `gpui-port-04-gpui-kit-skeleton`). See "Continuation session-995 scope" below.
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

## Continuation session-995 scope (review-only, wave 1)
- **Intent**: `kit::draw_canvas::DrawCanvasPart` landed at 3b54ea2. The Progress Log shows only **1** focused test, but the two test bullets above need more. This run audits test integrity, adds the missing tests and fixes findings. The independent Opus review then records the decision.
- **Frozen contract (invariant)**: the pinned API above (`DrawCanvasPart::new(doc, editable, cx)`, `doc`, `set_editable`, `DrawCanvasEvent::Changed`, `gesture_to_shape`) must not change, because plans 12 and 13 embed it in wave 2. Do not edit the legacy `src/draw_canvas.rs` or `canvas.rs` (owned by plan 03).
- **Required tests** (each a named `#[test]` in `kit/draw_canvas.rs` or `kit/draw_canvas/*.rs`, no display):
  - `gesture_to_shape(Rect, (0,0), (10,5), [])` → `Some(Rect)` whose bbox equals (0,0)-(10,5). Reversed drag (10,5)→(0,0) → the same normalised bbox.
  - Same start and end for Rect and for Ellipse → `None`. Pen with 0 or 1 points → `None`. Pen with ≥2 points → `Some` with all points preserved in order.
  - Line and Arrow with distinct endpoints → `Some` with those endpoints. `Select` → `None` (no shape).
  - Undo grouping through `CanvasDoc`: one completed gesture → shape count +1; one undo → the count is back to its prior value; redo → +1 again.
  - Read-only gating, through a pure helper if needed (e.g. `fn accepts_edit(editable: bool, tool) -> bool`; a private helper is fine): `editable == false` rejects shape-creating tools, and pan/zoom are still accepted.
  - Camera: a `screen_to_world` → `world_to_screen` round trip at a non-default zoom and pan returns the original point within 1e-6. Tests must use the camera's own functions; do not reimplement the formula in the test.
- Each assertion checks concrete values, not `is_some()` alone.
- **Verification (each must exit 0; logs under `tmp/gpui-port-20261130/gpui-port-09-draw-canvas-part/s995-*.log`)**: `mise run check-gpui`; `mise x -- cargo nextest run -p emaki-gpui -E 'test(/kit::draw_canvas/)'` (≥ 7 tests pass; record the count); `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/draw_canvas.rs` (plus `kit/draw_canvas/*.rs` if any); `grep -n gpui_component crates/emaki-gpui/src/kit/draw_canvas.rs` → exit 1; `wc -l` of the kit files → each < 1000.
- **Done**: the required tests exist and pass, the public API is unchanged, and the Progress Log has pre/post hashes and the audit result.

## Progress Log
(worker appends here)

- 2026-11-30: Implemented the pinned part and gesture helper with tools, editable gating, middle-button pan, zoom, preview, focus and change events. Focused nextest: 1 passed; check-gpui, scoped rustfmt and no-component check passed. Legacy canvas SHA-256 remains `323248800cf452c2b7b80ea046e1229f4505b5cf9d903db265b19bd21f3f7827`; kit source SHA-256 `3f0fad5dc6c9558617ac3ab512d0b11bf3606f4483762de90054331383f63252`. Logs and pre-hashes: `tmp/gpui-port-20261130/gpui-port-09-draw-canvas-part/`.
- Shared-tree clippy found a sibling `kit/layout.rs:84` diagnostic; workspace `mise run verify` stopped on formatting in sibling `emaki-core/src/rich/persist.rs`. Both require serial reconciliation; neither file is owned by this plan. Formal review and final integration remain downstream.
- Continuation: workspace formatting passed, but `mise run verify` and advisory GPUI clippy both stopped on the sibling `kit/layout.rs:84` collapsible-if diagnostic. Fresh logs: `continuation-verify.log`, `continuation-clippy.log`. The plan-owned canvas and legacy hashes remain unchanged; serial reconciliation must repair the sibling diagnostic and rerun the workspace gate.

- 2026-11-30 operator reconciliation after session-994: the sibling `kit/layout.rs:84` clippy diagnostic was fixed by plan 07 continuation 1. The combined working tree now passes `mise run verify` (fmt-check, workspace clippy -D warnings, 33/33 nextest) and `mise run formal:verify`. This plan's implementation is complete; only its formal test-integrity/adversarial review remains.

- Session-995 continuation audit found the single existing test insufficient. Added nine concrete gesture, undo/redo, read-only action and camera tests, with the private action policy used by the event handlers; the public API is unchanged. Pre/post kit SHA-256: `3f0fad5dc6c9558617ac3ab512d0b11bf3606f4483762de90054331383f63252` / `6df9730601b4e9cb68705b7064b6c67bfae772c95480ed76a468d6b8e2043ad3`; legacy SHA-256 remains `323248800cf452c2b7b80ea046e1229f4505b5cf9d903db265b19bd21f3f7827`. Scoped rustfmt, no-component and 524-line checks pass. Check-gpui, focused nextest and advisory clippy currently fail before tests compile due to sibling `emaki-core/src/protocol.rs` referencing missing `protocol/wire.rs` and `UserEvent::Input`; rerun after sibling reconciliation. Complete `s995-*.log` evidence and intentions are in this plan's evidence directory. Formal review remains downstream.

- Session-995 continuation 2: the prior protocol compilation blocker cleared. On the current shared tree, check-gpui, scoped rustfmt, no-component, advisory GPUI clippy and all 9 focused canvas tests pass; kit source SHA-256 remains `6df9730601b4e9cb68705b7064b6c67bfae772c95480ed76a468d6b8e2043ad3` and legacy source remains `323248800cf452c2b7b80ea046e1229f4505b5cf9d903db265b19bd21f3f7827` (524 lines in kit source). The combined-tree `mise run verify` stopped at formatting of sibling `crates/emaki-core/src/protocol/tests.rs`; serial reconciliation must rerun it. Complete `cont2-*.log` evidence is in the plan evidence directory. Independent review remains downstream.

- Session-995 continuation 3: sibling formatting cleared; `mise run verify` passed fmt, workspace clippy and 65/65 tests on the shared tree (`cont3-verify.log`). Kit and legacy hashes remain unchanged (`cont3-hashes.log`), matching the focused test evidence. Independent review and the serial post-wave gate remain downstream.
