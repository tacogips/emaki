# Independent Bento Grid Review

**Verdict: REQUEST CHANGES**

The `odin/bento_grid` package is remarkably well-structured and passes the entire standalone acceptance suite on the first live execution (`odin check -vet`, `deps.py` boundary checks, 32/32 Odin tests in both `-o:none` and `-o:speed` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, `proofs/Grid.lean` with 77 theorems and standard axioms only, `grid.qnt` typecheck + 8/8 directed runs + 100×60 ITF replay + 1000×60 `safe` invariant simulation, 5/5 replay driver self-tests, and `otool -L` clean linkage with zero leaks and zero bad frees).

However, independent source inspection and live reproduction identified **one Medium atomicity defect (`F1`)** and **two Low geometry/initialization defects (`F2`, `F3`)** in production code that violate reviewed invariants from `design.md`:

- **`F1` (Medium — Atomicity violation on preview failure):** `build_preview` (`interact.odin:231-239`) writes directly into `&g.preview` instead of staging into `&g.frame_stage` and swapping on success. When an active drag session already has a valid target and a subsequent `grid_move_pointer` or `grid_move_keyboard` fails with `.Invalid_Geometry`, `grid_view` serves a corrupted partial preview frame (`ncells = 2`, `0` placeholders, `height = 0`) while `has_target` still advertises the old target.
- **`F2` (Low — Fresh `grid_init` frame/metrics mismatch):** `grid_init` (`grid.odin:240-263`) sets `g.metrics = DEFAULT_METRICS` (`width = 1`, `min_column_width = 1`, which is narrow), but leaves `g.frame.narrow = false`. `grid_view(&g).narrow` and `grid_committed(&g)` report `false` until a changing load or metric update occurs.
- **`F3` (Low — Unchecked `+Inf` right edge in wide pairs):** `emit_visual` (`frame.odin:68`) guards `!(x2 + cw > x2)` without `finite(x2 + cw)`, allowing `+Inf` for the second cell's right edge because `+Inf > x2` evaluates to `true` in IEEE-754.

All three findings were reproduced live against `odin/bento_grid` (`.raven/bento-review.0s1wFGUI/repro.log`) and have minimal, surgical fixes plus regression tests.

---

## Independent verification evidence

Neither the implementation nor test turns had shell execution approval, so every check in the `design.md` acceptance block was executed live in the foreground during this review from the repository root (`ODIN_BUILD_ROOT="$PWD/.raven/odin-build"`, `MISE_OFFLINE=1`).

- **Complete acceptance log:** `.raven/bento-review.0s1wFGUI/verify.log` (ends with `exit=0`)
- **Reproducer log (`F1`–`F3`):** `.raven/bento-review.0s1wFGUI/repro.log` (`exit=0`)

