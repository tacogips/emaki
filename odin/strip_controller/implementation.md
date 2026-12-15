# Carousel controller: implementation

Status: production code, consumer tests, Lean proofs, Quint model and Raven
replay are written. Round 1 was verified by the reviewer (see `review.md`:
54/54 consumer tests, 14 named Quint runs, Lean 59 theorems, 100 Raven traces).
**Round 2 (below) was written without being able to compile or run anything**:
this session's shell refused every `odin`, `mise`, `quint` and `raven`
invocation ("This command requires approval"). Every Round 2 check is listed as
unverified with its exact command in "Round 2 verification: not run".

Only `odin/strip_controller` was touched. No git writes, no network, no
dependency or `mise.toml` edits, no GUI launch. `design.md` is unchanged.

## Files

| File | Role |
| --- | --- |
| `types.odin` | Public values: `Status`, `Limits`, `Config`, `Pointer`, `Wheel_Event`, `Chord`, `Result`, `Frame`, key table (`chord_action`, `action_command`). |
| `controller.odin` | `Controller`, `init`/`release`, registry, queries, `commit_cmd`/`dispatch`, pan outcomes, `add_pane`/`open_pane`/`close_pane`, `command`, `key`, `measure`. |
| `frame.odin` | `frame` (motion step, layout call, screen hits), `replay_valid`. |
| `input.odin` | `wheel`, `timer`, `pinch`, `pointer_down/move/up`, divider and header drags, `deactivate`, placement latch. |
| `consumer/` | Headless host (fake clock, event sink, timer, capture flag, replay queue, frame reader) and tests through the public API only. |
| `proofs/Controller.lean` | Mathematical contracts (below). |
| `controller.qnt` | Model: `init`, `step`, `safe`, 18 named `Test`-style runs. |
| `replay/` | `main.odin` (q.Driver over the real controller) and `replay_test.odin` (good trace, mutations, malformed rows). |

## Boundaries

Direct imports are `odin/strip`, `odin/strip_layout`, `odin/strip_gesture` and
Odin core/base. The controller has no toolkit object, clock read, callback, task
or I/O. `replay/` alone imports `vendor/raven/quint-odin`. Reducer order, active
pane, mode and logical camera stay in `strip`; stack solve, tier history,
transitions, projection, divider and weight maths stay in `strip_layout`; trigger
matching, claim gates, sampling, release, glide and replay predicates stay in
`strip_gesture`. The controller adds only IDs, registry, command routing,
scheduling, mode-specific visual positions, press history and hit geometry.

## Public contract (summary)

* `init(c, Limits{columns,panes,stack,title_bytes,triggers}, Config, allocator)`
  validates and checks sizes before allocating, unwinds on failure, and keeps
  the slot address fixed (a copy is `Invalid_State`). `release` is idempotent
  and bumps an instance counter so reopened slots cannot honour old timer tokens.
* Registry: `add_pane` (fresh ID, copied title, kind, weight 1), `open_pane`
  (registered IDs only), `close_pane` (cleanup runs from the `Pane_Removed`
  event), `command` (refuses insert/close/open), `action`, `key`
  (`chord_action`: the 13 default chords, exact modifiers, host context flag).
  Queries: `snapshot`, `entry_info`, `pane_ids`, `column_of_title`,
  `column_title`, `total_width`, `get_limits`.
* Input: `measure`, `frame`, `wheel`, `timer`, `pinch`, `pointer_down/move/up`,
  `deactivate`. Each returns a `Result` (status, ID, consumed, capture
  instruction, optional replay pair, redraw-now, redraw-next-frame, the standing
  wheel deadline and token, and up to `3 × strip.MAX_EVENTS` inline events).
* `frame` returns a `Frame` borrowing controller storage (layout rows, headers,
  dividers, changes, transitions and ordered screen `hits`), valid until the next
  mutation.

## Behaviour decisions

* **IDs.** Increasing from 0; exhaustion after `max(u64)` (both ends valid);
  failed adds consume no ID; closed IDs are never reissued.
* **Registry storage.** Entries and `layout.Id_Weight` rows are parallel arrays
  sorted by ID (IDs are issued increasing, so insertion appends; lookup is binary
  search; removal is one linear shift that also reclaims title bytes). Titles live
  in one byte pool.
* **Capacity.** Preflight runs before any state, including a running gesture, is
  disturbed (fresh add: one column, one pane, one slot, title bytes; consume: a
  destination slot; expel: one column). The strip's own `limit_columns` /
  `limit_stack` are also set from the limits as a backstop.
