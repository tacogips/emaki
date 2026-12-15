# odin/strip_layout implementation notes

Package `emaki_strip_layout`: headless display layout for the carousel strip, for
Odin dev-2026-12 on macOS. Design contract: [design.md](design.md). Verification
record: [tests.md](tests.md). Review history: [review.md](review.md) (round 1),
[review-r2.md](review-r2.md) (round 2).

## Verification status

The implementer's shell could not run `odin`, `mise`, `raven` or `quint`
(every such command was refused for approval), so **nothing in round 3 was
compiled, proved or run by the implementer.** Read-only file access worked.
Edits were written by hand against the compiler rules and checked by reading.

Earlier rounds were verified by the coordinator and reviewer:

* Round 1: `.raven/co-layout-verify2.log`.
* Round 2: `mise run test:strip-layout`, exit 0, `.raven/co-layout-r2b.log`
  (45 consumer tests at `-o:none` and `-o:speed`, parity, 61 Lean theorems,
  model, replay). The coordinator's later `H = 164` boundary and overflow tests
  and the temp-allocator guard in the Rust parity harness are preserved.
* A coordinator run was in flight while round 3 was written
  (`.raven/co-layout-r3.log`). Its partial log shows, against the files on disk
  at that moment, the Quint typecheck, 11 named `*Test` runs (the three new ones
  `keyedTest`, `interruptTest`, `tierChangeTest` passing), the replay driver's
  6 unit tests and `Replayed 11 traces ... leaks=0 bad_frees=0` through the real
  package. The Lean step in that log ran before `Layout.lean` was extended
  (it still reports 61 theorems), so **the new Lean theorems have not been
  checked by anyone**. After the 100 Raven traces and the 1000 x 60 Quint run
  (no violation) the log shows `Finished 55 tests ... All tests were
  successful` for the first consumer pass (the 45 earlier tests plus the 10 new
  ones; `-o:none` is the first mode in the task); the `-o:speed` pass had not
  finished when last read. Treat round 3 as **unverified until the
  coordinator's final `mise run test:strip-layout` log** exits 0 with the
  extended `Layout.lean` (expect more than 61 theorems); the commands are in
  [tests.md](tests.md).

## Round 3 changes

Every `review-r2.md` finding is addressed; no scope was waived.

1. **Arbitrary input order with caller scratch (finding 4.1).**
   `transition_set(prev, next, out, work := Key_Work{})` and
   `tier_changes(prev, next, out, work := Key_Work{})` accept any order. The new
   trailing parameter has a zero default, so every existing call (including
   `strip_controller`, which only uses `drag_divider` and `layout_stack_work`)
   compiles unchanged. A strictly ascending side needs no scratch and costs one
   linear merge; an unsorted side is radix-ordered (eight fixed passes) in
   `Key_Work` (`keys_a`/`idx_a`, `keys_b`/`idx_b`, shared `tmp`). Too-small
   scratch is `Insufficient_Capacity`; a duplicate ID (adjacent, or found by the
   sort) is `Invalid_Input`. Both procedures now count first and write second,
   so a short `out` or any other failure leaves `out` untouched. `frame` is
   unchanged: it keeps its own scratch and one sort per keyed list, so the hot
   frame stays linear and allocation-free.
2. **Alias checks (finding 2).**
   * `drag_divider` rejects `weights`/`out` overlap on every path, including
     `n == 1`, `k >= n - 1` and the pair-below-160 fallback, before copying.
   * `transition_set` and `tier_changes` reject `out` overlapping `prev` or
     `next`, and any scratch in use overlapping an input, `out` or another
     scratch slice (`prev` and `next` may alias each other: both are read-only).
   * `overview_geometry` rejects overlapping `columns` and `visible`.
   * `writable_disjoint` lost its always-`false` `skip_height` parameter; the
     check is unchanged (`work.height` is still compared).
3. **Divider bound.** Code was already `max(0, P - 1)`; `design.md` now says so
   and explains why `P - C` is unsound.
