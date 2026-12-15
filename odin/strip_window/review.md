# Carousel Window Host Review — Round 1 (`odin/strip_window`)

## Verdict: **CHANGES REQUESTED**

`odin/strip_window` cannot be approved in its current state for two reasons:

1. **Zero Odin compilation, test, GPU readback, replay, or smoke execution has passed.** Every Odin build/test/dependency check is currently blocked at compile time by an external uncommitted compile error in `odin/strip_controller/controller.odin:720` (`pan_capture :: proc "contextless"` calling `gest.drag_phase(&c.drag)` without a `context`), and no prior step compiled or ran any Odin file in `odin/strip_window`. Only the Lean proof (`proofs/Window.lean`) and Quint model (`window.qnt`) executed and passed.
2. **Independent source audit identified multiple blocking correctness, lifecycle, parity, ownership, and test defects** in `odin/strip_window` itself (5 High, 4 Medium) that must be fixed before Round 2 verification.

No source, test, proof, model, `mise.toml`, or sibling package files were modified during this review; only `odin/strip_window/review.md` and foreground verification logs/traces under `.raven/strip-window-review-r1/` were written.

---

## Independent Verification Evidence

All non-GUI checks were run in the foreground from the repository root with complete stdout/stderr logs recorded under `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r1/`. GUI smoke (`MTL_DEBUG_LAYER=1 <bin> --smoke`) was **not** launched per review policy.

