# Carousel Window Host Review — Round 2 (`odin/strip_window`)

## Verdict: **CHANGES REQUESTED**

All **5 High findings (Findings 1–5)** and **3 of 4 Medium findings (Findings 6, 7, 8)** from Round 1 (`review.md`) are **resolved**, the upstream `odin/strip_controller` compile blocker is gone, and **every non-GUI verification check now compiles and passes cleanly (exit `0`, 0 leaks, 0 bad frees)** — including 57/57 `strip_window` tests (`-o:none` and `-o:speed`, with offscreen Metal GPU readback), 15/15 `replay` driver tests (with 21 ITF row/field mutation checks and 6 malformed-row checks), 15/15 named ITF trace replays, 100/100 randomized `raven quint test` replays, 156 Lean theorems, and all three `deps.py` boundary checks.

Approval is withheld for **two remaining Medium items** (zero High blockers remain):

1. **[Medium — New in Round 2] Trailing nested blur is overwritten by an earlier latched gain (`host.odin:831-835`)**: `host_focus` sets `h.pend_blur = true` without clearing `h.pend_gain = false`, so nested `blur -> gain -> blur` (or `gain -> blur` while inactive) unwinds to `h.active == true` even though blur was the final requested state.
2. **[Medium — Partially Unresolved Finding 9 (items 4 & 5)] GPU readback and acceptance-matrix test gaps remain untouched (`gpu_test.odin`, `design.md:79-84`)**: `gpu_test.odin` was not expanded beyond uniform 1×/2× `"編集"` checks, and several `design.md` acceptance-matrix items remain untested (acknowledged in `implementation.md:109-113`).

Native GUI smoke (`MTL_DEBUG_LAYER=1 <bin> --smoke`) and `mise run test` remain owned by the coordinator and were not launched during this review.

No source, test, proof, model, `mise.toml`, or sibling package files were modified; only `odin/strip_window/review-r2.md` and foreground verification logs/traces under `.raven/strip-window-review-r2/` were written.

---

## Independent Verification Evidence

All non-GUI checks were executed in the foreground from the repository root with `MISE_JOBS=2`. Complete stdout/stderr logs live under `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r2/`. GUI smoke (`--smoke`) was **not** launched per review policy.

