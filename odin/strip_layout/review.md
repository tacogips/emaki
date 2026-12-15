# odin/strip_layout Independent Review

## Verdict: REQUEST CHANGES

The core headless layout package (`layout.odin`, `stack.odin`, `camera.odin`, `overview.odin`, `tiers.odin`, `frame.odin`) compiles cleanly with `-vet`, respects the package dependency boundary (`deps.py` reports only `odin/strip` and `odin/strip_layout`, with no Gekko/gesture/GPU/IO imports), passes all 35 existing external consumer tests at both `-o:none` and `-o:speed` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, proves all 61 theorems in `proofs/Layout.lean` with standard axioms only, and replays all 8 named Quint traces plus 100 seeded Raven traces with zero leaks.

However, the package cannot be accepted as-is because:
1. **`odin/strip_layout/replay/replay_test.odin` fails all 6/6 tests (`rc=1`)** due to unescaped `{`/`}` braces in `fmt.sbprintf` AND an invalid hand-computed `drag` row (`rows[3]`).
2. **`odin/strip_layout/tests.md` is missing**, `implementation.md` still reports the code as uncompiled/unrun, and multiple acceptance-matrix checks from `design.md` are missing or mis-tested.
3. **Production code has several concrete safety/numeric bugs** (`nil` dereference in `camera_*`, `camera_step` corrupting `offset` beyond `POSITION_LIMIT` and producing `NaN` at `dt = 0` for large velocity, `interpolate_rect` overshooting `MAX_COORD` when `ease(t) == 1.0` for `t < 1`, and `wheel_axis` silently accepting invalid `Mode_Kind` tags).
4. **Several `design.md` contracts remain unimplemented** (per-ID forget on `Layout` for close-then-reuse between frames, arbitrary-order standalone `transition_set`/`tier_changes` or an explicit contract update, writable-slice overlap checks for caller-supplied `Stack_Work`/`out`, and stateful/`frame`/keyed-diff coverage in `layout.qnt` and `replay/`).

---

## Verification Evidence

All commands were executed in the foreground from `/Users/taco/gits/tacogips/emaki` through terminal exit, with complete stdout/stderr logs preserved under `.raven/strip-layout-review.FLeO9uGb/`.

