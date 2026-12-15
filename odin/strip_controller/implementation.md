# Carousel controller: implementation

Status: production code, consumer tests, Lean proofs, Quint model and Raven
replay are written. **None of it has been compiled or run.** Shell commands were
refused in this session (`odin check` needs an approval that was not available),
so every check below is listed as unverified with the exact command to run.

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
| `controller.qnt` | Model: `init`, `step`, `safe`, 12 named `Test`-style runs. |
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
`visibilityTest`. Sampled bounds and seed are reported separately from theorem
coverage (see the commands below).

## Verification: not run, exact commands

From the checkout root (the design's list, unchanged). Capture complete output
and the terminal status of each command under a fresh `.raven/strip-controller.*`
directory.

```sh
set -eu
d=$(mktemp -d "$PWD/.raven/strip-controller.XXXXXXXX")
p=odin/strip_controller
deps=.agents/skills/odin-package-design/scripts/deps.py
mise exec -- python "$deps" "$p" --require odin/strip --require odin/strip_layout --require odin/strip_gesture --forbid vendor/gekko
mise exec -- python "$deps" "$p/consumer" --require "$p" --forbid vendor/gekko
mise exec -- odin check "$p" -vet -no-entry-point
for mode in none speed; do
  mise exec -- odin test "$p/consumer" -vet -o:$mode -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/consumer-$mode" || exit 1
done
mise exec -- .raven/raven lean prove "$p/proofs/Controller.lean"
mise exec -- .raven/raven quint check "$p/controller.qnt"
mise exec -- quint test "$p/controller.qnt" --match 'Test$' --backend typescript --seed=12345 --out-itf "$d/{test}.itf.json"
mise exec -- odin test "$p/replay" -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/replay-tests"
mise exec -- odin build "$p/replay" -vet -vet-packages:main -out:"$d/replay"
for name in registry capacity keys wheel staleTimer overview divider capture replayClick glide deactivate visibility; do
  test -s "$d/${name}Test.itf.json" || exit 1
  "$d/replay" "$d/${name}Test.itf.json" || exit 1
done
RAVEN_RUNNER="$p/replay" mise exec -- .raven/raven quint test "$p/controller.qnt" safe 100 60 12345
```

Most likely first failures, because nothing has been compiled: Odin type or
`-vet` complaints in the four production files; Lean tactic details
(`simp`/`omega` residue in `update_supersedes`, `fire_once`, `issue_*`); Quint
record-spread or `range` syntax; and hand-derived expectations in
`replay/replay_test.odin` (`good_rows`) and the consumer tests if a behaviour was
mis-modeled. When a replay row fails, shrink it, decide whether the model or the
controller is wrong, and only then promote the minimized trace under
`odin/strip_controller/tests`.

## Review notes for the coordinator

* Other edits landed on disk while I worked, and I treated the on-disk state as
  current. I did not write them and have not verified them:
  * `consumer/deferred_test.odin` (deferred click validity across hosts, wheel,
    reopen and deactivation);
  * `Replay_Pair.instance`, a process-wide atomic instance counter and a
    `hits_dirty` check in `replay_valid`;
  * every public entry point split into a wrapper and an `*_impl` that publishes
    effects explicitly, on the stated ground that Odin copies named results
    before deferred statements run (my first version used `defer finish`);
  * `Controller.nan`-style fixes in `consumer_test.odin` (`math.nan_f64()`).
  The `*_impl` split and the instance counter supersede the corresponding
  sentences above where they differ (tokens are now unique per process, not per
  slot). Re-run the full command list after any further edit.
* Not yet modeled or replayed: the new deferred-click rules (a wheel or
  deactivation invalidates a pending replay). They are covered only by
  `consumer/deferred_test.odin`.
* Test pass: `consumer/independent_test.odin` and `tests.md` were added (raw
  reducer differential, nearest-column and glide oracles, boundary, allocation
  and integration tests, including the overview header reorder listed above as
  untested). `pointer_up_impl` now starts the glide clock at release
  (`last_frame = p.time_ms` on `Start_Glide`), as `design.md` requires. Still
  nothing compiled or run; `tests.md` has the status, hand-derived values and
  commands.
