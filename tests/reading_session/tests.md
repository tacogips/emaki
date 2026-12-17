# Finite reading sessions — independent test record

Independent verification of the review fixes in
`tests/reading_session/implementation.md` against the blocking findings in
`tests/reading_session/review.md`. Tests were run in the foreground from
the repository root. No check was weakened, skipped by editing, or
narrowed to pass: unavailable Metal/native stages are recorded as
failures below, exactly as `check.py` records them. No production or test
defect requiring a fix was found in this run, so no test was changed.

Final exit status of the full harness: **1** (manifest withheld).
Complete log: `.raven/reading-session-testrun-20261218025238.log`
(evidence under `.raven/reading-session-test-20261218025238/`).

## Environment constraint (decisive)

This session's shell is sandboxed. Inside it:

- `gt.init` fails with `no Metal device available` / `Unavailable` for
  every GPU test, including the 12 pre-existing GPU tests. A standalone
  probe of `session_pinned_teardown_retention` reproduced this in
  `.raven/reading-session-test-probe.log` (exit 1).
- LaunchServices cannot open the activation helper app
  (`kLSNoExecutableErr`, `NSOSStatusErrorDomain Code=-10827`).
- Unsandboxed execution was refused by the tooling
  (`unsandboxed execution requires human approval, but approval prompts
  are disabled`; probe log `.raven/reading-session-test-probe-unsandboxed.log`
  was not created because the call was denied before running), so a
  device run was not obtainable here.

Scratch for isolated runs used private directories created with
`mktemp -d` under the sandbox `TMPDIR` run root (the checkout-specific
build root from `python3 -B scripts/odin_paths.py` is not writable from
the sandbox; `check.py` falls back to `TMPDIR` the same way), with
`TMPDIR`/`TMP`/`TEMP` pointed at that run directory and removed after
the run. Prior evidence directories were preserved.

## Code audit against review findings 1–7

| Finding | Verdict in this run |
| --- | --- |
| 1. Pinned painter retains `.Painter`/`.Text_Painter` | Present in `window.odin` `host_close`: `.Painter` cleared only on `rp.painter_destroy(...) == .None`; text painter destroyed only when `.Painter not_in h.up`. Device test pending (see below). |
| 2. `frame_finished(..., settled_ok)` + leaked on `rp.complete` failure | Present in `drain_slots` (`frame_finished(h.panel, gen, settled_ok)`, `h.leaked = true` on `rp.complete` failure). Device test pending. |
| 3. Residual `h.up` snapshotted/up_remaining; inconsistent Gekko counters `Unsafe` | Present in `run_window_impl` (`h.up != {}` marks leaked, snapshots `sess.up_remaining`) and `session_finish` (widened `u64` compare). Device-free test `session_finish_unsafe_counters` passes. |
| 4. Busy finite `host_focus` latches `Interrupted`, no resample | Present in `host_focus`, mirroring `host_resize`. `session_reentrant_focus_resize` passes. |
| 5. Nine internal procedures now `@(private)` | Present: `session_service`, `session_expired`, `session_finish`, `session_args_check`, `session_stop`, `session_ticket_equal`, `session_eligible` (`reading_session.odin`); `invoke_reading_key` (`reading.odin`); `run_window_impl` (`window.odin`). Consumer builds with `-vet` (below). |
| 6. Post-handler liveness revalidation; duplicate display suppression | Present in `session_service` (revalidates `h.failed`, `sess.frozen`, `h.win != w`, `w.stopped`, `w.phase`, `h.panel` ready/adapters; skips queued display) and in `service_tick` (finite-session queued/waiting suppression). Visual/native confirmation pending device run. |
| 7. Missing tests; replay/Quint error-counter fidelity | `reader_key_map_full` (Shift-Space, repeats, Control/Option/Command rejection) and the seven new `reading_session_test.odin` tests exist and are wired into `VECTOR_TESTS`. `doRetireErr`/`apply_retire(false)` no longer increment `completed` on error and advance `submitted`. Quint 15/15 and replay pass below. `session_pinned_teardown_retention` and `session_drain_pin_damage` compile and fail only at `gt.init` device acquisition in this sandbox; their assertions were inspected against `host_close`/`drain_slots` and no defect was found. |

## Commands run and results (foreground)