| Check | Command | Exit | Result | Complete Log Path |
| --- | --- | --- | --- | --- |
| Package boundary (prod) | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_layout --require odin/strip --forbid vendor/gekko --forbid odin/strip_gesture` | `0` | Pass (`odin/strip`, `odin/strip_layout` only) | `.raven/strip-layout-review.FLeO9uGb/deps-prod.log` |
| Package boundary (consumer) | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_layout/consumer --require odin/strip_layout --require odin/strip --forbid vendor/gekko --forbid odin/strip_gesture` | `0` | Pass (`odin/strip`, `odin/strip_layout`, `odin/strip_layout/consumer` only) | `.raven/strip-layout-review.FLeO9uGb/deps-consumer.log` |
| Static check (`-vet`) | `mise exec -- odin check odin/strip_layout -no-entry-point -vet` | `0` | Pass (0 warnings/errors) | `.raven/strip-layout-review.FLeO9uGb/odin-check.log` |
| Consumer tests (`-o:none`) | `mise exec -- odin test odin/strip_layout/consumer -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-layout-review.FLeO9uGb/consumer-tests-none` | `0` | Pass (35/35 tests in 10.932ms, 0 leaks/bad frees) | `.raven/strip-layout-review.FLeO9uGb/odin-test-consumer-none.log` |
| Consumer tests (`-o:speed`) | `mise exec -- odin test odin/strip_layout/consumer -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-layout-review.FLeO9uGb/consumer-tests-speed` | `0` | Pass (35/35 tests in 14.196ms, 0 leaks/bad frees) | `.raven/strip-layout-review.FLeO9uGb/odin-test-consumer-speed.log` |
| Replay mutation tests | `mise exec -- odin test odin/strip_layout/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-layout-review.FLeO9uGb/replay-tests` | `1` | **FAIL** (0/6 pass; all 6 fail with `Syntax: unexpected character (offset 96)`) | `.raven/strip-layout-review.FLeO9uGb/odin-test-replay.log` |
| Replay CLI build | `mise exec -- odin build odin/strip_layout/replay -vet -vet-packages:main -out:.raven/strip-layout-review.FLeO9uGb/replay` | `0` | Pass | `.raven/strip-layout-review.FLeO9uGb/odin-build-replay.log` |
| Lean proof & axiom audit | `mise exec -- .raven/raven lean prove odin/strip_layout/proofs/Layout.lean` | `0` | Pass (77 declarations, 61 theorems, standard axioms only) | `.raven/strip-layout-review.FLeO9uGb/lean-prove.log` |
| Quint typecheck | `mise exec -- .raven/raven quint check odin/strip_layout/layout.qnt` | `0` | Pass | `.raven/strip-layout-review.FLeO9uGb/quint-check.log` |
| Quint named `*Test` runs + ITF export | `mise exec -- quint test odin/strip_layout/layout.qnt --match 'Test$' --backend typescript --seed=12345 --out-itf .raven/strip-layout-review.FLeO9uGb/{test}.itf.json` | `0` | Pass (8/8 passing; all 8 non-empty ITF files verified) | `.raven/strip-layout-review.FLeO9uGb/quint-test-itf.log` |
| Replay named ITF traces | `.raven/strip-layout-review.FLeO9uGb/replay .raven/strip-layout-review.FLeO9uGb/{stack,dragJoin,transition,camera,overviewExit,tiers,snapWheel,failure}Test.itf.json` | `0` | Pass (`Replayed 8 traces (emaki_strip_layout) leaks=0 bad_frees=0`) | `.raven/strip-layout-review.FLeO9uGb/replay-named-itf.log` |
| Raven seeded Quint replay | `RAVEN_RUNNER=odin/strip_layout/replay mise exec -- .raven/raven quint test odin/strip_layout/layout.qnt safe 100 60 12345` | `0` | Pass (`Replayed 100 traces (emaki_strip_layout) leaks=0 bad_frees=0`; traces in `.raven/traces.8020846211`) | `.raven/strip-layout-review.FLeO9uGb/raven-quint-test.log` |
| Quint invariant exploration | `mise exec -- quint run odin/strip_layout/layout.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript --verbosity=1` | `0` | Pass (no violation found across 1000 samples × 60 steps) | `.raven/strip-layout-review.FLeO9uGb/quint-run-1000.log` |

Note: `odin test odin/strip_layout` has no in-package `*_test.odin` files (all unit/integration tests live under `odin/strip_layout/consumer/`).

---

## Actionable Findings

### 1. [Blocking] `odin/strip_layout/replay/replay_test.odin` fails all 6/6 tests (two bugs)

- **Locations:**
  - `odin/strip_layout/replay/replay_test.odin:51-64` (`trace_json`)
  - `odin/strip_layout/replay/replay_test.odin:30` (`good_rows`)
- **Observed failure:**
  ```
  [replay_test.odin:76:run_trace()] trace should parse: Syntax: unexpected character (offset 96)
  [replay_test.odin:216:test_malformed_rows_are_decode_failures()] expected found2 to be true
  Finished 6 tests in 34.767ms. All tests failed.
  ```
- **Root causes:**
  1. **Unescaped braces in `fmt.sbprintf` (`replay_test.odin:53`):** Odin's `core:fmt` treats `{` and `}` as brace-format delimiters (in addition to `%` verbs). Because the format string uses single `{` and `}`, `fmt.sbprintf` corrupts the JSON right at byte 96 (immediately after `states":[`), breaking JSON parsing and dropping `"a":[1,1]`.
  2. **Wrong expected output in `good_rows()[3]` (`replay_test.odin:30`):**
     `rows[3] = {"drag", "[2,2]", "[]", 0, 50, 204, 0, "[3,1]", 0}` mixes `layout.qnt:72` (`[2,2], dy=100, H=404 -> [3,1]`) and `layout.qnt:81` (`[5,5], dy=50, H=204 -> [6,4]`). For `weights=[2,2], dy=50, H=204`, available height is `200`, `heights=[100,100]`, `first=clamp(150, 80, 120)=120`, and the resulting weights are `[2.4, 1.6]` (non-integral, so `f2i` returns `min(i64)`), NOT `[3, 1]`. Once brace escaping is fixed, `rows[3]` will still fail `test_good_trace_replays_without_leaks` and every subsequent step of `test_mutated_outputs_fail_at_the_intended_step`.