4. **Quint and Raven coverage (finding 4.2).** `layout.qnt` and the replay gained
   four ops, all driven through the public package:
   * `tset` and `tkeys`: keyed sets in shuffled order with scratch, shared,
     new and removed IDs, extreme IDs, and duplicate IDs (status 2, empty out).
   * `interrupt`: five real `frame` calls on a two-pane stack. Frame 2 starts a
     transition set, frame 3 interrupts it at 0, 90 or 180 ms, and frames 4 and
     5 finish it. `safe` derives heights from the weights alone, the exact
     eased start of the new transition (`ease` is 0, 7/8, 1 at 0, 90, 180 ms),
     the transition count, the restart flag and the displayed heights at 90 and
     180 ms (1/64 px units keep every value an integer).
   * `tierchg`: two successful frames at two camera positions; `safe` derives
     totals, interval, active count and the ascending tier changes from the
     widths, viewport, radius and positions.
   New named runs: `keyedTest`, `interruptTest`, `tierChangeTest`. `mise.toml`
   is untouched; its `*Test.itf.json` glob replays them, only its existence
   check list still names the original eight. `replay_test.odin` has rows and
   one-value mutations for each new op and for the status-2 row.
5. **Lean (finding 4.3).** `scan_first_later` proves first-minimum selection when
   the minimum first occurs later (with `scan_ge`). `grow` models the solver's
   group loop; `floor_grow`, `grow_floor`, `grow_sum_pos`, `floor_init`,
   `floor_share`, `group_floor` and `group_share` prove that every member of the
   final group has `80 ≤ R_k * w_j / S_k`. Only core tactics are used.
6. **Tests (finding 3).** `consumer/round3_test.odin` adds: overlap rejection on
   the unchanged `drag_divider` paths and in `overview_geometry`; close of a
   pane with a live transition and ID reuse through `view_dispatch` (the
   `Pane_Removed -> layout_forget` wiring, including the transition removal
   loop); `layout_init` rejecting an allocator that reports features without
   `.Free`; `snap_target` with tiny fractions; a gap-only interval with
   `gap > 0`; exact display coordinates above `2^53`. `consumer_test.odin` adds
   any-order tests for both keyed kernels, alias tests for both, and the
   no-allocation test now counts `context.temp_allocator` and also runs the
   keyed kernels with scratch. The misleading `test_exit_keeps_fraction_and_saturates`
   is renamed `test_exit_clamps_fraction_at_limit_and_saturates`; one test uses
   `layout_live` instead of the internal `valid` field.
7. **Docs (finding 1).** This file and `tests.md` no longer claim anything is
   unrun that was run, nor that `tests/` or `mise.toml` lack what they have.

Test behavior note: `tier_changes` now also rejects a `Tier` tag outside the
enum with `Invalid_Input`.

## Round 2 changes (kept)

* `camera_*` reject a nil camera; `camera_step` with `dt == 0` returns the input
  unchanged and rejects `|offset| > POSITION_LIMIT` before mutating.
* `lerp_pos` returns `a` for `e <= 0` and `b` for `e >= 1`; the common path is
  bit for bit unchanged while it stays inside `[min, max]`, otherwise it steps
  from the nearer endpoint with an exact `i128` whole-part difference.
* `wheel_axis` rejects an invalid `Mode_Kind`; `snap_key` normalizes `g == 1.0`;
  `overview_scroll` saturates on overflowing deltas.
* `layout_forget(l, id)`; the consumer calls it on `Pane_Removed`.
* `stack_heights` and `drag_divider` reject overlapping writable slices.
* `Layout.owner` makes `layout_destroy` of a shallow copy a no-op; `layout_init`
  rejects copies and allocators that report features without `.Free`.
* Divider storage `max(0, P - 1)`; `view_drag_divider` reports a missing column
  as `Invalid_Input`; `view_init` checks the weights allocation; the replay
  range-checks `u32(in_.y)` for `exit`.

## Files

| File | Purpose |
| --- | --- |
| `layout.odin` | Types, `Status`, `Position`, `Rect`, tiers, storage (`Capacity`, `Layout`, `layout_init`, `layout_destroy`, `layout_forget`, `layout_migrate`, `storage_bytes`) |
| `stack.odin` | `stack_heights`, `drag_divider`, `join_weight`, `transition_set`, `Key_Work` and keyed ordering, radix ordering |
| `camera.odin` | `Camera` spring: set, retarget, step, settled, position |
| `overview.odin` | `overview_geometry`, `overview_limit`, `overview_clamp`, `overview_initial`, `overview_exit`, `overview_scroll` |
| `tiers.odin` | `column_tiers`, `tier_changes`, `snap_target`, `free_commit_camera`, `wheel_axis`, `wheel_scroll_normal` |
| `frame.odin` | `frame`: the combined single-pass operation |
| `consumer/consumer.odin` | Headless `View` that drives the package like `view.rs` |
| `consumer/consumer_test.odin`, `consumer/round3_test.odin` | Tests through the public API only |
| `proofs/Layout.lean` | Lean statements and proofs of the mathematical contracts |
| `layout.qnt` | Quint model: `init`, `step`, `safe`, runs named `*Test` |
| `replay/` | `package main` ITF replay through the public package, plus mutation tests |
| `tests/altered-divider.itf.json` | Checked-in minimized corrupted-weight trace; `verify:strip-layout` requires its rejection |

