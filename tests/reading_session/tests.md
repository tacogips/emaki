# Finite reading sessions — independent test record

Independent test run for the implement step's two claimed fixes (the
`mutations` mirror crash and the native focus/resize failures), against
`.riela/workflows/reading-session/README.md` in full. All verification
ran in the foreground in this sandbox. No check was weakened, edited
away, or narrowed to pass. This file supersedes the previous test
record for earlier commits.

Final exit status of the harness run: **1** (manifest withheld).
The diagnostic logs and the temporary runner were archived under
`sandbox-diagnostics.j1cfsup9` in this checkout's Raven home. The sandbox
run cannot authorize a merge. Only the command node can publish the full
verification manifest.

Tested code: `3b24ceb` for every tested file. HEAD moved during the run
(`31bf7c7` → `4a5067a` → `3b24ceb` → merge `b43168e`); `1454775`/
`b43168e` touch only `.riela/workflows/*/verify.py` and
`scripts/raven_workflow.py`, so the tested files are identical at HEAD.
The tracked tree is clean; no production or test file was changed by
this run (see the defect note — its fix landed concurrently as
`3b24ceb`).

## Sandbox evidence constraint (decisive for how the harness ran)

- `.raven/` and Raven home
  (the configured external build directory) are
  read-only for this sandbox's shell. The committed harness (since
  `4a5067a`) requires a fresh `READING_SESSION_EVIDENCE` under Raven
  home; the official invocation therefore fails in `prepare_evidence`
  with `ValueError: READING_SESSION_EVIDENCE must be fresh under Raven
  home` (`reading-session-testrun-20261218054717.log`, exit 1).
- Unsandboxed execution was refused by the tooling (`unsandboxed
  execution requires human approval, but approval prompts are
  disabled`), so a Raven-home evidence run was not obtainable here.
- The stage results below come from the harness's own stage code with
  only `prepare_evidence` replaced (archived runner
  `run_reading_session_harness_redirected.py`): evidence went to a
  fresh `mkdtemp` dir under the workspace root. No stage, check,
  timeout, or manifest logic was altered. A first redirected run
  crashed `quint`/`native` with `ModuleNotFoundError` because the
  driver lacked `tests/reading_session` on `sys.path` (its own defect,
  fixed in the driver, not in the repo); the rerun below is the
  recorded one. Nothing here is claimed as Raven-home evidence, and no
  manifest is claimed.

## Defect found and fixed (not weakened)

First full run (HEAD `31bf7c7`, evidence since removed, complete log
`reading-session-testrun-20261218054306.log`, exit 1): lean/quint/replay
ok, but vectors/debug/speed/consumer/mutations all failed to compile
with one error:

```
odin/rich_editor/reading_trace.odin(6:8) Error: 'NS' declared but not used
	import NS "core:sys/darwin/Foundation"
```

