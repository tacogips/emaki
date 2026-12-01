# strippan-03-gesture-placement — Fractional placement, basis conversion, hit helpers and replay validity

- **planId**: `strippan-03-gesture-placement` · **wave**: 2 · **dependsOn**: `strippan-01-config-contract`
- **Design**: `design-docs/specs/design-carousel-strip.md`:
  - §6.6 *Fractional display placement*, including the camera-independent basis and the cache boundary at mode changes;
  - *Replay validity*, including `origin` and the sticky `placement_moved`;
  - Eligibility rule 2 (`hits_chrome`);
  - Required pure tests 11 and 13.
- **writePaths**:
  - `crates/emaki-gpui/src/kit/carousel_strip/gesture/placement.rs` (replaces the plan-01 placeholder)
  - `crates/emaki-gpui/src/kit/carousel_strip/gesture/placement/tests.rs` (new)
  - `impl-plans/progress/strippan-03-gesture-placement.md`

## Intent and context
Making 1:1 tracking visible needs an unrounded camera offset applied once, after transition interpolation, in a camera-independent basis that survives Normal↔Overview switches. Click replay must not retarget. Both are pure geometry, implemented here and consumed by `view.rs` in plan 05.

## Pinned API (`pub` in `placement.rs`)
- `pub type Pos = (f32, f32);`
- `pub fn normal_display_x(basis_x: f32, camera_pos: f32) -> f32`, which returns `basis_x − camera_pos`.
- `pub fn overview_basis_x(geom_x: f32, overview_cam: u64, zoom_pct: u32) -> f32`, which returns `geom_x + overview_cam·z` with `z = zoom_pct/100`. `geom_x` is `overview_geometry(..).columns[i].0`.
- `pub fn overview_display_x(basis_x: f32, overview_pos: f32, zoom_pct: u32) -> f32`, which returns `basis_x − overview_pos·z`. This applies the full camera displacement.
- `#[derive(Clone, Copy, Debug, PartialEq, Eq)] pub enum BasisMode { Normal, Overview { zoom_pct: u32 } }`.
- `pub fn convert_basis(rect: RectF, from: BasisMode, to: BasisMode) -> RectF`:
  - Normal → Overview(z): `x·z`, `w·z`;
  - Overview(z) → Normal: `x/z`, `w/z`;
  - Overview(z1) → Overview(z2): through Normal;
  - same mode: identity;
  - `y` and `h` are unchanged.
- `pub fn pane_at(pos: Pos, rects: &[(PaneId, RectF)]) -> Option<PaneId>`: the first rect containing `pos`, half-open `[x, x+w) × [y, y+h)`.
- `pub fn hits_chrome(pos: Pos, rects: &[RectF]) -> bool`: half-open containment in any rect.
- `#[derive(Clone, Debug, PartialEq)] pub struct PlacementSnapshot { pub mode: BasisMode, pub camera: f32, pub viewport: (f32, f32), pub origin: Pos, pub layout_epoch: u64, pub target: Option<PaneId>, pub animating: bool }`. `camera` is `camera.position` in Normal and `overview_pos` in Overview.
- `pub fn click_still_valid(press: &PlacementSnapshot, release: &PlacementSnapshot, placement_moved: bool, press_pos: Pos, release_pos: Pos, rects_at_release: &[(PaneId, RectF)]) -> bool`. It is true iff all of the following hold:
  1. mode, viewport, origin and layout_epoch are equal;
  2. `!press.animating && !placement_moved`;
  3. the camera is exactly equal (`==`, not a tolerance);
  4. `press.target.is_some()`, and `pane_at(press_pos, rects) == press.target`, and `pane_at(release_pos, rects) == press.target`.
- `pub fn placement_moved_step(prev: bool, snapshot: &PlacementSnapshot, now: &PlacementSnapshot, transition_active: bool, spring_unsettled: bool, gliding: bool) -> bool`. It returns `prev || transition_active || spring_unsettled || gliding || now.layout_epoch != snapshot.layout_epoch || now.origin != snapshot.origin`. The flag is sticky, so an origin that returns to its press value stays `true`.

