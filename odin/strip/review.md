# odin/strip Independent Review

## Verdict: REQUEST CHANGES

The production package (`strip.odin`, `geometry.odin`), Lean proofs (`proofs/Strip.lean`), Quint specification (`strip.qnt`), ITF replay driver (`replay/main.odin`), package boundary (`deps.py`), and independent Rust oracle comparison (`parity:strip`, 4,480/4,480 transitions at both `-o:none` and `-o:speed`) are sound and pass all automated checks.

However, the package cannot be accepted as-is because the newly added `boundary_test.odin` **fails** `odin test odin/strip` at both optimization levels (`-o:none` and `-o:speed`), breaking `mise run test:strip` and `mise run test`, and the package documentation (`tests.md`, `implementation.md`) is out of sync with actual verification status.

---

## Verification Evidence

All commands were executed in the foreground from `/Users/taco/gits/tacogips/emaki` with complete logs preserved under `.raven/strip-review-logs/`.

| Check | Command | Exit | Result | Complete Log Path |
| --- | --- | --- | --- | --- |
| Package boundary | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip --forbid vendor/gekko` | `0` | Pass (`odin/strip` only; no Gekko/GUI/IO deps) | `.raven/strip-review-logs/deps.log` |
| Rust oracle parity | `mise run parity:strip` | `0` | Pass (Matched 4480 Rust carousel transitions at `none` and `speed`) | `.raven/strip-review-logs/parity-strip.log` |
| Lean + Quint + Replay | `mise run verify:strip` | `0` | Pass (Lean: 149 decls, 102 theorems, standard axioms only; Quint: 6/6 named `*Test` runs pass; replay tests: 4/4 pass; 6 named ITF traces + 100 seeded Raven traces replayed with `leaks=0 bad_frees=0`; 1000-sample `quint run` invariant `safe` pass) | `.raven/strip-review-logs/verify-strip.log` |
| Odin tests (`-o:none`) | `mise exec -- odin test odin/strip -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-review-tests-none` | `1` | **FAIL** (30/31 pass; 1 failed: `emaki_strip.test_boundary_ids_and_absolute_focus` at `boundary_test.odin:50`) | `.raven/strip-review-logs/odin-test-none.log` |
| Odin tests (`-o:speed`) | `mise exec -- odin test odin/strip -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-review-tests-speed` | `1` | **FAIL** (30/31 pass; 1 failed: `emaki_strip.test_boundary_ids_and_absolute_focus` at `boundary_test.odin:50`) | `.raven/strip-review-logs/odin-test-speed.log` |

---

## Actionable Findings

### 1. [Blocking] Incorrect event expectation in `boundary_test.odin` breaks `odin test odin/strip`

- **Location:** `odin/strip/boundary_test.odin:41-50` (`test_boundary_ids_and_absolute_focus`)
- **Observed failure:**
  ```
  [boundary_test.odin:50:test_boundary_ids_and_absolute_focus()] close unfocused max id: event count 2 want 3
  ([Layout_Changed, Pane_Removed(18446744073709551615), ...])
  ```
- **Root cause:**
  1. Lines 15–16 insert `max(u64)` then `0`, yielding columns `[[max(u64)], [0]]` with `focus = 1` (pane `0`).
  2. Line 41 executes `cmd_swap_columns(false)`, moving `[0]` to column `0` and `[max(u64)]` to column `1`, with `focus = 0` (pane `0`).
  3. Line 49 closes `max(u64)`, which is at column `1` (to the **right** of `focus = 0`).
  4. Closing a column to the right of `focus` leaves `focus = 0` and focused pane `0` unchanged, so the reducer correctly emits `{Layout_Changed, Pane_Removed(max(u64))}` (2 events), NOT `Focus_Changed`.
  5. Line 50 asserts `{ev_layout(), ev_focus(0, true, 0), ev_removed(max(u64))}` under the stale comment `"focus index moves to 0 with the same ID"`.
- **Action:** Either:
  - Swap right (`cmd_swap_columns(true)`) before closing `max(u64)` so `max(u64)` is at column `0` and focus actually shifts from `1` to `0` (testing index shift while keeping the same ID), or
  - Change line 50 (and its comment) to expect `{ev_layout(), ev_removed(max(u64))}` for closing an unfocused column to the right of focus.
  Then re-run `mise run test:strip`.

### 2. [Major] Contradictory / stale verification status in `tests.md` and `implementation.md`

- **Locations:**
  - `odin/strip/tests.md:3-10, 29-31`
  - `odin/strip/implementation.md:91-99`
- **Issue:**
  - `tests.md` still reports `## Status: NOT RUN` and repeats the incorrect description of `test_boundary_ids_and_absolute_focus` (`"Closing an unfocused ID moves the focus index and keeps the same pane"`).
  - `implementation.md` lines 91–99 claim `mise run test:strip` passes all checks, which is false while `boundary_test.odin` fails `odin test odin/strip`.