`NS` was referenced only inside `when TRACE_READING`
(`trace_focus_loss`), so every untraced `-vet` build failed — vectors,
debug, speed, consumer, and the mutation control included. (The
traced native build was unaffected, which is how this passed the
implementer's native-focused checks.) Odin forbids `import` inside a
`when` statement (verified by experiment). The concurrent reconciler
fixed it as `3b24ceb` by moving `trace_focus_loss` into
`window.odin`, where the Foundation/intrinsics imports are used in
both configurations. Verified here after that commit: consumer and
native build with `-vet` in both trace modes (command 4 below), and
the mutations stage passes through the snapshot mirror.

## Commands run and results (foreground)

| # | Command | Exit | Result | Log |
| --- | --- | ---: | --- | --- |
| 1 | `odin build vendor/raven/cli -out:<workspace probe>` (existing `.raven/raven` reused for the harness; `vendor/raven` unchanged since `8e1990b`) | 0 | Raven builds from current source | `reading-session-test-build-raven-20261218054306.log` |
| 2 | `mise exec -- python -B tests/reading_session/check.py` at `31bf7c7` | 1 | NS-unused-import compile defect above (5 stages), native LaunchServices, manifest withheld | `reading-session-testrun-20261218054306.log` |
| 3 | Official `check.py` at `4a5067a`/`3b24ceb` with Raven-home evidence | 1 | Refused at `prepare_evidence` (sandbox cannot write Raven home); unsandboxed retry denied by tooling | `reading-session-testrun-20261218054717.log` |
| 4 | Targeted builds: consumer `-vet`, native `-vet` with `EMAKI_TRACE_READING=true/false` and pin control on/off | 0 | All build; consumer runs, all rejections pass | `reading-session-test-consumer2-20261218054802.log`, `reading-session-test-native2-20261218054802.log` |
| 5 | `mise exec -- python -B tests/reading_session/check.py` stage code, evidence redirected to fresh workspace dir (see constraint) | 1 | lean/quint/replay/consumer/mutations ok; vectors/debug/speed/native fail for sandbox-device reasons only; manifest withheld | `reading-session-testrun-20261218054802.log`, `reading-session.0fm8stt5/stages/*.log` |
| 6 | `python3 -B -m unittest discover -p test_run_evidence.py` and `-p test_native_evidence.py` | 0 | 2/2 open-evidence tests; 8/8 native-evidence tests (the harness's `test_*evidence.py` pattern runs all 10) | `reading-session-test-runevidence-20261218054802.log` |
| 7 | `mise run verify:packages` | 1 | Sandbox-only failure: first sub-check passes ("Darwin imports checked in 534 production files"), then `deps.py` cannot create its temp dir under read-only `.raven/` (`PermissionError`) | `reading-session-test-verify-packages-20261218054802.log` |

### Harness stage detail (run 5, HEAD `3b24ceb`)

| Stage | Exit | Evidence |
| --- | ---: | --- |
| lean | 0 | `Session.lean`: 144 declarations, 47 theorems, standard axioms only |
| vectors | 1 | Lean part ok (170/69). Odin part: 22 tests, 20 pass; `session_drain_pin_damage` and `session_pinned_teardown_retention` fail only at `gt.init … Unavailable` (`no Metal device available` in this sandbox) |
| quint | 0 | Typecheck ok; 15/15 named `--backend rust` tests (seed 12345), 15 named traces |
| replay | 0 | 15 named ITF traces replay clean (incl. tamper controls), 100 random traces pass, `leaks=0 bad_frees=0` |
| debug | 1 | 120 tests: 106 pass; 14 fail solely `gt.init … Unavailable` (12 pre-existing GPU tests + the 2 session GPU tests), no other errors |
| speed | 1 | Same 106/120 split, same sole cause |
| consumer | 0 | External consumer builds with `-vet` and runs (all rejections pass) |
| native | 1 | Evidence unit tests 10/10 ok; `EmakiReader` (trace on, pin control off) builds ok; launch via Focus.app failed in sandbox (`/usr/bin/open` exit 1, `kLSNoExecutableErr -10827`). Quarantine mirror run not reached. Real Darwin/Metal behaviour — including the new latch expectations (`handler_error`, `service_timeout`, `close_native`) and `FOCUS_LOST` rejection — is therefore **not** verified here |
| mutations | 0 | Pristine pass → epoch-check mutant fails with the exact predicted mismatches (`session_eligible`, `session_observe`, `credits`, `last_seq`) → restored pass. Confirms the `snapshot_odin` mirror fix for the dangling `odin/gekko` symlink in this sandbox |

## Audit notes

- The implement payload describes the service "re-promoting activation
  (`activate` + `makeKeyAndOrderFront:`)". The committed code does not
  do this: `cmd grep` finds no `makeKeyAndOrderFront` in
  `odin/rich_editor`, and `session_service` (`reading_session.odin`)
  only re-syncs `seen_active` from Gekko's published
  `focus.effective`, otherwise waits with the deadline running. That
  matches the README's Focus ownership section (Gekko owns initial
  activation; never promote from timer/service/callbacks). The payload
  text is superseded by `962a3fd`+README; the code follows the README.
- Handler-vs-busy separation is present as claimed: `invoke_reading_key`
  marks `Host.in_handler` (`reading.odin`); `host_focus`/`host_resize`
  (`window.odin`) latch `.Interrupted` only in-handler, record first
  activation while busy, defer busy resize by invalidating the epoch,
  and still interrupt on post-activation focus loss. The
  `session_reentrant_focus_resize` vector test passes in both vector
  and full-suite runs above (device-free). `LATCH cause/site` tracing
  is present (`reading_trace.odin`, `session_latch_at` sites).
- The `mutations` mirror now goes through `scripts/odin_snapshot.py`
  (shared Gekko checkout via the relative `odin/gekko` alias, private
  copies elsewhere); the passing mutations stage and the native
  quarantine mirror share that helper. The quarantine (pin-control-on)
  native run itself was not reached in this sandbox.
- Prior native evidence at `962a3fd` (`.raven/native-focus…/native.log`)
  still shows the real-device failures this step cannot reproduce or
  refute here: resize interrupted via `focus_loss`, and
  handler-error/early-close windows timing out with `key=false`.
  Those remain open until a device run says otherwise; nothing in this
  sandbox run changes that status.

## Pending (requires an unsandboxed, Metal/window-capable run)

1. Official `mise exec -- python -B tests/reading_session/check.py`
   with fresh Raven-home evidence to completion, including the
   device-bound `vectors`/`debug`/`speed` GPU completions
   (`session_pinned_teardown_retention`, `session_drain_pin_damage`),
   the real Darwin/Metal `native` scenarios with their latch/FOCUS_LOST
   expectations, and the pinned-painter quarantine control.
2. `mise run verify:packages` to completion (blocked here only by the
   read-only `.raven/` temp dir; command 7).
3. Publication of `manifest.json` under Raven-home
   `READING_SESSION_EVIDENCE` — correctly withheld by every run here.

## Coordinator native check on 3b24ceb

A separate real AppKit run with Metal validation completed all six
scenarios. The resize completed three presentations. The handler,
deadline and native-close cases emitted their distinct expected latch
sites. No focus loss occurred on this run. A separate process exercised
the pinned painter and correctly refused destruction and retry. Both
exited successfully. The earlier loss at 962a3fd remains unexplained.

Evidence is in `native-focus.M3t8VIaO/stages/native.log` under this
checkout's Raven home. This focused check does not replace the full
workflow verification.