`RectF` is `super::super::stack::RectF` (`stack.rs:7–8`). `PaneId` is `emaki_core::strip::PaneId`. Imitate the pure-helper style of `overview.rs:overview_geometry`/`initial_overview_cam`. Tests go in `#[cfg(test)] mod tests;` → `placement/tests.rs`.

## Pitfalls
- Never subtract only `frac(overview_pos)`. That was the Revision 3 bug (PAN-DESIGN-02). The basis already has the integer camera added back, so display subtracts the full `overview_pos·z`.
- `convert_basis` must be exact linear scaling. Do not re-derive from columns.
- Strict `==` on the camera in rule 3 is intentional.
- No GPUI types, and no `StripState` mutation.

## Non-goals and must-not
- Do not edit `overview.rs`, `stack.rs`, `view.rs` or `gesture.rs`. Do not add a dependency on `machine.rs`.

## Tests (`placement/tests.rs`)
- *Normal regression*: from camera 104, four successive leftward 0.25 px moves (camera += 0.25) → `normal_display_x(col_left, cam)` decreases by exactly 0.25 each step.
- *Overview 45% static*: state with three `Fixed(600)` columns, gap 0, vw 1200, `overview_pos = 104`. For each step:
  - `g = overview_geometry(state, 1200, 45, floor(pos))`;
  - basis = `overview_basis_x(g.columns[i].0, floor(pos), 45)`;
  - display = `overview_display_x(basis, pos, 45)`.

  Four moves of 0.25 display px (pos += 0.25/0.45) each change display x by 0.25 ± 1e-4, including across the 104→105 floor boundary.
- *Overview 45% interpolated*: build two endpoint rects in the basis at `overview_cam = 104`, interpolate with `stack::interpolate_rect` at a fixed progress, then place with `overview_display_x` for camera 104 and then 105.
  - The display shift is exactly 0.45 (±1e-4). In the reviewer's numbers, a display x of 436.95 becomes 436.50.
  - The four 0.25 display-px steps each move the interpolated pane by 0.25 ± 1e-4.
- *Mode switch, both directions*:
  - Normal basis x 1100 → `convert_basis` to Overview 45 → 495; with `overview_pos = 267` the display is 374.85 ± 1e-3, which equals `(1100 − 267)·0.45`;
  - Overview 45 basis 495 → Normal → 1100; with camera 1000 the display is 100;
  - `y` and `h` are unchanged; same-mode conversion is identity.
- *pane_at / hits_chrome*: half-open edges (x = right edge → not contained); no rect → `None`/false.
- *Replay validity (test 13)*:
  - a stable snapshot pair over one pane → true;
  - each of the following → false:
    - a mode change;
    - a `layout_epoch` bump;
    - any camera change (for example +0.25);
    - `animating` at press;
    - `placement_moved = true`;
    - a viewport change;
    - an origin change of 20 px with the same size, camera, epoch and PaneId (host translation);
    - `pane_at` differing at the press position or at the release position;
  - width-transition case: rects at release with the A/B boundary at 412.8 and the press at x = 500, while `press.target = A` → false.
- *Sticky placement_moved*: the origin moves by 20 and then returns to the press value → `placement_moved_step` stays `true`. A stable frame with no animation → `false`.
- `overview_geometry` still gives a `1/1` display width of 540 at vw 1200 and 45% (regression only; it is not modified).

## Acceptance criteria
- The pinned API exists exactly. All tests above pass. The files are under 1000 lines. `placement.rs` contains no `use gpui`.

## Verification (each must exit 0)
- `mise run check-gpui`.
- `mise x -- cargo nextest run -p emaki-gpui -E 'test(/gesture::placement/)'`, showing that all of this plan's tests pass. Record the count.
- `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/carousel_strip/gesture/placement.rs crates/emaki-gpui/src/kit/carousel_strip/gesture/placement/tests.rs`.
- `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings`, with no warnings in this plan's files.
- `grep -c "use gpui" crates/emaki-gpui/src/kit/carousel_strip/gesture/placement.rs` = 0.

## Done criteria
All commands above exit 0 and the progress log ends with `STATUS: done`.