- **Action:** After fixing `boundary_test.odin` and running `mise run test:strip` cleanly, update `tests.md` (and verify `implementation.md` accurately reflects the passing run and test inventory).

### 3. [Minor] Doc comment on public `resolve_width` contradicts its fallback behavior

- **Location:** `odin/strip/geometry.odin:25-43`
- **Issue:** The doc comment at lines 27–28 states:
  > `An unknown kind resolves like a zero proportion (the viewport); apply rejects such specs before storing them.`
  In the implementation, `w: u64` is zero-initialized and `switch spec.kind` handles only `.Fixed` and `.Proportion`. For an unknown `Width_Kind`, neither branch runs, so `w` remains `0` and `resolve_width` returns `max(min_width, 0) == min_width`, not `max(min_width, viewport)`.
- **Action:** Either update the doc comment to state that an unknown kind resolves as `0` (clamped to `min_width`), or add a fallback branch setting `w = viewport` to match the comment (and add a unit test if keeping the fallback contract).

### 4. [Minor] Unasserted pre-state variables in `test_capacity_overflow_is_atomic`

- **Location:** `odin/strip/alloc_test.odin:216-245`
- **Issue:** Lines 216–218 capture `before`, `addrs`, and call `fault_reset(&f, -1)` before testing `Capacity_Overflow` on `Insert_Column_After` and `Open_Adjacent`, then discard `before` and `addrs` at lines 243–244 (`_ = before`, `_ = addrs`) without asserting that the view, backing addresses, or `f.calls == 0` were preserved across those two failed commands.
- **Action:** Assert `views_equal(&before, &post)`, unchanged `backing_addrs`, and `f.calls == 0` immediately after the loop at line 223.

### 5. [Info / Non-blocking] Minor polish and scope notes

- **`odin/strip/strip.odin:455-459` (`stage_insert`):** `need := s.ncols + 1` is computed one line before `if s.ncols >= s.limit_columns`. Because `init` sets `limit_columns = max(int) / size_of(Stack)`, `s.ncols` cannot reach `max(int)` in normal use, but placing the guard before `need := s.ncols + 1` makes the no-wrap comment unconditionally true even if a test overrides `limit_columns`.
- **`odin/strip/proofs/Strip.lean:216` (`target_contains`):** Assumes strict `r - l < v`; exact fit `r - l = v` is covered separately by `target_wide` (returning `l`). Adding a `r - l ≤ v` corollary would match `design.md` directly.
- **`odin/strip/proofs/Strip.lean:416` (`scan_exact`):** Proves set membership equivalence (`j ∈ scanX ...`) rather than strict index ordering/uniqueness (guaranteed by `mkSpans`/`scanX` structure and checked dynamically in Odin/Quint).
- **`odin/strip/replay/main.odin:496-503`:** When the expected strip is empty (`!want_has`), `compare` checks `snap.has_focus_pane == false` but does not assert `snap.focus_pane == 0`.

---

## Independent Audit Summary

### Functional Parity & Intentional Redesigns
Reviewed against `.raven/strip-reference/crates/emaki-core/src/strip.rs`, `strip/geometry.rs`, `strip/command_tests.rs`, `.raven/strip-reference/proofs/Emaki/CarouselStrip.lean`, and GPUI consumers under `.raven/strip-reference/crates/emaki-gpui/src/kit/carousel_strip/`.

