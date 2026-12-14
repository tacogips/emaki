# Review: `odin/diff` (Myers Diff, Checked Application, Split-Pane Alignment)

- **Baseline:** `6937479572a8e8fa83aecd514469fa73a44d409d` (`.raven/emaki-baseline/crates/emaki-core/src/diff.rs`, `.raven/emaki-baseline/crates/emaki-core/tests/lean_oracle.rs`, `.raven/emaki-baseline/proofs/Emaki/Diff.lean`)
- **Targets reviewed:** `odin/diff/diff.odin`, `odin/diff/diff_test.odin`, `odin/diff/proofs/Diff.lean`, `odin/diff/diff.qnt`, `odin/diff/replay/main.odin`, `odin/diff/design.md`, `odin/diff/implementation.md`, `odin/diff/tests.md`; cross-checked against `tests/diff_oracle/{check.py,reference.py,reference.rs,main.odin}`
- **Verdict:** **APPROVE** — Functional parity with the Rust baseline, Myers tie-breaking and script ordering, checked application, limit semantics, saturating split alignment, compact `O((r+1)^2)` frontier storage, unsigned overflow guards, ownership/OOM recovery, core Lean proofs, and Quint model/replay all verify cleanly. Independent foreground execution of the full verification suite passes with zero defects, zero memory leaks, and zero bad frees: all 27 Odin unit tests (`-vet`, `-o:speed`, `-disable-assert` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`), Rust differential parity (`17,689` Myers scripts and `1,296` hunk alignments matched in both `-o:none` and `-o:speed`), Lean proof & axiom audit (`322` declarations, `179` theorems, standard axioms only), Quint typecheck, `500x60` invariant simulation, all `15` deterministic `*_run` witnesses (including real replay), and `100x60` random replay (`6,100` states, `leaks=0 bad_frees=0`). Only four low-severity, non-blocking documentation/comment/test-hardening items remain.

---

## Independent verification results

All commands were executed independently in the foreground from the repository root with complete logs saved under `.raven/`. No code files, `mise.toml`, or files outside `odin/diff/review.md` were edited.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Odin check (`diff`, `-vet`) | `odin check odin/diff -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/diff-review-check.log`) |
| Odin check (`replay`, scoped `-vet`) | `odin check odin/diff/replay -vet -vet-packages:main,diff` | `0` | Clean, 0 warnings/errors (`.raven/diff-review-replay-check.log`) |
| Odin check (`replay`, unscoped `-vet`) | `odin check odin/diff/replay -vet` | `1` | Fails on 4 pre-existing `-vet` diagnostics in `vendor/raven/quint-odin/{replay,contract,itf}.odin`; `odin/diff/replay` itself is clean (`.raven/diff-review-replay-check-all.log`) |
| Odin unit tests (`-vet`) | `odin test odin/diff -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/diff-review-tests` | `0` | **27/27 passed** in 865.941ms, 0 leaks, 0 bad frees (`.raven/diff-review-test.log`) |
| Odin unit tests (`-o:speed`) | `odin test odin/diff -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -o:speed -out:.raven/diff-review-tests-speed` | `0` | **27/27 passed** in 145.356ms, 0 leaks, 0 bad frees (`.raven/diff-review-test-speed.log`) |
| Odin unit tests (`-disable-assert`) | `odin test odin/diff -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -disable-assert -out:.raven/diff-review-tests-noassert` | `0` | **27/27 passed** in 776.58ms, 0 leaks, 0 bad frees (`.raven/diff-review-test-noassert.log`) |
| Rust differential parity | `python -B tests/diff_oracle/check.py` | `0` | Matched `17,689` Rust Myers scripts (exact tags, values, `cost-1` limit misses, `apply_diff` round trips and mutation rejections) and `1,296` hunk alignments in both `-o:none` and `-o:speed` (`.raven/diff-review-parity.log`) |
| Lean proofs & axiom audit | `RAVEN_LEAN_SRC=odin/diff/proofs .raven/raven lean prove odin/diff/proofs/Diff.lean` | `0` | `axiom audit ok: odin/diff/proofs/Diff.lean (322 declarations, 179 theorems, only propext/Classical.choice/Quot.sound)` (`.raven/diff-review-lean.log`) |
| Quint typecheck | `.raven/raven quint check odin/diff/diff.qnt` | `0` | Clean (`.raven/diff-review-quint-check.log`) |
| Quint invariant simulation | `quint run odin/diff/diff.qnt --invariant=safe --max-samples=500 --max-steps=60 --seed=12345` | `0` | `[ok] No violation found` across 500x60 traces (`.raven/diff-review-quint-run.log`) |
| Quint deterministic witnesses | `quint test odin/diff/diff.qnt --main diff --match '_run$' --backend typescript --seed=12345 --out-itf '.raven/diff-review-{test}.itf.json'` | `0` | **15/15 passing** in 17ms (`.raven/diff-review-quint-test.log`) |
| Witness ITF replay on real Odin | `odin build odin/diff/replay -vet -vet-packages:main,diff -out:.raven/diff-review-replay && .raven/diff-review-replay .raven/diff-review-*_run.itf.json` | `0` | `Replayed 15 traces (emaki_diff) leaks=0 bad_frees=0` (`.raven/diff-review-replay-build.log`, `.raven/diff-review-witness-replay.log`) |
| Quint random replay (`safe`) | `RAVEN_RUNNER=odin/diff/replay .raven/raven quint test odin/diff/diff.qnt safe 100 60 12345` | `0` | `Replayed 100 traces (emaki_diff) leaks=0 bad_frees=0` across `6,100` states: `init` 100, `diff` ok 1,505 / miss 447, `apply` ok 452 / reject 1,544, `align` 2,052 (`.raven/diff-review-replay.log`, `.raven/diff-review-trace-stats.log`) |

---

## Independent audit summary

### 1. Functional parity & public API (`diff.odin`, `design.md`)
- **Public contract:** `Op_Kind`, `Diff_Op($T)`, `Status`, `Hunk`, `Split_Hunk_Alignment`, `myers_diff`, `apply_diff`, and `align_hunk` in `diff.odin:30-58, 79-86, 411-419, 470` match `design.md:27-48` exactly (`align_hunk` adds `proc "contextless"`, which is strictly stronger and call-compatible). All internal types, constants, and helpers (`Point`, `MAX_INT_U64`, `myers_diff_impl`, `grow_points`, `one_sided`, `fits_ops`, `fits_bytes`, `backtrack`, `walk`) are `@(private)`.
- **Myers recurrence & tie-breaking:** Mapping diagonal `k = 2*j - d` onto active slots `0..d` in immutable flat row slices (`prev := pts[start - int(d):start]`, `row := pts[start:int(need)]`) preserves exact parity with Rust's `trace[d]` snapshot and `v[idx - 1] < v[idx + 1]` rule (`prev[j - 1].x < prev[j].x`). Forced boundaries (`j == 0` inserts, `j == d` deletes), snake extension (`x < n && y < m && a[int(x)] == b[int(y)]`), first-finish termination (`x >= n && y >= m`), and backtracking emission/reversal match `.raven/emaki-baseline/crates/emaki-core/src/diff.rs` bit-for-bit.
- **Early exits & shortcuts:** The length-gap guard (`gap > min(max_cost, n + m)` -> `.Limit_Exceeded`) is sound by `gap_bound`; the empty-empty and one-sided shortcuts (`one_sided`) produce identical scripts to the general search (verified exhaustively against `myers_diff_impl(..., shortcut=false)`).
- **First-finish exactness:** Because snake extension never steps past `x == n` or `y == m`, any path overshooting an edge (`x > n` or `y > m`) at depth `d` contains a post-edge edit with no subsequent snakes that can be dropped to finish at depth `d - 1`; thus the first finish satisfies `x == n && y == m`, justifying `walk`'s entry check (`diff.odin:311`).
- **Checked application & provenance:** `apply_diff` validates the full script before allocating, rejects unknown `Op_Kind` tags, mismatches, exhausted input, and trailing input with `nil, .Invalid_Script`, returns `nil, .Ok` for empty outputs, and copies `o.value` from `ops` for `.Equal`/`.Insert` (matching Rust `x.clone()` provenance).
- **Split-pane alignment:** `align_hunk` branches before unsigned subtraction (`h.a_to - h.a_from if h.a_to > h.a_from else 0`) and computes fillers as `inserted - paired` / `deleted - paired`, matching Rust's `saturating_sub` across all `u64` endpoints with no signed casts or additions of the two lengths.

### 2. Invariants, numeric guards, scratch bounds & ownership
- **Compact scratch:** `pts` starts empty and grows from `16` points by doubling on demand; total scratch through depth `r` is `O((r+1)^2)` points and never scales with `max_cost`. Confirmed by `trivial_inputs_do_not_reserve_budget` (with `max(u64)` budget) and `large_identical_lines` (`100,000` lines at budget `0`).
- **Overflow & signed-conversion safety:** `#assert(size_of(int) == 8)` and `#assert(size_of(uint) == 8)` enforce 64-bit assumptions. `n + m`, `d + 1`, `used + row_len`, coordinate increments (`p.x + 1`, `p.y + 1`), and `cx + step` all use `intrinsics.overflow_add`. Allocations are bounded by `fits_bytes` / `fits_ops` and `max_pts := MAX_INT_U64 / u64(size_of(Point))`. Narrowing to `int` occurs only after `x < n`, `y < m`, `need <= len(pts) <= max_pts`, or `fits_bytes`/`fits_ops`.
- **Ownership & OOM recovery:** Inputs are read-only borrows (overlapping slices work cleanly); `pts` is freed via immediate `defer`; `grow_points` frees `old` only after the replacement allocation succeeds, keeping the old owner intact on failure; `backtrack` frees `ops` on defensive failure; empty and error results return `nil`. Fault sweeps fail every allocation in turn across search growth, limit misses, one-sided, identical, and `apply_diff` with `live == 0` and clean reuse; invalid scripts perform `0` allocations.

### 3. Lean proof correspondence (`proofs/Diff.lean`)
- Pure core Lean (no Mathlib, no `sorry`/`admit`/`partial`/`unsafe`/custom axioms; verified by `.raven/raven lean prove`).
- Covers every theorem family specified in `design.md`:
  - Checked application: `applyDiff_sound`, `applyDiff_complete`, `applyDiff_iff`, `applyDiff_none_iff`, `diffSource_take_prefix`.
  - Algebraic script laws: `diffSource_append`, `diffTarget_append`, `cost_append`, `len_source`, `len_target`, `cost_eq_counts`, `script_balance` (`n + m = 2 * eqCount + cost`), `gap_bound`.
  - Reconstruction: `build`, `build_source`, `build_target`, `build_cost`, `build_apply`, `back`, `back_reverse` (directly modeling the backward emission order written from the end of `out` in `walk`).
  - Frontier & slot arithmetic: `advanceX_eq_max`, `advanceX_ge_candidates`, `advanceX_equal`, `tie_prefers_insertion`, `slot_insert`, `slot_delete`, `boundary_slots_valid`, `extend_diag`, `slot_recovery`, `retreat_insert`, `retreat_delete`, `retreat_count`.
  - Split alignment: `alignHunk_balanced`, `alignHunk_heights`, `alignHunk_excess`, `alignOdin_eq` (bridging baseline `alignHunk` to Odin's branching `alignOdin`), `alignHunk_reversed_a`.
- Scope boundaries are stated transparently in `Diff.lean:24-27`: global shortest-path optimality, first-finish exactness, machine integer bounds, and allocator behavior are outside Lean and covered by `diff_test.odin`, `diff.qnt`, `replay/main.odin`, and `tests/diff_oracle`.

### 4. Quint model & replay (`diff.qnt`, `replay/main.odin`)
- `diff.qnt` uses independent definitions throughout: filtered projections (`srcProj`/`tgtProj`), subsequence-enumeration LCS (`subseqs`/`lcsLen`/`minCost`), and branching hunk spans (`span`/`alignOf`). `step` deliberately generates valid projections, random words, truncated/extended sources, and mutated final elements so both accept and reject paths are sampled.
- `replay/main.odin` decodes only `op` and `inp` into `Action` (never reading `res` during `apply_init`/`apply_step`), calls the real `diff.myers_diff`, `diff.apply_diff` (including invalid scripts), and `diff.align_hunk`, rejects `.Overflow`/`.Allocation_Failed`, independently checks source/target projections, cost, round-trip application, exact status tags (`Ok`, `Limit_Exceeded`, `Invalid_Script`), and all five alignment fields, and frees all cloned state each step (`leaks=0 bad_frees=0`).

### 5. Unit tests (`diff_test.odin`)
- All 27 tests cover the full `design.md` acceptance matrix:
  - Exhaustive small-alphabet tests (`3,969` binary `<= 5`, `14,641` ternary `<= 4`, `7,225` quaternary `<= 3`) against both an independent prefix-LCS minimum-cost DP (`min_cost_dp`) and a literal signed-diagonal Rust recurrence (`ref_myers`), plus shortcut vs general agreement.
  - Hand-derived tie/order fixtures, Rust unit examples, element diversity (NUL/255 bytes, CRLF, distinct buffers with provenance pointer check, comparable structs, large `u64`, overlapping slices, non-mutation).
  - Checked application fixtures (including unknown enum tags `7` and `3`) plus `259 x 15 = 3,885` exhaustive `(script, source)` pairs against independent projections.
  - Alignment boundary table + `9^4 = 6,561` grid checked in `u128`.
  - Exact reproduction of all `204` `tests/lean_oracle.rs` `diff` rows (verified line-by-line against `.raven/emaki-baseline/crates/emaki-core/tests/lean_oracle.rs:155-213`).
  - Scratch bounds, `100,000`-line identical input, `fits_bytes`/`fits_ops`/`grow_points` overflow guards, old-owner retention on growth failure, and full per-allocation fault-injection sweeps.

---

## Actionable findings

### High / Medium (blocking)

None.

### Low (non-blocking)

1. **Contradictory tie-breaking doc comment (`odin/diff/diff.odin:72-74`)**
   - **Detail:** The doc comment on `myers_diff` says `"(insert wins ties between candidate predecessors at equal x, delete wins an equal predecessor x, both advanced x values tie to insert)"`. The first clause contradicts the second clause and the implementation (`l.x < r.x` at `diff.odin:167`, `design.md:92-94`, and `Diff.lean:366-373`).
   - **Action:** Replace lines 73–74 with: equal predecessor `x` (`left.x == right.x`) chooses deletion, and tied advanced `x` (`left.x + 1 == right.x`) chooses insertion.

2. **Unscoped `-vet` replay check command and stale "NOT RUN" status (`odin/diff/implementation.md:9-17, 137`, `odin/diff/tests.md:3-10, 36`)**
   - **Detail:** `odin check odin/diff/replay -vet` fails with exit `1` on 4 pre-existing `-vet` diagnostics in `vendor/raven/quint-odin` (`.raven/diff-review-replay-check-all.log`); scoping with `-vet-packages:main,diff` exits `0` cleanly (`.raven/diff-review-replay-check.log`), matching `mise.toml:473`. Additionally, `implementation.md` and `tests.md` still state that verification has not been executed.
   - **Action:** Update the replay check command in `implementation.md` and `tests.md` to include `-vet-packages:main,diff` (or `-vet-packages:main`) and update their status sections when docs are next refreshed.

3. **Replay does not assert `nil` slice on error status (`odin/diff/replay/main.odin:234-253, 271-283`)**
   - **Detail:** When `myers_diff` returns `.Limit_Exceeded` or `apply_diff` returns `.Invalid_Script`, `replay/main.odin` frees `ops`/`out` via `defer delete(...)` without asserting that the returned slice is `nil`. (Unit tests in `diff_test.odin` already enforce this contract.)
   - **Action:** Track an `err_nil` flag in `State` (`ops == nil` when `st != .Ok` in `"diff"`, `out == nil` when `st != .Ok` in `"apply"`) and assert it in `compare`.

4. **Minor proof and test polish (`odin/diff/proofs/Diff.lean:402-404`, `odin/diff/diff_test.odin:739, 773-783`)**
   - **Detail:**
     - `Diff.lean:402-404` (`retreat_insert`) repeats `(px + e) - e = px` identically as both its first and third conjunct.
     - `diff_test.odin:739` comments `"One edit in the middle: depth 1"` for a single replacement (`b[500] = 200`), which is actually depth/cost `2` (line 747 correctly asserts `cost_of(ops) == 2`).
     - `diff_test.odin:773-783` (`size_guards`) checks `fits_bytes(M + 0, 0)` (true) but does not check `!fits_bytes(M + 1, 0)` for the `count > MAX_INT_U64` guard with zero element size.
   - **Action:** Clean up the duplicate conjunct in `retreat_insert`, change `"depth 1"` to `"depth 2"` in `diff_test.odin:739`, and add `testing.expect(t, !fits_bytes(M + 1, 0))` to `size_guards`.
