# strippan-02-gesture-machine — Pure drag-pan state machine, velocity, glide and release ownership

- **planId**: `strippan-02-gesture-machine` · **wave**: 2 · **dependsOn**: `strippan-01-config-contract`
- **Design**: `design-docs/specs/design-carousel-strip.md` §6.6:
  - Trigger matching; Eligibility;
  - Release ownership; Concurrent buttons;
  - State machine; 1:1 natural mapping;
  - Velocity estimate; Momentum glide;
  - Release outcome; Cancel; Interruptions;
  - GPUI adaptation: the claim gate decision and the down-listener order;
  - Required pure tests 1–10, 12, 14 and 15.
- **writePaths**:
  - `crates/emaki-gpui/src/kit/carousel_strip/gesture/machine.rs` (replaces the plan-01 placeholder)
  - `crates/emaki-gpui/src/kit/carousel_strip/gesture/machine/tests.rs` (new)
  - `impl-plans/progress/strippan-02-gesture-machine.md`

## Intent and context
All gesture decisions must be pure and display-free so they can be unit-tested; `view.rs` (plan 05) only forwards events. This plan implements every decision that does not need geometry of the rendered frame. Placement and replay validity belong to plan 03 and arrive here as plain `bool` inputs.

## Pinned API (`pub` items in `machine.rs`; plan 05 calls exactly these)
- **Constants**:
  - `GLIDE_DECAY: f32 = 4.0`
  - `VELOCITY_WINDOW_S: f32 = 0.100`
  - `PAUSE_S: f32 = 0.050`
  - `MAX_SPEED: f32 = 8000.0`
  - `MIN_SPEED: f32 = 50.0`
  - `MAX_SAMPLES: usize = 16`
  - `MAX_DT: f32 = 1.0 / 30.0`
  - `SETTLE_TRAVEL: f32 = 0.25`
- `pub type Pos = (f32, f32);` These are window logical px.
- `pub fn match_trigger(triggers: &[PanTrigger], button: Option<PanButton>, mods: PanModifiers) -> Option<PanTrigger>`. It returns the **first** trigger whose button is equal and whose four modifier flags are all exactly equal. `None` for an unknown button (`None`) or an empty list.
- `pub fn press_eligible(other_button_down: bool, on_chrome: bool, gesture_active: bool) -> bool`. True iff all three are false. `gesture_active` means `Pending` or `Panning`.
- `pub fn claim_gate(over_strip: bool, on_chrome: bool, eligible: bool, matched: bool) -> bool`. Returns `over_strip && !on_chrome && eligible && matched`.
- `#[derive(Clone, Copy, Debug, PartialEq)] pub struct PanAxis { pub cam_now: f32, pub scale: f32, pub max: f32 }`.
  - Normal: `scale 1`, `max = strip_width − vw`.
  - Overview: `scale = 100/zoom_pct`, `max = strip_width − E`.
  - The view supplies it at each call.
- `#[derive(Clone, Copy, Debug, PartialEq)] pub enum PanOutcome { Pass, Claim, SetVisual(f32), ReplayClick, DropClick, StartGlide, CommitSnap { projected_rest: f32 }, Settle(f32), None }`. `CommitSnap` carries the projected rest; the view maps it to a column with the existing `tiers::snap_target(state, vw, projected_rest)`. Do **not** import `StripState` here.
- `#[derive(Clone, Copy, Debug, PartialEq, Eq)] pub enum Phase { Idle, Pending, Panning, Gliding }`.
- `#[derive(Clone, Copy, Debug, PartialEq)] pub struct Glide { pub pos: f32, pub vel: f32, pub min: f32, pub max: f32 }`, with:
  - `pub fn projected_rest(&self) -> f32`
  - `pub fn step(&mut self, dt: f32) -> Option<f32>`, which returns `Some(rest)` exactly once, when it settles.
