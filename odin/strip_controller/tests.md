# Carousel controller: tests

## Status

**Nothing in this package has been compiled, run, proved or model-checked.** In
this session the shell refused `mise exec` (including `odin check`), `python3`
and compound commands ("This command requires approval"), so no log, exit status
or test count exists. Every claim below is from reading the code against the
real `odin/strip`, `odin/strip_layout` and `odin/strip_gesture` sources. The
first compile will probably find typos. Treat a failing new test as "decide
whether the test or the controller is wrong" and not as proof of either.

No git writes, network, dependency, `mise.toml` or GUI use. Production edit: one
(see "Implementation change"). New file: `consumer/independent_test.odin`. This
document is new.

## Implementation change

`input.odin`, `pointer_up_impl`: when a release returns `Start_Glide`, set
`last_frame = p.time_ms` and `has_frame = true`. `design.md` says "Start glide
time at release". Before this, the first glide frame computed `dt` from the
previous paint, so a pan that was not painted just before release got a larger
first step (gesture caps `dt` at 1/30 s, so up to about 17 ms of extra glide at
16 ms frames). The clock check at the top of the function guarantees
`time_ms >= last_frame`. `test_diff_first_glide_step_uses_time_since_release`
pins it. The existing Raven `glide` op checks only event count, direction and
idleness, so its expected rows do not depend on this change.

## What the new tests are independent of

Existing `consumer_test.odin` asserts behaviour with hand-derived expectations
through the same helpers. The new tests add oracles that do not share the
controller's code path:

| Test | Oracle |
| --- | --- |
| `test_diff_actions_match_a_raw_reducer_event_for_event` | A second, raw `strip.Strip` driven with `strip.apply` and `action_command`. 400 random actions over 5 panes. Compares status, event count and every event, the full snapshot, and the ordered ID list after each step. Also paints a frame per step and runs `check_frame`. |
| `test_diff_wheel_column_commit_matches_nearest_center` | A brute-force nearest-center search over `strip.column_bounds` (not `layout.snap_target`). Eight wheel distances, each on a fresh host. |
| `test_diff_wheel_free_commit_rounds_half_up` | `floor(visual + 0.5)` computed in the test (not `free_commit_camera`). |
| `test_diff_first_glide_step_uses_time_since_release` | `gest.glide_step` applied to a copy of the live glide with dt = 16 ms. |
| `check_frame` (used by five tests) | Screen hits re-derived from layout pane rows plus origin, compared bit for bit with `Frame.hits`. Row IDs against reducer order. Header and divider counts against mounted columns. |
| `check_registry` (used by most) | Registry against the reducer: same IDs, same order, same count, unique, positive finite weights. |
| `test_alloc_*` | Counting allocator that fails every call, installed as both `context.allocator` and `context.temp_allocator`; and the failing + tracking allocators for the sweep. |

## Coverage added

Boundary:

* Wheel: replacement token and deadline (0 and 100 ms updates, wake at 150 is
  stale, 249 early, 250 commits once, later wakes stale); deadline overflow
  rejected before the clock or any state changes; the last representable
  deadline accepted.
* Reversed clock rejected, with no effect, by `pointer_down/move/up`, `wheel`,
  `pinch`, `deactivate` and `frame`; equal times accepted.
* Pinch: exactly 0.85 and exactly 1.15 do not cross, a hair past does; second
  `Started` resets; NaN, infinity, bad phase tag, zero and negative factors are
  `Invalid_Input` and reset.
* Pan: release-only displacement 3.9 (click, replay payload checked field by
  field) versus 4.0 (drag; camera moves exactly 4); release across a pane edge
  drops the click.
* Measure: identical measurement is a no-op; origin, height and clip changes
  each invalidate a deferred click; NaN, infinity, negative, zero-width and
  NaN-clip inputs change nothing; width 1 / height 0 still frames.
* Buttons: occluded, `Other`, unmatched `Middle` and extra-modifier `Right`
  pass; an occluded left press does not hold the wheel back.