| Check | Command | Exit | Result |
| --- | --- | --- | --- |
| Toolchain | `odin version` | 0 | `odin version dev-2026-12-nightly:709b1cf` |
| Static check + vet | `odin check odin/bento_grid -no-entry-point -vet` | 0 | Clean, no warnings |
| Package boundary (`bento_grid`) | `python .agents/skills/odin-package-design/scripts/deps.py odin/bento_grid --forbid vendor/gekko --forbid vendor/raven` | 0 | Closure: `odin/bento_grid` only |
| Package boundary (`replay`) | `python .agents/skills/odin-package-design/scripts/deps.py odin/bento_grid/replay --require odin/bento_grid --forbid vendor/gekko` | 0 | Closure: `odin/bento_grid`, `odin/bento_grid/replay`, `vendor/raven/quint-odin` |
| Odin tests (`-o:none`) | `odin test odin/bento_grid -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/grid-none"` | 0 | 32/32 passed (`1.050838s`), 0 leaks / bad frees |
| Odin tests (`-o:speed`) | `odin test odin/bento_grid -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/grid-speed"` | 0 | 32/32 passed (`39.326ms`), 0 leaks / bad frees |
| Lean proof + axiom audit | `"$d/raven" lean prove odin/bento_grid/proofs/Grid.lean` | 0 | `axiom audit ok` (169 declarations, 77 theorems, only `propext`/`Classical.choice`/`Quot.sound`) |
| Quint typecheck | `"$d/raven" quint check odin/bento_grid/grid.qnt` | 0 | Typecheck clean |
| Quint directed runs | `quint test odin/bento_grid/grid.qnt --match 'Test$' --backend rust --seed=12345 --out-itf "$d/{test}.itf.json"` | 0 | 8/8 passed (`pointerTest`, `keyboardTest`, `cancelTest`, `staleTest`, `hiddenTest`, `fullTest`, `resizeTest`, `rejectTest`; 1558ms); all 8 `.itf.json` non-empty |
| Replay driver self-tests | `odin test odin/bento_grid/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/replay-tests"` | 0 | 5/5 passed (`64.091ms`), 0 leaks / bad frees |
| Replay build + linkage | `odin build odin/bento_grid/replay -vet -vet-packages:main -out:"$d/replay" && otool -L "$d/replay"` | 0 | Links only `/usr/lib/libSystem.B.dylib` |
| Directed ITF replay | `"$d/replay" "$d"/*Test.itf.json` | 0 | `Replayed 8 traces (emaki_bento_grid) leaks=0 bad_frees=0` |
| Random ITF replay (100×60) | `RAVEN_RUNNER=odin/bento_grid/replay "$d/raven" quint test odin/bento_grid/grid.qnt safe 100 60 12345` | 0 | 100/100 traces generated (8145ms) and replayed (`leaks=0 bad_frees=0`) |
| Invariant simulation (1000×60) | `quint run odin/bento_grid/grid.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend rust --verbosity=1` | 0 | `[ok] No violation found` (22853ms at 44 traces/sec) |
| Live real-ITF tamper check | Mutated 5 fields (`rows`, `rev`, `ghost`, `pcells`, `status`) in Quint-generated `#bigint` `pointerTest.itf.json` and ran `"$d/replay"` | 1 (each) | All 5 rejected with exit 1, exact step number, `STATE_MISMATCH`, and target field name |

---

## Actionable findings

### F1 (Medium) — `build_preview` mutates `g.preview` in place, violating atomicity on `.Invalid_Geometry`

- **Location:** `odin/bento_grid/interact.odin:231-239`, `interact.odin:252-254`, `interact.odin:291-293`
- **What happens:** `build_preview` calls `build_frame(&g.preview, ...)` directly against the live preview bank. `build_frame` (`frame.odin:98-100`) immediately zeroes `f.ncells = 0`, `f.nvrows = 0`, `f.height = 0` and writes rows incrementally before returning `false` on overflow. If the session already had a valid preview (`g.session.has_target == true`), a subsequent `grid_move_pointer` or `grid_move_keyboard` whose projected layout overflows `f32` returns `.Invalid_Geometry` and leaves `g.session.has_target == true` pointing at the old `g.session.target`, while `g.preview` is left partially written and corrupted.
- **Live reproduction (`.raven/bento-review.0s1wFGUI/repro.log`):**
  1. Wide grid (`width = 208, min_column_width = 100, column_gap = 8, row_gap = 0`) with rows `[1, 2], [3]` and heights `2.0e38, 2.0e38, 1.0e38` (total height `3.0e38`, valid).
  2. `grid_begin_keyboard(1)` → `grid_move_keyboard(2, .Right)` succeeds: `has_target=true, target=Right_Of(2), ncells=3, height=3e+38`.
  3. `grid_move_keyboard(3, .Down)` projects `[2], [3], [1]` (stacked height `5.0e38` → overflows `f32`), returns `.Invalid_Geometry`.
  4. Calling `grid_view(&g)` now returns: `has_target=true, target=Right_Of(2), ncells=2, ph=0, height=0` — a corrupted partial frame with zero placeholders.
- **Invariant violated:** Invariant 5 (Atomicity, `design.md:17`: "A rejection leaves all published rows, catalog, H, geometry, generations, interaction and prior output intact. Never return partial buffers.") and preview invariant (`design.md:59`: "A valid target lays out the projected visible frame with exactly one placeholder occupying d's resulting cell").
- **Actionable fix:** Stage into the already-allocated `g.frame_stage` inside `build_preview` and swap only on success:
  ```odin
  if !build_frame(&g.frame_stage, &g.live, g.work_order, g.work_lens, nr, g.metrics, d) {
      return false
  }
  g.preview, g.frame_stage = g.frame_stage, g.preview
  return true
  ```
  Add regression tests for both `grid_move_keyboard` and `grid_move_pointer` verifying that an `.Invalid_Geometry` move preserves the previous `grid_view` cells, height, placeholder, and target verbatim.

