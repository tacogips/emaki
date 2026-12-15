# Carousel Controller (`odin/strip_controller`) — Round 2 Independent Review

## Verdict: **CHANGES REQUESTED**

Round 2 did not compile or run prior to this review because the previous sessions could not execute shell commands. Executing the verification suite now confirms that **all Odin checks, consumer tests, replay tests, `odin/strip_window` checks/tests, host integration tests, and package dependency checks fail to compile** with a single immediate error in `odin/strip_controller/controller.odin:720` (`proc "contextless"` calling non-contextless `gest.drag_phase`), which also blocks running Raven replay against the real controller.

Lean proofs (182 declarations, 92 theorems, standard axioms only) and Quint checks (`quint check`, 17/17 named runs, and 1000-sample `safe` simulation) **pass**.

In addition to the compile blocker, independent source inspection of the Round 2 changes against `odin/strip_controller/design.md`, `odin/strip_controller/review.md`, `odin/{strip,strip_layout,strip_gesture}`, `odin/strip_window`, and `.raven/strip-reference/crates/emaki-gpui/src/kit/carousel_strip/view/pan.rs` found **three Round 2 logic/model defects** that should be fixed together before re-running the suite:
1. **Capture-holder accounting bug** in `pan_capture` (`controller.odin:719-737`) that violates the newly proved Lean `no_double_acquire` / `capture_balance` contract whenever a pan is interrupted (by a key, command, resize, or second-button press) and a chrome press occurs before the owed physical pan release arrives.
2. **Broken `Status.Stale` semantics and `strip_window` click regression** at `input.odin:475-478`, which returns `Status.Stale` after already mutating `c.clock`/`c.left_down` and committing a glide-stop `Camera_Target` event, causing `odin/strip_window/routing.odin:94-98` to drop Left clicks on pane interiors during a glide.
3. **Quint-vs-Odin capture mismatch** at `controller.qnt:306` (`doUp` for `b == 1 and s.owned` emits `capture: 2` even while `s.chrome == true`), which contradicts Odin's `release_capture` and will fail Raven fuzz replay.

---

## Verification Evidence

All commands were executed in the foreground from `/Users/taco/gits/tacogips/emaki` with complete stdout/stderr captured under `.raven/review-r2-logs/`.