* Capacity: K (stack 1 versus 2), C (expel needs a spare column), B (exact,
  one short, reclaim, empty title), T (0 to 3 triggers against limit 2). Refused
  edits leave snapshot and registry unchanged.
* Tags: bad `Pane_Kind`, `Command_Kind`, `Key`, unregistered open; failed adds
  consume no ID.
* Dividers: drag far past both limits (pair sum conserved, stops `MIN_PANE_H`
  from either end, incremental `dy`), left up outside the strip ends the drag,
  closing a pane mid-drag ends it.

Integration:

* Overview header reorder, which `implementation.md` listed as untested: 130 px
  does nothing, 140 px swaps once (threshold 600 × 45 / 200 = 135), focus
  follows the dragged column, that drag's click is suppressed once, the next
  click exits overview on that column.
* A key during a pan settles in the old mode and leaves the physical up owned
  (consumed once, capture released, no replay).
* Deactivation during a glide settles once and then stays silent and idle.
* A whole session (keys, wheel burst and timer, pan and glide, overview in and
  out by key and pinch, close, add, deactivate mid-pan, resize and back, idle)
  with registry and frame checks after each step and an idle assertion at the
  end.

Allocation:

* 64 columns, 64 panes, a six-deep stack: 100 frames, a divider drag, a wheel
  burst and its timer, a right-drag with glide and 120 glide frames, a terminal
  wheel event and deactivation, all with both allocators replaced by a counter.
  Expects zero allocator calls and every call `Ok`.
* Failure sweep: one allocation failure injected at each of 90 positions after
  `init`, across five adds, two consumes, an expel, a swap, an add and a close.
  A failed operation must report `Out_Of_Memory`, emit no events and leave
  snapshot, ID list and weights unchanged; the retry must succeed with the next
  unused ID; no leak and no bad free at exit.

## Values derived by hand (check these first if a test fails)

* Camera after `standard_setup(4)` is 1224 and the maximum is 1232 (four 600 px
  columns, gap 8, trailing gap, viewport 1200). The 4 px drag test expects
  `camera_x` to drop by exactly 4. This relies on a release-only displacement
  having no velocity samples, so gesture returns `Settle` with
  `anchor - 4`.
* Divider weights after a huge drag are `2 (P - 80) / P` and `2 · 80 / P` with
  `P = 524 - HEADER_H - DIVIDER_H = 496`, from the layout constants. Pair sum 2
  because the donor weight after consume is `join_weight([1])`.
* The pane-edge test needs a hit whose right edge plus 3 px lands in no pane.
  After `standard_setup(4)` that is pane 2, partly clipped at the left edge.
* Pinch tests build exact `0.85` and `1.15` as `x - 1` so `1 + delta` returns
  `x` bit for bit.
* `check_frame` asserts one header per non-Offscreen column and `panes - 1`
  dividers per such column, including in overview. That is the documented
  "mounted columns only" contract. If overview mounts differently, the diff and
  session tests fail there first.

## Known limits and not covered

* Linear traversal is not measured. Tests check row and hit counts only; there
  is no timing assertion.
* Frame failure and retry (layout error after a glide settlement) cannot be
  injected through the public API, so no test exercises it.
* ID exhaustion, overflowing limits and the allocation-failure sweep inside
  `init` stay in `consumer_test.odin`.
* The deferred-click rules (wheel or deactivation invalidates a replay) are
  still covered by `deferred_test.odin` only, not by the Quint model or the
  Raven replay.
* The replay checks the glide clock and header presses. Native tests also
  exercise reordering, interrupted pans, repeated deactivation and release
  after capture has ended. The host inspects public observers.

## Exact commands

Run from the checkout root. Capture complete stdout and stderr and the terminal
exit status of each command under a fresh `.raven` directory. A missing log or
an unfinished process is not a pass.