* **Commit.** `commit_cmd` applies one reducer command and performs every
  consequence: events appended in order, placement epoch bump, layout latch,
  registry cleanup, wheel retirement, overview position on entry, camera
  retarget from the resulting snapshot. `dispatch` adds preflight, the join
  weight for consume (staged over the pre-edit destination, published after
  success) and interruption settlement of a pan/glide in the old mode.
* **Wheel.** Normal wheel moves the visual camera only; each nonterminal update
  replaces the sole token and sets `now + 150`. `timer` commits only for the
  live instance, token and Normal mode once `now >= deadline`; early wakes keep
  the deadline; stale, repeated, cancelled and foreign-instance wakes return
  `Stale` with no effect. Any committed command, a width change, a mode change,
  a claim (after flushing once) and deactivation retire the burst. Serial and
  deadline arithmetic are checked before state is touched.
* **Hits.** Built once per successful frame from sampled rows plus the origin.
  A pointer down must carry the frame generation it hit-tested and hits must not
  be dirty (any layout-visible edit or measurement change marks them dirty until
  the next frame); otherwise the down returns `Stale` and cannot claim or start
  chrome input. Captured ups and moves are still serviced.
* **Click replay.** The press records mode, camera, viewport, origin, clip,
  epoch and first mounted target; movement is latched (`placement_moved_step`
  plus exact camera, viewport and clip) and never cleared until the press ends.
  `replay_valid` re-checks the epoch and that the target is still registered.
* **Frame failure.** The glide step commits before layout and keeps its effects
  if layout then fails; the spring step is staged and only stored on success, so
  a retry does not double step.

## Deviations and known limits

* The registry index is a sorted array with binary search, not a hash index; the
  design allows either.
* A stale generation yields `Stale` instead of silently ignoring the down.
* Titles of headers are not copied into the frame; use `column_title`.
* Overview header drag, divider drag, pinch and exit-by-click are implemented
  but are covered by the consumer tests and the scripted replay ops only
  partially (divider drag and header click are tested; overview header reorder
  and fractional exit are not yet).
* Allocation-failure coverage is the init sweep plus structural adds; failure
  inside `strip.apply` for consume/expel is reached only through that path.
* The model fixes harness geometry (three 600 px columns, viewport 1200). It
  does not cover stacks or weights beyond the scripted divider table, overview
  geometry beyond "all columns Active", pan motion beyond the scripted glide,
  measurement changes, allocation failure or malformed input; those are native
  tests. ID exhaustion is a Lean theorem and a native test, not a model run.
* The replay's `divider` and `glide` ops run a private scratch controller per
  call (released on every exit path) rather than the trace's main controller.
* The tests read `Controller.s`, `.cam` and `.next_id` directly (the strip handle,
  the visual camera, and a test-only fast forward of the ID issuer). They are
  public fields by Odin convention; production hosts must not write them.

## Proofs (`proofs/Controller.lean`)

Core Lean only. Stated and proved: membership agreement among reducer order,
registry and weights under insert, delete, failed edit and move; freshness and
bound preservation of issued IDs; ID issuance and exhaustion; projected capacity
and reclaim; wheel token supersession, consume-once, stale-wake stutter and
instance scoping; sticky movement latch, replay blocked after latch, dead replay
generation after an epoch bump; owned-up consume-once and wrong-up preservation.
No `sorry`, admit or axiom. **Proof scope is these discrete contracts only**;
IEEE arithmetic, geometry, allocation and the correspondence to the Odin source
are not proved.

## Model coverage (`controller.qnt`)

`safe` checks (independently of the transition functions): at most three unique
IDs below `next`, focus in range, the focused span inside the camera interval,
pending wheel only in Normal with a live token, ownership and phase agreement,
replay only on an owned consumed release, failed add / stale timer / stale down
consume nothing, ascending visibility changes, an exact Active set per frame,
and the divider and glide contracts. Named runs: `registryTest`, `capacityTest`,
`keysTest`, `wheelTest`, `staleTimerTest`, `overviewTest`, `dividerTest`,
`captureTest`, `replayClickTest`, `glideTest`, `deactivateTest`,
`visibilityTest`, `wheelFrameTest`, `owedReleaseTest` and, in Round 2,
`headerClickTest`, `chromeEndsTest`, `staleHeaderPressTest` and `overlappingReleaseTest` (18 in total). Sampled bounds and seed are reported separately from theorem
coverage (see the commands below).

## Verification

