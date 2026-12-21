# Native Diagram Window Review (`odin/diagram_window`)

## Round 2 Verdict: **APPROVED (with non-blocking follow-ups)**

Independent foreground verification against the live workspace confirms that Round 2 resolves both Round 1 blocking reentrancy/liveness defects, isolates native input during `--smoke`, routes `replay/main.odin` through the real `host_key` / `input.Controller` / `edit.Session` / `compose_prepare` / `presenter.Presenter` / `host_draw_nested` paths, reweights `window.qnt` for thorough live-session coverage, closes all acceptance-matrix test gaps in `matrix_test.odin` and `reentrancy_test.odin`, preserves coordinator repairs (`1 ≤ s.nextInc`, Lean deprecation fixes, strict memory checks, and `smoke.odin`), and leaves `odin/window_commands` and all other sibling packages and `mise.toml` untouched.

All **12** independent non-GUI foreground checks **pass with exit status `0`** and zero memory leaks or bad frees:
- **Static check (`-vet`)** and **app executable build (`-vet`)**: clean (`0` errors, `0` warnings).
- **Native tests (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, `-vet -vet-packages:emaki_diagram_window`)**: **122/122** pass across default multi-threaded, single-threaded (`ODIN_TEST_THREADS=1`), and `-o:speed` runs (`0` leaks, `0` bad frees; includes real offscreen Metal readback at 1× and 2×).
- **Lean proof & axiom audit (`Window.lean`)**: **290** declarations, **173** theorems, standard axioms only (`propext`, `Classical.choice`, `Quot.sound`), zero `sorry`/admits, zero deprecation warnings.
- **Quint model & ITF replay (`window.qnt`, `replay/`)**: typechecks cleanly, **10/10** deterministic `_run` witnesses pass (including `busy_draw_wake_run`), **1,000-sample** `safe` invariant check passes (`max=61, min=61, average=61.00`), **10/10** strict replay adapter tests pass, and the **100 × 60** seed `12345` ITF replay passes (**6,100** states = `100` init + `6,000` transitions; **2,577** Live states; all 21 ops exercised with strong non-zero successes; `leaks=0 bad_frees=0`).
- **Cross-package `odin/window_commands` compatibility**: **46/46** strict tests pass against the updated `odin/diagram_window` `host_enter`/`host_leave` contract.

Four non-blocking follow-ups (1 Medium latent `host_leave` unwind ordering edge case during deferred draws, 3 Low polish/doc items) are documented below for the coordinator. No code, proof, model, test, sibling package, or `mise.toml` files were edited during this review; only `odin/diagram_window/review.md` and foreground verification logs/binaries under `.raven/` were written. No GUI window or `--smoke` process was launched (coordinator-owned).

---

## Round 2 Independent Verification Evidence

All commands ran in the foreground from `/Users/taco/gits/tacogips/emaki` through terminal exit, with complete stdout/stderr captured under `.raven/`:

