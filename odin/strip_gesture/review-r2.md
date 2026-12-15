# odin/strip_gesture Independent Review (Round 2)

## Verdict: REQUEST CHANGES

All core Round 2 logic fixes are **verified and passing** under foreground execution of `mise run test:gesture`, direct `-o:none`/`-o:speed` native tests, direct replay tests with `-vet-packages:main`, package boundary checks, Lean axiom audit, Quint model checking, and Rust oracle parity (`0.0000000` max difference across 7,232 transitions and 16,384 placement decisions). The host `down` ordering fix in `gesture.qnt` (`doDown`, `claimOk`, `gateOk`, `cancelTest`) and `replay/main.odin` (`apply_down`), the `apply_up` `replaying` guard fix in `replay/main.odin`, the bit-equality non-mutation assertion in `independent_test.odin:378`, and the `Gesture.lean:333` comment fix all match `view/pan.rs:128-174` and pass every automated gate.

However, three Round 2 deliverables remain incomplete before sign-off (partly because the prior implement/test steps lacked shell execution approval):

1. **Missing checked-in regression trace (`odin/strip_gesture/tests/cancel-no-reclaim.itf.json`) and replay test coverage** (`tests.md:31-33`, `AGENTS.md`).
2. **No native test exercises the fixed `host_down` order during `Pending`/`Panning`**, and `independent_test.odin:778-784` still manually calls `observe_down` before `press_eligible`.
3. **`tests.md` and `implementation.md` still report Round 2 as unverified / not yet run**, `tests.md:57-80` still contains stale Round 1 pre-compilation statements, and `replay/main.odin:20-25` has a stale header comment describing the old `down`/`up` order.

---

## Round 1 Findings Disposition

| Round 1 Finding | Status | Independent Audit Result |
| --- | --- | --- |
| **1. [Major] Host `down` order (`Pending`/`Panning` cancel-and-reclaim)** | **Partially resolved** | **Fixed & verified** in `gesture.qnt` (`doDown:279-296`, `claimOk:441-451`, `gateOk:453-472`, `cancelTest:729-737`) and `replay/main.odin` (`apply_down:485-524`). `host_down` (`independent_test.odin:616-641`) is fixed, but no native test calls `host_down` during `Pending`/`Panning`, `independent_test.odin:778-784` still uses the old manual order, and the checked-in regression trace `tests/cancel-no-reclaim.itf.json` is not yet generated or tested. |
| **2. [Major] Stale status & broken replay command in `tests.md`; stale test count in `implementation.md`** | **Partially resolved** | `-vet-packages:main` was added to `tests.md:92` and `implementation.md:10`, and `implementation.md:11-12, 33` now lists `independent_test.odin` and `53` native tests. However, both docs still declare Round 2 unverified / not yet run (no Round 2 exit statuses or `.raven` log paths), and `tests.md:57-80` retains stale Round 1 claims (`"written without a compiler"`, `"I did not edit ... gesture.qnt, proofs/Gesture.lean"`). |
| **3. [Minor] `replay/main.odin` bypassed `up_on_up(..., true)` on replayed `up`** | **Resolved & verified** | `replay/main.odin:553-563` now calls `consumed := sg.up_on_up(&st.up, b, i.replaying)` and records `st.obs.consumed` before returning early on `i.replaying`. Verified via `ownershipTest` ITF replay in `mise run test:gesture`. |
| **4. [Minor] Unasserted non-mutation in `independent_test.odin`; `Gesture.lean` comment** | **Resolved & verified** | `independent_test.odin:378` now asserts `transmute([4]u32)x == transmute([4]u32)gb`. `proofs/Gesture.lean:333` now refers to `gesture.odin`. (Round 1 Info items remain optional; production `gesture.odin` and `placement.odin` are unchanged.) |

---

## Verification Evidence (Round 2)

All commands were executed in the foreground from `/Users/taco/gits/tacogips/emaki` with complete logs preserved under `.raven/strip-gesture-review-r2-logs/`.