Imports: production uses `base:runtime`, `core:math`, `core:mem` and `../strip`
only. The consumer imports the package and `../../strip`. The replay imports the
package, `../../strip` and `vendor/raven/quint-odin`. There is no Gekko, gesture,
GPUI, Metal, clock, I/O or Raven import in production code.

## Behavior

* **Stack heights.** Available `A = max(0, H - 4(n-1))`; `A < 80n` gives equal
  shares; otherwise weights are normalized by the largest, positive ones are
  radix-ordered descending, and the unclamped leading group grows while
  `room * w >= 80 * sum` (`include_iff`, `group_floor` in the Lean file).
  Linear, no per-pane removal loop.
* **Drag** uses the current resolved heights, returns the input unchanged for
  `n < 2`, `k >= n-1` or pair height `< 160`, clamps the first height to
  `[80, T-80]`, and forms the pair from half-sums so huge weights do not
  overflow. **Join** is the mean, with a convex running mean as the overflow
  fallback, and 1 for an empty list.
* **Positions.** `Position{whole: i128, frac}` keeps the integer part exact.
  Display x is `pos_diff(rect.x, view_position) * scale`.
* **Spring.** `Camera{target, offset, velocity}`; closed-form step with the old
  values, `dt` clamped to `[0, 1/30]`, strict settle assigns the exact target.
* **Frame.** One `strip.scan_columns` walk; everything else is linear over
  staged rows (radix sort of pane IDs and supplied weights, merges with prior
  history and transitions, one height solve per column). It never calls
  `col_left`, `column_bounds`, `find_pane` or `strip_width`. Banks swap only on
  success.
* **Transitions.** Targets are strip coordinates. On `layout_changed`, live
  transitions are sampled at the caller's elapsed time to become origins; the new
  set is the ascending-ID intersection with unequal rectangles. Without the flag
  the old set continues until 180 ms. The caller owns the clock and restarts it
  when `restarted` is true.
* **Overview.** `overview_exit` returns the clamped position plus D (saturated)
  and `cmd_toggle_overview(45)` then `cmd_focus_column(i)`; it applies nothing.

## Remaining deviations and known gaps

1. **`Layout` allocates its own slices** from one `Capacity`; callers cannot
   supply slices to `frame`, so its banks are disjoint by construction.
   `storage_bytes` is a checked sum; there is no per-family requirement struct.
2. **No instrumentation of strip work.** The tests assert behavior and
   allocation counts, not scan counts, because `Column_Cursor.resolved` is not
   visible from a frame.
3. **Quint scope.** The model is a set of divisible integer cases per kernel,
   two keyed ops, and two op sequences that run the real `frame`. It is not a
   model of the reducer, mode switches or the overview frame; positive-time
   spring integration is not in the model. `safe` for `interrupt` and `tierchg`
   restricts inputs to the listed shapes (two panes; `y` of 0, 90 or 180).
4. **Test expectations were derived by hand** and, for round 3, never run by the
   implementer. A failure may be a wrong expectation: check the arithmetic in
   the test before changing production code. In particular
   `test_snap_target_with_tiny_fraction` expects a tie (first column) for
   fractions below the f64 resolution of the key, as an f64 center comparison
   would give, and `test_frame_display_is_exact_above_2_pow_53` assumes the
   reducer accepts a `2^53`-wide fixed column.
5. **Still uncovered** (see [tests.md](tests.md)): multi-pane donor consume with
   `active_pane != 0`, expel/swap weight identity, mode switch during a running
   transition, header/divider geometry during reorder and overview, odd `D`
   numerators, released `Strip` handles across every API, and large-scale
   linear-cost cases. These need reducer behavior that was not re-read in
   round 3; they are listed, not waived.
6. **Lean** covers none of IEEE arithmetic, `exp`, the radix passes, allocation
   or Odin correspondence. The new proofs were written without running Lean;
   `simp [scan, ...] <;> omega` steps and `Int.le_ediv_of_mul_le` (with an
   `Int.le_ediv_iff_mul_le` fallback) are the likeliest to need adjustment.

## Checks to run

See [tests.md](tests.md). `mise run test:strip-layout` covers parity, Lean,
Quint, replay and both consumer modes.
