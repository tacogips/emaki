# Reading Session Code and Verification Review

## Verdict

**Approved (`approved: true`)**.

Every blocking finding from the prior rejected review has been resolved in `odin/rich_editor` and `tests/reading_session`, verified by direct code inspection, and backed by a fresh passing foreground run (`.raven/reading-session-check.log`, `.raven/reading-session.krnvzzy7/manifest.json`) that postdates all working-tree edits and passes all nine `check.py` stages plus the separate rich-editor and package regression suite with zero failures and zero skipped checks.

## Fresh Evidence Audited

All modified source files have modification timestamps `<= 2026-12-18 02:49:55`. The fresh verification run completed at `2026-12-18 03:07:38` (`manifest.json`) and `2026-12-18 03:16:29` (`.raven/reading-session-check.log`).

| Check | Command / Path | Exit | Result |
| --- | --- | ---: | --- |
| Build Raven | `mise run build:port-raven` (`.raven/reading-session-check.log:1-7`) | 0 | `.raven/raven` built |
| Reading session suite | `mise exec -- python -B tests/reading_session/check.py` (`READING_SESSION_EVIDENCE=.raven/reading-session.krnvzzy7`) | 0 | `manifest.json` valid: `complete: true`, `failures: []`, `skipped: []`, exact 9 stage keys mapped to distinct nonempty relative logs under `stages/` |
| `lean` | `stages/lean.log` (480 B) | 0 | `Session.lean`: 144 declarations, 47 theorems, only `propext/Classical.choice/Quot.sound` |
| `vectors` | `stages/vectors.log` (1999 B) | 0 | `Vectors.lean`: 170 declarations, 69 theorems; 17/17 Odin vector/key/session/GPU tests passed inline with `-vet` and memory tracking |
| `quint` | `stages/quint.log` (1294 B) | 0 | `session.qnt` typechecked; 15/15 named `--backend rust` tests (`seed=12345`) passed with 15 ITF traces |
| `replay` | `stages/replay.log` (2983 B) | 0 | 15 named traces + 2 trace-tampering controls (`abandonWake` step 5 `x.deferred`, `newestFirst` step 8 `x.w.credits` rejected & restored) + 100 random traces (`leaks=0 bad_frees=0`) |
| `debug` | `stages/debug.log` (929 B) | 0 | 115/115 `odin/rich_editor` tests passed inline (`-vet -debug`, `MTL_DEBUG_LAYER=1`, memory tracking) |
| `speed` | `stages/speed.log` (930 B) | 0 | 115/115 `odin/rich_editor` tests passed inline (`-vet -o:speed`, `MTL_DEBUG_LAYER=1`, memory tracking) |
| `consumer` | `stages/consumer.log` (473 B) | 0 | External consumer compiled with `-vet` and verified `Invalid/ok=false/safe=true` on nil panel |
| `native` | `stages/native.log` (6312 B) | 0 | 7/7 `test_native_evidence.py` tests; real Darwin/Metal `EmakiReader` (`MTL_DEBUG_LAYER=1`) passed `main` (Japanese text replacement, exact order, `N`/`N+1` settled frames), `empty-second-window`, `resize`, `handler-error`, `timeout`, `early-close`, destroy; physical painter-pin quarantine run (SHA-256 `af865387...` confirmed against current `window.odin`) passed all 5 quarantine assertions and strict `audit_app` checks |
| `mutations` | `stages/mutations.log` (3956 B) | 0 | Pristine pass (exit 0) -> epoch-check mutation failed with exact predicted `session_eligible`/`session_observe`/`credits`/`last_seq` mismatches (exit 1) -> restored pass (exit 0) |
| Regression | `mise run test:rich-editor ::: verify:packages` (`.raven/reading-session-check.log:41-3533`) | 0 | 4096 Rust parity checks (debug+speed), 534 Darwin files / 0 native GPU refs in portable packages, `Editor.lean` (245 decls / 157 theorems), `editor.qnt` (8/8 named + 100 random replay + 1000-sample rust run), 115/115 rich-editor tests (debug+speed, `MTL_DEBUG_LAYER=1`, memory tracking) |

## Resolution of Prior Blocking Findings