| Check | Command | Exit | Log Path | Outcome |
| --- | --- | ---: | --- | --- |
| Package vet (`strip_controller`) | `odin check odin/strip_controller -no-entry-point -vet` | 1 | `.raven/review-r2-logs/check_controller.log` | **FAIL** (`controller.odin(720:8)` contextless error) |
| Package vet (`consumer`) | `odin check odin/strip_controller/consumer -vet -no-entry-point` | 1 | `.raven/review-r2-logs/check_consumer.log` | **FAIL** (same `controller.odin(720:8)`) |
| Package vet (`replay`) | `odin check odin/strip_controller/replay -vet -vet-packages:main` | 1 | `.raven/review-r2-logs/check_replay.log` | **FAIL** (same `controller.odin(720:8)`) |
| Downstream vet (`strip_window`) | `odin check odin/strip_window -vet -no-entry-point` | 1 | `.raven/review-r2-logs/check_window.log` | **FAIL** (same `controller.odin(720:8)`) |
| Consumer tests (`-o:none`) | `odin test odin/strip_controller/consumer -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/review-r2-logs/consumer-none` | 1 | `.raven/review-r2-logs/test_consumer_none.log` | **FAIL** (compile error at `controller.odin(720:8)`) |
| Consumer tests (`-o:speed`) | `odin test odin/strip_controller/consumer -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/review-r2-logs/consumer-speed` | 1 | `.raven/review-r2-logs/test_consumer_speed.log` | **FAIL** (compile error at `controller.odin(720:8)`) |
| Replay unit & mutation tests | `odin test odin/strip_controller/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/review-r2-logs/replay-tests` | 1 | `.raven/review-r2-logs/test_replay.log` | **FAIL** (compile error at `controller.odin(720:8)`) |
| Downstream tests (`strip_window`) | `odin test odin/strip_window -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/review-r2-logs/window-tests` | 1 | `.raven/review-r2-logs/test_window.log` | **FAIL** (compile error at `controller.odin(720:8)`) |
| Host integration (`-o:none`) | `odin run tests/strip_controller_host -vet -o:none -out:.raven/review-r2-logs/host-none` | 1 | `.raven/review-r2-logs/host_none.log` | **FAIL** (compile error at `controller.odin(720:8)`) |
| Host integration (`-o:speed`) | `odin run tests/strip_controller_host -vet -o:speed -out:.raven/review-r2-logs/host-speed` | 1 | `.raven/review-r2-logs/host_speed.log` | **FAIL** (compile error at `controller.odin(720:8)`) |
| Deps (`strip_controller`) | `python3 .agents/skills/odin-package-design/scripts/deps.py odin/strip_controller --require odin/strip --require odin/strip_layout --require odin/strip_gesture --forbid vendor/gekko --forbid vendor/raven` | 1 | `.raven/review-r2-logs/deps_controller.log` | **FAIL** (Odin build inside `deps.py` failed at `controller.odin(720:8)`) |
| Deps (`consumer`) | `python3 .agents/skills/odin-package-design/scripts/deps.py odin/strip_controller/consumer --require odin/strip_controller --forbid vendor/gekko` | 1 | `.raven/review-r2-logs/deps_consumer.log` | **FAIL** (same compile error) |
| Deps (`strip_controller_host`) | `python3 .agents/skills/odin-package-design/scripts/deps.py tests/strip_controller_host --require odin/strip_controller --forbid vendor/gekko` | 1 | `.raven/review-r2-logs/deps_host.log` | **FAIL** (same compile error) |
| Lean proof | `.raven/raven lean prove odin/strip_controller/proofs/Controller.lean` | 0 | `.raven/review-r2-logs/lean.log` | **PASS** (`182 declarations, 92 theorems, only propext/Classical.choice/Quot.sound`) |
| Quint type check | `.raven/raven quint check odin/strip_controller/controller.qnt` | 0 | `.raven/review-r2-logs/quint_check.log` | **PASS** |
| Quint named tests | `quint test odin/strip_controller/controller.qnt --match 'Test$' --backend typescript --seed=12345 --out-itf '.raven/review-r2-logs/itf/{test}.itf.json'` | 0 | `.raven/review-r2-logs/quint_test.log` | **PASS** (17/17 passing, ITF traces generated under `.raven/review-r2-logs/itf/`) |
| Quint invariant simulation | `quint run odin/strip_controller/controller.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript --verbosity=1` | 0 | `.raven/review-r2-logs/quint_run.log` | **PASS** (`No violation found`, 1000 samples, max-steps 60, seed 12345) |
| Replay build, named traces & Raven fuzz | `odin build odin/strip_controller/replay ...`, `$d/replay`, `RAVEN_RUNNER=odin/strip_controller/replay .raven/raven quint test ...` | — | *(blocked by `check_replay.log`)* | **BLOCKED** (cannot build replay binary until `controller.odin:720` compiles) |

---

## Explicit Verdict on Round 1 Findings (1–7)

