# strippan-05-view-integration — Wire drag-pan, placement and wheel direction into `CarouselStripView`

- **planId**: `strippan-05-view-integration` · **wave**: 3 · **dependsOn**: `strippan-02-gesture-machine`, `strippan-03-gesture-placement`
- **Design**: `design-docs/specs/design-carousel-strip.md` §6.2 (unrounded offset), §6.4 (wheel direction, lasso, wheel/gesture phases), §6.5 (`overview_pos`) and §6.6:
  - Eligibility; Release ownership; Concurrent buttons;
  - Event ownership; Click replay; Replay validity;
  - Fractional placement; Cache boundary at mode changes;
  - Cancel, including the deactivation edge; Interruptions 1–6;
  - GPUI adaptation, including the claim gate with the prepaint sentinel and the paint-phase listener.
- **writePaths**:
  - `crates/emaki-gpui/src/kit/carousel_strip/view.rs`
  - `crates/emaki-gpui/src/kit/carousel_strip/view/pan.rs` (new; declared from `view.rs` as `mod pan;`)
  - `crates/emaki-gpui/src/kit/carousel_strip/input.rs`
  - `impl-plans/progress/strippan-05-view-integration.md`

## Intent and context
The pure logic now exists in `gesture::machine` (plan 02) and `gesture::placement` (plan 03). This plan only adapts GPUI events and applies the outcomes, as the design requires. `view.rs` is 710 lines today and must end under 1000. Put all drag-pan event plumbing into the child module `view/pan.rs`. It is an `impl CarouselStripView { … }` block plus free helpers; a child module can read the parent's private fields. `view.rs` keeps rendering and dispatch.

## File-level changes

### `input.rs`
- Add `pub(super) fn wheel_delta(d: f32, direction: WheelDirection) -> f32`: `System` → `d`, `Inverted` → `−d`.
- Add a table test for both variants and ±d. Imitate `input.rs:tests::action_command_table`.

### `view.rs` (state and rendering)
1. **Fields**:
   - replace `overview_cam: u64` with `overview_pos: f32`, and derive `floor(overview_pos) as u64` wherever an integer camera is needed;
   - `drag: DragPan` (`DragPan::new(config.pan_threshold)`);
   - `owned_up: UpOwnership`;
   - `buttons_down: Vec<MouseButton>` or a small set;
   - `replaying: bool`;
   - `stored_down: Option<MouseDownEvent>`;
   - `press: Option<(PlacementSnapshot, Pos)>`, `placement_moved: bool`;
   - `layout_epoch: u64`;
   - `origin: Pos`;
   - `sentinel: Rc<RefCell<Option<Hitbox>>>`;
   - `basis_mode: BasisMode`;
   - `rendered_rects: Vec<(PaneId, RectF)>` and `chrome_rects: Vec<RectF>`, both window-space and from the last frame;
   - `activation_sub: Option<Subscription>`.
2. **Dispatch split** (Interruptions 5 and 6). Rename the body of `dispatch` (`view.rs:146–184`) into a private `apply_command(cmd, window, cx)`, which increments `layout_epoch` when `apply` returns any event. Public `dispatch` first ends a `Panning`/`Gliding` gesture through `drag.cancel()` and applies the outcome via `apply_command` (`Settle` in Normal → `SetCameraX(round)`), then calls `apply_command(cmd)`. A `Pending` gesture is **not** ended. Gesture commits always use `apply_command`, never `dispatch`, so they cannot recurse.
   - Entering Overview sets `overview_pos = initial_overview_cam(..) as f32` (`view.rs:168–181`).
   - `exit_overview` uses `exit_spring_start(floor(overview_pos), vw, E) + frac(overview_pos)`.
3. **Basis**:
   - In Normal, `rects` stay in strip coordinates.
   - In Overview, build `rects` with `placement::overview_basis_x(g.columns[i].0, floor(overview_pos), zoom)` (`view.rs:332–359`).
   - At the top of `render`, before rects are built, if `basis_mode != current mode`, convert every `bounds` value and both endpoints of every `transitions` entry with `placement::convert_basis`, then update `basis_mode`. Do not reset `transition_start`.
4. **Placement**:
   - Replace the three `self.camera.position.round()` uses (`view.rs:520`, `:552`, `:576`) and the Overview `0.0` branches with one per-frame `display_x(basis_x)`:
     - Normal: `normal_display_x(x, camera.position)`;
     - Overview: `overview_display_x(x, overview_pos, zoom)`.
   - Apply it after `interpolate_rect`, to panes, dividers and headers alike.
   - Record window-space `rendered_rects` (pane rects actually placed, interpolated, plus `origin`) and `chrome_rects` (header 24 px rects and divider rects) for the next frame.
   - Culling and tiers keep the integer `cam = round(camera.position)` and `floor(overview_pos)` (`view.rs:288`, `:319–325`).
