# odin/strip_layout implementation notes

Package `emaki_strip_layout`: headless display layout for the carousel strip, for
Odin dev-2026-12 on macOS. Design contract: [design.md](design.md).

**Verification status (round 2).** Round 1 was checked by the coordinator and
the reviewer: `odin check -vet`, 35 consumer tests at `-o:none` and `-o:speed`,
61 Lean theorems, the Quint named runs, 8 ITF replays and 100 Raven traces all
passed (`.raven/co-layout-verify2.log`; the coordinator also fixed
`replay_test.odin`, the floor model, the mutation test and the mise tasks, and
those are preserved unchanged).

The coordinator verified Round 2 with `mise run test:strip-layout`.
The remaining review items are tracked in [review-r2.md](review-r2.md).

## Round 2 changes

Production:

* `camera_set_position`, `camera_retarget`, `camera_step` reject a nil camera.
  `camera_step` with `dt == 0` returns the input unchanged (no `OMEGA * b * 0`
  NaN for huge velocity) and rejects a result with `|offset| > POSITION_LIMIT`
  before mutating, so a valid camera stays valid.
* `lerp_pos` returns `a` for `e <= 0` and `b` for `e >= 1` (so `t < 1` with
  `ease(t) == 1.0` lands exactly on `to`). The original `a + e * diff` path is
  kept bit for bit when it stays inside `[min(a, b), max(a, b)]`; otherwise it
  steps from the nearer endpoint with an exact `i128` whole-part difference, so
  opposite-sign endpoints beyond `POSITION_LIMIT` interpolate instead of
  failing.
* `wheel_axis` returns `Invalid_Input` for a `Mode_Kind` tag outside the enum.
* `snap_key` normalizes `g == 1.0` (tiny positive fractions) into `g in [0, 1)`.
* `overview_scroll` saturates (to 0 or the limit) when `delta * 100 / z`
  overflows for a finite delta, matching `wheel_scroll_normal`; ordinary
  values use the unchanged expression.
* `layout_forget(l, id)` removes one ID from the live history and transitions
  (ascending order kept, no allocation) so close-then-reuse between frames
  inherits nothing. The consumer calls it on `Pane_Removed`.
* `stack_heights` and `drag_divider` reject overlapping writable slices
  (`out`, the `Stack_Work` slices, and `weights` against all of them) with
  `Invalid_Input` before writing anything. Only the first `n` elements are
  compared.
* `Layout` has a self-pointer `owner`. `layout_destroy` of a shallow copy frees
  nothing, `layout_init` rejects a copy and an allocator that reports features
  without `.Free`, and `layout_live` is the single liveness check.
* Divider storage is `max(0, P - 1)` per bank. The design's `P - C` is wrong as
  a capacity bound: one column can hold all `P` panes, giving `P - 1`
  dividers whatever `C` is.

Consumer: the missing-column case of `view_drag_divider` is now
`Invalid_Input` (`Insufficient_Capacity` stays for a too-small stack scratch),
and `view_init` checks the weights allocation.

Replay: `u32(in_.y)` is range-checked for `exit`.

Tests added in `consumer/consumer_test.odin`: nil and zero-`dt` camera,
`POSITION_LIMIT` atomicity, `interpolate_rect` at `ease == 1` and opposite-sign
spans, invalid wheel mode, overview scroll saturation, exit with a kept
fraction (the old `test_exit_keeps_fraction_and_saturates` only covered a
clamped fraction; it is kept), `Frame_Input.has_snap`, `layout_forget` with ID
reuse, overlap rejection, shallow-copy destroy and the missing-column status.

Not done, deliberately (needs coordinator sign-off; see Deviations): arbitrary
order standalone `transition_set`/`tier_changes`, Quint/replay coverage of
`frame` and keyed sets, the general first-minimum `scan_first` Lean lemma, and
the other review test-matrix rows listed in [tests.md](tests.md) under
"Still uncovered".

## Files

