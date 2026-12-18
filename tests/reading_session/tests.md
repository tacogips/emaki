# Finite reading sessions — independent test record

Independent test run for the implement step's fixes to the two blocking
review findings in `review.md` (capacity-pressure `.Waiting` deadlock;
missing close on latched `sess.state.failed`), against
`.riela/workflows/reading-session/README.md` in full. All verification
ran in the foreground in this sandbox. No check was weakened, edited
away, or narrowed to pass. This file supersedes the previous test
record for earlier commits.

Final exit status of the official harness invocation: **1** (manifest
withheld). The sandbox cannot write Raven home, so the official
`check.py` fails in `prepare_evidence` before any stage runs (command
1). Per the README verification-execution rule, the full official gate
with native windows is the verify command node's job and was not
claimed here. Device-free stage results below come from the harness's
own stage code with only the evidence directory redirected under the
sandbox `TMPDIR` private run dir (driver `run_stages.py`, see command
notes); no stage, check, timeout, or manifest logic was altered.

Tested code: `7935cfc` plus the implement working tree at run start;
HEAD moved during the run when that tree was committed as `99edac5`.
`git diff HEAD` over `odin/rich_editor`, `tests/reading_session/check.py`,
and `tests/reading_session/implementation.md` is empty, so the tested
files are identical at HEAD. The only remaining working-tree change is
the reviewer's `review.md`, untouched by this run.

All logs are complete (process ran to terminal exit) under
(`$TMPDIR/reading-session-test/` below).

## Commands run and results (foreground)

| # | Command | Exit | Result | Complete log |
| --- | --- | ---: | --- | --- |
| 1 | `mise exec -- python -B tests/reading_session/check.py` (official) | 1 | `PermissionError` creating fresh evidence under Raven home (`reading-session.2j0jfrz4`) in `prepare_evidence`; no stage ran; manifest withheld | `official-check.log` |
| 2 | 5 new review-oracle tests (`session_service_waiting_wakeup`, `session_host_draw_busy_deferred`, `session_service_failed_requests_close`, `session_post_handler_waiting_wakeup`, `session_post_handler_pin_loss_close`), `-vet -debug`, memory tracking, names via `ODIN_TEST_NAMES` | 0 | 5/5 passed | `review-oracles.log` |
| 3 | Sensitivity control: same 5 tests in a `snapshot_odin` mirror with `window.odin`/`reading_session.odin` restored to pre-fix `7935cfc` | 1 (expected) | 5/5 failed with the exact blocked behaviours (`frame_deferral` stuck `Waiting`, 0 displays, `frames.deferred` unset, `win.stopped=false`, `reason=None`) — oracles are not vacuous | `old-oracle.log` |
| 4 | Stage code (evidence redirected): `lean`, `vectors` | 1 | lean ok (144 decls / 47 theorems, standard axioms only); Vectors.lean ok (170/69); Odin vectors 25/27 — the 2 failures are sandbox-only `gt.init … Unavailable` (`session_drain_pin_damage`, `session_pinned_teardown_retention`) | `stages-lean-vectors.log`, `harness-a/evidence/stages/{lean,vectors}.log` |
| 5 | Stage code: `quint`, `replay` | 0 | Typecheck ok; 15/15 named `--backend rust` tests (seed 12345), 15 traces; named+tamper replay clean; 100 random traces pass, `leaks=0 bad_frees=0` | `stages-quint-replay.log`, `harness-b/evidence/stages/{quint,replay}.log` |
| 6 | Stage code: `consumer`, `mutations` (first attempt) | 1 | consumer ok; mutations pristine control never compiled — sandbox/mise-shim defect in the redirected mirror cwd only (command 7) | `stages-consumer-mutations.log`, `harness-c/evidence/stages/{consumer,mutations}.log` |
| 7 | Stage code: `mutations` rerun with the absolute Odin binary dir prepended to `PATH` (driver environment only; repo check unchanged) | 0 | Pristine pass → epoch mutant fails with exact predicted mismatches (`session_eligible`, `session_observe`, `credits`, `last_seq`) → restored pass | `stages-mutations2.log`, `harness-c2/evidence/stages/mutations.log` |
| 8 | `python3 -B -m unittest discover -s tests/reading_session -p test_*evidence.py` (native stage's evidence unit tests) | 0 | 10/10 passed | `evidence-units.log` |
| 9 | Stage code: `debug` (full `odin/rich_editor` suite, `-vet -debug`, `MTL_DEBUG_LAYER=1`, memory tracking) | 1 | 125 tests: 111 pass; all 14 failures are sandbox `gt.init … Unavailable` (12 pre-existing GPU + 2 session GPU); zero non-GPU `ERROR` lines | `stages-debug.log`, `harness-d/evidence/stages/debug.log` |
| 10 | Stage code: `speed` (same suite, `-o:speed`) | 1 | Identical split: 125 tests, 111 pass, same 14 GPU-only failures; zero non-GPU `ERROR` lines | `stages-speed.log`, `harness-e/evidence/stages/speed.log` |

Native Darwin/Metal window launch was not attempted in this sandbox
(README verification-execution rule; LaunchServices launch is refused
here in any case, as recorded in the previous test record). No
manifest is claimed.

## Audit notes

- Finding 1 fix present as claimed: queued is
  `(dirty && frame_deferral != .Waiting) || deferred_display` in both
  `service_tick` (`window.odin`) and the post-handler path
  (`reading_session.odin`), checked *before* `display_wake`, so a
  suppressed wake cannot consume `frames.deferred`. Finite-session
  `h.busy` deferral in `host_draw` sets `frames.deferred = true` only
  when `h.session != nil`; the ordinary-reader branch of `service_tick`
  and the ordinary busy contrast in `session_host_draw_busy_deferred`
  are unchanged. All confirmed by commands 2–4 and 9–10.
- Finding 2 fix present as claimed: `session_service` calls
  `window.request_close(w)` when `!w.stopped` on the
  `h.failed || sess.state.failed` entry, post-`resample` failure,
  `session_key_done` exhaustion, and post-handler liveness returns.
  The post-`resample` close skips the `sess.frozen` case; `frozen`
  entry returns immediately at the top of `session_service`, so a
  frozen failure still reaches the entry close on the first unfrozen
  tick. Confirmed by commands 2–3.
- `VECTOR_TESTS` in `check.py` gained exactly the five new test names
  (command 4 ran 27 vector tests: previous 22 + new 5, no removals).
- Commands 6→7 defect was in this run's redirected driver environment
  (mise shim has no version/trusted config for the mirror cwd inside
  the sandbox), not in the repository check. It was fixed in the
  driver invocation only; `check.py` was not edited or weakened.
- Lean/Quint/replay inputs are unchanged by this fix (pure
  `Session_*` transitions untouched); stages nevertheless rerun green
  in commands 4–5.

## Pending (requires the verify command node)

1. Official `mise exec -- python -B tests/reading_session/check.py`
   with fresh Raven-home evidence to completion, including the
   device-bound GPU completions in `vectors`/`debug`/`speed` (the 14
   sandbox failures above), the real Darwin/Metal `native` scenarios,
   and the pinned-painter quarantine control.
2. Publication of `manifest.json` under Raven-home
   `READING_SESSION_EVIDENCE` — correctly withheld by every run here.