- `pub fn estimate_velocity(samples: &[(f32, f32)], t_release: f32) -> f32`. Samples are `(t_seconds, cam)` move samples only.
- `pub struct DragPan` (private fields), with these methods:
  - `new(threshold: f32) -> Self` (`Idle`);
  - `phase(&self) -> Phase`;
  - `trigger_button(&self) -> Option<PanButton>`;
  - `begin(&mut self, trigger: PanTrigger, press_pos: Pos) -> PanOutcome`: `Idle` → `Pending`, returns `Claim`. Call it only after the claim gate.
  - `move_to(&mut self, pos: Pos, t: f32, axis: PanAxis) -> PanOutcome`;
  - `release(&mut self, button: Option<PanButton>, pos: Pos, t: f32, axis: PanAxis, release: PanRelease, up_out: bool, click_valid: bool) -> PanOutcome`;
  - `observe_down(&mut self, button: Option<PanButton>, over_strip: bool) -> PanOutcome`;
  - `cancel(&mut self) -> PanOutcome`;
  - `deactivate(&mut self) -> PanOutcome` (identical to `cancel`);
  - `step_glide(&mut self, dt: f32) -> PanOutcome`: `SetVisual(pos)` while gliding, `Settle(pos)` once when the glide settles;
  - `abandon_glide_for_wheel(&mut self) -> Option<f32>`: if `Gliding`, it goes to `Idle` **without** a commit and returns the current position.
- `#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)] pub struct UpOwnership { pub owned: Option<PanButton> }`, with:
  - `claim(&mut self, b: PanButton)`;
  - `on_down(&mut self, b: Option<PanButton>)`, which clears `owned` if equal;
  - `on_move(&mut self, no_button_pressed: bool)`, which clears `owned` if true;
  - `on_up(&mut self, b: Option<PanButton>, replaying: bool) -> bool`. It returns true (stop) iff `!replaying && owned == b`, and then clears `owned`.

Imitate the style of `crates/emaki-gpui/src/kit/carousel_strip/spring.rs:SpringCamera` (plain `pub` struct, `f32` math, small methods) and the `#[cfg(test)]` table style of `tiers.rs:tests::tiers_snap_and_wheel`. Declare the tests as `#[cfg(test)] mod tests;` at the bottom of `machine.rs`, with the body in `machine/tests.rs`.

## Semantics that a careless implementation gets wrong
- **Mapping**: `cam = clamp(anchor_cam + (anchor_x − x)·scale, 0, max)`. It is computed from the anchor, never by accumulating deltas. When the raw value clamps, reset the anchor to `(x, clamped)`. Only x pans.
- **Threshold crossing**: Euclidean `dist(pos, press_pos) >= threshold`.
  - Rebase **at the crossing**: `anchor_x = press_pos.x`, `anchor_cam = axis.cam_now`. The scale and max also come from the `axis` at that moment, not from press time.
  - The first `SetVisual` therefore already includes the whole press-to-pointer distance.
  - A `Pending` move below the threshold returns `None`.
- **Samples**: only `move_to` while `Panning` appends `(t, cam)`, including the crossing move. Keep only samples within the last `VELOCITY_WINDOW_S`, at most `MAX_SAMPLES`. `release` **never** appends.
- **`estimate_velocity`**:
  - `v = (cam_last − cam_oldest)/(t_last − t_oldest)`;
  - `0` if there are fewer than 2 samples, the span is 0, or `t_release − t_last > PAUSE_S`;
  - clamp `|v| ≤ MAX_SPEED`; `|v| < MIN_SPEED` → 0.
- **`release` order**:
  1. A non-trigger button returns `Pass`.
  2. `up_out` returns the cancel outcome.
  3. From `Pending`:
     - distance `< threshold` → `ReplayClick` if `click_valid`, else `DropClick`; then `Idle`;
     - distance `≥ threshold` → rebase, then `cam` from the up position, then the release outcome with `v = 0` (no history).
  4. From `Panning`: compute `v` from history against `t` **first**, then set the final cam from the up position, then the release outcome.
  5. From `Idle`: `None`.