| # | Round 1 Finding | Round 2 Verdict | Summary |
| :-: | --- | --- | --- |
| 1 | Gliding freezes 180 ms layout transitions and `Start_Glide` clobbers shared frame clock | **UNVERIFIED (Implementation Sound; Compile Blocked)** | `Controller.glide_last` cleanly separates the glide clock from `last_frame`. `pointer_up_impl` stamps only `glide_last` (`input.odin:703`), `frame_impl` advances `elapsed_ms = c.trans_ms + dt * 1000.0` unconditionally (`frame.odin:88-118`), and commits `glide_last = now` before `layout.frame` so retries do not double-step. Lean `Clocks` lemmas pass. Runtime verification of `test_r2_glide_neither_freezes_nor_discards_layout_transition_time` and `replay/main.odin:run_glide_clock` is blocked by `controller.odin:720`. |
| 2 | Overview header drag `suppress_click` leaks into a later Normal-mode header click | **PARTIALLY RESOLVED (Compile Blocked; Minor Defect)** | `pointer_up_impl` (`input.odin:669-673`) reads and clears `c.suppress_click` on every Left release before branching; `pointer_move_impl` (`no_button`, `input.odin:616`), `deactivate_impl` (`input.odin:769`), and `measure_impl` (`controller.odin:1221`) also clear it. Minor defects: `input.odin:388-391` clears `c.suppress_click` before rejecting stale Left downs, and `test_r2_lost_button_and_deactivate_clear_click_suppression` tests lost-button only (not deactivation). Runtime verification is blocked by `controller.odin:720`. |
| 3 | Unvalidated enum tags in `action`, `command`, and `add_pane` disturb running gestures or succeed silently | **UNVERIFIED (Implementation Sound; Compile Blocked)** | `action` (`controller.odin:1019`), `command_impl` (`controller.odin:1008` for `Set_Center_Mode`), and `add_pane_impl` (`controller.odin:1079` for `width.kind`) all validate tags before `interrupt`/`dispatch`, matching `strip.command_valid` and `strip.spec_valid` verbatim. Lean `guarded`/`tagOk` lemmas pass. Runtime verification of `test_r2_invalid_tags_leave_pan_glide_and_wheel_untouched` is blocked by `controller.odin:720`. |
| 4 | Stale `pointer_down` advances `c.clock` and mutates button/ownership state; stale `fresh` reused after `observe_down` | **CHANGES REQUESTED** | Skipping `clock_set` on stale downs (`input.odin:384-386`) is clean and button bookkeeping is explicitly kept consistent with `controller.qnt` `doDown`. **However**, `input.odin:475-478` returns `Status.Stale` after already mutating `c.clock`/`c.left_down` and committing a glide/pan settlement event, and breaks Left pane clicks during a glide in `odin/strip_window` (see Finding R2-2 below). Additionally, `regression_test.odin:237` wraps its assertions in `if r.status == .Stale`, allowing a vacuous pass. |
| 5 | Divider and overview header drags lack capture and survive `measure` geometry changes | **CHANGES REQUESTED** | `measure_impl` (`controller.odin:1218-1221`) properly clears `divider`, `header_drag`, `header_down`, and `suppress_click` on any geometry change. **However**, `pan_capture` (`controller.odin:719`) causes the package-wide compile error AND drops pan capture too early on `interrupt`/`observe_down` before `Release` is emitted, causing duplicate `Acquire` / premature `Release` / duplicate `Release` (see Finding R2-1 below). Furthermore, `controller.qnt:306` diverges from Odin's `release_capture` when `s.chrome` and `s.owned` are both true (see Finding R2-3 below). |
| 6 | Minor numeric/input edge cases (`3.4e38`, vertical wheel flush, `clear_press` on `observe_down`) | **UNVERIFIED (Implementation Sound; Compile Blocked)** | `measure_impl` (`controller.odin:1201-1211`) uses `coord_ok` (`math.F32_MAX`) and rejects negative `clip.w`/`clip.h`; `wheel_impl` (`input.odin:177`) guards absent-axis terminal flush with `ev.dx == 0 && ev.dy == 0`; `pointer_down_impl` (`input.odin:457-459`) calls `clear_press(c)` when a second button cancels a pan. Runtime verification is blocked by `controller.odin:720`. |
| 7 | Encapsulation, `check_registry`, stale docs, model/proof gaps | **PARTIALLY RESOLVED (Compile Blocked; Minor Issues)** | Read-only observers + `skip_ids` (`controller.odin:494-591`) completely remove direct field accesses across `consumer/`, `replay/`, and `tests/strip_controller_host/` (verified by grep). `check_registry` (`independent_test.odin:79`) now checks all `min(n, len(raw))` (up to 64) panes. Lean passes with `Wheel.cancel` and Round 2 contracts; Quint passes `check`, 17/17 named runs, and 1000-sample `safe`. Remaining gaps: `controller.qnt:306` capture mismatch (Finding R2-3), stale lines in `implementation.md:24,167` and `tests.md:131-136` (Finding R2-4), and replay/tests blocked by `controller.odin:720`. |

---

## Actionable Round 2 Findings

### Blocker / High Severity

