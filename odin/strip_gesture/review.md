# odin/strip_gesture Independent Review

## Verdict: REQUEST CHANGES

The production package (`gesture.odin`, `placement.odin`), package boundary (`deps.py`), Lean proof suite (`proofs/Gesture.lean`), and independent Rust oracle comparison (`parity:gesture`: 16,384 placement decisions and 7,232 pan transitions with `0.0000000` max difference at both `-o:none` and `-o:speed`) are sound, zero-allocating, and pass all automated checks (53/53 native tests, 7/7 replay tests, 11/11 named Quint runs, 100 Raven replay traces, and 1,000-sample `quint run`).

However, the package needs two targeted fixes before sign-off:

1. The host `down` sequence modeled in `gesture.qnt`, wired in `replay/main.odin`, and mirrored in `independent_test.odin` diverges from `view/pan.rs` and `design.md`: it runs `observe_down` before `press_eligible` in `Pending`/`Panning`, allowing a different trigger down (when `other == false`) to cancel **and immediately reclaim** the same event while discarding the `Settle` outcome.
2. `tests.md` still reports that nothing has been compiled or run and lists a failing replay-test command (missing `-vet-packages:main`), while `implementation.md` has a stale test count (33 instead of 53).

---

## Verification Evidence

All commands were executed in the foreground from `/Users/taco/gits/tacogips/emaki` with complete logs preserved under `.raven/strip-gesture-review-logs/`.

| Check | Command | Exit | Result | Complete Log Path |
| --- | --- | --- | --- | --- |
| Package boundary (production) | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_gesture --forbid vendor/gekko --forbid odin/strip --forbid vendor/raven` | `0` | Pass (`odin/strip_gesture` only; imports only `core:math`) | `.raven/strip-gesture-review-logs/deps-strict.log` |
| Package boundary (replay) | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_gesture/replay --require odin/strip_gesture --require vendor/raven/quint-odin --forbid vendor/gekko --forbid odin/strip` | `0` | Pass (`odin/strip_gesture`, `odin/strip_gesture/replay`, `vendor/raven/quint-odin`) | `.raven/strip-gesture-review-logs/deps-replay.log` |
| Odin tests (`-o:none`) | `mise exec -- odin test odin/strip_gesture -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-gesture-review-tests-none` | `0` | Pass (`53/53` tests, `0` memory issues) | `.raven/strip-gesture-review-logs/odin-test-none.log` |
| Odin tests (`-o:speed`) | `mise exec -- odin test odin/strip_gesture -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-gesture-review-tests-speed` | `0` | Pass (`53/53` tests, `0` memory issues) | `.raven/strip-gesture-review-logs/odin-test-speed.log` |
| Replay tests (`tests.md:64` as written) | `mise exec -- odin test odin/strip_gesture/replay -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-gesture-review-replay-tests` | `1` | **FAIL** (`-vet` fails on `vendor/raven/quint-odin` without `-vet-packages:main`) | `.raven/strip-gesture-review-logs/replay-test.log` |
| Replay tests (`-vet-packages:main`) | `mise exec -- odin test odin/strip_gesture/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-gesture-review-replay-tests` | `0` | Pass (`7/7` tests, `0` memory issues) | `.raven/strip-gesture-review-logs/replay-test-vet-main.log` |
| Replay binary build | `mise exec -- odin build odin/strip_gesture/replay -vet -vet-packages:main -out:.raven/strip-gesture-review-replay` | `0` | Pass | `.raven/strip-gesture-review-logs/replay-build.log` |
| Replay fixture (valid) | `.raven/strip-gesture-review-replay odin/strip_gesture/tests/basic.itf.json` | `0` | Pass (`Replayed 1 traces ... leaks=0 bad_frees=0`) | `.raven/strip-gesture-review-logs/replay-basic.log` |
| Replay fixture (mutated) | `.raven/strip-gesture-review-replay odin/strip_gesture/tests/altered-camera.itf.json` | `1` | Expected fail (`STATE_MISMATCH` at step 2 `move`, `field st.cam: expected 215 actual 210`) | `.raven/strip-gesture-review-logs/replay-altered.log` |
| Lean proof audit | `mise exec -- .raven/raven lean prove odin/strip_gesture/proofs/Gesture.lean` | `0` | Pass (`158` decls, `80` theorems, only `propext`/`Classical.choice`/`Quot.sound`) | `.raven/strip-gesture-review-logs/lean-prove.log` |
| Quint typecheck | `mise exec -- .raven/raven quint check odin/strip_gesture/gesture.qnt` | `0` | Pass | `.raven/strip-gesture-review-logs/quint-check.log` |
| Quint named tests | `mise exec -- quint test odin/strip_gesture/gesture.qnt --main gesture --match 'Test$'` | `0` | Pass (`11/11` named `*Test` runs) | `.raven/strip-gesture-review-logs/quint-test.log` |
| Raven Quint replay | `RAVEN_RUNNER=odin/strip_gesture/replay mise exec -- .raven/raven quint test odin/strip_gesture/gesture.qnt safe 100 60 12345` | `0` | Pass (`100` traces replayed, `leaks=0 bad_frees=0`) | `.raven/strip-gesture-review-logs/raven-quint-replay.log` |
| Rust oracle parity | `mise run parity:gesture` | `0` | Pass (`16384` placement decisions incl. `13` replays; `384` gestures / `7232` transitions, max diff `0.0000000`, both builds) | `.raven/strip-gesture-review-logs/parity-gesture.log` |
| Full `verify:gesture` | `mise run verify:gesture` | `0` | Pass (Lean, Quint check, `11` named ITF traces replayed, `7` replay tests, mutated `snapTest` rejected with `res.v: expected 1 actual 0`, `100` Raven traces, `1000`-sample `quint run` `safe`) | `.raven/strip-gesture-review-logs/verify-gesture.log` |