- **All 14 commands:** Reduction, local effects, camera targeting (`Never`, `Always`, `On_Overflow`), `SetCameraX` clamping, `ToggleOverview` zoom clamping `[20, 100]` without retargeting, `CycleWidthPreset` widened cross-product matching (`1/3 -> 1/2 -> 2/3 -> 1/1 -> 1/3`, clearing maximize), `ToggleMaximize` preserving stored spec, `ExpelActiveFromFocused` preserving source maximize and inheriting stored width unmaximized, and `OpenAdjacent` in-place activation vs fresh insertion all match `strip.rs` and `design.md`.
- **Ordered events:** Exact 5-event order (`Layout_Changed`, `Focus_Changed`, `Camera_Target`, `Mode_Changed`, `Pane_Removed`), each at most once, derived from committed differences of stored state, with unused payload fields zeroed and inline `[5]Event` value storage. Verified across 4,480 Rust oracle transitions, 420 differential seeds, 6 named Quint scenarios, and 100 random Quint traces.
- **Intentional redesigns verified:**
  1. `Insert_Column_After` rejects duplicate IDs with `.Duplicate_Pane`, zero events, zero allocations, and no state/epoch mutation; `Open_Adjacent` handles reuse.
  2. `Consume_Right_Into_Focused` preserves the donor stack's surviving active pane identity via `remove_pane_at` (`[B,C,D]` with `C` active leaves `C` active at `0`).
  3. Emptying the strip (including closing the last pane with nonzero camera) resets `camera` to `0` while preserving `min_width`, `gap`, `center`, and `mode`.
  4. Full `u64` saturating coordinate arithmetic, exact `u128` ratio products before saturation, saturated `camera + viewport` in `target_camera_x`, and `i128` signed shift arithmetic (no `min(i64)` negation).
  5. `visible_columns` rejects `start >= end` (`ok == false`), skips collapsed `[x, x)` and saturated `[MAX, MAX)` tails, and runs in O(n) time / O(1) space with at most one width resolution per visited column.
- **GPUI consumer coverage:** `snapshot`, `column_at`, `pane_at`, `find_pane`, `focused_bounds`, `scan_columns`, `visible_columns`, and overview helpers (`overview_extent`, `overview_clamp_position`, `overview_initial_position`, `overview_range`) cover `view.rs`, `tiers.rs`, `overview.rs`, `input.rs`, and `stack.rs` without pulling Gekko, GPUI, Metal, timers, gestures, or I/O into `odin/strip`.

### Invariants & Ownership
- **Single-owner lifecycle:** `init` allocates nothing, rejects `nil`, live slots, zero `min_width`, out-of-range `Center_Mode`, nil allocator, and allocators reporting features without `.Free`. Self-pointer `owner` detects shallow copies and released slots; `release` is idempotent and clears shallow copies without double-freeing.
- **Allocation-safe transactions:** `stage_insert` (used by `Insert_Column_After`, absent `Open_Adjacent`, and `Expel_Active_From_Focused`) and `consume_right` stage all fallible allocations before mutating live state; on failure staged buffers are freed via `stage_abort`, leaving live state, backing addresses, epoch, and cursors intact with zero events. Shrinking/read/non-growing operations never allocate (verified statically: only `base:runtime` and `core:mem` are imported, zero `context.temp_allocator` usage; and dynamically via `Fault` allocator tests and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`).
- **Cursor lifetime:** `epoch` increments on every successful `apply` and on `release`/`init`, cleanly expiring borrowed `Column_Cursor` instances across edits and release/re-init cycles while keeping them live across failed/rejected `apply` calls.

### Proof & Model Correspondence
- **Lean (`proofs/Strip.lean`):** 102 theorems verified with standard axioms only (`propext`, `Classical.choice`, `Quot.sound`), no `sorry`/`admit`/custom axioms. Definitions (`satAdd`, `rightEdge`, `nextLeft`, `ratio`, `target`, `shifted`, `repair`, `scanX`) closely correspond to `geometry.odin` and `strip.odin`, with explicit domain bounds (`MAXC = 2^64 - 1`, `product_fits` in `u128`, `shift_sum_fits` in `i128`). Scope boundaries (mathematical functions only; native memory/correspondence verified by Odin tests and replay) are honestly documented.
- **Quint & Replay (`strip.qnt`, `replay/main.odin`):** Models all 14 actions with an independent single-state `safe` invariant (`structOk`, `uniqueOk`, `zoomOk`, `configOk`, `conservationOk`, `eventsOk`, `cameraOk`, `statusOk`), exercises all 14 commands across the 6 named `*Test` runs, and replays through the public Odin API without seeding actuals from expected outputs. Corrupted expectations (`altered-camera.itf.json`), unknown ops, and malformed rows are verified to fail cleanly with zero leaks.