| Check | Command | Exit | Result | Complete Log |
| --- | --- | --- | --- | --- |
| Library static check (`-vet`) | `mise exec -- odin check odin/diagram_window -no-entry-point -vet` | `0` | **PASS** — clean (`0` errors, `0` warnings) | `/Users/taco/gits/tacogips/emaki/.raven/diagram-window-r2-check.log` |
| App executable build (`-vet`) | `mise exec -- odin build odin/diagram_window/app -vet -out:.raven/diagram-window` | `0` | **PASS** — binary built cleanly; `nm` confirms test symbols stripped | `/Users/taco/gits/tacogips/emaki/.raven/diagram-window-r2-build.log` |
| Native tests (strict memory) | `mise exec -- odin test odin/diagram_window -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -vet-packages:emaki_diagram_window -out:.raven/diagram-window-tests` | `0` | **PASS** — `Finished 122 tests in 699.326ms. All tests were successful.` (`0` leaks, `0` bad frees; 1× & 2× Metal readback passed) | `/Users/taco/gits/tacogips/emaki/.raven/diagram-window-r2-tests-strict.log` |
| Native tests (`THREADS=1`, strict) | `mise exec -- odin test odin/diagram_window -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1 -vet -vet-packages:emaki_diagram_window -out:.raven/diagram-window-tests-1t` | `0` | **PASS** — `Finished 122 tests in 560.117ms. All tests were successful.` | `/Users/taco/gits/tacogips/emaki/.raven/diagram-window-r2-tests-1t.log` |
| Native tests (`-o:speed`, strict) | `mise exec -- odin test odin/diagram_window -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -vet-packages:emaki_diagram_window -o:speed -out:.raven/diagram-window-tests-speed` | `0` | **PASS** — `Finished 122 tests in 587.261ms. All tests were successful.` | `/Users/taco/gits/tacogips/emaki/.raven/diagram-window-r2-tests-speed.log` |
| Lean proof & axiom audit | `.raven/raven lean prove odin/diagram_window/Window.lean` | `0` | **PASS** — `axiom audit ok: odin/diagram_window/Window.lean (290 declarations, 173 theorems, only propext/Classical.choice/Quot.sound)` | `/Users/taco/gits/tacogips/emaki/.raven/diagram-window-r2-lean.log` |
| Quint typecheck | `.raven/raven quint check odin/diagram_window/window.qnt` | `0` | **PASS** — clean | `/Users/taco/gits/tacogips/emaki/.raven/diagram-window-r2-check-quint.log` |
| Quint deterministic witnesses | `mise exec -- quint test odin/diagram_window/window.qnt --main window --match '_run$'` | `0` | **PASS** — `10 passing (2803ms)` (all 9 Round 1 witnesses + `busy_draw_wake_run`) | `/Users/taco/gits/tacogips/emaki/.raven/diagram-window-r2-witness.log` |
| Quint 1,000-sample invariant run | `mise exec -- quint run odin/diagram_window/window.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345` | `0` | **PASS** — `Checked invariants: safe`, `max=61, min=61, average=61.00` | `/Users/taco/gits/tacogips/emaki/.raven/diagram-window-r2-quint-1000.log` |
| Replay adapter unit tests (strict) | `mise exec -- odin test odin/diagram_window/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/window-replay-native` | `0` | **PASS** — `Finished 10 tests in 14.42ms. All tests were successful.` (`0` leaks, `0` bad frees) | `/Users/taco/gits/tacogips/emaki/.raven/diagram-window-r2-replay-tests-strict.log` |
| Replay runner build (`-vet-packages:main`) | `mise exec -- odin build odin/diagram_window/replay -vet -vet-packages:main -out:.raven/diagram-window-replay` | `0` | **PASS** — clean (`0` errors, `0` warnings) | `/Users/taco/gits/tacogips/emaki/.raven/diagram-window-r2-runner-strict.log` |
| Quint 100×60 ITF replay (seed `12345`) | `RAVEN_RUNNER=odin/diagram_window/replay .raven/raven quint test odin/diagram_window/window.qnt safe 100 60 12345` | `0` | **PASS** — `ITF directory .raven/traces.0176888230 (seed 12345)`, `[ok] No violation found`, `Replayed 100 traces (window) leaks=0 bad_frees=0` (`6,100` states = `100` init + `6,000` transitions; `2,577` Live; `begin` 159/577, `busy` 93/243, `edit` 80/348, `overlay` 64/247, `prepare` 443/443, `encode` 47/472, `complete` 26/659, `tick` 27/480, `undo` 28/231, `redo` 7/205, `resize` 59/312, `save` 21/108, `save_busy` 25/105, `drain` 63/195, `teardown` 26/230) | `/Users/taco/gits/tacogips/emaki/.raven/diagram-window-r2-replay.log` |
| `odin/window_commands` compatibility | `mise exec -- odin test odin/window_commands -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/window-commands-compat-tests` | `0` | **PASS** — `Finished 46 tests in 227.685ms. All tests were successful.` (`0` leaks, `0` bad frees) | `/Users/taco/gits/tacogips/emaki/.raven/diagram-window-r2-wc-compat.log` |
| Native smoke & full suite | `.raven/diagram-window --smoke`, `mise run test` | `N/A` | **Pending coordinator** (no GUI launch or full-suite execution permitted in workflow step) | — |