### F2 (Low) — `grid_init` leaves `g.frame.narrow = false` despite `DEFAULT_METRICS` being narrow

- **Location:** `odin/bento_grid/grid.odin:102-105`, `grid.odin:240-263`
- **What happens:** `DEFAULT_METRICS` is `{width = 1, min_column_width = 1}`, for which `is_narrow(DEFAULT_METRICS)` is `true` (`1 < 2*1 + 0`). `grid_init` zeroes `g^ = {}` (setting `g.frame.narrow = false`) and assigns `g.metrics = DEFAULT_METRICS` without initializing `g.frame.narrow`. Consequently, `grid_view(&g).narrow` and `grid_committed(&g)` report `false` immediately after `grid_init` and remain `false` after no-op `grid_load(nil, {}, nil)` or `grid_set_metrics(..., DEFAULT_METRICS)` calls, whereas transitioning to wide metrics and back to `DEFAULT_METRICS` reports `narrow = true`.
- **Live reproduction (`.raven/bento-review.0s1wFGUI/repro.log`):**
  `init_narrow=false committed_narrow=false after_noops=(Ok/false, Ok/false) narrow=false after_roundtrip_narrow=true`.
- **Actionable fix:** Set `g.frame.narrow = is_narrow(g.metrics)` in `grid_init` (line 261) and add a unit assertion in `test_empty_frame_has_zero_height` (or a new test).

### F3 (Low) — `emit_visual` allows `+Inf` for a wide pair's second cell right edge (`x2 + cw`)

- **Location:** `odin/bento_grid/frame.odin:66-70`
- **What happens:** In `emit_visual`, line 68 checks:
  ```odin
  if !finite(cw) || !finite(x2) || !(cw > 0) || !(m.x + cw > m.x) || x2 < m.x + cw || !(x2 + cw > x2) {
      return 0, false
  }
  ```
  Because `+Inf > x2` is `true` in IEEE-754, an overflow in `x2 + cw` (or `m.x + cw`) bypasses the `!(x2 + cw > x2)` guard. When `m.width = max(f32)` and `m.column_gap = transmute(f32)(u32(0x72ffffff))` (just below half-ULP of `max(f32)` and above half-ULP of `max(f32)/2`), `m.width - m.column_gap` rounds to `max(f32)`, `x2` rounds up to `2^127`, and `x2 + cw` overflows to `+Inf`, yet `grid_set_metrics` returns `{.Ok, true}`.
- **Live reproduction (`.raven/bento-review.0s1wFGUI/repro.log`):**
  `status=Ok c1.x=1.7014118e+38 c1.w=1.7014117e+38 c1.x+c1.w=+Inf finite=false`.
- **Actionable fix:** Add `!finite(m.x + cw) || !finite(x2 + cw)` to the guard at `frame.odin:68`, and add a regression test for the `width = max(f32), column_gap = 0x72ffffff` case.

---

## Audit summary against sources

### 1. Functional parity & deliberate corrections vs Rust `6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit/bento_grid.rs`