- **Action:**
  1. Double every literal brace (`{{` / `}}`) in `trace_json`'s `fmt.sbprintf` format string (or emit literal delimiters with `strings.write_string`).
  2. Change `rows[3]` to `{"drag", "[2,2]", "[]", 0, 100, 404, 0, "[3,1]", 0}` (preserving `muts[3]` at line 133).
  3. Re-run `odin test odin/strip_layout/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and confirm all 6 tests pass with zero leaks.

### 2. [Blocking] Missing `tests.md`, stale `implementation.md`, and acceptance-matrix test gaps

- **Locations:**
  - Missing `odin/strip_layout/tests.md`
  - `odin/strip_layout/implementation.md:6-11`
  - `odin/strip_layout/consumer/consumer_test.odin` (notably lines 236-240, 285-306, 388-497, 724-752, 886-937, 1216-1250)
- **Issues:**
  - `tests.md` does not exist and `implementation.md` still states nothing has been compiled, proved, or run.
  - **`test_exit_keeps_fraction_and_saturates` (`consumer_test.odin:724-752`) does not test either behavior in its name:** It uses `S = 1800 < E = 2666`, so `hi = 0` clamps `frac = 0.25` to `{0, 0}` and asserts `plan.start.frac == 0` and `plan.start.whole == 733` (never testing a kept nonzero fraction when `0 < p < hi`, nor saturation of `p + D` at `MAX_COORD` with a nonzero fraction).
  - Other unchecked rows from `design.md:83-94`:
    - `Frame_Input.has_snap` is never exercised in `frame`.
    - `test_frames_drags_and_interruptions_do_not_allocate` (`consumer_test.odin:1216-1250`) tracks only `context.allocator`, not `context.temp_allocator`.
    - `test_drag_divider` (`consumer_test.odin:236-240`) comments on `T == 160` (`H = 164`) but only tests `H = 163`.
    - Missing tests for: multi-pane donor consume with `active_pane != 0`; expel/swap preserving weights by ID; close + ID reuse; mode switch mid-flight during a running transition; header/divider geometry during reorder and overview; odd `D` numerator, trailing gap (`gap > 0`), and `V = MAX_COORD` in overview/exit; gap-only interval (`gap > 0`) and collapsed/saturated spans at `MAX_COORD` in tiers; opposite-sign huge endpoints in `interpolate_rect`; huge pair weights `{1e308, 1e308}` in `drag_divider`; `frame` display coordinates near `2^24`, `2^53`, and `MAX_COORD` with fractional cameras; released and shallow-copied `Strip` handles; and large-scale linear-cost tests (all-visible, last-visible, deep skewed stack, huge radius).
- **Action:** Expand `consumer_test.odin` to cover the missing acceptance-matrix scenarios (fixing `test_exit_keeps_fraction_and_saturates`), run the full verification matrix, write `odin/strip_layout/tests.md` with exact exit statuses and log paths, and update `implementation.md`.

### 3. [Major] Production numeric & nil-safety bugs in `camera.odin`, `layout.odin`, and `tiers.odin`

- **Locations & bugs:**
  1. **`camera.odin:30, 42, 68` (nil dereference):** `camera_set_position`, `camera_retarget`, and `camera_step` do not guard `if c == nil { return .Invalid_Input }`; passing `nil` segfaults, unlike `layout_init`/`frame`/`strip`.
  2. **`camera.odin:68-88` (`camera_step` violates `camera_valid` and fails at `dt = 0`):**
     - `camera_step` checks `!is_finite(off)` but does NOT check `abs(off) > POSITION_LIMIT` before storing `c.offset = off`. A valid `Camera` with finite large `velocity` (e.g. `1e300`) steps to a finite `off > 1e30`, leaving `camera_valid(c) == false` and poisoning subsequent calls.
     - `camera_step` does not short-circuit `h == 0` before computing `OMEGA * b * h`. For a valid `Camera` with `|velocity| > max(f64) / 28`, `OMEGA * b` overflows to `±Inf` and `(±Inf) * 0.0` yields `NaN`, returning `.Unrepresentable` at `dt = 0` instead of preserving the input before the settlement check (`design.md:68`).
  3. **`layout.odin:214-219, 223-243` (`lerp_pos` overshoots `MAX_COORD` when `t < 1` rounds `ease(t)` to `1.0`):**
     - For any `t` within `~4.8e-6` of `1.0`, `ease(t) = 1 - (1 - t)^3` rounds to `1.0` in `f64` while `t < 1`. Calling `interpolate_rect` from `x = 0` to `x = MAX_COORD` (`2^64 - 1`) then computes `pos_diff(b, a) = f64(2^64 - 1) = 2^64` and `pos_add(0, 1.0 * 2^64) = {whole = 2^64, frac = 0}`, overshooting `to.x = MAX_COORD`!
     - Also, for valid opposite-sign `Position` values near `±POS_WHOLE_LIMIT` (e.g. `±0.6e30`), `e * pos_diff(b, a)` exceeds `POSITION_LIMIT` even when the midpoint is `0`, returning `.Unrepresentable`.
  4. **`tiers.odin:137-171` (`wheel_axis` accepts invalid `strip.Mode_Kind`):**
     - `switch mode` handles `.Normal` and `.Overview` with no `case:` fallback. Passing an invalid enum tag (e.g. `strip.Mode_Kind(99)`) leaves `d = 0` and returns `Wheel_Result{has = true, delta = 0}, .Ok` instead of `.Invalid_Input`.
- **Action:**
  - Add `if c == nil { return .Invalid_Input }` to `camera_set_position`, `camera_retarget`, `camera_step`.
  - In `camera_step`: when `h == 0`, set `off = c.offset; vel = c.velocity` directly before the settlement check; reject `abs(off) > POSITION_LIMIT` with `.Unrepresentable` before mutating `c`.
  - In `lerp_pos`: return `a` when `e <= 0`, return `b` when `e >= 1`, and guard against overshooting the `[min(a, b), max(a, b)]` interval (or interpolate using `a + e*(b - a)` for `e <= 0.5` and `b - (1 - e)*(b - a)` for `e > 0.5`, with `i128` scaling/clamping).
  - In `wheel_axis`: add `case: return {}, .Invalid_Input`.
  - Add regression tests for all four cases in `consumer_test.odin`.

### 4. [Major] Missing per-ID forget path in `Layout` for close-then-reuse between frames

- **Locations:** `odin/strip_layout/layout.odin`, `odin/strip_layout/frame.odin:256-327`, `odin/strip_layout/consumer/consumer.odin:184-186`
- **Issue:** `design.md:46` specifies: *"On close forget that identity in weights, tiers, bounds and active transitions before allowing reuse."* Currently `Layout` only exposes `layout_reset` (which wipes history for every pane). If a caller closes pane ID `X` and inserts a new pane with reused ID `X` before the next `frame` call, `frame` matches `X` against the closed pane's `prev.hist` and `prev.trans`, fabricating a transition from the deleted pane's geometry and suppressing the new pane's initial tier notification. `consumer.odin:185` only calls `forget_weight(v, e.pane)`.
- **Action:** Add a non-allocating `layout_forget(l: ^Layout, id: u64)` (or accept `removed: []u64` in `Frame_Input`) that removes `id` from the active bank's `hist` and `trans` while preserving ascending ID order, call it on `.Pane_Removed` in `consumer.odin`, and test close + immediate ID reuse in `consumer_test.odin`.

### 5. [Major] Unresolved `design.md` deviations (standalone keyed order, `Stack_Work` overlap, Quint/replay coverage)

- **Locations:**
  - `odin/strip_layout/stack.odin:64, 138, 206-249`
  - `odin/strip_layout/tiers.odin:39-65`
  - `odin/strip_layout/layout.qnt` & `odin/strip_layout/replay/main.odin`
- **Issues:**
  1. **Standalone `transition_set` and `tier_changes` reject unsorted inputs** (`design.md:37, 87` requires arbitrary order; `implementation.md:74-77` flags this deviation).
  2. **Writable-slice overlap is unchecked in standalone `stack_heights` and `drag_divider`:** Unlike `Layout` (whose internal banks are disjoint by construction), callers pass `out` and `Stack_Work` directly to `stack_heights` and `drag_divider`. Overlapping `work.idx`/`work.tmp` silently corrupts `radix_order`, and overlapping `work.height`/`weights` corrupts `drag_divider` (`design.md:27` requires rejecting overlapping writable ranges).
  3. **Quint model & replay coverage (`design.md:100-103`):** `layout.qnt` is a stateless table of pre-canned per-kernel cases; it does not model or replay `frame` on success paths, keyed `transition_set` membership, continuity at interruption, sorted unique `tier_changes` deltas, or keyed join on consume.
- **Action:**
  - Add byte-range overlap validation for writable slices in `stack_heights` / `drag_divider` (returning `.Invalid_Input` on overlap) and test it.
  - Either support caller-owned scratch for unsorted `transition_set`/`tier_changes` or confirm the sorted-only standalone precondition with the coordinator and update `design.md`.
  - Extend `layout.qnt` and `replay/main.odin` to cover keyed `transition_set`, interruption continuity, `tier_changes`, and at least one stateful `frame` transition sequence (or record explicit coordinator sign-off on the reduced kernel-only model).

### 6. [Minor] Numeric, error-reporting, ownership, replay, and proof polish

- **`odin/strip_layout/tiers.odin:77-90` (`snap_key`):** When `0 < pos.frac < 2^-54`, `f = -2 * pos.frac`, `fl = -1`, and `g = f - (-1)` rounds to `1.0`, violating `Snap_Key`'s documented `g ∈ [0, 1)` invariant (`{n, 1.0}`). Add `if g >= 1 { n += 1; g -= 1 }` (matching `pos_add`) before the `n < 0` check.
- **`odin/strip_layout/overview.odin:146-156` (`overview_scroll`):** `delta * 100 / z` overflows to `±Inf` for finite `|delta| > max(f64) / 100` and returns `.Unrepresentable`, inconsistent with `wheel_scroll_normal` (`tiers.odin:181-185`) and with `overview_scroll`'s own clamping for `POSITION_LIMIT < |moved| < Inf`. Clamp overflowed finite deltas to `0` or `limit` (or scale via `delta * (100.0 / z)` / clamp on `!is_finite(moved)`).
- **`odin/strip_layout/consumer/consumer.odin:56, 337-341`:**
  - Line 56 ignores the allocator error from `make([dynamic]layout.Id_Weight, 0, capacity.panes, allocator)`. Check `err3` and clean up on OOM.
  - `view_drag_divider` returns `.Insufficient_Capacity` when column `c` does not exist (`strip.column_at` returns `false`); distinguish invalid column index (`.Invalid_Input`) from insufficient stack scratch (`.Insufficient_Capacity`).
- **`odin/strip_layout/layout.odin:442, 484-490` & `consumer_test.odin:1031, 1151, 1191-1202`:**
  - `dividers` is sized at `c.panes` instead of `max(0, c.panes - c.columns)` (`design.md:25`; harmless over-allocation, noted in `implementation.md:82`).
  - Unlike `odin/strip`, `layout_init` does not reject allocators reporting features without `.Free`, nor does `Layout` use a self-pointer `owner` to detect shallow copies before `layout_destroy`.
  - `consumer_test.odin` accesses internal `Layout` fields (`v.l.active`, `v.l.banks[b]`) directly rather than through a public query or poison hook.
- **`odin/strip_layout/replay/main.odin:287, 327`:** Check `in_.y <= i64(max(u32))` before narrowing `u32(in_.y)`, and use saturating `u64` addition for `start + vp` in `case "tiers"` so extreme ITF inputs cannot wrap.
- **`odin/strip_layout/proofs/Layout.lean:45-68, 258-270`:** `scan_first` proves tie retention only when the initial `(bi, bd)` is already the minimum, not when the first minimum occurs later in the list; adding the general first-minimum theorem and the multi-pane unclamped-group floor lemma (`∀ j < k, 80 ≤ R_k * w_j / S_k`) would tighten alignment with `design.md:99`.

---

## Independent Audit Summary

### Functional Parity & Intentional Redesigns
Audited against `.raven/strip-reference/crates/emaki-gpui/src/kit/carousel_strip/{stack,spring,tiers,overview,view,input}.rs`, `view/pan.rs`, `gesture/placement.rs`, and `odin/strip/{strip,geometry}.odin`.

- **Stack heights (`stack.odin` vs `stack.rs`):** Linear-time descending radix order over `w / wmax` with `room * w >= 80 * sum` matches the iterative freeze-and-redistribute algorithm in `stack.rs` (confirmed across 200 seeded cases and exact boundary tables), avoids `O(n^2)` removal loops, normalizes huge equal weights (`1e308`), and rejects nonfinite inputs.
- **Drag & join (`stack.odin` vs `stack.rs` & `view.rs:204-217, 555-572`):** Uses resolved heights, preserves untouched weights, guards `n < 2`, `k >= n - 1`, and `t < 160`, computes pair weights via half-sums to avoid `1e308` overflow, and uses a convex running-mean fallback for `join_weight`.
- **Camera spring (`camera.odin` vs `spring.rs` & `view.rs:350-372`):** Exact `Position` target plus local `f64` offset preserves single-pixel precision above `2^53`; closed-form critically damped step uses old values with `dt` clamped to `[0, 1/30]` and strict settle (`|offset| < 0.5 && |velocity| < 5`). Needs the `nil` guard, `h == 0` short-circuit, and post-step `POSITION_LIMIT` check noted in Finding 3.
- **Overview & exit (`overview.odin` vs `overview.rs` & `view.rs:229-243, 302-326`):** Delegates `overview_extent` and `overview_initial_position` to `odin/strip`, resolves widths at normal viewport `V`, scales only `x` and `w`, clamps independent fractional overview positions, saturates exit start at `MAX_COORD` (dropping fraction on saturation), and returns non-mutating `[Toggle_Overview(45), Focus_Column(i)]` commands.
- **Tiers, snap & wheel (`tiers.odin` vs `tiers.rs`, `view.rs:253-310`, `input.rs`):** Contiguous active-range expansion matches `tiers.rs` in linear time; doubled-center `i128` snap comparison preserves odd widths and fractional ties above `2^53`; wheel routing matches Normal/Overview axis rules, Shift handling, `40` px line scaling, inversion, and distinct selected-zero vs absent result. Needs the invalid `Mode_Kind` guard (Finding 3) and `snap_key` `g >= 1` normalization (Finding 6).
- **Single-pass `frame` (`frame.odin` vs `view.rs:373-766`):** Verified statically to perform exactly one `strip.scan_columns` walk per frame, calling `column_at` once per column and `pane_at` once per pane, with zero calls to `col_left`, `column_bounds`, `find_pane`, `strip_width`, `visible_columns`, or any allocator / `temp_allocator`. Canonical normal-coordinate target storage cleanly handles mode switches without basis conversion, commits bank swaps atomically on success, and emits mounted headers/dividers from sampled pane display geometry.

### Ownership, Storage & Boundaries
- `deps.py` confirms `odin/strip_layout` imports only `odin/strip` (plus `base:runtime` and `core:math`), and `odin/strip_layout/consumer` imports only `odin/strip_layout` and `odin/strip`. Zero Gekko, Metal, GPUI, gesture, clock, I/O, or Raven references in production.
- `layout_init` checks all size products/sums via `storage_bytes` and cleans up completely on partial allocation failure (verified across 40 fault-injection points with zero leaks).
- `frame` writes only to the inactive bank and swaps `l.active` at the very end, preserving live state on any error.

### Proof & Model Correspondence
- **`proofs/Layout.lean`:** 61 theorems verified cleanly with only standard Lean axioms (`propext`, `Classical.choice`, `Quot.sound`), zero `sorry`/`admit`. `include_iff` and `include_monotone` directly justify the linear-time stack solver step, `near_iff` justifies contiguous active-range expansion in `tier_of`, and `drag_bounds`/`drag_pair_conserved`/`easeN_*`/`ov*`/`exitStart_*`/`doubled_*` match their integer contracts. Scope boundaries are honestly documented.
- **`layout.qnt` & `replay/`:** The replay CLI binary strictly decodes rows, discards expected fields in `decode_action`, runs the real public package without seeding actuals from expectations, and replays 8 named traces + 100 random Raven traces with `leaks=0 bad_frees=0`. However, `replay_test.odin` is currently broken (Finding 1), and the model does not yet cover `frame`, `transition_set`, interruption continuity, or `tier_changes` (Finding 5).