5. **Last-child measuring canvas** (`view.rs:618–637`). Its first closure is the **prepaint** callback.
   - Keep the measuring.
   - Also record `origin = bounds.origin`.
   - Call `window.insert_hitbox(bounds, HitboxBehavior::Normal)` **in that prepaint closure** and return the `Hitbox` as the prepaint state.
   - In the paint closure, store it into the shared `sentinel` cell.
   - Never call `insert_hitbox` from a paint closure: GPUI asserts the prepaint phase (`window.rs:5784–5803`), and debug builds panic.
6. **Animation frames**: also request frames while `drag.phase() == Gliding` (`view.rs:638–640`). In `render`, use `now − last_frame` as dt (existing `last_frame`) to call `drag.step_glide(dt)`:
   - `SetVisual(p)` → in Normal `camera.set_position(p)`, in Overview `overview_pos = p`;
   - `Settle(p)` → in Normal `apply_command(SetCameraX(round(p)))`, in Overview nothing.
7. **Placement tracking** while a press snapshot exists (`Pending`): each frame, `placement_moved = placement_moved_step(...)`, with transition active = `transition_start.is_some()`, spring unsettled = `!camera.is_settled()`, gliding, the epoch, and the measured `origin`.
8. **Activation**: on the first render, when `activation_sub.is_none()`, set `activation_sub = Some(cx.observe_window_activation(window, |this, window, cx| if !window.is_window_active() { this.on_deactivate(window, cx) }))`. `CarouselStripView::new(config, cx)` is unchanged.

### `view/pan.rs` (event plumbing)
1. **First-child zero-size canvas**, added as the **first** child of `root`, before panes. In its **paint** closure (not prepaint), register three window-wide listeners with `window.on_mouse_event::<E>`, each holding a `WeakEntity<CarouselStripView>`, acting only when `phase == DispatchPhase::Capture` and doing nothing while `replaying`.
2. **MouseDownEvent listener**, in this order:
   1. push the button into `buttons_down`;
   2. `owned_up.on_down(btn)`;
   3. `over_strip = sentinel.borrow().as_ref().is_some_and(|h| h.is_hovered_at(e.position, window))`; a `None` sentinel means `false`;
   4. if `Gliding && over_strip`: apply `drag.observe_down(..)` (`Settle`) first (Interruption 4);
   5. `on_chrome = placement::hits_chrome(pos, &chrome_rects)`;
   6. `matched = machine::match_trigger(&config.pan_triggers, btn, mods)`, mapping `gpui::Modifiers { alt, shift, control, platform }` and ignoring `function`;
   7. `eligible = press_eligible(other_buttons_down, on_chrome, active)`.
   - If `claim_gate(...)`:
     - flush any outstanding wheel commit: if a timer is pending, bump `wheel_serial` and call `commit_scroll` (Interruption 1);
     - `drag.begin(trigger, pos)`;
     - `owned_up.claim(button)`;
     - store `stored_down = Some(e.clone())`;
     - take the press snapshot with `target = pane_at(pos, rendered_rects)` and `animating`, and set `placement_moved = false`;
     - if the button is Left, set `left_down = false`;
     - `cx.stop_propagation()`.
   - Otherwise apply `drag.observe_down(btn, over_strip)` and never stop propagation.
3. **MouseMoveEvent listener**:
   - `owned_up.on_move(e.pressed_button.is_none())`;
   - if `Pending`/`Panning` and `pressed_button.is_none()`, call `cancel` (missed release);
   - else if `Pending`/`Panning`, apply `drag.move_to(pos, t, axis)` (`SetVisual` → `camera.set_position` / `overview_pos`), call `cx.stop_propagation()` and notify.
   - `axis`:
     - Normal: `PanAxis { cam_now: camera.position, scale: 1, max: strip_width − vw }`;
     - Overview: `cam_now: overview_pos`, `scale: 100/zoom`, `max: strip_width − E`.
   - `t` is seconds from a fixed `Instant` stored in the view.
