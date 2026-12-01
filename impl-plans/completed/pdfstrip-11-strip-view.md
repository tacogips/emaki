# pdfstrip-11-strip-view (TASK-STRIP-002/003)

- **planId**: `pdfstrip-11-strip-view` · **planPath**: `impl-plans/active/pdfstrip-11-strip-view.md` · **Wave** 4 · **dependsOn**: `pdfstrip-04-strip-core`, `pdfstrip-10-strip-helpers`
- **Design**: design-carousel-strip.md §6.1–§6.5 (construction, virtualization, tiers + `set_visible` wiring hook, splitter and transitions, spring, input, Overview).

## Intent & Context
Build `CarouselStripView`, a self-implemented gpui-pre view that hosts heterogeneous panes as `AnyView` on the strip. It drives `emaki_core::strip` through one mutation path, and uses plan 10's helpers for every piece of math.

## Non-goals
- No reducer changes and no new math (put any missing helper logic in your files only as thin glue).
- No PDF knowledge: tier notification goes through `on_visibility`.
- No demo wiring (plan 15). No `kit/mod.rs` re-exports (plan 15).

## File-level changes and contract
- `crates/emaki-gpui/src/kit/carousel_strip.rs`: keep `pub mod overview; pub mod spring; pub mod stack; pub mod tiers;` and add `mod input; mod view;` plus these public items:
  - `pub enum PaneKind { CodeEditor, DocumentView, RichEditor, PdfReader, PdfCatalog, PageImages, DrawCanvas, Custom }`
  - `pub struct StripConfig { pub gap: u64, pub min_col_w: u64, pub center_mode: CenterMode, pub snap: SnapMode, pub overscan_cols: usize }`, `pub enum SnapMode { Free, SnapToColumn }` (default SnapToColumn)
  - `pub struct StripPaneEntry { pub kind: PaneKind, pub title: SharedString, pub view: AnyView, pub on_visibility: Option<Box<dyn Fn(VisibilityTier, &mut Window, &mut App)>> }`
  - `pub enum CarouselStripEvent { Strip(StripEvent) }`
  - `actions!(carousel_strip, [FocusLeft, FocusRight, FocusPaneUp, FocusPaneDown, MoveColumnLeft, MoveColumnRight, CycleColumnWidth, ToggleMaximizeColumn, ConsumeIntoColumn, ExpelFromColumn, ToggleOverview])`
  - `pub fn bind_default_keys(cx: &mut App)`, using the bindings listed in design §6.4 in key context `CarouselStrip`
- `crates/emaki-gpui/src/kit/carousel_strip/view.rs`:
  - `CarouselStripView` with `new(config, cx)`, `add_pane(entry, width, window, cx) -> PaneId`, `remove_pane(id, window, cx)`, `dispatch(cmd, window, cx)`, `state()`.
  - `impl Render`, `Focusable`, `EventEmitter<CarouselStripEvent>`.
  - Render:
    - mount only the visible + overscan columns;
    - position columns absolutely at `col_left − round(visual_cam)`;
    - stack panes with the weighted heights and a 4 px divider that is draggable (row-resize cursor, `drag_divider`);
    - draw the active-pane accent border and the focused-column header;
    - run pane-bounds transitions with `transition_set` + `interpolate_rect` over 180 ms;
    - run the spring;
    - call `request_animation_frame` only while a transition or the spring is active.
  - After layout, compute `column_tiers` → `tier_changes` and call each pane's `on_visibility` **once per change**.
- `crates/emaki-gpui/src/kit/carousel_strip/input.rs`:
  - Action handlers → `dispatch`.
  - A `ScrollWheelEvent` in the bubble phase on the container drives `wheel_axis`:
    - Normal mode: pan `visual_cam` (clamped). On `TouchPhase::Ended`, or after 150 ms idle for non-touch devices, `Free` commits `SetCameraX` and `SnapToColumn` dispatches `FocusColumn(snap_target)`.
    - Overview mode: pan `overview_cam` only.
  - Lasso suppression: track the left button with `capture_any_mouse_down` and a capture-phase mouse-up, and ignore pans while it is held.
  - Pinch: a cumulative scale < 0.85 enters Overview at 45%; > 1.15 leaves it.
  - Overview mode:
    - render using `overview_geometry`;
    - click a column → `click_exit_commands(i)` in order, then retarget the spring from `exit_spring_start`;
    - drag a header past half a neighbour's display width → `FocusColumn` then `SwapColumns`.

## Patterns to imitate
- `crates/emaki-gpui/src/kit/lasso_overlay.rs` (mouse listeners, canvas painting).
- `crates/emaki-gpui/src/kit/code_editor.rs` (actions and key context).
- gpui-pre `examples/` animation frames (reference only).

## Pitfalls
- The reducer always receives the Normal viewport width in px.
- Offscreen panes keep their `Entity`: do not drop `AnyView`s on unmount.
- `on_visibility` must fire for Offscreen even though the pane is no longer rendered. Compute the tiers in the strip, not in the pane.
- Exit order is ToggleOverview first, then FocusColumn.
- The bubble phase lets inner panes consume horizontal scroll first.
- Do not depend on `emaki-pdf-*`.

## Tests (headless, pure glue only)
- `view` glue that maps `StripEvent`s and tiers: add a pure function `notify_plan(prev_tiers, state, vw, cam, overscan) -> Vec<(PaneId, VisibilityTier)>` in `view.rs` and test it. A pane going Offscreen → one notification; a repeat frame → none.
- Action → command mapping table test (`FocusLeft` → `FocusStep(-1)`, …).

## Acceptance Criteria
1. `mise run check-gpui` exits 0.
2. `mise x -- cargo nextest run -p emaki-gpui carousel_strip` passes.
3. Every file is under 1000 lines.
4. No `emaki_pdf` imports in `kit/carousel_strip*` (`rg -n emaki_pdf crates/emaki-gpui/src/kit/carousel_strip*` prints nothing).

## Verification
These are the commands above. Record the exit codes and test counts.

## Progress log
`impl-plans/progress/pdfstrip-11-strip-view.md`

## Amendment 2026-11-30 (blocked-wave-scope-or-contract, round 1)
- **Blocker:** wave-007, `implementation-dependency`. The worker read `pdfstrip-10-strip-helpers` as not admitted.
- **Decision:** there is no scope or path change. `pdfstrip-10-strip-helpers` is an **accepted dependency**. The wave-006 integration review accepted it after test-integrity and adversarial review (comm-026244). Its accepted hashes are recorded in `tmp/pdfstrip-20261130/pdfstrip-10-strip-helpers/hashes-redispatch.txt`:
  - overview 6ec006d5…
  - spring 54e84c23…
  - stack c8718b5f…
  - tiers 19cdc7f1…

  The wave-007 dispatch item for this plan already lists it in `acceptedPlanIds`, so both `dependsOn` entries are satisfied.
- **Resume:**
  - Implement this plan exactly as written above.
  - Consume the plan 10 helpers read-only, through the `overview`, `spring`, `stack` and `tiers` submodules.
  - Do not edit those four files. Record any need for changes under `## Needs reconciliation`.
- **Build output:** cargo/mise build output goes to the gitignored `target/` (or an external `/tmp` `CARGO_TARGET_DIR`). The repo-local CARGO_HOME and sccache are tool caches, not writePaths. This applies to this plan, as it does to every accepted plan.

## Implementation status 2026-11-30

Implemented; plan-scoped verification and workspace verification pass. See `impl-plans/progress/pdfstrip-11-strip-view.md`. Formal reviews and native observation remain downstream.