| File | Purpose |
| --- | --- |
| `layout.odin` | Types, `Status`, `Position`, `Rect`, tiers, storage (`Capacity`, `Layout`, `layout_init`, `layout_destroy`, `layout_migrate`, `storage_bytes`) |
| `stack.odin` | `stack_heights`, `drag_divider`, `join_weight`, `transition_set`, radix ordering |
| `camera.odin` | `Camera` spring: set, retarget, step, settled, position |
| `overview.odin` | `overview_geometry`, `overview_limit`, `overview_clamp`, `overview_initial`, `overview_exit`, `overview_scroll` |
| `tiers.odin` | `column_tiers`, `tier_changes`, `snap_target`, `free_commit_camera`, `wheel_axis`, `wheel_scroll_normal` |
| `frame.odin` | `frame`: the combined single-pass operation |
| `consumer/consumer.odin` | Headless `View` that drives the package like `view.rs` (non-test, visible to the dependency checker) |
| `consumer/consumer_test.odin` | Tests through the public API only |
| `proofs/Layout.lean` | Lean statements and proofs of the mathematical contracts |
| `layout.qnt` | Quint model: `init`, `step`, `safe`, runs named `*Test` |
| `replay/` | `package main` ITF replay through the public package, plus mutation tests |

Imports: production uses `base:runtime`, `core:math` and `../strip` only. The
consumer imports the package and `../../strip`. The replay imports the package,
`../../strip` and `vendor/raven/quint-odin`. There is no Gekko, gesture, GPUI,
Metal, clock, I/O or Raven import in production code.

## Behavior

* **Stack heights.** Available `A = max(0, H - 4(n-1))`; `A < 80n` gives equal
  shares; otherwise weights are normalized by the largest, positive ones are
  radix-ordered descending, and the unclamped leading group grows while
  `room * w >= 80 * sum` (equivalent to the next pane keeping at least 80;
  `include_iff` in the Lean file). Linear, no per-pane removal loop.
* **Drag** uses the current resolved heights, returns the input unchanged for
  `n < 2`, `k >= n-1` or pair height `< 160`, clamps the first height to
  `[80, T-80]`, and forms the pair from half-sums so huge weights do not
  overflow. **Join** is the mean, with a convex running mean as the overflow
  fallback, and 1 for an empty list.
* **Positions.** `Position{whole: i128, frac}` keeps the integer part exact.
  Display x is `pos_diff(rect.x, view_position) * scale`, formed from an exact
  integer difference. Targets keep exact `u64` x and width.
* **Spring.** `Camera{target, offset, velocity}` stores displacement from an exact
  target. The closed-form step uses the old values; `dt` is clamped to
  `[0, 1/30]`; a strict settle (`|offset| < 0.5` and `|velocity| < 5`) assigns
  the exact target. Nonfinite input is rejected before mutation.
* **Frame.** One `strip.scan_columns` walk saves spans, rows and the contiguous
  active range and the snap candidate. Everything else is linear over staged
  rows: radix sort of pane IDs and supplied weights, merges with the prior
  history and prior transitions, one height solve per column, ID-ordered
  emission of display rects, tier changes and the next history. It never calls
  `col_left`, `column_bounds`, `find_pane` or `strip_width`, and has no second
  cursor. Banks swap only on success.
* **Transitions.** Targets are strip coordinates, so camera motion, zoom and
  mode changes create none. On `layout_changed`, live transitions are sampled at
  the caller's elapsed time to become origins; the new set is the ascending-ID
  intersection with unequal rectangles. Without the flag the old set continues
  until 180 ms, then clears. The caller owns the clock: it passes elapsed time
  of the existing set and restarts its clock when `restarted` is true.
* **Overview.** `overview_exit` returns the clamped position plus D (saturated
  at the maximum, fraction kept) and `cmd_toggle_overview(45)` then
  `cmd_focus_column(i)`. It applies nothing.

## Deviations from the design, and known gaps

These are stated plainly so a reviewer does not have to find them.

1. **Standalone keyed helpers require ascending IDs.** `transition_set` and
   `tier_changes` validate strictly ascending input and return `Invalid_Input`
   otherwise. `frame` accepts any order for panes and weights (it sorts). The
   design asked for arbitrary order in the standalone kernels too.