4. **MouseUpEvent listener**:
   - update `buttons_down`;
   - `stop = owned_up.on_up(btn, replaying)`;
   - if `stop`, call `cx.stop_propagation()`, and if `Pending`/`Panning`, `drag.release(btn, pos, t, axis, release, up_out, click_valid)`:
     - `up_out` = the up position is outside the strip's last measured bounds;
     - `release` = `config.pan_release` in Normal and always `PanRelease::Free` in Overview;
     - `click_valid = placement::click_still_valid(...)`, with the snapshot taken now, the current `rendered_rects`, and `placement_moved`.
   - Apply the outcome:
     - `ReplayClick` → `window.defer(cx, …)`: set `replaying = true`, `window.dispatch_event(PlatformInput::MouseDown(stored_down), cx)`, then `window.dispatch_event(PlatformInput::MouseUp(e.clone()), cx)`, then `replaying = false`;
     - `DropClick` → nothing;
     - `StartGlide` → request frames;
     - `CommitSnap { projected_rest }` → `apply_command(FocusColumn(tiers::snap_target(&state, vw, projected_rest)))`;
     - `Settle(p)` → Normal `SetCameraX(round(p))`, Overview nothing.
   - Clear the press snapshot and `stored_down`.
5. **`on_deactivate`**: apply `drag.deactivate()` with the same commit rule, clear `buttons_down`, clear the press snapshot, and keep `owned_up`.
6. **Root `capture_any_mouse_down`** (`view.rs:390–394`): keep only the `left_down` bookkeeping. The claim no longer happens there, because that hook is hover-gated and misses presses over occluding panes.

### Wheel path (`view.rs:185–242`, `scroll`)
- The `left_down` early return stays first.
- If `Pending`/`Panning`, return (ignored).
- Pass the chosen `d` through `input::wheel_delta(d, config.wheel_direction)` in both Normal and Overview.
- If `Gliding` and the event qualifies (it passed `wheel_axis`, or any Overview event), call `drag.abandon_glide_for_wheel()` with no commit, then continue the existing wheel path from the current position.
- The Overview wheel updates `overview_pos` with the existing integer clamp result, converted to f32.

## Pitfalls / must-not
- Do not insert hitboxes in paint, and do not register listeners in prepaint.
- Do not claim from the hover-gated root hook.
- Gesture commits go through `apply_command`, never `dispatch`, to avoid ending the gesture recursively.
- In Overview no gesture ever dispatches a reducer command.
- Do not change `spring.rs`, `tiers.rs`, `overview.rs`, `stack.rs`, `gesture/*`, `carousel_strip.rs`, `app.rs`, `emaki-core` or `proofs`. If a pinned API is missing, record it under *Needs reconciliation* instead of editing the sibling file.
- Keep the existing keyboard actions, pinch, header and divider drags and visibility tiers unchanged in behaviour.
- `view.rs` and `view/pan.rs` must each be under 1000 lines.

## Tests
- `input.rs`: `wheel_delta` table (System `d`, Inverted `−d`, for both signs).
- Keep the existing `view.rs` tests (`measured_viewport_recenters_focused_column`, `offscreen_notifies_once`) passing.
- All other gesture assertions are covered by plans 02 and 03. The GPUI integration behaviour is manual (index, *Final integration gate*).

## Acceptance criteria
- Every listed change is present.
- `grep -c "camera.position.round()" view.rs` ≤ 2, leaving only the culling `cam` and `commit_scroll`.
- `insert_hitbox` appears only inside the measuring canvas's prepaint closure.
- `on_mouse_event` registrations are only in `view/pan.rs`, inside a paint closure.
- `StripConfig::default()` behaviour for the wheel is unchanged.
- Both files are under 1000 lines.
- `git diff --exit-code 5dbd45e -- crates/emaki-gpui/src/app.rs` exits 0.

## Verification (each must exit 0; this plan is the only one in its wave, so workspace gates are allowed)
- `mise run check-gpui`.
- `mise x -- cargo nextest run -p emaki-gpui -E 'test(/carousel_strip/)'`, showing that all carousel-strip tests (gesture, placement, input, view) pass. Record the count.
- `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings`.
- `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/carousel_strip/view.rs crates/emaki-gpui/src/kit/carousel_strip/view/pan.rs crates/emaki-gpui/src/kit/carousel_strip/input.rs`.
- `wc -l crates/emaki-gpui/src/kit/carousel_strip/view.rs crates/emaki-gpui/src/kit/carousel_strip/view/pan.rs`, each under 1000.
- `mise run build`, which must exit 0 (debug build; it compiles the demo).
- `git diff --exit-code 5dbd45e -- crates/emaki-gpui/src/app.rs`.

## Done criteria
All commands above exit 0 with logs recorded, and the progress log ends with `STATUS: done`. Manual observations are not required from this plan; they belong to integration review.