Run `mise run test:strip-controller-host` from the checkout root. The task checks
the Lean axiom audit, Quint invariants, named runs and saved regressions, replay
mutations, native consumers and the two-window host. The model covers a
bounded subset of pointer gestures. AppKit routing requires separate window tests.

## Round 2: resolving `review.md` findings 1-7

`review.md` is preserved unchanged; the reviewer writes `review-r2.md`.

| # | Finding | Change |
| --- | --- | --- |
| 1 | Glide froze 180 ms layout transitions and `Start_Glide` overwrote the frame clock | New `Controller.glide_last`. `pointer_up_impl` stamps it at release (no longer touches `last_frame`); `frame_impl` steps the glide with `now - glide_last`, then sets `glide_last = now` (committed before layout so a retry does not double-step). `last_frame` is the layout clock only, advanced by successful frames, so `elapsed_ms = trans_ms + dt` runs during a glide and the `glided` freeze is gone. |
| 2 | Overview header-drag `suppress_click` leaked into a later Normal click | `pointer_up_impl` reads and clears `suppress_click` on every Left release before any branch. Cleared on every Left press, on a move without buttons, on deactivation and on any geometry change. |
| 3 | Malformed tags disturbed a gesture before failing | `action` validates `Command_Action`; `command_impl` validates `Set_Center_Mode` centers; `add_pane_impl` validates `width.kind`. All run before `interrupt`/`dispatch`, so a pan, glide or pending wheel burst is untouched and no ID is consumed. |
| 4 | Stale down advanced the clock; stale `fresh` reused after `observe_down` | `clock_set` is skipped for a stale down (a reversed clock is still rejected). If cancelling a pan or glide dirtied the hits, the stop succeeds and skips chrome hit testing. A second button cancelling a pan now calls `clear_press`. Button bookkeeping for stale downs is kept (a physical down is still a down) and `controller.qnt` `doDown` is unchanged for the same reason. |
| 5 | Divider/header presses had no capture and survived geometry changes | `finish` compares the union of active chrome presses and pending/panning gestures against `capture_sent`. It emits one edge when that union changes. A cancelled pan may still owe an up after capture ends. `measure` clears `divider`, `header_drag`, `header_down` and `suppress_click` on any origin, size or clip change. |
| 6 | Numeric edges | `measure` uses `coord_ok` (`math.F32_MAX`) and rejects negative clip extents; a terminal wheel flush requires `dx == 0 && dy == 0`, so an unrelated vertical scroll passes and leaves the burst and clock alone. |
| 7 | Layout visibility, test completeness, stale docs | Read-only observers: `instance_id`, `camera_position`, `pan_phase`, `glide_state`, `release_owed`, `capture_active`, `pane_location`, `column_pane`, `column_panes`, `column_bounds`, `focused_bounds`, `skip_ids`. `replay/` and the consumer tests no longer read `Controller` fields. `check_registry` checks every pane (was 16). Status and Quint run counts corrected. |

Odin has no per-field privacy, so the struct layout is private by convention
plus the observers above; nothing outside the package needs a field.

Model and proofs. `controller.qnt` gains `chrome`/`hid` state, ops `hdown`/`hup`
(Left at `(300, 10)`, the header strip of the column under the pointer), their
invariants (Acquire only for a claimed pan or chrome press; chrome implies Left
held, Normal mode, no pan, a named header; a stale `hdown` consumes nothing),
three named runs and a fourth glide element (the layout transition clock keeps
wall time through a glide, evaluated by the replay's scratch controller).
`proofs/Controller.lean` adds `Wheel.cancel`, the two-clock `Clocks` model,
one-shot suppression, `Holders` capture balance, stale-clock and
validate-before-act lemmas. `replay/replay_test.odin` gains `hdown`/`hup` rows
and two new mutation rejections.

Not modeled (covered natively only): overview header reorder and its fractional
exit click, divider drag capture, geometry-change cleanup. Regression tests for
all seven findings are in `consumer/regression_test.odin`.

Downstream `odin/strip_window` was read, not edited. It uses `action`, `key`,
`command`, `snapshot`, `frame`, `open_pane`, `pane_ids`, `column_title`,
`replay_valid`, `pinch`, the pointer entry points and `Capture` as a boolean;
no signature changed (`action` still returns `Result`). New behavior it will
see: header/divider presses return `Acquire` and the matching `Release`
(`host_apply` already tracks `win_capture` as a flag), and a Left down that
dirtied its own hits remains available for pane routing. Its tests assert capture only for a pan.