| # | Command | Exit | Result | Log |
| --- | --- | ---: | --- | --- |
| 1 | `mise run build:port-raven` | 0 | `.raven/raven` built | `.raven/reading-session-test-build-raven-20261218025238.log` |
| 2 | `mise exec -- python -B tests/reading_session/check.py` (`READING_SESSION_EVIDENCE=.raven/reading-session-test-20261218025238`) | 1 | lean ok, quint ok, replay ok, consumer ok, mutations ok; vectors/debug/speed/native FAIL for sandbox-device reasons only (detail below); `manifest.json` withheld | `.raven/reading-session-testrun-20261218025238.log`, `.raven/reading-session-test-20261218025238/stages/*.log` |
| 3 | `mise run test:rich-editor ::: verify:packages` | 1 | Stops at `parity:rich-editor` (GPU oracle): `gputest.init: no Metal device available`, capture binary panics/SIGTRAP. No rich-editor test executed in this combined run. | `.raven/reading-session-test-regression-20261218025238.log` |
| 4 | `mise run verify:packages` (alone) | 0 | 534 Darwin files checked, 0 native GPU refs in portable packages | `.raven/reading-session-test-verify-packages-20261218025238.log` |
| 5 | Device-free vector subset: `odin test odin/rich_editor -vet` with `ODIN_TEST_NAMES` = the 7 `session_vectors_*` tests + `reader_keys_and_damage`, `reader_contents_keys`, `reader_key_map_full`, `session_finish_unsafe_counters`, `session_preflight_busy_nested`, `session_allocator_failure`, `session_timer_and_input_suppression`, `session_reentrant_focus_resize` (debug, memory tracking) | 0 | `Finished 15 tests … All tests were successful` | `.raven/reading-session-test-vectors15-20261218025238.log` |
| 6 | Editor device-free substeps from `test:rich-editor`: `raven lean prove Editor.lean`; `raven quint check editor.qnt`; `quint test editor.qnt --match '_run$' --backend rust`; `odin test odin/rich_editor/replay`; `odin run odin/rich_editor/replay … ime-copy.json` | 0 | Lean 245 decls/157 theorems (standard axioms only); quint check ok, 8/8 named tests; replay 2/2 tests; IME replay `leaks=0 bad_frees=0` | `.raven/reading-session-test-editor-substeps-20261218025238.log` |
| 7 | `odin build tests/reading_session/native -vet -define:EMAKI_TRACE_READING=true -define:EMAKI_READER_PIN_CONTROL=false|true` | 0 / 0 | Native app compiles in both pin-control modes (execution is the pending device step) | `.raven/reading-session-test-native-build-20261218025238.log` |
| 8 | GPU probe: `odin test … -define:ODIN_TEST_NAMES=rich_editor.session_pinned_teardown_retention` (sandboxed; unsandboxed retry denied by tooling) | 1 | Fails only at `gt.init … Unavailable` (`no Metal device available`) | `.raven/reading-session-test-probe.log` |

### `check.py` stage detail (this run's evidence)

| Stage | Exit | Evidence |
| --- | ---: | --- |
| lean | 0 | `Session.lean`: 144 declarations, 47 theorems, standard axioms only |
| vectors | 1 | Lean part ok (170/69). Odin part: 17 tests, 15 pass; `session_pinned_teardown_retention` and `session_drain_pin_damage` fail only at `gt.init … Unavailable` (`no Metal device available`) |
| quint | 0 | Typecheck ok; 15/15 named `--backend rust` tests (seed 12345), all traces present |
| replay | 0 | Named ITF traces replay clean; tamper controls pass (`abandonWake` step 5, `newestFirst` step 8 rejected/restored); 100 random traces pass, `leaks=0 bad_frees=0` |
| debug | 1 | 115 tests: 101 pass; 14 fail solely `gt.init … Unavailable` (12 pre-existing GPU tests + the 2 new GPU tests) |
| speed | 1 | Same 101/115 split, same sole cause |
| consumer | 0 | External consumer builds with `-vet` and runs (nil-panel `Invalid`/safe refusal) |
| native | 1 | `test_native_evidence.py` 7/7 ok; `EmakiReader` (pin control off) builds ok; launch via Focus.app failed in sandbox (`/usr/bin/open` exit 1, `kLSNoExecutableErr -10827`). Quarantine (pin-control-on) mirror run not reached. |
| mutations | 0 | Pristine pass → epoch-check mutant fails with the exact predicted mismatches (`session_eligible`, `session_observe`, `credits`, `last_seq`) → restored pass |

## Pending (requires a Metal/window-capable foreground run)

These were **not** verified in this sandbox and must not be claimed:

1. `mise exec -- python -B tests/reading_session/check.py` to completion,
   including the device-bound `vectors`/`debug`/`speed` GPU tests (in
   particular `session_pinned_teardown_retention` and
   `session_drain_pin_damage`), the real Darwin/Metal native scenarios,
   and the physical pinned-painter quarantine control (whose
   `check.py` anchor matches the `== .None` teardown form and whose
   mirror build is compile-checked by command 7 above).
2. `mise run test:rich-editor ::: verify:packages` to completion
   (blocked here at the GPU parity oracle before any rich-editor test;
   `verify:packages` alone passes, command 4).
3. Publication of a fresh `manifest.json` under
   `READING_SESSION_EVIDENCE`. `check.py` correctly withheld it on
   failure here. Pre-existing evidence directories under `.raven/`
   belong to earlier code versions audited before these fixes and are
   not evidence for the current working tree.

## Tree state

No tracked file was changed by this test run, and no test defect was
found device-free, so no test was edited or weakened. The working tree
still contains only the implementer's changes
(`odin/rich_editor/{reading,reading_session,window,reading_session_test,reading_test}.odin`,
`tests/reading_session/{check.py,session.qnt,replay/main.odin}`) plus
untracked `implementation.md`/`review.md` and this `tests.md`. Evidence
logs live under `.raven/` as listed above.
