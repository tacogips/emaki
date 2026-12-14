# Native Drawing Window Review (`odin/drawing_window`)

## Verdict: **CHANGES REQUESTED**

Independent foreground verification against the live workspace confirms that the package compiles cleanly with `-vet`, proves cleanly in Lean (`Window.lean`), passes Quint typechecking, 1,000-sample invariant checking, 12/12 deterministic witnesses, 13/13 replay adapter tests, 12/12 witness ITF replays, 100×60 randomized ITF replay (with tamper negative controls verified), and passes 56/56 native headless tests across `-debug`, `ODIN_TEST_THREADS=1`, and `-o:speed` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (`0` leaks, `0` bad frees) after concurrent fixes to `checked.odin` (`mul_within`) and `diff_test.odin` (`test_diff_lifecycle_random_walk`) landed during verification.

However, **4 High (Blocking)** defects, **3 Medium** defects, and **2 Low** polish/correspondence findings prevent approval:

1. **[High — Blocking]** The frozen **offscreen Metal readback** Acceptance Matrix gate (`design.md:115`) is completely unimplemented (`gpu_test.odin` absent), leaving `host_init_render`, `host_destroy_render`, `compose_prepare`, `compose_encode`, `toolbar_build`, `toolbar_validate`, `toolbar_emit`, and `host_draw` with zero test coverage.
2. **[High — Blocking]** **`Cmd-S` (`host_save`) writes and replaces clean files on disk** because `host_save` (`host.odin:968`) never checks `h.lc.clean`, violating `design.md:46` (*"Save, Cmd-S | Same explicit guarded transaction. Disabled for clean, demo, read-only, busy, captured or uncertain state."*).
3. **[High — Blocking]** **Native close/quit guard defects (`closeguard.odin`, `host.odin`)**: `imp_should_terminate` returns `NS_TERMINATE_NOW` when `h.failed || h.lc.phase != .Live || h.close_approved` (causing AppKit to `exit(0)` directly, bypassing GPU drain, `host_close`, `host_destroy`, and exit status `1` on failure); `g_prev_win`/`g_prev_app` are never cleared on uninstall/release (dangling pointers after Gekko releases its delegate); and `host_run_decision` never drains queued resize/blur/`Space_Up`/close-intent/redraw state coalesced while `NSAlert->runModal()` held `h.in_decision`.
4. **[High — Blocking]** **Deferred-draw reentrancy stall and clean-stop failure classification (`host.odin`, `draw.odin`)**: `host_leave` clears `h.draw_deferred` before invoking nested `host_focus_lost`/`host_close_intent` and `host_tick` never clears `h.redraw_pending` (allowing an inner `host_leave` to consume `lc_tick` while `w.in_draw == true`, stranding Gekko in `.Waiting`); `host_draw` does not exit on `h.failed` after `drain_slots`, and `case .Skip:` calls `host_defer_frame` on a cleanly stopped window (`w.stopped == true`), causing Gekko to classify a clean close as `.Draw_Rejected` failure (exit `1`).

No code, proof, model, test, sibling package, or `mise.toml` files were edited during this review; only `odin/drawing_window/review.md` and foreground verification artifacts/logs under `.raven/drawing-window-review/` were written. No GUI window or `--smoke` process was launched (coordinator-owned).

---

## Independent Verification Evidence

All commands ran in the foreground from `/Users/taco/gits/tacogips/emaki` through terminal exit, with complete stdout/stderr captured under `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review/`:

