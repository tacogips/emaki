# pdfstrip-10-strip-helpers

- **planId**: `pdfstrip-10-strip-helpers` · **planPath**: `impl-plans/active/pdfstrip-10-strip-helpers.md` · **Wave** 3 · **dependsOn**: `pdfstrip-01-workspace-scaffold`, `pdfstrip-04-strip-core`
- **Design**: design-carousel-strip.md §6.2 (tiers, stack splitter, pane transitions), §6.3 (spring), §6.4 (snap), §6.5 (Overview geometry, regressions).

## Intent & Context
Implement all view-side strip math as pure, display-free helpers, so that plan 11 only wires GPUI. These helpers use f32 and are tested only. They never feed the reducer.

## Non-goals
- No GPUI rendering or entities.
- No reducer changes.
- No edits to `carousel_strip.rs` (plan 11 owns it; plan 01 declared the four modules).

## File-level changes and pinned contract
- `crates/emaki-gpui/src/kit/carousel_strip/spring.rs`: `pub struct SpringCamera { pub position: f32, pub velocity: f32, pub target: f32 }`.
  - `OMEGA = 28.0`.
  - `step(&mut self, dt: f32)`: clamp `dt` to ≤ 1/30, then integrate `a = ω²(target−x) − 2ω v`.
  - `is_settled()`: `|target−x| < 0.5 && |v| < 5`. When settled, snap to the target.
  - `retarget(t)` and `set_position(x)` (a gesture override zeroes the velocity).
- `crates/emaki-gpui/src/kit/carousel_strip/overview.rs`:
  - `pub struct OverviewGeometry { pub extent: u64, pub columns: Vec<(f32 /*display_x*/, f32 /*display_w*/)>, pub visible: Vec<usize> }`
  - `overview_geometry(state: &StripState, vw: u64, zoom_pct: u32, overview_cam: u64) -> OverviewGeometry`:
    - `E = vw*100/zoom_pct`
    - widths and lefts come from emaki-core `col_width`/`col_left` with the **Normal** `vw`
    - `display = (left − cam) × z`
    - `visible = visible_columns(.., cam, cam+E)`
  - `initial_overview_cam(camera_x, vw, extent, strip_width) -> u64` (saturating clamp of `camera_x − (E−vw)/2`)
  - `clamp_overview_cam`, and `exit_spring_start(overview_cam, vw, extent) -> f32` (`overview_cam + (E−vw)/2`)
  - `click_exit_commands(i) -> [StripCommand; 2]` = `[ToggleOverview{..}, FocusColumn(i)]`
- `crates/emaki-gpui/src/kit/carousel_strip/stack.rs`:
  - `MIN_PANE_H = 80.0`, `DIVIDER = 4.0`
  - `stack_heights(weights: &[f32], h: f32) -> Vec<f32>`: equal heights when `h` cannot satisfy the minimum
  - `drag_divider(weights, k, dy, h) -> Vec<f32>`: preserves the pair total, clamps both panes to ≥ min, and leaves other weights unchanged
  - `join_weight(column_weights) -> f32` (the mean)
  - `interpolate_rect(from: RectF, to: RectF, t: f32) -> RectF` with ease-out cubic; `pub struct RectF { x, y, w, h }`
  - `TRANSITION_MS = 180`
  - `transition_set(prev: &HashMap<PaneId, RectF>, next: &HashMap<PaneId, RectF>) -> Vec<(PaneId, RectF, RectF)>` (panes whose rect changed; new panes with no previous rect are excluded)
- `crates/emaki-gpui/src/kit/carousel_strip/tiers.rs`:
  - `pub enum VisibilityTier { Active, Overscan, Offscreen }`
  - `column_tiers(state, vw, cam, overscan_cols) -> Vec<VisibilityTier>`: Active intersects `[cam, cam+vw)`; Overscan is within the widest adjacent `overscan_cols` columns
  - `tier_changes(prev: &HashMap<PaneId, VisibilityTier>, next) -> Vec<(PaneId, VisibilityTier)>` (exactly one entry per change)
  - `snap_target(state, vw, visual_cam: f32) -> usize` (the column whose centre is nearest the viewport centre)
  - `wheel_axis(dx, dy, shift: bool, line_delta: bool) -> Option<f32>` (line delta × 40; `|dx|>|dy|` or shift)

## Patterns to imitate
- `crates/emaki-gpui/src/kit/rich_editor/row_geometry.rs` (pure helper module with tests inside the kit).

## Pitfalls
- Overview widths use the Normal `vw`. Using the extent `E` re-introduces the 2666 px bug.
- Never pass Overview values to `StripState::apply`.
- Spring dt clamping prevents explosions on long frames.
- `drag_divider` must not change other panes' weights.

## Tests (`input → expected`)
- Overview at vw = 1200, zoom 45 → `extent == 2666`, and a `1/1` column displays at 540 ± 0.5.
- The click-exit sequence applied to a `StripState` with three `Fixed(600)` columns, gap 0, `camera_x = 0` → final `camera_x == 600`, and column 2 lies within `[600, 1800)`.
- Spring: a 2000 px jump settles within 0.5 s at 60 fps; no overshoot beyond 0.5 px; stable with mixed dt (8 ms/33 ms/100 ms).
- Stack: `[1,1]` at h = 500 → equal heights. A drag of +100 → heights differ by about 200 and the total is preserved. A drag beyond the minimum → clamped at 80. `join_weight([1,3]) == 2`.
- `interpolate_rect(t=0) == from`, `(t=1) == to`, and it is monotone.
- `transition_set` for a consume with an unchanged camera → non-empty.
- `tier_changes`: Active → Offscreen gives exactly one change. `snap_target` → the nearest centre. `wheel_axis` vertical without shift → None.

## Acceptance Criteria
1. `mise run check-gpui` exits 0.
2. `mise x -- cargo nextest run -p emaki-gpui carousel_strip` passes.
3. The helper files are under 1000 lines, with no `gpui` imports except `Pixels`, which may be avoided entirely.

## Verification
These are the commands above. Record the exit codes and test counts.

## Progress log
`impl-plans/progress/pdfstrip-10-strip-helpers.md`

- Implementation prepared; acceptance pending scoped test and review (see progress log).
- W4 scoped check and 5 regression tests pass; workspace verification awaits sibling formatting and formal reviews remain pending (see progress log).
- W4-VERIFY-10 redispatch: all listed regressions confirmed; fresh scoped checks and workspace verify pass. Formal reviews remain pending (see progress log).
