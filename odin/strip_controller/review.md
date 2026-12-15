# Carousel Controller (`odin/strip_controller`) — Independent Review

## Verdict: **CHANGES REQUESTED**

All builds, type-checks, Lean proofs, Quint checks/runs, Raven replays, package-boundary checks, host smoke tests, and all 54 consumer tests pass on the current on-disk tree (note: `consumer/independent_test.odin` was updated on disk at 10:24:37 during this review; earlier runs at 10:21:54 failed 2 tests before that external update, and subsequent re-runs passed 54/54 in both `-o:none` and `-o:speed`).

However, independent source inspection against `.raven/strip-reference/crates/emaki-gpui/src/kit/carousel_strip.rs`, `carousel_strip/{input.rs,view.rs,view/pan.rs}`, `odin/{strip,strip_layout,strip_gesture}`, and `odin/strip_controller/design.md` found **three high-severity production defects** (layout transitions freeze during glide and `Start_Glide` clobbers the shared frame clock; overview header `suppress_click` leaks and swallows a subsequent Normal-mode header click; unvalidated enum tags in `action`, `command`, and `add_pane` mutate/interrupt running gestures before failing) plus **two medium-severity host/stale-input defects** that must be resolved before acceptance.

---

## Verification Evidence

All commands were executed in the foreground from `/Users/taco/gits/tacogips/emaki` with complete stdout/stderr captured under `.raven/review-logs/`.

| Check | Command | Exit | Log Path | Outcome |
| --- | --- | ---: | --- | --- |
| Package vet (`strip_controller`) | `odin check odin/strip_controller -no-entry-point -vet` | 0 | `.raven/review-logs/check_controller.log` | Pass (0 errors/warnings) |
| Package vet (`consumer`) | `odin check odin/strip_controller/consumer -vet -no-entry-point` | 0 | `.raven/review-logs/check_consumer.log` | Pass (0 errors/warnings) |
| Package vet (`replay`) | `odin check odin/strip_controller/replay -vet -vet-packages:main` | 0 | `.raven/review-logs/check_replay.log` | Pass (0 errors/warnings) |
| Consumer tests (`-o:none`, current tree) | `odin test odin/strip_controller/consumer -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/review-logs/consumer-none-v2` | 0 | `.raven/review-logs/test_consumer_none_v2.log` | Pass (54/54, 0 leaks/bad frees) |
| Consumer tests (`-o:speed`, current tree) | `odin test odin/strip_controller/consumer -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/review-logs/consumer-speed-v2` | 0 | `.raven/review-logs/test_consumer_speed_v2.log` | Pass (54/54, 0 leaks/bad frees) |
| Host integration (`-o:none`) | `odin run tests/strip_controller_host -vet -o:none -out:.raven/review-logs/host-none` | 0 | `.raven/review-logs/host_none.log` | Pass (2 windows, stale timers, 1024 alloc-free frames) |
| Host integration (`-o:speed`) | `odin run tests/strip_controller_host -vet -o:speed -out:.raven/review-logs/host-speed` | 0 | `.raven/review-logs/host_speed.log` | Pass |
| Deps (`strip_controller`) | `python3 .agents/skills/odin-package-design/scripts/deps.py odin/strip_controller --require odin/strip --require odin/strip_layout --require odin/strip_gesture --forbid vendor/gekko --forbid vendor/raven` | 0 | `.raven/review-logs/deps_controller.log` | Pass (`strip`, `strip_controller`, `strip_gesture`, `strip_layout`) |
| Deps (`consumer`) | `python3 .agents/skills/odin-package-design/scripts/deps.py odin/strip_controller/consumer --require odin/strip_controller --forbid vendor/gekko` | 0 | `.raven/review-logs/deps_consumer.log` | Pass |
| Deps (`strip_controller_host`) | `python3 .agents/skills/odin-package-design/scripts/deps.py tests/strip_controller_host --require odin/strip_controller --forbid vendor/gekko` | 0 | `.raven/review-logs/deps_host.log` | Pass |
| Linked native libs (`replay`) | `otool -L .raven/review-logs/replay` | 0 | `.raven/review-logs/otool.log` | Pass (`/usr/lib/libSystem.B.dylib` only; note command exited 1 only because `odin run` had removed `.raven/review-logs/host-none`) |
| Lean proof | `.raven/raven lean prove odin/strip_controller/proofs/Controller.lean` | 0 | `.raven/review-logs/lean_prove.log` | Pass (`108 declarations, 59 theorems, only propext/Classical.choice/Quot.sound`) |
| Quint type check | `.raven/raven quint check odin/strip_controller/controller.qnt` | 0 | `.raven/review-logs/quint_check.log` | Pass |
| Quint named tests | `quint test odin/strip_controller/controller.qnt --match 'Test$' --backend typescript --seed=12345 --out-itf '.raven/review-logs/itf/{test}.itf.json'` | 0 | `.raven/review-logs/quint_test.log` | Pass (14/14 named runs) |
| Replay driver unit & mutation tests | `odin test odin/strip_controller/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/review-logs/replay-tests` | 0 | `.raven/review-logs/replay_tests.log` | Pass (7/7, 0 leaks/bad frees) |
| Replay driver build | `odin build odin/strip_controller/replay -vet -vet-packages:main -out:.raven/review-logs/replay` | 0 | `.raven/review-logs/replay_build.log` | Pass |
| Replay named + regression ITF traces | `.raven/review-logs/replay .raven/review-logs/itf/*Test.itf.json odin/strip_controller/tests/pending-wheel.itf.json` | 0 | `.raven/review-logs/replay_named.log` | Pass (15/15 traces, `leaks=0 bad_frees=0`) |
| Replay mutated trace rejection | `.raven/review-logs/replay .raven/review-logs/lost-timer.json` | 1 | `.raven/review-logs/replay_mutant.log` | Pass (rejected at step 7 `action timer kind STATE_MISMATCH`, expected/actual diff exact) |
| Raven fuzz replay | `RAVEN_RUNNER=odin/strip_controller/replay .raven/raven quint test odin/strip_controller/controller.qnt safe 100 60 12345` | 0 | `.raven/review-logs/raven_quint_test.log` | Pass (100/100 traces, `leaks=0 bad_frees=0`, seed 12345, max-steps 60) |
| Quint invariant simulation | `quint run odin/strip_controller/controller.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript --verbosity=1` | 0 | `.raven/review-logs/quint_run.log` | Pass (1000/1000 samples, max-steps 60, seed 12345) |