| Area | Verification against Rust & `design.md` | Status |
| --- | --- | --- |
| **Normalization (`grid_load`)** | Matches Rust `normalize` / `from_ordered`: catalog deduplication keeps first occurrence and height, `hidden` intersected with catalog, saved rows keep first global occurrence of valid IDs and chunk into pairs + trailing singleton without merging across empty/row boundaries, unseen catalog members appended as singletons in catalog order. Validates `Raw_Rows` monotonic spans and positive finite heights before mutating staging. | Holds |
| **Visibility (`grid_visibility`, `grid_set_visible`, `grid_toggle_visible`, `grid_visible_rows`, `grid_all_items`)** | Flattens including hidden items, filters displayed rows without merging, preserves hidden positions across drags, allows hiding all items. Deliberate corrections (unknown IDs rejected on mutation and distinguished via `known` in queries) match `design.md:32`. | Holds |
| **Drop table (`project_rows`, `grid_preview_rows`, `grid_drop`)** | Exact match to Rust `projected_rows` for all 4 placements on single and full rows after removing `d`, including same-row reorder (`[A,B]` → `[B,A]`), hidden-partner full-row fallback (`[A,B],[C]` with `B` hidden → `[C],[A,B]`), and full-row equality for `changed`. Deliberate corrections (`Unknown_Id`, `Same_Id`, `Hidden_Id` precedence; no silent normalization on failed drop) match `design.md:32`. | Holds |
| **Row hit classification (`classify_drop`, `frame_hit_row`, `frame_hit_cell`, `resolve_pointer`)** | Half-open `[x, x+w) × [y, y+h)` bounds; gutter hits row (not cell); vertical gaps and outside miss; thresholds `y < 0.22`, `y > 0.78`, `x < 0.5` (1 candidate), `y < 0.5` (2 candidates), middle rule at exact `0.22`/`0.78`; rejects NaN, ±Inf, outside `[0, 1]`, 0 or >2 candidates before comparison. Narrow mode splits pairs into full-width visual rows sharing `logical_row` while preserving 4-way intents. | Holds |
| **Frame geometry (`build_frame`, `emit_visual`, `grid_set_metrics`)** | Wide threshold `W >= 2M + G` unless `force_single`; column width `(W - G)/2`, row height `max(h0, h1)`, stretched pair cells, zero height for empty. **Defects `F2` (initial `frame.narrow`) and `F3` (`finite(x2 + cw)`).** | Partial (`F2`, `F3`) |
| **Interaction & session protocol (`interact.odin`)** | Pointer & keyboard begin/move/commit/cancel, monotonic checked revision/token counters (never reusing tokens), precedence (idle → stale revision → stale token → wrong mode), release-point re-resolution on `grid_commit_pointer` (`No_Target` on miss without committing old target), unchanged commit clears session without advancing revision, changed external edit retires session while no-op preserves it. **Defect `F1` (`build_preview` non-atomic on `.Invalid_Geometry`).** | Partial (`F1`) |

### 2. Lean proof correspondence (`odin/bento_grid/proofs/Grid.lean`)

- **Check result:** `raven lean prove odin/bento_grid/proofs/Grid.lean` passed with `-DwarningAsError=true`, 169 declarations, 77 theorems, zero `sorry`/`admit`, and only standard axioms (`propext`, `Classical.choice`, `Quot.sound`).
- **Correspondence:** `removeD`, `findAnchor`, `place`, and `moveTo` match `grid.odin:project_rows` for normalized (unique-ID) rows. `moveTo_total`, `findAnchor_split`, and `anchor_unique` prove unique anchor resolution from `a ≠ d` and `a ∈ flat rows` without circular assumptions. `place_*` plus the three `decide` examples verify all table cells and fallback cases. `moveTo_widths`, `moveTo_count_dragged`, `moveTo_strip_seq`, `moveTo_conserves`, `moveTo_hidden_order`, `moveTo_visible_projection`, `commit_reject`, and `commit_preview` cover all obligations in `design.md:77`.
- **Scope note:** `moveTo` rejects missing anchors and self-drops (`findAnchor d (removeD d rows) = none`), while unknown-`d` and hidden-endpoint guards are enforced in Odin (`validate_drop`) and Quint (`dropStatus`) rather than inside `moveTo`; this boundary is honestly stated in `Grid.lean:29-32`.

### 3. Quint model & executable replay (`grid.qnt`, `replay/main.odin`, `replay/replay_test.odin`)