1. **Pinned-painter teardown retention (`odin/rich_editor/window.odin:733-752`)**: Resolved. `.Painter` is cleared from `h.up` only when `rp.painter_destroy(&h.painter) == .None`, and `gtext.painter_destroy(&h.tp)` executes only when `.Painter not_in h.up`. Verified by `session_pinned_teardown_retention` on Metal and the physical quarantine control in `stages/native.log`.
2. **Pin-settlement damage acknowledgement (`odin/rich_editor/window.odin:487-527`)**: Resolved. `drain_slots` now passes `settled_ok` (requiring both GPU completion and `rp.submit`/`rp.complete` success) to `frame_finished(h.panel, gen, settled_ok)` and `session_on_retire`, and marks `h.leaked = true` if `rp.complete` fails. Verified by `session_drain_pin_damage` on Metal.
3. **Residual resources and inconsistent GPU counters (`odin/rich_editor/window.odin:163-174`, `odin/rich_editor/reading_session.odin:329-341`)**: Resolved. `run_window_impl` treats any `h.up != {}` as `h.leaked = true` (quarantining `Host` and keeping the panel pinned) and snapshots `sess.up_remaining`. `session_finish` marks `Unsafe` (`safe = false`) on `sess.up_remaining`, `result.gpu.finished != result.gpu.submitted`, or `u64(result.gpu.completed) + u64(result.gpu.failed) != u64(result.gpu.finished)`. Verified by `session_finish_unsafe_counters`.
4. **Reentrant `host_focus` under `h.busy` (`odin/rich_editor/window.odin:386-408`)**: Resolved. When `h.session != nil && h.busy && !h.session.state.closed && !h.session.frozen`, `host_focus` latches `.Interrupted`, calls `fail(h, .Closed)`, and returns without calling `resample(h)`, matching `host_resize`. Verified by `session_reentrant_focus_resize`.
5. **Public API boundary (`odin/rich_editor/{reading_session,reading,window}.odin`)**: Resolved. `Host`, `Host_Slot`, `Up_Item`, `run_window_impl`, `invoke_reading_key`, `session_service`, `session_expired`, `session_finish`, `session_args_check`, `session_stop`, `session_ticket_equal`, and `session_eligible` are `@(private)`. No Metal handles, GPU resources, or mutable `Host` internals are exposed publicly.
6. **Post-handler liveness revalidation and duplicate display wake (`odin/rich_editor/reading_session.odin:570-585`, `odin/rich_editor/window.odin:798-808`)**: Resolved. After `invoke_reading_key`, `session_service` revalidates host/window/panel liveness and pin state before demanding display and suppresses redundant `window.request_display` when `w.dirty || w.deferred_display` is already queued; `service_tick` applies the same queued/waiting suppression for finite sessions while preserving the `h.session == nil` path unchanged.
7. **Test coverage and replay error-counter fidelity (`odin/rich_editor/{reading_test,reading_session_test}.odin`, `tests/reading_session/{session.qnt,replay/main.odin,check.py}`)**: Resolved.
   - `reader_key_map_full` covers Shift-Space, repeat-allowed and non-repeat keys, `.Control`/`.Option`/`.Command` rejection, and non-`.Down` rejection.
   - `reading_session_test.odin` adds and runs in `VECTOR_TESTS`: `session_timer_and_input_suppression`, `session_allocator_failure`, `session_preflight_busy_nested` (including literal nested `Reading_Handler` reentrancy), `session_finish_unsafe_counters`, `session_reentrant_focus_resize`, `session_pinned_teardown_retention`, and `session_drain_pin_damage`.
   - `session.qnt` (`doRetireErr`, `inv_retired`, `failedOlderSlotTest`) and `replay/main.odin` (`apply_retire`) now match Gekko's `gpu_record` accounting (incrementing `finished` and `failedCnt`, advancing `submitted` for encoded slots, and incrementing `completed` only on success).

## Scope and Workspace Check

- `git status` confirms all modified files are confined to `odin/rich_editor` and `tests/reading_session`; no vendor, workflow, or dependency edits and no commits or pushes were made.
- Minor non-blocking note: `reader_key_map_full` asserts that key codes `123`, `115`, and `119` decode on non-repeat and fail on repeat without also asserting their specific enum tags (`.Previous`, `.First`, `.Last`), though `reading.odin:23-26` maps them directly. Not a blocker.