*Note on earlier logs:* `.raven/review-logs/test_consumer_none.log` and `.raven/review-logs/test_consumer_speed.log` (run at 10:21:54 before the external 10:24:37 edit to `independent_test.odin`) exited 1 on 2 tests (`test_alloc_hot_paths_use_neither_allocator_with_many_columns_and_deep_stacks` bounds check and `test_boundary_malformed_values_leave_state_untouched`). The `v2` logs above reflect the current on-disk state.

---

## Actionable Findings

### High Severity (Must Fix)

#### 1. Gliding freezes 180 ms layout transitions and `Start_Glide` clobbers the shared frame clock
- **Locations:** `odin/strip_controller/frame.odin:89-121`, `odin/strip_controller/input.odin:658-663`
- **Issue:**
  1. In `frame.odin:117-121`:
     ```odin
     elapsed_ms = c.trans_ms + dt * 1000.0,
     ...
     if glided {
         in_.elapsed_ms = c.trans_ms
     }
     ```
     While a glide is active (`phase == .Gliding`), `in_.elapsed_ms` is frozen at `c.trans_ms` and never advances by `dt * 1000.0`. Any active 180 ms layout transition freezes until the glide finishes. In the Rust reference (`view.rs:485-491`), `transition_start` advances strictly with wall-clock `now` regardless of glide phase.
  2. In `input.odin:658-663`, starting a glide overwrites the shared `c.last_frame`:
     ```odin
     if o.kind == .Start_Glide {
         c.last_frame = p.time_ms
         c.has_frame = true
     }
     ```
     Because `c.last_frame` also drives `c.trans_ms` advancement, a pan from `t = 10` to `t = 100` while a layout transition is active discards `90 ms` of transition elapsed time on release (and then freezes it for the entire glide).