| Check | Command | Exit | Result | Complete Log Path |
| --- | --- | --- | --- | --- |
| Full gesture gate (`parity:gesture` + `verify:gesture` + native `-o:none`/`-o:speed`) | `mise run test:gesture` | `0` | Pass: Rust parity (`16384` placement decisions incl. `13` replays; `384` gestures / `7232` transitions, max diff `0.0000000`, both builds); Lean (`158` decls, `80` theorems, standard axioms); Quint check + `11/11` named `*Test` runs (incl. updated `cancelTest`) + `11` traces replayed (`leaks=0 bad_frees=0`); `7/7` replay tests; mutated `snapTest` rejected (`field res.v: expected 1 actual 0`); `100` Raven traces (`leaks=0 bad_frees=0`); `1000`-sample `quint run` `safe` ok; `53/53` native tests at both `-o:none` and `-o:speed` (`0` memory issues) | `.raven/strip-gesture-review-r2-logs/test-gesture.log` |
| Direct Odin tests (`-o:none`) | `mise exec -- odin test odin/strip_gesture -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-gesture-review-r2-tests-none` | `0` | Pass (`53/53` tests, `0` memory issues) | `.raven/strip-gesture-review-r2-logs/odin-test-none.log` |
| Direct Odin tests (`-o:speed`) | `mise exec -- odin test odin/strip_gesture -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-gesture-review-r2-tests-speed` | `0` | Pass (`53/53` tests, `0` memory issues) | `.raven/strip-gesture-review-r2-logs/odin-test-speed.log` |
| Direct replay tests (`-vet-packages:main`) | `mise exec -- odin test odin/strip_gesture/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-gesture-review-r2-replay-tests` | `0` | Pass (`7/7` tests, `0` memory issues) | `.raven/strip-gesture-review-r2-logs/replay-test-vet-main.log` |
| Replay binary build | `mise exec -- odin build odin/strip_gesture/replay -vet -vet-packages:main -out:.raven/strip-gesture-review-r2-replay` | `0` | Pass | `.raven/strip-gesture-review-r2-logs/replay-build.log` |
| Checked-in valid fixture | `.raven/strip-gesture-review-r2-replay odin/strip_gesture/tests/basic.itf.json` | `0` | Pass (`Replayed 1 traces ... leaks=0 bad_frees=0`) | `.raven/strip-gesture-review-r2-logs/replay-basic.log` |
| Checked-in altered fixture | `.raven/strip-gesture-review-r2-replay odin/strip_gesture/tests/altered-camera.itf.json` | `1` | Expected fail (`STATE_MISMATCH` at step 2 `move`, `field st.cam: expected 215 actual 210`) | `.raven/strip-gesture-review-r2-logs/replay-altered.log` |
| Trial `cancelTest` ITF export & replay (under `.raven/`) | `mise exec -- quint test odin/strip_gesture/gesture.qnt --main gesture --match '^cancelTest$' --backend typescript --seed=12345 --out-itf '.raven/strip-gesture-review-r2-logs/{test}.itf.json'` + `.raven/strip-gesture-review-r2-replay .raven/strip-gesture-review-r2-logs/cancelTest.itf.json` | `0` / `0` | Pass (`cancelTest.itf.json` steps 16 & 18 confirm `Alt+Left` with `other=false` cancels `Panning`/`Pending` without reclaiming; `Replayed 1 traces ... leaks=0 bad_frees=0`) | `.raven/strip-gesture-review-r2-logs/quint-cancel.log`, `.raven/strip-gesture-review-r2-logs/replay-cancel.log` |
| Package boundary (production) | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_gesture --forbid vendor/gekko --forbid odin/strip --forbid vendor/raven` | `0` | Pass (`odin/strip_gesture` only) | `.raven/strip-gesture-review-r2-logs/deps-strict.log` |
| Package boundary (replay) | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_gesture/replay --require odin/strip_gesture --require vendor/raven/quint-odin --forbid vendor/gekko --forbid odin/strip` | `0` | Pass (`odin/strip_gesture`, `odin/strip_gesture/replay`, `vendor/raven/quint-odin`) | `.raven/strip-gesture-review-r2-logs/deps-replay.log` |

Scope check: `git diff --stat -- odin/strip mise.toml` is empty; `review.md` is preserved intact; production `gesture.odin` and `placement.odin` were not regressed.

---

## Actionable Findings

### 1. [Major] Checked-in regression trace for cancel-without-reclaim is missing

- **Locations:**
  - `odin/strip_gesture/tests/` (only `basic.itf.json` and `altered-camera.itf.json` exist)
  - `odin/strip_gesture/replay/replay_test.odin:13-14`
  - `odin/strip_gesture/tests.md:31-33`
- **Issue:**
  - Round 2 requires checking in a regression trace for the host `down` ordering fix (`AGENTS.md`: *"Check in a minimized failing trace under tests when it becomes a regression test"*).
  - `tests.md:31-33` explicitly notes `tests/cancel-no-reclaim.itf.json` is `**not yet generated**`.
  - Independent verification confirmed that exporting `cancelTest` from `gesture.qnt` produces a valid trace whose steps 16 (`Panning` + `Alt+Left`, `other=false` -> `Settle(250)`, `phase=0`, `elig=false`, `gate=false`, `owned=1`) and 18 (`Pending` + `Alt+Left`, `other=false` -> `None`, `phase=0`, `elig=false`, `gate=false`, `owned=1`) replay cleanly with zero leaks.
- **Action:**
  1. Generate (or minimize from `cancelTest` to the `Panning`/`Pending` `Alt+Left` no-reclaim steps) and check in `odin/strip_gesture/tests/cancel-no-reclaim.itf.json`.
  2. Load and replay `../tests/cancel-no-reclaim.itf.json` in `odin/strip_gesture/replay/replay_test.odin` (so `odin test odin/strip_gesture/replay -vet -vet-packages:main` exercises it on every run), and update `implementation.md`'s file table to list it.

### 2. [Major] Native checks in `independent_test.odin` do not exercise the fixed `host_down` order during `Pending`/`Panning`