- **Model & invariant:** `grid.qnt` models `CAP = 4`, `LIMIT = 6`, 4 metric presets, all 11 operations, exact integer hit inequalities matching f32 thresholds on the sampled coordinates, and an independent `safe` invariant (`membership`, `counters`, `sessionOk`, `geometryOk`, `rejectionIdentity`, `stepEffects`). All 8 required directed tests pass and export non-empty ITF traces; `safe` holds across 1000×60 simulated traces.
- **Replay driver:** `replay/main.odin` decodes all 15 variables and nested records strictly (exact fields, JSON types, integer ranges, list lengths, enum bounds, canonical unused inputs, single leading `init`), drives `emaki_bento_grid` exclusively via public procedures, derives `prev` witnesses from the actual prior grid state, and compares every field (including `rows` with row breaks, `cat`, `hid`, `rev`, `issued`, `metric`, all 14 `sess` fields, `cells`, `pcells`, `ghost`, and all 8 `prev` fields).
- **Tamper verification:** Both `replay_test.odin` (5/5 passing, 45+ single-field mutations + stream/schema/type corruptions) and our live tamper test against Quint-generated `#bigint` `pointerTest.itf.json` fail with exit 1 and exact step + field diagnostics.

### 4. Ownership, memory & package boundary (`odin-package-design`)

- **Dependency closure:** `odin/bento_grid` imports only `core:mem` (zero Gekko, Metal, GPUI, or Raven dependencies). `replay` imports only `odin/bento_grid`, `vendor/raven/quint-odin`, `core:mem`, `core:os`, and links only `/usr/lib/libSystem.B.dylib`.
- **Allocation & lifetime:** `grid_init` performs all 21 slice allocations once from the supplied allocator and unwinds cleanly on partial failure (verified by `test_init_failure_unwinds_every_partial_allocation` across all 21 failure points). Warm pointer moves (10,000 iterations) and 200 rounds of all edit/query paths perform 0 allocations on both the grid allocator and `context.temp_allocator`, with 0 leaks / bad frees in both `-o:none` and `-o:speed`.

---

## Non-blocking informational notes

- **N1 (Info) — `grid_load` revision parameter (`grid.odin:402`, `implementation.md`):** Unlike `grid_set_visible`, `grid_toggle_visible`, `grid_drop`, and `grid_set_metrics`, `grid_load` does not take `expected: u64`. `tests.md:49` notes this as intentional for catalog replacement, while `design.md:63,71` states "Require matching expected revision on edits and begin" and lists normalization under external edits. Document this explicitly under "Choices the design left open" in `implementation.md` (or add `expected: u64` if callers need stale-revision guarding on reloads).
- **N2 (Info) — Exported internal storage types (`grid.odin:127-165`):** `Frame`, `Index_Entry`, `Bank` (and `Session.slot`) are currently public rather than `@(private)`. Marking internal storage structs private (while keeping `Grid`, `Session`, `View`, `Cell`, `Visual_Row` public) would tighten the encapsulation requested in `design.md:7` and `odin-package-design`.
- **N3 (Info) — `context.allocator` tracking in allocation regressions (`grid_test.odin:1323-1356`, `integration_test.odin:413-446`):** Both allocation regression tests track the grid's supplied allocator and `context.temp_allocator`, but do not swap `context.allocator` to a `Tracking_Allocator` during the hot loop (`design.md:93` asks for "context, temporary and supplied allocators"). Code inspection confirms zero `context.allocator` calls outside `grid_init`, so this is non-blocking, but adding a `context.allocator` tracker makes the test catch accidental balanced alloc/free regressions too.
- **N4 (Info) — Minor Quint/replay observations (`grid.qnt:51-54, 461-466`, `replay/main.odin:538-540`):**
  - `Prev` in `grid.qnt` omits `metric` and `sess.hasT/tk/ta/px/py`, so `rejectionIdentity` does not check those fields on rejected `metrics` / pointer moves (covered in `pointerTest` and native `Snapshot` tests). Across the 100×60 random traces, all 11 ops and all 13 modeled statuses occur, though all 16 successful random `move_ptr` steps were misses (pointer-move hits are covered deterministically by `pointerTest`).
  - `replay/main.odin:538-540` stores `temp_allocator`-backed `st.prev` slices and step-arena-backed `st.inp` slices inside `State`; safe under `q.run_step` (both are compared before step teardown and overwritten on the next step), though zeroing them or using static `op` literals avoids dangling pointers between steps.
- **N5 (Info) — Stale "not executed" headers (`implementation.md:5`, `tests.md:3-5`):** Both docs still report that nothing has been compiled, run, or proved. Refresh them after applying `F1`–`F3` and re-running the acceptance block.