- **Fix:** Separate the glide clock from the layout/transition clock (e.g., track `glide_last_ms: u64` set to `p.time_ms` on `Start_Glide` and updated to `now` when `step_glide` runs, or track `trans_start_ms: u64` directly like Rust), and remove `if glided { in_.elapsed_ms = c.trans_ms }`. Add a consumer test verifying that a 180 ms layout transition completes on schedule while a glide is running.

#### 2. Overview header drag `suppress_click` leaks and swallows a later Normal-mode header click
- **Locations:** `odin/strip_controller/input.odin:461-470`, `575-582`, `669-689`
- **Issue:** `header_move` sets `c.suppress_click = true` and dispatches `Focus_Column` + `Swap_Columns` (which sets `c.hits_dirty = true`). In `pointer_up_impl:669-689`, `c.suppress_click` is only cleared inside:
  ```odin
  if hd.active && !c.hits_dirty {
      if col, ok := hit_header(c, p.pos); ok {
          if first, fok := strip.pane_at(&c.s, col, 0); fok && first == hd.first {
              if c.suppress_click {
                  c.suppress_click = false
  ```
  If the user releases Left before the next frame (`c.hits_dirty == true`), or releases Left outside the 24 px header strip after reordering, or loses button state in `pointer_move_impl` (`no_button` at lines 575–581 does not clear `c.suppress_click`), then `c.suppress_click` stays `true`.
  If the user then exits Overview via `Cmd+O` or pinch and clicks a column header in **Normal** mode, `pointer_down_impl:464-467` only resets `c.suppress_click = false` when `c.s.mode.kind == .Overview`. On `pointer_up` in Normal mode, `if c.suppress_click` fires and silently drops the Normal-mode header focus click (`design.md:74`: "Suppress just that drag's click, including after multiple swaps").
- **Fix:** In `pointer_up_impl` for `p.button == .Left`, read and clear `suppress := c.suppress_click; c.suppress_click = false` unconditionally (before checking `hd.active && !c.hits_dirty`). Also clear `c.suppress_click = false` in `pointer_move_impl` on `no_button` (lines 575–581) and on every header `pointer_down`. Add a consumer test covering: overview reorder -> release before frame (or outside header) -> `Cmd+O` to Normal -> header click focuses column.

#### 3. Unvalidated enum tags in `action`, `command`, and `add_pane` disturb running gestures or succeed silently
- **Locations:** `odin/strip_controller/controller.odin:852-874`, `922-960`; `odin/strip_controller/types.odin:190-216`
- **Issue:** Violates `design.md:26` ("Invalid requests fail before editing") and `design.md:53` ("Validate tags, finite values, bounds and narrowing before use"):
  1. `action(c, Command_Action(99))` (`controller.odin:872-874`) does not validate `u8(a) <= u8(Command_Action.Toggle_Overview)`. `action_command` falls through to `return strip.cmd_focus_step(0)` (`types.odin:215`), so an invalid tag returns `Status.Ok` (`consumed = true`), interrupts any active pan/glide, and clears a pending wheel burst.
  2. `command_impl` (`controller.odin:852-869`) validates `cmd.kind`, but does not validate `cmd.center` for `.Set_Center_Mode` before calling `dispatch`. Passing `strip.cmd_set_center_mode(strip.Center_Mode(99))` while panning or gliding calls `interrupt` (cancelling and settling the gesture) before `strip.apply` rejects it with `.Invalid_Input`.
  3. `add_pane_impl` (`controller.odin:922-960`) validates `kind`, but does not validate `width.kind` (`u8(width.kind) <= u8(strip.Width_Kind.Fixed)`) before calling `interrupt` at line 949. An invalid `Width_Spec` cancels and settles an active pan/glide before failing with `.Invalid_Input`.
- **Fix:** Validate `Command_Action` in `action` (returning `.Invalid_Input` with `finish`), validate `cmd.center` in `command_impl` for `.Set_Center_Mode`, and validate `width.kind` in `add_pane_impl`, all before `interrupt`. Add regression tests exercising each invalid tag while a pan or glide is active.