Scope check: `git diff --stat -- odin/strip mise.toml` is empty; neither `odin/strip` nor `mise.toml` was modified.

---

## Actionable Findings

### 1. [Major] Host `down` sequence in `gesture.qnt`, `replay/main.odin`, and `independent_test.odin` can reclaim a cancelling down during `Pending`/`Panning`

- **Locations:**
  - `odin/strip_gesture/gesture.qnt:277-289` (`doDown`), `:434-444` (`claimOk`), `:446-456` (`gateOk`)
  - `odin/strip_gesture/replay/main.odin:485-510` (`apply_down`)
  - `odin/strip_gesture/independent_test.odin:615-628` (`host_down`)
- **Contract (`view/pan.rs:128-174` and `design.md:18`):**
  - `view/pan.rs:128-131` only calls `drag.observe_down(btn, over)` **before** eligibility when `drag.phase() == Phase::Gliding && over`.
  - It then evaluates `active = matches!(phase, Pending | Panning | Gliding)`, `press_eligible(other, chrome, active)`, and `claim_gate(...)`, and calls `drag.observe_down(btn, over)` in the **`else`** branch (`view/pan.rs:171-174`) when `claim_gate` is false.
  - `design.md:18` states: *"An over-strip down interrupts a glide before eligibility is evaluated, even on chrome. An off-strip down leaves it running. A different or unsupported down during Pending or Panning cancels anywhere, without reclaiming that event."*
- **Observed defect:**
  - `doDown`, `apply_down`, and `host_down` unconditionally call `observe_down` **before** evaluating `active` / `press_eligible` / `claim_gate` in all phases.
  - When `pre.phase` is `Pending` or `Panning` (e.g., `Right` held) and a different matching trigger (e.g., `Alt+Left`) arrives over the strip with `other == false`, `observe_down` first cancels the active drag to `Idle`; `active` then evaluates to `false`, `press_eligible` and `claim_gate` become `true`, and `begin` **immediately reclaims that same event**, overwriting `st.owned` with `Left` and silently discarding the `Settle(cam)` outcome from cancelling the `Panning` drag.
  - `gesture.qnt:437` and `:450` codify this inversion in the `safe` invariant itself (`(pre.phase == 1 or pre.phase == 2) and inp.btn != pre.trig` is treated as eligible and claimable).
- **Production scope note:** `odin/strip_gesture/gesture.odin` itself is **unaffected** (`observe_down`, `press_eligible`, `claim_gate`, and `begin` match `machine.rs` verbatim).
- **Action:**
  1. In `gesture.qnt` (`doDown`, `claimOk`, `gateOk`), `replay/main.odin` (`apply_down`), and `independent_test.odin` (`host_down`), interrupt only `Gliding && over` before evaluating `active`/`press_eligible`/`claim_gate`, and call `observe_down` in the `!gate` branch (matching `view/pan.rs:128-174`).
  2. Remove `(pre.phase == 1 or pre.phase == 2) and inp.btn != pre.trig` from the eligibility/claim disjuncts in `claimOk` (`gesture.qnt:437`) and `gateOk` (`gesture.qnt:450`), and assert that a different/unsupported down during `Pending`/`Panning` cancels with `not(obs.elig)`, `not(obs.gate)`, `st.phase == 0`, preserved `st.owned`, and `res == valOut(7, pre.cam)` (in `Panning`) or `okOut(8)` (in `Pending`), even when `inp.other == false`.
  3. Add a named scenario assertion (e.g., in `eligibilityTest` or `cancelTest`) exercising `Alt+Left` over the strip with `other == false` during a `Right` `Pending`/`Panning` drag.