#### R2-1. Compile error in `pan_capture` (`"contextless"`) and broken pan-capture holder lifetime
- **Locations:** `odin/strip_controller/controller.odin:120, 533-535, 699-737`; `odin/strip_controller/input.odin:430-452, 455-460, 503-508, 633-637, 706-708, 770-773`
- **Issue:**
  1. **Build blocker:** `pan_capture :: proc "contextless" (c: ^Controller) -> bool` (`controller.odin:719-722`) calls `gest.drag_phase(&c.drag)`, which is declared without `"contextless"` in `odin/strip_gesture/gesture.odin:293`. This breaks compilation of `strip_controller`, `consumer`, `replay`, `strip_window`, `tests/strip_controller_host`, and `deps.py`. Simply removing `"contextless"` from `pan_capture` will cascade compile errors to its `"contextless"` callers: `capture_held` (`controller.odin:727`), `release_capture` (`controller.odin:733`), and `chrome_acquire` (`input.odin:503`).
  2. **Capture-accounting bug (violates Lean `no_double_acquire` / `capture_balance`):** Defining pan capture as `gest.drag_phase(&c.drag) == .Pending || .Panning` drops the pan holder *before* `Capture.Release` is ever emitted whenever a pan is cancelled by `interrupt` (key/command/width-change) or by a second button via `observe_down` (`input.odin:456`):
     - **Repro 1 (Left-on-header while Right is Pending):**
       1. `pointer_down(.Right, pane)` → `drag.phase = .Pending`, `up` owns `.Right`, emits `Capture.Acquire`.
       2. `pointer_down(.Left, header)` → `observe_down` cancels `.Pending` to `.Idle` returning `.None` (`c.hits_dirty` stays `false`), `clear_press(c)` runs, `c.up` still owns `.Right` (no `Release` emitted). Execution falls through to `hit_header` → `chrome_acquire` sees `pan_capture(c) == false` and emits a **second `Capture.Acquire`**!
       3. `pointer_up(.Left, header)` → `finish` sees `!pan_capture(c)` and emits `Capture.Release` while `.Right` is still held and owed!
       4. `pointer_up(.Right, pane)` → `release_capture` emits a **second `Capture.Release`**.
     - **Repro 2 (`key` interrupts pan, frame paints, then Left presses header before Right releases):**
       1. `pointer_down(.Right, pane)` → `Acquire`.
       2. `key(Cmd+H)` → `interrupt` cancels pan to `.Idle` (no `Release`, host keeps capture waiting for owed Right up).
       3. `frame` paints → `hits_dirty = false`.
       4. `pointer_down(.Left, header)` → `chrome_acquire` sees `pan_capture(c) == false` and emits a **duplicate `Capture.Acquire`**.
       5. `pointer_up(.Left)` → `finish` emits premature `Capture.Release`; `pointer_up(.Right)` emits duplicate `Capture.Release`.
     - In both repros, `capture_active(c)` also reports `false` while the host is still holding pan capture.
- **Fix:** Replace `pan_capture(c)` with an explicit `pan_cap: bool` field on `Controller` (matching `chrome_cap: bool` and the Lean `Holders` model):
  - Set `c.pan_cap = true` when `gest.begin` returns `.Claim` (`input.odin:431`), after checking `had_capture := capture_held(c)`.
  - Clear `c.pan_cap = false` strictly at the four sites that release pan capture: duplicate-down cancel (`input.odin:408`), `no_button` cancel (`input.odin:636`), owned `up_on_up` (`input.odin:707`), and `deactivate_impl` (`input.odin:772`, where `res.capture = .Release` is already set).
  - Then `capture_held(c)` is simply `c.chrome_cap || c.pan_cap` (which is also genuinely `"contextless"`, fixing the compile error in one stroke without touching `strip_gesture`!).
  - Add a regression test exercising Repro 1 (Right down → Left down on header → Left up → Right up) verifying balanced single `Acquire` / single `Release` and accurate `capture_active`.

#### R2-2. `input.odin:475-478` misreports committed glide/pan stops as `Status.Stale` and drops Left pane clicks during glide in `odin/strip_window`
- **Locations:** `odin/strip_controller/input.odin:473-483`; `odin/strip_controller/consumer/regression_test.odin:231-246`; downstream `odin/strip_window/routing.odin:90-98`
- **Issue:**
  ```odin
  if p.button == .Left && p.over_strip && c.hits_dirty {
      res.status = .Stale
      return
  }
  ```
  When a fresh Left down arrives over the strip during a glide (or while a Right pan is active), lines 415–420 / 456 stop the glide/pan and commit `cmd_set_camera_x` (emitting a `Camera_Target` event into `res` and setting `c.hits_dirty = true`), after `c.clock` was already advanced at line 385 and `c.left_down = true` was set at line 465. Returning `res.status = .Stale` at line 476:
  1. Violates the `Status.Stale` contract ("no effect") by returning `.Stale` alongside committed `Camera_Target` events, an advanced `c.clock`, and a sticky `c.left_down = true` (which blocks wheel input until Left up).
  2. Regresses Left clicks on a **pane interior** during a glide in `odin/strip_window/routing.odin:90-98`: `if status == .Stale { h.cnt.stale += 1 }`, and `if status != .Ok ... { return consumed }` drops the click instead of focusing and forwarding it to the child pane (unlike both Round 1 and `.raven/strip-reference/.../view/pan.rs:128-174`).
  3. In `regression_test.odin:237`, wrapping the assertions in `if r.status == .Stale { ... }` hides failures if `r.status` happens to be `.Ok`.