2. **`Layout` allocates its own slices** from one `Capacity`; callers cannot
   supply slices to `frame`, so its banks are disjoint by construction. The
   standalone `stack_heights`/`drag_divider` do check overlap (round 2).
   `storage_bytes` is a checked sum; there is no per-family requirement struct.
3. **Dividers** are sized at `max(0, P - 1)` (round 2), not the design's `P - C`,
   which would under-allocate when one column holds many panes.
4. **No instrumentation of strip work.** The design asks to count one scan and
   C width resolutions; the consumer tests assert no allocations and behavior,
   not scan counts, because `Column_Cursor.resolved` is not visible from a frame.
5. **Quint scope.** The model is a table of divisible cases per kernel with an
   independent `safe` per op, replayed through the kernels. It does not model
   `frame` as a whole (rows, history banks, tiers across frames); those are
   covered by the consumer tests only. Positive-time spring integration is not
   in the model.
6. **Replay does not use static ITF files.** The mutation tests build the good
   trace and the mutants in memory; `tests/` has no checked-in trace. Generated
   ITF files from `quint test` go under `.raven`.
7. **`view_drag_divider` with a missing column** now reports `Invalid_Input`
   (fixed in round 2).
8. **Test expectations were derived by hand** (for example the exit case start 733
   and camera 600, and the 54.5/279.5 samples). The reducer behaviors the
   consumer tests lean on (insert focus, consume activating the moved pane, a
   blocked consume emitting no events, expel focusing the new column) were read
   from `odin/strip/strip.odin` but not run.
9. **Lean proofs** use only core tactics (`omega`, `simp`, `rw`, `induction`);
   several `simp [scan, h]` steps and the `Nat.pow_le_pow_left` /
   `Nat.mul_div_cancel` signatures are the likeliest to need adjustment.
   They do not cover IEEE arithmetic, `exp`, the radix passes, allocation or
   Odin correspondence.
10. **mise.toml was not edited.** A `test:strip-layout` task is needed; see below.

## Checks to run

From the repository root, with a fresh directory per run and each command's full
output kept (see the plan in design.md):

```sh
d=$(mktemp -d .raven/strip-layout.XXXXXXXX)
p=odin/strip_layout
deps=.agents/skills/odin-package-design/scripts/deps.py
mise exec -- python "$deps" "$p" --require odin/strip --forbid vendor/gekko --forbid odin/strip_gesture
mise exec -- python "$deps" "$p/consumer" --require "$p" --require odin/strip --forbid vendor/gekko --forbid odin/strip_gesture
mise exec -- odin test "$p/consumer" -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/consumer-tests"
mise exec -- odin check "$p" -no-entry-point -vet
mise exec -- .raven/raven lean prove "$p/proofs/Layout.lean"
mise exec -- .raven/raven quint check "$p/layout.qnt"
mise exec -- quint test "$p/layout.qnt" --match 'Test$' --backend typescript --seed=12345 --out-itf "$d/{test}.itf.json"
for name in stack dragJoin transition camera overviewExit tiers snapWheel failure; do test -s "$d/${name}Test.itf.json" || exit 1; done
mise exec -- odin test "$p/replay" -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/replay-tests"
mise exec -- odin build "$p/replay" -vet -vet-packages:main -out:"$d/replay"
"$d/replay" "$d"/*Test.itf.json
RAVEN_RUNNER="$p/replay" mise exec -- .raven/raven quint test "$p/layout.qnt" safe 100 60 12345
```

The design's `odin test "$p"` line applies only if in-package tests are added;
all current tests live under `consumer/`. The consumer tests compile
`consumer.odin` and the package together, so they are the first compile check
of the production code. Also run them with `-o:speed` as `test:strip` does.

Suggested task for the coordinator (not added): a `test:strip-layout` task
mirroring `test:strip` (both `-o:none` and `-o:speed`) plus a `verify:strip-layout`
task running the Lean, Quint and replay commands above, then add both to
`test`'s `depends`.
