# Reading Session Code and Verification Review

## Verdict

**Approved (`approved: true`)**.

Both blocking defects from the prior review (`99edac5`, commit *Wake parked reading frames and close failed sessions with isolated regression checks*) are fixed in production code, covered by deterministic unit tests in `VECTOR_TESTS`, and guarded by pristine/mutant/restored mutation controls in `tests/reading_session/check.py`. A fresh foreground verification run on current HEAD (`reading-session-check.log`, `reading-session.42z7jeve/manifest.json`) exited `0` across Raven build, all nine `check.py` stages (including real Darwin/Metal windows, physical painter-pin quarantine, and 3 mutation controls), and the full `test:rich-editor ::: verify:packages` regression suite.

## Resolution of Prior Blocking Findings

### 1. Capacity-pressure `defer_frame` deadlock in `service_tick` and `session_service` — **Resolved**

- **Locations**: `odin/rich_editor/window.odin:631-640`, `851-862`; `odin/rich_editor/reading_session.odin:630-640`; `odin/rich_editor/reading_session_test.odin:1164-1234`, `1263-1285`; `tests/reading_session/check.py:49-51`, `350-353`.
- **Verified fix**:
  - Both `service_tick` (`window.odin:857-862`) and `session_service` post-handler wake (`reading_session.odin:635-640`) now define actively queued Gekko display state as `(w.dirty && w.frame_deferral != .Waiting) || w.deferred_display`, so a Gekko-parked `.Waiting` window is never misclassified as queued.
  - Both paths evaluate `!queued` / `!display_queued` *before* calling `display_wake(...)`, preventing a suppressed wake from consuming and dropping `h.frames.deferred`.
  - Reentrant `h.busy` deferral in `host_draw` (`window.odin:633-638`) now sets `h.frames.deferred = true` only when `h.session != nil`, preserving finite-session clean no-op presentation wakeup while leaving ordinary readers unchanged.
- **Verified oracles**:
  - `session_service_waiting_wakeup`, `session_host_draw_busy_deferred`, and `session_post_handler_waiting_wakeup` are wired into `VECTOR_TESTS` and ran in `vectors`, `debug`, and `speed`.
  - The `wake` mutation control in `stage_mutations` reverts `(h.win.dirty && h.win.frame_deferral != .Waiting)` to `h.win.dirty` in an isolated `snapshot_odin` mirror and confirms `session_service_waiting_wakeup` fails with `expected win.frame_deferral to be None, got Waiting` and `expected ctx.displays to be 1, got 0`, then passes upon restoration.

### 2. Missing close request when `sess.state.failed` latches without `h.failed` — **Resolved**

- **Locations**: `odin/rich_editor/reading_session.odin:497-516`, `547-552`, `605-610`, `619-629`; `odin/rich_editor/reading_session_test.odin:1238-1259`, `1288-1309`; `tests/reading_session/check.py:50-51`, `354-357`.
- **Verified fix**:
  - `session_service` now calls `if !w.stopped { window.request_close(w) }` on entry when `h.failed || sess.state.failed` (`reading_session.odin:501-503`), after post-activation `resample` failure when `!sess.frozen` (`548-550`), after `session_key_done` exhaustion/overflow (`606-608`), and on post-handler liveness/pin-loss failure (`625-627`).
  - Because `host_init` arms the repeating service timer before the first draw and `service_tick` calls `session_service(h)` before checking `timer_needed(h)`, any failure latched asynchronously (including `session_invalidate` epoch overflow in `host_resize`) now closes the live window before the timer invalidates.
- **Verified oracles**:
  - `session_service_failed_requests_close` and `session_post_handler_pin_loss_close` are wired into `VECTOR_TESTS` and ran in `vectors`, `debug`, and `speed`.
  - The `close` mutation control in `stage_mutations` removes the `if !w.stopped { window.request_close(w) }` guard in `reading_session.odin` and confirms `session_service_failed_requests_close` fails with `expected win.stopped to be true` and `expected win.reason to be Requested`, then passes upon restoration.

## Fresh Verification Evidence Audited

All code files in `odin/rich_editor` and `tests/reading_session` have modification timestamps `<= 2026-12-18 06:30:07` (`tests.md` `06:34:17`). The fresh foreground verification run executed strictly afterward (`stages/lean.log` `06:35` through `manifest.json` `06:40:51`, full regression `reading-session-check.log` `06:48:56`). Scope check confirms `99edac5` touched only `odin/rich_editor` and `tests/reading_session` with no vendor, dependency, or workflow edits.