---

## Resolution of Round 1 Findings

| Round 1 Finding | Status | Verification Notes |
| --- | --- | --- |
| **1. [High — Blocking]** Reentrant `host_draw` while `h.busy` lost damage / failed to wake Gekko; `update_title` ran while `h.busy` | **Resolved** (1 latent deferred-draw unwind edge case in Follow-Up #1) | Added `lc_busy_draw` (`lifecycle.odin:286-293`), `host_draw_nested` (`draw.odin:431-438`), `host_enter`/`host_leave` (`host.odin:562-609`), postponed `title_dirty` in `update_title` (`host.odin:292-297`), `Window.lean` `Step.beginBusy` / `busy_draw_retains` / `busy_wake`, `window.qnt` `busyAct` / `busy_draw_wake_run`, and `reentrancy_test.odin`. Verified end-to-end on `dispatch`, `host_save`, and `odin/window_commands/dispatch.odin` (which enters via `win.host_enter` and unwinds via `win.host_leave`). |
| **2. [High — Blocking]** Incomplete `h.busy` guards in `host_resize`, `host_focus`, `host_pointer`, `host_run_plan`, `host_set_tool`, `host_cycle_shape` | **Resolved** | `host_resize` coalesces into `pending_resize` and applies once on unwind; `host_focus(false)` records `focus_pending` and cancels on unwind; `host_key` remembers `Space_Up` in `space_up_pending`; `host_pointer`, `host_key`, `host_run_plan`, `host_set_tool`, and `host_cycle_shape` check `h.busy` before mutating any host flag (`capture`, `swallow`, `token`, `space`, `shape_idx`, tool); `host_set_tool` brackets mutation with `host_enter`/`host_leave`. Covered by `reentrancy_test.odin:217-325`. |
| **3. [Medium]** Smoke mode did not ignore non-synthetic native input; `.Skip` in `host_draw` called `defer_attempt` | **Resolved** (minor `.Skip` polish in Follow-Up #2) | `host_pointer`, `host_scroll`, and `host_key` return early on non-synthetic events when `h.mode == .Smoke && h.win != nil` (`host.odin:718-724, 772-774, 804-806`; tested in `reentrancy_test.odin:190-215`). `host_draw` checks `if h.failed { return false }` after `smoke_note_draw` and handles `.Skip` via `host_defer_frame` without calling `defer_attempt` (`draw.odin:469-481`; tested in `reentrancy_test.odin:148-161`). |
| **4. [Medium]** `replay/main.odin` bypassed `Controller`/`Presenter`; sparse random-walk coverage of `tick`/`redo`/`complete`/`undo` | **Resolved** | `replay/main.odin` now routes `edit` (H/V flip), `undo` (Cmd+Z), `redo` (Cmd+Shift+Z), and `overlay` (Cmd+A) through `win.host_key` → `input.Controller` → `edit.Session` → `host_after`, routes `prepare(true)` through `win.compose_prepare` (`frame_build` + live key check + `presenter_assemble`), and routes `busy` through `win.host_draw_nested`. `window.qnt:step` reweighting increased Live states (`2,065 → 2,577`) and successes (`tick` `1 → 27`, `redo` `1 → 7`, `undo` `6 → 28`, `complete` `5 → 26`, `busy` `93`). Verified by 10/10 replay unit tests and 100×60 seed `12345` replay (`0` divergences, `0` leaks). |
| **5. [Medium]** Acceptance-matrix test gaps (rotate/adjust handles, both connector tools, connector labels, Space-drag pan, wheel anchor, `host_draw` orchestration) | **Resolved** | Added 6 passing tests in `matrix_test.odin` covering rotate handle + undo, hexagon adjust handle + undo, straight & orthogonal connectors with overlay preview + undo, connector double-click label draft (`"é日"`) → overlay → commit, Space-drag pan + release, and Cmd/Ctrl+wheel cursor-anchor invariance, plus `draw_orchestration_defers_suspends_skips_and_syncs_metrics` in `reentrancy_test.odin:108-162`. |
| **6. [Low]** Proof, model, API, and doc polish | **Mostly resolved** (remaining Low items in Follow-Ups #3–#4) | Tightened drained/destroyed invariants across `Window.lean:101`, `window.qnt:466-468`, `lifecycle.odin:519-527`, and `boundary_test.odin:486-493`; fixed `not(st.saveOff) or st.editable` (`window.qnt:482`); coupled `lc_fail` into `lc_cancel_draw(..., retry = false)` (`lifecycle.odin:298-310`); synced metrics at `host_draw` entry (`draw.odin:460-462`); added UTF-8-safe truncation in `set_status` (`host.odin:202-211`) and CAS loop in `fresh_epoch` (`host.odin:163-173`). `lc_open` intentionally keeps no `.Destroyed` guard because `replay/main.odin:424` resets lifecycle after init viewport/selection setup (and `replay/main.odin:528` enforces reopen-after-teardown). |

---

## Actionable Follow-Ups (Non-Blocking)

### 1. [Medium] `host_leave` clears `h.draw_deferred` before nested `dispatch` calls and `host_tick` does not clear `h.redraw_pending` (`host.odin:575-609`, `draw.odin:258-275`)

- **Location**: `odin/diagram_window/host.odin:575-609`, `odin/diagram_window/draw.odin:258-275`, interacting with `vendor/gekko/window/session.odin:504-512`.
- **Issue**:
  ```odin
  host_leave :: proc(h: ^Host) {
      h.busy = false
      deferring := h.draw_deferred
      h.draw_deferred = false
      if h.has_pending_resize {
          m := h.pending_resize
          h.has_pending_resize = false
          host_resize_apply(h, m)
      }
      if deferring && h.lc.req && lc_busy_draw(&h.lc) {
          h.redraw_pending = true
          timer_ensure(h)
      }
      if h.focus_pending {
          h.focus_pending = false
          host_focus_lost(h) // calls dispatch() -> nested host_leave(h)
      }
      if h.space_up_pending {
          h.space_up_pending = false
          host_release_space(h) // calls dispatch() -> nested host_leave(h)
      }
      ...
      if h.redraw_pending && !deferring {
          h.redraw_pending = false
          if lc_tick(&h.lc) {
              host_request_display(h)
          }
      }
  }
  ```
  Because `h.draw_deferred` is cleared to `false` at line `581` **before** `host_focus_lost` / `host_release_space` invoke `dispatch` (which re-enters `host_enter` / `host_leave`), an inner `host_leave` sees `deferring == false` while still inside `host_draw` (`w.in_draw == true`). If `h.redraw_pending` is `true` — either set at line `588` after `has_pending_resize`, or left stale `true` from a prior deferred draw because `host_tick` never clears `h.redraw_pending` — the inner `host_leave` executes `lc_tick(&h.lc)` (clearing `h.lc.deferred = false`, setting `h.lc.req = true`) and calls `host_request_display(h)` before `host_draw` returns to Gekko. Gekko then folds `w.frame_deferral = .Requested` into `w.deferred_display = false; w.frame_deferral = .Waiting` (`session.odin:504-511`), leaving Gekko parked in `.Waiting` with `h.lc.deferred == false` and `timer_needed(h) == false` when `lc_occupied == 0`.
- **Why non-blocking**: On real macOS/Gekko draw paths, `host_draw` makes no AppKit UI calls while `h.busy` is held (`update_title` is deferred), so AppKit does not synchronously deliver `host_focus(false)` or `Space_Up` during a deferred `host_draw`. All Round 1 paths (`dispatch`, `host_save`, and `odin/window_commands/dispatch.odin`, where `draw_deferred == false`) wake cleanly.
- **Recommended fix**:
  1. Keep `h.draw_deferred` set across the entire `host_leave` body (`defer if deferring { h.draw_deferred = false }`) so inner `host_leave` calls still observe `deferring == true`.
  2. Do not set `h.redraw_pending = true` in the `deferring` branch (the service timer wakes it), re-fold `if deferring && h.lc.req && lc_busy_draw(&h.lc) { timer_ensure(h) }` after `focus_pending`/`space_up_pending`, and clear `h.redraw_pending = false` when `host_tick` runs `lc_tick`.
  3. Add a regression test in `reentrancy_test.odin` combining `h.draw_deferred = true`, `host_resize`, and `host_focus(false)` (or `Space_Up`) on unwind, asserting `h.lc.deferred && !h.lc.req` after `host_leave`.

### 2. [Low] `host_draw` post-`drain_slots` early exit and `.Skip` on a stopped window (`draw.odin:465-481`)

- **Location**: `odin/diagram_window/draw.odin:465-481`, `vendor/gekko/window/session.odin:280-286, 495-503`.
- **Issue**: If `drain_slots(h)` at line `465` fails the host on a GPU error, `host_draw` does not immediately `return false` (unlike after `smoke_note_draw` at line `471`), instead falling through to `lc_begin_draw` → `.Skip` → `host_defer_frame`. Also, in `case .Skip:`, if `h.win != nil && h.win.stopped` is already true from a clean close, `window.defer_frame(h.win)` returns `false`, causing Gekko (`session.odin:495-498`, which checks `if !ok` before `if w.stopped`) to classify the close as `.Draw_Rejected` rather than `.Abandoned`.
- **Recommended fix**: Add `if h.failed { return false }` after `drain_slots(h)`, and in `case .Skip:` return `true` without calling `host_defer_frame` when `h.win != nil && h.win.stopped`.

### 3. [Low] `Window.lean` `encode_exact` empty-scene coverage and `replay/main.odin` polish (`Window.lean:315-317`, `replay/main.odin:33-34, 188, 657-668`)

- **Location**: `odin/diagram_window/Window.lean:315-317`, `odin/diagram_window/replay/main.odin:33-34, 188, 657-668`.
- **Issue**:
  - `Window.lean:315-317` (`encode_exact`) still conditions on `(hc : s'.created ≠ s.created)`, covering nonnil submissions (`b = 1`) only; `Step.encode0`/`encode1` enforce the exact prepared stamp for empty scenes (`b = 0`) as well, so a companion theorem over `s.s0.st = 1 ∧ s'.s0.st = 2` (and `s1`) would document that guarantee explicitly.
  - `replay/main.odin:compare` verifies `op`, `ok`, all 30 model fields, and `lc_invariants`, while `compose_prepare` checks `fr.key == live` on every `prepare(true)`; asserting `win.host_single_authority(s.h)` directly in `compare` (and updating stale "element width / width stacks" comments at lines `33-34, 188` to "flip state") would tighten the replay adapter further.

### 4. [Low] Stale pre-verification status banners and `window_commands` integration note (`tests.md`, `implementation.md`)

- **Location**: `odin/diagram_window/tests.md:3-9, 157-196`, `odin/diagram_window/implementation.md:41-42, 68, 112-113, 119`.
- **Issue**:
  - `tests.md:3-9` and `implementation.md:112-113` still state that Round 2 changes were *"written but not compiled and not run"* (the test step lacked shell approval; all non-GUI gates have now been run and verified above).
  - `implementation.md:68` states *"No change outside `odin/diagram_window` is needed. The window never touches `diagram_command`."* It should explicitly note the integration contract with `odin/window_commands`: external main-thread callers sharing `^Host` must enter via `win.host_enter` and unwind via `win.host_leave` so busy draws, coalesced resizes, blurs, Space releases, and postponed titles are retained and flushed cleanly (already implemented in `odin/window_commands/dispatch.odin:275-287`).
  - Minor nits: `implementation.md:41-42` says nothing outside `host_enter`/`host_leave` writes `busy` (`draw.odin:454` sets `h.busy = true` directly after checking `if h.busy`); `implementation.md:119` still says *"current width"* instead of flip state; `tests.md:157-180` retains Round 1 pre-compile guesses.

---

## Summary of Audited Areas & Coordinator Handoff

- **Single document authority (Invariant 1)**: **Verified.** One fixed-address `Host` owns the builtin catalog, `edit.Session`, `input.Controller`, and `presenter.Presenter` with matching fresh nonzero `u64` CAS-allocated epochs; parse buffers are freed immediately; `diagram_command` is never imported or mutated.
- **Authorized mutation & reentrancy (Invariant 2 & callback safety)**: **Verified.** All native hooks guard `h.busy` before mutating host flags, coalesce nested resizes, defer blur/Space-up cancellation and AppKit `setTitle:` updates until `host_leave`, retain damage with guaranteed unwind + timer wakes via `lc_busy_draw`/`host_draw_nested`, and ignore non-synthetic native input during `--smoke`. Compatibility with `odin/window_commands` (`host_enter`/`host_leave`) verified by 46/46 passing strict tests.
- **Coherent publication, conservation & teardown (Invariants 3 & 4)**: **Verified.** Real offscreen Metal readback at 1× and 2× passes (`gpu_test.odin`); completion slots pre-create `NS.Block` before encode, use release/acquire atomics as the sole cross-thread touch, reconcile abandoned attempts, couple `lc_fail` into non-retry `lc_cancel_draw`, pin memory (`h.leaked = true`) on close-drain timeout, and pass 122/122 strict-memory tests in multi-threaded, single-threaded, and `-o:speed` modes.
- **Durable clean state & file safety (Invariant 5)**: **Verified.** Retained `dirfd`, `O_NOFOLLOW`, double identity/byte guard before atomic `renameat`, exclusive `0o600` temp sibling, `EINTR`/short-write retry, `F_FULLFSYNC`, hard-link/metadata refusal, post-rename verification + dir sync, sticky `save_disabled`, and clean-state canonical comparison across undo remain intact and passing.
- **Formal proofs, model & replay**: **Verified.** `Window.lean` (`173` theorems, `0` `sorry`/axioms, `1 ≤ s.nextInc` preserved, `beginBusy` & tightened drained/destroyed invariants proved), `window.qnt` (`10/10` witnesses, `1,000`-sample `safe`), and `replay/` (`10/10` strict adapter tests, `100 × 60` seed `12345` real-host replay through `host_key`/`Controller`/`Session`/`compose_prepare`/`Presenter`/`host_draw_nested`, `leaks=0 bad_frees=0`).
- **Coordinator-owned next steps**: Run `.raven/diagram-window --smoke` (with `MTL_DEBUG_LAYER=1` on a graphical Mac) and the full `mise run test` suite, and optionally apply Follow-Ups #1–#4 above.

---

## Rust mod.rs mapping (DiagramCanvasPart)

This section maps `crates/emaki-gpui/src/kit/diagram_canvas/mod.rs` call by call to the native host. It records evidence only and asserts no new reviewer verdict.

- `with_library_paths` loads libraries before building the session and spawns a poll task. `host_libs_start` in `watch.odin` loads before the document opens and `host_watch_tick` polls on the host timer (`watch_test.odin` `libraries_load_before_the_session_and_keep_the_timer_alive` and `failed_startup_publishes_nothing`).
- `apply_reload` replaces the catalog and reports a count. `host_reload_stage` stages and verifies a candidate and commits once, then sets the status to `libraries reloaded` (`compatible_reload_preserves_every_editing_fact_and_commits_once`).
- A failed reload keeps the old catalog in Rust and shows the joined errors in the toolbar. Odin rejects the candidate, keeps selection, history and gesture state unchanged, caches the rejection per generation and writes the diagnostic to stderr (`incompatible_reload_is_rejected_cached_and_retried_by_generation` and `failures_on_every_edge_unwind_and_retry_on_the_next_tick`).
- `set_editable(false)` clears the drag and the label edit. Read-only open keeps document, history and disk intact (`read_only_preserves_document_history_and_disk` and `read_only_windows_reload_without_a_violation`).
- `set_tool` resets the drag. `host_set_tool` does the same and reports the tool in the title. A removed insert tool resets to select (`removed_insert_tool_resets_to_select_and_the_shape_index_follows_the_id`).
- Mouse down, move, up, middle pan, wheel and pinch map to `host_pointer` and `host_scroll` (`move_undo_redo_through_the_hooks`, `scroll_pans_zooms_and_requests_display` and `scroll_zoom_preserves_off_center_anchor_after_pan`). Escape, delete, undo, redo, select all, space pan and label editing map to `host_key` and `translate.odin` (`label_draft_edits_commits_and_cancels` and `focus_loss_clears_capture_and_space`).
- Dispatch errors set `status_warning` in Rust. Odin sets the status text through `set_status` and `build_title` writes it after the tool name. A save failure keeps its own title slot across reloads (`a_failed_save_and_the_dirty_title_survive_a_reload`).

Documented platform replacements. The GPUI entity, focus handle, toolbar buttons and `DiagramCanvasEvent` emission are replaced by the Gekko host, keyboard and menu commands, the window title and the lifecycle clean flag.

Open gaps, so the parity row stays unchecked.
- `host_watch_tick` sets the status `libraries: <text>` when a reload attempt records a diagnostic, and a committed reload replaces it with `libraries reloaded`. `outcome_test.odin` asserts the title text for both states. The error is still also written to stderr.
- The keys for zoom out, zoom in and fit replace the Rust toolbar buttons. `outcome_test.odin` asserts zoom 12500 and 8000 about the viewport center for factors 1.25 and 0.8 and zoom 7040 for fit with the 24 point margin on a 400 by 300 viewport. The warning text shown on open and the LibrariesReloaded count event have no native equivalent test.

## Native action menu and reload notification evidence

This section records evidence only and asserts no new reviewer verdict.

- The Rust toolbar actions map to `host_action_menu` and `host_action_invoke` in `actions.odin`. The menu offers Select, every catalog shape by `shape:<id>`, Straight, Orthogonal, Flip H, Flip V, Undo, Redo, zoom out, zoom in and Fit. Selections reuse `host_set_tool` and `host_run_plan`, so the busy guard, read-only refusal and lifecycle gates are the ones the keys use (`actions_test.odin` `menu_routes_tools_shapes_and_connectors_by_stable_key`, `menu_connector_entries_create_both_routings` and `menu_flip_undo_redo_and_zoom_share_the_key_paths`).
- Read-only windows hide the editing entries and reject direct calls with `Read_Only` while Select and the camera entries stay (`read_only_menu_hides_editing_and_rejects_direct_calls`).
- A reload, a release and destruction retire the menu. An old identity returns `Stale` even when the same shape key returns, and a nested or failed host refuses the call (`menu_entries_go_stale_on_reload_removal_and_teardown`).
- `Reloaded_Hook` runs once per committed reload with the new catalog epoch and the total shape count including builtins. It never runs for the initial load, a skipped tick, an unchanged tick, a failed parse or after `host_watch_stop`, and a nested action inside it is refused as busy (`libraries_reloaded_reports_epoch_and_total_shape_count`). `default_reader_reload_notifies_with_the_added_shape_count` repeats it with private files and the default reader.
- Strict open reports the first library diagnostic through `diag_text` for a missing, a malformed and an incompatible file, tears down and opens cleanly after repair (`strict_open_reports_the_first_library_diagnostic_and_recovers_after_repair`). The stderr stream itself is not captured.

Open gaps. No native consumer registers the menu or the hook. A recoverable open with a warning needs a builtin baseline mode in `odin/diagram_watch`, which is outside the allowed packages. The Rust command and JSON success notifications still have no native consumer. A test run observed that restoring the exact committed bytes after a failed parse reports `Unchanged`. If that holds, the `libraries:` title text may stay after such a repair. The test repairs with an edited name and does not settle it, so the next step is a check in `odin/diagram_watch`, which is outside the allowed packages. The row stays unchecked.