| Check | Command | Exit | Result | Complete Log |
| --- | --- | --- | --- | --- |
| Lean proof & axiom audit | `mise exec -- .raven/raven lean prove odin/strip_window/proofs/Window.lean` | `0` | **PASS** — `264 declarations, 155 theorems`, standard axioms only (`propext`, `Classical.choice`, `Quot.sound`), 0 `sorry` | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r1/lean-prove.log` |
| Quint typecheck | `mise exec -- .raven/raven quint check odin/strip_window/window.qnt` | `0` | **PASS** — clean | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r1/quint-check.log` |
| Quint named runs | `mise exec -- quint test odin/strip_window/window.qnt --match 'Test$' --backend typescript --seed=12345 --out-itf "$d/{test}.itf.json"` | `0` | **PASS** — 11/11 passing (`busyWakeTest`, `staleCompletionTest`, `closePendingTest`, `closeAfterEncodeTest`, `closeTimeoutTest`, `suspendResumeTest`, `busyDrawWakeTest`, `earlyCompletionTest`, `abandonTest`, `reopenTest`, `completionErrorTest`), 11 `.itf.json` traces generated | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r1/quint-test.log` |
| Quint randomized invariant | `mise exec -- quint run odin/strip_window/window.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | `0` | **PASS** — `[ok] No violation found`, 1,000 samples × 60 steps (`max=61, min=61`) | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r1/quint-run.log` |
| Package deps (`app`) | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_window/app --require odin/strip_controller --require vendor/gekko/metal` | `1` | **BLOCKED** — upstream compile error in `odin/strip_controller/controller.odin:703/720` | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r1/deps-app.log` |
| Package deps (`strip_window`) | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_window --require odin/strip_controller --forbid odin/drawing --forbid odin/drawing_view --forbid odin/editor --forbid vendor/raven` | `1` | **BLOCKED** — same upstream `strip_controller` compile error (static import grep confirms no `drawing`, `drawing_view`, `editor`, or `raven` imports in `odin/strip_window/*.odin`) | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r1/deps-host.log` |
| Package deps (`strip_controller`) | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_controller --forbid vendor/gekko` | `1` | **BLOCKED** — same upstream `strip_controller` compile error (static grep confirms zero `gekko` references in `odin/strip_controller/*.odin`) | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r1/deps-ctl.log` |
| Odin check (`strip_window`) | `mise exec -- odin check odin/strip_window -no-entry-point -vet -vet-packages:emaki_strip_window` | `1` | **BLOCKED** — upstream `strip_controller` compile error | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r1/check-host.log` |
| Odin check (`example`) | `mise exec -- odin check odin/strip_window/example -no-entry-point -vet -vet-packages:emaki_strip_window_example` | `1` | **BLOCKED** — upstream `strip_controller` compile error | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r1/check-example.log` |
| Odin build (`app`, scoped & unscoped `-vet`) | `mise exec -- odin build odin/strip_window/app -vet ... -o:speed` | `1` | **BLOCKED** — upstream `strip_controller` compile error | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r1/build-app.log`, `build-app-unscoped-vet.log` |
| Odin tests (`-o:none`, `-o:speed`) | `mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window -o:{none,speed} -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | `1` | **BLOCKED** — upstream `strip_controller` compile error (`host_test.odin`, `accounting_test.odin`, `independent_test.odin`, `gpu_test.odin` never compiled or executed) | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r1/test-none.log`, `test-speed.log` |
| Replay tests & build | `mise exec -- odin {test,build} odin/strip_window/replay -vet -vet-packages:main ...` | `1` | **BLOCKED** — upstream `strip_controller` compile error (0/11 ITF traces replayed; `raven quint test` not run) | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r1/replay-test.log`, `replay-build.log` |
| Native GUI `--smoke` & `mise run test` | `MTL_DEBUG_LAYER=1 <bin> --smoke`, `mise run test` | N/A | **NOT RUN** — owned by coordinator (no GUI launch in review) and blocked on build | — |

### Separation of Verified vs. Unverified Claims

- **Verified by formal proof (`proofs/Window.lean`)**: Abstract two-slot lifecycle invariant (`Inv`), obligation conservation (`conserve`), bounded/monotone ack (`ack_le_demand`, `ack_mono`), exact prepared-stamp encoding (`encode_exact`), busy-draw retention and wake (`busy_draw_retains`, `busy_wake`), closed admission freeze (`closed_admits_nothing`), quiescence required for teardown (`destroy_needs_quiet`), and single-occupied-slot close progress (`close_busy_progress`). Unbounded `Nat` arithmetic; does **not** cover `u64` overflow atomicity, Odin correspondence, routing/focus/input, text cache, Metal encoding, or AppKit behavior.
- **Verified by model checking (`window.qnt`)**: 11 deterministic lifecycle witnesses and 1,000 randomized 60-step traces checking `safe` over the lifecycle subset only. Does **not** verify Odin correspondence until `replay/` compiles and runs against the traces.
- **Unverified (blocked on upstream `odin/strip_controller` compile error and coordinator GUI smoke)**: All Odin compilation/`-vet` checks, all headless host/differential/text-cache tests, offscreen Metal GPU readback (`gpu_test.odin`), Quint-to-Odin replay (`replay/`), `deps.py` transitive import verification, and native `--smoke`.

---

## Blocking Findings

### 1. [High] `host_leave` dispatches replay and queued work before pending teardown/invalidation (`host.odin:395-420`)
- **Source**: `odin/strip_window/host.odin:395-420` (`host_leave`).
- **Issue**: On unwind, `host_leave` executes `host_replay_run`, `pend_up`, `pend_resize`, `pend_blur`, and all `pend_actions` *before* checking `h.pend_close`.
  - Violates `design.md:41` ("Process pending teardown before admitting fresh work"): if a nested `host_close` latched `h.pend_close = true` during dispatch, `host_leave` still delivers synthetic clicks, pending pointer ups, resizes, blur, and observer-queued commands before closing.
  - Also runs `host_replay_run` *before* `pend_resize` and `pend_blur`: if a blur or resize arrived while `busy == true` during the physical pointer-up that produced a `Replay_Pair`, the stale synthetic click is delivered to the child before blur/resize can invalidate it.
- **Fix**: Check and apply `h.pend_close` first (returning immediately after clearing pending work); then apply `pend_blur` and `pend_resize` (both of which invalidate replays/hits) before `pend_up`, `host_replay_run`, and `pend_actions`.

### 2. [High] `host_destroy` ignores `h.busy`, ignores `lc_drain`/`lc_teardown` refusal, and fails to blur the focused child (`host.odin:895-922`)
- **Source**: `odin/strip_window/host.odin:895-922` (`host_destroy`), `host.odin:872-891` (`host_close`).
- **Issue**:
  - If `host_destroy` is called while `h.busy == true`, `host_close(h)` only sets `h.pend_close = true` and returns without transitioning `h.lc.phase` out of `.Live`. `host_destroy` then discards the return values of `lc_drain(&h.lc)` and `lc_teardown(&h.lc)` (lines 903, 907) and tears down slots, panes, text cache, and controller while `h.busy == true` and `h.lc.phase == .Live` — causing use-after-free when the active dispatch resumes.
  - When destroying panes on teardown (lines 912-917), `host_destroy` never calls `focus(id, user, false)` on the focused child before calling `destroy(id, user)`, violating `design.md:35` ("After cancellation, blur and detachment, release child state").
- **Fix**: Reject `host_destroy` with `return false` when `h.busy` is true; check `if !lc_drain(&h.lc) || !lc_teardown(&h.lc) { return false }`; blur `h.fchild` (if `h.fchild_has` and `focused`) before destroying pane records.

### 3. [High] `host_compose` / `host_apply` animation, glide-settlement, and failure handling defects (`compose.odin:115-136, 161-166, 252-253, 327, 362`, `host.odin:519-522`)
- **Source**: `odin/strip_window/compose.odin:115-136, 161-166, 252-253, 327, 362`, `odin/strip_window/host.odin:519-522`.
- **Issues**:
  1. `host_compose` calls `host_apply(h, &res)` immediately after `ctl.frame(&h.ctl, now)`. Inside `host_apply`, `len(evs) > 0 || res.redraw_now || res.redraw_next_frame` triggers `host_damage(h)` → `lc_changed(&h.lc, true, false)` → `host_request_display(h)` *while inside `native_draw`*.
     - When a glide settles during `ctl.frame` (emitting `evs`, with `redraw_next_frame == false`), the current frame already renders the settled state, yet `host_apply` bumps `lc.gen`/`lc.demand` and schedules an unnecessary extra redraw.
     - When `host_compose` subsequently returns `.Busy` or `.Child`, `lc.gen`/`lc.demand` was already mutated and a display request already fired for the failed attempt.
     - When `res.redraw_next_frame == true`, requesting display directly inside `native_draw` sets Gekko's `deferred_display` flag and immediately re-triggers `setNeedsDisplay` on `dispatch_end` (unpaced spin rather than display-cadence pacing).
  2. `compose.odin:327` (`_ = canvas_fill(&bg, eff, BG_COLOR)`) and `compose.odin:362` (`compose_border(&cv, ...)`) do not check `bg.failed` / `cv.failed`, silently dropping background or border OOM failures.
  3. Permanent compose failure (`compose.odin:118-135`) and `host_encode_failed` (`compose.odin:161-166`) set `h.failed = true` and request close without calling `host_cancel_wake(h)`, unlike `host_fail` (`host.odin:464-469`), leaving an armed wheel timer alive after host failure.
- **Fix**: Separate frame-result event/focus/schedule consumption from damage/display requests: do not call `host_damage` for events already reflected in the frame currently being composed; only schedule the next animation frame after compose/encode succeeds (and pace via display cadence / service timer rather than calling `request_display` mid-draw); check `bg.failed` and `cv.failed` after `compose_border`; call `host_cancel_wake(h)` (or unify through `host_fail`) on permanent draw/encode failures.

### 4. [High] Focus/blur redraw, offscreen suppression, and `--smoke` native blur bugs (`host.odin:595-620, 800-824`, `native.odin:473-477`)
- **Source**: `odin/strip_window/host.odin:595-620, 800-824`, `odin/strip_window/native.odin:473-477`.
- **Issues**:
  1. `host_focus(h, true, now)` (`host.odin:813-817`) never calls `host_damage(h)`, and `host_focus(h, false, now)` (`host.odin:818-824`) only damages if `carousel.deactivate` happened to emit an event. Yet focused border color (`compose.odin:436`) and editor caret rendering (`example/editor_pane.odin:148`) both depend on window/child focus — so focus/blur leaves stale borders and carets painted on screen.
  2. `host_focus(h, false, now)` calls `carousel.deactivate` even if `h.active` was already `false` (violating `design.md:58`: "On effective focus loss call `deactivate` once") and clears `h.replay_has` without incrementing `h.cnt.replays_dropped` when a replay was pending.
  3. `host_reconcile_focus` (`host.odin:595-620`) does not check whether the focused pane is mounted (`has_tier && tier != .Offscreen`), and `host_compose` does not reconcile focus after delivering tier changes — violating `design.md:54` ("Retain logical focus while a child is unmounted, suppress its input and restore effective focus on return").
  4. `native_focus` (`native.odin:473-477`) does **not** ignore native focus/blur when `app.cfg.smoke` is true, directly contradicting `implementation.md:65-67`. Because `run` sets `activate = !cfg.smoke` (`native.odin:796`), any OS activation change can blur the smoke window mid-script and break `host_key` (`if !h.active { return false }`).
- **Fix**: Call `host_damage(h)` whenever effective focus changes (avoiding redundant work when `active == h.active`); count dropped replays on blur; gate effective child focus on mounted tier (`tier != .Offscreen`) and reconcile after tier updates in `host_compose`; guard `native_focus` with `if app.cfg.smoke { return }` (since smoke drives focus explicitly via `host_focus`).

### 5. [High] `register_extra_input` mutates Gekko's shared default view class instead of using `window.Config.installer` (`native.odin:645-673, 792-798`)
- **Source**: `odin/strip_window/native.odin:645-673, 792-798`; compare `vendor/gekko/window/types.odin:30-41` and `vendor/gekko/window/classes.odin:133-184`.
- **Issue**: `native.odin` leaves `wcfg.installer = nil` and instead calls `ObjC.class_addMethod` on the already-registered shared default `GekkoWindowView` class at `native_init` time. Any other Gekko window using `Key_Mode.Normal` with `installer = nil` in the same process gets its `rightMouse*`, `otherMouse*`, and `magnifyWithEvent:` methods hijacked and swallowed (because `app_for_view` returns `nil` and the IMP returns without forwarding to `super`). Additionally, `register_extra_input` silently does nothing if `g_apps` (capacity 8) is full, and discards `class_addMethod` return values.
- **Fix**: Pass a dedicated `Class_Installer` via `wcfg.installer` in `window.Config` so Gekko allocates an isolated cached subclass for `strip_window`, check `class_addMethod` return values inside the installer, and fail `native_init` cleanly if `g_apps` registration fails.

### 6. [Medium] Pointer routing & synthetic replay parity bugs (`routing.odin:84-99, 251`)
- **Source**: `odin/strip_window/routing.odin:84-99, 251`.
- **Issues**:
  1. `host_replay_run` (`routing.odin:251`) sets `up.mods = mods` (from `pair.down.mods`) instead of `mods_of_pan(pair.up.mods)`, dropping modifier changes between down and up (e.g., Option released during an Option+Left click).
  2. `route_down` (`routing.odin:87`) computes `over := h.hits_ok && !p.occluded && rect_contains_point(...)`. When geometry is stale (`!h.hits_ok`), `ctl.pointer_down` receives `over_strip = false` instead of `true`, so `strip_controller` treats the stale in-strip click as an outside click instead of returning `.Stale` (`odin/strip_controller/input.odin:404`).
  3. `route_down` (`routing.odin:84-86`) cancels `h.child_cap` on *any* button down, even a different button while a Left child drag is legitimately in progress.
- **Fix**: Use `mods_of_pan(pair.up.mods)` for `up.mods`; pass `over_strip = !p.occluded && rect_contains_point(host_effective_clip(h), p.pos)` to `ctl.pointer_down` (keeping `has_hit` gated on `h.hits_ok` for child dispatch); only treat a same-button down (or a down that takes window capture) as cancelling an active child capture.

### 7. [Medium] Non-atomic overflow failure & missing counter overflow checks in `lifecycle.odin` (`lifecycle.odin:165-198, 294, 356`)
- **Source**: `odin/strip_window/lifecycle.odin:165-198, 294, 356`.
- **Issue**:
  - `lc_changed` (`lifecycle.odin:165-182`) increments `lc.gen` before checking `lc.dsc == max(u64)`, and increments both `lc.gen` and `lc.dsc` before `lc_bump_demand` checks `lc.demand == max(u64)`. Likewise `lc_resize` (`lifecycle.odin:191-198`) increments `lc.dsc` before checking `lc.demand == max(u64)`. On overflow, counters are partially mutated before failing, violating `lifecycle.odin:21` ("Either performs one atomic transition or refuses and changes nothing").
  - `lc_encoded` (`lifecycle.odin:294`: `lc.created += 1`) and `lc_tick` (`lifecycle.odin:356`: `lc.wakes += 1`) do not check for `max(u64)` exhaustion before incrementing (`design.md:22`).
- **Fix**: Validate all relevant counter bounds (`gen`, `dsc`, `demand`, `created`, `wakes`) up front before mutating any field.

### 8. [Medium] Quint model, replay, and mutation-check gaps vs. `design.md` (`window.qnt`, `replay/main.odin`, `replay/replay_test.odin`, `proofs/Window.lean`)
- **Source**: `odin/strip_window/window.qnt`, `odin/strip_window/replay/main.odin`, `odin/strip_window/replay/replay_test.odin`, `odin/strip_window/proofs/Window.lean`; compare `design.md:90-94, 122`.
- **Issues**:
  1. `window.qnt` and `replay/main.odin` omit `wheelDeadlineTest`, `replayInvalidationTest`, and all controller wheel-deadline, capture, and replay-delivery state required by `design.md:92-94, 122`, and 10 of 15 actions in `replay/main.odin:421-455` bypass `Host` to call `win.lc_*` directly. (Either implement these in `window.qnt`/`replay/` or explicitly reconcile `design.md` with coordinator approval; currently `design.md:122` fails because those ITF files do not exist.)
  2. `replay/replay_test.odin:158-204` only calls `compare` in-memory on 2 expected fields (`demand`, `released`) and 2 implementation fields (`created`, `slots[1]`). It does not exercise `q.replay_trace` / `State_Mismatch` at the intended row and field across init and later rows (including slot identity, `hasPrep` optional presence, and counters) or malformed ITF decoding (`design.md:94`).
  3. `proofs/Window.lean:365-372` proves `close_busy_progress` only when slot 0 is occupied and slot 1 is free (`h1 : s.s1.st = 0`), omitting the two-occupied-slots drain theorem requested in `design.md:90` (easy corollary of `complete_slot0` + `complete_slot1` + `drain_then_destroy`).
- **Fix**: Add the two-slot drain theorem to `Window.lean`; add full ITF-level mutation tests in `replay/replay_test.odin` verifying `State_Mismatch` row/field reporting for init and later rows (slot identity, `hasPrep`, counters, malformed rows); align `window.qnt`/`replay/` and `design.md` on `wheelDeadline`/`replayInvalidation` and route `replay/` steps through `Host` procedures (`host_begin_attempt`, `host_encoded`, `host_reconcile`, `host_complete`, `host_tick`, `host_destroy`) where feasible.

### 9. [Medium] Test suite bug (`nil` `^testing.T`), potential `-vet` shadowing, and acceptance-matrix gaps (`host_test.odin`, `gpu_test.odin`, `independent_test.odin`, `example/smoke.odin`)
- **Source**: `odin/strip_window/host_test.odin:480`, `host.odin:641`, `routing.odin:185`, `gpu_test.odin:156-255`, `example/smoke.odin:160-168`.
- **Issues**:
  1. **`host_test.odin:480`**: `testing.expect_value(nil, st, Host_Status.Busy)` passes `nil` for `t: ^testing.T`. `core:testing.expect_value` dereferences `t.error_count` on failure, so a regression here crashes with a nil dereference instead of reporting a test failure. Record `st` on `Probe` and assert with `t` in the test body.
  2. **Potential `-vet-shadowing` failure**: `host.odin:641` and `routing.odin:185` declare `cap := h.child_cap`, shadowing the Odin builtin `cap`. Rename to `saved` or `cc`.
  3. **Critical untested ownership path**: No test exercises closing a pane *while an in-flight slot holds a `Custom_Op` referencing it* (`dying == true`, `refs > 0`, deferred `destroy` on `slot_retire`, `host.odin:575-583`, `compose.odin:175-180`), nor `Custom_Op` retirement on compose failure or abandoned encode.
  4. **GPU readback gaps (`gpu_test.odin`)**: Only checks uniform 1×/2× scales with identical `"編集"` titles and `bright > 8` pixel count. Missing `design.md:83` checks: asymmetric rounded dimensions, Japanese glyph ink vs. shaped reference mask, distinct titles, focus change pixels, overview pixels, stack divider pixels, `Editor_Pane` and `Canvas_Pane` content pixels, and untouched guard pixels across fractional clips and nonzero origin.
  5. **Host / example acceptance gaps (`design.md:79-85`)**: No external-consumer test package (`package ..._test` or consumer importing `strip_window`); no unit tests for `example/editor_pane.odin`, `example/canvas_pane.odin`, or `example/app.odin` (`parse_cli`); no tests for divider drag, overview header drag reorder + click suppression, pinch, Option-Left / Middle / disabled triggers, glide + wheel takeover, blur during pending wheel, GPU error completion (`host_complete(..., ok=false)`), text cache `.Busy` deferral via `host_begin_attempt`, or observer `host_enqueue_action`.
  6. **`example/smoke.odin:162`**: Sends `window.send_synthetic_scroll(app.win, 0, 120)` while already focused on column 0 (`camera_x == 0`), where `+120` clamps at 0 instead of testing actual horizontal wheel movement; use a negative horizontal delta (or focus a non-zero column first).

---

## Non-Blocking Observations (Low)

1. **`host_init` masks `carousel.init` error status (`host.odin:268-270`)**: Maps any `carousel.init` failure to `.Invalid` instead of `ctl_status(st)`, reporting `.Invalid` instead of `.Out_Of_Memory` when the allocator fails inside controller initialization.
2. **Package visibility hygiene (`odin-package-design`)**: Internal helpers (`find_rec_any`, `rec_remove_at`, `rec_destroy_at`, `host_enter`, `host_leave`, `host_metrics_apply`, `host_apply`, `host_schedule`, `host_detach`, `slot_retire`, `slot_ptr`, `native_*`, `imp_*`, `g_host_epoch`, etc.) are exported without `@(private)`. `example/smoke.odin` reaches into `sw.find_rec`, `sw.now_ms`, and `sw.lc_occupied` instead of small public query helpers.
3. **Per-pane Metal shader compilation (`example/canvas_pane.odin:33, 70`)**: Each `Canvas_Pane` initializes its own `paths.Painter` (4× Metal library/pipeline compilations for the 8-column example). Sharing one `paths.Painter` on `Example` (like `app.tp`) avoids redundant pipeline compilation.
4. **Minor dead code**: `entry_editor` and `entry_canvas` in `example/app.odin:110-116` and `anchor_set` in `example/editor_pane.odin:31` are unused.

---

## Exact Commands to Re-Run After Fixes (and Upstream `strip_controller` Fix)

Once `odin/strip_controller/controller.odin:720` compiles and the findings above are fixed, run from the repository root and record each terminal exit status and full log path under `.raven/`:

```sh
d=$(mktemp -d "$PWD/.raven/strip-window-r2.XXXXXXXX")
deps=.agents/skills/odin-package-design/scripts/deps.py
mise exec -- python "$deps" odin/strip_window/app --require odin/strip_controller --require vendor/gekko/metal
mise exec -- python "$deps" odin/strip_window --require odin/strip_controller --forbid odin/drawing --forbid odin/drawing_view --forbid odin/editor --forbid vendor/raven
mise exec -- python "$deps" odin/strip_controller --forbid vendor/gekko
mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/tests-none"
mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/tests-speed"
mise exec -- .raven/raven lean prove odin/strip_window/proofs/Window.lean
mise exec -- .raven/raven quint check odin/strip_window/window.qnt
mise exec -- quint test odin/strip_window/window.qnt --match 'Test$' --backend typescript --seed=12345 --out-itf "$d/{test}.itf.json"
mise exec -- quint run odin/strip_window/window.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript
mise exec -- odin test odin/strip_window/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/replay-tests"
mise exec -- odin build odin/strip_window/replay -vet -vet-packages:main -out:"$d/replay"
for f in "$d"/*Test.itf.json; do test -s "$f" && "$d/replay" "$f"; done
RAVEN_RUNNER=odin/strip_window/replay mise exec -- .raven/raven quint test odin/strip_window/window.qnt safe 100 60 12345
mise exec -- odin build odin/strip_window/app -vet -vet-packages:main,emaki_strip_window,emaki_strip_window_example -o:speed -out:"$d/strip-window"
# Coordinator on graphical Mac:
MTL_DEBUG_LAYER=1 "$d/strip-window" --smoke
mise run test
```