---

### Medium Severity

#### 4. Stale `pointer_down` advances `c.clock` and mutates button/ownership state; stale `fresh` reused after `observe_down`
- **Locations:** `odin/strip_controller/input.odin:379-405`, `442-471`
- **Issue:**
  1. `design.md:53` states: "Do not advance clocks for stale callbacks." Unlike `timer_impl` (`input.odin:254-265`), which checks staleness before `clock_ok` / `clock_set`, `pointer_down_impl` calls `clock_set(c, p.time_ms)` at line 379 before checking `p.over_strip && !fresh` at lines 402 and 451.
  2. For non-synthetic stale downs, lines 385–401 also set `c.buttons |= bit`, call `gest.up_on_down(&c.up, btn)` (potentially clearing an owed release), and may cancel a duplicate-down drag before returning `Status.Stale`. (`controller.qnt:275` currently encodes this `held`/`owned` mutation on `s.dirty`.)
  3. On a non-stale down where `claim_gate` is false, `gest.observe_down` at line 443 may cancel and settle a running pan (setting `c.hits_dirty = true`). Execution then falls through to chrome hit-testing at line 457 using the stale local boolean `fresh` computed at line 381 before `observe_down`, allowing a divider or header drag to start against now-dirty `c.chrome` rectangles.
- **Fix:** Check `p.over_strip && !fresh` before `clock_set` so stale downs never advance `c.clock` (and align whether stale downs should also avoid mutating `c.buttons`/`c.up`—updating `controller.qnt` `doDown` in lockstep if changed). At line 457, require `!c.hits_dirty` in addition to `fresh`.

#### 5. Divider and overview header drags do not acquire/release capture and survive `measure` geometry changes
- **Locations:** `odin/strip_controller/input.odin:457-471`, `669-689`; `odin/strip_controller/controller.odin:1065-1079`
- **Issue:**
  1. `types.odin:261` defines `Capture.Acquire` as "start window-level capture of moves and ups", and `design.md:74` requires divider and header drags to "End on left up inside or outside, lost buttons, stale identity or deactivation." However, `pointer_down_impl` only emits `res.capture = .Acquire` for pan claims (line 439), not for divider drags (line 459) or overview header drags (line 465), and `pointer_up_impl` does not emit `Capture.Release` when ending them. A macOS Gekko host that relies on `Result.capture` to route outside moves/ups will drop outside releases and drags for dividers and headers.
  2. `measure_impl` (`controller.odin:1065-1079`) interrupts pan/glide on width change ("Cancel incompatible captures before changing their basis", `design.md:51`), but leaves `c.divider`, `c.header_drag`, and `c.header_down` active across width, height, origin, and clip changes.
- **Fix:** Either emit `Capture.Acquire`/`.Release` for divider and header drags as well (disjoint from pan claims because `claim_gate` rejects chrome) or document the required host left-drag routing contract explicitly in `types.odin`/`design.md`. Clear `c.divider`, `c.header_drag`, `c.header_down`, and `c.suppress_click` in `measure_impl` when geometry changes.

---

### Low Severity / Cleanup

#### 6. Minor input/numeric edge cases
- `controller.odin:1049-1058`: `measure_impl` uses literal `3.4e38` instead of `math.F32_MAX` (used by `coord_ok` in `input.odin:30`), rejecting finite `f32` values in `(3.4e38, 3.4028234e38]`. Also consider rejecting negative `clip.w` / `clip.h` explicitly or documenting that negative dimensions act as an empty clip.
- `input.odin:174-180`: In `wheel_impl`, when `!axis.has` (e.g., an unrelated vertical scroll with `dy != 0, dx == 0, ended = true` in Normal mode), `if ev.ended && c.wheel_pending` still flushes a pending horizontal wheel burst even though `design.md:63` states "A terminal zero-axis event with pending work flushes that burst even when the axis is absent. An unrelated vertical scroll passes." Guard the flush with `ev.dx == 0 && ev.dy == 0`.
- `input.odin:443`: When `observe_down` cancels a `Pending`/`Panning` drag on a second button press, `clear_press(c)` is deferred until the owned button's `pointer_up` (harmless because `ph` is `.Idle` then, but calling `clear_press(c)` on cancellation keeps press state tight).