### 2. [Major] Stale verification status and broken replay-test command in `tests.md`; stale test count in `implementation.md`

- **Locations:**
  - `odin/strip_gesture/tests.md:3-10`, `:56-57`, `:64`
  - `odin/strip_gesture/implementation.md:8-10`, `:26`
- **Issues:**
  - `tests.md:5-10` still claims nothing has been compiled, run, proved, or model-checked and that `mise.toml` tasks are unintegrated (whereas `parity:gesture`, `verify:gesture`, and `test:gesture` are already integrated and passing).
  - The command on `tests.md:64` omits `-vet-packages:main`:
    ```sh
    mise exec -- odin test odin/strip_gesture/replay -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-gesture-replay-tests
    ```
    Running it fails with exit code `1` on unused imports and shadowing inside `vendor/raven/quint-odin/{replay,contract,itf}.odin` (compare `tests.md:65` and `mise.toml:1071`, which pass `-vet-packages:main`).
  - `implementation.md:8-10` still reports `33 native tests` and omits `independent_test.odin` from its file table; the package now contains `53` native tests (`23` in `gesture_test.odin`, `10` in `placement_test.odin`, `20` in `independent_test.odin`).
- **Action:** Add `-vet-packages:main` to `tests.md:64`, update `tests.md` with actual executed results and log paths, and update `implementation.md` to list `independent_test.odin` and `53` native tests.

### 3. [Minor] `replay/main.odin` bypasses `sg.up_on_up(..., true)` on replayed `up` events

- **Location:** `odin/strip_gesture/replay/main.odin:539-546` (`apply_up`)
- **Issue:** When `i.replaying` is `true`, `apply_up` returns early before calling `sg.up_on_up(&st.up, b, true)`. Consequently, the replay driver only ever passes `replaying = false` to `sg.up_on_up`, leaving the production `replaying` guard unexercised during ITF replay (including in `ownershipTest`), though it is covered by unit tests (`gesture_test.odin:449`, `independent_test.odin:748`).
- **Action:** Call `consumed := sg.up_on_up(&st.up, b, i.replaying)` (and record `st.obs.consumed = consumed`) before the `if i.replaying` return so the real production guard is exercised by replay.

### 4. [Minor] Unasserted non-mutation in `independent_test.odin` and comment/proof correspondence polish

- **`odin/strip_gesture/independent_test.odin:367-381` (`test_indep_glide_dt_rules`):** Copies `x := gb` under the comment `"Malformed glides are rejected without mutation"`, calls `glide_step(&x, 0.01)`, and never asserts that `x` is unchanged (unlike `gesture_test.odin:280`, which checks `transmute([4]u32)c == transmute([4]u32)g`). Add the bit-equality assertion.
- **`odin/strip_gesture/proofs/Gesture.lean:333`:** Comment refers to `machine.odin` instead of `gesture.odin`.
- **`odin/strip_gesture/gesture.odin:172-183, 614-616` (Info):** `begin` rejects invalid `Pan_Button(u8)` tags via `button_valid`, whereas `match_trigger` and `up_claim` do not check `button_valid`. Guarding both would make forged-enum handling uniform across the package.
- **`odin/strip_gesture/proofs/Gesture.lean:94-103` (Info):** `reverse_from_upper` and `reverse_from_lower` parameterize directly by camera displacement `m` while `displacement_sign` separately proves `-(d * s) < 0` for `d > 0, s > 0`; a short corollary substituting `m = d * s` would tie positive scale directly into the reversal theorems as phrased in `design.md:67`.
- **`odin/strip_gesture/gesture.qnt:606-633` (Info):** `replayClipTest` covers `click_still_valid` and pane-boundary misses, while `click_replay_decision` / `point_visible` host-clip rectangles are verified only in native tests (`placement_test.odin:334-366`, `independent_test.odin:646-650`).

---

## Independent Audit Summary

### Functional Parity (`gesture.odin`, `placement.odin` vs Rust Reference)
Reviewed line-by-line against `.raven/strip-reference/crates/emaki-gpui/src/kit/carousel_strip/{carousel_strip.rs,gesture.rs,gesture/machine.rs,gesture/placement.rs,gesture/machine/tests.rs,gesture/placement/tests.rs,view/pan.rs,stack.rs}`.