| Check | Command | Exit | Result | Complete Log |
| --- | --- | --- | --- | --- |
| Lean proof & axiom audit | `MISE_JOBS=2 mise exec -- .raven/raven lean prove odin/strip_window/proofs/Window.lean` | `0` | **PASS** — `265 declarations, 156 theorems` (includes `close_two_slot_progress`), standard axioms only (`propext`, `Classical.choice`, `Quot.sound`), 0 `sorry` | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r2/lean-prove.log` |
| Quint typecheck | `MISE_JOBS=2 mise exec -- .raven/raven quint check odin/strip_window/window.qnt` | `0` | **PASS** — clean | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r2/quint-check.log` |
| Quint named runs | `MISE_JOBS=2 mise exec -- quint test odin/strip_window/window.qnt --match 'Test$' --backend typescript --seed=12345 --out-itf "$d/{test}.itf.json"` | `0` | **PASS** — 15/15 passing (all 11 R1 runs + `wheelDeadlineTest`, `replayInvalidationTest`, `replayPanTest`, `replayCloseTest`); 15 `.itf.json` traces generated | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r2/quint-test.log` |
| Quint randomized invariant | `MISE_JOBS=2 mise exec -- quint run odin/strip_window/window.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | `0` | **PASS** — `[ok] No violation found`, 1,000 samples × 60 steps (`max=61, min=61`) | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r2/quint-run.log` |
| Package deps (`app`) | `MISE_JOBS=2 mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_window/app --require odin/strip_controller --require vendor/gekko/metal` | `0` | **PASS** — required deps present | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r2/deps-app.log` |
| Package deps (`strip_window`) | `MISE_JOBS=2 mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_window --require odin/strip_controller --forbid odin/drawing --forbid odin/drawing_view --forbid odin/editor --forbid vendor/raven` | `0` | **PASS** — headless/library boundary clean | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r2/deps-host.log` |
| Package deps (`strip_controller`) | `MISE_JOBS=2 mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_controller --forbid vendor/gekko` | `0` | **PASS** — controller has zero Gekko dependency | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r2/deps-ctl.log` |
| Odin check (`strip_window`) | `MISE_JOBS=2 mise exec -- odin check odin/strip_window -no-entry-point -vet -vet-packages:emaki_strip_window` | `0` | **PASS** — clean under `-vet` | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r2/check-host.log` |
| Odin check (`-strict-style`) | `MISE_JOBS=2 mise exec -- odin check odin/strip_window -no-entry-point -vet -strict-style -vet-packages:emaki_strip_window` | `1` | **EXTERNAL FAIL** — fails only on pre-existing `vendor/gekko/text/line.odin:196:2` brace style; zero diagnostics in `odin/strip_window` | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r2/check-host-strict.log` |
| Odin check (`example`) | `MISE_JOBS=2 mise exec -- odin check odin/strip_window/example -no-entry-point -vet -vet-packages:emaki_strip_window_example` | `0` | **PASS** — clean under `-vet` | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r2/check-example.log` |
| Odin build (`app`, scoped & unscoped `-vet`) | `MISE_JOBS=2 mise exec -- odin build odin/strip_window/app -vet ... -o:speed -out:...` | `0` | **PASS** — both scoped (`main,emaki_strip_window,emaki_strip_window_example`) and unscoped `-vet` build cleanly | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r2/build-app.log`, `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r2/build-app-unscoped.log` |
| Odin tests (`-o:none`) | `MISE_JOBS=2 mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/tests-none"` | `0` | **PASS** — 57/57 tests passed in 311ms (20 `host_test`, 2 `accounting_test`, 13 `independent_test`, 20 `round2_test`, 2 `gpu_test`), 0 leaks / 0 bad frees | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r2/test-none.log` |
| Odin tests (`-o:speed`) | `MISE_JOBS=2 mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/tests-speed"` | `0` | **PASS** — 57/57 tests passed in 95ms, 0 leaks / 0 bad frees | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r2/test-speed.log` |
| Replay tests | `MISE_JOBS=2 mise exec -- odin test odin/strip_window/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/replay-tests"` | `0` | **PASS** — 15/15 tests passed in 18ms (including 21 ITF row/field `State_Mismatch` mutations and 6 malformed-row rejections), 0 leaks / 0 bad frees | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r2/replay-test.log` |
| Replay build | `MISE_JOBS=2 mise exec -- odin build odin/strip_window/replay -vet -vet-packages:main -out:"$d/replay"` | `0` | **PASS** — clean | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r2/replay-build.log` |
| Replay named ITF traces | `for f in "$d"/*Test.itf.json; do "$d/replay" "$f"; done` (incl. all 9 `design.md:122` names) | `0` | **PASS** — 15/15 traces replayed cleanly (`leaks=0 bad_frees=0`, all 9 `design.md` named traces present and passing) | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r2/replay-named.log` |
| Raven Quint trace replay | `RAVEN_RUNNER=odin/strip_window/replay MISE_JOBS=2 mise exec -- .raven/raven quint test odin/strip_window/window.qnt safe 100 60 12345` | `0` | **PASS** — `[ok] No violation found`, `Replayed 100 traces (window) leaks=0 bad_frees=0` | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r2/raven-quint-test.log` |
| Native GUI `--smoke` & `mise run test` | `MTL_DEBUG_LAYER=1 "$d/strip-window" --smoke`, `mise run test` | N/A | **NOT RUN** — owned by coordinator (no GUI launch in review) | — |

### Verified vs. Unverified Scope

- **Verified**: Compilation under `-vet`, transitive package import boundaries, Lean formal proof (`156 theorems`, standard axioms only), Quint invariant (`1,000 × 60`) and 15 named witnesses, Odin-to-Quint correspondence across 15 named + 100 randomized ITF traces with mutation/malformed-row checks, all 55 headless host/lifecycle/text-cache/round-2 tests with bad-memory tracking, and 2 offscreen Metal readback tests at 1×/2×.
- **Unverified (coordinator-owned)**: Real AppKit window execution (`MTL_DEBUG_LAYER=1 <bin> --smoke`), `install_extra_input` live ObjC subclass creation and right/other/magnify event delivery in AppKit, real native OS focus/blur during `--smoke`, `Editor_Pane` and `Canvas_Pane` runtime behavior in a live window, and `mise run test` integration.

---

## Reassessment of All 9 Round 1 Findings

