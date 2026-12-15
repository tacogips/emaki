# Carousel Controller (`odin/strip_controller`) — Round 3 Independent Review

## Verdict: **APPROVED**

Reviewed commit `944bcb9` (`Balance pointer capture across pan interruption, chrome drags and focus loss`) with zero local diffs in `odin/strip_controller`, `odin/strip_gesture`, `tests/strip_controller_host`, or `mise.toml`.

All Round 2 findings (**R2-1** through **R2-4**) and all previously compile-blocked Round 1 findings (**1–7**) are resolved and verified against the live code, proofs, Quint model, Raven replay, consumer tests, and two-window host test. `mise run test:strip-controller-host` passes end-to-end (exit `0`) with 0 leaks/bad frees across 182 Lean declarations (92 theorems, standard axioms only), 18/18 named Quint runs, 2/2 checked-in ITF regressions, 7/7 replay mutation tests, 100/100 Raven fuzz traces, 1000/1000 Quint `safe` simulation samples, 68/68 consumer tests in both `-o:none` and `-o:speed`, and 1024 allocation-free frames in `tests/strip_controller_host`.

No blocking or functional issues remain. Only minor non-blocking documentation/comment nits and one optional test-tightening suggestion are noted below.

---

## Verification Evidence

All commands were executed in the foreground from `/Users/taco/gits/tacogips/emaki` with complete stdout/stderr captured under `.raven/review-r3-logs/`.

| Check | Command | Exit | Log Path | Outcome |
| --- | --- | ---: | --- | --- |
| Full controller + host suite | `mise run test:strip-controller-host` | 0 | `.raven/review-r3-logs/test_strip_controller_host.log` | **PASS** (Lean 182 decls / 92 theorems; Quint check; 18/18 named runs; 7/7 replay unit/mutation tests; 18 named + 2 regression ITF replays; `lost-timer.json` rejected; 100/100 Raven fuzz traces, `leaks=0 bad_frees=0`; 1000/1000 `safe` samples; 68/68 consumer tests `-o:none` & `-o:speed`; 2-window 1024-frame host `-o:none` & `-o:speed`) |
| Package vet (`strip_controller`) | `odin check odin/strip_controller -no-entry-point -vet` | 0 | `.raven/review-r3-logs/check_controller.log` | **PASS** (0 errors/warnings) |
| Package vet (`consumer`) | `odin check odin/strip_controller/consumer -no-entry-point -vet` | 0 | `.raven/review-r3-logs/check_consumer.log` | **PASS** (0 errors/warnings) |
| Package vet (`replay`) | `odin check odin/strip_controller/replay -vet -vet-packages:main` | 0 | `.raven/review-r3-logs/check_replay.log` | **PASS** (0 errors/warnings) |
| Downstream vet (`strip_window`) | `odin check odin/strip_window -no-entry-point -vet` | 0 | `.raven/review-r3-logs/check_window.log` | **PASS** (0 errors/warnings) |
| Upstream tests (`strip_gesture`) | `odin test odin/strip_gesture -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/review-r3-logs/gesture-tests` | 0 | `.raven/review-r3-logs/test_gesture.log` | **PASS** (55/55, 0 leaks/bad frees) |
| Deps (`strip_controller`) | `python3 .agents/skills/odin-package-design/scripts/deps.py odin/strip_controller --require odin/strip --require odin/strip_layout --require odin/strip_gesture --forbid vendor/gekko --forbid vendor/raven` | 0 | `.raven/review-r3-logs/deps_controller.log` | **PASS** |
| Deps (`consumer`) | `python3 .agents/skills/odin-package-design/scripts/deps.py odin/strip_controller/consumer --require odin/strip_controller --forbid vendor/gekko` | 0 | `.raven/review-r3-logs/deps_consumer.log` | **PASS** |
| Deps (`strip_controller_host`) | `python3 .agents/skills/odin-package-design/scripts/deps.py tests/strip_controller_host --require odin/strip_controller --forbid vendor/gekko` | 0 | `.raven/review-r3-logs/deps_host.log` | **PASS** |
| Replay binary & native link check | `odin build odin/strip_controller/replay -vet -vet-packages:main -out:.raven/review-r3-logs/replay && otool -L .raven/review-r3-logs/replay` | 0 | `.raven/review-r3-logs/build_replay.log`, `.raven/review-r3-logs/otool_replay.log` | **PASS** (`/usr/lib/libSystem.B.dylib` only) |
| Downstream tests (`strip_window`, info) | `odin test odin/strip_window -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/review-r3-logs/window-tests` | 1 | `.raven/review-r3-logs/test_window.log` | 56/57 pass; sole failure is in untracked working-tree `odin/strip_window/round2_test.odin:533` (test setup issue outside `strip_controller`; see below) |

