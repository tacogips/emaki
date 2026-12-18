# Independent verification — test node, 2026-12-18 (session 17, after editor-binary retry)

**Not approved.** This sandbox still has no usable Metal device or
AVFoundation writer (`gt.init: Unavailable`, `startWriting`), so the
integrated checker stops at the debug GPU stage and no manifest was
published. This section audits the implement node's fix for the sole
verify failure `missing linked binary for audit: editor-editor-false`
(`.raven/video-pass-check.log`, exit 1, post-build `deps` pass) and
reruns the tests reachable here. No test defect reachable in this
environment was found and no check was weakened; the full linked
audit over all six kept editor binaries and native Metal readback
remain for the unsandboxed verify node.

Editor-binary fix audit (source, no defect found):
[`gates.py`](gates.py#L296)
`verify()` now runs the editor stage a second time with
`counters=False`, producing `editor-editor-false` next to the existing
counters-on `editor-editor-true` at `:296`. Together with the
debug/speed loops at `:285-288` (`debug-editor-true/false`,
`speed-editor-true/false`), all six names in the unchanged
`dependencies(require_linked=True)` audit list at `:244-246` are now
produced before that audit runs at `:305`. The audit itself is
unchanged: a missing binary is still a hard `ValueError`, and
`test_check.py:380` still pins that failure mode.
[`test_check.py`](test_check.py#L393)
adds `test_verify_runs_editor_stage_in_both_counter_modes`, which
mocks the stage runners and asserts the editor stage is invoked with
both counter modes. Independently corroborated here (not via that
mock): a name probe driving the real `Suite.tests` naming gives
`editor-editor-true`/`editor-editor-false` for counters on/off, and
enumerating every `(stage, package, counters)` combination `verify()`
runs covers all six audit names with none missing
(`.raven/vp-test17/name-probe.log`, exit 0). The earlier counters fix
audited in session 16 (`decoded_test.odin:301-314` cumulative
`input_retained`/`input_released` +1/+1 on trial 10) is retained
unchanged. No production code changed.

Fresh evidence this session (all foreground to terminal exit, complete
logs under `.raven/vp-test17/`; `ODIN_BUILD_ROOT` pointed at a private
run directory under the session temp root,
`$TMPDIR/odin-root-test17`):

- Independent unit tests: `test_check.py` 29 tests OK, exit 0
  (`.raven/vp-test17/unit.log`), including the new editor-modes test.
- Boundary: `check.py` without `EMAKI_VIDEO_PASS_EVIDENCE` exits 1
  with `evidence destination must be an absolute path`
  (`.raven/vp-test17/boundary.log`).
- Name probe (above): exit 0 (`.raven/vp-test17/name-probe.log`).
- `mise run build:port-raven`: exit 0 (`.raven/vp-test17/build-raven.log`).
- Integrated `check.py` (fresh absolute empty evidence
  `.raven/video-pass-test17.m5QaJDGW/`): exit 1
  (`.raven/vp-test17/check.log`). Stages `lean` (4 proofs, axiom
  audit ok), `vectors` (18/18 in `-debug` and `-o:speed`), `quint`/
  `replay` (5 + 17 directed, seeded 17/83/211 × 100, `leaks=0
  bad_frees=0`), and `deps` (raw-Metal audit, editor object build,
  closures, `verify_deps.py` PASS 9, `test_check.py` 29 OK) exit 0.
  The `debug` stage passes decisions 18/18 (counters off) and fails
  only at GPU fixtures in `video_pass` counters-off: 5 of 8 pass,
  `composer_tombstone_counters_and_faults` and
  `ordered_fallback_and_command_disposition` with `gt.init:
  Unavailable`, `decoded_opposite_slots_and_late_failure` with
  `startWriting` (`debug.log`, exit 1). The counters-on, `speed`,
  `native`, `mutations`, and both `editor` stages are not reached, so
  `editor-editor-false` is not produced in this sandbox run and the
  post-build linked audit is not reached. No `manifest.json` exists.
- Independent CPU subset: the 4 geometry tests plus
  `composer_off_main_refused`, 5/5 in both `-debug` and `-o:speed`
  with counters on, exit 0 (`.raven/vp-test17/cpu.log`).
- Compile-clean (vet/strict/warnings-as-errors, `-keep-executable`
  retained) then stop only at sandbox fixtures, exit 1:
  `video_pass/editor` debug counters-off fails 3/3 at fixtures
  (`.raven/vp-test17/editor.log`). `otool -L` via `gates.linked_bad`
  is empty (`bad= []`) on the kept integrated `debug-video_pass-false`
  and editor counters-off binaries (`.raven/vp-test17/otool.log`,
  exit 0); the other four audit binaries require the verify node.
- Focused non-inline `rich_paint.ordered_clipped_text_retains_pins_until_terminal`
  1/1, exit 0 (`.raven/vp-test17/rp-ordered.log`).
- Unchanged `mise run verify:video-region`: exit 1 at debug; 3 of 7
  tests fail at `gt.init: Unavailable`
  (`.raven/vp-test17/region.log`, `.raven/video-region-workflow.log`,
  `.raven/video-region.b4i7jubo/debug.log`).
- Unchanged `mise run test:rich-editor`: exit 1 at
  `parity:rich-editor`; pixel oracle panics at GPU fixture init
  (`SIGTRAP`) (`.raven/vp-test17/editor-regression.log`).
- Unchanged `mise run test:rich-paint`: exit 1 at the `-debug` Odin
  stage (`.raven/vp-test17/paint.log`, 441.68s). Prerequisites pass:
  rich-layout (93 + 93 and 6 + 6 tests). The `rich_paint` suite
  finishes 90 tests with 57 failures, every one
  `expected gt.init(&r.fixture) to be Ok, got Unavailable` (114
  occurrences = error + summary lines); the `-o:speed` run was not
  reached. `ordered_clipped_text_retains_pins_until_terminal` is not
  among the failures (corroborated by the focused run above).

Approval requires the unsandboxed verify node to rerun
`.riela/workflows/video-pass/verify.py` (integrated checker plus
`verify:video-region ::: test:rich-editor ::: test:rich-paint`) on the
editor-binary-fix tree and publish a fresh complete manifest matching
the current fingerprints, including the post-build linked audit over
`editor-editor-false` and native Metal readback of the corrected
counters-on expectations. This run publishes no manifest and
establishes no performance claim.

# Independent verification — test node, 2026-12-18 (session 16, after counters retry)

**Not approved.** This sandbox still has no usable Metal device or
AVFoundation writer (`gt.init: Unavailable`, `startWriting`), so the
integrated checker stops at the debug GPU stage and no manifest was
published. This section audits the implement node's counters-on fix
for verify evidence `video-pass.v32ut4x3` (debug stage,
`.raven/video-pass-check.log`, exit 1) and reruns the tests reachable
here. No test defect reachable in this environment was found and no
check was weakened; native Metal readback of the corrected
expectations remains for the unsandboxed verify node.

Counters-fix audit (source, no defect found):
[`decoded_test.odin`](decoded_test.odin#L301)
now expects exact cumulative deltas instead of equality with
pre-import baselines: trial 6 (imports nothing) expects
`input_retained`/`input_released`, `command_retained`/
`command_released`, and `draw_requests` all unchanged, while trial 10
(entry 0 imports Ready, then is cancelled when entry 1's stale stamp
fails) expects `input_retained`/`input_released` +1/+1 with command
counters and `draw_requests` unchanged (:301-314). The pre-body forged-item
block expects +2/+2 after both tickets are discarded, with command
counters and `draw_requests` unchanged, while retaining the immediate
post-rejection comparison against the post-import snapshot (:489-493).
Live balances (`used == 0`, `tickets_live == 0`) are still asserted
exactly, so the fix is stronger than the wrong equality, not weaker.
No production code changed.

Fresh evidence this session (all foreground to terminal exit, complete
logs under `.raven/vp-test16/`; `ODIN_BUILD_ROOT` pointed at a private
run directory under the session temp root,
`$TMPDIR/odin-root-test16`):

- Independent unit tests: `test_check.py` 28 tests OK, exit 0
  (`.raven/vp-test16/unit.log`).
- Boundary: `check.py` without `EMAKI_VIDEO_PASS_EVIDENCE` exits 1
  with `evidence destination must be an absolute path`
  (`.raven/vp-test16/boundary.log`).
- `mise run build:port-raven`: exit 0 (`.raven/vp-test16/build-raven.log`).
- Integrated `check.py` (fresh absolute empty evidence
  `.raven/video-pass-test16.5FKMuERB/`): exit 1
  (`.raven/vp-test16/check.log`). Stages `lean` (4 proofs, axiom
  audit ok), `vectors` (18/18 in `-debug` and `-o:speed`), `quint`/
  `replay` (5 + 17 directed, seeded 17/83/211 × 100, `leaks=0
  bad_frees=0`), and `deps` (raw-Metal audit, editor object build,
  closures, `verify_deps.py` PASS 9, `test_check.py` 28 OK) exit 0.
  The `debug` stage passes decisions 18/18 (counters off) and fails
  only at GPU fixtures in `video_pass` counters-off: 5 of 8 pass,
  `composer_tombstone_counters_and_faults` and
  `ordered_fallback_and_command_disposition` with `gt.init:
  Unavailable`, `decoded_opposite_slots_and_late_failure` with
  `startWriting` (`debug.log`, exit 1). The counters-on runs are not
  reached, so the corrected assertions do not execute here. No
  `manifest.json` exists; `speed`/`native`/`mutations`/`editor`
  stages were not reached.
- Independent CPU subset: the 4 geometry tests plus
  `composer_off_main_refused`, 5/5 in both `-debug` and `-o:speed`
  with counters on, exit 0 (`.raven/vp-test16/cpu.log`).
- Compile-clean (vet/strict/warnings-as-errors, `-keep-executable`
  retained) then stop only at sandbox fixtures, exit 1:
  `video_pass.decoded_opposite_slots_and_late_failure` alone with
  counters on stops at `startWriting` (`decoded_test.odin:114`), and
  `video_pass/editor` debug counters-off fails 3/3 at fixtures
  (`.raven/vp-test16/decoded-editor.log`). `otool -L` on the kept
  CPU, decoded, editor, and integrated `debug-video_pass-false`
  binaries shows only platform allowlist libraries (same log).
- Unchanged `mise run verify:video-region`: exit 1 at debug; 3 of 7
  tests fail at `gt.init: Unavailable`
  (`.raven/vp-test16/region.log`, `.raven/video-region-workflow.log`,
  `.raven/video-region.fbabcuck/debug.log`).
- Unchanged `mise run test:rich-editor`: exit 1 at
  `parity:rich-editor`; pixel oracle panics at GPU fixture init
  (`SIGTRAP`) (`.raven/vp-test16/editor-regression.log`).
- Unchanged `mise run test:rich-paint`: exit 1 at the `-debug` Odin
  stage (`.raven/vp-test16/paint.log`, 419.50s). Prerequisites pass:
  rich-layout (93 + 93 and 6 + 6 tests). The `rich_paint` suite
  finishes 90 tests with 57 failures, every one
  `expected gt.init(&r.fixture) to be Ok, got Unavailable` (114
  occurrences = error + summary lines); the `-o:speed` run was not
  reached.

Approval requires the unsandboxed verify node to rerun
`.riela/workflows/video-pass/verify.py` (integrated checker plus
`verify:video-region ::: test:rich-editor ::: test:rich-paint`) on the
counters-fix tree and publish a fresh complete manifest matching the
current fingerprints, including native Metal readback of the corrected
counters-on expectations in `decoded_opposite_slots_and_late_failure`.
This run publishes no manifest and establishes no performance claim.

# Independent verification — test node, 2026-12-18 (session 15, after review round 2)

**Not approved.** This sandbox still has no usable Metal device or
AVFoundation writer (`gt.init: Unavailable`, `startWriting`), so the
integrated checker stops at the debug GPU stage and no manifest was
published. The last complete manifest
(`.raven/video-pass.szempuyw/manifest.json`, 05:31) predates the
round-2 edits (`gates.py` 06:38, `editor/movie.odin` 06:38,
`rich_paint/traversal_guard_test.odin` 06:39, `decoded_test.odin`
06:42), so its fingerprints no longer match the tree and it cannot
approve the current code (current fingerprint differs from that
manifest in 9 inputs, `.raven/vp-test15/fingerprint.log`). No test
defect reachable in this
environment was found and no check was weakened; the round-2 fixes
were audited in source and their CPU-reachable parts corroborated
below, while their GPU/Metal parts remain for the unsandboxed verify
node.

Round-2 audit (source, no defect found):

1. **Linked-library audit** (`gates.py:226,232-256,304`): `tests()`
   passes `-keep-executable`; `dependencies(require_linked=True)`
   raises `ValueError` on a missing kept binary; the editor object
   build passes `*FLAGS`; `verify()` calls the post-build pass with
   `require_linked=True`. `test_check.py:380` adds
   `test_dependencies_require_linked_fails_without_binaries` (28 tests
   total). Independently corroborated here: `otool -L` via
   `gates.linked_bad` is empty on the kept `video_pass`, editor, and
   `rich_paint` guard binaries (`.raven/vp-test15/otool.log`, exit 0).
   The integrated sandbox run cannot reach the post-build pass, so
   `otool -L` lines in the fresh `deps.log` remain a verify-node
   requirement.
2. **Stale layout** (`editor/movie.odin:117-127`): `movie_resolve`
   requires `layout == m.place.layout` and updates only
   `out.damage`. Trial 3 (`editor/movie_test.odin:208-241`) records
   `layout_gen` at reopen, asserts stale `g` rejected and
   `(layout_gen, gen)` resolves, then encodes with that pair. That
   trial sits behind sandbox fixture creation (`startWriting` at
   `movie_test.odin:129`), so its runtime behaviour is unverified
   here.
3. **Oracle gaps**: `Guard_Snap` (`traversal_guard_test.odin:78-119`)
   freshly re-reads cache bytes/entries, index length, live pages,
   shelf counts/cursors/`next_y`/regions, and `ledger_pins` around
   each Uncertain/Quarantine refusal, with a real second frame opened
   before `freeze_frame` refused by `prepare_panel`/`painter_trim`
   under both holds (`:178-207`, `:221-248`). `decoded_test.odin`
   trial 10 (`:286-303`) cancels a Ready entry 0 to `Vacant`
   (`used == 0`, `tickets_live == 0`) when entry 1's stale stamp
   fails import; the post-import block (`:430-488`) imports both
   tickets Ready outside any pass, then a forged item makes
   `vs.run_pass` return `.Stale` with the visitor never entered and
   every counter at its post-import value, discards restoring the
   pre-import baseline; the nested trial asserts
   `stage == .Import` exactly (`:514`). All three GPU scenarios stop
   at sandbox fixture creation here.

Fresh evidence this session (all foreground to terminal exit, complete
logs under `.raven/vp-test15/`; `ODIN_BUILD_ROOT` pointed at a private
run directory under the session temp root):

- Independent unit tests: `test_check.py` 28 tests OK, exit 0
  (`.raven/vp-test15/unit.log`), including the new `require_linked`
  failure test.
- Boundary: `check.py` without `EMAKI_VIDEO_PASS_EVIDENCE` exits 1
  with `evidence destination must be an absolute path`
  (`.raven/vp-test15/boundary.log`).
- Independent CPU subset: the 4 geometry tests plus
  `composer_off_main_refused`, 5/5 in both `-debug` and `-o:speed`
  with counters on, exit 0 (`.raven/vp-test15/cpu.log`); focused
  non-inline `rich_paint.ordered_clipped_text_retains_pins_until_terminal`
  1/1, exit 0 (`.raven/vp-test15/rp-ordered.log`).
- Compile-clean (vet/strict/warnings-as-errors, `-keep-executable`
  retained) then stop only at sandbox fixtures, exit 1:
  `video_pass` debug/counters-on 5 of 8 pass
  (`.raven/vp-test15/vp-rp.log`); `video_pass/editor` debug
  counters-off and speed counters-on, 3/3 fixture failures
  (`.raven/vp-test15/editor.log`); inline `rich_paint` guard +
  ordered tests fail at `rig_init gt.init: Unavailable`
  (`.raven/vp-test15/vp-rp.log`).
- Integrated `check.py` (fresh absolute empty evidence
  `.raven/video-pass-test15.Anqlsp3s/`): exit 1
  (`.raven/vp-test15/check.log`). Stages `lean` (4 proofs, axiom
  audit ok), `vectors` (18/18 debug+speed), `quint`/`replay`
  (5 + 17 directed, seeded 17/83/211 × 100, `leaks=0 bad_frees=0`),
  and `deps` (raw-Metal audit, editor object build, closures,
  `verify_deps.py` PASS 9, `test_check.py` 28 OK) exit 0. The `debug`
  stage passes decisions 18/18 and fails only at GPU fixtures:
  `video_pass` 5 of 8 (`gt.init: Unavailable` ×2, `startWriting` ×1,
  `debug.log` exit 1). No `manifest.json` exists; `speed`/`native`/
  `mutations`/`editor` stages were not reached.
- Unchanged `mise run verify:video-region`: exit 1 at debug; 3 of 7
  tests fail at `gt.init: Unavailable`
  (`.raven/vp-test15/region.log`, `.raven/video-region-workflow.log`,
  `.raven/video-region.ur736cz6/debug.log`).
- Unchanged `mise run test:rich-editor`: exit 1 at
  `parity:rich-editor`; pixel oracle panics at GPU fixture init
  (`SIGTRAP`) (`.raven/vp-test15/editor-regression.log`).
- Unchanged `mise run test:rich-paint`: exit 1 at the `-debug` Odin
  stage (`.raven/vp-test15/paint.log`, 394.04s). Prerequisites pass:
  rich-layout (93 + 93 and 6 + 6 tests). The `rich_paint` suite
  finishes 90 tests with 57 failures, every one
  `expected gt.init(&r.fixture) to be Ok, got Unavailable` (114
  occurrences = error + summary lines);
  `real_painter_trim_reentry_and_quarantine_thaw` is among those
  fixture failures, so its new `Guard_Snap` assertions
  remain unverified here, while
  `ordered_clipped_text_retains_pins_until_terminal` is not among
  them (its off-main `.Owner` lazy-rejection assertion passes in the
  non-inline suite, corroborated by the focused run above). The
  `-o:speed` run was not reached.

Approval requires the unsandboxed verify node to rerun
`.riela/workflows/video-pass/verify.py` (integrated checker with
`otool -L` recorded in `deps.log`, plus
`verify:video-region ::: test:rich-editor ::: test:rich-paint`) on
the round-2 tree and publish a fresh complete manifest matching the
current fingerprints. This run publishes no manifest and establishes
no performance claim.

# Independent verification — test node, 2026-12-18 (session 14, after verify attempt 9)

**Not approved.** This sandbox still has no usable Metal device or
AVFoundation writer (`gt.init: Unavailable`, `startWriting`; an escalated
unsandboxed probe of the already-built `video_pass` test binary was denied
because approval prompts are disabled, `.raven/vp-test14/escalated-probe.log`),
so the integrated checker stops at the debug GPU stage and no manifest was
published. Two test defects were audited/fixed without weakening any check:
(1) the attempt-9 trial-6 encoder-counter expectation, verified correct in
source against the landed verify evidence; and (2) a newly found
`TMPDIR`-sensitivity defect in `test_check.py` that this run's checker
configuration exposed and that is fixed here. Native Metal readback of the
fixed counter expectation remains for the unsandboxed verify node (attempt 9
itself already showed the counters-off debug suites passing 8/8 + 3/3 on that
node, `.raven/video-pass.y93euo6t/debug.log`).

Attempt-9 fix audit (no defect found): trial 6 arms a stale stamp
(`decoded_test.odin:236`), so `walk.visit` refuses at `.Import` on the
`prepare_pass` freshness check (`walk.odin:159-161`) before `run_pass`
(`walk.odin:168`) — no encoder is begun or ended, by design. The landed
failure (`expected after.encoder_begins to be 21, got 20` / `encoder_ends`,
attempt-9 `debug.log`) is exactly one short per counter, matching the single
pre-open refusal. The corrected per-trial expectation at
`decoded_test.odin:266-276` (delta 0 for trial 6, 1 otherwise) preserves the
exactly-one-encoder-per-composition assertion for every trial that opens a
pass, alongside trial 6's existing zero-draw/zero-retain/`Vacant` checks at
`:277-291`. The other unconditional `+1` sites were re-audited: they follow
successful encodes or outer-pass opens (`composer_test.odin:123` — empirical:
it passed counters-on on the verify node in attempt 9; `:284` expects
`.Ok`), the successful retry at `decoded_test.odin:394`, the outer
`with_pass` at `:438`, and the editor sites after `.Ok` encodes
(`movie_test.odin:267`, `binding_test.odin:101`, `:362`). No production code
changed.

New test defect found and fixed (`test_check.py`): the first integrated run
this session exited 1 in `deps` with `missing ['OK']` — one unit failure,
`test_fresh_absolute_directory_outside_raven_is_rejected` expecting
`strictly under .raven` but getting `FAIL: [Errno 2] No such file or
directory: 'python3'`. Root cause: that test created its “outside” fixture in
the default temp location, which follows `TMPDIR`; `gates.verify` points
`TMPDIR` at a private run directory under the resolved build root, and this
sandbox required that root under `.raven` (`ODIN_BUILD_ROOT=.raven/vp-test14/root`),
so the fixture silently landed *inside* `.raven`, was accepted, and proceeded
to the missing-`python3` path. Reproduced independently: passes with a normal
`TMPDIR`, fails with `TMPDIR` under `.raven`
(`.raven/vp-test14/unit-outside-before.log`, exit 0;
`.raven/vp-test14/unit-outside-before2.log`, exit 1). Fix at
`test_check.py:86-95`: the fixture is now pinned explicitly outside `.raven`
(`dir="/tmp"`) with an `assertNotIn(ROOT / ".raven", destination.parents)`
precondition; the rejection assertion itself (`strictly under .raven`, empty
destination untouched) is unchanged. After the fix the single test passes
under a `.raven` `TMPDIR` (`.raven/vp-test14/unit-outside-after.log`, exit 0)
and the full unit suite passes 27/27 (`.raven/vp-test14/unit.log`, exit 0).
The unchanged region suite has the same latent pattern in its controls test;
its first run under a `.raven` build root timed out (15s) for the analogous
reason (`.raven/vp-test14/region.log`, `.raven/video-region.9u0zvdo5/controls.log`),
and it was rerun below with the build root under the session temp root,
outside `.raven`, matching prior sessions. That region test was not modified
here (outside this package's scope).

Fresh evidence this session (all foreground to terminal exit, complete logs
under `.raven/vp-test14/`):

- Integrated `check.py` (rerun after the test fix): exit 1
  (`.raven/vp-test14/check2.log`; evidence
  `.raven/video-pass-test14b.xsBROqJ4/`, fresh absolute empty dir under
  `.raven`). Stages `lean` (4 proofs, axiom audit ok), `vectors` (18/18 in
  `-debug` and `-o:speed`), `quint`/`replay` (5 + 17 directed traces, seeded
  17/83/211 × 100 traces, `leaks=0 bad_frees=0`), and `deps` (raw-Metal audit,
  editor object build, dependency closures, `verify_deps.py` PASS 9,
  `test_check.py` 27 OK) exit 0. The `debug` stage passes decisions 18/18 and
  fails only at GPU fixtures: `video_pass` 5 of 8 pass;
  `composer_tombstone_counters_and_faults` and
  `ordered_fallback_and_command_disposition` with `gt.init: Unavailable`,
  `decoded_opposite_slots_and_late_failure` with `startWriting` (`debug.log`,
  exit 1). No `manifest.json` exists; `speed`/`native`/`mutations`/`editor`
  stages were not reached. (First attempt, evidence
  `.raven/video-pass-test14.flFYxkef/`, exit 1 in `deps` on the test defect
  above; `.raven/vp-test14/check.log`.)
- Boundary: `check.py` without `EMAKI_VIDEO_PASS_EVIDENCE` exits 1 with
  `evidence destination must be an absolute path`
  (`.raven/vp-test14/boundary.log`).
- Independent unit tests: `test_check.py` 27 tests OK, exit 0
  (`.raven/vp-test14/unit.log`).
- Independent CPU subset: the 4 geometry tests plus
  `composer_off_main_refused`, 5/5 in both `-debug` and `-o:speed` with
  counters on, exit 0 (`.raven/vp-test14/cpu.log`); focused off-main
  `rich_paint.ordered_clipped_text_retains_pins_until_terminal` 1/1, exit 0
  (`.raven/vp-test14/rp-ordered.log`).
- Unchanged `mise run verify:video-region` (build root outside `.raven`):
  exit 1 at debug; 3 of 7 tests fail at `gt.init: Unavailable`
  (`.raven/vp-test14/region2.log`, `.raven/video-region-workflow.log`,
  `.raven/video-region.xram5_wx/debug.log`).
- Unchanged `mise run test:rich-editor`: exit 1 at `parity:rich-editor`;
  pixel oracle panics at GPU fixture init (`SIGTRAP`)
  (`.raven/vp-test14/editor-regression.log`).
- Unchanged `mise run test:rich-paint`: exit 1 at the `-debug` Odin stage
  (`.raven/vp-test14/paint.log`, 657.51s). Prerequisites pass: rich-layout
  (93 + 93 and 6 + 6 tests), Lean `Paint` axiom audit, Quint 4 passing,
  replay (4 directed + 100 seeded traces, `leaks=0 bad_frees=0`). The
  `rich_paint` suite finishes 90 tests with 57 failures, every one
  `expected gt.init(&r.fixture) to be Ok, got Unavailable` (114 occurrences =
  error + summary lines); there are no other failures, and
  `ordered_clipped_text_retains_pins_until_terminal` is not among them (its
  off-main `.Owner` lazy-rejection assertion passes; the focused run above
  corroborates). The `-o:speed` run was not reached.

Approval requires the unsandboxed verify node to rerun `check.py` on the
fixed tree (including the `test_check.py` fix) and publish a fresh complete
manifest, and to rerun
`verify:video-region ::: test:rich-editor ::: test:rich-paint`. This run
publishes no manifest and establishes no performance claim.

# Independent verification — test node after verify attempt 7 editor fixes

**Not approved.** This sandbox still has no usable Metal device or
AVFoundation writer (`gt.init: Unavailable`, `startWriting`; an escalated
unsandboxed rerun of the already-built editor test binary was denied because
approval prompts are disabled), so the integrated checker stops at the debug
GPU stage and no manifest was published. No test defect reachable in this
environment was found and no check was weakened; the editor-oracle and
trial-3 fixes from the latest implementation pass sit behind fixture
creation, so their pixel and `Scan`/`Stale` behaviour remain for the
unsandboxed verify node. Production findings 1–3 and 6 were not re-litigated
here; the landed verify evidence for attempt 7 is
`.raven/video-pass.5sn2tdwj/` with `.raven/video-pass-check.log` (exit 1:
debug `video_pass` 8/8 passed there, editor failed with 15 mismatched pixels
in `movie_test.odin:221` / `binding_test.odin:419` and `Encode Encoding Scan
Stale` at `movie_test.odin:148`).

Fresh evidence this run (all foreground to terminal exit, complete logs
under `.raven/vp-verify8/`; `ODIN_BUILD_ROOT` pointed at a private run
directory under the session temp root, following `scripts/odin_paths.py`):

- Checker unit tests: 27 passed, exit 0; `.raven/vp-verify8/unit.log`.
- Boundary: `check.py` without `EMAKI_VIDEO_PASS_EVIDENCE` exits 1 with
  `evidence destination must be an absolute path`;
  `.raven/vp-verify8/boundary.log`.
- Independent CPU subset: 4 geometry tests plus
  `composer_off_main_refused`, 5/5 in both `-debug` and `-o:speed` with
  counters on, exit 0; `.raven/vp-verify8/cpu.log`.
- Editor package (attempt-7 failing configuration, debug and speed,
  counters off): compiles and links clean under
  `-vet -strict-style -warnings-as-errors`; all 3 tests fail only at
  sandbox fixture creation (`gt.init: Unavailable` in
  `editor_generation_and_damage`, `startWriting` in the other two), exit 1;
  `.raven/vp-verify8/editor.log`, `.raven/vp-verify8/editor-speed.log`.
  The 15-pixel oracle comparison and the trial-3 damage-only advance are
  downstream of those fixtures and were not reached.
- Integrated `check.py` with a fresh empty evidence directory
  (`.raven/video-pass.SjWYCzSa/`, path in
  `.raven/vp-verify8/evidence.txt`): exit 1 at the debug `video_pass`
  stage; `.raven/vp-verify8/check.log`. Stages `lean` (4 proofs, axiom
  audit ok), `vectors` (18/18 in debug and speed), `quint`/`replay`
  (5 + 17 directed traces, seeded 17/83/211 × 100 traces, `leaks=0
  bad_frees=0`), and `deps` (raw-Metal audit, editor object build,
  dependency closures, `verify_deps.py` PASS 9, `test_check.py` 27 OK)
  exit 0. The debug decisions run passed (18 tests); the debug
  `video_pass` run passed 5 of 8, failing only at sandbox fixtures
  (`composer_tombstone_counters_and_faults` and
  `ordered_fallback_and_command_disposition` at `gt.init: Unavailable`,
  `decoded_opposite_slots_and_late_failure` at `startWriting`). No
  `manifest.json` exists; `speed`/`native`/`mutations`/`editor` stages
  were not reached.
- `mise run verify:video-region ::: test:rich-editor ::: test:rich-paint`:
  exit 1 at video-region debug, three `gt.init: Unavailable` failures;
  `.raven/vp-verify8/regressions.log`, `.raven/video-region-workflow.log`,
  `.raven/video-region.npxi7xue/debug.log`. The editor and paint tasks in
  that triple were not reached.
- `mise run test:rich-editor` separately: exit 1 in the parity pixel
  oracle (`GPU fixture init failed`);
  `.raven/vp-verify8/editor-regression.log`.
- `mise run test:rich-paint` separately: exit 1 at the debug native stage,
  57 of 90 tests failed, every failure `gt.init: Unavailable`; the ordered
  clipped-text test is not among them and no `.Metal`/pinned-leak failure
  occurs. Earlier task stages passed (rich-layout 93 + 93, rich integration
  6 + 6). `.raven/vp-verify8/paint-regression.log`.

Approval still requires the verify node, in a working Metal/AVFoundation
environment, to republish integrated evidence with `check.py` and rerun
`verify:video-region ::: test:rich-editor ::: test:rich-paint` against the
fixed editor oracles; this run publishes no manifest and establishes no
performance claim.

# Independent verification — test node, 2026-12-18 (retry after decoded-oracle trap)

**Not approved.** This sandbox still has no usable Metal device or
AVFoundation writer (`gt.init: Unavailable`, `startWriting`; one escalated
unsandboxed probe of the decoded GPU test was denied because approval prompts
are disabled), so the integrated checker stops at the debug GPU stage and no
manifest was published. One real test defect was found and fixed without
weakening any check: the landed verify evidence (`.raven/video-pass.couqey77/`,
`.raven/video-pass-check.log`, exit 1) traps in the decoded pixel oracle —
`decoded oracle bad px (23,6) … want RGB [72, 73, 68]`, then
`[decoded_test.odin:478] Bounds check failed: 16416 is out of range 0..<16384`,
test runner exit -5 after 2 of 8 tests, before any speed/native stage.

Root cause is oracle indexing, not production code: RGBA frames are tightly
packed with `stride == 4*w` bytes (`odin/media_playback/arithmetic.odin:67`,
`validate_payload` in `source.odin:121`), but `decoded_ref_sample` computed
`(y*stride + x)*4 + ch`, multiplying the byte stride by 4 again. Arithmetic
corroboration (`.raven/vp-test13/stride-check.log`): the old form at (6,23)
reads pixel 1559 (row 24, col 23 — the marker patch, hence the grey/marker
`want` values at row 6), and first traps at y=16, x=8 with index 16416,
exactly the logged trap. The fix at `decoded_test.odin:476-479` uses
`y*stride + x*4 + ch` (max index 16382 < 16384), and capture at `:166` now
requires a 64x64 RGBA frame with `stride == 256` and `len == stride*64`
before the reference is trusted, so a malformed reference fails the test
instead of trapping or silently falling back. Tolerances are unchanged
(strict 48 interior, 96 at seams with a reference). The fixed package compiles
strict-clean in both builds (checker debug stage and the speed CPU probe below
both build `decoded_test.odin` with `-vet -strict-style -warnings-as-errors`);
native Metal readback of the corrected oracle remains for the verify node.

Production findings 1–3 and 6 were re-audited in source and remain as the
implement step reported (`movie_snapshot` outside `with_pass` with read-only
`movie_resolve` in `editor/movie.odin:96`; distinct `(layout, damage)` in
`editor/binding.odin:17` with present-empty acceptance in `walk.odin:88`;
tombstone restore in `composer.odin` `encode_locked`;
`gates.py:61` git-free fingerprint). No production code was changed.

Fresh evidence this session (all foreground, complete logs under `.raven`,
`ODIN_BUILD_ROOT` pointed at the session temp root):

- Integrated `check.py`: exit 1 (`.raven/vp-test13/check.log`; evidence
  `.raven/video-pass-test13.ttnQVzcx/`, fresh absolute empty dir under
  `.raven`). Stages `lean` (4 proofs, axiom audit ok), `vectors` (18/18 in
  `-debug` and `-o:speed`), `quint`/`replay` (5 + 17 directed traces, seeded
  17/83/211, `leaks=0 bad_frees=0`), and `deps` (raw-Metal audit, dependency
  closures, editor object build, `verify_deps.py` PASS 9, `test_check.py` 27
  OK) exit 0. The `debug` stage passes decisions 18/18 and fails only at GPU
  fixtures: `video_pass` 5 of 8 pass; `composer_tombstone_counters_and_faults`
  and `ordered_fallback_and_command_disposition` with `gt.init: Unavailable`,
  `decoded_opposite_slots_and_late_failure` with `startWriting`
  (`debug.log`, exit 1). No `manifest.json` exists; `speed`/`native`/
  `mutations`/`editor` stages were not reached.
- Boundary: `check.py` without `EMAKI_VIDEO_PASS_EVIDENCE` exits 1 with
  `evidence destination must be an absolute path` (`.raven/vp-test13/boundary.log`).
- Independent unit tests: `test_check.py` 27 tests OK, exit 0
  (`.raven/vp-test13/unit.log`).
- Independent CPU subset: 4 geometry tests plus `composer_off_main_refused`,
  5/5 in both `-debug` and `-o:speed` with counters on, exit 0; the focused
  non-inline `rich_paint.ordered_clipped_text_retains_pins_until_terminal`
  passes 1/1, exit 0 (`.raven/vp-test13/cpu.log`). The editor package compiles
  strict-clean and stops only at fixtures (3/3 `gt.init`/`startWriting`).
- Unchanged `mise run verify:video-region`: exit 1 at debug; 3 of 7 tests fail
  at `gt.init: Unavailable` (`.raven/vp-test13/regressions1.log`,
  `.raven/video-region.aucj4lua/debug.log`).
- Unchanged `mise run test:rich-editor`: exit 1 at `parity:rich-editor`; pixel
  oracle panics at GPU fixture init (`SIGTRAP`, `.raven/vp-test13/regressions2.log`).
- Full `mise run test:rich-paint` was not rerun this session; its relevant
  ordered test passes focused above (prior full run: session 12 below).

Approval requires the unsandboxed verify node to rerun
`.riela/workflows/video-pass/verify.py` (integrated checker plus
`verify:video-region ::: test:rich-editor ::: test:rich-paint`) on the fixed
oracle and publish a fresh complete manifest.

# Independent verification — test node, 2026-12-18 (session 12, after verify attempt 5)

**Not approved.** This sandbox still has no Metal device or AVFoundation writer
(`gt.init: Unavailable`, `startWriting`; an escalated unsandboxed probe of the
two previously failing GPU tests was denied because approval prompts are
disabled), so every GPU stage stops at fixture creation. All CPU stages of the
integrated checker pass fresh, the retry-6 test-oracle fixes were audited in
source and corroborated arithmetically against the attempt-5 failure counts,
and no manifest was published (correctly withheld after the debug-stage
failure). No code or assertions were changed: no CPU-discoverable defect was
found, and the fixed GPU oracles cannot be exercised here. Native Metal
readback of the fixed trials and a fresh complete manifest require the
unsandboxed verify node to rerun
`verify:video-region ::: test:rich-editor ::: test:rich-paint` and the
integrated checker.

Retry-6 fixes audited in source (no defect found):

- **Composer scenario M** (`composer_test.odin:535`): with a nil
  `media.draw` the Ordinary quad paints nothing, so the green Poster
  underlay (slot x4..24) and the full 6-wide Controls mark (x10..15)
  remain visible. This exactly accounts for attempt 5's `bad_m got 192`
  (the 12 columns x12..24 the old oracle wrongly expected black, over
  16 rows); interiors and all other layers remain exact byte checks.
- **Decoded trial 7** (`decoded_test.odin:286`): route/`Bound`
  assertions are skipped only for the fully parent-clipped trial,
  which imports nothing and has no receipt route (attempt 5:
  `route got None`, `phase got Vacant`); its Vacant phase, zero bridge
  use and zero draw/retain expectations still run (`:323`).
- **Decoded pixel oracle** (`decoded_test.odin:147`, `:463`, `:486`):
  every pixel is compared against an independently decoded reference
  frame (separate software session, own store, seek 0, acquired RGBA
  copied out; capture failure fails the test, so the declared-pattern
  fallback at `:524` is unreachable when the reference exists),
  bilinear-sampled at destination pixel centres. Interiors keep the
  strict 48 bound; tolerance widens only within 2.5 source pixels of
  a seam/border (96 with a reference, 200 without). First-mismatch
  coordinates are printed. The trial-2 message retains the
  `negative_origin_uv` witness prefix.
- **Editor seam bands** (`editor/movie_test.odin:205`,
  `editor/binding_test.odin:394`): widened 2.5 to 6 source pixels at
  tol 200 (border distance already included via
  `min(sx, 64-sx, sy, 64-sy)`); interiors stay at 48 and all
  non-video layers stay exact. Noted risk: attempt 5 recorded no
  editor-oracle failures, so this widening is preventive (same codec
  ringing); it could mask a genuine seam displacement of up to
  6 source pixels. Left unchanged here because tightening it without
  GPU evidence risks a false failure on the verify node.

- Integrated `check.py`: exit 1. Outer log `.raven/vp-test12/check.log`;
  evidence `.raven/video-pass-test12.lhUiQ5M9/` (fresh absolute empty
  directory under `.raven`; `ODIN_BUILD_ROOT` pointed at the session
  temp root `vp-test12-root` so the checker's private run directory
  stayed inside writable roots). Stages `lean` (4 proofs, axiom
  audit ok), `vectors` (18/18 in `-debug` and `-o:speed`), `quint`/
  `replay` (5 + 17 directed traces, seeded runs 17/83/211,
  `leaks=0 bad_frees=0`), and `deps` (raw-Metal audit, dependency
  closures, editor object build, `video_source/verify_deps.py`
  PASS 9, `test_check.py` 27 tests OK) all exit 0. The `debug` stage
  finishes decisions 18/18 and fails only at GPU fixtures:
  `video_pass` 3 of 8 tests fail — `composer_tombstone_counters_and_faults`
  and `ordered_fallback_and_command_disposition` with
  `gt.init: Unavailable`, `decoded_opposite_slots_and_late_failure`
  with `startWriting` (`.../debug.log`, exit 1). No `manifest.json`
  exists in the evidence directory; `speed`/`native`/`mutations`/
  `editor` stages were not reached.
- Boundary: `check.py` without `EMAKI_VIDEO_PASS_EVIDENCE` exits 1 with
  `evidence destination must be an absolute path` before any stage runs
  (`.raven/vp-test12/boundary-editor.log`).
- Independent unit tests: `test_check.py` 27 tests OK, exit 0
  (`.raven/vp-test12/unit.log`).
- Independent CPU subset: the 4 geometry tests plus
  `composer_off_main_refused`, 5/5 in both `-debug` and `-o:speed`
  with counters on, exit 0, and the focused off-main
  `rich_paint.ordered_clipped_text_retains_pins_until_terminal`
  1/1 non-inline, exit 0 (`.raven/vp-test12/cpu.log`). The two
  previously failing GPU tests compile strict-clean and stop only at
  sandbox fixtures (`.raven/vp-test12/probe.log`); the editor package
  likewise compiles and stops at fixtures
  (`.raven/vp-test12/boundary-editor.log`).
- Unchanged `mise run verify:video-region`: exit 1 at the debug stage;
  3 of 7 tests fail at `gt.init: Unavailable`
  (`.raven/vp-test12/regressions1.log`,
  `.raven/video-region-workflow.log`,
  `.raven/video-region.i6zehymr/debug.log`).
- Unchanged `mise run test:rich-editor`: exit 1 at `parity:rich-editor`;
  the pixel oracle panics at GPU fixture init (`SIGTRAP`) before the
  Odin test stages (`.raven/vp-test12/regressions1.log`).
- Unchanged `mise run test:rich-paint`: exit 1 at the `-debug` Odin
  stage (`.raven/vp-test12/paint.log`, 488.34s). Prerequisites pass:
  rich-layout (93 + 93 and 6 + 6 tests), Lean `Paint` axiom audit,
  Quint 4 passing, replay (4 directed + 100 seeded traces,
  `leaks=0 bad_frees=0`). The `rich_paint` suite finishes 90 tests
  with 57 failures, every one `expected gt.init(&r.fixture) to be
  Ok, got Unavailable` (114 occurrences = error + summary lines);
  there are no other failures. Crucially,
  `ordered_clipped_text_retains_pins_until_terminal` is **not**
  among the failures: in this non-inline worker-thread run its
  off-main `.Owner` lazy-rejection assertion passes, so the prior
  `.Metal` regression does not reproduce. The `-o:speed` run was
  not reached.

All commands ran in the foreground to terminal exit with complete logs
under `.raven`; the mise cache-write warning recurs throughout. Native
Metal readback (including the retry-6 fixed oracles), the
`native`/`mutations`/`editor` integrated stages, and a fresh complete
manifest remain unverified here and require the unsandboxed verify node.

# Independent verification — test node, 2026-12-18 (session 11, retry after verify attempt 4)

**Not approved.** This sandbox still has no Metal device or AVFoundation writer
(`gt.init: Unavailable`, `startWriting`; an escalated probe was denied because
approval prompts are disabled), so every GPU stage stops at fixture creation.
All CPU stages of the integrated checker pass fresh and the retry-5 test fixes
were audited in source; no manifest was published (correctly withheld after the
debug-stage failure) and no code or assertions were changed. The fixed
GPU trials (composer scenario I bounded cycles, decoded trials 1–11 oracle
and stamp refresh, editor seam bands) remain unverified here and require the
unsandboxed verify node to rerun the checker for a fresh manifest.

Retry-5 fixes audited in source (no defect found): the bounded-cycle host log
is reset each cycle in `composer_test.odin` (scenario I); display stamps are
refreshed outside any pass before each `encode_prepared` via
`refresh_stamps` in `decoded_test.odin` (matrix, Load sentinel and nested
blocks), the cancel-refusal arm is reset at the top of every trial and
disarmed explicitly after the trial-8 discard assertions, oracle destinations
carry their own heights (fallback 84px), the seam band admits the full
200-count quadrant separation within 2.5 source pixels (48 bound in interiors;
same widening in `editor/movie_test.odin` and `editor/binding_test.odin`), and
the trial-2 message carries the `negative_origin_uv` witness prefix.

- Integrated `check.py`: exit 1. Outer log `.raven/vp-test11/check.log`;
  evidence `.raven/video-pass-test11.mre8ZfWu/` (fresh absolute empty
  directory under `.raven`; `ODIN_BUILD_ROOT` pointed at the session temp
  root `vp-test11-root` so the checker's private run directory stayed inside
  writable roots). Stages `lean` (4 proofs, axiom audit ok), `vectors`
  (18/18 in `-debug` and `-o:speed`), `quint`/`replay` (5 + 17 directed
  traces, seeded runs 17/83/211, `leaks=0 bad_frees=0`), and `deps`
  (raw-Metal audit, dependency closures, editor object build,
  `video_source/verify_deps.py` PASS 9, `test_check.py` 27 tests OK) all
  exit 0. The `debug` stage finishes decisions 18/18 and fails only at GPU
  fixtures: `video_pass` 3 of 8 tests fail — `composer_tombstone_counters_and_faults`
  and `ordered_fallback_and_command_disposition` with `gt.init: Unavailable`,
  `decoded_opposite_slots_and_late_failure` with `startWriting`
  (`.../debug.log`, exit 1). No `manifest.json` exists in the evidence
  directory; `speed`/`native`/`mutations`/`editor` stages were not reached.
- Boundary: `check.py` without `EMAKI_VIDEO_PASS_EVIDENCE` exits 1 with
  `evidence destination must be an absolute path` before any stage runs
  (`.raven/vp-test11/boundary.log`). An escalated (unsandboxed) probe of one
  GPU test was denied (`approval prompts are disabled`), so no unsandboxed
  stage ran in this session (`.raven/vp-test11/probe.log`).
- Independent unit tests: `test_check.py` 27 tests OK, exit 0
  (`.raven/vp-test11/unit.log`).
- Independent CPU subset: the 4 geometry tests plus
  `composer_off_main_refused`, 5/5 in both `-debug` and `-o:speed` with
  counters on, exit 0 (`.raven/vp-test11/cpu.log`).
- Focused off-main ordered test (non-inline runner):
  `rich_paint.ordered_clipped_text_retains_pins_until_terminal` 1/1, exit 0
  (`.raven/vp-test11/rp-ordered.log`): the `.Owner` lazy-rejection assertion
  passes off-main; the full pixel scenario is preserved on-main in the
  checker native stage (not reached here).
- Unchanged `mise run verify:video-region`: exit 1 at the debug stage;
  3 of 7 tests fail at `gt.init: Unavailable`
  (`.raven/vp-test11/region.log`, `.raven/video-region-workflow.log`,
  `.raven/video-region.g0ol69mx/debug.log`).
- Unchanged `mise run test:rich-editor`: exit 1 at `parity:rich-editor`;
  the pixel oracle panics at GPU fixture init (`SIGTRAP`) before the Odin
  test stages (`.raven/vp-test11/editor.log`).
- Unchanged `mise run test:rich-paint`: exit 1 at the `-debug` Odin stage
  (`.raven/vp-test11/paint.log`, 510.44s). Prerequisites pass: rich-layout
  (93 + 93 and 6 + 6 tests), Lean `Paint` axiom audit, Quint 4 passing,
  replay (4 directed + 100 seeded traces, `leaks=0 bad_frees=0`).
  The `rich_paint` suite finishes 90 tests with 57 failures, every one
  `expected gt.init(&r.fixture) to be Ok, got Unavailable`; there are no
  other failures. Crucially,
  `ordered_clipped_text_retains_pins_until_terminal` is **not** among the
  failures: in this non-inline worker-thread run its off-main `.Owner`
  lazy-rejection assertion passes, so the prior `.Metal` regression does not
  reproduce. The `-o:speed` run was not reached. (A first combined
  `verify:video-region ::: test:rich-editor ::: test:rich-paint` attempt
  stopped at sandbox `mktemp` under the default build root,
  `.raven/vp-test11/regressions.log`; the three regressions above were then
  run separately with `ODIN_BUILD_ROOT` under the session temp root.)

All commands ran in the foreground to terminal exit with complete logs under
`.raven`; the mise cache-write warning recurs throughout. Native Metal
readback (including the retry-5 fixed trials), the
`native`/`mutations`/`editor` integrated stages, and a fresh complete
manifest remain unverified here and require the unsandboxed verify node.

# Independent verification — test node, 2026-12-18 (session 10)

**Not approved.** This sandbox still has no Metal device or AVFoundation writer,
so every GPU stage stops at fixture creation. All CPU stages of the integrated
checker pass fresh (updated counts: `test_check.py` 27 tests); no manifest was
published (correctly withheld after the debug-stage failure). No test defects
were found and no code or assertions were changed; the new decoded trials
8/9/11, composer scenarios J–N and the gutter/fallback-after-video editor
coverage were inspected in source but their pixel assertions remain unverified
here because they stop at GPU fixture init (see below).

- Integrated `check.py`: exit 1. Outer log `.raven/video-pass-s10-check.log`;
  evidence `.raven/video-pass-s10-evidence.6A8r5V04/` (fresh absolute empty
  directory under `.raven`; `ODIN_BUILD_ROOT` pointed at the session temp root
  `vp-test-root-s10` so the checker's private run directory stayed inside
  writable roots, removed afterwards). Stages `lean` (4 proofs, axiom audit
  ok), `vectors` (18/18 in `-debug` and `-o:speed`), `quint`/`replay`
  (5 + 17 directed traces, seeded runs 17/83/211, `leaks=0 bad_frees=0`), and
  `deps` (raw-Metal audit, dependency closures, editor object build,
  `video_source/verify_deps.py` PASS 9, `test_check.py` 27 tests OK) all exit 0.
  The `debug` stage then finishes decisions 18/18 and fails only at GPU
  fixtures: `video_pass` 3 of 8 tests fail — `composer_tombstone_counters_and_faults`
  and `ordered_fallback_and_command_disposition` with `gt.init: Unavailable`,
  `decoded_opposite_slots_and_late_failure` with `startWriting`
  (`.../debug.log`, exit 1). No `manifest.json` exists in the evidence
  directory; `speed`/`native`/`mutations`/`editor` stages were not reached.
- Boundary: `check.py` without `EMAKI_VIDEO_PASS_EVIDENCE` exits 1 with
  `evidence destination must be an absolute path` before any stage runs
  (`.raven/video-pass-s10-boundary.log`).
- Independent unit tests: `test_check.py` 27 tests OK, exit 0
  (`.raven/video-pass-s10-unit.log`).
- Independent CPU subset: the 4 geometry tests plus
  `composer_off_main_refused`, 5/5 in both `-debug` and `-o:speed` with
  counters on, exit 0 (`.raven/video-pass-s10-cpu.log`).
- Unchanged `mise run verify:video-region`: exit 1 at the debug stage;
  3 of 7 tests fail at `gt.init: Unavailable`
  (`.raven/video-pass-s10-region.log`, `.raven/video-region-workflow.log`,
  `.raven/video-region.7ciuunv_/debug.log`).
- Unchanged `mise run test:rich-editor`: exit 1 at `parity:rich-editor`;
  the pixel oracle panics at GPU fixture init (`SIGTRAP`) before the Odin
  test stages (`.raven/video-pass-s10-editor.log`).
- Unchanged `mise run test:rich-paint`: exit 1 at the `-debug` Odin stage
  (`.raven/video-pass-s10-paint.log`, 515.68s). Prerequisites pass:
  rich-layout (93 + 93 and 6 + 6 tests), Lean `Paint` axiom audit, Quint
  4 passing, replay (4 directed + 100 seeded traces, `leaks=0 bad_frees=0`).
  The `rich_paint` suite finishes 90 tests with 57 failures, every one
  `expected gt.init(&r.fixture) to be Ok, got Unavailable`; there are no
  other failures (57 listed failures, all Unavailable). Crucially,
  `ordered_clipped_text_retains_pins_until_terminal` is **not** among the
  failures: in this non-inline worker-thread run its off-main `.Owner`
  lazy-rejection assertion passes, so the prior `.Metal` regression does not
  reproduce. The `-o:speed` run was not reached.

All commands ran in the foreground to terminal exit with complete logs under
`.raven`; the mise cache-write warning recurs throughout. Native Metal
readback (including the new decoded/composer/editor trials), the
`native`/`mutations`/`editor` integrated stages, and a fresh complete
manifest remain unverified here and require the unsandboxed verify node.

# Independent verification — test node, 2026-12-18 (this run)

**Not approved.** This sandbox has no Metal device or AVFoundation writer, so
every GPU stage stops at fixture creation. All CPU stages of the integrated
checker pass fresh; no manifest was published (correctly withheld after the
debug-stage failure). No test defects were found and no existing assertions
were changed; the `ordered_test` off-main `.Owner` lazy-rejection assertion
was inspected and the full pixel scenario is preserved on-main (checker
native stage).

- Integrated `check.py`: exit 1. Outer log
  `.raven/video-pass-test-check.log`; evidence
  `.raven/video-pass-test-run.gIdccPrfmV/` (fresh, absolute, under `.raven`).
  Stages `lean` (4 proofs, axiom audit ok), `vectors` (18/18 in `-debug` and
  `-o:speed`), `quint`/`replay` (5 + 17 directed traces, seeded runs
  17/83/211), and `deps` (raw-Metal audit, dependency closures, editor
  object build, `test_check.py` 25 tests OK) all exit 0. The `debug` stage
  then fails only at GPU fixtures: `video_pass` 3 of 8 tests fail with
  `gt.init: Unavailable` (x2) and `startWriting` (x1)
  (`.../debug.log`, exit 1); decisions 18/18 pass in the same stage. No
  `manifest.json` exists in the evidence directory. A first attempt without
  `ODIN_BUILD_ROOT` pointed at the session temp root was blocked by the
  sandbox write boundary before any stage ran; the recorded run sets
  `ODIN_BUILD_ROOT` under the session `TMPDIR` (`vp-test-root`) so the
  checker's private run directory stays inside writable roots.
- Independent CPU checks: `test_check.py` 25 tests OK, exit 0
  (`.raven/video-pass-test-units.log`); GPU-free `video_pass` subset
  (4 geometry tests + `composer_off_main_refused`) 5/5 in both `-debug` and
  `-o:speed` with counters on, exit 0 (`.raven/video-pass-test-cpu.log`).
- Unchanged `mise run verify:video-region`: exit 1 at the debug stage;
  3 of 7 tests fail at `gt.init: Unavailable`
  (`.raven/video-pass-test-region.log`, `.raven/video-region-workflow.log`,
  `.raven/video-region.l4a6b0q4/debug.log`).
- Unchanged `mise run test:rich-editor`: exit 1 at `parity:rich-editor`;
  the pixel oracle panics at GPU fixture init (`SIGTRAP`) before the Odin
  test stages (`.raven/video-pass-test-editor.log`).
- Unchanged `mise run test:rich-paint`: exit 1 at the `-debug` Odin stage
  (`.raven/video-pass-test-paint.log`, 466s). Prerequisites pass: rich-layout
  (93 + 93 and 6 + 6 tests), Lean `Paint` axiom audit, Quint 4 passing,
  replay (4 directed + 100 seeded traces, `leaks=0 bad_frees=0`). The
  `rich_paint` suite finishes 90 tests with 57 failures, every one
  `expected gt.init(&r.fixture) to be Ok, got Unavailable`; there are no
  other failures. Crucially, `ordered_clipped_text_retains_pins_until_terminal`
  is **not** among the failures: in this non-inline worker-thread run its
  off-main `.Owner` lazy-rejection assertion passes, so the prior `.Metal`
  regression does not reproduce. The `-o:speed` run was not reached.

All commands ran in the foreground to terminal exit with complete logs under
`.raven`; the mise cache-write warning recurs throughout. Private scratch
directories under the session temp root were removed. Native Metal readback,
the `native`/`mutations`/`editor` integrated stages, and a fresh complete
manifest remain unverified here and require the unsandboxed verify node.

# Independent verification — test node, 2026-12-17

**Not approved.** The native checks remain blocked by unavailable GPU fixtures. The earlier scoped-pass `Metal` failure and pinned painter remain unresolved. No test defect was established, and no existing assertions were changed. The independent end-to-end oracle and all integrated acceptance gates have not been established by this run.

- Evidence-boundary independent unit tests: 23 passed, exit 0; `.raven/video-pass-independent-282-unit.log`. This does not verify composition.
- `check.py` without a destination: exit 1 at the required destination boundary; `.raven/video-pass-independent-282-checker.log`. This is not an integrated run. A valid-destination run would execute Git in `gates.fingerprint`, contrary to the workflow's no-Git instruction; only the verify node may publish integrated evidence. No manifest was published.
- `mise run test`: exit 1; four of 40 sprite-cache tests failed at `gputest.init: Unavailable`; `.raven/video-pass-independent-282-suite.log`.
- Unchanged `mise run verify:video-region`: exit 1 at debug; `.raven/video-pass-independent-282-region.log`, `.raven/video-region-workflow.log`, and `.raven/video-region.cuo0j345/debug.log`.
- Unchanged `mise run test:rich-editor`: exit 1 when its pixel oracle could not initialize the GPU fixture; `.raven/video-pass-independent-282-editor.log`.

All commands ran in the foreground to terminal exit; outer logs record commands and final statuses. The private temporary run directory under the root resolved by `scripts/odin_paths.py` with `ODIN_BUILD_ROOT=/private/tmp/video-pass-independent-build` was cleaned. Xcode and mise diagnostics occurred. Native readback, integrated stages and a fresh manifest remain unverified; an accessible Metal environment and resolution of the fingerprint/workflow conflict are required.

# Independent verification — evidence log boundary, 2026-12-17

**Not approved.** An independent negative test exposed that `Suite.publish`
accepted an absolute stage-log path outside the evidence directory. The red
run exited 1 (`.raven/video-pass-independent-relative-red.log`); its first
subcase created a temporary dummy manifest, so the second subcase encountered
that manifest rather than independently demonstrating traversal acceptance.
The temporary directory was removed. The checker now requires stage logs to
be direct relative file names, and the suite passed 22 tests, exit 0
(`.raven/video-pass-independent-dec17-unit.log`). The test exercises the
publication boundary with synthetic logs, not integrated composition.

The foreground checks and terminal statuses are:

- `check.py` without a destination: exit 1 as expected, boundary only;
  `.raven/video-pass-independent-dec17-boundary.log`.
- `mise run test`: exit 1, four of 40 sprite-cache tests failed at
  `gputest.init: Unavailable`; `.raven/video-pass-independent-dec17-suite.log`.
- `mise run verify:video-region`: exit 1, three GPU fixture failures;
  `.raven/video-pass-independent-dec17-region.log`,
  `.raven/video-region-workflow.log`, `.raven/video-region.4gj0oth2/debug.log`.
- `mise run test:rich-editor`: exit 1, pixel oracle GPU fixture initialization
  failed; `.raven/video-pass-independent-dec17-editor.log`.

Xcode filesystem and mise cache diagnostics occurred. Commands used a private
temporary run directory under the resolved build root and reached terminal
exit; the run directory was cleaned. A valid-destination integrated check was
not run: its fingerprint invokes Git, prohibited by the workflow, and only the
verify node may publish integrated evidence. The earlier scoped-pass failure,
native readback and full acceptance remain unverified. No integrated evidence
manifest was published by this run.

# Independent verification — test-node retry, 2026-12-17

**Not approved.** Native composition and the earlier scoped-pass failure remain
unverified. No test or production assertions were changed in this retry.

- Evidence-boundary unit tests: 20 passed, exit 0;
  `.raven/video-pass-test-turn-unit.log`. This covers the checker boundary,
  not native composition. Mise emitted a cache warning.
- `check.py` with no evidence destination: exit 1 as expected;
  `.raven/video-pass-test-turn-check.log`. This is a boundary check, not an
  integrated run. A valid destination would invoke Git in `gates.fingerprint`,
  prohibited by the workflow, and only the verify node may publish integrated
  evidence. No manifest was published by this run.
- `mise run test`: exit 1; four of 40 sprite-cache tests failed because
  `gputest.init` returned `Unavailable`, before the video-pass tests. Xcode
  filesystem diagnostics and a mise cache warning were also emitted;
  `.raven/video-pass-test-turn-suite.log`.

The commands ran in the foreground to terminal exit; each log records its
command and final status. The isolated temporary run directory was removed.
The unchanged video-region and rich-editor regressions and the integrated
native, mutation, editor and evidence gates remain unverified in this retry.

# Independent verification — current retry, 2026-12-17

**Not approved.** The focused rich-paint regression failed at `gt.init` with
`Unavailable`, before the scoped pass. The earlier `Metal` failure and pinned
painter remain undiagnosed. No test or production assertions were changed.

- Checker unit tests: 19 passed, exit 0; `.raven/video-pass-test-current-independent-unit2.log`.
- `check.py` without an evidence destination: exit 1 as required;
  `.raven/video-pass-test-current-independent-boundary2.log`. This tests only
  the boundary, not the integrated stages. A valid destination would invoke
  Git in `gates.fingerprint`, conflicting with this workflow's prohibition on
  Git operations; only the verify node may publish integrated evidence.
- Focused rich-paint regression: exit 1 at GPU fixture initialization;
  `.raven/video-pass-test-current-independent-focus2.log`.
- `mise run test`: exit 1, four of 40 sprite-cache tests failed at GPU fixture
  initialization; `.raven/video-pass-test-current-independent-suite2.log`.

All four commands ran in the foreground to terminal exit; logs include commands
and statuses. Xcode filesystem diagnostics and a mise cache warning occurred.
The first unit-test logging attempt completed its tests but failed to record a
terminal status due to a shell wrapper error; it is not evidence. The private
temporary run directory was cleaned. No manifest was published. Native
readback, the unchanged regressions and integrated stages remain unverified;
a working Metal environment and resolution of the fingerprint conflict are
needed to complete the requested checks.

# Independent verification — fresh test-node run, 2026-12-17

**Not approved.** The original rich-paint `.Metal` failure and pinned painter remain undiagnosed: the focused test stopped at `gt.init` returning `Unavailable` before entering the pass. No assertion or production code was changed in this run.

- Checker unit tests: 17 passed, exit 0; complete log `.raven/video-pass-test-fresh-unit.log`. Xcode filesystem diagnostics were emitted, so this is not a diagnostic-free integrated stage.
- Focused `rich_paint.ordered_clipped_text_retains_pins_until_terminal`: exit 1 at unavailable GPU fixture; complete log `.raven/video-pass-test-fresh-focused.log`.
- `mise run test`: exit 1, four of 40 sprite-cache tests failed at unavailable GPU fixture; complete log `.raven/video-pass-test-fresh-suite.log`.
- `check.py` without an evidence destination: exit 1 as required; complete log `.raven/video-pass-test-fresh-boundary.log`. This is a boundary check, not an integrated run. A valid-destination run would invoke Git in `gates.fingerprint`, contrary to the workflow's prohibition on Git operations; only the verify node may publish integrated evidence. No manifest was published by this run.

Commands ran in the foreground to terminal exit. The first three logs record the command and final status; the boundary log records the final status. A private temporary directory under the root resolved by `scripts/odin_paths.py` using `ODIN_BUILD_ROOT=/private/tmp/video-pass-independent-build` was cleaned. Xcode and mise diagnostics occurred. Native readback, unchanged regressions, and fresh integrated evidence remain unverified; an accessible Metal environment and resolution of the fingerprint/workflow conflict are required.

# Independent verification — test-node retry, 2026-12-17

**Not approved.** The focused rich-paint regression again failed at GPU fixture initialization, before reaching the prior `.Metal` failure. That failure and the pinned painter remain undiagnosed. No test or production assertions were changed.

- Checker unit tests: 16 passed, exit 0; `.raven/video-pass-test-node-retry-unit.log`.
- Focused `ordered_clipped_text_retains_pins_until_terminal`: exit 1, `gt.init` returned `Unavailable`; `.raven/video-pass-test-node-retry-focused.log`.
- `mise run test`: exit 1, four sprite-cache GPU fixture initialization failures; `.raven/video-pass-test-node-retry-suite.log`.
- Unchanged `mise run verify:video-region`: exit 1, three GPU initialization failures; `.raven/video-pass-test-node-retry-region.log`, `.raven/video-region-workflow.log`, `.raven/video-region.gkbwbneh/debug.log`.
- Unchanged `mise run test:rich-editor`: exit 1, pixel oracle GPU fixture initialization failed; `.raven/video-pass-test-node-retry-editor.log`.
- `check.py` boundary invocation without an evidence destination: exit 1 as expected; `.raven/video-pass-test-node-retry-checker-boundary.log`. This is not an integrated run. A valid-destination invocation would execute Git commands in `gates.fingerprint`, conflicting with the workflow's prohibition on Git operations. The test node must not publish a manifest. No fingerprint checks were bypassed and no integrated evidence was published.

Commands ran in the foreground to terminal exit; logs record commands and statuses. A private temporary directory under the path resolved by `scripts/odin_paths.py` with `ODIN_BUILD_ROOT=/private/tmp/video-pass-test-node-build` was cleaned. Xcode and mise diagnostics occurred. Native and integrated gates remain incomplete; a working Metal environment and resolution of the checker workflow conflict are required.

# Independent verification — current test-node run, 2026-12-17

**Not approved.** The original rich-paint `.Metal` failure and pinned painter remain unresolved: the focused retry failed at `gt.init` with `Unavailable` before reaching the assertion. Native readback and resource-lifetime behavior therefore remain unverified.

Added a regression for Xcode's `DVTFilePathFSEvents` and `DVTDeveloperPaths` failure diagnostics and corrected `gates.validate` to reject them in stage output, including mutation stages. The regression first failed on both examples (exit 1, `.raven/video-pass-test-session-red-corrected.log`); all 16 checker unit tests then passed (exit 0, `.raven/video-pass-test-session-unit.log`). The first test invocation used an incorrect import path and is not evidence (`.raven/video-pass-test-session-red.log`). This validation covers captured stage output; diagnostics emitted by an outer tool invocation are separately visible in the outer log.

- Updated `check.py`: exit 1 at vectors because captured Xcode diagnostics were rejected. Four Lean audits completed; the 18 decision tests themselves reported success, but their stage was rejected. Complete log `.raven/video-pass-test-final-session-check.log`; stage logs in `.raven/video-pass-test-final-session.f0vmeNmu`. No manifest was published. All later stages were unrun.
- Before the validator fix, the fresh checker exited 1 at debug video-pass tests after Lean, vectors, Quint, replay and dependency stages; complete log `.raven/video-pass-test-session-check.log`, stage logs `.raven/video-pass-test-session.C6wT1vSQ`. This partial run is not integrated evidence.
- `mise run test`: exit 1, four sprite-cache tests could not initialize the GPU fixture; `.raven/video-pass-test-session-final-suite.log`.
- Focused rich-paint regression: exit 1 at fixture initialization; `.raven/video-pass-test-session-focused.log`.
- Unchanged video-region regression: exit 1 at debug; `.raven/video-pass-test-session-region.log`, `.raven/video-region-workflow.log`, `.raven/video-region.sisxra3z/debug.log`.
- Unchanged rich-editor regression: exit 1 after its pixel oracle failed GPU fixture initialization; `.raven/video-pass-test-session-editor.log`.

All commands ran in the foreground to terminal exit; outer logs include commands and statuses. Xcode and mise diagnostics occurred. Temporary run directories were created under the root resolved by `scripts/odin_paths.py` with `ODIN_BUILD_ROOT=/private/tmp/video-pass-build` and cleaned. A working Metal and AVFoundation environment is required to investigate the original failure and complete native, mutation, editor and integrated gates. No existing assertions were weakened.

# Independent verification — 2026-12-17 final run

**Not approved.** The final integrated checker exited 1 in debug: six video-pass tests ran, with two failures (GPU fixture `Unavailable` and AVFoundation movie `startWriting` failure). The evidence directory `.raven/video-pass-test-final.6ogn4hi3` contains partial stage logs and no manifest. Speed, native, mutation and editor integrated stages did not run. The partial proof, model, replay and dependency results do not establish the entire reviewed host contract.

Added `geometry_signed_edge_boundaries`, an independent set of half-pixel, signed, maximum-edge and invalid-input examples, and updated the checker to require six video-pass tests in every applicable gate. The focused test passed (1 test, exit 0; `.raven/video-pass-test-current-edge.log`). It does not establish GPU behavior or the full floating-point domain.

- Checker unit tests: 14 passed, exit 0; `.raven/video-pass-test-current-final-boundary.log`.
- Standalone decisions before the new geometry test: 18 passed in each build, exit 0, with memory tracking; debug seed 76342922150450 and speed seed 76393472356949. Logs: `.raven/video-pass-test-current-debug.log` and `.raven/video-pass-test-current-speed.log`.
- Integrated checker after the test and count update: exit 1; `.raven/video-pass-test-current-final-checker.log`. Its four Lean checks, decision vectors, directed and seeded Quint replay and dependency commands reached successful terminal statuses before the failing debug package stage; see the distinct stage logs in `.raven/video-pass-test-final.6ogn4hi3`. This is partial evidence only.
- `mise run test` after the changes: exit 1; four of 40 sprite-cache tests failed because `gputest.init` returned `Unavailable`; `.raven/video-pass-test-current-final-suite.log`.
- Unchanged `mise run verify:video-region`: exit 1 in debug; `.raven/video-pass-test-current-region.log`, `.raven/video-region-workflow.log`, `.raven/video-region.wcxr_j63/debug.log`.
- Unchanged `mise run test:rich-editor`: exit 1; the parity executable trapped after reporting GPU fixture initialization failure; `.raven/video-pass-test-current-editor.log`.

These commands ran in the foreground to terminal exit; the logs include commands and final statuses. The private temporary run was cleaned. The initial attempt to create the default build-root run directory was denied, so subsequent runs resolved the checkout-specific root with `ODIN_BUILD_ROOT=/private/tmp/video-pass-build`. Mise cache and Xcode diagnostics were emitted. Native verification requires a working Metal and AVFoundation environment; no checks or assertions were weakened.

# Independent verification — latest test-node run

**Incomplete; not approved.** The checker remains a fail-closed placeholder;
production integration, connected proofs and replay, native checks, mutation
gates and evidence publication have not been established. No existing test
assertions were weakened. No test defect was identified in the observed failures.

- Evidence boundary: 10 tests passed, exit 0; `.raven/video-pass-test-latest-boundary.log`.
- Standalone decisions: 18 tests passed in each build with memory tracking,
  exit 0; debug seed 75479011554353 and speed seed 75514808009648. Logs:
  `.raven/video-pass-test-latest-debug.log` and `.raven/video-pass-test-latest-speed.log`.
  These exercise helpers only, not production integration or proof correspondence.
- Video-pass package: 2 of 5 tests failed, exit 1; GPU fixture returned
  `Unavailable` and offline movie writing failed at `startWriting`.
  `.raven/video-pass-test-latest-package.log`.
- `check.py`: exit 1, reporting seven unavailable gate groups;
  `.raven/video-pass-test-latest-checker.log`. Fresh evidence directory
  `.raven/video-pass-test-evidence.uTlbbzhL` remained empty; no manifest was published.
- `mise run test`: exit 1; four sprite-cache tests failed at GPU fixture
  initialization; `.raven/video-pass-test-latest-suite.log`.
- `mise run verify:video-region`: exit 1 in debug;
  `.raven/video-pass-test-latest-region.log`, `.raven/video-region-workflow.log`,
  and `.raven/video-region._tmv8jyr/debug.log`.
- `mise run test:rich-editor`: exit 1 at GPU fixture initialization;
  `.raven/video-pass-test-latest-editor.log`.

All commands ran in the foreground to terminal exit. Outer logs record the
commands and exit statuses; the private temporary run was cleaned. Mise and
Xcode diagnostics were emitted, so focused successes do not satisfy the
required diagnostic-free native gate. Missing production interfaces prevent
implementation of the specified end-to-end independent checks in this run.

# Independent verification — latest run

**Incomplete; not approved.** The checker remains a fail-closed placeholder and reports that the production adapter and editor consumer, connected proofs and vectors, lifecycle model and replay, native and mutation gates, and integrated evidence publisher are unavailable. These missing interfaces prevent the requested end-to-end verification. No test or checker code was changed in this run; no assertions were weakened.

- Evidence-boundary tests: 10 passed, exit 0; `.raven/video-pass-independent-final-boundary.log`.
- Standalone decisions: 18 passed in each of debug and speed, exit 0; `.raven/video-pass-independent-final-debug.log` and `.raven/video-pass-independent-final-speed.log`. Seeds: 74357953373890 and 74397607761443. These cover helpers, not integration or proof correspondence.
- Video-pass package: exit 1, two of five tests failed, including unavailable GPU initialization and offline movie writing; `.raven/video-pass-independent-final-package.log`.
- `check.py`: exit 1, seven unavailable gate groups; `.raven/video-pass-independent-final-checker.log`. No manifest was published in fresh `.raven/video-pass-independent-final.iqifzz_v`.
- `mise run test`: exit 1, four sprite-cache tests failed on unavailable GPU initialization; `.raven/video-pass-independent-final-suite.log`.
- `mise run verify:video-region`: exit 1; `.raven/video-pass-independent-final-region.log` and `.raven/video-region-workflow.log`.
- `mise run test:rich-editor`: exit 1, GPU fixture initialization failed; `.raven/video-pass-independent-final-editor.log`.
- `mise run test:rich-paint`: interrupted during optimized rich-layout compilation after the debug layout tests passed; no terminal task status was captured, so this check is inconclusive. `.raven/video-pass-independent-final-paint.log`.

The completed logs record commands and exit statuses. Commands ran in the foreground; the private temporary directory was cleaned. Mise and Xcode diagnostics also prevent treating standalone successes as clean integrated evidence.

# Independent verification — current run, 2026-12-17

**Incomplete; not approved.** The checker remains a fail-closed placeholder;
the shared-pass adapter, connected proof vectors and replay, native checks,
mutation gates and integrated evidence publisher are not complete. The missing
integration prevents the specified end-to-end tests. No test or checker code
was changed in this run, and no integrated manifest was published.

- Evidence-path tests: 10 passed, exit 0; `.raven/video-pass-independent-current-boundary.log`.
- Standalone decisions: 18 passed with memory tracking in each of debug and
  speed, exit 0; `.raven/video-pass-independent-current-debug.log` and
  `.raven/video-pass-independent-current-speed.log`. Seeds were 74357953373890
  and 74397607761443. These cover helpers, not integrated behavior.
- Video-pass package: exit 1; GPU fixture initialization and offline movie
  writing failed; `.raven/video-pass-independent-current-package.log`.
- `check.py`: exit 1, listing seven unavailable gate groups;
  `.raven/video-pass-independent-current-checker.log`. The fresh directory
  `.raven/video-pass-independent-fresh.35go0_ix` remained empty.
- `mise run test`: exit 1, four sprite-cache tests failed at GPU fixture
  initialization; `.raven/video-pass-independent-current-suite.log`.
- `mise run verify:video-region`: exit 1 in debug;
  `.raven/video-pass-independent-current-region.log`,
  `.raven/video-region-workflow.log`, and `.raven/video-region.u0dgp7n1/debug.log`.
- `mise run test:rich-editor`: exit 1 at GPU fixture initialization;
  `.raven/video-pass-independent-current-editor.log`.

Each outer log records the command and terminal exit status. Commands ran in
foreground and the private temporary directory was cleaned. Xcode and mise
diagnostics also prevent treating focused successes as clean integrated evidence.

# Independent verification — callback-guard retry, 2026-12-17

**Incomplete; not approved.** The integrated checker remains a fail-closed
placeholder; the production adapter and consumer, connected proofs and replay,
native checks, mutations and evidence publisher are incomplete. No manifest
was published. The fresh `.raven/video-pass-test-turn-kjso9tpb` stayed empty.

Added an independent CPU-only fractional-clip example in `geometry_test.odin`.
It checks that a full parent preserves the exact logical clip and pixel box;
it does not exercise the composer or prove clipping correctness generally.
The focused test passed (1 test, exit 0), with Xcode diagnostics, in
`.raven/video-pass-independent-turn-fractional.log`.

- Boundary tests: 10 passed, exit 0; `.raven/video-pass-independent-turn-boundary.log`.
- Standalone decisions: 18 passed in debug and speed, exit 0, with memory
  tracking; `.raven/video-pass-independent-turn-debug.log` and
  `.raven/video-pass-independent-turn-speed.log`. These cover helpers only.
- Video-pass package: exit 1; GPU fixture unavailable and offline movie writer
  failed to start. The callback guard assertion was not reached;
  `.raven/video-pass-independent-turn-package.log`.
- `check.py`: exit 1, seven unavailable gate groups;
  `.raven/video-pass-independent-turn-checker.log`.
- `mise run test`: exit 1, four sprite-cache tests failed at GPU fixture
  initialization; `.raven/video-pass-independent-turn-suite.log`.
- Video-region regression: exit 1 in debug;
  `.raven/video-pass-independent-turn-region.log`,
  `.raven/video-region-workflow.log`, `.raven/video-region.mx_h0r1m/debug.log`.
- Rich-editor regression: exit 1 on GPU fixture initialization;
  `.raven/video-pass-independent-turn-editor.log`.

Commands ran in the foreground to terminal exit, with complete outer logs and
exit statuses. Xcode and mise diagnostics also preclude the required clean
native evidence. The isolated temporary run was removed. The full suite ran
before the new test was added; the added test was run separately afterward.

# Independent verification — current test run, 2026-12-17

**Incomplete; not approved.** The production composer and editor consumer,
connected proofs and replay, native integration, mutation gates and evidence
publisher remain absent. `check.py` is a fail-closed placeholder, not the
specified integrated verifier. The missing interfaces prevent the requested
integration tests. No manifest was published.

Added `geometry_test.odin`: two independent examples check preservation of the
unclipped destination under a narrower parent, a disjoint parent, and refusal
of inconsistent clip metadata. They do not exercise a production composer or
GPU pixels. No existing assertions or checker behavior were weakened.

- Evidence-boundary tests: 10 passed, exit 0; `.raven/video-pass-test-current-independent-boundary.log`.
- Geometry package compile: exit 0; `.raven/video-pass-test-current-independent-geometry.log`.
- Geometry examples: 2 passed, exit 0; `.raven/video-pass-test-current-independent-geometry-tests.log`.
- Decisions: 18 passed in each of debug and speed, with memory tracking, exit 0; `.raven/video-pass-test-current-independent-debug.log` and `.raven/video-pass-test-current-independent-speed.log`. These test standalone helpers only.
- `check.py`: exit 1 and seven unavailable gate groups; `.raven/video-pass-test-current-independent-checker.log`. Fresh `.raven/video-pass-test-fresh-qn6ui96z` remained empty.
- `mise run test`: exit 1; four sprite-cache tests reported `gputest.init: Unavailable`; `.raven/video-pass-test-current-independent-suite.log`.
- `mise run verify:video-region`: exit 1 in debug; `.raven/video-pass-test-current-independent-region.log`, `.raven/video-region-workflow.log`, and `.raven/video-region.csrj_o2t/debug.log`.
- `mise run test:rich-editor`: exit 1 because the pixel oracle could not initialize its GPU fixture; `.raven/video-pass-test-current-independent-editor.log`.

All commands ran in the foreground through terminal exit; each outer log
records its status. Tool diagnostics occurred, so successful focused tests do
not meet the diagnostic-free integrated gate. Temporary run directories were
created beneath the root resolved by `scripts/odin_paths.py` and removed.

# Independent verification — 2026-12-17

**Incomplete; not approved.** The production shared-pass adapter and editor
consumer are absent, as are connected proof vectors, lifecycle model and replay,
native readback, mutation gates, and the integrated evidence publisher. The
checker is a fail-closed placeholder, not the specified integrated verifier.
These missing interfaces prevent the requested integration tests. No existing
assertions were weakened and no test or checker code was changed in this run.

- Evidence boundary: 10 tests passed, exit 0;
  `.raven/video-pass-independent-verified-20261217-boundary.log`.
- Standalone decisions: 16 tests passed in each of debug and speed, exit 0;
  `.raven/video-pass-independent-verified-20261217-debug.log` and
  `.raven/video-pass-independent-verified-20261217-speed.log`. These exercise
  helpers only and do not establish proof correspondence or adapter behavior.
- `check.py`: exit 1 with seven unavailable gate groups;
  `.raven/video-pass-independent-verified-20261217-check.log`. The fresh
  `.raven/video-pass-test-evidence.PdxZ4GGy` directory remained empty.
- `mise run test`: exit 1, four of 40 sprite-cache tests failed because
  `gputest.init` returned `Unavailable`;
  `.raven/video-pass-independent-verified-20261217-suite.log`.
- `mise run verify:video-region`: exit 1 in debug;
  `.raven/video-pass-independent-verified-20261217-region.log`,
  `.raven/video-region-workflow.log`, and `.raven/video-region.wd4lb9ne/debug.log`.
- `mise run test:rich-editor`: exit 1 because the pixel oracle could not
  initialize its GPU fixture;
  `.raven/video-pass-independent-verified-20261217-editor.log`.

All commands ran in the foreground; complete outer logs include terminal exit
statuses. Tool diagnostics appeared, so successful focused checks do not satisfy
the diagnostic-free integrated gate. The private temporary run was cleaned.
An initial harness attempt stopped after the boundary test due to a read-only
zsh variable; its incomplete `.raven/video-pass-independent-new-boundary.log`
is not counted as evidence. No integrated manifest was published.

# Independent verification — current run, 2026-12-17

**Incomplete; not approved.** The production shared-pass adapter and editor
consumer, connected proofs and vectors, lifecycle model and replay, native
readback, mutation gates, and integrated evidence publisher remain unavailable.
The checker remains a fail-closed placeholder. Missing production interfaces
prevent the requested integration tests; no test or checker assertions were
changed in this run.

- Evidence-boundary suite: 10 tests passed, exit 0;
  `.raven/video-pass-independent-actual-boundary.log`.
- Standalone decisions: 16 tests passed in each of debug and speed, with memory
  tracking, exit 0; `.raven/video-pass-independent-actual-debug.log` and
  `.raven/video-pass-independent-actual-speed.log`. These exercise helpers,
  not adapter behavior or correspondence to proofs; tool diagnostics occurred.
- `check.py`: exit 1, reporting seven unavailable gate groups;
  `.raven/video-pass-independent-actual-checker.log`. Fresh evidence directory
  `.raven/video-pass-independent-actual.4bjvwe7c` remained empty.
- `mise run test`: exit 1; four of 40 sprite-cache tests reported
  `gputest.init: Unavailable`; `.raven/video-pass-independent-actual-suite.log`.
- `mise run verify:video-region ::: test:rich-editor`: exit 1 in video-region
  debug; `.raven/video-pass-independent-actual-regressions.log`, with nested
  details in `.raven/video-region-workflow.log` and
  `.raven/video-region.pl6l9vpk/debug.log`. The editor task was not reached.
- Separate `mise run test:rich-editor`: exit 1 when the pixel oracle could not
  initialize the GPU fixture; `.raven/video-pass-independent-actual-editor.log`.

All commands ran in the foreground and outer logs record terminal exit statuses.
The private run directory under the root resolved with `odin_paths.py` was
cleaned. Diagnostics, native failures, and missing stages preclude integrated
approval; no manifest was published.

# Independent verification — latest run, 2026-12-17

**Incomplete; not approved.** The shared-pass adapter and editor consumer,
connected proofs and vectors, lifecycle model and replay, native readback,
mutation gates, and integrated evidence publisher remain unavailable. The
missing production interfaces prevent the requested integration tests; no test
or checker changes were made and no assertions were weakened.

- Evidence-boundary tests: 10 passed, exit 0; `.raven/video-pass-test-new-boundary.log`.
- Standalone decisions: 16 passed in both debug and speed, with memory tracking,
  exit 0; `.raven/video-pass-test-new-debug.log` and
  `.raven/video-pass-test-new-speed.log`. These do not verify the adapter or
  proof correspondence. The logs contain tool diagnostics.
- `check.py`: exit 1, reporting seven unavailable gate groups;
  `.raven/video-pass-test-new-check.log`. Fresh evidence directory
  `.raven/video-pass-test-new.bvxhbzc1` remained empty; no manifest was published.
- `mise run test`: exit 1, four sprite-cache tests reported `gputest.init:
  Unavailable`; `.raven/video-pass-test-new-suite.log`.
- `mise run verify:video-region`: exit 1 at debug;
  `.raven/video-pass-test-new-region.log`, `.raven/video-region-workflow.log`,
  and `.raven/video-region.w287xypx/debug.log`.
- `mise run test:rich-editor`: exit 1 after the GPU fixture failed to initialize;
  `.raven/video-pass-test-new-editor.log`.

Commands ran in the foreground, with terminal exit statuses in the logs. A
private run directory under the build root resolved by `scripts/odin_paths.py`
was cleaned afterward. Native failures, diagnostics and missing stages prevent
integrated approval.

# Independent verification — 2026-12-17 test-node run

**Incomplete; not approved.** The production shared-pass adapter and editor consumer, connected proofs and vectors, lifecycle model and replay, native readback, mutation gates, and integrated publisher are missing. These missing interfaces prevent the specified independent integration tests. No test assertions were weakened or production code changed.

- Evidence-boundary tests: 10 passed, exit 0; `.raven/video-pass-test-node-boundary.log`.
- Standalone decisions: 16 passed in each of debug and speed, exit 0, with allocation tracking; `.raven/video-pass-test-node-corrected-none.log` and `.raven/video-pass-test-node-corrected-speed.log`. These do not establish adapter behavior or proof correspondence. The initial invocations used an unsupported flag and exited 1; see `.raven/video-pass-test-node-debug.log` and `.raven/video-pass-test-node-speed.log`.
- `check.py`: exit 1 with seven unavailable gate groups; `.raven/video-pass-test-node-check.log`. Fresh evidence directory `.raven/video-pass-test-node.99deX8za` remained empty; no manifest was published.
- `mise run test`: exit 1, four sprite-cache tests reported `gputest.init: Unavailable`; `.raven/video-pass-test-node-suite.log`.
- `mise run verify:video-region`: exit 1 in debug, with three GPU fixture initialization failures; `.raven/video-pass-test-node-region.log`, `.raven/video-region-workflow.log`, and `.raven/video-region.0axr52cq/debug.log`.
- `mise run test:rich-editor`: exit 1 at GPU fixture initialization; `.raven/video-pass-test-node-editor.log`.

Commands ran in the foreground. Outer logs record commands and final exit statuses; the isolated temporary run directory was cleaned. Tool and native diagnostics occur in the logs, so even successful standalone checks do not satisfy the diagnostic-free native gate.

# Independent verification — current run, 2026-12-17

**Incomplete; not approved.** The production shared-pass adapter and editor
consumer, connected proofs and vectors, lifecycle model and replay, native
readback, mutation gates and integrated evidence publisher remain unavailable.
The checker fails closed; the missing interfaces prevent the specified
integration tests. No test defects were identified or assertions changed.

- Evidence boundary: 10 tests passed, exit 0; `.raven/video-pass-independent-boundary-current.log`.
- Standalone decision tests: 16 passed in each of debug and speed with memory
  tracking, both exit 0; `.raven/video-pass-independent-debug-current.log` and
  `.raven/video-pass-independent-speed-current.log`. These do not establish
  adapter behavior or proof correspondence; logs contain tool diagnostics.
- `check.py`: exit 1, reporting seven unavailable gate groups;
  `.raven/video-pass-independent-check-current.log`. The fresh evidence
  directory `.raven/video-pass-independent.mmdfp74k` remained empty.
- `mise run test`: exit 1; four sprite-cache tests reported `gputest.init:
  Unavailable`; `.raven/video-pass-independent-suite-current.log`.
- `mise run verify:video-region ::: test:rich-editor`: exit 1 at video-region
  debug; `.raven/video-pass-independent-regressions-current.log`, with detail
  in `.raven/video-region-workflow.log` and `.raven/video-region._bmu1c52/debug.log`.
- Separate `mise run test:rich-editor`: exit 1 after GPU fixture initialization
  failed; `.raven/video-pass-independent-editor-current.log`.

Commands ran in the foreground and each outer log records the final exit
status. A private temporary directory resolved using `odin_paths.py` was cleaned
on exit. Native failures, diagnostics and missing stages prevent approval; no
integrated evidence manifest was published.

# Independent verification — current test-node run, 2026-12-17

**Incomplete; not approved.** The production shared-pass adapter and editor
consumer, connected proofs and vectors, Quint model and replay, native readback,
mutation gates and integrated evidence publisher remain absent. `check.py` is
still a fail-closed placeholder. The missing interfaces prevent execution of the
requested integration tests; no assertions were weakened and no test or checker
code was changed in this run.

- Evidence-path tests: 10 passed, exit 0; `.raven/video-pass-turn-boundary.log`.
- Standalone decisions: 16 passed in each of debug and speed, memory tracking
  enabled, exit 0; `.raven/video-pass-turn-debug.log` and
  `.raven/video-pass-turn-speed.log`. These test helpers, not adapter behavior
  or proof correspondence; tool diagnostics appear in the logs.
- `check.py`: exit 1, listing seven unavailable gate groups;
  `.raven/video-pass-turn-checker.log`. Fresh evidence directory
  `.raven/video-pass-turn.o1iCbY68` remained empty; no manifest was published.
- `mise run test`: exit 1, four sprite-cache tests reported `gputest.init:
  Unavailable`; `.raven/video-pass-turn-suite.log`.
- `mise run verify:video-region`: exit 1 in debug;
  `.raven/video-pass-turn-region.log`, with stage details in
  `.raven/video-region-workflow.log` and `.raven/video-region.1ngz75nr/debug.log`.
- `mise run test:rich-editor`: exit 1 after GPU fixture initialization failed;
  `.raven/video-pass-turn-editor.log`.

Each outer log records the command and final exit status. Commands ran in the
foreground with a private temporary directory under a build root resolved by
`scripts/odin_paths.py`, which was cleaned after the commands exited. Native
failures, diagnostics and missing stages preclude integrated approval.

# Independent verification — current run, 2026-12-17

**Incomplete; not approved.** The shared-pass adapter and editor consumer,
connected proofs and vectors, lifecycle model and replay, native checks,
mutation controls, and integrated evidence publisher remain absent. The
checker remains a fail-closed placeholder. No test or checker code was changed;
the missing production interfaces prevent the requested integration tests.

- Evidence-boundary tests: 10 passed, exit 0; `.raven/video-pass-test-current-execution-boundary.log`.
- Standalone decisions: 16 passed in each of debug and speed, with memory
  tracking, exit 0; `.raven/video-pass-test-corrected-none.log` and
  `.raven/video-pass-test-corrected-speed.log`. These do not establish adapter
  behavior or proof correspondence. The first invocations used an unsupported
  flag and exited 1; their logs are `.raven/video-pass-test-current-execution-debug.log`
  and `.raven/video-pass-test-current-execution-speed.log`.
- `check.py`: exit 1, reporting seven unavailable gate groups;
  `.raven/video-pass-test-current-execution-check.log`. Fresh evidence directory
  `.raven/video-pass-test-run-beyqqwz6` remained empty; no manifest was published.
- `mise run test`: exit 1, four of 40 sprite-cache tests failed at
  `gputest.init: Unavailable`; `.raven/video-pass-test-current-execution-suite.log`.
- `mise run verify:video-region`: exit 1 in debug;
  `.raven/video-pass-test-current-execution-region.log`, with details in
  `.raven/video-region-workflow.log` and `.raven/video-region.dmr_urf9/debug.log`.
- `mise run test:rich-editor`: exit 1 when its pixel oracle could not initialize
  the GPU fixture; `.raven/video-pass-test-current-execution-editor.log`.

All outer logs contain the command and terminal exit status. Commands ran in the
foreground using a private temporary directory resolved by `odin_paths.py`,
then cleaned. Tool diagnostics, native failures and missing stages prevent
integrated approval. No assertions were weakened.

# Independent verification — latest test-node run, 2026-12-17

**Incomplete; not approved.** The shared-pass adapter and editor consumer,
connected proofs and vectors, lifecycle model and replay, native checks, mutation
controls and integrated evidence publisher remain missing. `check.py` is a
fail-closed placeholder. No test or checker code was changed, and no assertions
were weakened; the absent interfaces prevent the requested integration tests.

- Evidence-boundary suite: 10 tests passed, exit 0:
  `.raven/video-pass-test-owned-boundary.log`.
- Standalone decisions: 16 tests passed in each of debug and speed with memory
  tracking, both exit 0: `.raven/video-pass-test-owned-debug.log` and
  `.raven/video-pass-test-owned-speed.log`. They do not test the adapter or
  correspondence with proofs; logs contain tool diagnostics.
- `check.py`: exit 1, reporting seven unavailable gate groups:
  `.raven/video-pass-test-owned-check.log`. Fresh evidence directory
  `.raven/video-pass-test-owned-49394vnv` remained empty; no manifest was published.
- `mise run test`: exit 1, four of 40 sprite-cache tests failed because
  `gputest.init` returned `Unavailable`: `.raven/video-pass-test-owned-suite.log`.
- `mise run verify:video-region`: exit 1 in debug:
  `.raven/video-pass-test-owned-region.log`, with nested output in
  `.raven/video-region-workflow.log` and `.raven/video-region.tu4qosv9/debug.log`.
- `mise run test:rich-editor`: exit 1 because the pixel oracle GPU fixture
  failed initialization: `.raven/video-pass-test-owned-editor.log`.

All outer logs record the command and terminal exit status. Commands ran in the
foreground with a private temporary directory resolved via `odin_paths.py` and
cleaned after execution. Native failures, diagnostics and missing stages prevent
integrated approval.

# Independent verification — 2026-12-17, latest test-node execution

**Incomplete; not approved.** The production adapter and consumer, connected
proofs and vectors, lifecycle model and replay, native checks, mutation gates,
and integrated publisher remain missing. `check.py` is a fail-closed placeholder.
No new tests or checker changes were made; the required integration interfaces
are absent. No assertions were weakened and no manifest was published.

- Evidence boundary: 10 tests passed, exit 0,
  `.raven/video-pass-independent-execution2-boundary.log`.
- Standalone decisions: 15 tests passed in each of debug and speed with memory
  tracking, exit 0, `.raven/video-pass-independent-execution2-debug.log` and
  `.raven/video-pass-independent-execution2-speed.log`. These do not establish
  adapter behavior or correspondence to the Lean proofs. Both runs emitted
  tool diagnostics.
- `check.py`: exit 1, reporting seven unavailable gate groups,
  `.raven/video-pass-independent-execution2-check.log`. The fresh evidence
  directory `.raven/video-pass-independent-execution-i44at4g7` remained empty.
- `mise run test`: exit 1, four of 40 sprite-cache tests failed with
  `gputest.init: Unavailable`, `.raven/video-pass-independent-execution2-suite.log`.
- `mise run verify:video-region ::: test:rich-editor`: exit 1 in the
  video-region debug stage, `.raven/video-pass-independent-execution2-regressions.log`;
  nested details are in `.raven/video-region-workflow.log` and
  `.raven/video-region.wqjf127c/debug.log`.
- Separate `mise run test:rich-editor`: exit 1 when the pixel oracle could not
  initialize its GPU fixture, `.raven/video-pass-independent-execution2-editor.log`.

The outer logs include commands and terminal statuses. Runs used an isolated
temporary directory under a build root resolved by `scripts/odin_paths.py` and
cleaned after all commands exited. Missing stages, native failures, and tool
diagnostics prevent integrated approval.

# Independent verification — current run, 2026-12-17

**Incomplete; not approved.** The shared-pass adapter and editor consumer, connected proof vectors, lifecycle model and production replay, native readback, mutation gates and integrated publisher are missing. `check.py` is a fail-closed placeholder rather than the specified integrated verifier. No new tests or checker changes were made in this run: the integration entry points to test are absent. No assertions were weakened.

- Evidence-boundary tests: 10 passed, exit 0, `.raven/video-pass-test-final-boundary.log`.
- Standalone decisions: 15 passed with memory tracking in each of debug and speed, exit 0, `.raven/video-pass-test-final-none.log` and `.raven/video-pass-test-final-speed.log`. They exercise helpers, not adapter behavior or proof correspondence. Logs contain Xcode or mise diagnostics.
- `check.py`: exit 1, listing seven unavailable gate groups, `.raven/video-pass-test-final-check.log`. Fresh `.raven/video-pass-test-turn-pirem0am` remained empty; no manifest was published.
- `mise run test`: exit 1, four of 40 sprite-cache tests reported `gputest.init: Unavailable`, `.raven/video-pass-test-final-suite.log`.
- `mise run verify:video-region`: exit 1 in debug, `.raven/video-pass-test-final-region.log`; nested evidence `.raven/video-region-workflow.log` and `.raven/video-region.gjo527i5/debug.log`.
- `mise run test:rich-editor`: exit 1 when the pixel oracle reported GPU fixture initialization failure, `.raven/video-pass-test-final-editor.log`.

All outer logs contain the command and final exit status. The runs used a private build root resolved through `scripts/odin_paths.py` and a cleaned private run directory. The native failures, diagnostics and missing stages prevent integrated approval.

# Independent verification — latest run

**Incomplete; not approved.** The production shared-pass adapter and editor consumer, connected proofs and vectors, lifecycle model and replay, native readback, mutation gates and integrated publisher remain missing. `check.py` remains a fail-closed placeholder, not the requested integrated verifier. No tests or checker changes were made: the production interfaces and stages needed for the integrated checks are absent. No assertions were weakened and no manifest was published.

- Evidence-boundary tests: 10 passed, exit 0, `.raven/video-pass-independent-new-boundary.log`.
- Standalone decisions: 15 passed with memory tracking in each of debug and speed, exit 0, `.raven/video-pass-independent-corrected-none.log` and `.raven/video-pass-independent-corrected-speed.log`. These do not verify the adapter or proof correspondence. Logs contain Xcode or mise diagnostics. The first invocations used an unsupported flag and exited 1, recorded in `.raven/video-pass-independent-new-debug.log` and `.raven/video-pass-independent-new-speed.log`.
- `check.py`: exit 1, reporting seven unavailable gate groups, `.raven/video-pass-independent-new-check.log`. The fresh `.raven/video-pass-test-fresh-d_80tzvs` remained empty.
- `mise run test`: exit 1, four of 40 sprite-cache tests failed at `gputest.init: Unavailable`, `.raven/video-pass-independent-new-suite.log`.
- `mise run verify:video-region`: exit 1 at debug, `.raven/video-pass-independent-new-region.log`, with details in `.raven/video-region-workflow.log` and `.raven/video-region.af4nc8g6/debug.log`.
- `mise run test:rich-editor`: exit 1 when the pixel oracle failed GPU fixture initialization, `.raven/video-pass-independent-new-editor.log`.

All outer logs include command and terminal exit status. Runs used a private build root resolved by `scripts/odin_paths.py` and a cleaned private run directory. Native failures, diagnostics and missing stages prevent integrated approval.

# Independent verification — current test-node run

**Incomplete; not approved.** The shared-pass adapter and editor consumer, connected proofs and vectors, lifecycle model and replay, native readback, mutation gates, and integrated publisher remain absent. `check.py` is a fail-closed placeholder, not the specified integrated verifier. No test or checker code was changed; the missing production interfaces prevent the requested integration checks. No assertions were weakened and no manifest was published.

- Evidence boundary: 10 tests passed, exit 0, `.raven/video-pass-test-current-boundary2.log`.
- Standalone decisions: 15 tests passed with memory tracking in each of debug and speed, exit 0, `.raven/video-pass-test-current-debug2.log` and `.raven/video-pass-test-current-speed2.log`. These do not establish adapter behavior or proof correspondence; the logs contain tool diagnostics.
- `check.py`: exit 1, reporting seven unavailable gate groups, `.raven/video-pass-test-current-check2.log`. The fresh evidence directory `.raven/video-pass-test-current.n6l0dvee` remained empty.
- `mise run test`: exit 1, four sprite-cache tests reported `gputest.init: Unavailable`, `.raven/video-pass-test-current-suite2.log`.
- `mise run verify:video-region`: exit 1 at debug, `.raven/video-pass-test-current-region2.log`, with details in `.raven/video-region-workflow.log` and `.raven/video-region.62kmc279/debug.log`.
- `mise run test:rich-editor`: exit 1 when the pixel oracle could not initialize the GPU fixture, `.raven/video-pass-test-current-editor2.log`.

All outer logs include command and terminal exit status. Runs used a private build root resolved by `scripts/odin_paths.py` and a cleaned private run directory. Missing stages, native failures and diagnostics prevent integrated approval.

# Independent verification — 2026-12-17 current run

**Incomplete; not approved.** The shared-pass adapter and editor consumer,
connected proofs and vectors, lifecycle model and replay, native readback,
mutation gates and integrated publisher are absent. `check.py` remains a
fail-closed placeholder; the requested integration tests and verifier cannot
be completed against the missing production interfaces. No tests or checker
code were changed, no assertions were weakened, and no manifest was published.

- Evidence-boundary suite: 10 tests passed, exit 0,
  `.raven/video-pass-independent-final2-boundary.log`.
- Standalone decisions: 15 tests passed with memory tracking in each of debug
  and speed, both exit 0, `.raven/video-pass-independent-final2-debug.log`
  and `.raven/video-pass-independent-final2-speed.log`. These do not test
  the adapter or correspondence with the proofs; the logs contain environment
  diagnostics.
- `check.py`: exit 1, reporting seven unavailable gate groups,
  `.raven/video-pass-independent-final2-checker.log`. Its fresh evidence
  directory `.raven/video-pass-independent-final2.7bwhg2q7` remained empty.
- `mise run test`: exit 1, four sprite-cache tests failed at
  `gputest.init: Unavailable`, `.raven/video-pass-independent-final2-suite.log`.
- `mise run verify:video-region`: exit 1 at debug,
  `.raven/video-pass-independent-final2-region.log`, with details in
  `.raven/video-region-workflow.log` and `.raven/video-region.pmtsk50z/debug.log`.
- `mise run test:rich-editor`: exit 1 when its pixel oracle failed to initialize
  the GPU fixture, `.raven/video-pass-independent-final2-editor.log`.

The outer logs contain commands and terminal statuses. Runs used a private
temporary directory under a build root resolved by `scripts/odin_paths.py`;
the private run directory was removed after all processes exited. Missing
stages, native failures and diagnostics prevent integrated approval.

# Independent verification — latest execution

**Incomplete; not approved.** The production shared-pass adapter and consumer,
connected proofs and vectors, lifecycle model and replay, native readback,
mutation gates and integrated publisher remain absent. `check.py` is a
fail-closed placeholder, not the requested integrated verifier. No new test or
checker implementation was made; the required integration entry points do not
exist. No assertions were weakened and no manifest was published.

- Evidence-boundary tests: 10 passed, exit 0, `.raven/video-pass-test-execution-boundary.log`.
- Standalone decisions: 15 passed with memory tracking in each of debug and
  speed, exit 0, `.raven/video-pass-test-execution-debug.log` and
  `.raven/video-pass-test-execution-speed.log`. These do not verify the adapter
  or proof correspondence; logs contain Xcode or mise diagnostics.
- `check.py`: exit 1, listing seven unavailable gate groups,
  `.raven/video-pass-test-execution-check.log`. Its fresh evidence directory
  remained empty.
- `mise run test`: exit 1, with four sprite-cache GPU fixture initialization
  failures, `.raven/video-pass-test-execution-suite.log`.
- `mise run verify:video-region ::: test:rich-editor`: exit 1 at video-region,
  before editor, `.raven/video-pass-test-execution-regressions.log`. The nested
  `.raven/video-region.4dy8z9le/debug.log` records three GPU fixture failures;
  `.raven/video-region-workflow.log` records the stage status.
- Separate `mise run test:rich-editor`: exit 1 after the pixel oracle's GPU
  fixture failed to initialize, `.raven/video-pass-test-execution-editor.log`.

The outer logs contain command output and terminal statuses. The isolated run
used `ODIN_BUILD_ROOT=/private/tmp/odin-video-pass-independent`, resolved via
`scripts/odin_paths.py`, and a cleaned private temporary directory. Missing
gates, native failures and diagnostics prevent integrated approval.

# Independent verification — latest run

**Incomplete; not approved.** The production shared-pass adapter and editor consumer, connected proofs and vectors, lifecycle model and replay, native readback, mutation gates, and integrated evidence publisher remain absent. `check.py` is a fail-closed placeholder, not the specified integrated verifier. No new test or checker implementation was added in this run; the production interfaces and verification stages needed for the requested integration checks are missing. No checks were weakened.

- Evidence boundary: 10 tests passed, exit 0, `.raven/video-pass-test-owned-boundary.log`.
- Standalone decisions: 15 tests passed with memory tracking in each of debug and speed, exit 0, `.raven/video-pass-test-owned-debug.log` and `.raven/video-pass-test-owned-speed.log`. These do not establish adapter behavior or proof correspondence. Debug emitted Xcode diagnostics.
- `check.py`: exit 1, reporting seven unavailable gate groups, `.raven/video-pass-test-owned-checker.log`. Fresh `.raven/video-pass-test-owned-mcego_d4` remained empty; no manifest was published.
- `mise run test`: exit 1; four sprite-cache tests reported `gputest.init: Unavailable`, `.raven/video-pass-test-owned-suite.log`.
- `mise run verify:video-region ::: test:rich-editor`: exit 1 in video-region, before editor, `.raven/video-pass-test-owned-regressions.log`; nested logs `.raven/video-region-workflow.log` and `.raven/video-region.t3jhahl1/debug.log`.
- Separate `mise run test:rich-editor`: exit 1 after GPU fixture initialization failed, `.raven/video-pass-test-owned-editor.log`.

All outer logs include the commands and terminal exit statuses. The isolated run used `ODIN_BUILD_ROOT=/private/tmp/odin-video-pass-check`, resolved by `scripts/odin_paths.py`, and a cleaned private temporary directory. Native diagnostics, failed regressions and missing stages preclude integrated approval.

# Independent test report — current session

**Incomplete; not approved.** The production shared-pass adapter and editor consumer, connected proofs and vectors, Quint lifecycle and production replay, native readback, mutation gates, and integrated evidence publisher remain unavailable. `check.py` is a fail-closed placeholder, not the specified integrated verifier. No new test or checker code was added; the production integration stages needed to execute those tests do not exist. No checks were weakened.

- Evidence-boundary tests: 9 passed, exit 0; `.raven/video-pass-independent-session-boundary.log`.
- Standalone decisions: 15 tests passed with memory tracking in each of debug and speed, exit 0; `.raven/video-pass-independent-session-debug.log` and `.raven/video-pass-independent-session-speed.log`. These cover isolated helpers, not the adapter or proof correspondence. Logs include Xcode or mise diagnostics.
- `check.py`: exit 1, listing seven unavailable gate groups; `.raven/video-pass-independent-session-checker.log`. Fresh evidence directory `.raven/video-pass-independent-session-b0u4e5hs` remained empty; no manifest was published.
- `mise run test`: exit 1; four sprite-cache tests reported `gputest.init: Unavailable`; `.raven/video-pass-independent-session-suite.log`.
- `mise run verify:video-region`: exit 1 at debug; `.raven/video-pass-independent-session-region.log`, `.raven/video-region-workflow.log`, and `.raven/video-region.qken9r1l/debug.log`.
- `mise run test:rich-editor`: exit 1 when the oracle reported GPU fixture initialization failure; `.raven/video-pass-independent-session-editor.log`.

The outer logs include complete command output and terminal exit status. The default build root refused creation of a private run directory, so these runs used `ODIN_BUILD_ROOT=/private/tmp/odin-video-pass`, resolved with `scripts/odin_paths.py`, and a cleaned private run directory. The missing stages and failed native regressions prevent integrated approval.

# Independent test report — 2026-12-17 latest execution

**Incomplete; not approved.** The shared-pass adapter and editor consumer are absent, along with connected proofs and vectors, the Quint lifecycle and production replay, native readback, mutation gates and the integrated evidence publisher. `check.py` is still a fail-closed placeholder. The existing independent tests were executed; no new integration tests or checker implementation were added because their production entry points and stages do not exist. No checks were weakened.

- Evidence boundary: 9 tests passed, exit 0, `.raven/video-pass-independent-exec-boundary.log`.
- Standalone decisions: 15 tests passed in each of debug and speed with memory tracking, exit 0, `.raven/video-pass-independent-exec-debug.log` and `.raven/video-pass-independent-exec-speed.log`. These cover isolated helpers, not the adapter or proof correspondence. The debug run emitted Xcode diagnostics.
- `check.py`: exit 1 with seven unavailable gate groups, `.raven/video-pass-independent-exec-checker.log`. The fresh `.raven/video-pass-test-fresh-7iaizoh2` remained empty; no manifest was published.
- `mise run test`: exit 1; four sprite-cache tests failed at `gputest.init: Unavailable`, `.raven/video-pass-independent-exec-suite.log`.
- `mise run verify:video-region`: exit 1 in debug, `.raven/video-pass-independent-exec-region.log`, `.raven/video-region-workflow.log`, and `.raven/video-region.td_8nmq2/debug.log`.
- `mise run test:rich-editor`: exit 1 at GPU fixture initialization, `.raven/video-pass-independent-exec-editor.log`.

All outer logs include the complete command output and terminal exit status. Native diagnostics, failed regressions and missing stages prevent integrated approval.

# Independent test report — 2026-12-17 current verification

**Incomplete; not approved.** The production shared-pass adapter and editor consumer, connected proofs and vectors, Quint model and production replay, native readback, mutation gates and integrated evidence publisher remain absent. `check.py` remains a fail-closed placeholder, not the specified verifier. No test or checker implementation was added in this run: the production entry points and verification stages needed for the requested integration tests do not exist. No assertions were weakened.

- Evidence boundary: 9 tests passed, exit 0, `.raven/video-pass-test-turn-boundary.log`.
- Standalone decisions: 15 tests passed in each of debug and speed with memory tracking, exit 0, `.raven/video-pass-test-turn-debug.log` and `.raven/video-pass-test-turn-speed.log`. These do not establish adapter behavior or proof correspondence. The debug run emitted Xcode diagnostics.
- `check.py`: exit 1, reporting seven unavailable gate groups, `.raven/video-pass-test-turn-checker.log`. Fresh evidence directory `.raven/video-pass-test-turn.3e8lNOyt` remained empty; no manifest was published.
- `mise run test`: exit 1; four sprite-cache tests could not initialize the GPU fixture, `.raven/video-pass-test-turn-suite.log`.
- `mise run verify:video-region`: exit 1 in debug, `.raven/video-pass-test-turn-region.log`, `.raven/video-region-workflow.log`, and `.raven/video-region.jkl7ww84/debug.log`.
- `mise run test:rich-editor`: exit 1 at GPU fixture initialization, `.raven/video-pass-test-turn-editor.log`.

The outer logs record the terminal exit statuses. Native diagnostics and the missing stages prevent integrated approval.

# Independent test report — current run

**Incomplete; not approved.** The shared-pass adapter and editor consumer, connected proofs and vectors, lifecycle model and production replay, native readback, mutation gates and integrated evidence publisher remain absent. The existing `check.py` is a fail-closed placeholder, not the specified verifier. No tests or checker changes were made in this run; the absent production entry points prevent the requested integration tests. No assertions were weakened.

- Evidence-boundary suite: 9 passed, exit 0; `.raven/video-pass-independent-now-boundary.log`.
- Standalone decisions: 15 passed with memory tracking in each of debug and speed, both exit 0; `.raven/video-pass-independent-now-debug.log` and `.raven/video-pass-independent-now-speed.log`. These cover isolated helpers, not the adapter. Xcode diagnostics appeared in the debug log.
- `check.py`: exit 1, reporting seven unavailable gate groups; `.raven/video-pass-independent-now-checker.log`. Fresh `.raven/video-pass-independent-now.m2Jd7WXn` remained empty; no manifest was published.
- `mise run test`: exit 1; four sprite-cache tests reported `gputest.init: Unavailable`; `.raven/video-pass-independent-now-suite.log`.
- `mise run verify:video-region ::: test:rich-editor`: exit 1 in video-region, before editor; `.raven/video-pass-independent-now-regressions.log`, `.raven/video-region-workflow.log`, and `.raven/video-region.fivlszv2/debug.log`.
- Separately, `mise run test:rich-editor`: exit 1 at GPU fixture initialization; `.raven/video-pass-independent-now-editor.log`.

All outer logs include terminal exit statuses. These results do not establish native rendering, resource lifetime, replay, mutation resistance or editor integration.

# Independent test report — latest run

**Incomplete; not approved.** The shared-pass adapter and editor consumer are absent, as are the connected proofs and vectors, lifecycle model and production replay, native readback, mutation gates, and integrated evidence publisher. The existing `check.py` is a fail-closed placeholder, not the specified verifier. No new integration test or checker implementation was added in this run; the missing production entry points prevent exercising the requested behavior. No assertions were weakened.

- Evidence-boundary tests: 9 passed, exit 0; `.raven/video-pass-test-review-boundary.log`.
- Standalone decisions: 15 passed with memory tracking in each of debug and speed, exit 0; `.raven/video-pass-test-review-none.log` and `.raven/video-pass-test-review-speed.log`. These cover isolated helpers, not the missing adapter. The debug run emitted Xcode diagnostics.
- `check.py`: exit 1; `.raven/video-pass-test-review-checker.log`. It reported seven unavailable gate groups, and the fresh `.raven/video-pass-independent-final-wpongeyj` remained empty. No manifest was published.
- `mise run test`: exit 1; four of 40 sprite-cache tests failed because `gputest.init` returned `Unavailable`. Complete log: `.raven/video-pass-test-review-suite.log`.
- `mise run verify:video-region`: exit 1 at debug; `.raven/video-pass-test-review-region.log`, `.raven/video-region-workflow.log`, and `.raven/video-region.96iiys7c/debug.log`.
- `mise run test:rich-editor`: exit 1 at GPU fixture initialization; `.raven/video-pass-test-review-editor.log`.

All outer logs include final exit statuses. These results do not establish native rendering, resource lifetime, replay, mutation resistance or editor integration.

# Independent test report

Verification retry, 2026-12-17: **incomplete; not approved**. No new tests or
checker implementation were added: the production adapter and its required
integration stages remain absent, so a complete independent test cannot be
implemented against them yet. The existing checker remains a fail-closed
placeholder, not the specified integrated verifier.

- The evidence-boundary suite passed 9 tests, exit 0
  (`.raven/video-pass-independent-latest-python.log`).
- The standalone decisions suite passed 15 tests with memory tracking in each
  of debug and speed, both exit 0 (`.raven/video-pass-independent-latest-debug.log`,
  `.raven/video-pass-independent-latest-speed.log`). These do not verify the
  missing adapter or proof correspondence. The debug log includes Xcode diagnostics.
- `check.py` exited 1 and reported seven unavailable gate groups
  (`.raven/video-pass-independent-latest-check.log`). The fresh destination
  `.raven/video-pass-independent-latest.ify3nwih` remained empty; no manifest
  was published.
- `mise run test` exited 1: four sprite-cache tests failed at GPU fixture
  initialization (`.raven/video-pass-independent-latest-suite.log`).
- `mise run verify:video-region` exited 1 at debug
  (`.raven/video-pass-independent-latest-region.log`,
  `.raven/video-region-workflow.log`, `.raven/video-region.amiz5qws/debug.log`).
  `mise run test:rich-editor` exited 1 at GPU fixture initialization
  (`.raven/video-pass-independent-latest-editor.log`).

The adapter and editor consumer, connected proofs and vectors, Quint lifecycle
and production replay, native readback, mutation gates, and integrated evidence
publisher remain unavailable. These failures and omissions prevent approval.
All listed outer logs record terminal exit statuses.

Independent verification, 2026-12-17: **incomplete; not approved**. Added an
independent boundary test invoking `check.py` from the evidence directory;
it checks that the checker locates the repository, reports the missing adapter,
and leaves the directory empty. The Python boundary suite passed 9 tests,
exit 0 (`.raven/video-pass-independent-current-python-new.log`).

The standalone decisions suite passed 15 tests with memory tracking in both
debug and speed, exit 0 (`.raven/video-pass-independent-current-debug.log`,
`.raven/video-pass-independent-current-speed.log`). These exercise isolated
helpers, not the missing production adapter or proof correspondence; the logs
include environment diagnostics.

`check.py` exited 1 (`.raven/video-pass-independent-current-check.log`),
reporting all seven unavailable gate groups. The fresh evidence directory
`.raven/video-pass-test-independent-yhq5nzmc` remained empty. No manifest was
published. The checker remains a fail-closed placeholder: the adapter, editor
consumer, connected proofs and vectors, Quint lifecycle and replay, native
readback, mutation checks and integrated publisher are missing.

`mise run test` exited 1 after four sprite-cache tests failed at GPU fixture
initialization (`.raven/video-pass-independent-current-suite.log`). The unchanged
video-region regression exited 1 at debug (`.raven/video-pass-independent-current-region.log`,
`.raven/video-region-workflow.log`, `.raven/video-region.zs9wr_6z/debug.log`).
The editor regression exited 1 at GPU fixture initialization
(`.raven/video-pass-independent-current-editor.log`). The outer logs include
terminal exit statuses; these failures and the missing gates prevent approval.

Independent verification, 2026-12-17: **incomplete; not approved**. The
existing independent evidence-boundary suite passed 8 tests (exit 0;
`.raven/video-pass-independent-execution-python.log`). The standalone decision
suite passed 15 tests with memory tracking in each of debug and speed (exit 0;
`.raven/video-pass-independent-execution-debug.log` and
`.raven/video-pass-independent-execution-speed.log`). These cover isolated
helpers, not the missing production integration or proof correspondence; the
logs contain Xcode or mise diagnostics. No new tests were added in this run.

`check.py` exited 1 and listed all seven unavailable gate groups
(`.raven/video-pass-independent-execution-check.log`). Its fresh destination
`.raven/video-pass-independent-run-2mms3jfk` remained empty. The checker is a
fail-closed placeholder, and the shared-pass adapter and editor consumer,
connected proofs and vectors, lifecycle model and replay, native readback,
mutation gates and integrated publisher remain absent. No manifest was published.

`mise run test` exited 1 after four sprite-cache tests reported `gputest.init:
Unavailable` (`.raven/video-pass-independent-execution-suite.log`). The unchanged
combined video-region and editor command exited 1 at video-region debug before
the editor task (`.raven/video-pass-independent-execution-regressions.log`,
`.raven/video-region-workflow.log`, `.raven/video-region.fn627le6/debug.log`).
The separately run editor task exited 1 at GPU fixture initialization
(`.raven/video-pass-independent-execution-editor.log`). All outer logs record
terminal exit statuses; these results do not satisfy the acceptance gates.

Independent verification, 2026-12-17: **incomplete; not approved**. Added a
boundary test that checks a fresh evidence directory remains empty and a sibling
manifest remains unchanged when the checker fails. The Python boundary suite
passed seven tests (exit 0; `.raven/video-pass-independent-new-python.log`).
The standalone decisions tests passed 15 tests with memory tracking in each of
debug and speed (exit 0; `.raven/video-pass-independent-new-debug.log` and
`.raven/video-pass-independent-new-speed.log`). These tests do not establish
production integration or correspondence to the abstract proofs.

With fresh absolute empty `.raven/video-pass-independent-new-dedp_qs6`,
`check.py` exited 1 and listed all seven unavailable gate groups
(`.raven/video-pass-independent-new-check.log`). The directory remained empty;
no manifest was published. The checker remains a fail-closed placeholder, and
the adapter, editor consumer, connected proofs and vectors, lifecycle model and
production replay, native readback, mutation gates and publisher are absent.

`mise run test` exited 1: four of 40 sprite-cache tests could not initialize
`gputest` (`.raven/video-pass-independent-new-suite.log`). The unchanged
video-region regression exited 1 at debug (`.raven/video-pass-independent-new-region.log`,
detail `.raven/video-region.gw8khn2k/debug.log`). The editor regression exited
1 at GPU fixture initialization (`.raven/video-pass-independent-new-editor.log`).
The rich-paint regression exited 1 with 56 of 87 tests failing, including
unavailable GPU fixtures (`.raven/video-pass-independent-new-paint.log`). Its
100-trace replay reported no leaks or bad frees, but does not cover the absent
video-pass adapter. All outer logs record final exit statuses; native diagnostics
and the missing gates prevent acceptance.

Independent verification, 2026-12-17: **incomplete; not approved**. Added a
test that checks both the failure flag and zero returned identity for a nil
serial counter. The standalone decisions suite passed 15 tests in both debug
and speed (exit 0; `.raven/video-pass-test-turn-debug.log` and
`.raven/video-pass-test-turn-speed.log`). The evidence-boundary Python suite
passed six tests (exit 0; `.raven/video-pass-test-turn-python.log`). These
checks cover helpers, not the missing production adapter or proof correspondence.
The logs include environment diagnostics, so they do not satisfy the integrated
diagnostic-free gate.

With a fresh empty evidence directory, `check.py` exited 1 and listed all seven
missing gate groups (`.raven/video-pass-test-turn-check.log`). The directory
`.raven/video-pass-test-turn.h832g_4s` remained empty; no manifest was published.
The checker is still a fail-closed placeholder, not the required integrated
verifier. The adapter, editor consumer, connected proofs and vectors, lifecycle
model and replay, native readback, mutation controls and publisher remain absent.

`mise run test` exited 1: four of 40 sprite-cache tests could not initialize
the GPU (`.raven/video-pass-test-turn-suite.log`). The unchanged video-region
regression exited 1 at its debug stage (`.raven/video-pass-test-turn-region.log`,
details `.raven/video-region.q2xkbn2g/debug.log`). The separately run editor
regression exited 1 at GPU fixture initialization (`.raven/video-pass-test-turn-editor.log`).
The rich-paint regression exited 1, with 56 of 87 tests failing in its debug
run (`.raven/video-pass-test-turn-paint.log`); the failures include unavailable
GPU fixtures. All outer logs include final exit statuses. These failures and
the absent gates prevent approval.

Independent verification, 2026-12-16: **incomplete; not approved**. Added a
boundary regression confirming that an existing sibling whose name starts with
`.raven` is not an evidence destination. The Python boundary suite passed six
tests (exit 0; `.raven/video-pass-independent-final-python-updated.log`). The
standalone decisions suite passed 14 tests with memory tracking in both debug
and speed (exit 0; `.raven/video-pass-independent-final-debug.log` and
`.raven/video-pass-independent-final-speed.log`). Debug emitted Xcode
diagnostics; both emitted a mise cache warning. These tests do not exercise the
missing adapter or establish correspondence with the abstract proofs.

With a fresh absolute empty directory under `.raven`, `check.py` exited 1,
reported the seven unavailable gate groups and left the directory empty
(`.raven/video-pass-independent-final-check.log`). It remains a fail-closed
placeholder; no integrated evidence was published. The production adapter and
consumer, connected proofs and vectors, Quint lifecycle and production replay,
native readback, mutation controls and integrated publisher remain missing.

`mise run test` exited 1 after four sprite-cache tests could not initialize the
GPU fixture (`.raven/video-pass-independent-final-suite.log`). The unchanged
combined regression command exited 1 in video-region before reaching the
editor and painter (`.raven/video-pass-independent-final-regressions.log`,
details `.raven/video-region-workflow.log`). The separately run editor task
exited 1 (`.raven/video-pass-independent-final-editor.log`); the separate
rich-paint task exited 1 with GPU fixture failures
(`.raven/video-pass-independent-final-paint.log`). These are not passing native
or regression evidence. Each outer log records its final status.

Independent verification, 2026-12-16: **incomplete; not approved**. Added
an exhaustive ownership-state test: it enumerates all 288 combinations of the
six disposition phases, three holds and four Boolean fields, compares them
with independently listed reachable states, and checks that every action
refuses and preserves each unreachable state. It does not exercise the absent
adapter. The decisions suite passed 14 tests with memory tracking in debug and
speed, both exit 0; complete logs `.raven/video-pass-independent-exhaustive-debug.log`
and `.raven/video-pass-independent-exhaustive-speed.log`. Debug emitted Xcode
diagnostics; both emitted a mise cache warning. The checker boundary suite passed
five tests, exit 0 (`.raven/video-pass-independent-exhaustive-python.log`).

With a fresh empty absolute directory under `.raven`, `check.py` exited 1,
listed seven unavailable gate groups and left the directory empty (complete
log `.raven/video-pass-independent-exhaustive-check.log`). No manifest was
published. The adapter and editor consumer, connected proofs and vectors,
Quint model and replay, native readback, mutations and integrated publisher
remain unavailable; this checker is a fail-closed placeholder.

`mise run test` exited 1: four of 40 sprite-cache tests failed at GPU fixture
initialization (complete log `.raven/video-pass-independent-exhaustive-suite.log`).
The unchanged `mise run verify:video-region ::: test:rich-editor` exited 1 in
video-region before reaching editor (complete outer log
`.raven/video-pass-independent-exhaustive-regressions.log`, workflow log
`.raven/video-region-workflow.log`, debug log `.raven/video-region.o181l79q/debug.log`).
The separately run editor test exited 1 at GPU fixture initialization
(`.raven/video-pass-independent-exhaustive-editor.log`). The outer logs record
final statuses. These results are not passing native or regression evidence.

Independent verification retry, 2026-12-16: **incomplete; not approved**.
The existing independent boundary tests passed five cases (exit 0;
`.raven/video-pass-independent-20261216-current-python.log`). The standalone
decisions suite passed 12 tests in each of debug and speed with memory tracking
(exit 0; `.raven/video-pass-independent-20261216-corrected-none.log` and
`.raven/video-pass-independent-20261216-corrected-speed.log`). These tests do
not exercise the missing adapter. The initial debug and speed attempts used an
unsupported flag and exited 1; their logs are
`.raven/video-pass-independent-20261216-current-debug.log` and
`.raven/video-pass-independent-20261216-current-speed.log`.

With a fresh absolute empty directory under `.raven`, `check.py` exited 1,
reported seven unavailable gate groups and left the directory empty (complete
log `.raven/video-pass-independent-20261216-current-check.log`). It remains a
fail-closed placeholder, not the specified integrated checker. No manifest was
published. The adapter and editor consumer, connected proofs and vectors, Quint
model and replay, native readback, mutations and integrated publisher are absent.
No new tests or checker code were added in this retry.

`mise run test` exited 1: four of 40 sprite-cache tests failed at GPU fixture
initialization (`.raven/video-pass-independent-20261216-current-suite.log`).
The unchanged regression tasks were run separately: video-region exited 1
(`.raven/video-pass-independent-20261216-current-region.log`; details
`.raven/video-region-workflow.log` and `.raven/video-region.y2p8a33l/debug.log`);
rich-editor exited 1 at GPU fixture initialization
(`.raven/video-pass-independent-20261216-current-editor.log`); rich-paint
exited 1 with GPU fixture failures
(`.raven/video-pass-independent-20261216-current-paint.log`). All listed outer
logs include terminal statuses. Tool and Xcode diagnostics were emitted. These
results cannot satisfy the integrated or regression gates.

Independent retry, 2026-12-16: **incomplete; not approved**. Added an
explicit empty environment variable case to the evidence boundary tests.
All five Python tests passed (exit 0; `.raven/video-pass-test-turn-python-final.log`).
The standalone decisions suite passed 12 tests with memory tracking in both
debug and speed (exit 0; `.raven/video-pass-test-turn-debug.log` and
`.raven/video-pass-test-turn-speed.log`). Debug emitted Xcode diagnostics;
these tests do not exercise the missing adapter or prove correspondence.

With a fresh absolute empty destination, `check.py` exited 1, reported seven
unavailable gate groups, and left the destination empty (complete log
`.raven/video-pass-test-turn-check.log`). It remains a fail-closed placeholder,
not the required integrated verifier; no manifest was published. The shared-pass
adapter and editor consumer, connected proofs and vectors, Quint lifecycle and
production replay, native readback, mutation controls, and integrated publisher
remain unavailable.

`mise run test` exited 1 because four of 40 sprite-cache tests could not initialize
the GPU fixture (`.raven/video-pass-test-turn-suite.log`). The unchanged
`mise run verify:video-region ::: test:rich-editor` exited 1 at video-region,
before the editor task (`.raven/video-pass-test-turn-regressions.log`,
`.raven/video-region-workflow.log`, `.raven/video-region.0iajx8uu/debug.log`).
The separately run editor test exited 1 at GPU fixture initialization
(`.raven/video-pass-test-turn-editor.log`). All listed outer logs include final
statuses; these failures do not constitute native or regression evidence.

Latest independent hold verification, 2026-12-16: **incomplete; not approved**.
The existing independent guard test for both uncertain and quarantine holds
passed one test with memory tracking (exit 0; `.raven/video-pass-independent-hold-guard.log`).
It initializes hold state directly; it does not test installation, release,
resource ownership, or the missing adapter. The checker boundary suite passed
five tests (exit 0; `.raven/video-pass-independent-hold-python.log`). The
standalone decision suite passed 12 tests in each of debug and speed with
memory tracking (exit 0; `.raven/video-pass-independent-hold-debug.log` and
`.raven/video-pass-independent-hold-speed.log`). The debug log includes Xcode
diagnostics and the guard log includes a mise cache warning.

With an absolute empty evidence directory, `check.py` exited 1 and reported
seven unavailable gate groups (`.raven/video-pass-independent-hold-check.log`).
The destination remained empty; no manifest was published. The checker remains
a fail-closed placeholder, not the specified integrated verifier. The adapter,
consumer, connected proofs and vectors, lifecycle replay, native readback,
mutation controls, and integrated publisher remain missing.

`mise run test` exited 1: four of 40 sprite-cache tests failed to initialize
the GPU fixture (`.raven/video-pass-independent-hold-suite.log`). Separately,
`mise run verify:video-region` exited 1 at its debug stage (outer log
`.raven/video-pass-independent-hold-region.log`, workflow log
`.raven/video-region-workflow.log`, debug log `.raven/video-region.8080mmp1/debug.log`).
`mise run test:rich-editor` exited 1 because its pixel oracle could not initialize
the GPU fixture (`.raven/video-pass-independent-hold-editor.log`). All outer
logs include final exit statuses. These are not passing native or regression evidence.

Independent containment retry, 2026-12-16: **incomplete; not approved**.
Added a checker regression requiring a hidden existing evidence file to prevent
publication and remain unchanged. Five checker tests passed (exit 0;
`.raven/video-pass-independent-containment-python.log`). The standalone
decisions suite passed 12 tests with memory tracking in both debug and speed
(exit 0; `.raven/video-pass-independent-containment-debug.log` and
`.raven/video-pass-independent-containment-speed.log`). The Python and debug
logs contain Xcode diagnostics. These checks do not establish integration or
prove that the new Lean theorem corresponds to the Odin implementation.

With a fresh empty evidence directory, `check.py` exited 1, reported the seven
unavailable gate groups and left the directory empty (complete log
`.raven/video-pass-independent-containment-check.log`). It remains a
fail-closed placeholder, not the specified integrated verifier; no manifest
was published. The shared-pass adapter, editor consumer, connected proofs and
vectors, lifecycle model and replay, native readback, mutation controls and
integrated publisher remain missing.

`mise run test` exited 1: four of 40 sprite-cache tests could not initialize
`gputest` (complete log `.raven/video-pass-independent-containment-suite.log`).
The unchanged `mise run verify:video-region ::: test:rich-editor` exited 1 at
video-region, before the editor task (outer log
`.raven/video-pass-independent-containment-regressions.log`, workflow log
`.raven/video-region-workflow.log`, debug log
`.raven/video-region.at4_qo2l/debug.log`). These logs include final statuses;
neither is passing native evidence.

Latest independent run, 2026-12-16: **incomplete; not approved**. Added a
preflight regression verifying that a rejected `encode_panel` call does not
leave the traversal guard latched and a subsequent `begin_frame` reaches its
normal input validation. It does not exercise a provider callback or GPU.
Both traversal tests passed with memory tracking (exit 0; complete log
`.raven/video-pass-test-latest-guard.log`), with Xcode diagnostics.

The checker boundary suite passed four tests (exit 0;
`.raven/video-pass-test-latest-python.log`). The standalone decisions tests
passed 12 cases with memory tracking in both debug and speed (each exit 0;
`.raven/video-pass-test-latest-debug.log` and
`.raven/video-pass-test-latest-speed.log`). Both logs contain mise cache
warnings. These results do not establish the integrated gates.

With a fresh absolute empty destination, `check.py` exited 1 and reported all
seven unavailable gate groups; the destination remained empty (complete log
`.raven/video-pass-test-latest-check.log`). It is still a fail-closed
placeholder, not the specified integrated verifier. No manifest was published.

`mise run test` exited 1: four sprite-cache tests reported `gputest.init:
Unavailable` (complete log `.raven/video-pass-test-latest-suite.log`). The
unchanged `mise run verify:video-region ::: test:rich-editor` exited 1 at
video-region before reaching the editor (complete outer log
`.raven/video-pass-test-latest-regressions.log`, workflow log
`.raven/video-region-workflow.log`, debug log
`.raven/video-region.hcl3_g09/debug.log`). The shared-pass adapter, editor
consumer, connected proofs and vectors, lifecycle model and replay, native
readback, mutation controls, and integrated publisher remain unavailable.
Their acceptance checks cannot pass against the current implementation.

Latest independent run, 2026-12-16: **incomplete; not approved**. Added
evidence-path cases for a symlink to a regular file and a trailing separator,
including preservation of the file. The four Python tests passed (exit 0;
`.raven/video-pass-test-node-boundary-rerun.log`). The standalone decisions
suite passed 12 tests with memory tracking in both debug and speed (exit 0;
`.raven/video-pass-test-node-new-debug.log` and
`.raven/video-pass-test-node-new-speed.log`). These logs contain Xcode or mise
diagnostics and do not establish integrated behavior.

`check.py` exited 1 with a fresh empty evidence directory and reported all
seven unavailable gate groups; the directory remained empty (complete log
`.raven/video-pass-test-node-new-check.log`). The shared-pass adapter, editor
consumer, connected proofs and vectors, lifecycle model and replay, native
readback, mutation controls and integrated publisher remain unavailable.
No manifest was published.

The unchanged `mise run verify:video-region ::: test:rich-editor` exited 1
at video-region before reaching the editor (outer log
`.raven/video-pass-test-node-new-region-editor.log`, workflow log
`.raven/video-region-workflow.log`, debug log
`.raven/video-region.4sem31mm/debug.log`). A separate `mise run
test:rich-editor` exited 1 because its GPU fixture failed to initialize
(`.raven/video-pass-test-node-new-editor.log`). `mise run test` exited 1 with
four of 40 sprite-cache tests reporting `gputest.init: Unavailable`
(`.raven/video-pass-test-node-new-suite.log`). All listed logs include final
statuses. The configured build root rejected temporary directory creation;
the completed runs used a private build root under `/private/tmp`.

Independent retry, 2026-12-16: **incomplete; not approved**. Added a test
that rejects a symlink in an ancestor of an otherwise empty evidence directory
and confirms the target remains empty. The checker boundary suite passed four
tests (exit 0; `.raven/video-pass-independent-current-python.log`). The isolated
decisions suite passed 12 tests with memory tracking in each of debug and speed
(exit 0; `.raven/video-pass-independent-current-debug.log` and
`.raven/video-pass-independent-current-speed.log`). The Python and debug logs
contain Xcode diagnostics; neither result establishes integrated behavior.

With a fresh absolute empty directory under `.raven`, `check.py` exited 1,
reported all seven unavailable gate groups, and left the destination empty
(`.raven/video-pass-independent-current-check.log`). The production shared-pass
adapter and editor consumer, connected proofs and vectors, lifecycle model and
replay, native readback, mutation controls, and integrated evidence publisher
remain missing. No manifest was published.

The unchanged regression tasks were run separately: `mise run
verify:video-region` exited 1 (outer log
`.raven/video-pass-independent-current-video-region.log`, workflow log
`.raven/video-region-workflow.log`, failing debug log
`.raven/video-region.6cbyrf_r/debug.log`); `mise run test:rich-editor` exited 1
when its pixel oracle could not initialize the GPU fixture
(`.raven/video-pass-independent-current-rich-editor.log`); and `mise run
test:rich-paint` exited 1 with GPU fixture initialization unavailable
(`.raven/video-pass-independent-current-rich-paint.log`). `mise run test`
exited 1 with four sprite-cache tests reporting `gputest.init: Unavailable`
(`.raven/video-pass-independent-current-suite.log`). These are complete logs
with final statuses, not passing native evidence.

Latest independent run, 2026-12-16: **incomplete; not approved**. Added a
dangling symlink evidence-path case, requiring explicit rejection. The three
Python checker tests passed (exit 0, `.raven/video-pass-independent-final-python.log`).
The standalone decisions package passed 12 tests with memory tracking in each
of debug and speed (exit 0, `.raven/video-pass-independent-final-debug.log` and
`.raven/video-pass-independent-final-speed.log`). The debug log contains Xcode
diagnostics and the logs contain a mise cache warning; these are not integrated
or diagnostic-free evidence.

With a fresh empty absolute evidence directory, `check.py` exited 1 and reported
the seven unavailable gate groups; it left the directory empty
(`.raven/video-pass-independent-final-check.log`). It remains a fail-closed
placeholder, not the required integrated verifier; no manifest was published.
The shared-pass adapter and editor consumer, linked proofs and vectors, lifecycle
model and production replay, native readback, mutation controls, and integrated
publisher remain missing and cannot be independently approved.

`mise run test` exited 1 after four of 40 sprite-cache tests failed with
`gputest.init: Unavailable` (`.raven/video-pass-independent-final-suite.log`).
The unchanged `mise run verify:video-region ::: test:rich-editor :::
test:rich-paint` exited 1 at video-region, before the editor and paint tasks
(`.raven/video-pass-independent-final-regressions.log` and
`.raven/video-region-workflow.log`); its failing debug output is
`.raven/video-region.12mbt45h/debug.log`. These logs record final statuses.

Latest run, 2026-12-16: **incomplete; not approved**. Added a boundary test
for a fresh absolute directory outside `.raven`, requiring rejection and no
writes. The checker boundary suite passed three tests (exit 0;
`.raven/video-pass-metadata-independent-python.log`). The standalone decisions
suite passed 12 tests with memory tracking in each of debug and speed (both
exit 0; `.raven/video-pass-metadata-independent-debug.log` and
`.raven/video-pass-metadata-independent-speed.log`). These results do not test
the new frame metadata through the absent adapter. The logs contain tool
diagnostics, so they do not satisfy diagnostic-free integrated gates.

With a fresh empty absolute evidence directory, `check.py` exited 1 and
reported all seven missing gate groups; the directory remained empty
(`.raven/video-pass-metadata-independent-check.log`). The checker remains a
fail-closed placeholder, not the specified integrated verifier, and no manifest
was published. The production adapter and editor consumer, connected proofs and
vectors, lifecycle model and replay, native readback, mutation controls and
integrated publisher remain missing; their checks cannot pass yet.

`mise run test` exited 1 because four of 40 sprite-cache tests could not
initialize `gputest` (`.raven/video-pass-metadata-independent-suite.log`). The
unchanged `mise run verify:video-region ::: test:rich-editor` exited 1 in
video-region, before the editor task (`.raven/video-pass-metadata-independent-regressions.log`,
`.raven/video-region-workflow.log`); its debug stage reported three unavailable
GPU fixtures (`.raven/video-region.9rde6yvn/debug.log`). These are failures,
not passing native or regression evidence.

Latest run, 2026-12-16: **incomplete; not approved**. Added an independent
serial sequence oracle covering ordinary values, consecutive reservations at
the u64 limit and repeated exhaustion. The standalone decision suite passed
12 tests in debug and speed, both exit 0; complete logs:
`.raven/video-pass-serial-independent-debug.log` and
`.raven/video-pass-serial-independent-speed.log`. The debug log contains Xcode
diagnostics. These tests do not establish process-wide uniqueness or exercise
the absent composer.

The checker boundary suite passed two tests, exit 0, in
`.raven/video-pass-serial-independent-python.log`. With a fresh absolute empty
evidence directory, `check.py` exited 1 and reported all seven missing gates;
complete log `.raven/video-pass-serial-independent-check.log`. It remains a
fail-closed placeholder; no integrated evidence manifest was published.

`mise run test` exited 1: four of 40 sprite-cache tests could not initialize
`gputest` (complete log `.raven/video-pass-serial-independent-suite.log`). The
unchanged `mise run verify:video-region ::: test:rich-editor ::: test:rich-paint`
exited 1 in video-region before the later tasks, with three unavailable GPU
fixtures (outer log `.raven/video-pass-serial-independent-regressions.log`,
workflow log `.raven/video-region-workflow.log`, nested log
`.raven/video-region.kgpjv816/debug.log`). The logs record final statuses.

The production adapter and editor consumer, connected proofs and vectors,
Quint lifecycle and replay, native readback, mutation gates and integrated
evidence publisher remain absent. They cannot be verified by these tests.

Latest verification, 2026-12-16: **incomplete; not approved**. The existing
independent checker boundary suite passed two tests (exit 0;
`.raven/video-pass-test-fresh-python.log`). The pure decision suite passed ten
tests with memory tracking in each of debug and speed (exit 0;
`.raven/video-pass-test-fresh-debug.log` and
`.raven/video-pass-test-fresh-speed.log`). These test standalone decisions, not
the missing production integration. The Python and debug logs include Xcode
diagnostics, which preclude treating them as diagnostic-free integrated gates.

With an absolute empty destination under `.raven`, `check.py` exited 1 and
listed the seven unavailable gates; the destination remained empty (complete
log `.raven/video-pass-test-fresh-check.log`). The checker is still a
fail-closed placeholder, not the required integrated verifier. No manifest was
published.

The unchanged `mise run verify:video-region ::: test:rich-editor` exited 1 in
video-region before reaching rich-editor (complete outer log
`.raven/video-pass-test-fresh-regressions.log`, workflow log
`.raven/video-region-workflow.log`, nested debug log
`.raven/video-region.fv7ducv7/debug.log`). `mise run test` exited 1: four of
40 sprite-cache tests failed because `gputest.init` returned `Unavailable`
(complete log `.raven/video-pass-test-fresh-suite.log`).

The production shared-pass adapter and editor consumer, connected proofs and
vectors, lifecycle model and production replay, native readback, mutation
controls and integrated evidence publisher are absent. Their acceptance gates
remain untested; these results do not approve the implementation.

Latest run, 2026-12-16: **incomplete; not approved**. Added an independent
translation-invariance property for half-open clipping over 735 combinations,
including reversed destinations, empty parents and touching endpoints. It checks
that translating both inputs preserves acceptance and translates accepted output.
The decision suite passed 10 tests with memory tracking in debug and speed, exit
0: `.raven/video-pass-test-translation-none.log` and
`.raven/video-pass-test-translation-speed.log`. Debug emitted Xcode diagnostics.
This property checks the standalone helper, not native composition or proof-to-code
correspondence.

The checker boundary suite passed two tests, exit 0:
`.raven/video-pass-test-current-python.log`. With a fresh empty evidence directory,
`check.py` exited 1 and listed seven unavailable gates; it published no manifest:
`.raven/video-pass-test-current-check.log`. It remains a fail-closed placeholder,
not the required integrated checker. The previous nine-test decision suite also
passed in both builds before the new test was added:
`.raven/video-pass-test-current-debug.log` and `.raven/video-pass-test-current-speed.log`.

`mise run test` exited 1 because four sprite-cache tests could not initialize
`gputest`: `.raven/video-pass-test-current-suite.log`. This run preceded the
addition of the standalone test. The unchanged regression command exited 1 in
video-region before reaching the editor or painter tasks:
`.raven/video-pass-test-current-regressions.log`; the nested failure is recorded
in `.raven/video-region.6aalhrn9/debug.log`. These logs include tool diagnostics.

The production adapter and editor consumer, connected proofs and vectors, Quint
model and production replay, native readback, mutation gates and integrated
evidence publisher are absent. They could not be independently tested and no
integrated acceptance gate passed. The first runner attempt failed due to a
read-only zsh variable; the logs above are from the corrected run.

Latest pre-authorization discard run, 2026-12-16: **incomplete; not approved**.
Expanded the independent checker test to require all seven unavailable gates
and an empty evidence directory. The Python boundary suite passed two tests
(exit 0; `.raven/video-pass-independent-preauth-python.log`). The existing
independent protocol oracle and other pure decision tests passed nine tests in
each of debug and speed with memory-failure tracking (exit 0;
`.raven/video-pass-independent-preauth-debug.log` and
`.raven/video-pass-independent-preauth-speed.log`). Debug included Xcode
warnings and both builds included a mise cache warning; they are not integrated
or diagnostic-free native verification.

With a fresh absolute empty evidence directory under `.raven`, `check.py` exited
1, reported all seven missing gates and left the directory empty (complete log
`.raven/video-pass-independent-preauth-check.log`). No manifest was published.
`mise run test` exited 1: four of 40 sprite-cache tests reported
`gputest.init: Unavailable` (`.raven/video-pass-independent-preauth-suite.log`).
The unchanged video-region verification exited 1: three GPU fixtures were
unavailable (`.raven/video-pass-independent-preauth-region.log`,
`.raven/video-region-workflow.log`, `.raven/video-region.0lnpyl8a/debug.log`).
The separately run rich-editor regression exited 1 at GPU fixture initialization
(`.raven/video-pass-independent-preauth-editor.log`). Each outer log includes
the command and final exit status.

The production shared-pass adapter and editor consumer, connected proofs and
vectors, lifecycle model and production replay, native readback, mutation gates,
and integrated evidence publisher remain absent. The current `check.py` is a
fail-closed placeholder, so no integrated acceptance gate has passed.

Latest routing-marker run, 2026-12-16: **incomplete; not approved**. Added
`rich_paint/routing_marker_test.odin` to check that the marker has a nil user,
a callback, and that an ordinary callback refuses the request without changing
its ID. The focused test ran once with memory tracking and exited 0; the log
contains Xcode and mise diagnostics: `.raven/video-pass-independent-routing-marker-retry.log`.
An initial command with strict style exited 1 on existing dependency syntax:
`.raven/video-pass-independent-routing-marker.log`. This callback test does not
exercise scoped traversal or a real encoder.

The checker boundary tests exited 0 (two tests):
`.raven/video-pass-independent-routing-python.log`. The independent decisions
suite exited 0 with nine tests and memory tracking in each build:
`.raven/video-pass-independent-routing-debug.log` and
`.raven/video-pass-independent-routing-speed.log`. Debug emitted Xcode
diagnostics; these helper results do not establish integrated gates.

With a fresh empty evidence directory, `check.py` exited 1 and reported the
missing gates; no manifest was published:
`.raven/video-pass-independent-routing-check.log`. `mise run test` exited 1,
with four of 40 sprite-cache tests reporting `gputest.init: Unavailable`:
`.raven/video-pass-independent-routing-suite.log`. The unchanged
`mise run verify:video-region ::: test:rich-editor` exited 1 at video-region,
before the editor task: `.raven/video-pass-independent-routing-regressions.log`.
Its debug stage had three unavailable GPU fixtures:
`.raven/video-region.7x7ghpnk/debug.log`.

The shared-pass adapter, lifecycle model and replay, editor consumer, native
readback, mutation gates and integrated evidence publisher remain absent.
These results do not approve the implementation or replace those checks.

Latest run, 2026-12-16: **incomplete; not approved**. Expanded the evidence
boundary cases to cover an ancestor symlink, a regular file and repeated path
separators. The two Python tests exited 0; complete log:
`.raven/video-pass-independent-boundary-latest.log`. They check refusal and
preservation, not race-safe publication or a successful verifier.

The nine pure decision tests exited 0 in both debug and speed, with memory
tracking: `.raven/video-pass-independent-latest-debug.log` and
`.raven/video-pass-independent-latest-speed.log`. Tool diagnostics appear in
both logs, so these do not satisfy the diagnostic-free integrated gate.

With a fresh absolute empty directory under `.raven`, `check.py` exited 1,
listed the unavailable stages and left the directory empty:
`.raven/video-pass-independent-latest-check.log`. `mise run test` exited 1:
four of 40 sprite-cache tests reported `gputest.init: Unavailable`:
`.raven/video-pass-independent-latest-suite.log`. The unchanged
`mise run verify:video-region ::: test:rich-editor` exited 1 in video-region,
before the editor task: `.raven/video-pass-independent-latest-regressions.log`;
its nested debug log is `.raven/video-region.y9e9l1gu/debug.log`.

The production adapter, lifecycle model and replay, native checks, mutation
controls, editor consumer and integrated evidence publisher remain absent.
No manifest was published and no integrated acceptance gate passed.

Latest test-node run, 2026-12-16: **incomplete; not approved**. Added a
fresh-destination checker test that requires the missing adapter, lifecycle,
native and publisher gates to be reported and the directory to remain empty.
This verifies the current failure response, not evidence-path validation or a
successful publisher. Both Python tests passed, exit 0: `.raven/video-pass-test-node-python.log`.

The nine pure decision tests passed with memory tracking in debug and speed,
exit 0: `.raven/video-pass-test-node-debug.log` and
`.raven/video-pass-test-node-speed-retry.log`. Both contain tool diagnostics,
so neither meets the integrated diagnostic-free gate. The initial speed command
had a typo and exited 1 (`.raven/video-pass-test-node-speed.log`); the corrected
run is the reported result. These tests do not exercise production integration.

With a fresh absolute empty directory under `.raven`, `check.py` exited 1 and
reported missing gates (`.raven/video-pass-test-node-check.log`); it remains a
fail-closed placeholder and published no manifest. `mise run test` exited 1:
four of 40 sprite-cache tests could not initialize gputest
(`.raven/video-pass-test-node-suite.log`). The unchanged
`mise run verify:video-region ::: test:rich-editor` exited 1 in video-region,
so the editor task was not reached (`.raven/video-pass-test-node-regressions.log`,
`.raven/video-region-workflow.log`, `.raven/video-region.2fhdze9k/debug.log`).
The first attempt to create the prescribed temporary directory failed because the
configured build root was not writable; the recorded runs used a private build
root under `/private/tmp` and cleaned their private run directories.

The adapter, production lifecycle replay, integrated native and mutation tests,
editor consumer and evidence publisher are absent. Their acceptance gates cannot
be established by these helper tests. No integrated verification passed.


Latest independent run, 2026-12-16: **incomplete; not approved**. Added
`test_check.py`, which checks that missing, relative, nonempty and symlink
 evidence destinations are rejected, no manifest is written to the checked
directories, and an existing file is preserved. `python3 -B -m unittest
odin.video_pass.test_check` exited 0 (one test; complete log
`.raven/video-pass-evidence-boundary-test.log`). Since the current checker
rejects all invocations, this negative test does not prove it validates these
paths for the intended reason or that a successful publisher works.

The decisions suite ran nine tests in both debug and speed, each exit 0:
`.raven/video-pass-independent-current-debug.log` and
`.raven/video-pass-independent-current-speed.log`. These exercise pure helpers,
not the missing adapter or native ownership. With a fresh absolute empty
`.raven` evidence directory, `check.py` exited 1 and published no manifest;
`.raven/video-pass-independent-current-check.log` identifies its unavailable
stages. It remains a fail-closed placeholder, not the required verifier.

`mise run test` exited 1: four of 40 sprite-cache tests could not initialize
`gputest` (`.raven/video-pass-independent-current-suite.log`). The unchanged
`mise run test:rich-editor` exited 1 because the pixel oracle GPU fixture could
not initialize (`.raven/video-pass-independent-current-editor.log`).
`mise run test:rich-paint` exited 1 on unavailable GPU fixtures after its
rich-layout checks (`.raven/video-pass-independent-current-paint.log`).
`mise run verify:video-region` initially exited 1 because the configured build
root was not writable (`.raven/video-pass-independent-current-region.log`).
A retry with `ODIN_BUILD_ROOT=/private/tmp/video-pass-odin-builds` exited 1
at native debug tests (`.raven/video-pass-independent-current-region-retry.log`);
`.raven/video-region.xf1n2okz/debug.log` records three unavailable GPU fixtures.
The logs include toolchain diagnostics. These are failures, not passing native
or unchanged-regression evidence.

The shared-pass adapter and editor consumer, linked proofs and vectors,
Quint lifecycle replay, native readback, mutation gates and integrated evidence
publisher remain missing. No full verification was possible or published.


On 2026-12-16, added `publication_generation_boundaries`, an independent
36-case equality table including zero, the 32-bit boundary and the maximum
u64 value. The nine pure decision tests passed with memory tracking in debug
and speed, each exit 0: `.raven/video-pass-generation-debug.log` and
`.raven/video-pass-generation-speed.log`. The debug run emitted Xcode
diagnostics. These results do not verify the absent production integration.

`python3 -B odin/video_pass/check.py` exited 1, listing unavailable gates:
`.raven/video-pass-generation-check.log`. It is a fail-closed placeholder,
not the specified integrated verifier. `mise run test` exited 1 after four
of 40 sprite-cache tests reported `gputest.init: Unavailable`:
`.raven/video-pass-generation-suite.log`. The unchanged
`mise run verify:video-region ::: test:rich-editor` exited 1 at video-region,
before the editor task: `.raven/video-pass-generation-regressions.log`.
Its nested `.raven/video-region.r86941y5/debug.log` records three GPU fixture
initialization failures. No integrated evidence was published; native,
lifecycle, replay, mutation and editor checks remain unverified. The reviewed
implementation is incomplete and is not approved.

On 2026-12-16, added an independent disposition protocol oracle covering all
legal prefixes of discard, successful transfer and failed-transfer quarantine,
and checking every action for acceptance or unchanged-state refusal at each
prefix. It also checks nil input. The pure decisions suite passed eight tests
with memory tracking in both debug and speed, exit 0. Complete logs:
`.raven/video-pass-disposition-independent-none.log` and
`.raven/video-pass-disposition-independent-speed.log`. The debug log contains
Xcode and mise diagnostics. These checks do not exercise actual painter pins,
command ownership, terminal proof or the absent adapter.

`python3 -B odin/video_pass/check.py` exited 1, reporting unavailable gates;
complete log `.raven/video-pass-independent-disposition-check.log`. It remains
a fail-closed placeholder, and no manifest was published. `mise run test`
exited 1, with four of 40 sprite-cache tests failing at `gputest.init:
Unavailable`; complete log `.raven/video-pass-independent-disposition-suite.log`.
The unchanged `mise run verify:video-region ::: test:rich-editor` exited 1 at
video-region, before the editor task; complete log
`.raven/video-pass-independent-disposition-regressions.log`. Its nested
`.raven/video-region.91891pxf/debug.log` reports three GPU fixture initialization
failures. The required native, lifecycle, integration, mutation and evidence
checks remain unverified, so this implementation is not approved.

Status: **incomplete; not approved**. The production shared-pass adapter and
editor consumer are absent. Proofs, vectors, lifecycle model and production
replay, native readback, mutation gates and integrated evidence remain absent.
`check.py` remains a fail-closed placeholder, not the specified verifier. No
manifest was published.

Latest run on 2026-12-16 added independent fixed cases for a target above
16384, a parent exceeding its target, and the valid maximum target. The pure
decisions package passed five tests with memory tracking in both debug and
speed, exit 0: `.raven/video-pass-test-final-none.log` and
`.raven/video-pass-test-final-speed.log`. These do not test native behavior or
the missing adapter. `python3 -B odin/video_pass/check.py` exited 1 and lists
the unavailable gates in `.raven/video-pass-test-final-check.log`.

`mise run test` exited 1 after four of 40 sprite-cache tests failed at
`gputest.init: Unavailable`; complete log `.raven/video-pass-test-final-suite.log`.
The unchanged regression command exited 1 at `verify:video-region` because
its private build-root directory could not be created (operation not
permitted); the subsequent editor and painter tasks did not run. Complete log
`.raven/video-pass-test-final-regressions.log`. No integrated evidence was
published, and the unimplemented integration, model, replay, native,
mutation and editor checks remain unverified.

Latest independent run on 2026-12-16 added `axis_extreme_boundaries`, a fixed
oracle for ±2^52, just-outside and i64-extreme destination edges, malformed
parents and targets, empty or reversed destinations, and adjacent intervals.
The decisions package passed five tests with memory tracking in both debug
(`-o:none`) and speed (`-o:speed`), each exit 0. Complete logs including final
statuses: `.raven/video-pass-test-boundary-none.log` and
`.raven/video-pass-test-boundary-speed.log`. Both contain a mise cache warning;
these isolated helper results do not satisfy the diagnostic-free integrated gate.

`python3 -B odin/video_pass/check.py` exited 1, reporting the missing gates:
`.raven/video-pass-test-check-current.log`. No evidence manifest was published.
`mise run test` exited 1 after four sprite-cache tests failed at
`gputest.init: Unavailable`: `.raven/video-pass-test-suite-current.log`.
`mise run verify:video-region ::: test:rich-editor ::: test:rich-paint` exited
1 before verification because `mktemp` could not create the prescribed private
run directory under the build root (operation not permitted); later tasks did
not run. Complete log: `.raven/video-pass-test-regressions-current.log`.
Native readback, lifecycle replay, production integration and mutation checks
cannot be executed against the absent implementation; they are not passes.

On 2026-12-16 the decisions tests ran with `mise exec -- odin test
odin/video_pass/decisions -vet -strict-style -warnings-as-errors`, separately
with `-o:none` and `-o:speed`. Each exited 0 with four tests and memory tracking
enabled. The independent clipping oracle enumerates small pixel intervals; the
new publication truth table exhausts all 16,384 combinations of the represented
boolean gates, including unused entry fields. These test pure helpers only;
they do not establish resource ownership or integration. Complete logs and
final statuses: `.raven/video-pass-independent-debug-20261216.log` and
`.raven/video-pass-independent-speed-20261216.log`. The debug log contains
Xcode sandbox diagnostics; both logs contain a mise cache permission warning.

`python3 -B odin/video_pass/check.py` exited 1, listing unavailable gates:
`.raven/video-pass-independent-check-20261216.log`. This expected failure is
not integrated verification.

`mise run test` exited 1 with four sprite-cache failures because `gputest.init`
returned `Unavailable`: `.raven/video-pass-independent-suite-20261216.log`.
`mise run verify:video-region ::: test:rich-editor ::: test:rich-paint` exited
1 at video-region, so the later tasks were not reached:
`.raven/video-pass-independent-regressions-20261216.log`. The nested
`.raven/video-region-workflow.log` identifies its failed debug stage; the
complete `.raven/video-region.1nyncxmg/debug.log` reports three GPU fixture
initialization failures. No native or unchanged-regression gate passed.

Latest independent verification (2026-12-17): **incomplete; not approved**.
Added a boundary case confirming that a dangling symlink entry makes an evidence
folder nonempty and is preserved. The evidence-boundary suite passed 8 tests,
exit 0: `.raven/video-pass-test-current-boundary-final.log`.

The decisions suite passed 15 tests with memory tracking in each of debug and
speed (both exit 0): `.raven/video-pass-test-current-debug.log` and
`.raven/video-pass-test-current-speed.log`. These exercise standalone helpers,
not the missing production adapter. The logs contain mise warnings and the
debug log contains Xcode diagnostics, so they do not meet the integrated gate.

`check.py` exited 1 and reported the unavailable gates in
`.raven/video-pass-test-current-check.log`; the fresh evidence directory stayed
empty. `mise run test` exited 1 after four of 40 sprite-cache tests failed at
`gputest.init: Unavailable`: `.raven/video-pass-test-current-suite.log`.
The unchanged regression command exited 1 at video-region, before the editor
and painter tasks: `.raven/video-pass-test-current-regressions.log`. Its nested
`.raven/video-region.k7xs2cq_/debug.log` records the failed debug stage.

The shared-pass adapter and editor consumer, connected proofs and vectors,
Quint lifecycle and production replay, native readback, mutation gates, and
integrated evidence publisher remain unavailable. The checker is a fail-closed
placeholder, not the specified complete verifier. No manifest was published.
## Independent verification, 2026-12-17

**Incomplete; not approved.** The latest implementation extracts legacy
sprite-range and media-request calculations, but the shared-pass adapter and
editor consumer are still absent. The connected proofs and vectors, Quint
model and production replay, native readback, mutation gates and integrated
evidence publisher are also absent. No new production integration test can
exercise those missing entry points, and no integrated manifest was published.

* Evidence-boundary unit tests: 9 passed, exit 0; complete output and status
  in `.raven/video-pass-independent-latest-boundary.log`.
* Standalone decisions: 15 tests passed with memory tracking in each of debug
  and speed, exit 0; complete logs are
  `.raven/video-pass-independent-latest-debug.log` and
  `.raven/video-pass-independent-latest-speed.log`. These cover helpers, not
  the missing adapter. The debug log contains Xcode diagnostics and a mise
  cache warning, so it does not satisfy the diagnostic-free integrated gate.
* `odin/video_pass/check.py` exited 1 and listed the unavailable gates; its
  complete log is `.raven/video-pass-independent-latest-checker.log`. Its
  fresh evidence directory remained empty. The checker is a fail-closed
  placeholder, not the specified integrated verifier.
* `mise run verify:video-region ::: test:rich-editor` exited 1 in video-region;
  the editor task was not reached. The complete outer log is
  `.raven/video-pass-independent-latest-regressions.log`; the nested
  `.raven/video-region.to__cniv/debug.log` records three failures because
  `gt.init` returned `Unavailable`.
* `mise run test` exited 1: four of 40 sprite-cache tests reported
  `gputest.init: Unavailable`. The complete log is
  `.raven/video-pass-independent-latest-suite.log`.

These results do not establish native rendering, resource lifetime, replay,
mutation resistance or editor integration. No test assertions were weakened.


## Independent verification, 2026-12-17 (test node)

**Incomplete; not approved.** Added a boundary test requiring a missing evidence
path to be rejected without creating its parent or proceeding to the missing
stage checks. This covers refusal only; it does not establish race-safe
publication or the absent integration.

- The Python boundary suite passed 10 tests, exit 0:
  `.raven/video-pass-test-node-current-python.log`.
- Standalone decisions passed 15 tests with memory tracking in each of debug
  and speed, both exit 0: `.raven/video-pass-test-node-current-debug.log` and
  `.raven/video-pass-test-node-current-speed.log`. Tool diagnostics appear in
  the logs; these are not diagnostic-free integrated checks.
- `check.py` exited 1, listing seven unavailable gates. The fresh evidence
  directory remained empty and no manifest was published:
  `.raven/video-pass-test-node-current-check.log`.
- `mise run test` exited 1: four of 40 sprite-cache tests reported
  `gputest.init: Unavailable`: `.raven/video-pass-test-node-current-suite.log`.
- `mise run verify:video-region` exited 1 in its debug stage:
  `.raven/video-pass-test-node-current-region.log`, with nested details in
  `.raven/video-region-workflow.log` and `.raven/video-region.c17uenny/debug.log`.
  `mise run test:rich-editor` independently exited 1 when its pixel oracle
  could not initialize the GPU: `.raven/video-pass-test-node-current-editor.log`.

The production shared-pass adapter and consumer, connected proof vectors,
lifecycle model and replay, native readback, mutation controls, and integrated
publisher remain missing. No integration, native ownership or rendering gate
was established by these checks. No existing assertions were weakened.
# Test-node verification, 2026-12-17

Added `axis_target_extension`, an independent metamorphic check that enlarging
the target while retaining a valid parent does not alter the half-open clip.
It covers ordered and reversed destination edges, empty and nonempty parents,
and both accepted and rejected intersections. It tests the standalone helper,
not a production composition path.

- Evidence-boundary tests: 10 passed, exit 0; complete log
  `.raven/video-pass-test-node-boundary.log`.
- Strict decisions tests: 16 passed with memory tracking, exit 0; complete log
  `.raven/video-pass-test-node-decisions.log` (seed 69136861970244).
- `mise run test`: exit 1; four of 40 sprite-cache tests failed at
  `gputest.init: Unavailable`; complete log `.raven/video-pass-test-node-suite.log`.
- `check.py` with a fresh absolute empty evidence directory: exit 1, reporting
  seven unavailable gates; complete log `.raven/video-pass-test-node-verifier.log`.
  The evidence directory remained empty; no manifest was published.

Xcode diagnostics occurred during the first two checks, and mise reported a
cache permission warning during the latter two. The successful focused test
exits therefore do not constitute passing integrated evidence. The adapter,
connected proof and replay, actual editor consumer, native readback, mutation
gates and evidence publisher remain unavailable. No end-to-end behavior or
unchanged native regressions can be approved from this run.


## Independent test-node run, 2026-12-17

**Incomplete; not approved.** Added `axis_intersection_symmetry` to independently
check commutativity for ordered in-target intervals, including empty intervals.
This exercises the standalone clip helper only. Existing assertions were not
weakened. The complete commands, output, seeds and final exit statuses for this
run are in `.raven/video-pass-test-final-run.log`.

- Evidence-boundary tests: 10 passed, exit 0.
- Strict standalone decisions tests: 17 passed with memory tracking in both
  debug and speed, exit 0; seeds 72015310886027 and 72053852629472 respectively.
  Xcode and mise diagnostics appear in the log, so these do not satisfy the
  diagnostic-free integrated gate.
- `check.py`: exit 1; all seven required integrated gate groups are unavailable.
  The fresh `.raven/video-pass-test-evidence.5ZVdIMGt` directory remained empty;
  no manifest was published. The checker is a fail-closed placeholder, not a
  complete implementation of the specified verifier.
- `mise run test`: exit 1; four of 40 sprite-cache tests reported
  `gputest.init: Unavailable`.
- `mise run verify:video-region`: exit 1 in debug; three GPU fixture failures
  and native diagnostics appear in `.raven/video-region.xwxb4esf/debug.log`.
  The workflow log is `.raven/video-region-workflow.log`.
- `mise run test:rich-editor`: exit 1; its pixel oracle could not initialize
  the GPU fixture.

The shared-pass adapter and editor consumer, connected proof vectors, Quint
model and replay, native readback, mutation gates and integrated publisher are
still missing. Consequently the required production and ownership behavior
cannot be independently exercised or approved in this run.

## Independent test-node verification, 2026-12-17

**Incomplete; not approved.** Added `axis_nested_clips`, which enumerates
nested parent intervals and checks that sequential clipping agrees with direct
clipping. This exercises only the standalone decision helper, not the missing
production composition. Existing assertions were not weakened.

The complete output, commands, seeds and recorded statuses are in
`.raven/video-pass-independent-20261217-final.log`:

- Evidence-boundary tests: 10 passed, exit 0.
- Decisions tests: 18 passed with memory tracking in each of debug and speed,
  exit 0; seeds 72412603468881 and 72458883149860. Xcode and mise diagnostics
  prevent treating these as diagnostic-free integrated evidence.
- `check.py`: exit 1, reporting all seven unavailable gate groups. The fresh
  `.raven/video-pass-independent-evidence.unIcDw3W` directory remained empty;
  no manifest was published.
- `mise run test`: exit 1, with four of 40 sprite-cache tests failing because
  `gputest.init` returned `Unavailable`.
- `mise run verify:video-region`: exit 1 at its debug stage; three GPU fixture
  initialization failures are recorded in `.raven/video-region.4s1uqi_q/debug.log`
  and the wrapper status in `.raven/video-region-workflow.log`.
- `mise run test:rich-editor`: exit 1; the pixel oracle trapped after GPU fixture
  initialization failed.
- `mise run test:rich-paint`: interrupted by SIGINT during the Paint Lean proof;
  no normal exit status was captured, so the task is inconclusive. Its layout
  prerequisites did complete 93 tests and six integration tests in each build.

The production shared-pass adapter and editor consumer, connected proofs and
vectors, lifecycle model and replay, native readback, mutation gates and
integrated evidence publisher are still absent. These checks cannot establish
production ownership, rendering, or integration behavior.

## Independent test-node verification, 2026-12-17 (review run)

**Incomplete; not approved.** The production shared-pass adapter and editor
consumer, connected proofs and vectors, Quint lifecycle model and replay,
native readback, mutation gates, and integrated evidence publisher are absent.
The checker remains a fail-closed placeholder; the missing interfaces prevent
production integration tests. No test or checker assertions were changed.

- Evidence-boundary suite: 10 tests passed, exit 0.
- Strict standalone decisions: 18 tests passed in both debug and speed with
  memory tracking, exit 0; seeds 73272436515336 and 73313499169466. These
  cover helpers, not production composition or proof correspondence. The
  first invocations used the unsupported `-test-track-memory` flag and exited
  1; the corrected commands and results are recorded separately.
- `check.py`: exit 1, reporting seven unavailable gate groups. The fresh
  `.raven/video-pass-test-review.LQEzo6zA` directory remained empty; no
  manifest was published.
- `mise run test`: exit 1; four of 40 sprite-cache tests failed at
  `gputest.init: Unavailable`.
- `mise run verify:video-region`: exit 1 at debug; nested results are in
  `.raven/video-region-workflow.log` and `.raven/video-region.pcz90_iu/debug.log`.
- `mise run test:rich-editor`: exit 1 when its pixel oracle could not initialize
  the GPU fixture.

Complete commands, output and terminal statuses are in
`.raven/video-pass-test-review.log` and
`.raven/video-pass-test-review-decisions.log`. Commands ran in the foreground;
the private temporary run directories were cleaned. Xcode and mise diagnostics
also preclude treating the successful focused checks as integrated evidence.
# Independent test-node run, 2026-12-17

**Incomplete; not approved.** Added a direct independent boundary test for an
embedded NUL in the evidence path and fixed the validator to reject it with a
controlled `ValueError`. An environment variable cannot contain NUL, so the
test calls the validator directly. Existing checks remain intact.

The complete foreground commands, output and terminal exit statuses are in
`.raven/video-pass-test-node-current.log`:

- Evidence boundary suite: 11 tests passed, exit 0.
- Standalone decisions: 18 tests passed in each of debug and speed, exit 0;
  seeds 75833497702706 and 75878341100679. These do not establish production
  integration or proof correspondence; diagnostics were emitted.
- `check.py`: exit 1, reporting seven unavailable integrated gate groups.
  Fresh `.raven/video-pass-test-node.sh6dupt3` remained empty; no manifest.
- `mise run test`: exit 1; four of 40 sprite-cache tests reported unavailable
  GPU fixtures.
- `mise run verify:video-region`: exit 1 at debug. The nested result is in
  `.raven/video-region-workflow.log` and `.raven/video-region.btd10cx2/debug.log`.
- `mise run test:rich-editor`: exit 1; the pixel oracle trapped when its GPU
  fixture could not initialize.

The checker is still a fail-closed placeholder. The required production
integration, connected proofs and replay, native readback, mutation gates and
integrated publisher have not been verified. No integrated evidence was
published; these results do not approve the implementation.


## Independent verification, 2026-12-17 (fresh test-node run)

**Not approved: native and integrated verification failed.** Added an independent
publication test that replaces a stage log with a symlink and verifies rejection
without a manifest. Existing assertions were retained. The checker boundary and
stage unit suite passed 15 tests, exit 0, with Xcode diagnostics; complete
foreground output and status: `.raven/video-pass-independent-fresh-python.log`.

- `mise exec -- python -B odin/video_pass/check.py` exited 1 at the debug
  video-pass suite after completing Lean audits, decision vectors, Quint and
  replay, and dependency stages. Its video-pass tests failed at offline movie
  `startWriting` and GPU fixture initialization. The fresh destination
  `.raven/video-pass-test-independent-in_sv_qc` contains stage logs and no
  `manifest.json`. Complete command log and exit status:
  `.raven/video-pass-independent-fresh-check.log`; failing details:
  `.raven/video-pass-test-independent-in_sv_qc/debug.log`. Later checker stages
  did not run, and this test node did not publish integrated evidence.
- `mise run test` exited 1: four of 40 sprite-cache tests reported
  `gputest.init: Unavailable`. Complete log and status:
  `.raven/video-pass-independent-fresh-suite.log`.
- `mise run verify:video-region` exited 1 in debug, with three GPU fixture
  failures. Complete log and status: `.raven/video-pass-independent-fresh-region.log`;
  nested workflow and debug logs: `.raven/video-region-workflow.log` and
  `.raven/video-region.beokbt65/debug.log`.
- `mise run test:rich-editor` exited 1 because the pixel oracle could not
  initialize its GPU fixture. Complete log and status:
  `.raven/video-pass-independent-fresh-editor.log`.

The runs used a private temporary directory under the path resolved by
`scripts/odin_paths.py`, with `ODIN_BUILD_ROOT=/private/tmp`, and ran in the
foreground to terminal exit. Mise cache and Xcode diagnostics were emitted.
The passing unit tests and partial checker stages are not integrated evidence;
Metal readback, later mutation gates and the unchanged regressions remain
unverified in this environment.
# Independent test-node retry, 2026-12-17

**Not approved.** Added a negative checker test requiring rejection of a
hard-linked stage log without publishing a manifest. The checker unit suite
passed 17 tests (exit 0), though Xcode emitted filesystem diagnostics. Complete
output and status: `.raven/video-pass-test-turn-unit-final.log`.

- `check.py` exited 1 at vectors due to Xcode filesystem diagnostics. Four
  Lean proof commands completed; 18 decision tests themselves passed, but the
  stage was rejected for diagnostics. Later stages did not run. The complete
  command log is `.raven/video-pass-test-turn-check.log`; stage logs are under
  `.raven/video-pass-test-turn.UaRsoBVH`. No manifest was published. The
  independent test was added after this run, so it is not fresh evidence for
  the final source tree in any case.
- `mise run test` exited 1: four sprite-cache tests could not initialize the
  GPU fixture. Complete log: `.raven/video-pass-test-turn-test.log`.
- `mise run verify:video-region` exited 1 in its debug stage. Complete logs:
  `.raven/video-pass-test-turn-verify-video-region.log`,
  `.raven/video-region-workflow.log` and `.raven/video-region.qo1kd7uh/debug.log`.
- `mise run test:rich-editor` exited 1 when its pixel oracle could not initialize
  the GPU fixture. Complete log: `.raven/video-pass-test-turn-test-rich-editor.log`.

Commands ran in the foreground with private temporary directories. The prior
rich-paint Metal failure remains undiagnosed. Native readback, later integrated
stages, and both unchanged regressions have not passed in this environment.

# Independent test-node verification, 2026-12-17

**Not approved.** Added an independent negative test that requires an empty
stage log to prevent publication of the manifest. The checker unit suite ran
18 tests successfully (exit 0), with Xcode diagnostics. Complete log and
terminal status: `.raven/video-pass-test-final-unit.log`. An initial invocation
using unittest module discovery failed to import the sibling `gates` module;
its complete log is `.raven/video-pass-test-latest-unit.log` (exit 1). Running
the test file directly corrected the invocation.

Before the test addition, `check.py` exited 1 at vectors because Xcode emitted
filesystem diagnostics. The four Lean proof commands completed and the vector
program reported 18 passing tests, but the verifier rejected the stage and did
not execute later stages. Full command output and status are in
`.raven/video-pass-test-latest-check.log`; stage logs are in
`.raven/video-pass-test-latest.8tNDiM5e`. No manifest was published, and this
run predates the test addition.

`mise run test` exited 1 with four sprite-cache GPU fixture initialization
failures (`.raven/video-pass-test-latest-suite.log`). The unchanged
`mise run verify:video-region` exited 1 in debug
(`.raven/video-pass-test-final-region.log`, `.raven/video-region-workflow.log`,
`.raven/video-region.if_1x6ym/debug.log`). `mise run test:rich-editor` exited 1
when its pixel oracle could not initialize the GPU fixture
(`.raven/video-pass-test-final-editor.log`). All logs contain terminal statuses.
Commands ran in the foreground with an isolated temporary directory. The prior
scoped-pass `.Metal` failure remains undiagnosed, and native readback, the
remaining integrated stages and unchanged regressions are not verified.

# Independent verification retry, 2026-12-17

The stage-runner negative test now executes a subprocess that exits successfully
but emits an Xcode filesystem diagnostic. It checks that the diagnostic and
exit status are retained in the stage log, the stage is rejected, and no
manifest is published. The independent Python suite ran 19 tests and exited 0;
the complete log is `.raven/video-pass-independent-current.log`.

The foreground integrated checker exited 1 at the vectors stage after detecting
native tool diagnostics. Its complete output and final status are in
`.raven/video-pass-independent-check.log`; its fresh evidence directory is
`.raven/video-pass-independent.bjrkxq36` and contains no manifest. The new
negative test was added after this checker run, so that run is not evidence for
the final input fingerprint.

The unchanged focused rich-paint regression exited 1 before reaching the
scoped pass: `gputest.init` returned `Unavailable`. Its complete log is
`.raven/video-pass-independent-focused.log`. The earlier scoped-pass `Metal`
failure therefore remains undiagnosed. `mise run test` exited 1 after four of
40 sprite-cache tests failed on the same unavailable fixture; its complete log
is `.raven/video-pass-independent-suite.log`. Both runs also emitted Xcode
diagnostics. No native readback, unchanged regression pass, or integrated
approval is established by these results.

# Test-node verification, 2026-12-17

Added an independent negative check that mutation-stage output cannot mask
Xcode diagnostics, even when expected mutant errors are present. The Python
checker suite passed 20 tests, exit 0; complete foreground log and status:
`.raven/video-pass-test-node-unit-final.log`. An initial invocation via
`python3 -m unittest odin/video_pass/test_check.py` failed to resolve the
local `gates` module; the direct file invocation is the supported command.
Its complete log and status are `.raven/video-pass-test-node-unit.log`.

The integrated checker exited 1 after rejecting Xcode diagnostics in its
vectors stage. All four Lean audit commands completed, and the vectors command
reported 18 passing tests, but the diagnostic makes the stage unsuccessful.
The complete launcher output and final status are in
`.raven/video-pass-test-node-check.log`; individual stage logs are in
`.raven/video-pass-test-evidence.LZKmhruD`. No manifest was published. The
negative test was added after this run, so its fingerprint is not current.
Quint, replay, native readback, mutation, editor and regression gates were not
established by this run. The earlier scoped-pass failure and unavailable GPU
fixture remain unresolved; the implementation handoff reports production
work incomplete. This is not integrated approval.

# Independent test-node verification, 2026-12-17 (freshness retry)

**Not approved.** Added an independent test that changes the fingerprint
between the start and end of `Suite.verify` and requires publication to be
refused. The other stages are mocked in this test; it verifies the freshness
guard, not the integrated composition. No existing assertions were weakened.

- The checker unit suite passed 21 tests, exit 0; complete output and status:
  `.raven/video-pass-test-current-unit.log`.
- `check.py` exited 1 at vectors, rejecting Xcode filesystem diagnostics.
  Four Lean audit commands completed and the vector test reported success,
  but the stage was rejected. Complete launcher log and status:
  `.raven/video-pass-test-current-check.log`; stage logs are in
  `.raven/video-pass-test-current.PIJ3Cd9G`. There is no manifest. This report
  itself changes an input after the run, so that run is not fresh evidence for
  the final tree in any event.
- `mise run test` exited 1: four of 40 sprite-cache tests could not initialize
  `gputest`. Complete log: `.raven/video-pass-test-current-suite.log`.
- `mise run verify:video-region` exited 1 in debug; complete wrapper and nested
  logs: `.raven/video-pass-test-current-region.log`,
  `.raven/video-region-workflow.log`, `.raven/video-region.9fnablev/debug.log`.
- `mise run test:rich-editor` exited 1 when its pixel oracle could not
  initialize the GPU fixture: `.raven/video-pass-test-current-editor.log`.

Commands ran in the foreground with a private temporary directory and each
listed launcher log records the terminal status. Xcode and mise filesystem
diagnostics occurred. Native readback, later checker stages and unchanged
regressions remain unverified; the earlier rich-paint `.Metal` failure remains
unexplained. No integrated evidence was published.


# Independent verification — current evidence-format check

**Not approved.** The native acceptance and the earlier scoped-pass `Metal`
error remain unresolved. Added a synthetic publication test checking that a
complete report preserves every distinct stage, empty failure and skip lists,
and the input fingerprint; its temporary manifest is not integrated evidence.
The checker boundary suite passed 23 tests, exit 0:
`.raven/video-pass-independent-publication-unit.log`.

`check.py` without an evidence destination rejected it as expected, exit 1.
`mise run test` exited 1: four of 40 sprite-cache tests could not initialize
`gputest` (`Unavailable`); Xcode filesystem diagnostics were emitted. Both
terminal statuses and complete output are in
`.raven/video-pass-independent-current-run2.log`. The 22-test unit run in the
same log predates the added test. A previous wrapper stopped at zsh's read-only
`status` variable and is not verification evidence:
`.raven/video-pass-independent-current-run.log`.

The checker was not run with a valid destination: its fingerprint executes Git,
which the workflow prohibits, and only the verify node may publish integrated
evidence. The unchanged video-region and rich-editor regressions were not rerun;
prior failures are recorded above. No integrated manifest was published, and no
existing checks were weakened. Full acceptance requires an accessible Metal and
AVFoundation environment and resolution of the checker/workflow conflict.

# Independent verification — test node after implement fix, 2026-12-17

**Not approved.** This sandbox has no Metal device and no AVFoundation writer
(`gt.init: Unavailable`, `startWriting`), and unsandboxed execution was denied
in this session, so the GPU stages could not be established here. The prior
blocking regression is fixed as far as this environment can show: off-main,
`rich_paint.ordered_clipped_text_retains_pins_until_terminal` now asserts the
lazy `.Owner` rejection and passes, and it no longer appears in the
`test:rich-paint` failures or produces the pinned-painter leak. No test defect
requiring a further fix was found, and no assertion or check was weakened.

Audited the implement change against
`vendor/gekko/pixel_buffer/scoped_pass.odin`: `with_pass` returns `.Owner` as
its first statement when `pthread_main_np() != 1`, before touching its
arguments, so the off-main `pb.with_pass(nil, …) == .Owner` assertion is sound
and the full pixel scenario is unchanged on the main thread. The checker
changes (design/workflow inputs in the fingerprint, native `DVT*` diagnostic
rejection including mutation stages, direct relative stage-log names, counter
defines only where declared) all strengthen the gates; `test_check.py` covers
each. `hashlib.file_digest` needs Python ≥3.11; the repo pins Python 3.13.18
via mise, so the checker is run with `mise exec -- python3`, as in the prior
verify manifest.

- Checker unit tests: 24 passed, exit 0;
  `.raven/video-pass-test-s7-unit.log`.
- `check.py` without a destination: exit 1 at the evidence boundary, as
  required; `.raven/video-pass-test-s7-boundary.log`.
- Integrated `check.py` (fresh empty evidence
  `.raven/video-pass-test-s7.ZJNAfdnb`, `ODIN_BUILD_ROOT=/tmp/video-pass-test-build-s7`,
  mise Python): exit 1 at the debug stage. Lean proofs (4), decision vectors
  (18), Quint directed and seeded replay (5 + 17 traces, seeds 17/83/211) and
  dependency closure all exited 0 in their stage logs; debug decisions passed
  (18), then `odin/video_pass` failed with `gt.init: Unavailable` and
  `startWriting`. Speed, native, mutation and editor stages did not run and
  no manifest was published. Complete log:
  `.raven/video-pass-test-s7-check.log`. The default build root is outside
  this sandbox's writable roots, hence the `/tmp` build root; the first
  attempt with system Python 3.9 failed in `fingerprint` on
  `hashlib.file_digest` before any stage ran.
- Focused regression, non-inline (worker threads):
  `ordered_clipped_text_retains_pins_until_terminal` passed, exit 0;
  `.raven/video-pass-test-s7-focused.log`.
- Focused regression, inline (the exact checker native-stage shape,
  `PIXEL_BUFFER_COUNTERS` only): compiles clean under
  `-vet -strict-style -warnings-as-errors`, reaches `rig_init` on the main
  thread, and fails only at sandbox `gt.init: Unavailable`, exit 1;
  `.raven/video-pass-test-s7-focused-inline.log`. The full on-main pixel
  scenario therefore remains unverified here.
- Decisions speed build, standalone: 18 passed, exit 0;
  `.raven/video-pass-test-s7-dec-speed.log`.
- `mise run verify:video-region`: exit 1 at debug, three
  `gt.init: Unavailable` failures; `.raven/video-pass-test-s7-regressions.log`,
  `.raven/video-region-workflow.log`,
  `.raven/video-region.zaez363o/debug.log`.
- `mise run test:rich-editor`: exit 1 in the parity pixel oracle
  (`GPU fixture init failed`); `.raven/video-pass-test-s7-editor.log`.
- `mise run test:rich-paint`: exit 1 at the debug native stage, 56 of 89
  tests failed, every failure `gt.init: Unavailable`; the ordered clipped-text
  test is not among them and no `.Metal`/pinned-leak failure occurs.
  Earlier task stages passed (rich-layout 93 + 93, rich integration 6 + 6,
  Paint.lean axiom audit, Quint replay including seeded run).
  `.raven/video-pass-test-s7-paint.log`.

All commands ran in the foreground to terminal exit; outer logs record the
command and final status. The `/tmp` build root used for the checker was
removed after the runs. Approval still requires the verify node, in a working
Metal/AVFoundation environment, to republish integrated evidence with
`check.py` and rerun
`verify:video-region ::: test:rich-editor ::: test:rich-paint`; this run
publishes no manifest and establishes no performance claim.

# Independent verification — test-node run after second implementation pass

**Not approved.** This sandbox still has no Metal device or AVFoundation
writer, so every GPU stage stops at fixture creation. Two genuine test /
checker defects were found and fixed in this run without weakening any
check; with those fixes the integrated checker now progresses through the
deps stage (previously unreachable) and fails only at the GPU debug stage.
No production assertions were changed and no manifest was published.

Defects fixed:

- `gates.digest` used `hashlib.file_digest` (Python 3.11+) unguarded, so
  `check.py` under the system python3 (3.9.6) crashed with an uncaught
  `AttributeError` in `fingerprint` before any stage ran
  (`.raven/video-pass-test-s9-checker.log`, exit 1, not evidence for any
  stage). `digest` now falls back to identical streamed SHA-256 when
  `file_digest` is absent, covered by the new
  `test_digest_without_file_digest`.
- The deps stage runs `test_check.py`, whose
  `test_stage_runner_records_and_rejects_native_diagnostics` let
  `Suite.run` echo the synthetic command (containing the DVT diagnostic
  literal) to its own stdout. The integrated validator then correctly
  rejected that output as native-tool diagnostics, so the checker could
  never pass deps even in a working GPU environment (first integrated
  run, `.raven/video-pass-test-s9-checker.log`). The test now suppresses
  only that echo (`redirect_stdout`); the rejection assertion and the
  stage-log assertions are unchanged, and `validate` still rejects real
  DVT diagnostics in every stage including mutations.

Results (all foreground to terminal exit, outer logs record command and
final status; private run directory under the root resolved by
`scripts/odin_paths.py` with `ODIN_BUILD_ROOT=/tmp/video-pass-test-s9-build`,
cleaned on exit):

- Checker unit tests: 25 passed (24 + the new digest test), exit 0;
  `.raven/video-pass-test-s9-unit.log` (24, before fixes) and
  `.raven/video-pass-test-s9-unit3.log` (25, after fixes, no DVT literal
  in its own output).
- `check.py` without an evidence destination: exit 1 at the boundary,
  as required; `.raven/video-pass-test-s9-boundary.log`.
- Integrated `check.py` with a fresh empty evidence directory
  (`.raven/video-pass-test-s9.BEIPqvWi`, path also in
  `.raven/video-pass-test-s9-evidence.txt`): exit 1 at the debug
  `video_pass` stage; `.raven/video-pass-test-s9-checker2.log`, stage
  logs in the evidence directory. Passed before the GPU stop: all four
  Lean axiom audits, decision vectors (18 tests in debug and speed),
  Quint directed traces (5 disposition + 17 ownership, Rust backend),
  replay including seeded runs (seeds 17/83/211, 100 traces each,
  `leaks=0 bad_frees=0`), and the full deps stage (raw-Metal audit,
  editor object build, three `deps.py` closures, `verify_deps.py`
  "PASS 9 compiler closures", checker units 25). The debug decisions
  run passed (18 tests); the debug `video_pass` run failed 3 of 8:
  `composer_tombstone_counters_and_faults` and
  `ordered_fallback_and_command_disposition` at `gt.init: Unavailable`,
  `decoded_opposite_slots_and_late_failure` at AVFoundation
  `startWriting`. No manifest was published; speed, native, mutations
  and editor integrated stages were not reached.
- Ownership mutations: exit 0, all four mutants baseline/restored
  bracketed; `.raven/video-pass-test-s9-own-mut.log`.
- Native mutations: exit 1 at the first baseline control,
  `gt.init: Unavailable` in `editor_generation_and_damage`; no mutant
  verdict was reached; `.raven/video-pass-test-s9-native-mut.log`.
- Focused rich-paint regression, non-inline (test-runner worker
  threads): `ordered_clipped_text_retains_pins_until_terminal` passed,
  exit 0 — the off-main lazy `.Owner` rejection asserted by the
  implementation fix holds and no `.Metal` failure occurs;
  `.raven/video-pass-test-s9-focused.log`.
- Focused rich-paint regression, inline (exact checker native-stage
  shape): compiles clean under `-vet -strict-style
  -warnings-as-errors`, reaches `rig_init` on the main thread, fails
  only at sandbox `gt.init: Unavailable`, exit 1;
  `.raven/video-pass-test-s9-focused-inline.log`. The full on-main
  pixel scenario remains unverified here.
- `mise run verify:video-region ::: test:rich-editor ::: test:rich-paint`:
  exit 1 at video-region debug, three `gt.init: Unavailable` failures;
  `.raven/video-pass-test-s9-regressions.log`,
  `.raven/video-region-workflow.log`,
  `.raven/video-region.0fnyb4w1/debug.log`. The editor and paint tasks
  in that triple were not reached.
- `mise run test:rich-editor`: exit 1 in the parity pixel oracle
  (`GPU fixture init failed`); `.raven/video-pass-test-s9-editor.log`.
- `mise run test:rich-paint`: exit 1 at the debug native stage, 57 of
  90 tests failed, every failure `gt.init: Unavailable`; the ordered
  clipped-text test is not among them and no `.Metal`/pinned-leak
  failure occurs. Earlier task stages passed (rich-layout 93 + 93,
  rich integration 6 + 6, Paint.lean axiom audit, Quint replay
  including seeded run). `.raven/video-pass-test-s9-paint.log`.

Approval still requires the verify node, in a working Metal/AVFoundation
environment, to republish integrated evidence with `check.py` (now able
to pass deps) and rerun
`verify:video-region ::: test:rich-editor ::: test:rich-paint`; this run
publishes no manifest and establishes no performance claim.

# Independent verification — test node after verify attempt 8 fix (2026-12-18)

**Not approved.** This sandbox still has no usable Metal device or
AVFoundation writer (`gt.init: Unavailable`, `startWriting`), and an
escalated unsandboxed rerun of the integrated checker was denied
(approval prompts disabled), so no manifest was published here and the
GPU stages remain for the unsandboxed verify node. No test defect
reachable in this environment was found and no check was weakened.

The landed verify evidence for attempt 8 is
`.raven/video-pass.eerhwsn5/` with `.raven/video-pass-check.log`
(exit 1): that unsandboxed run passed `lean vectors quint replay deps`
and debug `video_pass` 8/8, failing only
`editor_movie_play_seek_and_retire` (`movie_test.odin:327`, history /
revision compared against a pre-loop snapshot). The implementation
retry fixes exactly that test defect — a per-trial `pre :=
re.state(&panel)` snapshot immediately before each encode
(`movie_test.odin:240`), compared after `frame_finished` for trials
0/1/3 (`movie_test.odin:332`); trial 2's intentional undo/redo and
trial 3's invalidate/relayout legitimately advance history/revision
before that snapshot, and trial 3's reopen happens before it too.
Reading the fixed loop confirms the snapshot placement; no production
code changed in that retry.

Fresh evidence this run (all foreground to terminal exit, complete
logs under `.raven/vp-test10/`; `ODIN_BUILD_ROOT` pointed at a private
run directory under the session temp root, following
`scripts/odin_paths.py`):

- `mise run build:port-raven`: exit 0; `.raven/vp-test10/build-raven.log`.
- Integrated `check.py` with a fresh empty evidence directory
  (`.raven/video-pass.l5e37pcw`, path in `.raven/vp-test10/evidence.txt`):
  exit 1 at the debug `video_pass` stage; `.raven/vp-test10/check.log`.
  Stages `lean` (4 proofs, axiom audit ok), `vectors` (18/18 debug and
  speed), `quint`/`replay` (5 + 17 directed traces, seeded 17/83/211,
  `leaks=0 bad_frees=0`), and `deps` (raw-Metal audit, editor object
  build, dependency closures, `verify_deps.py`, `test_check.py` 27 OK)
  exit 0. Debug decisions passed 18/18; debug `video_pass` failed 3 of
  8, only at sandbox fixtures (`composer_tombstone_counters_and_faults`
  and `ordered_fallback_and_command_disposition` at
  `gt.init: Unavailable`, `decoded_opposite_slots_and_late_failure` at
  `startWriting`); stage log in the evidence directory `debug.log`.
  No `manifest.json` exists; `speed`/`native`/`mutations`/`editor`
  integrated stages were not reached. A second unsandboxed checker
  attempt was denied before starting (no evidence directory created).
- Checker unit tests: 27 passed, exit 0; boundary (no
  `EMAKI_VIDEO_PASS_EVIDENCE`) exits 1 with `evidence destination must
  be an absolute path`; `.raven/vp-test10/focused.log`.
- Focused fixed test `editor_movie_play_seek_and_retire` (debug,
  counters off, inline): compiles clean under
  `-vet -strict-style -warnings-as-errors`, fails only at sandbox
  fixture creation (`startWriting`, `movie_test.odin:129`), exit 1;
  `.raven/vp-test10/focused2.log`. The per-trial history assertion is
  downstream of that fixture and was not reached here; its correctness
  rests on the source reading above plus the verify node's rerun.
- `mise run verify:video-region ::: test:rich-editor ::: test:rich-paint`:
  exit 1 at video-region debug, three `gt.init: Unavailable` failures
  (7 tests, 3 failed; decisions/region CPU tests pass);
  `.raven/vp-test10/regressions2.log`, `.raven/video-region-workflow.log`,
  `.raven/video-region.8yei48n1/debug.log`. The editor and paint tasks
  in that triple were not reached.
- `mise run test:rich-editor` separately: exit 1 in the parity pixel
  oracle (`GPU fixture init failed`); `.raven/vp-test10/editor-regression.log`.
- `mise run test:rich-paint` separately: exit 1 at the debug native
  stage, 57 of 90 tests failed, every failure `gt.init: Unavailable`;
  the ordered clipped-text test is not among them and no `.Metal` /
  pinned-leak failure occurs. Earlier task stages passed (rich-layout
  93 + 93, rich integration 6 + 6). `.raven/vp-test10/paint-regression.log`.

Approval still requires the verify node, in a working Metal/AVFoundation
environment, to republish integrated evidence with `check.py` and rerun
`verify:video-region ::: test:rich-editor ::: test:rich-paint` against
the per-trial-snapshot fix; this run publishes no manifest and
establishes no performance claim.