```sh
set -eu
d=$(mktemp -d "$PWD/.raven/strip-controller-tests.XXXXXXXX")
p=odin/strip_controller

# type and vet check, production then consumer
mise exec -- odin check "$p" -vet -no-entry-point
mise exec -- odin check "$p/consumer" -vet -no-entry-point

# all consumer tests, debug and optimized
for mode in none speed; do
  mise exec -- odin test "$p/consumer" -vet -o:$mode \
    -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/consumer-$mode" || exit 1
done

# one test at a time while fixing
mise exec -- odin test "$p/consumer" -vet -o:none \
  -define:ODIN_TEST_NAMES=strip_controller_consumer.test_diff_actions_match_a_raw_reducer_event_for_event \
  -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/one"
```

The remaining commands (Lean, Quint, Raven replay, dependency check) are
unchanged from `implementation.md`.

## Likely first failures

1. Compile or `-vet` errors in `independent_test.odin`: shadowed names,
   an unused variable, a literal that needs a type.
2. `check_frame` header or divider counts in overview.
3. The 4 px camera drop and the divider weights (derivations above).
4. `test_boundary_measure_changes_invalidate_deferred_clicks`: depends on
   `replay_valid` seeing every geometry change through the epoch.
5. The 1 × 0 measurement producing a layout error, which would be a gap against
   the design's "finite nonnegative height".

## Round 2 additions (`consumer/regression_test.odin`)

Status: written, **not compiled or run** (the shell refused `odin`, `mise` and
`quint` this session). Earlier statements here that nothing was run are
superseded for Round 1 by `review.md` (54/54 passing) and still hold for these
tests. Commands are in `implementation.md`, "Round 2 verification: not run".

| Test | Finding | Fails against Round 1 because |
| --- | --- | --- |
| `test_r2_glide_neither_freezes_nor_discards_layout_transition_time` | 1 | transition clock was frozen to `trans_ms` during the glide and release reset `last_frame` |
| `test_r2_overview_reorder_release_before_frame_does_not_swallow_a_normal_click` | 2 | `suppress_click` survived a dirty-hit release into Normal mode |
| `test_r2_lost_button_and_deactivate_clear_click_suppression` | 2, 5 | lost button did not clear suppression or release capture |
| `test_r2_invalid_tags_leave_pan_glide_and_wheel_untouched` | 3 | bad `Command_Action`, center mode and width kind interrupted a pan/glide/burst |
| `test_r2_stale_down_does_not_advance_the_clock` | 4 | the stale down moved the clock to `now + 5000` |
| `test_r2_down_that_dirties_hits_cannot_start_a_chrome_drag` | 4 | a header drag started against rectangles dirtied by its own glide stop |
| `test_r2_divider_drag_acquires_and_releases_capture_once` | 5 | no capture for dividers |
| `test_r2_header_press_holds_capture_until_left_up_even_outside` | 5 | no capture for headers |
| `test_r2_geometry_change_ends_divider_drag_and_releases_capture` | 5 | the drag survived a height change |
| `test_r2_closing_the_dragged_pane_releases_capture` | 5 | n/a (new contract) |
| `test_r2_measure_accepts_the_largest_finite_f32_and_rejects_negative_clips` | 6 | `3.4e38` bound; negative clips accepted |
| `test_r2_unrelated_vertical_scroll_does_not_flush_a_pending_burst` | 6 | a terminal vertical-only scroll flushed the burst |
| `test_r2_second_button_cancelling_a_pan_keeps_the_owed_release` | 6 | press state was left until the owed up |
| `test_r2_observers_report_identity_phase_and_owed_release` | 7 | observers did not exist |

Other changes: `check_registry` now checks every pane, not the first 16, and
walks the controller through per-column observers rather than `pane_ids`;
`nearest_column`, the raw-reducer comparison and the glide oracle use public
observers (`column_bounds`, `column_panes`, `glide_state`) instead of reading
`h.c.*`. The Quint named runs are now 18 and the Raven replay has `hdown`/`hup`
rows (see `implementation.md`).