#### 7. Encapsulation, test completeness, and stale docs
- **Public API boundary in `replay/` and `consumer/`:** `replay/main.odin:180,183,184,305` reads internal `Controller` fields (`c.cam`, `c.drag`, `c.up`, `c.instance`), and `consumer_test.odin`/`independent_test.odin` read `c.s`/`c.drag` and write `c.next_id`. Consider exposing read-only public queries (e.g. visual position, drag phase, owned-up flag, instance/token query or test hook) so `replay/` does not depend on struct layout internals.
- **`independent_test.odin:61`:** `check_registry` loops `for i in 0 ..< min(n, 16)` even though `raw` and `Ids.v` are `[64]u64`, leaving panes 16..39 unchecked in the 40-pane allocation test. Change `min(n, 16)` to `n`.
- **Stale status docs:** `implementation.md:3-6, 21, 135, 141` and `tests.md:5-11` still state that nothing has been compiled/run and list 12 named Quint runs (there are 14, including `wheelFrameTest` and `owedReleaseTest`).
- **Model/proof gaps:** `controller.qnt` does not model deferred-click invalidation (`replay_valid` across wheel/deactivation/close/reopen), overview header reorder, fractional overview click exit, or glide-clock-at-release. `proofs/Controller.lean` does not model `Wheel.cancel` (command/mode/deactivate invalidation of a pending burst without bumping `serial`).

---

## Audit Summary by Dimension

- **Functional parity with Rust reference (`carousel_strip.rs`, `input.rs`, `view.rs`, `view/pan.rs`):** Strong overall. Default config (`gap=8`, `min_width=1`, `Center_Mode.Never`, `overscan=1`, `Wheel_Snap.Column`, `Pan_Release.Free`, `threshold=4.0`, bare Right + Alt+Left triggers), all 13 default key chords and action-to-command mappings, `Pane_Kind` variants, ASCII case-folding `column_of_title`, join-weight staging on `Consume_Right_Into_Focused`, wheel direction/shift/lines/150 ms debounce, pinch thresholds (`< 0.85` / `> 1.15`), overview initial/scroll/exit-plan spring handoff, divider pair conservation, and pan capture / click replay semantics faithfully preserve Rust behavior while hardening stale/malformed inputs. Exceptions are Findings #1–#6 above.
- **No logic duplication across `strip`, `strip_layout`, `strip_gesture`:** Verified. Reducer order/focus/camera/mode stay in `strip`; stack solve, divider math, join weight, tier history, transitions, projection, snap target, wheel axis/scroll, and overview helpers stay in `strip_layout`; trigger matching, claim gate, drag state machine, velocity/glide, `Up_Ownership`, and click-replay predicates stay in `strip_gesture`.
- **Ownership, capacity, and hot-path cost:** Verified. Fixed-address owner check (`c.owner == c`), shallow-copy rejection, idempotent `release`, `storage_bytes` overflow checks, partial-init unwinding, title compaction/reclaim, zero retained caller pointers, zero allocations across frames/wheel/pan/glide/divider/timer (verified under `panic_allocator` and counting allocator at 40–64 columns and 6-deep stacks, plus 1024 frames in `tests/strip_controller_host`), and 90-step structural OOM sweep with 0 leaks/bad frees. Dependency checks confirm no `vendor/gekko` or `vendor/raven` leaks into production, and headless `replay` links only `libSystem.B.dylib`.
- **Proofs, Quint model, and Raven replay:** `Controller.lean` proves 59 theorems cleanly with standard axioms only and accurately states its discrete scope. `controller.qnt` checks `safe` across 14 named runs, 100 Raven replay traces, and 1000 simulation samples with strict decode, no state reconstruction from expected rows, and verified mutation rejection (`replay_test.odin` + `lost-timer.json`).