| Check | Command | Exit | Result | Complete Log |
| --- | --- | --- | --- | --- |
| Library static check (`-vet`) | `odin check odin/drawing_window -no-entry-point -vet` | `0` | **PASS** — clean (`0` errors, `0` warnings) | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review/check-lib.log` |
| App executable build (`-vet`) | `odin build odin/drawing_window/app -vet -out:.raven/drawing-window-review/drawing-window` | `0` | **PASS** — binary built cleanly; `nm` confirms test symbols stripped | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review/build-app.log` |
| CLI negative controls (no GUI) | `.raven/drawing-window-review/drawing-window --unknown`; `--smoke --read-only`; `--file ...absent.json` | `2`, `2`, `1` | **PASS** — exit `2` with usage on stderr before IO for bad flags; exit `1` for missing file | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review/cli-errors.log` |
| Native tests (`-debug`, strict memory) | `odin test odin/drawing_window -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-window-review/drawing-window-debug` | `0` | **PASS** (after live fix to `checked.odin` & `diff_test.odin`; see note below) — `Finished 56 tests in 38.66ms. All tests were successful.` (`0` leaks, `0` bad frees) | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review/test-debug.log` |
| Native tests (`THREADS=1`, strict) | `odin test odin/drawing_window -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1 -out:.raven/drawing-window-review/drawing-window-1t` | `0` | **PASS** — `Finished 56 tests in 48.327ms. All tests were successful.` (`0` leaks, `0` bad frees) | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review/test-1t.log` |
| Native tests (`-o:speed`, strict) | `odin test odin/drawing_window -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-window-review/drawing-window-speed` | `0` | **PASS** — `Finished 56 tests in 35.623ms. All tests were successful.` (`0` leaks, `0` bad frees) | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review/test-speed.log` |
| Lean proof & axiom audit | `.raven/raven lean prove odin/drawing_window/Window.lean` | `0` | **PASS** — `axiom audit ok: odin/drawing_window/Window.lean (330 declarations, 205 theorems, only propext/Classical.choice/Quot.sound)` | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review/lean-prove.log` |
| Quint typecheck | `.raven/raven quint check odin/drawing_window/window.qnt` | `0` | **PASS** — clean | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review/quint-check.log` |
| Quint 1,000-sample `safe` check | `quint run odin/drawing_window/window.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345` | `0` | **PASS** — `Checked invariants: safe`, `max=61, min=61, average=61.00` | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review/quint-run.log` |
| Quint 12 deterministic witnesses | `quint test odin/drawing_window/window.qnt --match '_run$' --backend typescript --seed=12345 --out-itf '.raven/drawing-window-review/traces/{test}.itf.json'` | `0` | **PASS** — `12 passing (97ms)` | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review/quint-witness.log` |
| Replay runner build (`-vet-packages:main`) | `odin build odin/drawing_window/replay -vet -vet-packages:main -out:.raven/drawing-window-review/drawing-window-replay` | `0` | **PASS** — clean | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review/build-replay.log` |
| Replay adapter unit tests (`-vet-packages:main`) | `odin test odin/drawing_window/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-window-review/drawing-window-replay-test` | `0` | **PASS** — `Finished 13 tests in 1.831ms. All tests were successful.` (`0` leaks, `0` bad frees). Note: omitting `-vet-packages:main` fails vetting `vendor/raven/quint-odin` (exit `1`, see `test-replay.log`) | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review/test-replay-main.log` |
| Replay of 12 witness ITF traces | `.raven/drawing-window-review/drawing-window-replay .raven/drawing-window-review/traces/*_run.itf.json` | `0` | **PASS** — `Replayed 12 traces (window) leaks=0 bad_frees=0` | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review/replay-witnesses.log` |
| Replay tamper negative controls | `.raven/drawing-window-review/drawing-window-replay tamper_ack.itf.json`; `tamper_inc.itf.json` | `1`, `1` | **PASS** — detected `st.ack: expected 99 actual 2` (step 6 `complete`) and `st.slots[0].inc: expected 99 actual 1` (step 2 `begin`) | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review/replay-tamper.log` |
| Quint 100×60 ITF replay (seed `12345`) | `RAVEN_RUNNER=odin/drawing_window/replay .raven/raven quint test odin/drawing_window/window.qnt safe 100 60 12345` | `0` | **PASS** — `ITF directory .raven/traces.3478049237 (seed 12345)`, `Replayed 100 traces (window) leaks=0 bad_frees=0` (`6,100` states: `1,584` Live, `3,288` Stopping, `1,188` Drained, `40` Destroyed; all 22 ops exercised with nonzero `ok` counts) | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review/replay-random.log` |
| Native smoke & full suite | `.raven/drawing-window --smoke`, `--smoke --file .raven/drawing-window-smoke/fixture.json`, `mise run test` | `N/A` | **Pending coordinator** (no GUI launch or full-suite run permitted in workflow step) | — |

**Workspace note on initial vs. live test runs**: The first `odin test` pass initially failed 3 tests in `diff_test.odin` (`mul_within(1,0,0)` / `bgra_bytes(1,0,0)` caused by a spurious `a > limit` guard in `checked.odin:39`, and `test_diff_lifecycle_random_walk` seed `7` step `432` calling `lc_changed` with a bumped generation after `lc_request_close`). Both `checked.odin` (`04:14:25`) and `diff_test.odin` (`04:14:49`) were patched in the workspace during verification; all `check`, `build`, `test` (`-debug`, `THREADS=1`, `-o:speed`), and witness replay commands were re-run against the updated live files and passed cleanly. No leftover `.raven/drawing-window-test-*` sandboxes remained after tests.

---

## Actionable Findings

### 1. [High — Blocking] Missing offscreen Metal readback test suite (`gpu_test.odin`)

- **Location**: `odin/drawing_window/design.md:115`, `odin/drawing_window/implementation.md:119`, `odin/drawing_window/tests.md:59`, `odin/drawing_window/draw.odin:45-163`, `odin/drawing_window/toolbar.odin:163-253`.
- **Issue**: The frozen Acceptance Matrix (`design.md:115`) requires offscreen Metal readback tests at 1× and 2× verifying actual toolbar glyphs, active state, and clipped canvas across base, preview, final, undo, redo, and reopened pixels (using the `tests/drawing_roundtrip/main.odin` pattern), plus negative controls for blank toolbar, inactive highlight, missing preview, wrong attachment, busy destruction, and duplicate `frame_done`. No `gpu_test.odin` was written, leaving the entire rendering pipeline (`host_init_render`, `host_destroy_render`, `compose_prepare`, `compose_encode`, `toolbar_build`, `toolbar_validate`, `toolbar_emit`, `host_draw`) completely unexercised by `odin test`.
- **Actionable fix**:
  1. Add `odin/drawing_window/gpu_test.odin` (non-GUI, no AppKit window, following `odin/diagram_window/gpu_test.odin` and `tests/drawing_roundtrip/main.odin`).
  2. Render through `host_init_render` → `compose_prepare` → `compose_encode` into a private BGRA8Unorm texture at 1× and 2×, blit to a shared buffer, wait for completion, and verify:
     - Non-blank toolbar quads, rendered Core Text glyph pixels, color chips, and active-state highlight transitions (`Pen` → `Rect`, `Cyan` → `Red`).
     - Clipped canvas pixels across base → live drag preview → committed final → undo (matches base) → redo → saved/reopened file (matches final).
     - Negative controls: wrong pixel format / size / non-RenderTarget attachment rejected before encoder open; `drawing_view.frame_destroy` returns `.Busy` while held; duplicate `drawing_view.frame_done` returns `.Stale`; zero-canvas (narrow/short) toolbar-only encode succeeds without a canvas submission debt.

### 2. [High — Blocking] `Cmd-S` (`host_save`) writes and replaces clean files on disk

- **Location**: `odin/drawing_window/host.odin:906-911, 950-1002`, vs `odin/drawing_window/design.md:46`, `odin/drawing_window/layout.odin:333-334`.
- **Issue**: `design.md:46` requires: *"Save, Cmd-S | Same explicit guarded transaction. Disabled for clean, demo, read-only, busy, captured or uncertain state."* The toolbar `.Save` button enforces `f.save_ok && f.dirty` (`layout.odin:334`), so clicking Save while clean is a no-op. However, `Cmd-S` (`host.odin:910`) calls `host_save(h)` directly, and `host_save` (`host.odin:968`) checks only:
  ```odin
  if is_demo(h) || !h.fs.has_path || h.route != .None || !h.lc.editable {
  ```
  It omits `h.lc.clean`. Pressing `Cmd-S` on an unmodified file encodes, creates a temporary sibling, atomically replaces the destination on disk (mutating inode/ctime/mtime), increments `h.io_calls`, and advances `h.lc.baseline`.
- **Actionable fix**:
  1. Guard `host_save` with `if h.lc.clean` (returning before any encoding or disk I/O, matching the toolbar button).
  2. Add a regression test in `file_test.odin` pressing `Cmd-S` on a clean file and asserting `h.io_calls == 1`, `h.lc.baseline == 1`, and identical on-disk `Ident` (inode, mtime, ctime).

### 3. [High — Blocking] Native close/quit guard defects (`closeguard.odin:51-53, 68-78, 170-203`, `host.odin:1061-1095`)

- **Location**: `odin/drawing_window/closeguard.odin:51-53, 68-78, 170-203`, `odin/drawing_window/host.odin:1061-1095`, interacting with `vendor/gekko/window/backend.odin:223-226`.
- **Issue**:
  1. **`imp_should_terminate` bypasses GPU drain and exit status `1`**: Lines `71-73` return `NS_TERMINATE_NOW` when `h.close_approved || h.lc.phase != .Live || h.failed`. On AppKit, returning `NSTerminateNow` from `applicationShouldTerminate:` causes `-[NSApplication terminate:]` to call `exit(0)` immediately without returning from `-[NSApplication run]`. A `Cmd-Q` / Quit event arriving after a failure (`h.failed == true`) or while closing/draining (`h.lc.phase == .Stopping`) kills the process with exit code `0`, skipping Gekko's GPU drain barrier, `host_close`, `host_destroy`, and error reporting.
  2. **Dangling delegate pointers**: `g_prev_win` and `g_prev_app` (`closeguard.odin:51-53`) are never cleared in `guard_uninstall` or `guard_release`. After Gekko releases its `GekkoWindowDelegate` (`vendor/gekko/window/backend.odin:224`), `g_prev_win` points to freed ObjC memory while still reachable from `forward_target`.
  3. **Pending events dropped after modal `NSAlert`**: `host_run_decision` (`host.odin:1067-1074`) holds `h.in_decision = true` across `native_ask` (`NSAlert->runModal()`), which spins a modal AppKit event loop. Any `host_resize` (`has_pending_resize`), `host_focus(false)` (`focus_pending`), `Space_Up` (`space_up_pending`), `host_close_intent` (`close_intent`), or `host_draw_nested` (`redraw_pending`) arriving during the alert is queued, yet line `1074` simply sets `h.in_decision = false` without draining them — leaving stale layout/bounds, stuck `h.space`, or lost focus cancellation after choosing Cancel.
- **Actionable fix**:
  1. In `imp_should_terminate`, return `NS_TERMINATE_NOW` only when `h == nil`; for any live, stopping, approved, or failed host, ensure close is requested if needed and always return `NS_TERMINATE_CANCEL` so the session always unwinds through `window.run`.
  2. Clear `g_prev_win = nil` and `g_prev_app = nil` in `guard_uninstall` / `guard_release` after restoring/detaching delegates.
  3. Drain `has_pending_resize`, `focus_pending`, `space_up_pending`, `close_intent`, `title_dirty`, and `redraw_pending` on exit from `host_run_decision` (sharing the unwind logic with `host_leave`), and add a headless test simulating resize + blur + `Space_Up` inside `h.ask` returning `.Cancel`.

### 4. [High — Blocking] Deferred-draw reentrancy deadlock in `host_leave` and clean-stop `.Draw_Rejected` classification in `host_draw`

- **Location**: `odin/drawing_window/host.odin:514-549`, `odin/drawing_window/draw.odin:285-305, 498-524`, interacting with `vendor/gekko/window/session.odin:280-286, 495-512`.
- **Issue**:
  1. In `host_leave` (`host.odin:516-548`), `h.draw_deferred` is cleared to `false` at line `517` **before** `host_focus_lost` (line `529`, invokes `dispatch` → nested `host_leave`) and `host_close_intent` (line `537`, invokes `set_status` → `host_bump_ui`). Meanwhile, `host_tick` (`draw.odin:291`) never clears `h.redraw_pending`. When unwinding a deferred `host_draw` (`deferring == true`, `w.in_draw == true`), an inner `host_leave` observes `!h.draw_deferred` and `h.redraw_pending == true`, executes `lc_tick(&h.lc)` (clearing `h.lc.deferred = false`, setting `h.lc.req = true`), and calls `host_request_display(h)` *before* `host_draw` returns to Gekko. Gekko (`session.odin:504-511`) then clears `w.deferred_display = false` and parks in `w.frame_deferral = .Waiting`, while `h.lc.deferred == false` and `timer_needed(h) == false` (when `lc_occupied == 0`), stranding future redraws.
  2. In `host_draw` (`draw.odin:498-512`), `drain_slots(h)` can latch `h.failed = true` on `SLOT_ERR`, yet `host_draw` does not immediately `return false` — it runs `smoke_note_draw` and falls through `lc_begin_draw` → `.Skip` → `host_defer_frame`. Worse, in `case .Skip:` (`draw.odin:510-512`), when `h.win != nil && h.win.stopped` is already true from a clean close, `window.defer_frame(h.win)` returns `false` (`!deliverable(w)`), causing Gekko (`session.odin:495-503`, which checks `if !ok` before `if w.stopped`) to misclassify a clean close as `.Draw_Rejected` failure (exit `1`) instead of `.Abandoned`.
- **Actionable fix**:
  1. Keep `h.draw_deferred` set across the entire `host_leave` body (`defer if deferring { h.draw_deferred = false }`), avoid setting `h.redraw_pending = true` inside the `deferring` branch, re-fold `if deferring && h.lc.req && lc_busy_draw(&h.lc) { timer_ensure(h) }` after draining focus/close, and clear `h.redraw_pending = false` when `host_tick` runs `lc_tick`.
  2. In `host_draw`, add `if h.failed { return false }` immediately after `drain_slots(h)`, and in `case .Skip:` return `true` without calling `host_defer_frame` when `h.win != nil && h.win.stopped`.
  3. Add regression tests covering `draw_deferred + pending_resize + focus_pending` unwind and `.Skip` on a cleanly stopped window.

### 5. [Medium] File-safety gaps against `design.md:55-61` (`file.odin`)

- **Location**: `odin/drawing_window/file.odin:194-207, 479-508, 513-556, 667-708` vs `odin/drawing_window/design.md:55-61`.
- **Issue**:
  1. `guard()` (`file.odin:518`) reopens `fs.dir_path` using `sys_open(fs.dir_path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)` rather than `open_dir_nofollow(string(fs.dir_path))`, so a parent directory component replaced by a symlink is followed instead of rejected.
  2. `metadata_supported()` (`file.odin:479-508`) and `Ident` (`file.odin:194-203`) omit BSD file flags (`st.flags`, e.g., `UF_HIDDEN`, `UF_NODUMP`, `UF_IMMUTABLE`, `UF_APPEND`) and `st.gid`, despite `design.md:59` requiring rejection of unsupported flags and ownership/mode changes that atomic replacement would lose.
  3. Pre-rename staging (`file.odin:667-676`) stats `tfd` without checking `tst.size == i64(len(current))` (`design.md:60`: *"Verify staged identity and contents"*).
  4. Post-rename verification (`file.odin:697-708`) checks `dev`, `ino`, and bytes without checking `ident.mode == tst.mode && ident.uid == tst.uid && ident.nlink == 1`, and syncs `fs.dirfd` after reopening rather than before (`design.md:61`).
- **Actionable fix**: Call `open_dir_nofollow(string(fs.dir_path))` in `guard()`; include `gid` and `flags` in `Ident` and reject `st.flags != 0` in `metadata_supported()`; verify staged size/identity before rename; sync `fs.dirfd` and verify installed metadata (`mode`, `uid`, `gid`, `nlink`, `flags`) alongside inode and bytes after rename.

### 6. [Medium] `verify_proposed` checks only counts (not contents) of non-canvas rich rows, and reads private `rich_codec.Encoded.bytes`

- **Location**: `odin/drawing_window/document.odin:218, 256, 296, 387, 396-398`, `odin/drawing_window/host.odin:980-995`, `odin/drawing_window/replay/main.odin:358, 362`, vs `odin/rich_codec/codec.odin:103, 256` and `odin/drawing_window/design.md:28, 113`.
- **Issue**:
  1. `verify_proposed` (`document.odin:396-398`) checks `len(v.spans) == len(intended.spans)`, `len(v.blocks) == len(intended.blocks)`, and `len(v.elements) == len(intended.elements)`, but does not compare the fields of `spans`, `blocks`, or `elements` against `intended`.
  2. `document.odin`, `host.odin`, and `replay/main.odin` access `Encoded.bytes` directly, which `odin/rich_codec/codec.odin:103` marks `// private` (the public borrow accessor is `c.json(&enc)` at line `256`).
- **Actionable fix**: Compare `spans`, `blocks`, and `elements` field-for-field in `verify_proposed`, replace direct `.bytes` field reads with `c.json(...)`, and add a two-save test in `file_test.odin` verifying preserved `language`, `spans`, duplicate `blocks`, media `elements`, IDs, float bits, and secondary canvases.

### 7. [Medium] `Escape` does not clear `Space` state or redraw cancelled button press; Acceptance Matrix test gaps

- **Location**: `odin/drawing_window/host.odin:619-626, 926-928`, `odin/drawing_window/host_test.odin`, `odin/drawing_window/doc_test.odin`, `odin/drawing_window/file_test.odin`, vs `odin/drawing_window/design.md:47, 109-114`.
- **Issue**:
  1. **Functional parity (`design.md:47`)**: `case .Cancel:` (`host.odin:926-928`) clears `route`, `token`, and `has_pressed`, but does **not** clear `h.space = false` (unlike `host_focus_lost`) and does not call `host_bump_ui(h)` when a toolbar button press (`has_pressed == true`) is cancelled by `Escape` without an active canvas drag.
  2. **Acceptance Matrix coverage gaps** (beyond `gpu_test.odin` in Finding #1):
     - **Ownership (`design.md:110`)**: No failing-allocator step-through test verifying zero leaks and clean rollback across `doc_open_bytes`, partial `canvas_restore`, and `host_save` preallocation; no input-buffer poison test after `doc_open_bytes`.
     - **Tools & selection (`design.md:111`)**: `host_test.odin` does not exercise `Pen` (multi-point Freehand), `Line`, `Arrow`, reversed corners, or `Select` (topmost hit, blank clears selection, existing `Text` shape selection).
     - **File faults (`design.md:113`)**: `file_test.odin` does not exercise `fs.hooks.write` (short writes / zero progress), `fs.hooks.before_rename` (mid-save concurrent replacement), or identical bytes on a replaced inode, even though the hooks already exist in `file.odin:216-217`.
     - **Host draw/completion orchestration (`design.md:114`)**: `drain_slots`, `reconcile`, `drain_for_close` (including timeout pinning), `host_tick`, and `Host_Slot` atomic transitions are untested at the `draw.odin` layer (only pure `lifecycle.odin` is tested).
- **Actionable fix**: Clear `h.space = false` (and call `host_bump_ui(h)` when `has_pressed` was true) on `Intent.Cancel`; add tests closing each Acceptance Matrix gap above.

### 8. [Low] Proof, model, and replay correspondence nuances (`Window.lean`, `lifecycle.odin`, `replay/main.odin`, `checked.odin`)

- **Location**: `odin/drawing_window/Window.lean:128-138, 335-337`, `odin/drawing_window/lifecycle.odin:456-458`, `odin/drawing_window/replay/main.odin:717-728`, `odin/drawing_window/checked.odin:4`.
- **Issue**:
  1. `Window.lean:131, 137` (`Step.changeReq`, `Step.changeWait`) constrain `(s.gen = g → c = s.clean)`, which does not model camera-only dirty transitions where `gen` stays fixed and `clean` flips (whereas `lifecycle.odin:235-237`, `host.odin:471-474`, and `window.qnt:209` allow camera-only dirty transitions in editable sessions). Replacing that premise with `(c ≠ s.clean → s.editable = 1)` matches production while preserving `inv_step` and `clean_up_cause`.
  2. `lc_save_end` (`lifecycle.odin:456-458`) saturates `baseline` at `max(u64)` rather than failing via `succ_u64(lc.baseline, lc.limit)` like the other checked counters.
  3. `Window.lean:335-337` (`encode_exact`) conditions on `s'.created ≠ s.created`, covering nonzero submissions (`b = 1`) only, not empty/toolbar-only encodes (`b = 0`).
  4. `replay/main.odin:compare` does not assert `win.host_single_authority(s.h)` when `s.h.lc.phase != .Destroyed`.
  5. `checked.odin:4` comment refers to `succOk`/`addOk`/`mulOk`, whereas `Window.lean:453-457` names them `succWithin`/`addWithin`/`mulWithin`.

### 9. [Low] Minor UI, layout, and documentation polish

- **Location**: `odin/drawing_window/layout.odin:67-74`, `odin/drawing_window/host.odin:665, 782-791, 825-831`, `odin/drawing_window/toolbar.odin:187`, `odin/drawing_window/smoke.odin:512`, `odin/drawing_window/file.odin:14`, `odin/drawing_window/implementation.md`, `odin/drawing_window/tests.md`.
- **Issue**:
  - `layout.odin:67-74` abbreviates `"Width -"`, `"Width +"`, `"Zoom -"`, `"Zoom +"` to `"W-"`, `"W+"`, `"Z-"`, `"Z+"` (minor label difference from `design.md:41, 43` and `draw_canvas.rs:189`).
  - `host_resize_apply` (`host.odin:665`) ignores the error from `g.dispatch(host_ctrl(h), g.Set_Bounds{...})`; if `f64 → f32` narrowing produces invalid bounds, stale bounds remain in the controller.
  - `.Pan` down/up (`host.odin:782-791, 825-831`) does not call `host_bump_ui(h)`, so Save button disabled/enabled feedback during pan capture lags until the next redraw.
  - `toolbar.odin:187` sets `bar.h = l.toolbar_h` without clamping to `l.size.y` when `l.toolbar_h > l.size.y`.
  - `smoke_verify_fixture` (`smoke.odin:512`) masks directory mode with `0o777` instead of `0o7777` (unlike file mode at line `516`).
  - `file.odin:14` still mentions *"canonical JSONL serialization"* (stale comment from `diagram_window`); `implementation.md` and `tests.md` retain stale *"not compiled, not run"* banners and `implementation.md:90` omits `-vet-packages:main` from `odin test odin/drawing_window/replay`.

---

## Summary of Scope & Constraints Check

- **Target isolation**: Only `odin/drawing_window/review.md` was created by this review; no code files, sibling packages (`odin/drawing`, `odin/drawing_input`, `odin/drawing_view`, `odin/rich_codec`, `odin/diagram_window`), `vendor/`, or `mise.toml` were modified.
- **No GUI / git writes / network**: No GUI window or `--smoke` process was launched; no git writes or network calls were performed; all verification artifacts and complete logs are stored under `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review/`.

---

## Round 2 resolution (implementer, appended; the round 1 verdict and evidence above are kept unchanged)

### Verdict: **ALL NINE FINDINGS ADDRESSED IN CODE; NOT VERIFIED. A reviewer must re-run the checks.**

In round 2 the shell refused every `odin`, `lean`, `quint` and `mise` invocation ("requires
approval"), so none of the round 2 edits was compiled, proved, model-checked, replayed or tested.
The green results in "Independent Verification Evidence" belong to the round 1 code and do not
carry over. This section states what changed per finding and which check should show it; it is
not a pass.

| # | Severity | Resolution | Where | Check that should show it |
| --- | --- | --- | --- | --- |
| 1 | High | `gpu_test.odin`: offscreen readback at 1x and 2x (toolbar fills, highlights, glyph pixels, chips, status text; base, preview, final, undo, redo, clip, reopen), toolbar-only encode without a debt, wrong size and format, held frame, duplicate done, blank-picture and stale-highlight controls | `gpu_test.odin` | `odin test` |
| 2 | High | `host_save` returns before encode and I/O when the document is clean | `host.odin` | `test_cmd_s_on_a_clean_file_writes_nothing` |
| 3 | High | `terminate_reply` cancels every termination that has a session; delegate pointers cleared in uninstall and release; `host_unwind` shared with `host_run_decision` | `closeguard.odin`, `host.odin` | `test_quit_*`, `test_guard_forgets_*`, `test_close_decision_*`, coordinator smoke |
| 4 | High | `draw_deferred` held for the whole outermost unwind (`unwinding`), wake re-folded after blur and close work, `host_tick` clears `redraw_pending`, `host_draw` leaves after a latched failure, `host_defer_frame` accepts a stopped window | `host.odin`, `draw.odin` | `test_deferred_draw_*`, `test_service_tick_*`, `test_deferring_on_a_cleanly_stopped_window_*`, coordinator smoke (clean close exit 0) |
| 5 | Medium | no-follow parent reopen, `gid` and BSD flags in `Ident`, staged size, owner, group, mode, flags and bytes verified before the rename, parent synced before the post-rename verification | `file.odin` | `test_save_refuses_a_parent_replaced_by_a_symbolic_link`, `test_writable_open_refuses_bsd_file_flags`, short-write and swap tests |
| 6 | Medium | field-for-field span, block and element comparison; `rich_codec.json` instead of private `bytes` | `document.odin`, `host.odin`, `replay/main.odin` | `test_verify_proposed_compares_every_rich_row_field`, `test_two_saves_preserve_every_unrelated_row` |
| 7 | Medium | Escape clears Space and redraws a cancelled press; tool, selection, ownership, file fault and draw orchestration tests | `host.odin`, `round2_test.odin`, `matrix_test.odin` | `odin test` |
| 8 | Low | Lean `changeReq`/`changeWait` premise, `encode_any_exact`; `lc_save_end` baseline ceiling (Lean comment, Quint `saveR`, invariant and `baseline_ceiling_run`); replay asserts `host_single_authority`; `checked.odin` names | `Window.lean`, `window.qnt`, `lifecycle.odin`, `replay/main.odin`, `checked.odin` | Lean prove, Quint check/run/test, replay |
| 9 | Low | spelled-out labels (cells widened), `Set_Bounds` error handling, pan and canvas refresh, bar clamp, `0o7777`, stale comments, `implementation.md`/`tests.md` banners and the replay test command | various | `odin check`, layout tests |

Preserved: live gesture cancellation (`host_cancel_input`, blur and Escape paths), the
stabilized resize wait (`pending_resize`, first-resize publication), bounded slots and the
bounded close wait, and the coordinator Rust-oracle smoke path (smoke code was not touched
except the directory-mode mask).

Known open points for the re-review: another actor changed `layout.odin` cell widths while this
round ran (the result still keeps one row at 1100 points by the arithmetic, unverified); the
rich fixture in `round2_test.odin` assumes the codec accepts block line 1 and element position 2
in the text `hello\nworld`; the pixel expectations in `gpu_test.odin` come from reading
`world_to_screen` and `pan`, not from a run.


---

## Round 2 Independent Review

### Verdict: **APPROVED** (ready for coordinator GUI smoke and `mise run test`)

All 4 High (Blocking), 3 Medium, and 2 Low findings from Round 1 have been verified against the live sources and independently executed in the foreground from `/Users/taco/gits/tacogips/emaki`. Every non-GUI gate passed cleanly on the first run with zero code edits needed during review:

- **Static check & builds**: `odin check odin/drawing_window -no-entry-point -vet`, `odin build odin/drawing_window/app -vet`, and `odin build odin/drawing_window/replay -vet -vet-packages:main` all exited `0` (`0` errors, `0` warnings; `nm` confirms zero package `test_` symbols in the app binary).
- **Native + offscreen Metal tests (`91/91`)**: `-debug`, `ODIN_TEST_THREADS=1`, and `-o:speed` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` all exited `0` (`0` leaks, `0` bad frees, no leftover `.raven/drawing-window-test-*` sandboxes), including all real offscreen Metal readback tests in `gpu_test.odin` at 1× and 2×, all Round 2 regressions in `round2_test.odin`, and all Acceptance Matrix coverage tests in `matrix_test.odin`.
- **Lean proof (`Window.lean`)**: exited `0` — `axiom audit ok: odin/drawing_window/Window.lean (346 declarations, 221 theorems, only propext/Classical.choice/Quot.sound)`, covering the updated `changeReq`/`changeWait` camera-only dirty premise and `encode_any_exact` for empty/toolbar-only encodes.
- **Quint model & ITF replay (`window.qnt`, `replay/main.odin`)**: typecheck (`0`), 1,000-sample `safe` check (`0`, `max=61, min=61, average=61.00`), `14/14` named `_run` witnesses including `baseline_ceiling_run` and `clean_save_is_not_attempted_run` (`0`), `13/13` replay adapter unit tests (`0`), `14/14` witness ITF replays (`0`, `leaks=0 bad_frees=0`), tamper negative controls (`1`, `1` — detected `st.ack` and `st.slots[0].inc`), and `100×60` randomized ITF replay with seed `12345` (`0`, `6,100` states across all 4 phases and all `22/22` ops with nonzero `ok` counts, asserting `host_single_authority` at every non-destroyed step, `leaks=0 bad_frees=0`).

All open points noted by the implementer and test steps resolved cleanly on live execution: no compile or `-vet` errors (including `core:fmt` in `gpu_test.odin`), the rich fixture in `round2_test.odin` encodes and verifies all 9 single-field negative controls, `gpu_test.odin` pixel expectations match live Metal readback at 1× and 2×, and `layout.odin` fits all 16 controls with spelled-out labels on one row at `1100` points (`1082 <= 1084`).

---

### Round 2 Independent Verification Evidence

All commands ran in the foreground from `/Users/taco/gits/tacogips/emaki` through terminal exit, with complete stdout/stderr logs captured under `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review-r2/`:

| Check | Command | Exit | Result | Complete Log |
| --- | --- | --- | --- | --- |
| Library static check (`-vet`) | `odin check odin/drawing_window -no-entry-point -vet` | `0` | **PASS** — clean (`0` errors, `0` warnings) | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review-r2/check-lib.log` |
| App executable build (`-vet`) | `odin build odin/drawing_window/app -vet -out:.raven/drawing-window-review-r2/drawing-window` | `0` | **PASS** — binary built cleanly; `nm` confirms zero package test symbols | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review-r2/build-app.log` |
| CLI negative controls (no GUI) | `.raven/drawing-window-review-r2/drawing-window --unknown`; `--smoke --read-only`; `--file ...absent.json` | `2`, `2`, `1` | **PASS** — exit `2` with usage on stderr before IO for bad flags; exit `1` for missing file | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review-r2/cli-errors.log` |
| Native + Metal tests (`-debug`, strict memory) | `odin test odin/drawing_window -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-window-review-r2/drawing-window-debug` | `0` | **PASS** — `Finished 91 tests in 1.824949s. All tests were successful.` (`0` leaks, `0` bad frees) | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review-r2/test-debug.log` |
| Native + Metal tests (`THREADS=1`, strict) | `odin test odin/drawing_window -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1 -out:.raven/drawing-window-review-r2/drawing-window-1t` | `0` | **PASS** — `Finished 91 tests in 4.369508s. All tests were successful.` (`0` leaks, `0` bad frees) | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review-r2/test-1t.log` |
| Native + Metal tests (`-o:speed`, strict) | `odin test odin/drawing_window -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-window-review-r2/drawing-window-speed` | `0` | **PASS** — `Finished 91 tests in 174.76ms. All tests were successful.` (`0` leaks, `0` bad frees) | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review-r2/test-speed.log` |
| Replay runner build (`-vet-packages:main`) | `odin build odin/drawing_window/replay -vet -vet-packages:main -out:.raven/drawing-window-review-r2/drawing-window-replay` | `0` | **PASS** — clean | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review-r2/build-replay.log` |
| Replay adapter unit tests (`-vet-packages:main`) | `odin test odin/drawing_window/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-window-review-r2/drawing-window-replay-test` | `0` | **PASS** — `Finished 13 tests in 2.558ms. All tests were successful.` (`0` leaks, `0` bad frees) | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review-r2/test-replay.log` |
| Lean proof & axiom audit | `.raven/raven lean prove odin/drawing_window/Window.lean` | `0` | **PASS** — `axiom audit ok: odin/drawing_window/Window.lean (346 declarations, 221 theorems, only propext/Classical.choice/Quot.sound)` | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review-r2/lean-prove.log` |
| Quint typecheck | `.raven/raven quint check odin/drawing_window/window.qnt` | `0` | **PASS** — clean | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review-r2/quint-check.log` |
| Quint 1,000-sample `safe` check | `quint run odin/drawing_window/window.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345` | `0` | **PASS** — `Checked invariants: safe`, `max=61, min=61, average=61.00` | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review-r2/quint-run.log` |
| Quint 14 deterministic witnesses | `quint test odin/drawing_window/window.qnt --match '_run$' --backend typescript --seed=12345 --out-itf '.raven/drawing-window-review-r2/traces/{test}.itf.json'` | `0` | **PASS** — `14 passing (74ms)` | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review-r2/quint-witness.log` |
| Replay of 14 witness ITF traces | `.raven/drawing-window-review-r2/drawing-window-replay .raven/drawing-window-review-r2/traces/*_run.itf.json` | `0` | **PASS** — `Replayed 14 traces (window) leaks=0 bad_frees=0` | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review-r2/replay-witnesses.log` |
| Replay tamper negative controls | `.raven/drawing-window-review-r2/drawing-window-replay tamper_ack.itf.json`; `tamper_inc.itf.json` | `1`, `1` | **PASS** — detected `st.ack: expected 99 actual 2` (step 6 `complete`) and `st.slots[0].inc: expected 99 actual 1` (step 2 `begin`) | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review-r2/replay-tamper.log` |
| Quint 100×60 ITF replay (seed `12345`) | `RAVEN_RUNNER=odin/drawing_window/replay .raven/raven quint test odin/drawing_window/window.qnt safe 100 60 12345` | `0` | **PASS** — `ITF directory .raven/traces.5992615635 (seed 12345)`, `Replayed 100 traces (window) leaks=0 bad_frees=0` (`6,100` states: `1,584` Live, `3,288` Stopping, `1,188` Drained, `40` Destroyed; `22/22` ops with nonzero `ok`) | `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review-r2/replay-random.log` |
| Native smoke & full suite | `.raven/drawing-window --smoke`, `--smoke --file .raven/drawing-window-smoke/fixture.json`, `mise run test` | `N/A` | **Pending coordinator** (no GUI launch or full-suite run permitted in workflow step) | — |

---

### Round 1 Findings Verification

| # | Severity | Status | Independent Verification Notes |
| --- | --- | --- | --- |
| 1 | High | **Verified** | `gpu_test.odin` exercises real offscreen Metal readback (`host_init_render`, `compose_prepare`, `compose_encode`, `toolbar_build`, `toolbar_validate`, `toolbar_emit`, `drawing_view.frame_prepare/encode`) at 1× and 2× across toolbar fills/chips/glyphs/status, active highlights, base/preview/final/undo/redo/reopen pixels, Space-pan viewport clipping, zero-canvas toolbar-only encode, wrong size/format rejections, `Busy` destruction, and duplicate `Stale` `frame_done`. Passed across `-debug`, `THREADS=1`, and `-o:speed` with `0` leaks. |
| 2 | High | **Verified** | `host_save` (`host.odin:997-1002`) guards `if h.lc.clean` before `lc_save_begin`, encoding, and disk I/O. Verified by `test_cmd_s_on_a_clean_file_writes_nothing` (`round2_test.odin:52-78`) and exercised in `smoke.odin:355-361` phase 9. |
| 3 | High | **Verified** | `terminate_reply` (`closeguard.odin:86-96`) returns `NS_TERMINATE_NOW` only for `h == nil` and otherwise routes through `host_close_intent` / `host_request_close` returning `NS_TERMINATE_CANCEL`; `g_prev_win` and `g_prev_app` are cleared in both `guard_uninstall` and `guard_release` (`closeguard.odin:216-238`); `host_run_decision` drains coalesced alert events via shared `host_unwind` (`host.odin:1126-1127`). Verified by `test_quit_never_terminates_a_session_directly`, `test_guard_forgets_the_previous_delegates`, and `test_close_decision_applies_work_queued_during_the_alert`. |
| 4 | High | **Verified** | `host_leave` retains `h.draw_deferred` across the full outermost unwind (`unwinding` flag, `host.odin:521-530`), folds any in-unwind request back via `lc_busy_draw` + `timer_ensure` (`host.odin:562-567`), and `host_tick` clears `h.redraw_pending = false` (`draw.odin:292`). `host_draw` exits immediately on `h.failed` after `drain_slots` (`draw.odin:500-503`), and `host_defer_frame` returns `true` when `h.win.stopped` (`host.odin:250-255`), matching Gekko `session.odin:495-512` so clean stops classify as `.Abandoned` instead of `.Draw_Rejected`. Verified by `test_deferred_draw_*`, `test_service_tick_*`, and `test_deferring_on_a_cleanly_stopped_window_*`. |
| 5 | Medium | **Verified** | `guard()` reopens parent via `open_dir_nofollow` (`file.odin:527`); `Ident` includes `gid` and `flags` (`file.odin:194-205`); `metadata_supported` rejects `st.flags != 0` and `guard` rejects group mismatch (`file.odin:488-490, 549-553`); pre-rename verifies staged size, `nlink`, `uid`, `gid`, mode, `flags`, and reread bytes (`file.odin:693-719`); post-rename syncs `fs.dirfd` first and verifies installed inode, bytes, and metadata (`file.odin:741-755`). Verified by symlink parent, BSD `chflags`, short-write/zero-progress, and same-bytes inode-swap tests in `round2_test.odin`. |
| 6 | Medium | **Verified** | `verify_proposed` (`document.odin:380-491`) compares every field of `Rich_Span`, `Block_Entry`, `Media_Kind`, and `Rich_Element` (checked against `odin/rich/rich.odin:55-120`, with float-bit equality); grep confirms zero direct `.bytes` reads on `rich_codec.Encoded` across all `.odin` files (all use `c.json(...)` / `json_bytes(...)`). Verified by `test_verify_proposed_compares_every_rich_row_field` (9 variants) and `test_two_saves_preserve_every_unrelated_row`. |
| 7 | Medium | **Verified** | `Intent.Cancel` clears `h.space = false` and bumps UI on cancelled button press (`host.odin:963-970`); Acceptance Matrix gaps closed across `matrix_test.odin` (Pen/Line/Arrow/reversed Rect/Select/Text hit, failing-allocator step-through on `doc_open_bytes` and `host_save`, source-buffer poisoning) and `round2_test.odin` (file fault hooks and draw-layer `drain_slots`/`reconcile`/`drain_for_close`). |
| 8 | Low | **Verified** | `Window.lean` updated `changeReq`/`changeWait` to `(c ≠ s.clean → s.editable = 1)` and proved `encode_any_exact`; `lc_save_end` fails via `succ_u64` at baseline ceiling (`lifecycle.odin:459-463`), matched by `window.qnt` (`saveR`, `st.baseline <= st.lim`, `baseline_ceiling_run`) and `test_baseline_ceiling_fails_instead_of_saturating`; `replay/main.odin:729-731` asserts `host_single_authority`; `checked.odin:4-5` matches Lean names. |
| 9 | Low | **Verified** | Spelled-out labels (`Width -`, `Width +`, `Zoom -`, `Zoom +`) fit one row at `1100` pt; `host_resize_apply` fails on `Set_Bounds` error (`host.odin:690-693`); Pan/Canvas down & up refresh toolbar when silent (`host.odin:813-832, 846-869`); `toolbar.odin:187` clamps bar height to `l.size.y`; `smoke.odin:524` masks directory mode with `0o7777`; stale comments and docs updated. |

### Preservation & Scope Check

- **Preserved behaviors**: Live gesture cancellation (`host_cancel_input`, blur, Escape, resize), stabilized resize waits (`smoke.odin:458-467`, `pending_resize`, first-resize publication), bounded two-slot completion safety and bounded close wait with timeout pinning, and the coordinator Rust-oracle smoke path (`smoke.odin`, updated only for the `0o7777` directory-mode mask and clean `Cmd-S` check in phase 9).
- **Target isolation**: Only `odin/drawing_window/review.md` was updated by this review; no code, proof, model, test, sibling package, or `mise.toml` files were edited. No git writes, network calls, or GUI/smoke launches were performed. All Round 2 review verification logs and traces are stored under `/Users/taco/gits/tacogips/emaki/.raven/drawing-window-review-r2/` and `/Users/taco/gits/tacogips/emaki/.raven/traces.5992615635/`.
- **Coordinator follow-ups**: Run `.raven/drawing-window --smoke`, provision `.raven/drawing-window-smoke/fixture.json` and run `.raven/drawing-window --smoke --file .raven/drawing-window-smoke/fixture.json` (plus independent Rust-oracle check of the saved fixture), integrate `mise.toml` tasks, and run `mise run test`.