| Check | Command / Evidence Path | Exit | Result |
| --- | --- | ---: | --- |
| Build Raven | `mise run build:port-raven` (`reading-session-check.log:1-7`) | 0 | `.raven/raven` built |
| Reading session suite | `mise exec -- python -B tests/reading_session/check.py` (`READING_SESSION_EVIDENCE=.../reading-session.42z7jeve`) | 0 | `manifest.json` valid: `complete: true`, `failures: []`, `skipped: []`, exact 9 distinct nonempty relative stage logs |
| `lean` | `stages/lean.log` (520 B) | 0 | `Session.lean`: 144 decls, 47 theorems, only `propext/Classical.choice/Quot.sound` |
| `vectors` | `stages/vectors.log` (2504 B) | 0 | `Vectors.lean`: 170 decls, 69 theorems; 27/27 Odin vector/session/key/GPU/review-oracle tests passed inline with `-vet` and memory tracking |
| `quint` | `stages/quint.log` (1354 B) | 0 | `session.qnt` typechecked; 15/15 named `--backend rust` tests (`seed=12345`), 15 ITF traces |
| `replay` | `stages/replay.log` (3233 B) | 0 | 15 named traces + 2 tamper controls (`abandonWake` step 5 `x.deferred`, `newestFirst` step 8 `x.w.credits`) + 100 random traces (`leaks=0 bad_frees=0`) |
| `debug` | `stages/debug.log` (949 B) | 0 | 125/125 `odin/rich_editor` tests passed inline (`-vet -debug`, `MTL_DEBUG_LAYER=1`, memory tracking) |
| `speed` | `stages/speed.log` (951 B) | 0 | 125/125 `odin/rich_editor` tests passed inline (`-vet -o:speed`, `MTL_DEBUG_LAYER=1`, memory tracking) |
| `consumer` | `stages/consumer.log` (1409 B) | 0 | External public consumer compiled with `-vet`, passed all 7 preflight rejections + panel integrity + repeatable destroy |
| `native` | `stages/native.log` (7490 B) | 0 | 10/10 evidence unit tests; real Darwin/Metal `EmakiReader` (`MTL_DEBUG_LAYER=1`, single `Focus.app` activation handoff) passed all 6 scenarios with zero `FOCUS_LOST` and exact latch sites (`handler_error`, `service_timeout`, `close_native`); physical painter-pin quarantine run (SHA-256 `8b8dc8eb...` verified against current `window.odin` + hold) passed all 5 quarantine assertions |
| `mutations` | `stages/mutations.log` (10937 B) | 0 | Isolated `snapshot_odin` mirror verified all 3 controls (`epoch`, `wake`, `close`): pristine pass (exit 0) -> exact diagnostic mutation failure (exit 1) -> restored pass (exit 0) with unchanged SHA-256 |
| Regression | `mise run test:rich-editor ::: verify:packages` (`reading-session-check.log:41-3532`) | 0 | 4096 Rust key parity checks (debug+speed, Metal validation), 534 Darwin files / 0 native GPU refs in portable packages, `Editor.lean` (245/157), `editor.qnt` (8/8 named + 2 replay tests + IME regression + 100 random replay + 1000-sample rust run), 125/125 rich-editor tests (debug+speed, `MTL_DEBUG_LAYER=1`, memory tracking) |

## Additional Requirements Verified

- **Focus ownership**: Zero AppKit activation or window-ordering calls in `odin/rich_editor/`. Initial activation waits on Gekko's `w.native_state.focus.effective` with the original deadline running; post-activation focus loss interrupts across non-busy, busy, and in-handler paths; `tests/macos_activation/foreground.py` hands activation once without retries or simulated focus.
- **Public API, encapsulation, and ordinary-reader preservation**: `Host`, `Host_Slot`, `Up_Item`, `run_window_impl`, `invoke_reading_key`, `Reading_Session`, `session_service`, `session_finish`, and trace internals remain `@(private)`. `run_reader` and `replace_reading` are preserved with no behavior changes in uninstrumented readers and no new per-frame heap allocations.
- **Fail-closed safety vs. success reporting**: `session_finish` reports `ok` separately from `safe`, quarantines leaked/pinned teardown while keeping `p.adapters` pinned, and rejects inconsistent Gekko counters, GPU errors, or drain timeouts as `.Unsafe` (`safe = false`).