- **Fix:** Remove `input.odin:475-478` and guard chrome hit-testing directly at `input.odin:483` with `!c.hits_dirty`:
  ```odin
  if p.button == .Left && p.over_strip && fresh && !c.hits_dirty && gest.point_visible(p.pos, c.origin, view_size(c), c.clip) {
  ```
  Update `test_r2_down_that_dirties_hits_cannot_start_a_chrome_drag` (`regression_test.odin:233-246`) to unconditionally assert `r.status == .Ok`, `!r.consumed`, `r.capture == .None`, `!h.captured`, and that the subsequent `up(&h, .Left, hp)` does not focus/click the header.

---

### Medium Severity

#### R2-3. `controller.qnt` `doUp` emits `capture: 2` while `s.chrome == true`, contradicting Odin's `release_capture`
- **Locations:** `odin/strip_controller/controller.qnt:302-307`; `odin/strip_controller/controller.odin:733-737`; `odin/strip_controller/input.odin:707`
- **Issue:** In `controller.qnt`, the sequence `aAdd(0) → aFrame(0) → aDown(3000, 1) → aDeact(3010) → aHDown(3020) → aUp(3030, 1)` is legal under `step` (after `aDeact`, `m.held == 0`, `m.phase == 0`, `m.mode == 0`, `m.owned == true`, so `aHDown` sets `m.chrome = true`). On `aUp(3030, 1)`:
  - `controller.qnt:306` unconditionally emits `capture: 2` (`Release`).
  - Odin's `pointer_up_impl` calls `release_capture(c, &res)`, which sees `capture_held(c) == true` (because `c.chrome_cap == true`) and emits `capture: 0` (`Capture.None`).
  - This will fail `RAVEN_RUNNER=odin/strip_controller/replay .raven/raven quint test odin/strip_controller/controller.qnt safe 100 60 12345` with a `State_Mismatch` whenever fuzzing hits that sequence.
- **Fix:** In `controller.qnt:306`, emit `capture: if (s.chrome) 0 else 2` (matching `release_capture` and the Lean `Holders` model). Note that `safe` line 419 (`out[2] == 1` requires `out[1] == 2`) remains satisfied because `s.chrome` implies `s.phase == 0`, so `rep` is `false` whenever `s.chrome` is `true`.

---

### Low Severity / Cleanup

#### R2-4. Stale-down `suppress_click` ordering, test coverage note, and stale doc lines
- **`input.odin:388-391`:** `c.suppress_click = false` executes before the stale check (`if p.over_strip && !fresh { return .Stale }`) at line 411 and even when `p.synthetic` is true. Move it after the stale check (or guard with `if p.button == .Left && !p.synthetic && !(p.over_strip && !fresh)`).
- **`regression_test.odin:109`:** `test_r2_lost_button_and_deactivate_clear_click_suppression` exercises lost-button (`any_button = false`) only; add the deactivation case (overview reorder → `deactivate` → fresh click exits overview) so the test matches its name.
- **Stale docs:**
  - `odin/strip_controller/implementation.md:24` still says `12 named Test-style runs` (should be `17`), and line 167's Round 1 loop lists only 12 names.
  - `odin/strip_controller/tests.md:131-136` still states that glide-clock/replay/Lean were untouched and that tests read `h.c.s` and `h.c.drag` directly, contradicting the Round 2 section at lines 203–208.

---

## Downstream `odin/strip_window` Compatibility Check

Inspected `odin/strip_window/{host.odin,routing.odin,compose.odin,types.odin,native.odin,host_test.odin,independent_test.odin,gpu_test.odin,example/app.odin,example/smoke.odin}` without modifying `odin/strip_window`:
- **Public API signatures:** All `strip_controller` call sites in `strip_window` (`init`, `release`, `measure`, `frame`, `add_pane`, `open_pane`, `close_pane`, `action`, `command`, `key`, `wheel`, `timer`, `pinch`, `pointer_down/move/up`, `deactivate`, `snapshot`, `pane_ids`, `column_title`, `replay_valid`, `result_events`) remain source-compatible.
- **Capture behavior:** `host_apply` (`odin/strip_window/host.odin:503-511`) tracks `h.win_capture` as a boolean flag, so balanced chrome `Acquire`/`Release` works cleanly once Finding R2-1 is fixed.
- **Stale behavior:** `route_down` (`odin/strip_window/routing.odin:94-98`) increments `h.cnt.stale` and skips child delivery on `Status.Stale`, which is why Finding R2-2 must be fixed so Left pane clicks during a glide are not dropped.
- **Build/test status:** Both `odin check odin/strip_window` and `odin test odin/strip_window` currently exit 1 due to `odin/strip_controller/controller.odin:720` and must be re-run after fixing R2-1 through R2-3.