- **Constants & types:** `GLIDE_DECAY = 4.0`, `VELOCITY_WINDOW_S = 0.100`, `PAUSE_S = 0.050`, `MAX_SPEED = 8000.0`, `MIN_SPEED = 50.0`, `MAX_SAMPLES = 16`, `MAX_DT = 1/30`, `SETTLE_TRAVEL = 0.25`, `DEFAULT_THRESHOLD = 4.0` match `machine.rs` exactly.
- **Trigger predicates & up ownership:** `match_trigger` (first match, exact 4-bit `Pan_Modifiers`, absent button never matches), `press_eligible`, `claim_gate`, and `Up_Ownership` (`up_claim`, `up_on_down`, `up_on_move`, `up_on_up`) match `machine.rs:15-30, 295-320`.
- **Drag transitions:** `drag_init`, `begin`, `move_to`, `release`, `observe_down`, `cancel`, `deactivate`, `step_glide`, and `abandon_glide_for_wheel` preserve exact Rust operation order, crossing threshold (`>=`), latching `Pan_Axis` once at crossing, overshoot reanchoring (`raw != cam`), immediate 1-pixel reversal, release-only displacement without sampling/pruning, velocity estimation on oldest/newest retained sample (`<= 0.100` window, `> 0.050` pause, `±8000` cap, `< 50` floor), `Free` glide vs `Snap_To_Column` clamped projection, and `Gliding` release semantics (absent button inside -> `None`, absent button outside -> `cancel`/`Settle`, present button -> `Pass`). Verified bit-exact across 7,232 Rust transitions (`parity:gesture`).
- **Defensive extensions (`design.md:33-39`):** Explicit nonfinite guards on press (`Pass`), move (`None`), matching release (`cancel`), sample time (clear history while keeping valid motion), `dt` (treated as `0`, including `+Inf`), malformed standalone glides (`.Invalid` without mutation), and `f64` widening on overflow in `crossed`, `position`, `speed_between`, and `far_edge` prevent any `NaN`/`Inf` from entering retained state or successful outputs.
- **Placement & click replay:** `normal_display_x`, `overview_basis_x`, `overview_display_x`, `convert_basis` (returning `(val, ok)` and rejecting zero zoom / nonfinite / overflowing results), half-open `rect_contains`, first-match `pane_at`, any-match `hits_chrome`, `point_visible`, `click_still_valid`, `click_replay_decision`, and sticky `placement_moved_step` match `placement.rs` and `design.md:41-49`. Verified across 16,384 Rust placement decisions (`parity:gesture`).

### Invariants, Storage & Ownership
- **Zero allocation on event path:** Fixed inline `[16]Sample` ring with `head in [0, 16)`, `count in [0, 16]`, stack temporary for stable out-of-order expiry filtering; no allocator or `temp_allocator` calls in production (`core:math` is the sole import). Verified with dual `Tracking_Allocator`s across 2,000 normal cycles (`gesture_test.odin:825`) and 20,000 hostile events (`independent_test.odin:910`) under `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
- **Independent value lifetimes:** `Drag_Pan` and `Up_Ownership` are caller-owned plain structs; resetting/cancelling/deactivating `Drag_Pan` never mutates `Up_Ownership`. Slices passed to `match_trigger`, `estimate_velocity`, `pane_at`, `hits_chrome`, `click_still_valid`, and `click_replay_decision` are borrowed for one call only.
- **State structure invariants:** Trigger presence equals `phase in {Pending, Panning}`; glide presence equals `phase == Gliding`; `Idle` has neither; retained cameras and glide positions stay finite and within bounds.

### Proof & Model Correspondence
- **Lean (`proofs/Gesture.lean`):** 80 theorems audited by `.raven/raven lean prove` with standard axioms only (no `sorry`/`admit`/custom axioms). Covers clamp containment/idempotence, tracking bounds and immediate reversal from both bounds, speed filter `{0} ∪ [50, 8000] ∪ [-8000, -50]`, `dtClamp`, glide conservation of projected rest (`4 * (p' - p) = v - v'` over integers standing for common-denominator rationals), monotone travel without overshooting rest, exact bound stop on directional overshoot, ring index/count bounds, sticky movement over arbitrary suffixes, replay identity (including `0` and `2^64 - 1`), single up consumption, and reachability of the phase/trigger/glide invariant.
- **Quint & Replay (`gesture.qnt`, `replay/main.odin`):** Strict schema decoding (`require_exact_fields` on every record), input range and canonical-zero validation, exact unit quantization (`1/1024 s` ticks ensuring exact `f32` velocity and `v / 4` snap arithmetic whenever `velExact` holds), public-API-only observation reads, zero leaks on valid/rejected/mutated traces, and thorough negative replay tests (`replay/replay_test.odin`). Subject to Finding 1 (`doDown` / `apply_down` ordering during `Pending`/`Panning`) and Finding 3 (`replaying` branch in `apply_up`).