---

## Explicit Verdict on Round 2 Findings (R2-1 .. R2-4)

| # | Round 2 Finding | Round 3 Verdict | Verification Summary |
| :-: | --- | --- | --- |
| **R2-1** | Compile error in `pan_capture` (`"contextless"`) and broken pan-capture holder lifetime | **RESOLVED** | `odin/strip_gesture/gesture.odin:293` now marks `drag_phase` `"contextless"` (`strip_gesture` passes 55/55 tests, and all controller/consumer/replay/window/host/deps checks build cleanly). Capture edge publishing is centralized in `finish` (`odin/strip_controller/controller.odin:701-705`) using `c.capture_sent` against `capture_held(c) = chrome_active(c) || pan_capture(c)`, and `finish` is the **sole** writer of `Result.capture` across the entire package (verified by grep). Every transition—including same-event pan-cancel + chrome-press handoff, duplicate-down cancel + reclaim, key/command/resize pan interruption, deactivation, and overlapping owed-up release (`overlappingReleaseTest` + `tests/overlapping-release.itf.json`)—emits strictly alternating single `Acquire` / single `Release` edges matching Lean's `no_double_acquire`, `no_release_without_acquire`, and `capture_balance`. |
| **R2-2** | `input.odin:475-478` misreports committed glide/pan stops as `Status.Stale` and drops Left pane clicks during glide in `odin/strip_window` | **RESOLVED** | The early `Status.Stale` return after `observe_down` was removed; chrome hit-testing is now directly guarded at `odin/strip_controller/input.odin:473` by `if p.button == .Left && over && !c.hits_dirty`. A fresh Left press during a glide commits the stop, returns `Status.Ok` (`consumed = false`, `capture = .None`), skips stale chrome hit-testing, and lets `odin/strip_window/routing.odin` forward pane clicks normally. `test_r2_down_that_dirties_hits_cannot_start_a_chrome_drag` (`regression_test.odin:222-253`) now unconditionally asserts `.Ok`, `!consumed`, `Capture.None`, and no header focus on release, and passes in `-o:none` and `-o:speed`. |
| **R2-3** | `controller.qnt:306` `doUp` emits `capture: 2` while `s.chrome == true`, contradicting Odin's `release_capture` | **RESOLVED** | `controller.qnt:306` now emits `capture: if (s.chrome or s.phase == 0) 0 else 2`, and `doDeact` (`controller.qnt:345`) emits `capture: if (s.chrome or s.phase == 1) 2 else 0`, matching `finish` / `capture_sent` across every Quint action. `overlappingReleaseTest` (`controller.qnt:587-594`) and `odin/strip_controller/tests/overlapping-release.itf.json` were added and wired into `mise.toml:1165,1171`. All 18 named runs, 2 saved regressions, 100 Raven fuzz traces, and 1000 Quint `safe` samples pass with 0 mismatches. |
| **R2-4** | Stale-down `suppress_click` ordering, deactivation test coverage, and stale doc lines | **RESOLVED (minor doc nits remain)** | `input.odin:388-391` now guards clearing `c.suppress_click` with `p.button == .Left && !p.synthetic && (!p.over_strip || fresh)`, so stale and synthetic downs do not clear suppression. `test_r2_lost_button_and_deactivate_clear_click_suppression` (`regression_test.odin:109-139`) now tests both lost-button (`blur = false`) and deactivation (`blur = true`). `implementation.md:24,142` and `tests.md:131-133` were updated, though a few residual stale comment/doc lines remain (see Non-Blocking Follow-Ups). |

---

## Round 1 Findings (1–7) Final Runtime Confirmation

All Round 1 findings that were compile-blocked in Round 2 are now runtime-verified at HEAD `944bcb9`:

1. **Glide vs. layout transition clock:** Verified (`test_r2_glide_neither_freezes_nor_discards_layout_transition_time`, `replay/main.odin:run_glide_clock`, `replay_test.odin` mutation rejection at step 14, Lean `Clocks`).
2. **Overview header `suppress_click` lifetime:** Verified (`test_r2_overview_reorder_release_before_frame_does_not_swallow_a_normal_click`, `test_r2_lost_button_and_deactivate_clear_click_suppression` for both lost-button and deactivation, stale/synthetic down guard, Lean `leftUp`/`leftDown`).
3. **Enum tag validation before gesture interruption:** Verified (`test_r2_invalid_tags_leave_pan_glide_and_wheel_untouched`, Lean `guarded`/`tagOk`).
4. **Stale `pointer_down` clock and post-`observe_down` chrome guard:** Verified (`test_r2_stale_down_does_not_advance_the_clock`, `test_r2_down_that_dirties_hits_cannot_start_a_chrome_drag`, `staleHeaderPressTest`, Lean `clockAfter`).
5. **Balanced capture across chrome drags, pans, interruption, and geometry changes:** Verified (`test_r2_divider_drag_acquires_and_releases_capture_once`, `test_r2_header_press_holds_capture_until_left_up_even_outside`, `test_r2_geometry_change_ends_divider_drag_and_releases_capture`, `test_r2_closing_the_dragged_pane_releases_capture`, `headerClickTest`, `chromeEndsTest`, `overlappingReleaseTest`, 100 Raven fuzz traces, Lean `Holders`).
6. **Numeric/input edge cases (`math.F32_MAX`, negative clip rejection, unrelated vertical wheel flush, `clear_press` on second-button cancel):** Verified (`test_r2_measure_accepts_the_largest_finite_f32_and_rejects_negative_clips`, `test_r2_unrelated_vertical_scroll_does_not_flush_a_pending_burst`, `test_r2_second_button_cancelling_a_pan_keeps_the_owed_release`).
7. **Encapsulation, `check_registry`, model/proof coverage:** Verified (grep confirms zero direct `Controller` field accesses across `consumer/`, `replay/`, and `tests/strip_controller_host/`; `check_registry` checks all panes up to `len(raw)`; Lean/Quint/replay all pass).

---

## Remaining Non-Blocking Issues (Low Severity / Cleanup)

1. **Stale doc comment in `odin/strip_controller/types.odin:263-264`:**
   The `Capture` doc comment still says `"Deactivation and a pan release may repeat a Release; a host treats capture as a flag."` With `capture_sent` in `finish`, `Release` is strictly edge-triggered and is never repeated on deactivation or on a subsequent owed pan release (as tested by `owedReleaseTest` and `consumer_test.odin:662-665`). Update the comment to state that `Acquire` and `Release` are strictly edge-triggered on the aggregate capture state.
2. **Residual stale status lines in `implementation.md` and `tests.md`:**
   - `odin/strip_controller/implementation.md:6-12` still states Round 2 was not compiled/run, points to a removed section `"Round 2 verification: not run"`, and says only `odin/strip_controller` was touched (`944bcb9` also touched `odin/strip_gesture/gesture.odin` and `mise.toml`); lines `115-117` still state tests read `Controller.s`, `.cam`, and `.next_id` directly (contradicting line `164`); line `173` says `"three named runs"` instead of four (`headerClickTest`, `chromeEndsTest`, `staleHeaderPressTest`, `overlappingReleaseTest`).
   - `odin/strip_controller/tests.md:5-15, 19-20, 178-181` still state nothing has been compiled/run, reference the removed `"Round 2 verification: not run"` section, and describe the superseded Round 1 `last_frame = p.time_ms` glide-clock edit instead of `glide_last`.
3. **Optional consumer test tightening (`odin/strip_controller/consumer/regression_test.odin`):**
   - `regression_test.odin:392` (`!h.captured || released.capture == .Release`) can be tightened to directly assert `down(.Middle, pos).capture == .Release`, `!h.captured`, and `released.capture == .None`.
   - Adding a consumer test for the same-event pan-to-chrome handoff (`Right down → Left down on header → Left up → Right up`, asserting single `Acquire`, `.None` on handoff, single `Release` on Left up, `.None` on Right up) would explicitly pin that transition alongside `overlappingReleaseTest`.

---

## Downstream `odin/strip_window` Note (Informational, Outside Target)

- `odin check odin/strip_window -no-entry-point -vet` passes (exit `0`).
- `odin test odin/strip_window` passes 56/57 tests. The single failure is in the **untracked** working-tree file `odin/strip_window/round2_test.odin:533` (`stale_geometry_reaches_the_controller_as_an_in_strip_press`), where the test flips `h.hits_ok = false` without dirtying `h.ctl` or changing `h.hits_gen`; `strip_controller.pointer_down` therefore legitimately sees `p.generation == c.frame_gen && !c.hits_dirty` and returns `.Ok`. This is a test-setup issue in that untracked `strip_window` file, not a defect in `odin/strip_controller`.