| # | Severity | Round 1 Summary | Round 2 Status | Evidence & Notes |
| --- | --- | --- | --- | --- |
| 1 | High | `host_leave` ran replay/queued work before `pend_close` and before `pend_blur`/`pend_resize` | **RESOLVED** | `host.odin:399-433` now processes `pend_close` first (calling `host_close`, which discards all retained work, and returning immediately), then `pend_blur`/`pend_gain`, then `pend_resize`, then `pend_up`, then `host_replay_run`, then `pend_actions`. Verified by `latched_close_discards_retained_work_before_it_is_delivered`, `blur_and_resize_invalidate_a_queued_replay_before_it_runs`, `latched_resize_invalidates_hits_before_a_replay`, and replay `rup` variants 3/4/5. |
| 2 | High | `host_destroy` ignored `busy`, ignored `lc_drain`/`lc_teardown` refusal, and never blurred focused child | **RESOLVED** | `host.odin:939-978` rejects when `h.busy` (latching close), rejects when `h.leaked || h.lc.pinned`, checks `if !lc_drain(&h.lc) || !lc_teardown(&h.lc) { return false }` (unless already `.Destroyed`), holds `h.busy = true` during teardown, retires slots, blurs every focused child via `child_focus(..., false)`, and destroys panes once. Verified by `destroy_blurs_the_focused_child_before_releasing_it`, `destroy_refuses_while_busy_and_with_an_unfinished_slot`, and `nested_dispatch_is_rejected_and_close_is_latched`. |
| 3 | High | `host_compose`/`host_apply` animation damage mid-draw, unchecked `bg.failed`/border `cv.failed`, uncancelled wake on compose/encode failure | **RESOLVED** | `compose.odin:260` calls `host_apply(h, &res, false)` so frame-result events/settlement do not bump demand mid-compose; `host_end_attempt` (`compose.odin:143-148`) requests the next animation frame only when `h.anim && host_live(h) && !h.failed` (Gekko's `window_request_display` defers to `dispatch_end` for display-cycle pacing); `bg.failed` (`compose.odin:339`) and `cv.failed` after `compose_border` (`compose.odin:377`) are checked; permanent compose/encode failures call `host_fail` (`compose.odin:120, 131, 170`), which cancels the wheel wake. Verified by 3 tests in `round2_test.odin`. |
| 4 | High | Focus/blur repaint, duplicate blur, uncounted dropped replay, offscreen focus gating, `--smoke` native blur | **RESOLVED (with 1 new Medium edge-case bug)** | `host_focus` (`host.odin:824-860`) dedupes `active == h.active`, calls `host_damage(h)` on every real change, drops & counts pending replays on blur, and calls `deactivate` once; `host_reconcile_focus` (`host.odin:616-643`) gates effective child focus on mounted tier (`has_tier && tier != .Offscreen`) and `host_compose:290` reconciles after tier changes; `native_focus` (`native.odin:479-483`) remains real in `--smoke` and `example/smoke.odin:116-122` re-asserts focus explicitly via `host_focus` per Round 2 policy. **New edge-case bug**: nested `host_focus` latch does not clear `pend_gain` on a trailing `!active` (see Remaining Finding 1 below). |
| 5 | High | `register_extra_input` mutated shared Gekko default view class instead of `window.Config.installer` | **RESOLVED** | `native.odin:655-683, 808` passes `install_extra_input` via `wcfg.installer` matching `window.Class_Installer` (`vendor/gekko/window/types.odin:32`, `classes.odin:133-184`), giving `strip_window` an isolated cached subclass without touching other Gekko windows. Every `ObjC.class_addMethod` return value is checked; `register_extra_input` returns `false` if `g_apps` is full or `view == nil` and fails `native_init` cleanly (`native.odin:424-427`); Gekko's `init_entered` guarantee ensures `native_close` unregisters it even on init failure. Compiles cleanly under `-vet` (live AppKit delivery pending coordinator GUI run). |
| 6 | Medium | `host_replay_run` wrong `up.mods`, stale `over_strip` masking `.Stale`, unrelated button down cancelling child capture | **RESOLVED** | `routing.odin:246, 262` uses `mods_of_pan(pair.up.mods)` for `up.mods`; `routing.odin:90` decouples `over` from `h.hits_ok` so stale in-strip presses reach `ctl.pointer_down` and return `.Stale` while child dispatch still requires `has_hit`; `routing.odin:84-86, 101-109` cancels child capture only on same-button down or when the strip acquires window capture, preserving held child sequences on unrelated unconsumed buttons. Verified by 3 tests in `round2_test.odin`. |
| 7 | Medium | Non-atomic counter overflow in `lc_changed`/`lc_resize` and unchecked `created`/`wakes` increments | **RESOLVED** | `lifecycle.odin:167-170, 187-190, 285-287, 352-355` validate all relevant bounds (`gen`, `dsc`, `demand`, `created`, `wakes`) before mutating any counter. Verified by `exhausted_counters_fail_atomically_and_never_wrap` and `lifecycle_counters_fail_without_wrapping`. |
| 8 | Medium | Missing `Window.lean` two-slot drain theorem, missing `wheelDeadline`/`replayInvalidation` Quint runs & replay, weak replay mutation checks | **RESOLVED** | `proofs/Window.lean:377-388` adds and proves `close_two_slot_progress`; `window.qnt:605-639` adds `wheelDeadlineTest`, `replayInvalidationTest`, `replayPanTest`, `replayCloseTest` (all 9 `design.md:122` names present and passing); `replay/main.odin:627-707` drives controller-facing ops through production `Host` procedures; `replay/replay_test.odin:410-497` tests 21 ITF-level single-field `State_Mismatch` mutations (init + later rows, slot identity, `hasPrep`, counters, scenario fields) and 6 malformed-row rejections (`.Decode` and `.Action_Rejected`) with zero leaks. |
| 9 | Medium | `host_test.odin:480` nil `^testing.T`, `cap` shadowing, untested in-flight `Custom_Op` deferred destroy, `smoke.odin` scroll direction, `gpu_test.odin` & acceptance-matrix gaps | **PARTIALLY RESOLVED** | Items 1, 2, 3, and 6 are **fixed and passing**: nil `^testing.T` removed (`host_test.odin:480-500`), `cap` renamed to `saved`/`held` (`host.odin:664`, `routing.odin:195`), 3 in-flight `Custom_Op` ownership/retirement tests added and passing (`round2_test.odin:221-299`), and `smoke.odin:174` fixed to `send_synthetic_scroll(app.win, 0, -120)`. **Items 4 and 5 remain unresolved** (see Remaining Finding 2 below). |

---

## Remaining Actionable Findings

### 1. [Medium] Nested `host_focus` latch loses a trailing blur (`host.odin:831-835`)
- **Source**: `odin/strip_window/host.odin:828-838` (`host_focus`), `odin/strip_window/host.odin:406-417` (`host_leave`).
- **Issue**: While `h.busy == true`:
  ```odin
  if !active {
      h.pend_blur = true
  } else if h.pend_blur || !h.active {
      h.pend_gain = true
  }
  ```
  When `!active`, `h.pend_gain` is **not** cleared.
  - If `h.active == true` and nested `blur -> gain -> blur` arrives while `h.busy`, both `pend_blur` and `pend_gain` end up `true`; `host_leave` then executes `host_focus(false)` followed by `host_focus(true)`, leaving the window **active** even though blur was the final event.
  - Likewise, if `h.active == false` and nested `gain -> blur` arrives while `h.busy`, `pend_gain` stays `true` alongside `pend_blur`, so `host_leave` no-ops the blur and then gains focus — again ending **active** after a trailing blur.
  - Directly contradicts the comment at `host.odin:829-830` ("so the final state is the last one requested").
- **Fix**: Clear `h.pend_gain = false` in the `if !active` branch (`if !active { h.pend_blur = true; h.pend_gain = false }`), and add a regression test in `round2_test.odin` covering nested `blur -> gain -> blur` (from active) and `gain -> blur` (from inactive).

### 2. [Medium] Unresolved Finding 9 items 4 & 5: GPU readback matrix and acceptance-matrix test gaps (`gpu_test.odin`, `design.md:79-84`)
- **Source**: `odin/strip_window/gpu_test.odin:156-255`; `odin/strip_window/implementation.md:109-113`; `odin/strip_window/design.md:79-84`.
- **Issue**: Round 2 explicitly left these parts of Finding 9 undone:
  1. **GPU readback (`gpu_test.odin`)**: Still checks only uniform 1× and 2× scales with identical `"編集"` titles and `bright > 8` pixel count. Still missing from `design.md:83`: asymmetric rounded pixel dimensions, Japanese glyph ink compared against shaped reference masks, distinct column titles, focus-change pixel delta, overview treatment pixels, stack divider pixels, `Editor_Pane` and `Canvas_Pane` rendered content pixels, and untouched guard pixels across fractional clips and nonzero host clip/origin.
  2. **Host & example acceptance tests (`design.md:79-84`)**: Still missing an external-consumer test package (`package ..._test` verifying public API usability without internal access), unit tests for `example/editor_pane.odin`, `example/canvas_pane.odin`, and `example/app.odin` (`parse_cli`), and headless host tests for divider drag, overview header drag reorder + suppressed click, pinch, Option-Left / custom middle / disabled pan triggers, glide + wheel takeover, text cache `.Busy` deferral via `host_begin_attempt`, and positive execution of `host_enqueue_action` on `host_leave`.
- **Fix**: Either implement these tests to complete Finding 9 and `design.md:79-84`, or obtain explicit coordinator sign-off to defer/waive the remaining test-matrix items once Finding 1 above is fixed and coordinator GUI `--smoke` passes.

---

## Non-Blocking Observations (Low)

1. **`slot_retire` during live `host_complete` / `host_reconcile` runs without `h.busy` (`compose.odin:207, 231`)**: If a dying pane's `destroy` callback runs inside `slot_retire` during a live `host_complete` or `host_reconcile`, `h.busy` is `false`, so a hostile/reentrant `destroy` callback calling `host_destroy(h)` or mutating `h` would not be caught by the busy guard while `slot_retire` is still iterating `s.list.customs`. Wrapping `slot_retire` in `h.busy` (or deferring `rec_destroy_at` under a busy section) closes this reentrancy window.
2. **Replay lifecycle/scenario split (`replay/main.odin:568-602`, `window.qnt:387-415`)**: As documented in `implementation.md` Deviations 4 & 6, lifecycle actions `reconcile`/`complete`/`tick` in `replay/main.odin` still call `win.lc_*` directly rather than `win.host_reconcile`/`host_complete`/`host_tick`, and controller-facing scenario ops (`wheel`, `timer`, `stale`, `rdown`, `rup`, `sdraw`) run only in the 4 deterministic named `Test$` runs rather than randomized `step`. Acceptable given the explicit documentation and 15/15 + 100/100 passing replays, though routing `reconcile`/`complete`/`tick` through `host_*` would further tighten correspondence.
3. **`smoke_check` `.Blur` check sensitivity (`example/smoke.odin:257-261`)**: Because `smoke_check` runs before `smoke_action`'s refocus guard (`smoke.odin:344-348`), an external OS blur arriving specifically during the `.Blur` settle window would fail `!h.fchild_has` before `smoke_action` can refocus. (Unlikely during an unattended run; other phases survive an OS blur cleanly.)
4. **Carried-over Round 1 Low items (acknowledged in `implementation.md:109`)**: Missing `@(private)` on internal host helpers, per-pane `paths.Painter` initialization in `example/canvas_pane.odin` (4× Metal pipeline compilations), and unused `entry_editor`/`entry_canvas`/`anchor_set` in `example/`.
5. **External `-strict-style` failure**: `odin check -strict-style` fails on `vendor/gekko/text/line.odin:196:2` (outside `odin/strip_window` scope); `odin/strip_window` itself has zero `-strict-style` errors.

---

## Commands for Next Verification / Coordinator Handoff

From the repository root with `MISE_JOBS=2`:

```sh
d=$(mktemp -d "$PWD/.raven/strip-window-r3.XXXXXXXX")
deps=.agents/skills/odin-package-design/scripts/deps.py
MISE_JOBS=2 mise exec -- python "$deps" odin/strip_window/app --require odin/strip_controller --require vendor/gekko/metal
MISE_JOBS=2 mise exec -- python "$deps" odin/strip_window --require odin/strip_controller --forbid odin/drawing --forbid odin/drawing_view --forbid odin/editor --forbid vendor/raven
MISE_JOBS=2 mise exec -- python "$deps" odin/strip_controller --forbid vendor/gekko
MISE_JOBS=2 mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/tests-none"
MISE_JOBS=2 mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/tests-speed"
MISE_JOBS=2 mise exec -- .raven/raven lean prove odin/strip_window/proofs/Window.lean
MISE_JOBS=2 mise exec -- .raven/raven quint check odin/strip_window/window.qnt
MISE_JOBS=2 mise exec -- quint test odin/strip_window/window.qnt --match 'Test$' --backend typescript --seed=12345 --out-itf "$d/{test}.itf.json"
MISE_JOBS=2 mise exec -- quint run odin/strip_window/window.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript
MISE_JOBS=2 mise exec -- odin test odin/strip_window/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/replay-tests"
MISE_JOBS=2 mise exec -- odin build odin/strip_window/replay -vet -vet-packages:main -out:"$d/replay"
for f in "$d"/*Test.itf.json; do test -s "$f" && "$d/replay" "$f"; done
RAVEN_RUNNER=odin/strip_window/replay MISE_JOBS=2 mise exec -- .raven/raven quint test odin/strip_window/window.qnt safe 100 60 12345
MISE_JOBS=2 mise exec -- odin build odin/strip_window/app -vet -vet-packages:main,emaki_strip_window,emaki_strip_window_example -o:speed -out:"$d/strip-window"
# Coordinator on graphical Mac:
MTL_DEBUG_LAYER=1 "$d/strip-window" --smoke
mise run test
```