- **Locations:**
  - `odin/strip_gesture/independent_test.odin:616-641` (`host_down`)
  - `odin/strip_gesture/independent_test.odin:770-785` (`test_indep_host_second_button_cancels_held_drag_and_keeps_up`)
- **Issue:**
  - Although `host_down` itself now matches `view/pan.rs:128-174`, every call site of `host_down` in `independent_test.odin` (lines 674, 732, 742, 773) is from `Idle` or off-strip `Gliding`. No native test ever executes `host_down` during `Pending`, `Panning`, or over-strip `Gliding`.
  - In `test_indep_host_second_button_cancels_held_drag_and_keeps_up` (lines 778-784), the test bypasses `host_down` and still manually calls `observe_down(&d, Pan_Button.Left, true)` **before** `press_eligible(true, false, drag_phase(&d) != .Idle)` with bare `Left` and `other = true`—so it would still pass even if the Round 1 cancel-and-reclaim bug were reintroduced.
- **Action:**
  1. Update `test_indep_host_second_button_cancels_held_drag_and_keeps_up` (or add a dedicated test) to call `host_down(&d, &u, .Left, {alt = true}, {9, 9}, true, false)` (which passes `other = false` and a matching trigger) during both a `Panning` `Right` drag and a `Pending` `Right` drag, asserting:
     - `Panning`: outcome `.Settle` at `600`, phase `.Idle`, `owns(&u, .Right)` preserved (not overwritten with `.Left`).
     - `Pending`: outcome `.None`, phase `.Idle`, `owns(&u, .Right)` preserved.
  2. Also exercise `host_down` during `Gliding` with `over = true` (both on chrome -> `.Settle` without claim, and off chrome with matching trigger -> `.Claim`).

### 3. [Major] `tests.md` and `implementation.md` still mark Round 2 unverified; stale Round 1 text and `replay/main.odin` comment

- **Locations:**
  - `odin/strip_gesture/tests.md:10-15`, `:31-33`, `:57-80`
  - `odin/strip_gesture/implementation.md:14-16`, `:39`
  - `odin/strip_gesture/replay/main.odin:20-25` (Minor)
- **Issues:**
  - `tests.md:10-15` and `implementation.md:14-16` still report that Round 2 edits have not been compiled or run and lack Round 2 exit statuses and `.raven` log paths.
  - `tests.md:64-80` retains stale Round 1 text that contradicts Round 2 (`"I did not edit gesture_test.odin, placement_test.odin, gesture.qnt, proofs/Gesture.lean or the fixtures"`, `"The new tests were written without a compiler. Likely first-run problems..."`, `"Not covered here: Lean proofs, Quint model checking, mise.toml tasks, mise run test"`).
  - `replay/main.odin:21-24` still describes the Round 1 host sequence (`"down: up_on_down, observe_down, press_eligible (after the observation), ..."` and `"up: a replayed (synthetic) up is ignored; else up_on_up then release"`), which no longer matches `apply_down` (`:485-524`) and `apply_up` (`:548-578`).
- **Action:**
  1. After adding the regression trace and native test and re-running `mise run test:gesture` and the direct `-vet-packages:main` replay test, update `tests.md` and `implementation.md` with the executed Round 2 status, updated test counts, exit codes, and `.raven` log paths, and remove the stale Round 1 bullets from `tests.md:57-80`.
  2. Update the header comment in `replay/main.odin:20-25` to match the implemented `apply_down` and `apply_up` order.

---

## Independent Audit of Round 2 Logic Fixes

- **`gesture.qnt` (`doDown`, `claimOk`, `gateOk`, `cancelTest`):** Verified line-by-line against `view/pan.rs:117-175` and `design.md:18`. All five phase/position combinations (`Idle`, `Pending`/`Panning` with same button, `Pending`/`Panning` with different/unsupported button, `Gliding` off-strip, `Gliding` over-strip with gate open/closed) align with the host contract. `gateOk:461-467` independently enforces cancel-without-reclaim on every step, and `1000`-sample `quint run` plus `100`-trace Raven replay passed with zero violations.
- **`replay/main.odin` (`apply_down`, `apply_up`):** `apply_down` interrupts only `drag_phase(&st.d) == .Gliding && i.over` before eligibility, computes `active = drag_phase(&st.d) != .Idle`, and calls `observe_down` in the `!gate` branch while preserving the interrupted glide's `Settle` outcome when `interrupted && !gate`. `apply_up` now invokes `sg.up_on_up(&st.up, b, i.replaying)` unconditionally and records `obs.consumed`, exercising the production replay guard on `ownershipTest`.
- **`proofs/Gesture.lean`:** 158 declarations, 80 theorems, audited cleanly with standard axioms only (`propext`, `Classical.choice`, `Quot.sound`). Line 333 comment accurately names `gesture.odin`.
- **`gesture.odin` & `placement.odin`:** Unchanged from Round 1; zero allocations on the event path (`53/53` native tests under `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`), clean `core:math`-only dependency boundary, bit-exact Rust parity (`0.0000000` max diff).