- **Release outcome**:
  - `PanRelease::Free` with `v ≠ 0` → `StartGlide`, with an internal `Glide { pos: cam, vel: v, min: 0, max }`;
  - `Free` with `v = 0` → `Settle(cam)`;
  - `SnapToColumn` → `CommitSnap { projected_rest: clamp(cam + v/GLIDE_DECAY, 0, max) }`, and no glide;
  - the view decides that Overview never commits. In Overview the view always passes `PanRelease::Free`, so the machine needs no mode flag.
- **`Glide::step`**:
  - `dt = min(dt, MAX_DT)`;
  - `pos += vel·(1 − e^{−k·dt})/k`, then `vel *= e^{−k·dt}`;
  - if `pos` leaves `[min, max]`, clamp it and set `vel = 0`;
  - settled when `vel == 0` or `|vel|/k < SETTLE_TRAVEL`; then set `pos = projected_rest()` and return `Some(pos)` once, with later calls returning `None`;
  - `projected_rest = clamp(pos + vel/k, min, max)`.
- **Cancel** (up-out, deactivate, missed release, other-button down):
  - `Pending` → `None` and `Idle` (no replay, nothing committed);
  - `Panning` → `Settle(cam)` **regardless of `PanRelease`**, never `CommitSnap`;
  - `Gliding` → `Settle(glide.pos)`;
  - `Idle` → `None`.
- **`observe_down`**:
  - `Pending`/`Panning` with any button other than the trigger button (including `None`) → the cancel outcome;
  - `Gliding` and `over_strip` → `Settle(glide.pos)` and `Idle`;
  - otherwise `Pass`.
  - It never claims.
- `UpOwnership` is independent of `DragPan`: cancelling the motion never clears `owned`.

## Non-goals and must-not
- No GPUI types; `machine.rs` imports only `super::super::{PanButton, PanModifiers, PanTrigger, PanRelease}` and `std`.
- No placement, hit-testing or replay-validity logic (plan 03).
- Do not touch `gesture.rs`, `placement.rs`, `view.rs` or `input.rs`.

## Tests (`machine/tests.rs`; situation → expected)
1. Natural sign: Normal, `cam_now 500`. A leftward drag of 100 → `SetVisual(600)`. A rightward drag of 100 → 400.
2. Threshold:
   - move 3.9 then release at the same point → `ReplayClick` (`click_valid = true`), `Idle`, no `Settle`;
   - a move of exactly 4 → `Panning` with the camera offset by the full distance;
   - release-only displacement (no crossing move): up at 3.9 → `ReplayClick`; up at exactly 4.0 → `Settle` and no replay; up at 6.0 → the same as at 4.0;
   - `SnapToColumn` with an up at ≥ threshold → `CommitSnap`;
   - reviewer's case: camera 200, down (100,100), move (102,100), up (110,100) → `Settle(190.0)`, no `ReplayClick`;
   - up-out from `Pending` at any distance → `None` and `Idle`.
3. Triggers:
   - the defaults (built as in plan 01) match plain Right and Alt+Left;
   - they reject plain Left, Cmd(platform)+Right and Alt+Shift+Left;
   - `[]` never matches; a button of `None` never matches;
   - a configured plain Middle or plain Left matches.
4. Clamp both ends: dragging past 0 and past `max` gives exactly 0 and exactly `max`; one px of reverse movement after a clamp moves the camera immediately by 1.
5. 1:1 tracking: 40 moves of 0.25 px equal one move of 10 px exactly (`==`), and the result is not at a column edge (for example start at 123.0).
6. Free glide:
   - travel is monotone;
   - exactly one `Settle`;
   - the pre-rounding settle is within 0.5 of the projected rest at release. `Glide{pos:200, vel:100}` stepped at 1/60 s settles at 225.0 ± 0.5;
   - `v = 0` → `Settle(release cam)` immediately;
   - a bound hit settles at the bound.
7. SnapToColumn: a fast flick → `CommitSnap { projected_rest }` with `projected_rest = clamp(cam + v/4, 0, max)`. Assert with `tiers::snap_target` on a 3×`Fixed(600)` state that the index differs from `snap_target(release cam)`.
8. Overview pan: scale `100/45` and `max = strip_width − E` bound the camera; a glide settles. The machine has no Overview commit, so assert only the outcome values.
9. Cancel on up-out:
   - `Pending` → `None`;
   - `Panning` with `SnapToColumn` → `Settle(250.0)` (vw 600, `Fixed(600)` columns, cam 250), never `CommitSnap`;
   - `Gliding` → `Settle(pos)`.
10. Velocity:
    - samples `(0,200),(0.020,220)` with a stationary up at 0.080 → `v = 0`, `Settle(220.0)`, no `StartGlide`;
    - samples at 0, 0.010 and 0.020 with cam +10 each, and an up at 0.025 → `v = 1000`, `StartGlide`, glide starting at the up-position cam;
    - the cap is 8000; `|v| = 40` → 0.
12. Concurrency and ownership:
    - `press_eligible(true, …)` → false; `on_chrome` → false;
    - during `Panning`, a non-trigger release → `Pass`, and `observe_down(Some(Left), false)` → `Settle` once; a second `observe_down` → `Pass`;
    - trigger-first sequences driven through `DragPan` + `UpOwnership`. Right claimed (`claim`), then pan, then Left `on_down` + `observe_down` (cancel). Then:
      - Right up then Left up → `on_up(Right)` true, `on_up(Left)` false;
      - the reverse order → Left false, Right true;
      - in both orders exactly one `Settle`, no `ReplayClick`/`StartGlide`, and `owned` ends `None`;
    - the same with `over_strip = false` (second down outside the strip);
    - recovery: `on_move(true)` or `on_down(Some(Right))` clears `owned`, and a later `on_up(Right)` → false;
    - claim-gate table: `claim_gate(true, false, true, true)` → true; each single flipped input → false. The ordering `on_down` then `claim` leaves `owned == Some(b)`;
    - `on_up(_, replaying = true)` → false.
14. Rebase: `Pending`, then `axis.cam_now` changes from 0 to 300 before crossing → after the crossing the camera is `300 + distance`. A `Pending` gesture that crosses with an Overview `axis` (scale `100/45`, Overview max) uses that scale and bound.
15. Deactivation:
    - `Pending` → `deactivate()` → `None`; then `release(Right, press point, …, click_valid = true)` → `None` (it is `Idle`, so no `ReplayClick`), and `UpOwnership::on_up(Right)` → true;
    - `Panning` + `SnapToColumn` → `deactivate()` → exactly one `Settle`; a later release → `None`;
    - `Gliding` → `deactivate()` → `Settle(pos)` once;
    - after `deactivate`, `begin` claims again.

## Acceptance criteria
- Every pinned item exists with the exact signature above. Tests 1–10, 12, 14 and 15 exist and pass. Both files are under 1000 lines.
- `machine.rs` has no `use gpui`.

## Verification (each must exit 0)
- `mise run check-gpui`.
- `mise x -- cargo nextest run -p emaki-gpui -E 'test(/gesture::machine/)'`, showing that all of this plan's tests pass. Record the count.
- `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/carousel_strip/gesture/machine.rs crates/emaki-gpui/src/kit/carousel_strip/gesture/machine/tests.rs`.
- `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings`, showing no warnings in this plan's files. Report sibling-file warnings under *Needs reconciliation*.
- `grep -c "use gpui" crates/emaki-gpui/src/kit/carousel_strip/gesture/machine.rs` = 0.

## Done criteria
All commands above exit 0 and the progress log ends with `STATUS: done`.
