# Independent test visit: phases 7-8 stall audit locks, 2026-12-18

Focused foreground evidence under `.raven/sc-test-phase8/`
(prescribed `root=$(python3 -B scripts/odin_paths.py)` run dir was
denied by this sandbox, `mktemp` operation not permitted, so runs
used the inherited temporary environment under `.raven`).
This visit makes no production or `check.py` change and weakens no
gate. It strengthens `tests/test_multiline_phase7_fixes.py` (still
11 tests): the claimed `probe stall` diagnostic was previously
unlocked, so removing it passed every audit. `audit_restore_wait`
now requires the exact stall line (phase, shown, presented,
restore, await_resize, seen, target, sequence) exactly once inside
the tick-bound branch, and requires the reachable `case 8` body to
advance `h.phase += 1` and request close. New reversions reject
stall-line removal, loss of its await/seen/target fields, a renamed
phase-8 case, and a phase-8 case that no longer advances.

Latest verify evidence reviewed before editing:
`.raven/stream-composer.btsxdmux/` (`stream-composer-check.log`
exit 1) — lean/vectors/quint/replay/debug/speed/deps passed, then
the native `vim` smoke stopped at `Code phases 7 ... presented 9`
(`native/smoke/vim.out`, `waiting for active responder true true
true` in `vim.err`). That is the stall the implement fix addresses.

Reproducible focused commands (complete logs, final `exit` line):

- `python -B odin/stream_composer/tests/test_multiline_phase7_fixes.py -v`
  exit 0, 11 tests OK (`unit-multiline.log`; baseline before the
  lock-strengthening was also exit 0, `unit-multiline-prefix.log`).
- `mise exec -- odin test odin/stream_composer/example -collection:emaki=odin -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/sc-test-phase8/example-tests`
  exit 0, 6/6 with memory tracking (`example-tests.log`).
- `mise exec -- odin check odin/stream_composer/example -collection:emaki=odin -vet`
  exit 0 (`example-check.log`).
- `python -B odin/stream_composer/tests/test_gpu_test_fixes.py -v`
  exit 0, 6 tests OK (`unit-gpu.log`).
- `python -B odin/stream_composer/tests/test_check.py PreflightTests.test_terminal_control_rejects_unrelated_failures PreflightTests.test_build_stage_requires_both_exact_inventories PreflightTests.test_build_stages_reject_failure_and_false_success -v`
  exit 0, 3 tests OK in 88s (`unit-counts.log`; the `FAIL:` lines
  inside it are the expected mocked-stage rejection diagnostics
  and the file ends with complete-log `exit 0`). An earlier
  `unittest discover -k` invocation matched 0 tests and is not
  counted as evidence.
- Inventories re-counted from source: composer 68, decisions 3,
  rows 10, example 6; all ten `STAGE_LOGS` unchanged, locked by the
  audit. `check.py` `terminal_probe_control` still requires the
  exact clean/mutant(`got 10`/`got 11`)/restored behaviour; the
  real (unmocked) terminal control runs inside the full checker
  on verify, as implement recorded under `.raven/sc-phase8-fix/`.

Pending on verify (not passed here): full integrated `check.py`
(all ten stages, real terminal control, manifest publication),
the native window smoke (`code`/`rich`/`vim` through phases 7-9),
native mutation/device controls, GPU pixel tests on a Metal host,
the standalone replay stage, and `mise run test`. None is reported
as passed here; the gate remains fail-closed until verify
publishes fresh evidence. No native window result is claimed
from this worker.

Source sha256: `check.py`
93166cbe02e4a250d20907b25ef604e735b34f588de5fb7f791b713b781778a2;
`example/main.odin`
f7938ba37464527d111c79ee70fc805545a9077cd0f36876a3cd82c3fa377d45;
`example/main_test.odin`
2dddc7754c782fc6327151549e7b6372099dea788bf39eba67f442c3796fa983;
`tests/test_multiline_phase7_fixes.py`
04ea1a0290bd07e937af32b3048423468fdc6f14747dc873e58d52754630d70a;
`tests/test_check.py`
8baeb1918361d8488970dcebdf7e8ce547505edb0d010596b175d1ca005ffdbe;
`tests/test_gpu_test_fixes.py`
17cc77e29314a4d5ff33e2724ff27cbb7c45932a2dc01f9e131d17a8cd3d651c.

# Independent audit of phases 7-8 resize race and terminal case, 2026-12-18

Latest verify evidence reviewed before editing:
`.raven/stream-composer.btsxdmux/` (`stream-composer-check.log`
exit 1) — lean, vectors, quint, replay, debug, speed and deps passed,
then the native smoke's `vim` consumer stopped at
`Code phases 7 events 1 presented 9 ... closed true` with
`waiting for active responder true true true` (`native/smoke/vim.err`).

Defects repaired in `example/main.odin` (probe only):

- Phase 7 armed its resize await and seeded the stale
  pre-resize size AFTER `resize_content_by`. A synchronous AppKit
  resize + frame-cycle publish through `on_resize` inside
  `setContentSize` was overwritten by the stale seed, and no later
  publish corrected it, so `resize_reached` never held. Target/seed/
  arm now precede the resize request; the tick bound prints a
  `probe stall` diagnostic naming phase, sequences, await flag and
  seen/target sizes.
- `advance` guarded `h.phase >= 8`, making the terminal phase-8 case
  unreachable and the earlier `probe_complete` fix inert. Guard is
  now `h.phase > 8`, success requires `phase == 9`, and
  `completed_probe_is_terminal` pins phase 9.

Controls updated in step: `check.py` `terminal_probe_control`
(mutant now `got 10`/`got 11`), `tests/test_check.py` terminal
expectations, and `tests/test_multiline_phase7_fixes.py` (arm-before-
request ordering, arm-after-request reversion, guard/phase-9 audits).

Foreground evidence under `.raven/sc-phase8-fix/`: multiline audit
exit 0 (11 tests); example tests exit 0 (6, memory tracking);
`odin check -vet` exit 0; consumer build exit 0; mocked terminal
control exit 0; real terminal control clean/mutant/restored behave
as specified (sandbox `mise WARN` line is the only rejection cause
locally). No native window result is claimed from this worker; the
verify host re-runs the smoke. Inventories unchanged: composer 68,
decisions 3, rows 10, example 6.

# Independent audit of phase-8 restore-frame wait, 2026-12-18

Focused foreground evidence under `.raven/sc-test-restorewait/`
(writable mise cache under `mise-cache`; other mise state left at
its installed defaults). This visit repairs one stale count in
`odin/stream_composer/tests/test_check.py` and strengthens the
restore-wait controls in
`odin/stream_composer/tests/test_multiline_phase7_fixes.py`
(still 11 tests). It makes no production or `check.py` change and
weakens no gate. Full `check.py`, native window/device runs and
`mise run test` are left to the following verify command and are
labelled pending below, not passed here.

Latest verify evidence reviewed before editing:
`.raven/stream-composer.uj9fv3cu/` (`stream-composer-check.log`
exit 1) — all 68 native tests passed (`native/native-tests.log`
exit 0), and the native smoke reached phase 8 then timed out
(`native/native.log`: `Code phases 8 events 1 presented 11`,
`waiting for active responder true true true`, exit 1). That
phase-8 stall is the defect the implement fix addresses:
`restore_sequence` taken from an already-presented frame, with no
new display ever requested.

Defect found and repaired here: the
`test_build_stages_reject_failure_and_false_success` control
still fed the example package a `Finished 5 tests` summary after
the inventory moved 5→6, so its debug stage rejected the count,
the speed stage never ran, and the `prior=5`/`failed='speed'`
subtest failed on the missing `speed.log` (pre-fix reproduction
exit 1, `prefix-counts.log`). Both mock summaries now read
`6 tests`, matching the `test_build_stage_requires_both_exact_inventories`
baseline already at `good(6)`.

- Multiline/phase-7/resize/restore audit:
  `mise exec -- python -B odin/stream_composer/tests/test_multiline_phase7_fixes.py -v`
  exit 0, 11 tests OK (`unit-audits.log`). Strengthened locks:
  each tick restore-wait line must occur exactly once; the
  `restore_frame_wait_and_completed_probe` Odin test is now
  audited only within its own proc body (bounded at the next
  `@(test)`), including every presented-sequence/phase
  assignment. New reversion controls reject losing the
  predicate's phase-8 gate, completing the probe at phase 8
  (`>= 8`), and Odin-test mutations that accept
  `presented_sequence=11` at the restore point or probe phase 8
  itself (plus the implement step's line-removal, `<=`→`<`, and
  unregister controls).
- Checker inventory controls (the three 68-count tests in
  `test_check.py`): exit 0, 3 tests OK in 73s (`unit-counts.log`;
  the `FAIL:` lines inside it are the expected mocked-stage
  rejection diagnostics, now including the speed-stage rejection
  the repaired count reaches, and the file ends with
  complete-log `exit 0`). GPU-fix audit exit 0, 6 tests
  (`unit-audits.log`).
- Example package: `odin test odin/stream_composer/example` with
  memory tracking exit 0, 6/6 (`example.log`);
  `odin check -vet` exit 0 (`example.log`). No native window
  result is claimed from this worker.
- Inventories re-counted from source: composer 68, decisions 3,
  rows 10, example 6 (`@(test)` occurrences), matching `check.py`
  (`build_stage` composer 68 / example 6, `native_test_stage`
  summary `['68']`); all ten `STAGE_LOGS` stages unchanged and
  locked by the audit.
- Pending on verify: full integrated `check.py` (all ten stages,
  manifest publication), the native window smoke (phase 8 now
  re-requests display while `awaiting_restore_frame` holds), native
  mutation/device controls, GPU pixel tests on a Metal host, the
  standalone replay stage, and `mise run test`. None is reported
  as passed here; the gate remains fail-closed until verify
  publishes fresh evidence.

Source sha256: `check.py`
9341ce5f01b94a6405d962c41760394cf405a4bec000d21c4b34ac617e8f2199;
`example/main.odin`
c5ce55429747847589e81bbba4218c572b9851a99c597335316d296b936c46f4;
`example/main_test.odin`
f61650ec5880f9952eb9de513113f3e0a72f023da5fd61e5b5ad936b808e068f;
`tests/test_multiline_phase7_fixes.py`
cc97b9b6af1411f3ce84ccd15ad1d4be2917361a8c6e3bd8e4aa1288b6cc6471;
`tests/test_check.py`
4906f36c173c7ff4315d48556ea354eea976d2a20bf8948354d84d92cd4b187b;
`tests/test_gpu_test_fixes.py`
17cc77e29314a4d5ff33e2724ff27cbb7c45932a2dc01f9e131d17a8cd3d651c.

# Independent audit of phase-7 resize await, 2026-12-18

Focused foreground evidence under `.raven/sc-test-resize/`
(writable mise cache under `mise-cache`). This visit strengthens
`odin/stream_composer/tests/test_multiline_phase7_fixes.py`
(resize controls added by implement, now 9 tests) and adds this
record. It makes no production or `check.py` change and weakens no
gate; fingerprints for `check.py`, `example/main.odin`,
`example/main_test.odin`, `test_check.py` and
`test_gpu_test_fixes.py` below match the implement step's record in
`implementation.md`. Full `check.py`, native window/device runs and
`mise run test` are left to the following verify command and are
labelled pending below, not passed here.

Latest verify evidence reviewed before editing:
`.raven/stream-composer.s_wee0cj/native/smoke/vim.err` —
`resize failed 721 721`, the same-tick stale-metrics read the
implement fix replaces; that run passed all 68 native tests and
stopped only at the phase-7 resize step.

- Phase-7/resize audit:
  `mise exec -- python -B odin/stream_composer/tests/test_multiline_phase7_fixes.py -v`
  exit 0, 9 tests OK (`unit-multiline.log`). Strengthened locks:
  the half-point tolerance formula, the `on_resize` hook's
  `request_display`, Host await/target/seen fields, the unreached
  `{return true}` stay-in-phase, clear-then-restore sequencing, and
  the baseline seed before arming. New reversion controls reject
  fall-through on unreached await, a zeroed seed, a widened
  tolerance, and a display-less resize hook (plus the implement
  step's disarm/guard/hook-unregister controls). Resize-test
  coverage now also locks the negative-axis snap, single-axis
  miss, arming and both host seen-size updates.
- Example package: `odin test odin/stream_composer/example` with
  memory tracking exit 0, 5/5 (`example-test.log`);
  `odin check -vet` exit 0 (`example-check.log`).
- Focused multiline Odin test exit 0, 1 test
  (`focused-multiline.log`).
- GPU-fix audit exit 0, 6 tests (`unit-gpu.log`); the three
  inventory tests in `test_check.py` exit 0 in 58s
  (`unit-counts.log`; the `FAIL:` lines inside it are the expected
  mocked-stage rejection diagnostics, and the file ends with
  complete-log `exit 0`).
- Inventories re-counted from source: composer 68, decisions 3,
  rows 10, example 5 (`@(test)` occurrences), matching `check.py`.
- Pending on verify: full integrated `check.py` (all ten stages,
  manifest publication), the native window smoke (phase 7 now
  awaits the published resize instead of failing on the stale
  cache), native mutation/device controls, GPU pixel tests on a
  Metal host, and `mise run test`. None is reported as passed here;
  the gate remains fail-closed until verify publishes fresh
  evidence. No native window result is claimed from this worker.

Source sha256: `check.py`
9423334f427e8d074822a16a1de4a5542bbcc7420633f440977e077150148a95;
`example/main.odin`
ca9313648bbfdf2ff06527c1558b12633c65d0bcc34ad78fe68e1e40c3be78e3;
`example/main_test.odin`
80b8e0e39acb3d9e999152a451f590300230232b4fe22f1bab326e8404650b44;
`tests/test_multiline_phase7_fixes.py`
f117fcd437807ee57cb2c06faf615c37ce814a59d3731563a4a3cfb6fdf54449;
`tests/test_check.py`
392efea3f6fe6114057a98d85cae62a957f1abd9364276a8f791ab5484b7281c;
`tests/test_gpu_test_fixes.py`
223dfa8c3ce3c0dfe75d9703d5fb22987609a0d5951069b273e8f9e5f4d3a30a.

# Independent audit of multiline-commit and phase-7 fixes, 2026-12-18

Focused foreground evidence under `.raven/sc-test-multiline-phase7/`
(writable mise cache under `mise-cache`; the prescribed isolated run
under `root=$(python3 -B scripts/odin_paths.py)` was denied by this
sandbox, `setup.log` exit 1, so runs used the inherited temporary
environment, as in prior visits). This visit adds
`odin/stream_composer/tests/test_multiline_phase7_fixes.py` (7 tests)
and this record. It makes no production change and weakens no gate:
`check.py` already carried the implement step's 68 bump
(`build_stage` composer count 68, `native_test_stage` summary `['68']`)
and `test_check.py` already expected 68; both are now locked by the new
audit alongside the ten `STAGE_LOGS`. The `check.py` sha256 printed in
the GPU-fix section below (`ac78edfa...`) predates that bump and is
superseded by the fingerprint at the end of this section. Full
`check.py`, native window/device runs and `mise run test` are left to
the following verify command and are labelled pending below, not
passed here.

Latest verify evidence reviewed before editing:
`.raven/stream-composer._zyu866p/` (`stream-composer-check.log`
exit 1) — debug/speed inventories passed at the then-current 67, the
native test binary passed 67/67 (`native/native-tests.log` exit 0),
and the native smoke stopped at phase 7 (`native/native.log`:
`Code phases 7 events 1 presented 8 ... exit 1`). That phase-7 stop
and the Code-mode multiline `insertText:` refusal are the two defects
the implement step then addressed; this audit locks those fixes.

- Multiline audit:
  `mise exec -- python -B odin/stream_composer/tests/test_multiline_phase7_fixes.py -v`
  exit 0, 7 tests OK (`unit-multiline.log`). It locks in
  `delivery.odin`: the divert guard
  (`op == .Insert && repl == ime.MISSING && !input_blocked(s)` plus the
  LF/CR scan), the single `replace_code_selection(s,payload)` edit, the
  session-error bookkeeping, and the ordering Rich return -> text-input
  allowance -> divert -> single-line session dispatch. In
  `delivery_test.odin` it locks `@(test)` registration and coverage of
  the LF/CRLF commit (`"a\nb\r\nc"`), one-edit undo (`Cmd-z`), the
  explicit-range refusal (`Hard_Break`, draft untouched), the composing
  refusal (marked text survives), and the Rich multiline commit.
  Negative controls reject widening the guard to explicit ranges,
  dropping `!input_blocked`, dropping the CR scan, replacing the edit
  with a no-op, corrupting the session-error record, downgrading the
  undo/refusal assertions, and unregistering the test.
- Phase-7 audit (same run): locks the 30-line reply append
  (`r01`..`r30`) ordered before the CG scroll probe (`dy=-3` delivery
  check retained), the pane hook driven with `dy=3`, the wheel-lock
  assertion, zero silent `{return false}` steps in case 7, and the
  pointer/scroll hook diagnostics. Negative controls reject the
  `dy=-3` hook revert, a shortened reply, a reintroduced silent
  return, and swapping the CG probe direction. No native window
  result is claimed from this worker.
- Focused Odin run:
  `mise exec -- odin test odin/stream_composer -collection:emaki=odin -define:ODIN_TEST_NAMES=stream_composer.code_multiline_commit_bypasses_single_line_session -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1 -out:.raven/sc-test-multiline-phase7/composer-multiline`
  exit 0, 1 test successful (`focused-multiline.log`).
- Example compile: `mise exec -- odin check odin/stream_composer/example -collection:emaki=odin -vet`
  exit 0 (`example-check.log`).
- Checker inventory controls (the three 68-count tests in
  `test_check.py`): exit 0, 3 tests OK in 69.883s
  (`unit-counts.log`; the `FAIL:` lines inside it are the expected
  mocked-stage diagnostics of the rejection controls, and the file
  ends with complete-log `exit 0`). The GPU-fix audit also re-ran
  green: exit 0, 6 tests OK (`unit-gpu.log`).
- Inventories re-counted from source: composer 68, decisions 3,
  rows 10, example 4 (`@(test)` occurrences), matching `check.py`.
- Noted for implement/verify, not changed here: the divert maps every
  non-`None`/non-`Allocation` result from `replace_code_selection`
  (including `.Overflow`) to `ime.Error.Invalid_Range` in
  `text.last`. The focused test covers the `None` and refusal paths;
  an overflow-path assertion would need implement-side error mapping
  first.
- Pending on verify: full integrated `check.py` (all ten stages,
  manifest publication), the native window smoke (phase 7 with the
  new wheel step and step diagnostics), native mutation/device
  controls, GPU pixel tests on a Metal host, and `mise run test`.
  None is reported as passed here; the gate remains fail-closed until
  verify publishes fresh evidence.

Source sha256: `check.py`
3bb6be6ebf2119ac70d18b9914736e6161ead850f668ea1e48816bbeea4a25f7;
`delivery.odin`
633516aee98ad617c096aa7e1876d35fc4ee4a6d4e766c1db2d39d027461226a;
`delivery_test.odin`
eebc7f48269ae445ab7244ecb912e908c67bcfdd7c10661eaaca43b5d69d87a5;
`example/main.odin`
280bf55941b50ee14c83b439d4445ee82ac0c8b0e4f2777bcb2e5b6709a308a8;
`tests/test_multiline_phase7_fixes.py`
82b223192bd13af2375f0a0ad665844c569515a562bfa9c107a76b0b63052cf7;
`tests/test_check.py`
33b29f909b2d43fa6340e6f39cb297efb8e97b8b4f3334bc9c16f93cc9020583.

# Independent audit of GPU fixture fixes (custom/surface), 2026-12-18

Focused foreground evidence under `.raven/sc-test-gpufix/` (writable mise
cache under `mise-cache`). This visit adds
`odin/stream_composer/tests/test_gpu_test_fixes.py` (6 tests) and this
record; `check.py` is unchanged and no gate was weakened. Full
`check.py`, native device runs and `mise run test` are left to the
following verify command and are labelled pending below, not passed here.

- Checker audit: `mise exec -- python -B odin/stream_composer/tests/test_gpu_test_fixes.py -v`
  exit 0, 6 tests OK (`unit.log`). It locks: configure before inserts,
  `.changed` on all three inserts, two `render_custom_once` encodes
  (seq 1 after Image with media assert, seq 2 after Custom with
  route/custom assert), x>=12 dark oracle, surface strings identical to
  the same-target fixture (`INPUT こんにちは` / `HISTORY 履歴`), per-mode
  `expectf` with upper/lower counts, pane-isolation `row_diffs`, and
  inventories 68/3/10/4 plus the ten `STAGE_LOGS`. Negative controls
  reject `.changed` removal, single-encode, missing configure, narrowed
  oracle, helper removal, short strings, `expectf` downgrade and lost
  isolation diffs.
- Existing build-entry control: exit 0, 1 test (`build-entry.log`).
- Targeted Odin run: `odin test odin/stream_composer` with
  `ODIN_TEST_THREADS=1`, memory tracking + fail-on-bad-memory, naming
  the two edited GPU tests, the same-target GPU fixture and the detached
  custom probe: exit 1 (`targeted.log`). All three GPU tests stop only
  at `gt.init Unavailable`; the detached probe passes. This proves both
  edited tests compile and reach `gt.init` in this sandbox, and that the
  previously passing same-target fixture fails identically here, so no
  Metal pixel result is claimed from this worker.
- Pending on verify (Metal host): full integrated `check.py` (all ten
  stages, manifest), native window/pixel/lifecycle acceptance, native
  mutation device controls, and `mise run test`. None is reported as
  passed here; the gate remains fail-closed until verify publishes fresh
  evidence.

Source sha256: `custom_test.odin`
b03be7d7196e1302c9af6a84c29f8ebd74803d72ca736013aa37f4fa1dadf7f1;
`surface_test.odin`
a9c472c282435660689e2b78c829c966b86c08267eb7ec50991d36595ff2bee9;
`check.py`
ac78edf4510ec4825427cf77b5e9ba496d480876265a83bb72b13611e6470325.

# Independent verification of integrated manifest native-log fix, 2026-12-18

Fresh foreground runs under `.raven/sc-test-manifest-visit/` (writable
mise cache under `mise-cache`; the prescribed isolated run directory
under the checkout-specific build root from `scripts/odin_paths.py`
was denied by this sandbox, `setup.log` exit 1, so runs used the
inherited temporary environment). No test defect was found and no
check was weakened; the only change in this visit is this record.
The implement step's fix is confirmed: `native_stage` in `check.py`
now writes an aggregate evidence-root `native.log` after all four
native sub-stages pass, and nothing on early failure.

- Publish probe (`probe-publish.log`, exit 0): the pre-fix layout
  (only the deep `native/native.log`, as in the `tibbl_70` evidence)
  makes `publish_manifest` return False and publishes nothing; the
  corrected root `native.log` layout publishes a manifest with
  `complete: true`, empty failures/skipped, and stages mapping
  exactly the ten required logs with `native` -> `native.log`; an
  empty root `native.log` still fails closed.
- Native-stage entry tests: exit 0, 3 tests (`unit-native-entry.log`);
  each sub-stage failure stops later steps and the root `native.log`
  appears only on full success.
- Standalone stages, each exit 0 with inputs unchanged and evidence
  complete: lean (`stage-lean.log`), vectors (`stage-vec.log`, 77
  vectors), deps (`stage-deps.log`), quint (`stage-quint.log`, 106
  traces / 4,161 states), replay (`stage-replay.log`, debug and speed
  clean and restored, `Replayed 106 traces ... leaks=0
  bad_frees=0`), compile-native (`stage-compile.log`) and
  compile-native-mutations (`stage-compilemut.log`, all 15 artifacts;
  device execution not performed).
- Debug stage: exit 1 (`stage-debug.log`; detail in
  `debug-evidence/debug.log`). Composer 58 tests, 3 failed, all
  `gt.init Unavailable` GPU fixtures; decisions 3/3 pass.
- Speed stage: exit 1 (`stage-speed.log`), same 58/3 GPU result.
- Editor stage: exit 1 (`stage-editor.log`; detail in
  `editor-evidence/editor.log`). CPU inventories pass in both builds
  (document_view 69, stream 31, editor 102, integration 6);
  rich_editor 92 tests with 12 GPU `Unavailable` fixtures in each build.
- Native stage: exit 1 in this sandbox (`stage-native.log`). Both
  native compilations exit 0 with valid artifacts and unchanged
  inputs (`native-evidence/native/native-compile.log`), then the
  tracked native tests report the same three GPU `Unavailable`
  fixtures (`native-evidence/native/native-tests.log`), so the smoke
  sub-stage never runs and no root `native.log` is written
  (`native-evidence/native.log` absent), confirming the aggregate is
  written only after full native success.
- Integrated `check.py`: exit 1 at debug (`final-integrated.log`),
  after lean, vectors, quint and replay passed with their logs at
  the evidence root in `final-evidence/`; no manifest was published
  (`final-evidence/manifest.json` absent).
- `mise run test`: exit 1 at sprite-cache, four
  `gputest.init: Unavailable` failures (`suite.log`).

No native window, Metal frame, pixel/lifecycle result or mutation
device control was established in this worker. This worker also did
not rerun the implement step's full 91-test unit suite (1726s there);
the focused native-stage entry tests above pass unchanged. The
integrated manifest remains to be published by the verify node on
the Metal-capable host, where the `tibbl_70` run already passed
every stage; with this fix its root `native.log` now satisfies
`publish_manifest`. Native acceptance and the integrated manifest
remain open here; the gate stays fail-closed.

# Independent verification of focus-redraw mutation fix, 2026-12-18

Fresh foreground runs under `.raven/sc-test-focusfix-visit/` (writable
mise cache under `mise-cache`; the prescribed isolated run directory
under the checkout-specific build root from `scripts/odin_paths.py`
was denied by this sandbox, `setup.log` exit 1, so runs used the
inherited temporary environment). No test defect was found and no
check was weakened; the only change in this visit is this record.
The implement step's history-unique `focus-redraw` mutation target
(`r := select_locked(s,anchor,pos)` context in `check.py`) is
confirmed: the mutant source differs from clean by exactly that one
history line, with the editor line intact.

- Checker unit tests: exit 0, 91 tests OK (`checker-all.log`);
  mutation-compile module alone exit 0, 5 tests (`unit-mutation.log`).
- `--compile-native-mutations`: exit 0 (`stage-compile-mut.log`),
  all 15 artifacts built fresh in `compile-mut-evidence/` with no
  `focus-redraw` inventory FAIL. The implement worker's exit 1 there
  was solely the sandbox mise-cache `Operation not permitted`
  diagnostic, which the stage correctly rejects; with a writable
  cache the same stage passes unchanged. Device execution of the
  compiled mutant was not performed in this worker.
- Standalone stages, each exit 0 with inputs unchanged and evidence
  complete: lean (`stage-lean.log`), vectors (`stage-vec.log`, 77
  vectors), deps (`stage-deps.log`), quint (`stage-quint.log`, 106
  traces / 4,161 states), replay (`stage-replay.log`, debug and speed
  clean and restored, `Replayed 106 traces ... leaks=0
  bad_frees=0`), compile-native (`stage-compile.log`; device
  execution not performed).
- Debug stage: exit 1 (`stage-debug.log`; detail in
  `debug-evidence/debug.log`). Composer 58 tests, 55 passed; the
  three failures are `gt.init Unavailable` GPU fixtures. Decisions
  3/3 pass.
- Speed stage: exit 1 (`stage-speed.log`; detail in
  `speed-evidence/speed.log`), same 58/3 GPU `Unavailable` result.
- Editor stage: exit 1 (`stage-editor.log`; detail in
  `editor-evidence/editor.log`). CPU inventories pass in both builds
  (document_view 69, stream 31, editor 102, integration 6);
  rich_editor 92 tests with the same 12 GPU `Unavailable` fixtures
  in each build.
- Integrated `check.py`: exit 1 at debug (`final-integrated.log`),
  after lean, vectors, quint and replay passed with
  `evidence complete: True` in `final-evidence/`; no manifest was
  published (`final-evidence/manifest.json` absent).
- `mise run test`: exit 1 at sprite-cache, four
  `gputest.init: Unavailable` failures (`suite.log`).

No native window, Metal frame, pixel/lifecycle result or mutation
device control was established in this worker. Native acceptance,
device execution of the focus-redraw mutant and the integrated
manifest remain open on the verification device; the gate stays
fail-closed.

# Independent verification of selection/custom/paint-guard visit, 2026-12-18

Fresh foreground runs under `.raven/sc-test2-visit/` (writable mise cache
under `mise-cache`; the prescribed isolated run directory under the
checkout-specific build root from `scripts/odin_paths.py` was denied by
this sandbox, `mktemp-err.log` exit 1, so runs used the inherited
temporary environment). No test defect was found and no check was
weakened; the only change in this visit is this record.

- Checker unit tests: exit 0, 91 tests OK (`checker-all.log`).
- Standalone stages, each exit 0 with inputs unchanged and evidence
  complete: lean (`stage-lean.log`), vectors (`stage-vec.log`, 77 vectors),
  deps (`stage-deps.log`), quint (`stage-quint.log`, 106 traces / 4,161
  states, select/selectrev/selectall/copy 232/215/228/242), replay
  (`stage-replay.log`, debug and speed clean and restored,
  `Replayed 106 traces ... leaks=0 bad_frees=0`), compile-native
  (`stage-compile.log`; device execution not performed).
- Debug stage: exit 1 (`stage-debug.log`; detail in
  `debug-evidence/debug.log`). Composer 58 tests, 55 passed; the three
  failures are `gt.init Unavailable` GPU fixtures
  (pointer capture, history GPU clip, surface). Decisions 3/3 pass.
- Speed stage: exit 1 (`stage-speed.log`; detail in
  `speed-evidence/speed.log`), same 58/3 GPU `Unavailable` result.
- Editor stage: exit 1 (`stage-editor.log`; detail in
  `editor-evidence/editor.log`). CPU inventories pass in both builds
  (document_view 69, stream 31, editor 102, integration 6); rich_editor
  92 tests with the same 12 GPU `Unavailable` fixtures in each build.
- Integrated `check.py`: exit 1 at debug (`final-integrated.log`), after
  lean, vectors, quint and replay passed with `evidence complete: True`
  in `final-evidence/`; no manifest was published
  (`final-evidence/manifest.json` absent).
- `mise run test`: exit 1 at sprite-cache, four
  `gputest.init: Unavailable` failures (`suite.log`).

This confirms the implement step's GPU diagnosis in this worker:
`gputest.init` reports `Unavailable`, so no native window, Metal frame,
pixel/lifecycle result or mutation device control was established here.
Native acceptance and the integrated manifest remain open on the
verification device; the gate stays fail-closed.

# Quint/replay scratch fallback and independent stage run, 2026-12-18

The replay runner's private scratch directory was created only under the
checkout-specific build root from `scripts/odin_paths.py`. In a sandboxed
worker that directory is not writable, so the integrated Quint stage failed
before running any trace (`PermissionError` on `mktemp`-style creation,
inputs unchanged). `isolated_scratch` in
`odin/stream_composer/tools/verify_replay.py` now tries the normal build
root first and, only when creation there fails, falls back to a private
`run.` directory under the checkout's `.raven`. The fallback covers creation
failures only, never failures inside the run; `TMPDIR`/`TMP`/`TEMP` still
point at the private directory for the run and it is removed on exit. A new
control in `test_replay_runner.py` covers build-root use, fallback with
cleanup, and failure when both parents deny creation. No check was weakened:
stage evidence, statuses, fingerprints and inventories are unchanged.

Foreground evidence under `.raven/sc-test-visit/` (fresh evidence dirs
`lean-evidence`, `vectors-evidence`, `deps-evidence`, `quint-evidence`,
`replay-evidence`, `compile-evidence`, `debug-evidence`; writable mise cache
under `mise-cache`):

- Before the fix: `quint-before.log` exit 1, `PermissionError` creating the
  run directory under the build root, inputs unchanged.
- Runner controls: exit 0 (`runner-unit.log`, 4 tests including the new
  scratch control).
- Integrated standalone stages, each exit 0: lean (`stage-lean.log`),
  vectors (`stage-vec.log`), deps (`stage-deps.log`), quint
  (`stage-quint.log`, 106 traces / 4,161 states, evidence complete),
  replay (`stage-replay.log`, debug and speed clean and restored,
  `Replayed 106 traces ... leaks=0 bad_frees=0`).
- Checker unit tests: exit 0; 89 tests OK across all modules in
  `odin/stream_composer/tests` (`checker-all2.log`). The first discover
  attempt exited 1 because the tests directory is not importable for
  discovery (`checker-all.log`); the explicit module list is the evidence.
- `--compile-native`: exit 0 (`compile.log`). `--debug-stage`: exit 1
  (`stage-debug.log`); the composer run reports the same three GPU fixtures
  `Unavailable` in this worker.
- `mise run test`: exit 1 at sprite-cache with four
  `gputest.init: Unavailable` failures (`suite.log`).

No native window, Metal frame, or device execution ran in this worker, so
native pixel/lifecycle acceptance, the mutation device controls and the
integrated manifest remain open; no manifest was published.

# History focus redraw device mutation control, 2026-12-18

The native mutation worker now compiles clean, focus-redraw-disabled, and
restored binaries for the history pointer regression. The device gate requires
both editor modes to fail the named redraw assertion for the mutant, with exact
status, test identity, tracking, diagnostics and matching artifact hashes.
Independent controls exercise rejected statuses, unrelated failures, diagnostics,
substituted artifacts, and changed inputs. The real mutation result and its
expected diagnostic have not been validated on a Metal device. The complete
native pixel and lifecycle inventory remains incomplete and publication remains
disabled.

Foreground evidence under `.raven/focus-redraw-control-visit/`:

- `unit.log`: exit 0; five checker tests passed.
- `native.log`: exit 0; all 15 mutation binaries compiled. Detailed commands,
  statuses, hashes and unchanged source fingerprints are in
  `native/native-mutation-compile.log`. The device binaries were not run.
- `check.log`: exit 1 at Quint. `integrated/quint.log` records that the normal
  checkout-specific build root denied creation of the private run directory;
  Lean and vectors passed before that point. No manifest was published.
- `suite.log`: `mise run test` exit 1; four sprite-cache GPU fixtures reported
  `Unavailable`.
- `setup.log`: the normal build root denied the required isolated run directory.
  The other commands used inherited temporary settings and a writable mise cache.

# Final owner release reentry control, 2026-12-18

The mutation stage now runs the final-owner-release regression on clean,
mutant and restored copies. The mutant removes the handle guard while the
allocator frees the owner; the control requires both specific reentry failures,
one test, memory tracking, clean diagnostics and statuses 0, 1 and 0. The
stage fingerprints its source inputs and still fails closed because the full
native pixel and lifecycle acceptance inventory is incomplete. This control
checks allocator reentry, not device frame retirement.

Foreground evidence is in `.raven/final-release-visit/`:

- `actual-final.log`: exit 0; the three detailed test logs are under
  `actual-final/`. The first attempt, `actual.log`, exited 1 because the
  checker expected the wrong formatting for Odin's enum diagnostic; that
  matcher was corrected without weakening the required assertions.
- `unit.log`: exit 0; six independent checker and mutation wiring tests passed.
- `native.log`: exit 0; native tests and standalone consumer compiled, with
  no device execution.
- `check-final.log`: exit 1 at Quint after Lean and vectors; the complete
  `integrated/quint.log` records the sandbox denying creation of a private
  directory under the normal checkout-specific build root. The initial
  `check.log` exited 1 because the evidence directory was not pre-created.
- `suite.log`: `mise run test` exit 1; four sprite-cache GPU fixtures reported
  `Unavailable`.

The prescribed temporary run directory could not be created under the normal
build root; these commands used the inherited temporary environment and a
writable mise cache. Native acceptance and integrated success remain open;
no manifest was published.

# Visible history frame mutation control, 2026-12-18

The mutation stage now exercises the invariant that visible clipped history
admits a frame even if the editor is unusable. It runs the real history test
on clean, mutant and restored package copies. The mutant removes the history
visibility condition and must fail the named assertion. The control requires
exact status and failure identity, tracking and clean diagnostics; the enclosing
stage fingerprints its inputs. This does not establish native pixel or lifecycle
acceptance, and the integrated gate remains fail-closed.

Foreground evidence is in `.raven/visible-frame-visit/`:

- `unit-final.log`: exit 0; independent controls reject an unrelated failure,
  timeout, surviving mutant, warning, missing tracking and failed restoration.
- `actual-final.log`: exit 0; `actual-final/visible-frame-{clean,mutant,restored}.log`
  record exits 0, 1 and 0, with the intended assertion in the mutant.
- `wiring-final.log`: exit 0, five mutation compilation and wiring tests.
  `wiring.log` was interrupted (exit 130) and is not passing evidence.
- `native-final.log`: exit 0; native test and consumer compilation passed;
  device execution was not performed.
- `check-final.log`: exit 1 at Quint after Lean and vectors; the complete
  `check-final/quint.log` records the build-root permission denial. No manifest
  was published.
- `suite.log`: `mise run test` exit 1; four sprite-cache GPU fixtures reported
  `Unavailable`. `setup.log`: exit 1 creating the required private run directory
  under the normal checkout build root; commands used inherited temporary settings.
  The first combined run was interrupted, exit 130, during its unit test.

Full native rendering, lifecycle, mutation and integrated acceptance remain open.

# Caret reveal mutation control

The mutation inventory now runs the multiline Code insertion test on clean,
caret-reveal-disabled and restored package copies. The mutant must fail the
specific scroll assertion in the named test; status, tracking, diagnostics,
and the clean and restored runs are checked. The enclosing stage fingerprints
its inputs and remains fail-closed on incomplete native acceptance.

Foreground evidence is under `.raven/caret-control-visit/`:

- `unit.log`: exit 0; independent controls reject surviving or unrelated
  mutants, timeouts, warnings, missing tracking and failed restoration.
- `actual.log`: exit 0; `actual/caret-{clean,mutant,restored}.log` contain
  the real test commands and final statuses. `wiring-final.log`: exit 0,
  two mutation stage wiring tests. The initial `wiring.log` exited 1 due to
  Python's nested-block limit; the test was fixed before the final run.
- `native.log`: exit 0; native test and consumer binaries compiled, without
  device execution. `check.log`: exit 1 at Quint; the detailed `check-evidence/
  quint.log` records the build root permission denial. No manifest was published.
- `suite.log`: `mise run test` exit 1; four sprite-cache GPU fixtures reported
  `Unavailable`. `setup.log`: exit 1 creating the prescribed private run
  directory under the normal checkout build root; runs used inherited temporary
  settings. Full native pixel and lifecycle acceptance remains unverified.

# Checked build stage access and inventory

Exposed independent debug and speed stages using the integrated build gate.
They require fresh evidence, exact counts, clean diagnostics, tracking and
unchanged inputs, and do not publish a manifest. The composer inventory is
now 53 tests, observed in both builds; the native test gate was updated to
the same count. The integrated build failure test now mocks Quint and replay
explicitly, preserving its failure assertions without running those stages.

Foreground evidence is under `.raven/build-stage-visit/`:

- `focused-final.log`: exit 0, four routing, inventory, status and diagnostic
  controls passed. `unit-final.log` and `focused.log` were interrupted, exit
  130; neither is passing evidence. The initial `unit.log` exited 1 because
  system Python could not parse the existing test module; the final controls
  used the pinned Python.
- `debug-final.log`: exit 1; `debug-final-evidence/debug.log` records 53
  composer tests, three GPU fixture failures, and three passing decision tests.
  `speed.log`: exit 1 before the count correction; its stage log records the
  same 53 tests and three unavailable GPU fixtures.
- `compile-final.log`: exit 0; native test and consumer binaries compiled.
  No device execution was performed.
- `check-final.log`: exit 1 at Quint; `check-final-evidence/quint.log` records
  denial of a private directory under the normal checkout-specific build root.
  No manifest was published. `suite-final.log`: exit 1; four sprite-cache
  GPU fixtures were unavailable.

The normal build root denied the prescribed isolated run directory, so the
commands used inherited temporary settings without changing HOME. Full native
acceptance, mutation inventory and integrated acceptance remain incomplete.

# Empty-history focus mutation control, 2026-12-18

Added a clean, mutant and restored executable control to the mutation stage.
The mutant leaves the editor focused after clicking an empty history pane. It
must fail exactly the three intended assertions in each of the Code and Rich
modes; the gate also requires the subprocess statuses, tracking and clean
diagnostics. The stage records the result and continues to fail closed because
the complete native pixel and lifecycle inventory is not implemented. This
control does not represent the gesture in Quint or establish native delivery.

Foreground evidence and final statuses are in `.raven/empty-focus-control-visit/`:

- `actual-final.log`: exit 0; `actual-final/empty-focus-{clean,mutant,restored}.log`
  record exits 0, 1 and 0. `actual.log` exited 1 because mise cache warnings
  were correctly rejected; the final run used a writable mise cache.
- `unit.log`: exit 0, independent negative controls; `wiring.log`: exit 0,
  five native mutation and wiring tests.
- `compile.log`: exit 0, native tests and consumer compiled; device execution
  was not performed.
- `check.log`: exit 1 at Quint, after Lean and vectors. `check-evidence/quint.log`
  records permission denial creating the required run directory under the normal
  checkout-specific build root. No manifest was published.
- `suite.log`: `mise run test` exit 1; four sprite-cache tests could not initialize
  their GPU fixture. The normal build root denied the prescribed private run
  directory, so these commands used inherited temporary settings, without changing
  HOME. Native acceptance, full mutation coverage and integrated success remain open.

# Native test worker-to-device handoff, 2026-12-17

Added a native test handoff stage. Successful worker compilation records the
checkout source fingerprints and native test binary hash. `--native-test-handoff`
requires a fresh evidence directory, an absolute non-symlinked worker path below
`.raven`, single-link files, matching fingerprints, and the existing exact test
count, tracking, status and diagnostic checks. It rechecks inputs after execution.
This detects accidental staleness or substitution, not malicious replacement of
both inventory and binary. It does not publish a manifest or establish native
window, pixel or lifecycle acceptance.

Complete foreground logs and final exit statuses are under
`.raven/native-test-handoff-visit/`:

- `unit.log`: exit 0; independent controls reject stale source inventory,
  substituted binary, symlinked inventory, failed execution and binary change
  during execution. The pass case uses a mocked device execution.
- `compile.log`: exit 0; native test and consumer binaries compiled, with
  details in `compile-evidence/native-compile.log` and
  `compile-evidence/native-consumer-compile.log`. No device run was performed.
- `check.log`: exit 1 at Quint after Lean and vector stages. The complete
  `check-evidence/quint.log` records permission denial creating the private run
  directory. No success manifest was published.
- `suite.log`: `mise run test` exit 1; four sprite-cache tests reported an
  unavailable GPU fixture.
- `setup.log`: exit 1 creating the required private temporary directory under
  the normal checkout-specific build root. These runs used inherited temporary
  settings, so they do not establish isolated-run acceptance.

Device execution of this handoff, full native pixel and lifecycle acceptance,
the complete mutation inventory and integrated verification remain open.

# Independent replay stage entry, 2026-12-17

Added `--replay-stage` to run the existing integrated replay gate independently
in fresh evidence, including its Quint inventory, corrupt-input controls,
source fingerprints and exact evidence checks. Independent tests cover routing,
failed evidence, reused directories and the absence of a manifest. This exposes
an existing stage; it does not implement the missing native acceptance inventory.

Foreground logs and final statuses are in `.raven/replay-entry-current/`:

- `unit.log`: five replay entry and runner controls passed, exit 0.
- `replay.log`: exit 1; `replay-evidence/replay.log` records the sandbox denial
  of the required private run directory under the normal checkout build root.
  Real replay and its negative controls were not executed.
- `check.log`: exit 1 at Quint after Lean and vectors; the same denial is in
  `check-evidence/quint.log`. No manifest was published.
- `compile.log`: native test and consumer compilation passed, exit 0; no device
  execution is claimed.
- `suite.log`: `mise run test` exit 1; four sprite-cache GPU fixtures reported
  `Unavailable`. `setup.log` records the private-directory denial, exit 1;
  these checks used inherited temporary settings.

Full native pixel and lifecycle acceptance, mutation inventory and integrated
acceptance remain incomplete.

# Independent Quint stage entry, 2026-12-17

Extracted the existing integrated Quint runner into `quint_stage` and exposed
`--quint-stage` for a fresh evidence directory. Both paths use the same exact
trace inventory, corruption controls, source fingerprints, diagnostic checks
and subprocess status. The independent entry does not publish a manifest.
This exposes an existing stage; it does not complete the native acceptance or
mutation inventory.

Foreground evidence is under `.raven/quint-entry-visit/`:

- `unit.log`: two independent tests passed, exit 0. They cover failed status,
  incomplete evidence, changed inputs, reused evidence and manifest absence.
- `quint.log`: exit 1. `standalone/quint.log` records that the sandbox denied
  the private run directory under the normal checkout-specific build root.
  Real trace acceptance therefore remains unverified.
- `compile.log`: native test and consumer compilation passed, exit 0; execution
  on a Metal device was not performed.
- `check.log`: integrated check exit 1 at Quint after Lean and vectors passed;
  `integrated/quint.log` records the same private-directory denial. No manifest
  was published.
- `suite.log`: `mise run test` exit 1 with four unavailable sprite-cache GPU
  fixtures. `setup.log` records the denied prescribed private run directory,
  exit 1; these checks used inherited temporary settings.

Complete native pixel and lifecycle acceptance, mutation coverage, real Quint
and replay evidence, and integrated acceptance remain open.

# Device mutation assertion identity, 2026-12-17

The device mutation gate now requires each expected assertion to originate in
the intended Odin test and file, in addition to the existing exact error count,
message, subprocess status, tracking and diagnostic checks. Independent controls
reject the same assertion attributed to another test or another file. This
strengthens an existing stage; it does not complete a missing acceptance stage.

Foreground evidence, including final statuses, is under
`.raven/device-test-identity/`:

- `unit.log`: four independent checker tests passed, exit 0.
- `compile.log`: all nine native mutation variants compiled, exit 0; detailed
  compiler evidence is in `compile-evidence/native-mutation-compile.log`. No
  device execution is claimed.
- `check.log`: integrated checker exit 1 at Quint. `check-evidence/quint.log`
  records the normal checkout build root denying its private run directory.
  No success manifest was published.
- `suite.log`: `mise run test` exit 1; four sprite-cache GPU fixtures reported
  `Unavailable`.
- `setup.log`: the normal checkout-specific build root denied creation of the
  prescribed private run directory. The above runs used inherited temporary
  settings. Native acceptance and the full mutation inventory remain open.

# Native mutation device runner, 2026-12-17

Added a device execution stage for the two compiled GPU mutation controls. It
requires clean and restored passes, the specific two mutant assertion errors,
memory tracking, stable executable fingerprints and clean diagnostics. It logs
each final exit status. `--native-mutation-device` compiles the six variants
then executes them; this is not the complete native or mutation acceptance gate.

Foreground evidence is under `.raven/native-mutation-device-visit/`:

- `unit.log`: exit 0, two tests, including simulated status, diagnostic,
  unrelated assertion and binary-change failures.
- `device.log`: exit 1; six builds returned zero and produced binaries, but
  cache-permission warnings caused compilation evidence to be rejected before
  device execution. See `evidence/native-mutation-compile.log`.
- `suite.log`: `mise run test` exit 1, four sprite-cache GPU fixtures unavailable.
- `check.log`: integrated checker exit 1; Lean notification split baseline did
  not pass cleanly. See `integrated/lean.log` and its control logs.

The prescribed private directory could not be created under the normal build
root (operation not permitted); these commands used inherited temporary settings.
No manifest was published. Native device execution, full mutation inventory and
integrated acceptance remain unverified.

# Independent mutation execution, 2026-12-17

The checker now exposes `--mutation-stage` for a fresh evidence directory, so
the existing clean, mutant and restored production controls can run even when
an earlier integrated stage fails. It remains fail-closed on the incomplete
native mutation inventory and never publishes a manifest. Independent routing
controls check success and failure propagation, reused evidence rejection and
absence of a manifest. The debug and speed build commands now also specify the
reviewed single-thread test setting.

Foreground logs and final exit statuses are in `.raven/independent-mutation-current/`:

- `unit.log`: two focused checker tests passed, exit 0.
- `mutation.log`: exit 1; `stage/mutations.log` records the vector and 13 CPU
  controls passing, while the history pixel clip and frame notification controls
  failed with unavailable GPU fixtures. The full mutation inventory is incomplete.
- `compile.log`: native test and consumer compilation passed, exit 0. Native
  device execution and acceptance were not established.
- `check.log`: exit 1 at Quint; `check/quint.log` records denial of the private
  run directory under the normal checkout-specific build root. No manifest was
  published.
- `suite.log`: `mise run test` exit 1; four sprite-cache tests could not
  initialize their GPU fixtures.

The sandbox denied creation of the prescribed isolated directory, so these runs
used inherited temporary settings. Native pixel and lifecycle acceptance,
complete mutation coverage and integrated verification remain open.

# Command shortcut composition mutation, 2026-12-17

The mutation stage now runs the production Command-shortcut composition
regression against clean, mutant and restored copies. The mutant resolves an
active mark for an unrecognized host shortcut. It must fail the two specified
assertions for each editor mode; clean and restored runs must pass. Independent
controls reject a surviving mutant, unrelated failure, warnings and failed
restoration. This is detached input evidence, not native IME acceptance. The
mutation inventory remains incomplete and manifest publication stays disabled.

Foreground evidence is in `.raven/command-mutation-visit/`:

- `actual-final.log`: exit 0; `actual-final/command-{clean,mutant,restored}.log`
  record exits 0, 1 and 0 with the required four assertion failures. The earlier
  `actual.log` exited 1 because the initial diagnostic parser counted a substring
  in both assertions; it was corrected before the final run.
- `focused.log`: one independent gate test passed, exit 0. `unit.log`: the full
  Python checker suite was interrupted, exit 130, and is not passing evidence.
- `compile.log`: native tests and consumer compiled, exit 0; device execution
  was not performed.
- `check.log`: integrated checker interrupted during vectors, exit 130; no
  integrated acceptance or manifest. `suite.log`: `mise run test` exit 1,
  with four sprite-cache GPU fixtures unavailable.
- `setup.log`: the normal checkout-specific build root denied the private run
  directory, exit 1. These commands used inherited temporary settings and do
  not establish isolated-run acceptance.

The executable native pixel and lifecycle mutation inventory and integrated
acceptance remain incomplete.

# Independent editor stage entry, 2026-12-17

`check.py --editor-stage` runs the existing editor regression inventory in a
fresh evidence directory without passing the incomplete mutation stage. It
requires the same ten exact summaries, clean diagnostics, tracking and unchanged
inputs as the integrated stage. It never publishes a manifest. Independent
controls exercise success, failure and reused evidence; the existing stage
controls exercise every command's status and summary.

Foreground logs are under `.raven/editor-independent-visit/`:

- `unit.log`: two independent tests passed, exit 0.
- `editor-command.log`: interrupted, exit 130; the real editor stage did not
  finish and is not passing evidence.
- `compile.log`: native test and consumer compilation exited 0; the outer mise
  invocation emitted a cache permission warning. No device execution is claimed.
- `check.log`: exit 1 at Quint. `check-evidence/quint.log` records the normal
  checkout build root denying creation of the private run directory.
- `suite.log`: `mise run test` exited 1; four sprite-cache GPU fixtures were
  unavailable. `setup.log` records exit 1 creating the required private run;
  the commands used inherited temporary settings.

Native pixel and lifecycle acceptance, the full mutation inventory, actual
editor regression acceptance and integrated success remain incomplete. This
entry point does not implement those missing stages or publish a manifest.

# Lean control evidence inspection, 2026-12-17

The Lean notification handoff now independently checks both isolated mutant
sources and the complete clean, mutant and restored logs. It requires the exact
mutations, theorem-specific diagnostic and exit status, clean successful logs,
and regular single-link files. Independent tests reject altered sources, forged
statuses, unrelated errors and extra diagnostics; the existing gate fixture now
models real output. This does not establish native acceptance or complete the
remaining integrated stages. Manifest publication remains disabled.

Foreground evidence is in `.raven/notification-content-current/`:

- `controls-final.log`: two focused independent tests passed, exit 0.
- `control.log`: actual Lean controls passed, exit 0; `actual.log`: their
  evidence passed the new inspection, exit 0. Individual proof logs are in
  `control/`.
- `check.log`: integrated checker exited 1 at Quint after Lean and vectors;
  `evidence/quint.log` records that the normal checkout-specific build root
  denied creation of a private run directory. No manifest was published.
- `compile.log`: native test and consumer compilation passed, exit 0; device
  execution and native acceptance remain unverified.
- `suite.log`: `mise run test` exited 1 with four unavailable sprite-cache
  GPU fixtures. `check-unit.log` was interrupted, exit 130, and is not a pass.

The required isolated run directory could not be created at the normal build
root; these checks used inherited temporary settings. Full native pixel and
lifecycle acceptance, complete mutation coverage and integrated verification
remain open.

# Frame notification lifecycle control, 2026-12-17

The mutation runner now exercises the real frame lifecycle in both editor modes
with clean, mutant and restored copies. The mutant misreports executed frame
releases as discarded; the control requires exactly the two mode-specific
notification assertions, memory tracking and clean diagnostics. The stage
still fails closed because its full native pixel and lifecycle inventory is
incomplete; manifest publication remains disabled.

Foreground evidence is under `.raven/frame-notification-visit/`:

- `unit.log`: three independent gate tests passed, exit 0, including unrelated
  failure, diagnostics, restoration and input-change rejection.
- `actual.log`: control exited 1; all three individual logs in `actual/` show
  `gputest.init: Unavailable`. The mutant was not validated on a Metal device.
- `compile.log`: native tests and consumer compiled, exit 0. The outer mise
  invocation reported a cache permission warning; no device run is claimed.
- `check.log`: integrated checker exited 1 at Lean notification control;
  `check-evidence/lean.log` reports the split-restored control did not pass
  cleanly. No success manifest was produced.
- `suite.log`: `mise run test` exited 1 with four sprite-cache GPU fixture
  initialization failures.
- `setup.log`: creation of the prescribed private run directory under the
  checkout-specific build root failed, exit 1. Runs used inherited temporary
  settings rather than the prescribed isolation.

Native acceptance, mutation completeness and integrated acceptance remain open.

# Replay evidence gate, 2026-12-17

The replay stage now requires the Quint inventory and exact debug and speed
clean/restored summaries, together with regular, nonempty, single-link build,
replay and negative-control logs. The three corrupt controls must each exit 1
and contain their particular rejection; clean and restored runs must exit 0
with the leak-free 105-trace summary. Diagnostics, changed source inputs and
missing evidence fail the gate. This is a handoff check, not proof of native
acceptance. Manifest publication remains disabled.

Foreground evidence is in `.raven/replay-evidence-visit/`:

- `unit.log`: two independent controls passed, exit 0. They exercise missing,
  unrelated, successful and diagnostic-bearing negative controls and a false
  replay summary, as well as subprocess failure.
- `compile.log`: native tests and consumer compiled, exit 0; no device
  execution is claimed.
- `check.log`: integrated checker exited 1 at Quint after Lean and vectors.
  `evidence/quint.log` records the build-root permission error, so the real
  replay evidence gate was not reached and no manifest was produced.
- `suite.log`: `mise run test` exited 1; four of 40 sprite-cache tests could
  not initialize the GPU fixture.
- `setup.log`: the normal checkout-specific build root denied creation of the
  prescribed private run directory, exit 1. These runs therefore did not use
  the prescribed isolated temporary directory.

Real replay on the current inputs, native pixel and lifecycle acceptance,
complete mutation evidence and integrated acceptance remain unverified.

# Quint evidence gate, 2026-12-17

The integrated Quint stage now requires the exact 105-trace summary, 4,144
states and all required operation and failure coverage, five named directed
traces, 50 traces for each seed, the four generated corrupt/truncated controls,
and five complete successful subprocess logs. Missing, empty, linked or
nonzero-log artifacts fail the gate. Input fingerprint and subprocess status
checks remain in force. This checks the runner's evidence, not refinement of
the full design; manifest publication remains disabled.

Foreground results and final statuses are under `.raven/quint-evidence-visit/`:

- `unit.log`: four focused independent controls passed, exit 0. These include
  false summaries, missing control evidence and a failed subprocess log.
- `compile.log`: native tests and example consumer compiled, exit 0; no
  device execution or native acceptance is established.
- `check.log`: integrated checker exited 1 at Quint after Lean and vectors.
  `check-evidence/quint.log` records that the runner could not create its
  required private directory under the normal checkout-specific build root.
  The new gate could not be validated with real traces and no manifest was
  published. `setup.log` records the same permission denial.
- `suite.log`: `mise run test` exited 1; four of 40 sprite-cache tests could
  not initialize their GPU fixtures.

Real Quint evidence, native pixel and lifecycle acceptance, complete mutations,
editor regressions and integrated acceptance remain unverified.

# Replay source-freshness gate, 2026-12-17

The replay stage now re-enumerates Odin sources under `odin`, `vendor/gekko`,
and `vendor/raven` after execution, along with the model, replay runner, path
helper and Raven executable. It records fingerprints and rejects added, removed
or modified inputs, as well as a nonzero subprocess status. Independent controls
exercise each case and the unchanged success case. This conservative inventory
does not establish the full transitive toolchain or native acceptance.

Foreground evidence with final exit statuses is in `.raven/replay-freshness-visit/`:

- `unit.log`: three independent runner controls passed, exit 0;
  `integration-unit.log`: the replay subprocess failure gate passed, exit 0.
- `compile.log`: native tests and consumer compiled, exit 0. No native device
  execution or acceptance is established.
- `check.log`: integrated checker exited 1 at Quint. Lean and vectors passed;
  `evidence/quint.log` records the denied private run directory under the normal
  checkout-specific build root. The new replay gate was not reached and no
  manifest was published. `temp.log` records the same permission failure.
- `suite.log`: `mise run test` exited 1; four sprite-cache tests reported
  `gputest.init: Unavailable`.

The executable native pixel and lifecycle acceptance stages, their mutation
controls, real replay on the current inputs, and integrated acceptance remain
open. This visit does not implement the missing native acceptance stage.

# Lean split mutation control, 2026-12-17

The Lean stage now also checks the reviewed pane partition theorem with a
clean–mutant–restored run. The mutant rounds both halves down, losing a pixel
at odd heights. It must fail specifically inside `split_partition`; the clean
and restored proofs must pass without diagnostics. Independent controls reject
a surviving mutant, an unrelated error, extra diagnostics and failed restore.
This tests the theorem, not the native rendering or refinement of the model.

Foreground evidence with final statuses is in `.raven/lean-split-visit/`:

- `unit.log`: independent controls passed, exit 0. `control.log`: actual Lean
  controls passed, exit 0; the split baseline, mutant and restored command
  logs record exits 0, 1 and 0 with the intended theorem failure.
- `compile.log`: native test and consumer compilation passed, exit 0; device
  execution and native acceptance were not established.
- `check.log`: integrated checker exited 1 at Quint after Lean and vectors;
  `evidence/quint.log` records the normal checkout-specific build root denying
  creation of its private run directory. No manifest was published.
- `suite.log`: `mise run test` exited 1; four sprite-cache GPU fixtures
  reported `gputest.init: Unavailable`. The normal build root also rejected
  the prescribed private `mktemp` directory; HOME and the build root were
  not changed. A writable mise cache under `.raven` was used.

Native pixel and lifecycle acceptance, complete mutation evidence, history
clip model/replay coverage, and integrated verification remain open.

# Restored viewport frame mutation control, 2026-12-17

The mutation runner now checks the native probe's restored-viewport guard in
an isolated production copy. A mutant accepting a frame with the same sequence
as the restoration must fail the named assertion; clean and restored runs must
pass. Independent controls reject a surviving mutant, an unrelated failure,
diagnostics and failed restoration. This establishes the guard's decision, not
actual frame presentation or candidate geometry. The mutation stage remains
fail-closed and cannot publish a manifest.

Foreground evidence and final statuses are under `.raven/frame-control-visit/`:

- `focused.log`: independent negative controls passed, exit 0; `stage-controls.log`:
  two mutation-stage controls passed, exit 0.
- `actual.log`: production control passed, exit 0; `actual/frame-clean.log`,
  `frame-mutant.log`, and `frame-restored.log` record exits 0, 1, and 0,
  with the mutant failing the intended assertion.
- `compile.log`: native tests and consumer compiled, exit 0; device execution
  and acceptance are unverified.
- `check.log`: integrated checker exited 1 at Quint after Lean and vectors;
  `evidence/quint.log` records the sandbox denying creation of a private run
  under the normal checkout-specific build root. No manifest was published.
- `suite.log`: `mise run test` exited 1; four sprite-cache tests reported
  `gputest.init: Unavailable`. The prescribed private run directory could not
  be created, and HOME and the build root were not changed.

Native pixel and lifecycle acceptance, the Code candidate-rectangle failure,
complete mutation evidence, and integrated verification remain open.

# Completed native probe mutation control, 2026-12-17

The mutation runner now checks the example's completed-phase guard in an
isolated production copy. The mutant advances a completed probe on a later
timer callback; the regression must fail twice in the named test, and clean
and restored runs must pass. Independent controls reject a surviving mutant,
an unrelated failure, diagnostics and a failed restoration. This tests the
probe's terminal decision, not real AppKit closure or GPU retirement. The
mutation stage still fails closed and cannot publish a manifest.

Foreground evidence is in `.raven/terminal-control-independent/`:

- `controls-final.log`: focused independent controls, exit 0.
- `actual-final.log`: production control, exit 0. The `actual-final/terminal-{clean,mutant,restored}.log`
  logs record exits 0, 1 and 0; the mutant fails the two phase assertions.
- `compile.log`: native test and consumer compilation, exit 0; device execution
  and acceptance remain unverified.
- `check-final.log`: exit 1 at Quint after Lean and vectors; `evidence-final/quint.log`
  records a permission error creating a private run under the normal build
  root. No manifest was published.
- `suite.log`: `mise run test` exited 1; four sprite-cache tests reported
  `gputest.init: Unavailable`. The attempted full Python discovery was
  interrupted and is not a passing check.

Native pixel and lifecycle acceptance, full mutation evidence and integrated
verification remain open.

# AppKit key-equivalent mutation control, 2026-12-17

The mutation stage now tests the native key-equivalent fallback using an
isolated production copy. A mutant that returns false without calling the
inherited handler must fail both named assertions, while the clean and restored
copies must pass. Independent controls reject an undetected mutant, unrelated
failure, diagnostic, and failed restoration. The mutation stage remains
fail-closed because native pixel and lifecycle acceptance are still missing.

Foreground evidence, with final exit statuses, is under
`.raven/key-equivalent-control-visit/`:

- `controls.log`: three independent checker tests passed, exit 0.
- `actual.log`: the production control passed, exit 0. The clean, mutant and
  restored logs under `actual/` record exits 0, 1 and 0; the mutant failed
  both required assertions.
- `compile.log` and `compile-evidence/native-compile.log`: native tests
  compiled, exit 0. This does not establish device execution or acceptance.
- `check.log`: exit 1 at Quint. Lean and vectors passed; `evidence/quint.log`
  records that the normal checkout-specific build root denied the private run
  directory. No manifest was published. `temp.log` records the same denial.
- `suite.log`: `mise run test` exited 1; four sprite-cache tests reported
  `gputest.init: Unavailable`.

Native pixel and lifecycle acceptance, complete mutation evidence, and full
integrated verification remain open.

# Production retirement decision control, 2026-12-17

The checker now runs a clean–mutant–restored control against an isolated copy
of the production retirement wrapper. The mutation reports an unfinished frame
as complete; the existing retirement test must reject it with the specific
`pending frame must remain held` assertion. Independent controls reject an
undetected mutant, unrelated compiler failure, diagnostic and failed restore.
This checks the decision wrapper, not real GPU retirement or lifecycle
acceptance. The mutation stage remains fail-closed and publishes no manifest.

Foreground evidence, including final exit statuses, is under
`.raven/retirement-control-visit/`:

- `controls.log`: three focused Python tests passed, exit 0.
- `actual.log`: the production control passed, exit 0. The individual
  `control/retirement-{clean,mutant,restored}.log` files record exits 0, 1,
  and 0; the mutant failed the required assertion.
- `compile.log` and `compile/native-compile.log`: native test compilation
  passed, exit 0; no device execution or native acceptance is established.
- `check.log`: integrated checker exited 1 at Quint after Lean and vectors.
  `evidence/quint.log` records the sandbox denying creation of a private run
  directory under the normal checkout-specific build root. No manifest exists.
- `suite.log`: `mise run test` exited 1 because four sprite-cache GPU fixtures
  reported `gputest.init: Unavailable`. `setup.log` records the denied private
  run directory. Other commands used the default temporary environment.

Native pixel and lifecycle acceptance, full mutation evidence, clip replay
coverage, and integrated verification remain open.

# Missing history pane mutation control, 2026-12-17

The mutation stage now runs a clean–mutant–restored control on an isolated
copy of the production frame-admission decision. The mutant suppresses a visible
history when the input is suspended. The existing CPU-only regression names the
required history assertion; the control rejects unrelated failures, extra errors,
diagnostics and a failed restoration. The mutation stage still fails closed:
this admission test does not establish native pixels or lifecycle acceptance.
No integrated manifest is published.

Foreground evidence with final statuses is under `.raven/pane-control-visit/`:

- `unit-final.log`: two independent checker controls passed, exit 0.
- `actual-retry.log`: control passed, exit 0; `actual-retry/pane-clean.log`,
  `pane-mutant.log`, and `pane-restored.log` report exits 0, 1, and 0. The
  mutant failed precisely the named history assertion. A writable mise cache
  was used without relaxing diagnostic rejection. `actual-final.log` records
  the prior rejected run, which included a mise cache permission warning.
- `check-retry.log`: exit 1 at Quint after Lean and vector stages passed;
  `evidence-retry/quint.log` records the normal checkout build root denying
  private temporary-directory creation. No manifest was produced. An earlier
  checker run correctly rejected a source fingerprint change during verification.
- `suite.log`: `mise run test` exited 1; four sprite-cache tests could not
  initialize the GPU fixture. `temp.log` records the denied normal build root.

Native rendering and lifecycle, full production replay and integrated
acceptance remain unverified. This control does not prove pixels were presented.

# Native test execution gate, 2026-12-17

The native stage now executes its worker-compiled test binary on the verification
device before the window smoke probe. It requires the exact 39-test success
summary, memory tracking, clean diagnostics and unchanged source and binary
fingerprints. Independent controls reject failed status, wrong or duplicated
inventory, missing tracking, diagnostics and a changed binary. This gate does
not supply the missing native pixel and lifecycle acceptance; publication remains
disabled. The binary and tests must be run on a device with Metal available.

Foreground evidence is in `.raven/native-device-stage-visit/`:

- `focused-final.log`: independent gate control passed, exit 0.
- `compile.log` and `compile-evidence/native-compile.log`: worker compilation
  passed, exit 0. `device-command.log` and `native-tests.log`: device gate
  exited 1; 39 tests ran and three GPU fixtures reported `Unavailable`.
- `check.log`: integrated checker exited 1 at the vector control. Its
  `evidence/vectors/mark-mutant.log` includes the expected mutant failures and
  a mise cache permission warning, correctly rejected as a diagnostic. The
  integrated run did not reach the new native gate or publish a manifest.
- `suite.log`: `mise run test` exited 1; four sprite-cache GPU fixtures were
  unavailable. `controls.log` was interrupted, exit 130, and is not a pass.
- The normal checkout-specific build root denied the private `mktemp` run;
  `temp.log` records the root and exit 1. No HOME or build root override was used.

Full production mutation controls, history clip replay, native pixel and
lifecycle acceptance and the candidate-rectangle issue remain open.

# Vector mutation control, 2026-12-17

The vector runner now tests a deliberate fault in an isolated copy of the
production `live` decision. It requires the specific `live 6` assertion and
one failed test, then restores the copy and requires a passing run. The source
is never mutated. This covers one scalar decision, not the required full
production mutation suite or native acceptance. Manifest publication remains
disabled.

Foreground logs, including final statuses, are in `.raven/vector-mutant-visit/`:

- `python.log`: 27 controls passed, exit 0.
- `check.log`: exit 1 at Quint because the normal checkout-specific build root
  denied temporary directory creation. Evidence is `.raven/vector-check.RnlaKVzd/`;
  its `vectors.log` records the updated baseline, mutant and restored checks
  passing, with individual logs in `vectors/`. No manifest was published.
- `native-build.log`: example compiled, exit 0, with a mise cache warning;
  this does not establish native execution or rendering.
- `mise-test.log`: exit 1 after four sprite-cache fixtures reported Metal
  unavailable. `setup.log` records the denied isolated temporary directory.

Full native pixel and lifecycle verification, production mutations, editor
regressions and integrated acceptance remain incomplete.

# Editor regression stage, 2026-12-17

The checker now has an editor stage running the editor and editor-integration
packages in debug and speed, with memory tracking, single-threaded execution,
source fingerprints, explicit inventories (102 and 6), and rejection of failed,
missing, duplicated or diagnostic-bearing summaries. The inventories are based
on source annotations and still require confirmation by a clean real run. The
stage is reached only after the existing native smoke gate; full native and
mutation acceptance remain unfinished, and manifest publication stays disabled.

- The independent mocked stage control passed (1 test, exit 0), covering all
  four runs and negative controls: `.raven/editor-stage-work/focused-complete.log`.
- `check.py` exited 1 at Quint: its private run directory could not be created
  in the normal checkout-specific build root. Complete output and exit status:
  `.raven/editor-stage-work/check.log` and `.raven/editor-check.1juIm6zj/quint.log`.
  The checker did not reach the editor stage or publish a manifest.
- `mise run test` exited 1 after four sprite-cache tests reported
  `gputest.init: Unavailable`: `.raven/editor-stage-work/mise-test.log`.
- The independent editor run was blocked before execution by the same build-root
  permission failure. No actual editor or native acceptance is claimed. An
  earlier full Python control run was interrupted and is not passing evidence.

# Direct import boundary control, current run

The integrated checker now audits direct production imports in the composer,
decisions and example against explicit reviewed inventories, records source
SHA-256 hashes, and rejects unknown, foreign and unsupported import forms. The
independent control checks an allowed import and three rejection cases. This is
an additional boundary check, not a complete Odin parser or a substitute for
the compiler source-closure checks. Linked-library checks and subsequent
native, mutation and editor stages remain unfinished; publication stays disabled.

Foreground results, with complete output and final exit status:

- Python controls: 22 passed, exit 0, `.raven/stream-composer-direct-import/python.log`.
- Direct import audit: exit 0, `.raven/stream-composer-direct-import/direct.log`;
  the inventory and fingerprints are in `direct-imports.log` in the same directory.
- Integrated checker: exit 1 at the Lean notification control,
  `.raven/stream-composer-direct-import/check.log`; stage details are under
  `evidence/lean.log`. It did not reach the new gate or publish a manifest.
- `mise run test`: exit 1, `.raven/stream-composer-direct-import/suite.log`;
  four sprite-cache GPU fixtures reported `gputest.init: Unavailable`.

The normal checkout-specific build root denied creation of an isolated run
directory, so the checks ran without changing HOME or the build root. Native
acceptance and the full design remain unverified.

# External visibility control

The dependency stage now checks an independently generated importing package:
the public `Composer` and `history_count` must type-check, and an attempt to
use private `Owner` must fail with a diagnostic naming that symbol and its
visibility. An unrelated error, successful negative compilation, warnings,
timeout, or changed source fingerprints fail the control. Commands and exits
are recorded in `deps/visibility.log`. Direct-import and linked-library
checks remain unimplemented; the checker still fails closed before acceptance.

The focused Python control passed (1 test, exit 0) in
`.raven/composer-visibility-stage/controls.log`. The actual external public
compile passed and private compile produced the expected rejection (stage exit
0); complete output is `.raven/composer-visibility-stage/actual2/visibility.log`
and the wrapper status is in `actual2.log`. The first attempt exposed and
corrected a two-result assignment defect; `actual/visibility.log` records that
failure. The normal checkout build root denied a private run directory, so the
run used a checkout-derived root under `/private/tmp/composer-visibility-builds`.
`mise run test` exited 1 at the sprite-cache GPU fixture; complete output and
status are in `.raven/composer-visibility-stage/suite.log`.
The integrated checker exited 1 in the debug stage after Lean, vectors, Quint
and detached replay completed. Debug discovered 34 tests, three of which failed
because GPU fixtures were unavailable. Its full output and status are in
`.raven/composer-visibility-evidence.3nzGV65m/debug.log`; the checker log is
`.raven/composer-visibility-stage/check.log`. The expected count was updated
from 33 to the observed 34 after that run. The new visibility stage was not
reached by this integrated invocation and no manifest was published.
The updated inventory's mocked failure controls passed (1 test, exit 0;
`.raven/composer-visibility-stage/inventory.log`).

# Dependency source-closure stage

The checker now runs the package-design compiler source-closure helper for
decisions, the composer library, and the standalone example. It forbids test
sources, gputest and replay in production; decisions also forbids Gekko, and
the example requires the stream, document view, editor scene, rich editor,
rich paint and Gekko window source directories. Commands, statuses and source
fingerprints are recorded; nonzero status, diagnostics or changed fingerprints
fail the stage. Direct-import, linked-library, public consumer and private
visibility controls remain unimplemented, so the checker explicitly fails
after these partial checks and cannot publish a manifest.

The two focused Python controls passed (exit 0), and the three source-closure
commands passed in isolation (exit 0); complete logs are
`.raven/stream-composer-deps-stage/controls.log`, `deps.log` and
`source-closures.log`. The Python run emitted Xcode environment diagnostics.
`mise run test` exited 1 with four GPU initialization failures among 40
sprite-cache tests; the complete log is `.raven/stream-composer-deps-stage/suite.log`.
Full Python discovery was interrupted and is not passing evidence. The normal
checkout build root denied creation of a private run, so these runs used a
checkout-derived root under `/private/tmp/stream-composer-deps-builds`.
The fresh integrated checker exited 1 at debug: 33 tests ran and three GPU
fixtures were unavailable. Its complete output is
`.raven/stream-composer-deps-stage/check.log`, with stage evidence in
`.raven/composer-deps.1JpxjEKX/`. No manifest was published. The checker test
inventory was updated from 32 to 33 after this run for the added retirement
test; this correction has not been exercised by another full checker run.
The build-stage negative control passed after that correction (exit 0;
`.raven/stream-composer-deps-stage/inventory.log`).

# Checked package stages, previous run

The checker now runs the entire composer package in debug and speed after the
detached replay, with a fixed seed, inline execution, memory tracking, source
fingerprints and an exact 32-test result requirement. It rejects nonzero exit,
changed sources, absent memory tracking, diagnostics and unexpected inventory.
Independent controls cover nonzero debug and speed exits, a false success with
no tests, and a successful test summary accompanied by a warning. The checker
still deliberately fails closed after these partial stages; it does not publish
an acceptance manifest. The exact test inventory must be reviewed when tests are
added or removed. The model replay remains detached and does not establish native
event delivery or full refinement.

The fresh checker exited 1 in its Lean stage because the baseline rejected
environment diagnostics; complete output and status are in
`.raven/stream-composer-test-build-stage/check.log`, and the evidence directory
and Lean log are recorded there. No manifest was published. `mise run test`
exited 1 at sprite-cache, with four of 40 tests reporting GPU initialization
unavailable; complete output and status are in
`.raven/stream-composer-test-build-stage/suite.log`. The configured checkout
build root denied temporary directory creation, so these runs used an isolated
checkout-derived build root under `/private/tmp/stream-composer-builds`.

The Python controls passed 18 tests (exit 0; `python.log` in the same log
directory). Full package tests compiled and ran in both debug and speed: each
ran 32 tests and exited 1 because three GPU tests reported `Unavailable`
(`debug.log` and `speed.log`). The logs also contain environment diagnostics.
These runs do not establish native acceptance or exercise the new checker stages
end to end, since the fresh checker stopped earlier at Lean.

# Detached replay stage, previous run

The checker now invokes the detached replay in a fresh stage directory, records
its command and source fingerprints, and fails if the subprocess fails or
inputs change. A negative control injects a replay failure and checks that no
manifest is published. The stage regenerates its own directed and seeded
traces; it does not yet establish the full production refinement or native UI.
The checker deliberately remains fail-closed after this stage.

All commands ran in the foreground. Complete logs include final exit status:

- Python controls: 17 passed, exit 0, `.raven/stream-composer-test-replay-stage/python.log`.
- Checker: exit 1, `.raven/stream-composer-test-replay-stage/check.log`;
  integrated verification remains unimplemented and no manifest was published.
  Fresh evidence is `.raven/composer-replay-stage.tBqcLYvI/`. Its `quint.log`
  and `replay.log` exited 0: 105 traces, 4,144 states; debug and speed clean and
  restored replay each reported zero leaks and bad frees. Corrupted field,
  action, result and truncated trace controls were rejected. This is detached
  replay, not native acceptance.
- `mise run test`: exit 1, `.raven/stream-composer-test-replay-stage/suite.log`;
  four of 40 sprite-cache tests could not initialize `gputest` and the suite
  stopped. Mise cache diagnostics also appeared.

The normal checkout-derived build root rejected temporary directory creation;
these runs used a checkout-derived root under `/private/tmp/stream-composer-builds`.
Native windows and rendering, remaining integrated stages, diagnostics enforcement,
full mutation and editor regression evidence remain outstanding.

# Independent verification, current handoff

Acceptance remains unmet. Added a negative control asserting that a successful
Lean subprocess cannot advance the checker when an input fingerprint changes;
it also checks that no manifest is published. This exercises the checker, not
native behavior or the full contract.

Foreground commands and complete logs, including final exit statuses:

- Existing Python controls: 15 passed, exit 0,
  `.raven/stream-composer-independent-current/python.log`. This run preceded
  the new control. The new control passed separately (1 test, exit 0),
  `.raven/stream-composer-independent-current/changed-input.log`.
- `check.py`: exit 1, `.raven/stream-composer-independent-current/check.log`;
  it explicitly reports integrated verification is not implemented and did
  not publish a manifest. Fresh evidence is at
  `.raven/composer-independent.QrawlHLV/`: Lean, vectors and Quint logs each
  report exit 0. Quint generated 105 traces and 4,144 states and rejected a
  truncated control. These stages do not establish production refinement.
- `mise run test`: exit 1, `.raven/stream-composer-independent-current/suite.log`;
  four sprite-cache tests failed because `gputest.init` returned `Unavailable`.
  The suite stopped there.

The logs include mise cache diagnostics. Native window, input, rendering,
resource accounting, full regression and mutation evidence and the remaining
integrated stages are not established. No acceptance manifest was published.
The private checkout-derived temporary run was removed after completion.

# Quint inventory stage, current run

The checker now runs the detached Quint model's directed and seeded Rust-backend
trace generation, checks the exact inventory and coverage, rejects a truncated
trace, fingerprints the model, harness and Raven executable, and records each
subprocess command and exit status. A Python negative control verifies that a
nonzero Quint stage prevents publication. This is a partial model stage: it does
not replay production transitions, audit the full model contract, reject all
diagnostics, or provide the remaining integrated acceptance stages. The
checker still deliberately fails without publishing a manifest.

- Python controls: 15 passed, exit 0, `.raven/stream-composer-test-quint-new/python.log`.
- Final checker: exit 1, `.raven/stream-composer-test-quint-new/check-final.log`.
  The fresh evidence directory is recorded in `final-evidence-path.txt` there;
  its `quint.log` records 105 traces, 4,144 states, and exit 0. The checker
  emitted a mise cache warning and did not publish a manifest.
- `mise run test`: exit 1, `.raven/stream-composer-test-quint-new/suite.log`;
  four of 40 sprite-cache tests failed with `gputest.init: Unavailable`.

The configured checkout build root denied creation of an isolated run; these
checks used a checkout-derived root under `/private/tmp/stream-composer-builds`.
Native window, production replay, remaining mutation controls and integrated
acceptance are not established.

# Independent verification of native routing handoff

The reviewed acceptance criteria remain unmet. No new independent native event
test was implemented: the available environment cannot initialize the GPU, so
actual AppKit delivery, rendering and IME behavior remain unverified. Review of
`native_down` found two Control-W/Control-U routing blocks. Both check
`input_blocked`, which includes marked text, but the second lacks the first
block's editor-pane guard. Native history-pane event behavior needs a test; this
observation alone does not establish a failure. No production code was changed.

Foreground results, with complete output and final exit status:

- Python checker and vector controls: 14 passed, exit 0;
  `.raven/stream-composer-independent-76/python.log`. Injected failure messages
  are expected negative controls.
- `check.py`: exit 1, explicitly reporting that integrated verification is not
  implemented; no manifest was published.
  `.raven/stream-composer-independent-76/check.log`. The fresh evidence path is
  in `.raven/stream-composer-independent-76/evidence-path.txt`. Its `lean.log`
  passed the notification original and mutant control and its `vectors.log`
  passed 77 vectors in debug and speed, both exit 0. These partial results do
  not establish integrated acceptance.
- `mise run test`: exit 1; four of 40 sprite-cache tests failed because
  `gputest.init` returned `Unavailable`, stopping the suite.
  `.raven/stream-composer-independent-76/suite.log`.

The logs include Xcode or mise environment diagnostics. Production replay,
native windows and pixels, full mutation controls, resource accounting and
large-history acceptance remain outstanding independently of the GPU failure.
The checkout-derived isolated temporary run under
`ODIN_BUILD_ROOT=/private/tmp/stream-composer-builds` was removed on exit.

# Independent verification, 2026-12-17

The reviewed acceptance criteria are **not met**. The current `check.py` runs
partial Lean notification and scalar-vector controls, then deliberately exits 1;
it does not implement the remaining integrated stages or publish a manifest.
The existing independent tests do not establish native UI, production replay,
resource safety, or large-history acceptance. No new independent test was added
in this run.

All commands completed in the foreground; the following logs include final exit
statuses:

- `python3 -B -m unittest discover -s odin/stream_composer/tests`: 14 tests
  passed, exit 0. Injected failure messages are negative controls.
  `.raven/stream-composer-independent-75/python.log`.
- `check.py` with a fresh absolute evidence directory: exit 1 and no manifest.
  `.raven/stream-composer-independent-75/check.log`. The evidence directory is
  recorded in `.raven/stream-composer-independent-75/evidence-path.txt`.
  Its `lean.log` and `vectors.log` each record exit 0; the latter reports 77
  scalar vectors in debug and speed and rejected inventory controls. These
  partial stages emitted a mise cache warning and are not integrated acceptance.
- `mise run test`: exit 1 at sprite-cache, with four tests reporting
  `gputest.init: Unavailable`. Complete log:
  `.raven/stream-composer-independent-75/suite.log`.

The missing integrated verification is independent of the GPU failure. Native
rendering and the full requested regression and mutation evidence remain open.
The isolated temporary run used a checkout-derived path under
`ODIN_BUILD_ROOT=/private/tmp/stream-composer-builds` and was removed on exit.

# Test status

## Independent vector stage

`check.py` now runs the Lean scalar oracle and validates its 77-vector input
inventory, then runs generated assertions against a copy of the production
scalar decisions in debug and speed. Missing rows and a substituted maximum-ID
boundary are rejected. A Python control verifies a failed vector subprocess
prevents manifest publication. Source hashes are recorded before and after the
stage. This is a partial stage: it does not audit all proofs, check production
call sites, reject all environment diagnostics, or establish the native design.
The remaining integrated stages and success publication are not implemented.

Foreground evidence (all logs include final exit status):

- Checker: exit 1, intentionally fail-closed after the vector stage, with no
  manifest: `.raven/stream-composer-test-vectors/check-retry.log`. The fresh
  evidence directory is `.raven/composer-vector-evidence.noVJnGjY`; `lean.log`
  and `vectors.log` exited 0. Debug and speed each ran one test with 77 vector
  assertions and memory tracking, but debug emitted Xcode diagnostics and mise
  emitted cache warnings, so this is not clean integrated acceptance evidence.
- Independent Python controls: 14 tests passed, exit 0:
  `.raven/stream-composer-test-vectors/python-final.log`.
- `mise run test`: exit 1, four sprite-cache tests failed because GPU setup
  returned `Unavailable`: `.raven/stream-composer-test-vectors/suite.log`.
- The configured checkout build volume denied `mktemp`; the first checker
  attempt consequently failed its debug stage. Its log is
  `.raven/stream-composer-test-vectors/check.log`. The successful vector retry
  used a checkout-derived isolated run under `ODIN_BUILD_ROOT=/private/tmp/stream-composer-builds`.

Native rendering, model refinement, replay, full failure controls, and the
integrated verifier remain unverified. No success manifest was published.

## Independent verification, current handoff

Added a timeout negative control for the Lean preflight stage. It checks that a
subprocess timeout is recorded as a failure and no manifest is published. This
is a checker control, not a test of a completed integrated verifier.

Foreground results, with complete output and final exit status under
`.raven/stream-composer-independent-current73/`:

- `python3 -B -m unittest discover -s odin/stream_composer/tests`: 13 tests
  passed, exit 0 (`python-final.log`). The failure messages in this log are
  expected from injected negative controls.
- `python3 -B odin/stream_composer/check.py` with the fresh absolute evidence
  directory `evidence`: exit 1 (`check.log`). Its Lean notification control
  passed (`evidence/lean.log`), including original, mutant and restored runs,
  but the checker explicitly reports that integrated verification is not
  implemented. No manifest was published.
- `mise run test`: exit 1 (`suite.log`); four of 40 sprite-cache tests failed
  because `gputest.init` returned `Unavailable`. The suite stopped at that stage.

These results do not establish native rendering, public UI, full model replay,
performance, or integrated acceptance. The example directory exists now, but
its presence does not establish the executable consumer contract. The verifier
still lacks the required stages and success publication; GPU initialization is
a separate blocker. A first Python rerun completed but its shell wrapper used
zsh's read-only `status` variable; `python-final.log` is the corrected rerun.

## Independent Lean stage, current run

`check.py` now executes the existing Lean notification baseline, stale-observer
mutant and restored control in the supplied evidence directory. It records the
command, input SHA-256 hashes, output and exit status, rejects changed inputs or
an unsuccessful control, and still fails closed without publishing a manifest.
The stage is partial: the full axiom audit, vectors and all later integrated
stages have not been implemented by the checker. A Python negative control
injects a nonzero subprocess status and verifies it is recorded and rejected.

Foreground results (complete logs include exit status):

- Python controls: 12 passed, exit 0, `.raven/stream-composer-test-stage72/python-final.log`.
- Final `check.py`: exit 1, `.raven/stream-composer-test-stage72/check-final.log`.
  The Lean notification control passed, including its mutant and restored
  runs; the evidence location is recorded in `final-evidence-path.txt` in the
  same directory. The example and integrated stages remain unfinished; no
  manifest was published. An earlier run rejected Xcode diagnostics from the
  baseline, recorded in `check.log` and its evidence directory.
- `mise run test`: exit 1, `.raven/stream-composer-test-stage72/suite.log`;
  four of 40 sprite-cache tests failed with `gputest.init: Unavailable`.

The configured checkout build root rejected creation of a private run directory
in the sandbox, so the completed runs used a checkout-derived root under
`/private/tmp/stream-composer-builds`. Xcode diagnostics appeared in logs.
These results do not establish native rendering, production replay, or the
remaining acceptance requirements.

## Independent verification, current run

Added a checker negative control for a directory whose name starts with
`.raven` but is a sibling of it. It verifies that the evidence path must be a
real descendant and remains untouched on rejection. The checker is still an
unconditional fail-closed preflight; it does not execute the integrated stages.

Complete foreground logs, commands and exit statuses are in
`.raven/stream-composer-test-current-71/`:

- Python controls: 11 passed, exit 0 (`python-final.log`).
- Partial composer package: 27 passed in both debug and speed with memory
  tracking, exit 0 (`debug.log`, seed 67073085450177; `speed.log`, seed
  67192887243465). These runs do not establish native UI behavior.
- `check.py`: exit 1 (`check.log`), reporting the missing example and unfinished
  integrated verification. Its fresh evidence path is in `evidence-path.txt`;
  no manifest was published.
- `mise run test`: exit 1 (`suite.log`); four of 40 sprite-cache tests failed
  because `gputest.init` returned `Unavailable`. Xcode and mise also emitted
  environment diagnostics.

Native UI, rendering, integrated replay, mutation controls and performance
acceptance remain unverified. The missing implementation and verifier are
separate from the GPU initialization failure.

## Independent release reentry verification

Added `release_independent_test.odin`: a custom allocator reenters after freeing
the owner allocation and checks that draft inspection and destruction return
`Busy`, then that the handle reports `Closed` after teardown. This exercises
one lifecycle boundary, not native rendering or full acceptance.

Complete foreground logs, commands and final exit statuses are in
`.raven/stream-composer-test-review-70/`:

- Python checker and vector controls: 10 passed, exit 0 (`python.log`).
- Composer package: 26 tests passed in both debug and speed with memory
  tracking, exit 0 (`debug-final.log`, seed 66755362894688; `speed-final.log`,
  seed 66858534604583).
- `check.py`: exit 1 (`check.log`), reporting the missing example and that
  integrated verification is not implemented. The fresh evidence directory is
  recorded in `evidence-path.txt`; no manifest was published.
- `mise run test`: exit 1 (`suite-final.log`): four of 40 sprite-cache tests
  reported `gputest.init: Unavailable`. Logs also contain environment
  diagnostics.

The checker remains a fail-closed preflight, not the requested integrated
verifier. Native UI and rendering, production replay, mutation controls,
resource and performance acceptance remain unverified. No integrated success
is claimed.

## Current independent verification

The preflight negative control now checks missing-input diagnostics against the
actual inventory; the Quint file and replay directory appeared during this run.
This only verifies reporting of presence, not the completeness of either input.
The checker remains an unconditional fail-closed stub and the example was
missing at the time of the check. No manifest was published.

Complete foreground logs, commands and final exit statuses are in
`.raven/stream-composer-test-fresh-69/`:

- Python controls: 10 passed, exit 0 (`python-final.log`).
- Partial composer package: 23 passed in debug and speed with memory tracking,
  exit 0 (`debug.log`, `speed.log`). Debug seed 66323412679900; speed seed
  66417781881226. These do not establish native UI acceptance.
- `check.py`: exit 1 (`check.log`); no integrated stages ran. The fresh evidence
  directory is recorded in `evidence-path.txt`.
- `mise run test`: exit 1 (`mise-test.log`): four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`. The logs also include
  environment diagnostics.

Native rendering, UI dispatch, production replay, mutation controls, resource
and performance evidence, and a functioning integrated verifier remain
unverified. No independent final-release allocator reentry test was added.

## Independent verification of attempt 67

The current owner package passed its existing 23 tests in both debug and speed
with memory tracking, but the allocator reentry during final release has no
independent test. The required native UI, replay, mutation, and integrated
acceptance checks remain outstanding. No test or checker implementation was
added in this verification pass. `check.py` is still an unconditional
fail-closed preflight, not the specified integrated verifier.

Foreground commands and complete logs including final exit statuses are under
`.raven/stream-composer-test-attempt68/`:

- Python preflight and vector controls: 10 passed, exit 0 (`python.log`).
- Composer package: 23 passed in debug and speed, exit 0 (`debug.log`,
  `speed.log`); seeds 65930629143373 and 66053540545260 respectively.
- `check.py`: exit 1 (`check.log`); the model, replay and example are missing.
  The fresh evidence directory is recorded in `evidence-path.txt`; no success
  manifest was published.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  could not initialize `gputest`. The logs also contain Xcode diagnostics.

These results do not establish native or integrated acceptance. The missing
implementation and verifier are separate from the GPU initialization failure.

## Independent verification of attempt 66

Added `history_independent_test.odin` to verify that invalid UTF-8, an unknown
entry, an empty submission, and an invalid finish leave published history and the
next ID unchanged, and that a subsequent valid append succeeds. This exercises
the private history scaffolding, not the absent native composer.

Foreground commands, complete logs and exit statuses are under
`.raven/stream-composer-test-current-67/`:

- Python controls: 10 passed, exit 0 (`python.log`).
- Composer helpers: 19 passed in both debug and speed, with memory tracking,
  exit 0 (`debug.log`, `speed.log`). Rows: 10 passed (`rows.log`); decisions:
  3 passed (`decisions.log`), both exit 0.
- `check.py`: exit 1 (`check.log`), identifying the missing Quint model, replay
  and example. The fresh evidence directory is recorded in `evidence-path.txt`;
  no manifest was published. The checker remains a fail-closed preflight,
  not the required integrated runner.
- `mise run test`: exit 1 (`mise-test.log`); four sprite-cache tests failed
  because `gputest.init` was unavailable. Logs include environment diagnostics.

The native composer, consumer, model and replay remain unfinished. The requested
independent UI, native, mutation, performance and integrated acceptance checks
are not established by these helper tests.

## Independent verification of attempt 65

Added `transcript_independent_test.odin`, a table of independently calculated
quarter-point expectations around 2^63, zero, and the u64 maximum. It tests the
private scroll helper, not an integrated composer. All commands ran in the
foreground with a private temporary run. Complete logs, commands and exit
statuses are under `.raven/stream-composer-independent-66/`:

- Python checker and vector controls: 10 passed, exit 0 (`python.log`).
- Composer scaffolding: 17 tests passed in each of debug and speed with memory
  tracking, exit 0 (`debug-final.log`, `speed-final.log`).
- Rows: 10 passed (`rows.log`); decisions: 3 passed (`decisions.log`), exit 0.
- `check.py`: exit 1 (`check.log`), reporting the absent Quint model, replay,
  and example. The fresh evidence directory is in `evidence-path.txt` and
  no manifest was published. The checker remains a fail-closed preflight,
  not the required integrated stage runner.
- `mise run test`: exit 1 (`mise-test-final.log`); four sprite-cache tests
  reported `gputest.init: Unavailable`. Logs include environment diagnostics.

The native composer, consumer, production replay, model and integrated verifier
remain unfinished. The required UI, native rendering, replay, mutation and
large-history acceptance checks cannot be established from helper tests. No
integrated checker stages were implemented in this pass.

## Independent verification of attempt 64

The native composer, example, Quint model and production replay are absent.
The checker is still an unconditional fail-closed preflight, not the required
integrated verifier. No new tests or checker stages were implemented in this
pass; the available tests cannot establish the requested native, UI, replay,
mutation or performance behavior.

Foreground commands and complete logs with final exit statuses are under
`.raven/stream-composer-independent-65/`:

- Python controls: 10 passed, exit 0 (`python.log`).
- Composer helpers: 16 passed in each of debug and speed with memory tracking,
  exit 0 (`debug.log`, `speed.log`). Rows: 10 passed (`rows.log`); decisions:
  3 passed (`decisions.log`), both exit 0.
- `check.py`: exit 1 (`check.log`), reporting the absent model, replay and
  example. The fresh evidence path is in `evidence-path.txt`; it remained
  empty and no manifest was published.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  reported `gputest.init: Unavailable`.

These results do not constitute integrated or native acceptance evidence.
The missing implementation is separate from the GPU failure.

## Independent verification of latest handoff

The reviewed native composer, executable consumer, Quint model and production
replay are not present. `check.py` is an unconditional fail-closed preflight,
not the integrated verifier required by the design. Consequently the required
public UI, replay, mutation, native rendering and large-history acceptance checks
remain unimplemented and no integrated success manifest was published. No new
tests or checker stages were added in this verification pass.

Foreground commands, complete output and final exit statuses are recorded under
`.raven/stream-composer-independent-latest/`:

- Python checker and vector controls: 10 passed, exit 0 (`python.log`).
- Composer scaffolding: 14 passed in debug and 14 in speed, exit 0 with
  memory tracking (`debug.log`, `speed.log`). This includes the incremental
  history and projection tests, but does not establish public composer behavior.
- Row utilities: 10 passed (`rows.log`); scalar decisions: 3 passed
  (`decisions.log`), both exit 0 with memory tracking.
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. The fresh evidence directory is recorded in `evidence-path.txt`;
  no manifest was published.
- `mise run test`: exit 1 (`mise-test.log`): four sprite-cache tests failed
  because `gputest.init` returned `Unavailable`.

The logs also contain Xcode and mise environment diagnostics. These partial
results are not native or integrated acceptance evidence; the missing
implementation is independent of the GPU failure.

## Independent append-gate check

Added `assistant_independent_test.odin` to compare the private append gate with
the real stream owner's append result and error for user, live, finished and
unknown IDs, including empty, UTF-8, embedded NUL and invalid UTF-8 chunks.
This exercises scaffolding, not a native composer. The initial test used
invalid Odin loop syntax; corrected runs follow. Complete foreground logs,
commands and exit statuses are under `.raven/stream-composer-test-independent-62/`.

- Python preflight and vector controls: 10 passed, exit 0 (`python.log`).
- Composer package: 9 debug tests and 12 speed tests passed with memory
  tracking, exit 0 (`debug-final.log`, `speed-final.log`). Debug emitted
  Xcode environment diagnostics.
- `check.py`: exit 1 (`check.log`), reporting the absent model, replay and
  example. The evidence directory is recorded in `evidence-path.txt`; no
  success manifest was published. The checker is still a fail-closed stub.
- `mise run test`: exit 1 (`mise-test-final.log`); four of 40 sprite-cache
  tests failed because `gputest.init` returned `Unavailable`.

The native composer, executable consumer, Quint model, replay adapter and
integrated verifier are unfinished. UI, native rendering, replay, mutation,
resource and large-history acceptance are not established by these results.

## Independent verification of current implementation

The native composer, example, Quint model and production replay are absent.
`check.py` is an unconditional fail-closed preflight rather than the required
integrated verifier. No new test or checker implementation was made in this
run; the existing tests cover isolated helpers and preflight controls, not the
required end-to-end behavior. There is no integrated success manifest.

Foreground commands, complete output and final exit statuses are in
`.raven/stream-composer-independent-final/`:

- Python checker and vector controls: 10 passed, exit 0 (`python.log`).
- Composer helpers: 8 passed in each of debug and speed, exit 0 with memory
  tracking (`debug.log`, `speed.log`). Rows: 10 passed (`rows.log`); decisions:
  3 passed (`decisions.log`), both exit 0 with memory tracking.
- `mise run build:port-raven`: exit 0 (`build-raven.log`).
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. The fresh evidence directory is recorded in `evidence-path.txt`.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`.

The logs include environment diagnostics. These checks do not establish native
rendering, lifecycle, production replay, mutations or large-history acceptance.
The missing implementation and integrated verifier remain separate blockers
from the GPU failure.

## Independent verification of latest handoff

The native composer, example, Quint model and production replay remain absent.
The current `check.py` is an unconditional fail-closed preflight, not the
specified integrated verifier. No new test or checker implementation was made
in this run. Existing independent tests cover helpers and preflight controls;
they do not establish UI, rendering, lifecycle, replay, mutation or
large-history acceptance. No integrated manifest was published.

Foreground commands, complete output and final exit statuses are in
`.raven/stream-composer-independent-current/`:

- Python checker and vector controls: 10 passed, exit 0 (`python.log`).
- Composer helpers: 8 passed in each of debug and speed, exit 0 with memory
  tracking (`helper-debug.log`, `helper-speed.log`). Rows: 10 passed
  (`rows.log`); decisions: 3 passed (`decisions.log`), both exit 0.
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. The fresh evidence directory is recorded in `evidence-path.txt`.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`.

These partial results do not constitute native or integrated evidence. The
missing production interfaces and verification stages still require
implementation and independent acceptance testing.

## Independent verification of current handoff

The native composer, example, Quint model and production replay remain absent.
The existing checker is an unconditional fail-closed preflight, not the
specified integrated verifier. No new acceptance tests or checker stages were
implemented in this pass; the available helper tests do not establish native
UI, replay, mutation, lifecycle or large-history behavior.

Foreground runs with complete commands, output and final exit statuses are in
`.raven/stream-composer-test-current-60/`:

- Python checker and vector controls: 10 passed, exit 0 (`python.log`).
- Composer helpers: 8 passed in each of debug and speed, exit 0 with memory
  tracking (`helper-debug.log`, `helper-speed.log`). Rows: 10 passed
  (`rows.log`); decisions: 3 passed (`decisions.log`), both exit 0.
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. The fresh evidence path is in `evidence-path.txt`; no manifest was
  published.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`.

These results are partial and do not constitute native or integrated evidence.

## Independent verification of attempt 58

The implementation remains incomplete: the native composer, example, Quint
model and production replay are absent. `check.py` remains an unconditional
fail-closed preflight, not the required integrated stage runner. No new test or
checker implementation was completed in this pass. The existing helper tests
do not establish UI, lifecycle, native rendering, mutation or large-history
acceptance. No integrated manifest was published.

Foreground commands, complete outputs and final statuses are under
`.raven/stream-composer-test-current-59/`:

- Python checker and vector controls: 10 passed, exit 0 (`python.log`).
- Composer helpers: 8 passed in each of debug and speed, exit 0
  (`helper-debug.log`, `helper-speed.log`). Rows: 10 passed (`rows.log`);
  decisions: 3 passed (`decisions.log`), both exit 0.
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. The fresh evidence directory is recorded in `evidence-path.txt`.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`.

The logs include environment diagnostics. These partial checks are not native
or integrated acceptance evidence.

## Independent fractional geometry verification

Added `geometry_independent_test.odin`: an independent integer quarter-point
oracle checks clamping and tail following over small extents, viewports,
requested positions and fractional offsets, plus invalid fraction boundaries.
This checks a private helper, which currently has no composer caller.

Foreground logs with commands and final statuses are in
`.raven/stream-composer-test-geometry-independent/`:

- Python preflight and vector controls: 10 passed, exit 0 (`python.log`).
- Composer helpers: 8 passed in each of debug and speed, with memory tracking,
  exit 0 (`final-debug.log`, `final-speed.log`). The debug log has Xcode
  environment diagnostics. Earlier test compilation errors are retained in
  `helper-debug.log`, `helper-speed.log`, and `corrected-*.log`.
- `check.py`: exit 1 (`check.log`); model, replay and example are missing.
  The fresh evidence directory is identified in `evidence-path.txt` and no
  manifest was published. The checker remains a fail-closed preflight.
- `mise run test`: exit 1 (`final-mise-test.log`); four of 40 sprite-cache
  tests failed because `gputest.init` returned `Unavailable`.

The native composer, executable consumer, model, production replay and
integrated verifier remain incomplete. UI, lifecycle, mutation, native and
large-history acceptance have not been established by these tests.

## Latest independent handoff check

The native composer, example, Quint model and production replay are absent.
`check.py` is a fail-closed preflight, not the specified integrated verifier.
The available tests cover helpers and preflight controls; they cannot establish
UI, native rendering, replay, lifecycle, mutation or large-history acceptance.
No new acceptance test or integrated checker was implemented in this pass.

Complete foreground logs, commands and final exit statuses are in
`.raven/stream-composer-test-handoff-57/`:

- Python controls: 10 passed, exit 0 (`python.log`).
- Composer helpers: 6 passed in each of debug and speed, exit 0 with memory
  tracking (`helper-debug.log`, `helper-speed.log`).
- Rows: 10 passed (`rows.log`); decisions: 3 passed (`decisions.log`),
  both exit 0 with memory tracking.
- `check.py`: exit 1 (`check.log`), reporting missing model, replay and
  example. The fresh evidence path is recorded in `evidence-path.txt`;
  no success manifest was published.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`.

These partial results do not establish integrated or native acceptance.

## Independent verification of latest handoff

The native composer, example, Quint model and production replay remain absent.
The existing `check.py` is an unconditional fail-closed preflight, not the
specified integrated verifier. Consequently the requested UI, native rendering,
replay, mutation and large-history acceptance tests cannot be implemented or
executed against the missing interfaces. No new test or checker implementation
was completed in this pass; the existing tests exercise partial helpers only.

Foreground commands, complete output and final exit statuses are recorded in
`.raven/stream-composer-independent-56/`:

- Python preflight and vector controls: 10 passed, exit 0 (`python.log`).
- Composer helper tests: 6 passed in each of debug and speed, exit 0 with
  memory tracking (`helper-debug.log`, `helper-speed.log`).
- Rows: 10 passed (`rows.log`); decisions: 3 passed (`decisions.log`), both
  exit 0 with memory tracking.
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example; it published no manifest in the fresh evidence directory named in
  `evidence-path.txt`.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`.

The helper debug log contains Xcode environment diagnostics. These partial
results do not establish native or integrated acceptance. The first attempt to
capture the Python log was interrupted by a shell bookkeeping error and is not
used as evidence; the complete rerun is listed above.

## Independent verification of current handoff

The native composer, executable consumer, Quint model, production replay and
integrated stage runner remain absent. The existing tests exercise helpers,
not the requested UI, native rendering, replay, mutation or performance
contract. No new tests or checker implementation were completed in this run.
`check.py` remains an unconditional fail-closed preflight, not the specified
integrated verifier; no success manifest was published.

Foreground runs with complete commands, output and final exit statuses are in
`.raven/stream-composer-test-current-55/`:

- Python preflight and vector controls: 10 passed, exit 0 (`python.log`).
- Composer helper tests: 6 passed in each of debug and speed, exit 0 with
  memory tracking (`helper-debug.log`, `helper-speed.log`).
- Rows: 10 passed (`rows.log`); decisions: 3 passed (`decisions.log`), both
  exit 0 with memory tracking.
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. The fresh evidence directory `.raven/stream-composer-evidence.gCrXWplW`
  received no manifest.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`.

The helper debug log also contains Xcode environment diagnostics. An initial
run could not create a temporary directory in the configured build root; the
reported runs used an isolated directory under `/private/tmp/stream-composer-builds`.
These results are not native or integrated acceptance evidence.

## Independent verification of attempt 54

The native composer, executable consumer, Quint model and production replay
remain absent. The checker is still a fail-closed preflight, not the required
integrated stage runner. No new tests or checker implementation were added in
this attempt; the available helper tests do not establish the component's UI,
native rendering, lifecycle, mutation, replay or performance requirements.

Foreground commands, complete output and final exit statuses are in
`.raven/stream-composer-independent-attempt-54/`:

- Python preflight and vector controls: 10 passed, exit 0 (`python.log`).
- Composer helpers: 6 passed in each of debug and speed, exit 0
  (`helper-debug.log`, `helper-speed.log`).
- Rows: 10 passed (`rows.log`); decisions: 3 passed (`decisions.log`),
  both exit 0.
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. No manifest was published in the fresh evidence directory
  `.raven/stream-composer-evidence.ucpWxEVw`.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`.

The logs include environment diagnostics. These results do not constitute
native or integrated acceptance evidence.

## Independent verification of latest implementation handoff

The native composer, example, Quint model, production replay and integrated
stage runner remain absent. `check.py` is a fail-closed preflight, not the
specified verifier. The existing independent tests cover scaffolding and cannot
establish the required UI, native rendering, replay, mutations, lifecycle or
large-history behavior. No new test or checker implementation was completed
in this pass, and no integrated manifest was published.

Foreground commands, complete output and final exit statuses are in
`.raven/stream-composer-test-current-53/`:

- Python checker and vector controls: 10 passed, exit 0 (`python.log`).
- Composer helpers: 6 passed in each of debug and speed with memory tracking,
  exit 0 (`helper-debug.log`, `helper-speed.log`).
- Rows: 10 passed (`rows.log`); decisions: 3 passed (`decisions.log`), both
  debug with memory tracking, exit 0.
- `check.py`: exit 1 (`check.log`), reporting missing model, replay and example.
  The fresh evidence directory `.raven/stream-composer-evidence.UfjGgHWk`
  received no manifest.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`, stopping the suite.

The logs also contain environment diagnostics. These partial results do not
establish native or integrated acceptance.

## Latest independent handoff verification

The native composer, example, Quint model, production replay and integrated
verification runner remain absent. The existing independent tests exercise
helpers and preflight controls, not the requested component. No new test or
checker implementation was completed in this pass; the missing interfaces
prevent the required UI, replay, mutation, performance and native acceptance
tests. No success manifest was published.

Foreground commands, complete output and final exit statuses are in
`.raven/stream-composer-test-session-current/`:

- Python preflight and vector controls: 10 passed, exit 0 (`python.log`).
- Helper package: 6 passed in debug and 6 in speed, exit 0 with memory
  tracking (`helper-debug.log`, `helper-speed.log`).
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. The fresh evidence directory remained empty.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`, stopping the suite.

The logs also contain Xcode and mise environment diagnostics. These results
do not establish integrated or native acceptance.

## Independent verification of latest handoff

The native composer, example, Quint model and production replay are absent.
`check.py` remains an unconditional fail-closed preflight, not the specified
integrated verifier. No new tests or verifier implementation were completed in
this pass. UI, native rendering, lifecycle, mutation and large-history acceptance
remain unverified; no manifest was published.

Foreground runs with complete commands, output and final exit statuses are in
`.raven/stream-composer-test-20261216-independent/`:

- Python preflight and vector controls: 10 passed, exit 0 (`python.log`).
- Helper package: 6 passed in debug and 6 in speed, exit 0 with memory tracking
  (`helper-debug.log`, `helper-speed.log`). These cover helpers, not a composer.
- Row utilities: 10 passed (`rows-debug.log`); scalar decisions: 3 passed
  (`decisions-debug.log`), both exit 0.
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. Its fresh evidence directory remained empty.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`, stopping the suite.

These partial results do not establish native or integrated acceptance. The
missing production interfaces prevent the requested end-to-end tests, and a
complete verifier still needs the actual stages and their evidence.

## Foreground verification of latest handoff

The native composer, consumer, Quint model, production replay and integrated
verification runner remain absent. The existing checker is an unconditional
fail-closed preflight, not the required stage runner. No new tests or checker
implementation were added in this pass; production UI, replay, native,
mutation and large-history acceptance remain unverified. No manifest was
published.

Complete foreground logs, commands and final exit statuses are in
`.raven/stream-composer-test-fresh-20261216/`:

- Python preflight and vector controls: 10 passed, exit 0 (`python.log`).
- Helper tests: 6 passed in debug and speed with memory tracking, exit 0
  (`helper-debug.log`, seed 61912755147662; `helper-speed.log`, seed
  61924831354845). These exercise scaffolding only.
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example; no integrated manifest was published.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`, stopping the suite.

The logs also contain environment diagnostics. These are not integrated or
native acceptance evidence.

## Latest foreground verification

The native composer and consumer, Quint model, production replay, and integrated
verification runner remain missing. The checker is still an unconditional
fail-closed preflight, not the specified stage runner. No new test or checker
implementation was completed in this run, and no integrated manifest was
published. The existing tests do not establish the UI, rendering, resource,
mutation, replay, or large-history requirements.

Complete foreground logs, commands, and final exit statuses are in
`.raven/stream-composer-test-final/`:

- Python preflight and vector controls: 10 passed, exit 0 (`python.log`).
- Helper tests: 6 passed in debug and speed with memory tracking, exit 0
  (`helper-debug.log`, seed 61719401548317; `helper-speed.log`, seed
  61744068042640). These exercise scaffolding only.
- `mise run build:port-raven`: exit 0 (`build-raven.log`).
- `check.py`: exit 1 (`check.log`); model, replay and example are missing and
  the fresh evidence directory remained empty.
- `mise run test`: exit 1 (`mise-test.log`); four sprite-cache tests failed
  because `gputest.init` returned `Unavailable`, stopping the suite.

The logs also contain Xcode and mise environment diagnostics. These results
are not integrated or native acceptance evidence.

## Foreground handoff verification

The native composer, consumer, Quint model and production replay remain absent.
`check.py` remains an unconditional fail-closed preflight, not the required
integrated verifier. No independent end-to-end tests or checker implementation
were added in this pass; UI, replay, mutation, performance and native acceptance
remain unverified. No manifest was published.

Complete foreground logs including commands and exit statuses are in
`.raven/stream-composer-test-current-evidence/`:

- Python checker and vector controls: 10 passed, exit 0 (`python.log`).
- Helper package: 6 passed in both debug and speed with memory tracking, exit 0
  (`helper-debug.log`, seed 61516193388959; `helper-speed.log`, seed
  61531769080653). These exercise scaffolding, not a native composer.
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. The fresh evidence directory remained empty.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`. The suite stopped there.


## Independent handoff check

The native composer, example, Quint model, production replay and integrated
stage runner are still absent. `check.py` is an unconditional fail-closed
preflight, not the specified verifier. The missing component prevents the
required production UI, native rendering, replay, mutation and performance
acceptance tests from being executed. No integrated manifest was published.

Added a negative control for a dangling evidence-directory symlink: the
preflight must reject it without creating its target. The updated Python
controls passed 10 tests (exit 0; complete log and status in
`.raven/stream-composer-test-new-handoff/python-updated.log`). This tests only
the preflight, not a successful verifier.

Fresh foreground runs, with complete output and exit statuses in
`.raven/stream-composer-test-new-handoff/`:

- Composer helper debug tests: 6 passed with memory tracking, exit 0
  (`helper-debug.log`, seed 61324436826804). These do not exercise a composer.
- `check.py`: exit 1 (`check.log`), reporting missing model, replay and example;
  its fresh evidence directory remained empty.
- `mise run test`: exit 1 (`mise-test.log`), four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`. The suite stopped there.

The logs include Xcode environment diagnostics. These results are not native
or integrated acceptance evidence; the specified full checker remains to be
implemented and validated alongside the missing component.

## Independent verification of current handoff

The native composer and consumer, Quint model, production replay, and integrated
stage runner remain absent. The existing tests exercise isolated helpers; they
do not establish the reviewed component contract. No new test or checker code
was implemented in this run. `check.py` remains a fail-closed preflight rather
than the required integrated verifier, so production UI, native rendering,
resource lifecycle, mutation and large-history acceptance are outstanding.

Foreground commands, complete output and final exit statuses are in
`.raven/stream-composer-test-verified/`:

- Python preflight and vector controls: 9 tests passed, exit 0 (`python.log`).
- Composer helpers: 6 tests passed in each of debug and speed, exit 0
  (`helper-debug.log`, `helper-speed.log`). Rows: 10 tests passed (`rows.log`);
  decisions: 3 tests passed (`decisions.log`), both debug, exit 0.
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. The fresh evidence directory `.raven/stream-composer-evidence.hqwpHcvp`
  received no manifest.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`, stopping the suite.

These results are not integrated or native acceptance evidence. An initial
logging attempt stopped before recording an exit status due to a shell-reserved
variable; it was rerun with a corrected wrapper, producing the complete logs
above.

## Fresh independent verification

The implementation remains incomplete: the native composer and consumer, Quint
model, production replay and integrated verifier are missing or unfinished.
The existing independent tests exercise isolated helpers and cannot establish
UI, lifecycle, native rendering, mutation or large-history acceptance. No new
component test or integrated checker was implemented in this pass.

Foreground verification logs with commands and final exit statuses are under
`.raven/stream-composer-independent-fresh/`:

- Python preflight and vector controls: 9 tests passed, exit 0 (`python.log`).
- Composer helper: 6 tests passed in each of debug and speed, exit 0
  (`helper-debug.log`, `helper-speed.log`).
- Rows: 10 tests passed (`rows.log`); decisions: 3 tests passed
  (`decisions.log`), both debug, exit 0.
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. Its fresh evidence directory remained empty; no manifest was published.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`, stopping the suite.

These results do not constitute integrated or native acceptance. The checker
remains an unconditional fail-closed preflight rather than the required stage
runner, and the missing interfaces prevent production replay and UI testing.

## Independent event ownership verification

Added `event_independent_test.odin` to exercise allocation failure, source
preservation, retry and independent ownership of NUL and UTF-8 bytes. This
tests the event helper only; there is no composer callback caller yet.

Foreground runs and complete logs with final exit statuses are in
`.raven/stream-composer-test-event-independent/`:

- Helper package: 6 tests passed in each of debug and speed, exit 0, with
  memory tracking (`debug.log`, `speed.log`).
- Python preflight and vector controls: 9 passed, exit 0 (`python.log`).
- `check.py`: exit 1 (`check.log`), reporting missing Quint model, replay and
  example. The fresh evidence directory remained empty; no manifest was made.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`, stopping the suite.

The logs contain mise cache and Xcode environment diagnostics. The native
composer, consumer, model, replay and integrated stage runner are incomplete.
The requested UI, mutation, native, performance and integrated acceptance
checks remain outstanding; the current checker is a fail-closed preflight.

## Settlement handoff verification

The settlement decision is exercised through the existing private submission
helper tests, not a native composer. No new test or verifier implementation was
completed in this pass. The native owner, consumer, Quint model and production
replay are absent; `check.py` remains an unconditional fail-closed preflight,
not the required integrated stage runner. UI, native rendering, lifecycle,
mutation and large-history acceptance remain unverified.

Foreground commands and complete output with final exit statuses are in
`.raven/stream-composer-test-settlement/`:

- Python preflight and vector controls: 9 passed, exit 0 (`python.log`).
- Helper tests: 4 passed in each of debug and speed, exit 0, with memory
  tracking (`helper-debug.log`, `helper-speed.log`).
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. The fresh evidence directory remained empty; no manifest was made.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`, stopping the suite.

Xcode and mise environment diagnostics appear in the logs. These partial
checks do not establish integrated or native acceptance.

## Verification of latest handoff

The native composer, consumer, Quint model and production replay remain absent.
`check.py` is still a fail-closed preflight, not the required integrated stage
runner. No test or checker implementation was added in this pass. The missing
production interfaces prevent the requested UI, replay, mutation, performance
and native acceptance tests from establishing the reviewed contract.

Fresh foreground runs with complete output and exit statuses are in
`.raven/stream-composer-test-handoff-42/`:

- Python checker and vector controls: 9 passed, exit 0 (`python.log`).
- Debug helper, rows and decision tests: exit 0 with memory tracking
  (`helper-debug.log`, `rows-debug.log`, `decisions-debug.log`). These exercise
  isolated utilities, not a composer.
- `check.py` with a fresh empty evidence directory: exit 1 (`check.log`),
  reporting the missing model, replay and example. No manifest was published.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`. The suite stopped there.

These results do not establish integrated or native acceptance.

## Independent verification of retry 40

The native composer, consumer, Quint model and production replay are absent;
`check.py` remains a fail-closed preflight rather than the required integrated
verifier. The existing independent tests exercise helpers and preflight failure,
not the requested component. No new test or checker implementation was made.

Foreground runs with complete output and final statuses are under
`.raven/stream-composer-test-handoff-41/`:

- Python checker and vector controls: 9 passed, exit 0 (`python.log`).
- `check.py` with a fresh empty evidence directory: exit 1 (`check.log`),
  reporting the missing model, replay and example. No manifest was published.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`, stopping the suite.

The logs include environment diagnostics. Native UI, rendering, lifecycle,
production replay, mutation, performance and integrated acceptance remain
unverified. The missing implementation prevents testing those interfaces.

## Independent verification of latest implementation handoff

The reviewed native composer and consumer, Quint model, production replay,
and integrated stage runner are still absent. The current `check.py` is a
fail-closed preflight, not the required verifier; it cannot publish a success
manifest. Existing tests cover isolated helpers and do not establish UI,
rendering, lifecycle, mutation, replay, or large-history behavior. No test or
checker implementation was changed in this pass.

Foreground commands and complete output with final exit statuses are in
`.raven/stream-composer-independent-current/`:

- Python checker and vector controls: 9 passed, exit 0 (`python.log`).
- Debug Odin tests with memory tracking: helper 4, rows 10, decisions 3 passed,
  each exit 0 (`helper-debug.log`, `rows-debug.log`, `decisions-debug.log`).
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. Its fresh evidence directory remained empty; no manifest appeared.
- `mise run test`: exit 1 (`mise-test.log`), with four sprite-cache tests
  failing because `gputest.init` returned `Unavailable`. The suite stopped
  at that stage. Logs also include Xcode environment diagnostics.

The required end-to-end and native tests and integrated verification remain
unfinished; these partial results do not establish acceptance.

## Independent verification of latest handoff

The native composer and consumer, Quint model, production replay and integrated
verification runner remain absent. The checker is a fail-closed preflight and
does not implement the specified stages. The available helper tests do not
establish the component contract. No manifest was published and no test or
checker implementation was changed in this pass.

Foreground results, with complete output and final exit statuses, are under
`.raven/stream-composer-test-current/`:

- Python checker and vector controls: 9 passed, exit 0 (`python.log`).
- Debug Odin tests with memory tracking: helper 4, rows 10, decisions 3 passed,
  each exit 0 (`stream_composer.log`, `rows.log`, `decisions.log`).
- `check.py` with a newly created empty evidence directory: exit 1
  (`check-fresh.log`), reporting the missing model, replay and example.
- `mise run test`: exit 1 (`mise-test.log`), with four of 40 sprite-cache
  tests failing because `gputest.init` returned `Unavailable`.

The requested independent native UI, rendering, lifecycle, replay, mutation,
large-history and integrated acceptance checks remain unimplemented. These
results do not establish production behavior or acceptance.

## Independent verification of implementation retry 37

The native composer and consumer, Quint model, production replay and integrated
verification runner are still absent. The checker is an unconditional fail-closed
preflight, not the specified integrated verifier. The existing independent tests
exercise isolated helpers and cannot establish the component contract. No test or
checker code was changed in this pass; the requested production and native tests
and the full checker remain unfinished.

Foreground commands, complete output, seeds and final exit statuses are in
`.raven/stream-composer-test-38/`:

- Python checker and vector controls: 9 passed, exit 0 (`python.log`).
- Helper package: 4 passed in each of debug and speed, exit 0
  (`helper-debug.log`, `helper-speed.log`). Rows: 10 passed (`rows.log`);
  decisions: 3 passed (`decisions.log`), both exit 0 with memory tracking.
- Abstract Lean proofs with warnings as errors: exit 0 (`lean.log`); these do
  not establish production refinement.
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. Its fresh evidence directory remained empty; no manifest was made.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`, stopping the suite.

These results do not establish integrated, native UI, rendering, lifecycle,
mutation or large-history acceptance.

## Independent verification of implementation retry 36

The native composer and consumer, Quint model, production replay, and integrated
verification runner are absent. The existing independent tests cover isolated
helpers, not the requested component. `check.py` remains a fail-closed preflight;
no manifest was published. The missing production interfaces and verification
stages prevent the requested UI, native, replay, mutation and performance
acceptance tests. No test or checker code was changed in this pass.

Foreground runs, including commands, complete output and final exit status, are
in `.raven/stream-composer-test-37/`:

- Python checker and vector controls: 9 passed, exit 0 (`python.log`).
- Helper package: 4 passed in each of debug and speed, exit 0
  (`helper-debug.log`, `helper-speed.log`). Rows: 10 passed (`rows.log`);
  decisions: 3 passed (`decisions.log`), both debug and exit 0.
- Abstract Lean proofs with warnings as errors: exit 0 (`lean.log`); this does
  not establish production refinement.
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. The fresh evidence directory remained empty.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`, stopping the suite.

These results do not establish integrated or native acceptance. The test and
checker implementation requested by the workflow remains incomplete.

## Independent verification of implementation retry 35

The native composer and public consumer, Quint model, production replay, and
integrated stage runner remain absent. The existing independent tests exercise
isolated helpers only. `check.py` remains a fail-closed preflight, not the
specified integrated verifier. No manifest was published, and no UI, native
rendering, lifecycle, mutation, or large-history acceptance is established.
The missing production interfaces and stages prevent implementation of their
requested end-to-end tests in this handoff. No test or checker code was changed.

Foreground runs with complete output, command and final exit status are in
`.raven/stream-composer-test-36/`:

- Python checker and vector controls: 9 tests passed, exit 0 (`python.log`).
- Helper package: 4 tests passed in each of debug and speed, exit 0
  (`helper-debug.log`, `helper-speed.log`). Rows: 10 passed (`rows.log`),
  decisions: 3 passed (`decisions.log`), both debug and exit 0.
- Abstract Lean proofs with warnings as errors: exit 0 (`lean.log`). These
  do not establish production refinement.
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. The fresh evidence directory remained empty.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` returned `Unavailable`, stopping the suite.

The required integrated verifier and independent production, native and
regression evidence remain outstanding.

## Independent verification of latest handoff

The native composer, executable consumer, Quint model and production replay
remain absent. `check.py` is an unconditional fail-closed preflight, not the
specified integrated verifier. Its fresh evidence directory remained empty; no
manifest was published. These results do not establish UI, native rendering,
resource lifecycle, mutation, performance or integrated acceptance. No tests or
checker code were changed in this pass.

Foreground runs recorded commands, complete output, seeds and final exit status
under `.raven/stream-composer-test-35/`:

- Python checker and vector controls: 9 passed, exit 0 (`python.log`).
- Helper package: 4 passed in debug and speed, exit 0 (`helper-debug.log`,
  `helper-speed.log`). Rows: 10 passed (`rows.log`); decisions: 3 passed
  (`decisions.log`), both debug and exit 0. Odin memory tracking was enabled.
- Abstract Lean proofs with warnings as errors: exit 0 (`lean.log`); they do
  not prove production refinement.
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. The fresh evidence directory remained empty.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` was unavailable, stopping the suite. The logs
  also contain Xcode environment diagnostics.

The production interfaces and verifier stages must be implemented before the
required independent end-to-end and native tests can be executed.

## Independent verification of policy handoff

The native composer, executable consumer, Quint model and production replay
remain absent. The assistant gates are private helpers with no composer caller.
`check.py` remains an unconditional fail-closed preflight, not the specified
integrated stage runner. No integrated or native acceptance is claimed.

Fresh foreground runs, including commands, seeds where applicable, complete
output and final exit statuses, are in `.raven/stream-composer-test-34/`:

- Python checker and vector controls: 9 passed, exit 0 (`python.log`).
- Helper package: 4 passed in each of debug and speed, exit 0
  (`helper-debug.log`, `helper-speed.log`). Rows: 10 passed (`rows.log`),
  decisions: 3 passed (`decisions.log`), both debug and exit 0. Odin reports
  memory tracking enabled.
- Abstract Lean proofs with warnings as errors: exit 0 (`lean.log`). These
  proofs do not establish production refinement.
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. The fresh evidence directory remained empty; no manifest appeared.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` was unavailable. The suite stopped there.

These isolated checks do not verify the missing UI, rendering, lifecycle,
production replay, mutation controls, performance or integrated stages. No
test or checker code changed in this pass.

## Independent verification of assistant-target handoff

The latest assistant-target checks remain private helpers without a production
composer caller. The native component and consumer, Quint model, production
replay, and integrated stage runner are absent. The existing `check.py` is an
unconditional fail-closed preflight; it does not implement the specified
integrated verifier. No test or checker code was changed in this pass, and no
integrated or native acceptance is claimed.

Foreground commands, complete output, random seeds and final exit statuses are
in `.raven/stream-composer-test-33/`:

- Python controls: 9 passed, exit 0 (`python.log`).
- Helper package including assistant-target gates: 4 passed in each of debug
  and speed, exit 0 (`helper-debug.log`, `helper-speed.log`).
- Rows: 10 passed (`rows.log`); decisions: 3 passed (`decisions.log`), both
  debug and exit 0. Odin runs recorded seeds and enabled memory tracking.
- Abstract Lean proofs with warnings as errors: exit 0 (`lean.log`); they do
  not establish production refinement.
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. The fresh evidence directory remained empty; no manifest was made.
- `mise run test`: exit 1 (`mise-test.log`); four sprite-cache tests failed
  because `gputest.init` was unavailable, stopping the suite. Logs also contain
  Xcode environment diagnostics.

UI, rendering, lifecycle, production replay, mutation, performance and
integrated verification remain untested against the missing implementation.

## Independent verification of the latest handoff

The native composer, executable consumer, Quint model, production replay and
integrated stage runner remain absent. The available tests exercise helpers,
not the reviewed component. `check.py` remains a fail-closed preflight, not
the requested integrated verifier; it cannot publish a passing manifest.
Consequently native UI, rendering, resource lifecycle, replay, mutations and
large-history acceptance are unverified. No test or checker implementation
was added in this pass.

Foreground commands, complete output, random seeds and final exit statuses are
in `.raven/stream-composer-test-32/`:

- Python negative controls: 9 passed, exit 0 (`python.log`).
- Submission helper: 3 passed in each of debug and speed, exit 0
  (`helper-debug.log`, `helper-speed.log`).
- Rows: 10 passed (`rows.log`); scalar decisions: 3 passed (`decisions.log`),
  both exit 0 in debug. The Odin logs record memory tracking and seeds.
- Abstract Lean proofs, warnings treated as errors: exit 0 (`lean.log`); these
  do not establish production refinement.
- `check.py`: exit 1 (`check.log`), reporting missing model, replay and example.
  Its fresh evidence directory remained empty; no manifest was published.
- `mise run test`: exit 1 (`mise-test.log`): four of 40 sprite-cache tests
  failed with `gputest.init: Unavailable`, stopping the suite. The logs also
  contain environment diagnostics. This is not passing native evidence.

## Independent verification, retry 30

The native composer, executable consumer, Quint model, production replay and
integrated stage runner are still absent. The existing `check.py` is a
fail-closed preflight, not the specified verifier. The available independent
tests exercise isolated helpers and cannot establish UI, rendering, lifecycle,
replay, mutation or large-history behavior. No test or checker changes were
made in this run; the missing production interfaces and stages prevent the
requested end-to-end checks from being implemented against this handoff.

Foreground runs and final exit statuses are recorded in
`.raven/stream-composer-test-30/`:

- Python controls: 9 passed, exit 0 (`python.log`).
- Submission helper: 3 passed in each of debug and speed, exit 0
  (`helper-debug.log`, `helper-speed.log`).
- Rows: 10 passed, exit 0 (`rows.log`); decisions: 3 passed, exit 0
  (`decisions.log`). Odin tests used memory tracking and logs record seeds.
- Abstract Lean proofs with warnings treated as errors: exit 0 (`lean.log`).
- `check.py`: exit 1 (`check.log`), reporting missing model, replay and example.
  Its fresh evidence directory remained empty; no manifest was published.
- `mise run test`: exit 1 (`mise-test.log`): four of 40 sprite-cache tests
  reported `gputest.init: Unavailable`; the suite stopped at that stage.

These results are not integrated or native acceptance evidence. The helper
debug log also records a mise cache permission warning.

## Independent handoff verification, retry 29

The native composer, executable consumer, Quint model, production replay and
integrated stage runner remain absent. `check.py` remains a fail-closed
preflight, not the requested integrated verifier. No manifest was published.
The existing independent tests cannot exercise the missing production API,
native UI, rendering, resource lifecycle, replay or large-history behavior.

Foreground commands, full output, seeds and final exit statuses are recorded
under `.raven/stream-composer-test-29/`:

- Python controls: 9 passed, exit 0 (`python.log`).
- Submission helper: 3 passed in each of debug and speed, exit 0
  (`helper-debug.log`, `helper-speed.log`).
- Rows: 10 passed (`rows.log`); decisions: 3 passed (`decisions.log`), both
  debug and exit 0. Odin runs used memory tracking.
- Abstract Lean proofs with warnings treated as errors: exit 0 (`lean.log`).
- `check.py`: exit 1 (`check.log`), reporting the absent model, replay and
  example. Its fresh evidence directory remains empty.
- `mise run test`: exit 1 (`mise-test.log`): four of 40 sprite-cache tests
  reported `gputest.init: Unavailable`. The suite stopped there.

The first wrapper attempt in `.raven/stream-composer-test-28/python.log` is
incomplete: zsh rejected its reserved `status` variable before it recorded an
exit status. It is not used as passing evidence. No test or checker changes
were made in this pass; completing the missing implementation and verification
stages remains necessary.

## Independent handoff verification, retry 27

The native composer, example, Quint model and production replay remain absent.
The existing `check.py` is a fail-closed preflight, not the required integrated
stage runner. The available tests cannot establish the UI, rendering, resource,
replay, mutation or large-history requirements. No manifest was published.

Fresh foreground runs on 2026-12-16 recorded their commands, complete output,
and final statuses under `.raven/stream-composer-test-27/`:

- Python controls: 9 passed, exit 0 (`python.log`).
- Submission helper: 3 passed in each of debug and speed, exit 0, with memory
  tracking (`helper-debug.log`, `helper-speed.log`).
- Rows: 10 passed, exit 0 (`rows.log`); decisions: 3 passed, exit 0
  (`decisions.log`). Both used debug builds and memory tracking.
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example; the fresh evidence directory received no manifest.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` was unavailable. The suite stopped there.

These are partial checks against isolated utilities, not integrated acceptance.
Implementing the missing component and stage runner remains necessary before
the specified independent production and native checks can be completed.

## Independent verification of current handoff

The requested composer and integrated verifier remain incomplete. The native
owner and example, Quint model, and production replay adapter are absent.
`check.py` is an unconditional fail-closed preflight, not the specified stage
runner. It cannot publish an integrated manifest. The existing independent
checks exercise isolated helpers, not production composer behavior.

Fresh foreground runs on 2026-12-16 recorded complete commands, output and
final exit statuses in `.raven/stream-composer-test-26/`:

- Python controls: 9 passed, exit 0 (`python.log`).
- Submission helper: 2 passed in each of debug and speed, exit 0
  (`commit-debug.log`, `commit-speed.log`).
- Rows: 10 passed in each of debug and speed, exit 0
  (`rows-debug.log`, `rows-speed.log`).
- Scalar decisions: 3 passed in each of debug and speed, exit 0
  (`decisions-debug.log`, `decisions-speed.log`). Odin logs include seeds
  and memory tracking.
- Abstract Lean proof with warnings as errors: exit 0 (`lean.log`).
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. No manifest was published.
- `mise run test`: exit 1 (`mise-test.log`): four of 40 sprite-cache tests
  failed because `gputest.init` was unavailable. Environment diagnostics
  also appeared in the logs.

Production UI, replay, native rendering, mutation, large-history and integrated
verification cannot be established by these isolated checks. No tests or
checker implementation were changed in this verification pass.

## Independent verification of latest handoff

The native composer, consumer, Quint model, production replay and integrated
stage runner remain absent. The existing `check.py` is an unconditional
fail-closed preflight, so these results do not establish the requested
production behavior or integrated verification. No manifest was published.

Fresh foreground runs on 2026-12-16, with complete output and final command
statuses under `.raven/stream-composer-test-current-run/`:

- Python checker and vector controls: 9 passed, exit 0 (`python.log`).
- Standalone rows: 10 passed in debug and speed, both exit 0
  (`rows-debug.log`, seed 56488708853579; `rows-speed.log`, seed 56496717735152).
- Scalar decisions: 3 passed in debug and speed, both exit 0
  (`decisions-debug.log`, seed 56498350986833; `decisions-speed.log`, seed 56506282057082).
- Abstract Lean proofs with warnings as errors: exit 0 (`lean.log`).
- `check.py`: exit 1 (`check.log`), reporting the absent model, replay and
  example; its fresh evidence directory remained empty.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` was unavailable.

These checks do not exercise a production composer, native window, rendering,
production replay, mutation controls, large-history behavior or the required
integrated stage runner. Xcode environment diagnostics also appeared. The
commands used a private temporary run directory under `/private/tmp`.

## Fresh independent handoff verification

The native composer, Quint model, production replay, example, and integrated
stage runner are still absent. The available checks exercise only the standalone
row cursor, scalar decisions, preflight controls, and abstract Lean definitions;
they do not verify the requested component. No new end-to-end test can run
against the missing public implementation. The checker remains an unconditional
fail-closed preflight and no integrated manifest was published.

Fresh foreground logs, each including the command and final exit status, are in
`.raven/stream-composer-test-fresh/`:

- Python controls: 9 passed, exit 0 (`python.log`).
- Rows: 10 passed in debug and speed, exit 0 (`rows-debug.log`, seed
  56297742612312; `rows-speed.log`, seed 56310291770588).
- Decisions: 3 passed in debug and speed, exit 0 (`decisions-debug.log`, seed
  56311611928708; `decisions-speed.log`, seed 56318793108320).
- Abstract Lean proofs with warnings as errors: exit 0 (`lean.log`).
- `check.py`: exit 1 (`check.log`), reporting the absent model, replay and
  example; the fresh evidence directory remained empty.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed at `gputest.init: Unavailable`.

The test environment used a private run directory under
`/private/tmp/stream-composer-builds`. These results are not native or
integrated acceptance evidence. Production, native window and rendering,
model replay, mutation, performance and editor regression verification remain
outstanding.

## Latest independent handoff check

Added an independent standalone row-cursor test for atomic rejection of a
truncated UTF-8 scalar after a newline and a successful retry without duplicate
emission. This does not exercise a production composer.

Complete foreground logs and final exit statuses are in
`.raven/stream-composer-test-handoff-latest/`:

- Row tests after the addition: 10 passed in each build, exit 0
  (`rows-debug-final.log`, seed 56114969127919; `rows-speed-final.log`, seed
  56132091916386).
- Python controls: 9 passed, exit 0 (`python.log`). Decision tests: 3 passed
  in each build, exit 0 (`decisions-debug.log`, `decisions-speed.log`).
  Abstract Lean proofs passed with warnings as errors, exit 0 (`lean.log`).
- `check.py`: exit 1 (`check.log`); the model, replay and example are missing.
  The fresh evidence directory remained empty and no manifest was published.
- `mise run test` after the test addition: exit 1 (`mise-test-final.log`);
  four of 40 sprite-cache tests failed at `gputest.init: Unavailable`.

The checker remains an unconditional fail-closed preflight, not the required
integrated verifier. The native composer, model, production replay, example,
and required production, native, mutation, performance and integrated evidence
are absent. These isolated tests and abstract proofs do not establish composer
behavior. The configured build root was unavailable in the sandbox; the runs
used an isolated directory under `/private/tmp/stream-composer-builds`.

## Independent verification of cursor validation

The existing independent cursor tests and the latest invalid-offset regression
were run after the implementation handoff. The cursor remains standalone and
has no production composer caller. Complete foreground logs, including final
command statuses, are in `.raven/stream-composer-independent-cursor-final/`:

- Python checker and vector controls: 9 passed, exit 0 (`python.log`).
- Row tests: 9 passed with memory tracking in each build, exit 0
  (`rows-debug.log`, seed 55815425222250; `rows-speed.log`, seed 55829716061310).
- Decision tests: 3 passed with memory tracking in each build, exit 0
  (`decisions-debug.log`, seed 55831312693564; `decisions-speed.log`, seed
  55844821297521).
- Abstract Lean proofs with warnings as errors: exit 0 (`lean.log`).
- `check.py`: exit 1 (`check.log`), reporting the missing Quint model, replay,
  and example. The fresh evidence directory remained empty; no manifest was
  published.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` was unavailable.

The checker is still a fail-closed preflight, not the required integrated
stage runner. The native composer, model, production replay and example remain
missing, as do the production, native, mutation, performance and integrated
evidence. The isolated tests and abstract proofs do not establish composer
behavior. The logs also contain environment diagnostics.

## Offset-limit independent verification

Added an independent incremental-row test that reaches the maximum byte offset
with a completed newline, then verifies a further feed is rejected without
changing the cursor or emitting another row. It covers only the standalone row
cursor; no production composer consumes it.

Foreground logs with final exit statuses are in
`.raven/stream-composer-test-offset-limit/`:

- Python controls: 9 passed, exit 0 (`python.log`).
- Row tests: 8 passed with memory tracking in each build, exit 0
  (`rows-debug.log`, seed 55606631152242; `rows-speed.log`, seed 55614150317072).
- Scalar decisions: 3 passed with memory tracking, debug, exit 0
  (`decisions-debug.log`, seed 55615394417888).
- Abstract Lean proofs with warnings as errors: exit 0 (`lean.log`).
- `check.py`: exit 1 (`check.log`): the Quint model, replay, and example are
  missing; the fresh evidence directory has no manifest.
- `mise run test`: exit 1 (`mise-test.log`): four of 40 sprite-cache tests
  failed because `gputest.init` was unavailable.

The checker remains a fail-closed preflight, not the required integrated
verifier. The production composer, model, replay, example, native window and
rendering evidence, mutation controls, and integrated verification remain
missing. Logs include mise cache warnings and Xcode environment diagnostics.
The abstract proof and isolated tests do not establish production behavior.

## Invalid-suffix atomicity check

An independent row-cursor test now checks that an invalid UTF-8 suffix
prevents emission of an earlier newline, and that a nil callback is rejected
and an empty chunk has no effect. This exercises the standalone cursor only.

Complete foreground logs and final statuses are in
`.raven/stream-composer-test-atomic-current/`:

- Python controls: 9 passed, exit 0 (`python.log`).
- Row tests: 7 passed with memory tracking in both debug and speed, exit 0
  (`rows-debug.log`, seed 55462622126872; `rows-speed.log`, seed 55473710169667).
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay, and
  example; the fresh evidence directory remained empty.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` was unavailable.

The runs also emitted Xcode diagnostics and a mise cache warning. The checker
remains a fail-closed preflight, not the specified integrated verifier. The
native composer, model, production replay and example remain absent, so the
required integrated and native checks cannot establish production behavior.
No manifest was published.

## Incremental cursor independent verification

Added an independent case for a 256-byte row followed by LF in a later
chunk. It asserts that the full row remains pending until LF arrives, then
is emitted with its separator flag and an empty tail. This tests the standalone
cursor, not an integrated history index or composer.

Foreground logs with final statuses are under
`.raven/stream-composer-test-incremental-independent/`:

- Row tests after the added case: 6 passed with memory tracking in both debug
  and speed, exit 0 (`rows-debug.log`, seed 55300142079785; `rows-speed.log`,
  seed 55305639493916).
- Before that test-only addition, Python controls: 9 passed, exit 0
  (`python.log`); abstract Lean proof: exit 0 (`lean.log`).
- `check.py`: exit 1 (`check.log`), reporting the missing Quint model, replay
  and example; the fresh evidence directory stayed empty.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed at `gputest.init: Unavailable` and the suite stopped.

The checker remains an unconditional fail-closed preflight, not the specified
integrated verifier. The native composer, model, replay, example and required
production, UI, mutation, performance and native evidence remain absent. The
runs included mise cache warnings and Xcode diagnostics; no manifest was
published.

## Independent row iterator verification

The standalone iterator now has an independent test for a multibyte scalar
straddling the 256-byte boundary, consecutive LF separators, the final empty
row, and repeated calls after exhaustion. It does not exercise production history
or incremental indexing because neither has a caller yet.

Fresh foreground runs have complete output and final exit status under
`.raven/stream-composer-independent-rows/`:

- Row tests: 3 passed with memory tracking in each build, exit 0
  (`rows-debug.log`, seed 55085463270627; `rows-speed.log`, seed 55091665432815).
- Python preflight and vector controls: 9 passed, exit 0 (`python.log`).
- `check.py`: exit 1 (`check.log`), reporting the absent Quint model, replay,
  and example; the fresh evidence directory remained empty.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` was unavailable.

The runs emitted mise cache warnings and Xcode diagnostics. The integrated
checker remains an unconditional failure, not the specified stage runner. The
native composer, model, replay, example, and required native and mutation
evidence remain missing; no manifest was published. These checks do not verify
the requested composer or its production behavior.

## Identity induction handoff

Independent foreground verification of the latest handoff remains incomplete.
The native composer, Quint model, production replay and example do not exist;
`check.py` is still an unconditional fail-closed preflight, not the requested
integrated verifier. The new inductive Lean theorem concerns an abstract model,
not production behavior. No integrated manifest was published.

Complete logs, including final exit statuses, are in
`.raven/stream-composer-independent-identity/`:

- Python preflight and vector adapter controls: 9 passed, exit 0 (`python.log`).
- Scalar decisions: 3 passed with memory tracking in each build, exit 0
  (`debug.log`, seed 54891072922453; `speed.log`, seed 54899645559414).
- Lean with warnings as errors: exit 0 (`lean.log`).
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. Its fresh evidence directory remained empty.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed with `gputest.init: Unavailable`, stopping the suite.

The runs emitted mise cache permission warnings and Xcode diagnostics. They do
not provide the required native, UI, production replay, mutation, performance,
or integrated evidence. Implementing and testing those stages requires the
missing component and a working native GPU environment.

## Independent verification, latest handoff

The composer remains incomplete: there is no native composer, Quint model,
production replay adapter, or example consumer. `check.py` remains a
fail-closed preflight rather than the requested integrated stage runner. The
available checks do not verify production submission, rendering, resource
lifetimes, replay, mutation controls, or large-history behavior.

Foreground runs on 2026-12-16 have complete logs with final exit statuses under
`.raven/stream-composer-test-20261216-rerun/`:

- Python independent controls: 9 passed, exit 0 (`python.log`).
- Scalar decisions: 3 passed with memory tracking in each build, exit 0
  (`debug.log`, seed 54719611905900; `speed.log`, seed 54724617000085).
- Abstract Lean proofs with warnings treated as errors: exit 0 (`lean.log`).
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. The fresh evidence directory remained empty; no manifest was published.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed with `gputest.init: Unavailable`, stopping the suite.

Some logs contain Xcode diagnostics or a mise cache permission warning. These
results are not clean native evidence. The integrated verifier and independent
end-to-end tests still need to be implemented against the missing component;
the abstract proofs and standalone scalar checks do not establish its behavior.

## Handoff verification

The implementation remains incomplete. The independent controls cover scalar
decisions and preflight rejection only; they do not test a production composer.
The Quint model, production replay, native component, example and integrated
stage runner are missing. No integrated manifest was produced.

Foreground runs on 2026-12-16, with complete output and final exit status in
`.raven/stream-composer-test-handoff2/`:

- Python controls: 9 passed, exit 0 (`python.log`).
- Scalar decisions: 3 passed with memory tracking in each build, exit 0
  (`debug.log`, seed 54566257183172; `speed.log`, seed 54571328062614).
- Abstract Lean proof: exit 0 with warnings treated as errors (`lean.log`).
- `check.py`: exit 1 (`check.log`); the model, replay and example are missing.
  The fresh evidence directory remained empty.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed at `gputest.init: Unavailable`, stopping the suite.

The runs emitted mise cache permission warnings and Xcode diagnostics. These
results do not establish the requested production, UI, native, mutation,
performance, or integrated verification. Those tests require the missing
implementation and a working native GPU environment.

## Observer proof retry verification

The latest independent run remains **incomplete**: the checker is an
unconditional fail-closed preflight, and the native composer, Quint model,
production replay and example are absent. No integrated manifest was created.
The observer theorem describes an abstract state, not a production callback.

Complete foreground logs, including final exit statuses, are in
`.raven/stream-composer-test-observer/`:

- Python controls: 9 passed, exit 0 (`python.log`). A new control checks that
  the Raven root and a regular file are rejected as evidence paths without
  altering the file.
- Decision tests: 3 passed with memory tracking in both debug and speed,
  exit 0 (`debug.log`, seed 54420687397138; `speed.log`, seed 54424376121049).
- Lean with warnings as errors: exit 0 (`lean.log`).
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example; it published no manifest.
- `mise run test`: exit 1 (`mise-test.log`), with four of 40 sprite-cache
  tests failing at `gputest.init: Unavailable`.

The checker run also reported a mise cache permission warning. These results
do not supply the required production, native, model, mutation or integrated
verification; the missing implementation prevents those tests from executing.

## Current independent run

On 2026-12-16 the existing independent controls were rerun in the foreground.
Complete logs and final command statuses are in
`.raven/stream-composer-test-current-run/`:

- Python preflight and vector controls: 8 passed, exit 0 (`python.log`).
- Scalar decision tests: 3 passed with memory tracking in each build, exit 0
  (`debug.log`, seed 54249697541325; `speed.log`, seed 54253866508012).
- Lean abstract proofs with warnings as errors: exit 0 (`lean.log`).
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed at `gputest.init: Unavailable`.
- `check.py`: exit 1 (`check.log`), reporting the absent Quint model, replay,
  and example. The fresh evidence directory remained empty and no manifest
  was published.

The runs included Xcode diagnostics and a mise cache permission warning. The
checker remains an unconditional fail-closed preflight, not the required
integrated verifier. The native composer, production replay, and example are
absent; consequently these runs do not establish the required production,
UI, mutation, model, native, performance, or integrated evidence. The Lean
proofs and scalar tests do not establish production composer behavior.

## Checked-submission proof rerun

On 2026-12-16 the latest checked-submission proof and existing independent
controls were run in the foreground. Complete output and final command status
are in `.raven/stream-composer-test-latest-checked/`:

- Lean `Verified.lean` with warnings as errors: exit 0 (`lean.log`). This is
  an abstract proof, not evidence of production composer behavior.
- Python preflight and vector adapter controls: 7 passed, exit 0 (`python.log`).
- Decision tests: 3 passed in each build, exit 0 (`debug.log`, seed
  54075678640134; `speed.log`, seed 54080296150578).
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` was unavailable, stopping the suite.
- `check.py`: exit 1 (`check.log`). It reported the missing model, replay and
  example, left the fresh evidence directory empty and published no manifest.

Xcode environment diagnostics appeared in the Python run. These results do
not supply the missing independent production, UI, model, mutation, native,
performance or integrated checks. The checker is still an unconditional
fail-closed preflight, not the required integrated stage runner.

## Latest independent verification

On 2026-12-16, foreground verification produced complete logs with final exit
statuses in `.raven/stream-composer-test-final/`:

- Python preflight and vector adapter controls: 7 passed, exit 0 (`python.log`).
- Scalar decisions: 3 passed in each build, exit 0 (`debug.log`, seed
  53934657749403; `speed.log`, seed 53941529787240). Memory tracking was enabled.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` was unavailable, stopping the suite.
- `check.py`: exit 1 (`check.log`), reporting the missing Quint model, replay
  and example. Its fresh evidence directory remained empty and no manifest was
  published. Python and debug logs contain Xcode environment diagnostics.

These tests cover the existing scalar decisions and rejection controls only.
The native composer, production replay, example and integrated stage runner are
absent, so the required UI, Rust-behavior, mutation, performance and native
evidence cannot be tested against an implementation. The checker is an
unconditional fail-closed preflight, not a successful integrated verifier.

## Vector adapter validation rerun

On 2026-12-16 independent negative controls found that the vector generator
accepted enum values outside the three defined variants. The generator now
rejects invalid gate, action, and release results. The added tests also check
invalid Boolean values, split overflow, incomplete vectors, unknown rows, and
wrong indexes. These checks do not establish oracle coverage or production use.

Foreground results, with complete logs and command exit statuses under
`.raven/stream-composer-test-vector-validation/`:

- Python preflight and vector controls: 7 passed, exit 0 (`python.log`).
- Scalar decision tests: 3 passed in each of debug and speed, exit 0
  (`debug.log`, seed 53756368347834; `speed.log`, seed 53765692008500).
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed because `gputest.init` was unavailable.
- `check.py`: exit 1 (`check.log`); the model, replay and example are missing.
  The fresh evidence directory remained empty; no manifest was published.

The runs emitted mise cache permission warnings and some emitted Xcode
diagnostics. The checker remains an unconditional fail-closed preflight, not
the requested integrated verifier. The native composer and the other missing
components prevent the independent UI, production replay, mutation, native,
and performance tests from being implemented and executed against them.

## Oracle-present rerun

On 2026-12-16 the preflight negative control was updated to require diagnostics
for the missing Quint model, replay, and example, and to check that the now
present `Oracle.lean` is not reported missing. Four controls passed (exit 0,
`.raven/stream-composer-test-oracle-rerun/preflight.log`). This control is
specific to the current incomplete implementation, not a successful verifier.

The decision package passed three tests in debug and speed builds (both exit 0;
`.raven/stream-composer-test-oracle-rerun/debug.log` and `speed.log`, seeds
53478614458126 and 53485416707720). `mise run test` exited 1 after four of 40
sprite-cache tests reported `gputest.init: Unavailable`; complete log
`.raven/stream-composer-test-oracle-rerun/mise-test.log`. The checker exited 1
with a fresh empty evidence directory and no manifest; complete log
`.raven/stream-composer-test-oracle-rerun/check.log`. The logs include a mise
cache permission warning. The oracle is not connected to the Odin tests.

The integrated checker remains a fail-closed preflight. The absent composer,
model, replay, example and native evidence prevent the requested end-to-end
tests and integrated verification; no passing manifest was published.

Integrated verification is **incomplete**. The only production code available is
the independent scalar decisions package; no composer consumes it yet. The tests
below cannot establish UI, ownership, stream, proof, replay, or performance behavior.

`decisions/independent_test.odin` checks literal truth tables for all Boolean
combinations of submit gate, live, settlement, and retirement, plus explicit
zero, limit, overflow, odd split, and scroll clamp cases. These expectations come
from the reviewed design, not from outputs recorded by the implementation. They
are not the required independent Lean vector oracle or mutation controls.

Foreground runs on 2026-12-16 (logs contain output and final status):

- Debug decisions: 3 passed, exit 0, `.raven/stream-composer-test/debug.log`.
- Speed decisions: 3 passed, exit 0, `.raven/stream-composer-test/speed.log`.
- `mise run test`: exit 1, `.raven/stream-composer-test/mise-test.log`;
  four sprite-cache tests failed because `gputest.init` was unavailable. The
  suite stopped at that task and is not a passing repository test.
- `check.py` with a fresh empty evidence directory: exit 1,
  `.raven/stream-composer-test/check.log`; missing proof, model, replay and
  consumer inputs were reported and no manifest was created.

Both Odin runs emitted Xcode environment diagnostics. The integrated gate
requires clean logs and cannot accept these as integrated evidence.

`check.py` is only a fail-closed preflight, not the specified integrated
checker. It always fails and never publishes a manifest; it must be replaced
with the full fingerprinted stage runner and evidence validation described in
`design.md` once the missing implementation exists. The required independent
Rust-behavior scenarios, failure sweeps, Lean proofs and vectors, Quint traces
and production replay, mutation controls, native windows and pixel evidence,
performance measurements, dependency checks, editor regression stages, and
complete integrated verifier remain outstanding. Only the verify workflow may
publish integrated evidence.

## Independent rerun

On 2026-12-16, the preflight negative controls were extended to cover a
traversal path, a symlinked ancestor and a nonexistent evidence directory.
The updated four Python tests passed (exit 0; complete log
`.raven/stream-composer-test-new/preflight-updated.log`). These controls test
only rejection and do not establish that a successful verifier works.

The debug and speed decision runs each passed three tests (exit 0; complete
logs `.raven/stream-composer-test-new/debug.log` and
`.raven/stream-composer-test-new/speed.log`). The debug log includes Xcode
environment diagnostics. `mise run test` exited 1: four of 40 sprite-cache
tests failed with `gputest.init: Unavailable`; complete log
`.raven/stream-composer-test-new/mise-test.log`. The suite stopped there.

With a fresh absolute empty evidence directory, `check.py` exited 1 and left
the directory empty; complete log `.raven/stream-composer-test-new/check.log`.
The checker reported the missing oracle, model, replay and example, and is
still an unconditional failure rather than the specified integrated checker.
No manifest or native, model, mutation, performance, or integrated evidence
was produced. The absent composer prevents the requested independent
end-to-end tests from being implemented or executed against its behavior.

## Current verification rerun

Foreground rerun on 2026-12-16, with a private temporary directory rooted at
`/private/tmp/stream-composer-builds`:

- Debug decisions: 3 passed, exit 0, `.raven/stream-composer-test-current/debug.log`.
- Speed decisions: 3 passed, exit 0, `.raven/stream-composer-test-current/speed.log`.
- `mise run test`: exit 1, `.raven/stream-composer-test-current/mise-test.log`;
  four sprite-cache tests reported `gputest.init: Unavailable`.
- `check.py`: exit 1, `.raven/stream-composer-test-current/check.log`; the
  oracle, Quint model, replay and example are missing. The fresh evidence
  directory remains empty and no manifest was published.

The debug run also emitted Xcode environment diagnostics. These scalar tests
do not exercise a production consumer and do not satisfy the integrated gates.

## Independent preflight controls and latest rerun

`tests/test_check.py` independently exercises missing, relative, outside, symlinked,
nonempty, and fresh evidence paths. It asserts failure, preservation of an existing
file, and absence of a manifest. These are negative controls for the current
preflight only; they do not test a working integrated verifier or establish that
all unsafe paths are rejected.

Foreground rerun on 2026-12-16; each complete log ends with the command's status:

- Preflight controls: 3 passed, exit 0, `.raven/stream-composer-test-latest/preflight-tests.log`.
- Decision tests, debug: 3 passed, exit 0, `.raven/stream-composer-test-latest/debug.log`.
- Decision tests, speed: 3 passed, exit 0, `.raven/stream-composer-test-latest/speed.log`.
- `mise run test`: exit 1, `.raven/stream-composer-test-latest/mise-test.log`.
  Four native sprite-cache tests failed with `gputest.init: Unavailable`.
- `check.py`: exit 1, `.raven/stream-composer-test-latest/check.log`. The
  fresh evidence directory was empty after the run and no manifest was created.
  The log names the missing oracle, Quint model, replay, and example.

The checker remains an unconditional failure after its path preflight; it does
not implement the required stages, fingerprints, mutation controls, or manifest
publication. The required independent tests of the actual composer cannot run
until that composer and its public consumer exist. No integrated verification
or native rendering, input, allocation, resource, or performance claims follow
from these runs.

## Independent path-diagnostic controls

On 2026-12-16 the path rejection tests were tightened to assert the specific
preflight diagnostic for missing, relative, outside, traversal, symlinked, and
nonexistent paths. This prevents the checker's unconditional final failure from
making those cases pass when the path preflight itself fails to reject them.
The four Python tests passed (exit 0; complete log
`.raven/stream-composer-test-independent/preflight.log`).

The available decision package passed three tests in each build: debug exit 0
(`.raven/stream-composer-test-independent/debug.log`, seed 53287336748041)
and speed exit 0 (`.raven/stream-composer-test-independent/speed.log`, seed
53291768168792). These tests do not exercise a composer. The preflight and debug
logs include Xcode environment diagnostics and are not clean native evidence.

`mise run test` exited 1: four of 40 sprite-cache tests failed at
`gputest.init: Unavailable` (complete log
`.raven/stream-composer-test-independent/mise-test.log`). The checker exited 1
with a fresh empty evidence directory and published no manifest; its complete
log is `.raven/stream-composer-test-independent/check.log`. The missing oracle,
model, replay, example and native component still prevent the required
end-to-end tests and integrated verifier from being implemented and validated.
The existing `check.py` remains a fail-closed preflight, not the specified
integrated stage runner.

## Foreground verification, retry 24

The implementation handoff remains incomplete: there is no native composer,
public executable consumer, Quint model or production replay adapter. The
existing `check.py` is an unconditional fail-closed preflight, not the required
integrated verifier. Consequently, independent end-to-end, mutation, native
window, resource and performance checks cannot establish the requested behavior;
no integrated success or manifest is claimed. No test or checker changes were
made in this retry.

On 2026-12-16 the following commands completed in the foreground using a private
run directory under `ODIN_BUILD_ROOT=/private/tmp/stream-composer-builds`. Each
linked log includes the final exit status:

- Python preflight and vector-adapter controls: 9 tests passed, exit 0;
  `.raven/stream-composer-test-24/python.log`.
- `odin test` decisions: 3 tests passed in each of debug and speed, exit 0;
  `.raven/stream-composer-test-24/decisions-debug.log` and
  `.raven/stream-composer-test-24/decisions-speed.log`.
- `odin test` rows: 10 tests passed in each of debug and speed, exit 0;
  `.raven/stream-composer-test-24/rows-debug.log` and
  `.raven/stream-composer-test-24/rows-speed.log`.
- `check.py` with a fresh absolute empty directory under `.raven`: exit 1;
  `.raven/stream-composer-test-24/check.log`. It reported the missing model,
  replay and example and left the evidence directory empty.
- `mise run test`: exit 1; `.raven/stream-composer-test-24/mise-test.log`.
  Four sprite-cache tests reported `gputest.init: Unavailable`; the suite
  stopped at that stage. The logs include Xcode and mise environment warnings.

The passing utility tests do not exercise a composer or substitute for the
specified integrated gates. Completion requires the missing implementation and
an actual stage runner, followed by fresh independent and native evidence.

## Independent submission helper check, retry 25

The independent test in `commit_independent_test.odin` checks that an empty
submission and invalid UTF-8 do not change existing history or consume an ID,
and that a subsequent whitespace-containing UTF-8 submission is stored exactly
once with the next ID. It exercises the private stream helper, not a native
composer or its editor. The existing fault-injection test covers persistent
allocation failures and retry.

Foreground runs on 2026-12-16, with complete output and exit status in each log:

- Helper package: 2 tests passed in debug and speed, exit 0, with memory tracking;
  `.raven/stream-composer-test-25/commit-debug.log` and
  `.raven/stream-composer-test-25/commit-speed.log`.
- Python checker and vector controls: 9 passed, exit 0,
  `.raven/stream-composer-test-25/python.log`.
- Rows: 10 passed, exit 0, `.raven/stream-composer-test-25/rows.log`.
  Decisions: 3 passed, exit 0, `.raven/stream-composer-test-25/decisions.log`.
- `check.py`: exit 1, `.raven/stream-composer-test-25/check.log`. The fresh
  evidence directory remained empty. The model, replay and example are absent;
  the checker is still a fail-closed preflight, not the specified stage runner.
- `mise run test`: exit 1, `.raven/stream-composer-test-25/mise-test.log`.
  Four of 40 sprite-cache tests failed because `gputest.init` was unavailable.
  The logs also contain mise cache and Xcode environment diagnostics.

No integrated manifest or passing native evidence was produced. The missing
component, model, replay and consumer prevent the requested end-to-end checks;
the existing partial tests cannot establish their behavior.

## Independent handoff verification, retry 30

The implementation handoff remains incomplete: there is no native composer,
executable consumer, Quint model or production replay adapter. `check.py` is
still an unconditional fail-closed preflight, not the required integrated
stage runner. The existing utility tests cannot establish the requested UI,
production lifecycle, native rendering, mutation, performance or integrated
verification. No manifest was published. No test or checker changes were made
in this run; the missing production interfaces prevent those end-to-end tests
from being implemented against the requested component.

Foreground runs on 2026-12-16 used a private run directory under
`ODIN_BUILD_ROOT=/private/tmp/stream-composer-builds`. Complete output and
final exit status for each command are in `.raven/stream-composer-test-handoff-30/`:

- Python preflight and vector controls: 9 passed, exit 0 (`python.log`).
- Decision tests: 3 passed in each of debug and speed, exit 0
  (`decisions-debug.log`, `decisions-speed.log`).
- Row tests: 10 passed in each of debug and speed, exit 0
  (`rows-debug.log`, `rows-speed.log`).
- Submission helper tests: 3 passed in each of debug and speed, exit 0
  (`helper-debug.log`, `helper-speed.log`). Odin test logs record seeds and
  memory tracking. These tests exercise helpers, not a native composer.
- Lean abstract proofs: exit 0 (`lean-corrected.log`) with
  `-DwarningAsError=true`. An initial invocation used an unsupported option
  and exited 1 (`lean.log`); it was corrected and rerun.
- `check.py`: exit 1 (`check.log`), reporting the missing model, replay and
  example. The fresh absolute evidence directory remained empty.
- `mise run test`: exit 1 (`mise-test.log`), with four of 40 sprite-cache
  tests failing because `gputest.init` was unavailable. The suite stopped
  there. The logs also contain Xcode and mise environment diagnostics.

These results are not integrated or native acceptance evidence. Completion
requires the missing component and verifier, followed by the independent,
mutation, native and regression stages specified in the workflow README.

## Independent verification of current handoff

On 2026-12-16 the current handoff was tested in the foreground with an isolated
run directory. Complete command output and final exit statuses are under
`.raven/stream-composer-test-current-turn/`:

- Python checker and vector controls: 9 passed, exit 0 (`python.log`).
- Stream helper package: 4 passed in each of debug and speed, exit 0
  (`helper-debug.log`, `helper-speed.log`).
- Row utilities: 10 passed, exit 0 (`rows.log`); scalar decisions: 3 passed,
  exit 0 (`decisions.log`). These are isolated helper tests, not composer tests.
- `check.py`: exit 1 (`check.log`); it reported the missing Quint model,
  replay and example. The fresh evidence directory remained empty.
- `mise run test`: exit 1 (`mise-test.log`); four of 40 sprite-cache tests
  failed at `gputest.init: Unavailable`, stopping the suite.

The native composer, public consumer, model and replay remain absent. The
checker remains an unconditional fail-closed preflight, not the required stage
runner; no integrated manifest was published. The requested independent UI,
production lifecycle, mutation, performance and native tests cannot be run
against the missing component. No new test or checker changes were made in
this verification run.
# Native smoke gate, 2026-12-17

The checker now runs the existing AppKit smoke probe in a fresh stage directory
after the dependency audits. It requires successful execution, exactly one
ordered `NATIVE_OK` marker for each of vim, code and rich, clean diagnostics,
and unchanged source fingerprints. The probe rejects nonempty stderr and a
missing or duplicate marker. A successful smoke run still cannot establish the
specified pixel, frame retirement and lifecycle acceptance; the checker remains
fail-closed and does not publish a manifest.

Foreground results (logs include final exit status):

- Checker controls: 20 tests passed, exit 0,
  `.raven/stream-composer-native-stage-check/python.log`. The native controls
  inject nonzero exit, missing, duplicate and reordered markers and warnings.
- Integrated checker: exit 1 at the Lean notification baseline, with mise cache
  diagnostics; `.raven/stream-composer-native-stage-check/check.log` and
  `.raven/stream-composer-evidence.XuF5D8uf/lean.log`. No manifest was produced.
- Standalone native smoke: exit 1; Launch Services reported `kLSNoExecutableErr`,
  after the example build emitted environment diagnostics. Complete output is
  `.raven/stream-composer-native-stage-check/native-smoke.log`. No native window
  or pixel acceptance was established.
- `mise run test`: exit 1; four sprite-cache GPU tests reported `gputest.init:
  Unavailable`. Complete output is `.raven/stream-composer-native-stage-check/mise-test.log`.

The default checkout build root could not create a private run directory due to
sandbox permissions. These runs used the checkout-specific root under
`ODIN_BUILD_ROOT=/private/tmp/stream-composer-builds`. Native test compilation,
full native evidence, mutation controls and editor regression stages remain open.


## Build-stage inventory gate, 2026-12-17

The checker now runs the composer and decisions inventories in each build mode,
requires exactly 35 and 3 successful tests respectively, memory tracking, clean
diagnostics, successful subprocess exits, and unchanged source fingerprints.
It uses the reviewed debug and speed optimization flags. The AppKit-capable
composer tests use the inline test runner as allowed by the design review. The
new controls reject failed, missing, duplicated, or incorrect summaries and
warnings. Manifest publication remains disabled; native pixel and lifecycle
acceptance and production mutation controls remain incomplete.

Foreground verification logs, including final statuses, are under
`.raven/stream-composer-build-gate-verify/`:

- `python.log`: 27 Python controls passed, exit 0. After a path resolution fix,
  `control-corrected.log` passed the focused build gate control, exit 0. The
  initial `control.log` used the wrong test class and exited 1.
- `native-build.log`: native example compiled, exit 0, with a mise cache warning;
  this establishes no native execution or pixels.
- `check.log`: exit 1 at Quint, whose complete log is
  `.raven/stream-composer-gate-evidence.wQmSvssH/quint.log`. The prescribed
  private run directory could not be created under the normal checkout build
  root due to sandbox permissions. No manifest was published.
- `mise-test.log`: exit 1; four sprite-cache tests could not initialize Metal.
- `debug.log`: composer ran 35 tests with three Metal initialization failures;
  decisions ran three and passed. The gate rejected the stage.

The sandbox also rejected `mktemp` under the checkout-specific build root during
the initial setup. The Python controls and direct build checks therefore ran
without changing HOME or overriding the build root. These results are not
integrated acceptance evidence.

The direct combined build run was interrupted during the speed command after a
prolonged wait. `builds.log` records `KeyboardInterrupt`; the enclosing shell did
not record a final numerical status. No complete speed log or passing speed
result was produced. The debug stage log is complete as described above.
# Marked-input mutation control, 2026-12-17

The isolated vector runner now compiles a mark-bypass defect in a copy of the
production submit gate. It requires the three specific marked-input assertion
failures, a failing test summary and exit 1, then restores the copy and reruns
the same vectors. An independent Python control rejects missing, duplicated,
diagnostic-bearing and falsely successful failures. This is one scalar control;
the full production mutation stage and native pixel/lifecycle acceptance are
still incomplete, and manifest publication remains disabled.

Foreground evidence, including final exit statuses, is under
`.raven/mark-mutation-visit/`:

- `vectors-final.log`: exit 0; 77 vectors in debug and speed, live and mark
  mutants rejected, and each restored copy passed. Detailed logs are in
  `vectors-final/`. `vectors-retry.log` records an initial failed control caused
  by an incorrect assumption about Odin's failure summary, now corrected.
- `vector-controls-final.log`: 5 controls passed, exit 0. `python.log`: 27
  preexisting controls passed, exit 0, before the final control was added.
- `check-final.log`: exit 1 at Quint because the normal checkout-specific
  build root rejected its private temporary directory. Lean and vectors passed;
  details are in `evidence-final/`. No manifest was published.
- `native-build.log`: native example compiled, exit 0, with a mise cache
  warning; device-dependent execution and native acceptance were not verified.
- `suite.log`: `mise run test` exited 1 with four sprite-cache GPU fixtures
  reporting `gputest.init: Unavailable`.

The configured build root denied the prescribed private run. The successful
vector retry used a writable mise cache inside `.raven`; it did not change the
build root. The initial `vectors.log` failed because a mise cache warning was
mixed into the oracle output, and is not passing evidence.


## Split and retirement vector mutation controls, 2026-12-17

The isolated Lean vector runner now tests two additional compilable defects in
copies of the scalar production decisions: overlap at odd splits and retirement
on submission before completion. Each requires its exact named vector failures,
a failed test summary and exit 1, followed by a restored passing run using the
same vectors. Python controls also reject unrelated failures and false success.
These are scalar controls, not the full production mutation stage or native
pixel and lifecycle acceptance. Manifest publication remains disabled.

Foreground verification, with complete output and final status under
`.raven/split-retirement-visit/`:

- `vectors-final.log`: exit 0; 77 vectors in debug and speed, all four scalar
  mutants rejected and restored. Detailed commands and outputs are in
  `vectors-final/`. The earlier `vectors.log` wrapper failed to record its
  status because `status` is reserved in zsh; it is not passing evidence.
- `python.log`: 29 checker and vector controls passed, exit 0.
- `check.log`: exit 1 at Quint. `evidence/quint.log` records the denied private
  directory creation under the normal checkout-specific build root. Lean and
  vectors completed first. No manifest was published.
- `native-build.log`: example compiled, exit 0; this does not establish native
  execution, pixels or lifecycle behavior.
- `suite.log`: `mise run test` exited 1; four sprite-cache tests could not
  initialize the GPU fixture. The suite stopped at that task.

The normal checkout-specific root rejected `mktemp`, so the prescribed private
run directory could not be created. The full mutation stage and the remaining
acceptance requirements are unfinished; these results are not integrated
verification.

## Native test compilation gate, 2026-12-17

The checker now compiles the composer test executable before native smoke in a
fresh stage directory. It rejects a reused stage, failed compiler status,
diagnostics, missing or non-executable output and changed source fingerprints.
This compiles tests without running device-dependent tests; it does not satisfy
native pixel, lifecycle or window acceptance. Manifest publication remains
disabled. The independent control injects compiler failure, warning, missing
artifact and reused-stage cases.

Foreground results, with complete output and final status under
`.raven/native-compile-visit/`:

- `python.log`: 30 Python controls passed, exit 0, before the final reused-stage
  control was added. `control-final.log`: the updated native compilation
  control passed, exit 0.
- `compile-final-command.log` and `native-compile.log`: native composer tests
  compiled, exit 0, executable present and input fingerprints unchanged. No
  device-dependent test execution is claimed.
- `check.log`: exit 1 at Quint; `evidence/quint.log` records the normal
  checkout-specific build root rejecting private temporary directory creation.
  This checker run preceded the final reused-stage guard. No manifest was made.
- `suite.log`: `mise run test` exited 1; four sprite-cache GPU fixtures reported
  `gputest.init: Unavailable`.
- `setup.log`: the sandbox denied creation of the prescribed private run under
  the normal checkout-specific build root. The worker-side controls and compile
  ran without changing the build root or HOME.

The full native acceptance and production mutation stages remain incomplete;
the existing candidate-rectangle issue and clip replay coverage also remain open.

## Lean proof audit gate, 2026-12-17

The checker now runs the Raven `lean prove` axiom audit and `lean olean` with
fresh module and output directories before the existing notification mutation
control. It checks the reviewed top-level theorem inventory, subprocess exits,
diagnostics, the generated module, and unchanged fingerprints of the proof,
Raven executable, audit script and checker. Raven's audit covers all declarations,
including theorems beyond the top-level inventory. Independent controls inject
failed commands, warnings, a missing artifact and inventory drift. Publication
of an integrated manifest remains disabled.

The normal checkout-specific root rejected `mktemp` with `Operation not
permitted`; no private run directory was created and HOME was not changed.
The worker checks below used the normal build root and a writable mise cache
under `.raven`, without claiming isolated-run verification.

- `.raven/lean-audit-visit/python-final.log`: 31 controls passed, exit 0.
  The initial `python.log` exited 1 due to two incorrect log paths in the new
  tests; those paths were fixed before the passing run.
- `.raven/lean-audit-visit/check-final.log`: exit 1 at Quint after Lean and
  vectors passed. `.raven/lean-audit-final.HDbNbQa6/quint.log` records the
  denied build-root temporary directory. No manifest was published.
- `.raven/lean-audit-visit/native-command.log` and `native-compile.log`:
  native tests compiled, exit 0, with an executable and unchanged fingerprints.
  No device-dependent execution or native acceptance is claimed.
- `.raven/lean-audit-visit/suite.log`: `mise run test` exited 1; four
  sprite-cache fixtures reported `gputest.init: Unavailable`.

The full native pixel and lifecycle acceptance, production mutations and history
clip replay coverage remain open. A final rerun after including the audit script
in the fingerprint is recorded in `python-current.log` and `check-current.log`.

## Independent native compilation entry point, 2026-12-17

The checker accepts `--compile-native` with the same fresh absolute evidence
validation as the integrated invocation. It compiles the existing native test
inventory in the worker, checks the executable, diagnostics and unchanged
source fingerprints, and never publishes a manifest. Independent controls
cover successful and failed compilation and reject evidence reuse. This is
compile evidence only; it does not run the tests or establish native acceptance.

Evidence is under `.raven/stream-composer-worker-native/`:

- `compile-final.log` and `evidence-final/native-compile.log`: exit 0;
  executable present and inputs unchanged. An earlier wrapper failed with exit 1
  because zsh reserves `status`; the compiler itself had exited 0. The final
  run used a new evidence directory and corrected wrapper.
- `controls.log`: 26 checker controls passed, exit 0.
- `check.log`: integrated checker exited 1 at Quint after Lean and vectors;
  `check-evidence/quint.log` records the permission error creating a private run
  under the normal checkout-specific build root. No manifest was published.
- `suite.log`: `mise run test` exited 1; four sprite-cache GPU fixtures could
  not initialize (`gputest.init: Unavailable`).
- `root.log` and `temp.log`: the prescribed `mktemp` at the normal root failed
  with `Operation not permitted`. No HOME change or alternate build root was used.

Native pixel and lifecycle acceptance, production mutation controls, the
candidate-rectangle defect, and history-clip replay coverage remain open. This
entry point does not implement those acceptance stages.

## Component regression inventories, 2026-12-17

The editor regression gate now also runs document_view (69 tests), stream (31),
and rich_editor (92), in debug and speed, with inline execution for AppKit,
tracked memory, exact inventories, source fingerprints, and rejection of
nonzero statuses and diagnostics. Its independent control injects failures,
missing summaries, warnings, duplicates and timeouts at every command. The
first rich editor run exposed the missing inline flag; the gate was corrected.
This does not implement native acceptance or the full mutation stage.

Foreground evidence is under `.raven/regression-gate-visit/`:

- `control-final.log`: updated regression control passed, exit 0. `python.log`:
  all 32 Python controls passed, exit 0, before the inline flag correction.
- `document_view.log`: 69 passed, exit 0; `stream.log`: 31 passed, exit 0.
  `rich-inline.log`: 92 ran, exit 1, with 12 GPU fixture failures. The earlier
  `rich_editor.log` also showed the now-corrected AppKit inline configuration.
- `editor-command.log`: direct combined debug/speed run interrupted, exit 130;
  its buffered stage output is incomplete and establishes no stage result.
- `compile-final.log` and `compile-final/native-compile.log`: native test
  compilation passed, exit 0; no native device execution is claimed.
- `check-final.log`: exit 1 at Quint; `evidence-final/quint.log` records the
  sandbox denying private directory creation at the normal build root. No
  manifest was published. `temp.log` records the same setup failure.
- `suite.log`: `mise run test` exit 1, four sprite-cache GPU fixtures unavailable.

Speed regression evidence, native pixel and lifecycle acceptance, full
production mutations and history clip model/replay coverage remain open.
## Quint subprocess diagnostics controls, 2026-12-17

The existing Quint/replay runner now rejects warnings, unavailable and skipped
diagnostics even on a zero exit. Negative replay controls require exit 1 and
exactly one occurrence of the expected diagnostic. Timeout and launch failures
are recorded in the per-command log and fail the stage. Independent controls
exercise these cases. This strengthens an existing stage; it does not complete
the remaining integrated acceptance stages or enable manifest publication.

Foreground evidence is in `.raven/replay-diagnostics-visit/`:

- `controls.log`: 2 independent tests passed, exit 0.
- `check.log`: integrated checker exited 1 at Quint. `evidence/quint.log`
  records the denied private run directory under the normal checkout-specific
  build root; the Quint subprocesses did not run and no manifest was published.
- `suite.log`: `mise run test` exited 1; four sprite-cache GPU fixtures reported
  `gputest.init: Unavailable`.
- `root.log`: private run directory creation failed, exit 1. No HOME or build
  root override was used. `python.log` is an interrupted full control run (exit
  130) and is not complete verification evidence.

Native pixel and lifecycle acceptance, full production mutation controls and
history clip model/replay coverage remain open.

## Scalar rollback mutation gate, 2026-12-17

The vector runner now mutates an isolated copy of the production scalar
`settle_submit` decision to discard instead of clear after a residual draft. It
requires the exact `settle_submit 1` assertion and exit 1, then restores the
source and reruns the same vectors. The checker has an executable mutation
stage that runs these controls and records fingerprints and subprocess status.
It always fails closed: scalar rollback does not establish rollback in the
owner, and the specified whitespace, stale finish, wrong ID and missing pane
production controls are still outstanding. Manifest publication stays disabled.

Foreground evidence with final exit statuses is under
`.raven/rollback-mutation-visit/`:

- `vectors.log`: exit 0, 77 vectors in debug and speed; the rollback mutant
  failed the expected assertion (`vectors/rollback-mutant.log`, exit 1), and
  the restored run passed (`vectors/rollback-restored.log`, exit 0).
- `mutation-controls.log`: one stage failure-control test passed, exit 0;
  `vector-controls.log`: six tests passed, exit 0; `replay-controls.log`:
  two tests passed, exit 0.
- `check.log`: exit 1 at Quint; `evidence/quint.log` records the denied
  private run directory at the normal checkout-specific build root. No
  integrated manifest was published.
- `native.log` and `native/native-compile.log`: test executable compiled,
  exit 0. This does not establish native execution or acceptance.
- `suite.log`: `mise run test` exit 1; four sprite-cache GPU fixtures reported
  `gputest.init: Unavailable`.
- `temp.log`: the prescribed `mktemp` failed, exit 1. HOME and the build
  root were not changed. These runs do not establish isolated-run acceptance.

Native pixel and lifecycle acceptance, owner-level mutation coverage, history
clip model/replay coverage and the candidate-rectangle issue remain open.
- `controls.log`: the full Python control suite ran 35 tests and passed,
  exit 0; expected fail-closed diagnostics appear in the captured output.

## Vector diagnostic control visit

The vector runner now rejects diagnostics even when a subprocess exits zero,
and requires exactly one successful one-test summary in each clean and restored
run. Independent unit controls cover warnings, errors, duplicate summaries and
incorrect inventories. The final direct vector run used a writable mise cache;
it did not use the prescribed isolated temporary directory.

Evidence is under `.raven/stream-composer-vector-diagnostics/`:

- `unit-final.log`: seven controls passed, exit 0.
- `vectors-final.log`: 77 vectors passed in debug and speed, five specified
  mutants were rejected and restored runs passed, exit 0. Individual command
  logs are in `vectors-final/`.
- `vectors.log`: isolated setup failed, exit 1, because creation under the
  checkout-specific build root was denied.
- `check.log`: exit 1 at vector controls; the mark mutant output included a
  mise cache warning. The vector runner was also edited during this run, so it
  cannot establish acceptance of the final inputs.
- `compile.log`: verifier exit 1 on a mise cache warning; the native compiler
  itself exited 0 and produced an executable, as recorded in
  `compile-evidence/native-compile.log`. Native execution remains unverified.
- `mise-test.log`: exit 1; four sprite-cache GPU fixtures were unavailable.

The integrated runner and required native acceptance and production mutation
inventory remain incomplete. No manifest was published.

## Unknown assistant ID mutation control

The public-owner regression starts a live assistant stream, sends an append to
an unknown ID, and checks that the operation is inert and the live entry remains
empty and streaming. The isolated production control redirects the append gate
to ID zero; the mutant must trigger the named assertion, between clean and
restored passing runs. The composer build and native execution inventories now
expect 42 tests. The mutation stage still fails closed for missing whitespace
and missing-pane controls; native pixel and lifecycle acceptance and clip replay
coverage remain incomplete. No manifest is published.

Foreground evidence is in `.raven/stream-composer-wrong-id/`:

- `control-final.log`: exit 0; `control-final/wrong-id-{clean,mutant,restored}.log`
  record exits 0, 1 and 0 respectively, with the intended mutant assertion.
- `focused-final.log` and `build-controls.log`: two checker controls each,
  exit 0. `unit.log` is an interrupted full Python run and is not a pass.
- `compile.log` and `compile-evidence/native-compile.log`: native test binary
  compiled, exit 0; device execution is not established.
- `check.log`: exit 1 at Quint; `evidence/quint.log` records that creating a
  private run directory under the normal checkout-specific build root was denied.
- `suite.log`: `mise run test` exit 1; four sprite-cache GPU fixtures could not
  initialize. No isolated temporary directory could be created under the normal
  build root; the targeted runs used the environment's default temporary setup.

## Whitespace owner mutation control, 2026-12-17

An independent owner regression submits a space and tab through each editor
mode and checks the exact retained text. The isolated mutation control injects
rejection of that draft into the owner, requires the two specific assertion
failures and exit 1, then restores the source and requires a passing run. The
native and debug inventories were updated to 43 tests. This is one concrete
whitespace mutation, not comprehensive whitespace coverage. The mutation stage
continues to fail closed because the missing-pane control is incomplete.

Foreground evidence is under `.raven/whitespace-control-visit/`:

- `control.log`: exit 0; `control/whitespace-{clean,mutant,restored}.log`
  contain exits 0, 1 and 0, respectively, with the intended assertions.
- `targeted-final.log`: three checker controls passed, exit 0. `targeted.log`
  exited 1 because a test name was incorrect; the final invocation corrected it.
  The full `python.log` was interrupted and is not passing evidence.
- `compile.log` and `compile/native-compile.log`: native tests compiled, exit 0;
  this does not establish device execution.
- `check.log`: exit 1 at Quint after Lean and vectors. `evidence/quint.log`
  records the sandbox denying creation of a private run at the normal build root.
  No manifest was published. `temp.log` records the same setup failure.
- `mise-test.log`: exit 1; four sprite-cache tests could not initialize the GPU
  fixture. The suite did not reach the remaining tasks.

Native pixel and lifecycle acceptance, the candidate rectangle issue, the
missing-pane mutation, and history clip model/replay coverage remain open.

## Native consumer worker compilation, 2026-12-17

The verifier now builds the standalone consumer in a fresh worker stage as well
as compiling the native test binary. It requires a successful subprocess, no
accepted diagnostics, an executable regular artifact and unchanged source
fingerprints. Independent controls reject failed commands, warnings, missing,
non-executable and symlinked artifacts, input changes and reused stages. This
is compilation evidence only; native execution, pixels and lifecycle remain
unverified and manifest publication remains disabled.

Foreground results under `.raven/consumer-compile-visit/`:

- `controls.log`: two focused controls passed, exit 0.
- `native.log`: worker compilation passed, exit 0. The separate test and
  consumer commands and input fingerprints are in `evidence/native-compile.log`
  and `evidence/native-consumer-compile.log`.
- `check.log`: integrated checker exited 1 at Quint after Lean and vectors;
  `check-evidence/quint.log` records denied creation of a private run directory
  under the normal checkout-specific build root. No manifest was published.
- `mise-test.log`: exit 1; four sprite-cache fixtures reported GPU unavailable.

The sandbox denied `mktemp` under the normal build root. HOME and the build root
were not changed; these results do not establish isolated-run acceptance.
# Candidate-rectangle clipping mutation control, 2026-12-17

The mutation stage now runs an isolated clean–mutant–restored test of the
production code-editor candidate clipping helper. The mutant retains the
unclipped height; it must fail both the existing partial-visibility assertion
and the named bottom-edge assertion. Independent controls reject an undetected
mutant, unrelated failure, diagnostic and unsuccessful restoration. This is
CPU geometry evidence, not native IME candidate placement or pixel acceptance.
The mutation stage remains fail-closed and no manifest is published.

Foreground evidence is under `.raven/candidate-clip-control-visit/`:

- `actual-final.log` exits 0; the clean, mutant and restored command logs in
  `actual-final/` record exits 0, 1 and 0, with the intended assertions.
- `focused.log` exits 0 for the independent control cases.
- `controls.log` records the broader checker-control run interrupted with
  exit 130; it is not passing evidence.
- `compile.log` exits 0 for native test and consumer compilation; device
  execution and native acceptance are not established.
- `check.log` exits 1 at Quint after Lean and vectors passed. `evidence/quint.log`
  records that the normal checkout-specific build root denied creation of a
  private run directory. No manifest was produced.
- `suite.log` records `mise run test` exit 1 after four sprite-cache tests
  reported `gputest.init: Unavailable`. The required isolated temporary
  directory could not be created; HOME and the build root were not changed.

Native pixel and lifecycle acceptance, the prior native candidate-rectangle
failure, full production mutations, and history clip replay remain open.

# Freshness controls, 2026-12-17

The native compilation, native execution, native smoke and debug/speed stages
now re-enumerate Odin source files when checking fingerprints, detecting added
and removed files during a stage. An independent native compilation control
exercises both changes. This does not complete the native pixel or lifecycle
acceptance stages, and manifest publication remains disabled.

Foreground evidence under `.raven/freshness-visit/`:

- `focused.log`: one independent control passed, exit 0 (the shell wrapper
  subsequently failed on zsh's read-only `status` variable).
- `python.log`: full checker controls interrupted, exit 130; not a pass.
- `compile.log`: native test and consumer compilation passed, exit 0; detailed
  logs are in `.raven/freshness-compile.dt7dDgpA/`. Device execution was not run.
- `check.log`: integrated verifier exited 1 at the Lean notification control;
  mise reported a cache permission warning. Evidence is in
  `.raven/freshness-evidence.3yCBE9Gz/`; no manifest was published.
- `suite.log`: `mise run test` could not start, exit 1, because creating a
  private run directory under the normal checkout-specific build root was denied.


# Lean notification stage evidence, 2026-12-17

The integrated Lean notification stage now requires both exact control results,
all six nonempty non-symlink control logs, unchanged proof, control and runner
fingerprints, and a zero subprocess status. Independent controls reject missing
or empty logs, symlinks, unexpected diagnostics and nonzero status. Existing
stage-routing tests were updated to exercise later stages independently.

Foreground results under `.raven/notification-stage-visit/`:

- `focused-final.log`: six checker tests passed, exit 0.
- `check.log`: isolated run could not start, exit 1; creation of the private
  directory under the normal checkout-specific build root was denied.
- `check-direct.log`: integrated check exited 1 at the notification stage.
  The subprocess ran both controls and exited 0, but emitted a mise cache
  permission warning; the stage rejected that diagnostic. Detailed evidence
  is in `.raven/notification-check.uzfnawVd/lean.log` and its control logs.
- `compile.log`: native test compiler exited 0 and produced an executable,
  but the stage exited 1 due to a mise cache permission warning. Its detailed
  evidence is in `.raven/notification-compile.UhuxU6ru/native-compile.log`.
- `suite.log`: `mise run test` exited 1; four sprite-cache GPU fixtures reported
  `gputest.init: Unavailable`.

These direct runs did not have the required isolated temporary directory.
Native execution, pixel and lifecycle acceptance, remaining mutations and the
integrated manifest remain incomplete.

# Vector stage evidence gate, 2026-12-17

The integrated vector stage now requires the exact runner result and all 15
nonempty regular, non-symlink, single-link evidence files, as well as a zero
exit and unchanged fingerprints including the checker. Independent controls
reject missing, empty, symlinked and hardlinked files, unexpected output and a
nonzero exit. Routing controls exercise later stages independently of this gate.
This checks the vector stage handoff; it does not implement native pixel or
lifecycle acceptance. Manifest publication remains disabled.

Foreground logs, including final statuses, are under `.raven/vector-evidence-gate/`:

- `routing.log`: four independent gate and routing tests passed, exit 0;
  `status-control.log`: subprocess failure control passed, exit 0.
- `actual.log`: real vector stage passed, exit 0; `vectors.log` and `actual/`
  contain the command, fingerprints and individual control logs.
- `compile.log`: native tests and consumer compiled, exit 0. Device execution
  and native acceptance are not established.
- `check.log`: integrated checker exited 1 at Quint after Lean and vectors;
  `check-evidence/quint.log` records denial of the private run directory. No
  manifest was published.
- `suite.log`: `mise run test` exited 1 after four sprite-cache tests could not
  initialize GPU fixtures. `setup.log` records the normal checkout build root
  denying the prescribed isolated temporary directory. HOME and the build root
  were not changed; these runs did not use the required isolated directory.

The complete native acceptance and mutation stages, editor regressions on the
verification device, and integrated success remain open.

## Quint evidence content check, 2026-12-17

The Quint handoff now reads all 105 trace files, recomputes the reported
coverage counts and verifies the four negative-control files are precisely the
specified changes to the directed atomic trace. The checker fingerprints itself
alongside the Quint model and runner. Independent synthetic controls reject a
malformed trace and substituted mutation evidence. This uses the replay runner's
trace inspector and is not an independent proof of the model or replay behavior.

Foreground logs and final exit statuses are in `.raven/quint-content-visit/`:

- `controls-final.log`: two focused checks passed, exit 0. `focused.log` records
  a fixture defect, exit 1, corrected in `focused-final.log` (exit 0).
- `check.log`: exit 1 at vectors; `check-evidence/vectors.log` records a
  diagnostic from a subprocess. Quint was not reached and no manifest was
  published. This run preceded the final checker fingerprint addition.
- `compile.log`: exit 1; native test compilation succeeded, but the consumer
  stage rejected a mise cache permission warning despite compiler exit 0.
  Detailed command evidence is in `compile-evidence/`. Device execution was not
  performed.
- `suite.log`: `mise run test` exit 1, with four unavailable sprite-cache GPU
  fixtures. `setup.log` records exit 1 creating an isolated run directory in
  the normal checkout-specific build root. These direct runs did not use that
  isolated directory; HOME and the build root were not changed.

Native pixel and lifecycle acceptance, full production mutation coverage, and
integrated verification remain incomplete.

## Vector evidence handoff, 2026-12-17

The vector stage now independently validates the oracle inventory and complete
log outcomes, including the expected mutant assertions and restored passes,
before accepting the runner's success message. Manifest publication remains
disabled; this is not full native or mutation acceptance.

Evidence in `.raven/vector-evidence-visit/`:

- `unit.log`: two gate tests passed, exit 0 (mise emitted a cache warning).
- `controls.log`: previous real vector evidence passed, four altered evidence
  cases were rejected, and restoration passed, exit 0.
- `compile.log`: native tests and consumer compiled, exit 0; device execution
  and pixel/lifecycle acceptance were not established.
- `mise-test.log`: exit 1; four of 40 sprite-cache tests could not initialize
  the GPU fixture.

The normal checkout-specific build root rejected `mktemp` with operation not
permitted, so these runs used inherited temporary settings. The integrated
checker result is recorded in `check.log`. Native acceptance, the full mutation
inventory and integrated success remain open.

The fresh integrated `check.py` run exited 1 at the Lean notification control;
`check/lean.log` records that the expected stale-observer diagnostic was not
accepted. It did not reach the updated vector stage and published no manifest.

## Fractional gutter mutation control, 2026-12-17

The mutation stage now runs a clean, mutant and restored copy of the production
layout against the existing two-editor gutter regression. The mutant admits a
40.5-point pane with a 40-point gutter; the control requires the named failed
submission assertion, the exact four-error inventory, exit 1, and clean passes
on either side. Independent controls reject an undetected mutant, unrelated
failure, failed restoration and warning. The stage still fails closed because
native pixel and lifecycle mutation acceptance is incomplete; no manifest is
published. This control establishes the tested detached behavior, not native
rendering or interaction.

Foreground evidence under `.raven/gutter-mutation-visit/`:

- `control-cached.log`: exit 0; `control-cached/gutter-{clean,mutant,restored}.log`
  record exits 0, 1 and 0. The cache was writable under `.raven`.
- `unit-final.log`: three independent checker tests passed, exit 0. `unit.log`
  records an incorrect unittest class name, exit 1, corrected in the final run.
- `compile-cached.log`: native tests and consumer compiled, exit 0. Execution
  on a Metal device and native acceptance are not established. The earlier
  `compile.log` exited 1 because the checker rejected a mise cache warning.
- `check.log`: exit 1 at the Lean notification control; `check/lean.log` and
  its individual logs record the failure. No manifest was published.
- `suite.log`: `mise run test` exit 1; four sprite-cache tests reported GPU
  fixture unavailable. The checkout-specific build root denied creation of the
  prescribed private run directory; these runs used inherited temporary settings.
  HOME and the build root were not changed.
- `control-final.log`: exit 1 because the stage rejected mise cache warnings;
  `control-cached.log` is the clean rerun of the final control.
# Native candidate validation mutation, 2026-12-17

The mutation runner now checks the native candidate input guard with a copied
production package: clean, removal of the candidate validation, and restored.
The mutant must fail the named negative-width assertion in the targeted test;
nonzero status alone, an unrelated compiler failure, warnings, and failed
restoration do not count. Independent checker tests exercise these controls.
This establishes a CPU geometry control, not real-window IME placement or
native pixel and lifecycle acceptance. The mutation stage still fails closed
and manifest publication remains disabled.

Foreground evidence is under `.raven/native-candidate-control-visit/`:

- `focused-final.log`: independent checker test passed, exit 0. The earlier
  `focused.log` test passed but its shell wrapper exited 1 due to a read-only
  shell variable; it is not used as verification evidence.
- `control-clean.log`: exit 0; `control-clean/native-candidate-{clean,mutant,restored}.log`
  contain the complete compiler and test output and statuses. The first
  `control.log` exited 1 because mise emitted a cache permission warning.
- `compile.log`: native test and standalone consumer compiled, exit 0;
  device execution was not performed by this worker compilation.
- `check.log`: exit 1 at Quint. Lean and vectors completed, but the Quint
  runner could not create a private directory under the normal checkout build
  root; `check/quint.log` contains the exception and subprocess exit status.
- `suite.log`: `mise run test` exited 1; four sprite-cache tests could not
  initialize the GPU fixture (`Unavailable`).


## Native mutation worker compilation, 2026-12-17

Added `--compile-native-mutations` to build clean, mutant and restored test
binaries for the history clip and frame notification controls in isolated
copies. It records each compiler command, exit status, executable hash, and
before/after source fingerprints. The stage does not execute the binaries or
claim mutation detection. The existing integrated mutation stage still uses
its own combined compile-and-run controls; connecting the worker artifacts to
verification-device execution remains work to do. Manifest publication remains
disabled.

Foreground evidence under `.raven/native-mutation-compile-visit/`:

- `unit.log`: exit 0; simulated compiler failure, missing executable,
  diagnostic and changed-input controls were rejected.
- `compile.log`: exit 0, with an outer mise cache warning. The six compiler
  subprocesses each exited 0 and produced executable artifacts; their complete
  logs and source fingerprints are in `evidence/native-mutation-compile.log`.
- `suite.log`: `mise run test` exited 1; four sprite-cache tests could not
  initialize the GPU fixture.
- `check.log`: integrated checker exited 1 at the Lean notification control.
  `integrated/lean/notification/split-restored.log` records exit 0 but also a
  mise cache warning, which the checker correctly rejects. No manifest was
  published.

The checkout-specific build root from `scripts/odin_paths.py` denied creation
of a private run directory; the above commands used inherited temporary
settings. Native execution, mutation detection and integrated acceptance remain
unverified.
# Integrated native mutation routing, 2026-12-17

The integrated mutation stage now compiles the history clip and frame
notification clean, mutant, and restored binaries through the worker compiler,
then invokes the device control runner only if compilation succeeds. The
device runner requires the named failures, successful clean and restored runs,
memory tracking, clean diagnostics, and unchanged executable hashes. The
overall mutation stage remains deliberately failing because the acceptance
inventory is incomplete. Independent routing tests cover failed compilation,
failed execution and success; they do not establish real device behavior.

Complete foreground logs and final statuses are in `.raven/mutation-routing-visit/`:

- `unit.log`: five checker tests passed, exit 0.
- `compile.log`: native test and consumer compilation passed, exit 0.
- `mutant-compile.log`: all six native mutation variants compiled, exit 0;
  detailed subprocess evidence is in `mutant-compile-evidence/`.
- `check.log`: integrated check exited 1 at Quint after Lean and vectors;
  `check-evidence/quint.log` records the denied private directory creation.
  No manifest was published.
- `suite.log`: `mise run test` exited 1 with four unavailable sprite-cache GPU
  fixtures. No native device mutation execution or pixel acceptance is claimed.
- `setup.log`: the checkout-specific build root denied creation of the required
  isolated run directory. The above commands used inherited temporary settings.


## Native mutation artifact handoff verification

The device control now requires an exact six-binary SHA-256 inventory produced
only by a successful, unchanged compile stage. Missing or extra inventory entries
and binaries changed before execution are rejected; the existing post-execution
hash check remains in place. This detects accidental substitution, not a
malicious rewrite of both the inventory and binaries. Publication of the
integrated manifest remains disabled.

Foreground evidence under `.raven/stream-composer-handoff-binding`:

- `unit-rerun.log`: exit 0, three independent Python tests, including substituted
  binary, missing inventory, extra inventory, diagnostic, status, and changed
  binary controls. The initial `unit.log` exited 1 due to an initialization
  error, corrected before the passing rerun.
- `compile.log`: exit 1. All six native mutation binaries compiled, but the
  stage rejected a `mise` cache permission warning; see
  `compile-evidence/native-mutation-compile.log`. No artifact inventory was
  accepted and no device execution was claimed.
- `check.log`: exit 1 at Lean notification control. `check-evidence/lean.log`
  reports the split mutant did not produce the exact expected diagnostic: its
  log contains the expected Lean failure preceded by the `mise` cache permission
  warning. Later stages did not run and no manifest was published.
- `suite.log`: `mise run test` exit 1; four of 40 sprite-cache tests could not
  initialize their GPU fixture.

Native pixel and lifecycle acceptance, mutation inventory, and integrated
verification remain incomplete.

## Quint command evidence and subprocess timeouts, 2026-12-17

The Quint handoff now checks each of the five recorded commands and working
 directories against the intended model, seeds and Rust backend, and rejects
 diagnostics even when the log ends in exit 0. Independent controls exercise
 wrong commands, directories, diagnostics and statuses. The shared subprocess
 runner distinguishes timeouts and launch errors from an actual exit 1 so
 incomplete output cannot satisfy an expected mutation failure. This hardens
 an existing stage; it does not complete the remaining acceptance stages.

Foreground evidence is under `.raven/quint-log-validation-visit/`:

- `unit.log`: two focused checks passed, exit 0.
- `mutation-timeout-final.log`: the missing-pane mutation control, including a
  timeout with the expected partial assertion, passed its negative controls.
  See the log for its final status.
- `compile.log`: native tests and standalone consumer compiled, exit 0;
  native device execution is not established.
- `check.log`: integrated checker exited 1 at Quint after Lean and vectors;
  `check/quint.log` records the private-directory permission error. No
  manifest was published.
- `suite.log`: `mise run test` exited 1 after four sprite-cache tests reported
  `gputest.init: Unavailable`.

The normal build root rejected `mktemp`, so these commands ran without the
prescribed isolated temporary directory. Native pixel and lifecycle acceptance,
the complete mutation inventory and integrated verification remain open.

## Replay command evidence, 2026-12-17

The replay evidence gate now checks the exact build and replay commands and
working directory, requires both executable artifacts, and fingerprints the
checker itself. Independent controls reject a changed working directory and
incomplete or incorrect results. A stale source-fingerprint test now explicitly
mocks successful evidence validation; it no longer assumes arbitrary output is
valid replay evidence. This does not establish device behavior or complete the
integrated acceptance inventory. Manifest publication remains disabled.

Foreground evidence under `.raven/replay-command-visit/`:

- `unit.log`: exit 0; four focused Python tests passed.
- `native.log`: exit 0; native tests and the consumer compiled. The outer mise
  invocation emitted a cache permission warning. No device execution was done.
- `check.log`: exit 1 at vectors. `check/vectors.log` and the vector stage logs
  record the rejected diagnostic; Quint and replay were not reached.
- `suite.log`: `mise run test` exit 1; four sprite-cache tests could not
  initialize the GPU fixture.
- `setup.log`: exit 1; the normal checkout-specific build root denied creation
  of the prescribed private run directory. These runs used inherited temporary
  settings; HOME was not changed.

## Mutation vector evidence wiring, 2026-12-17

The mutation runner now records vector controls as passed only when the real
subprocess exits zero, prints the exact expected summary, and its detailed
control evidence validates. The independent wiring test mocks every control
(including pixel clipping and frame notifications) and checks status, extra
output and incomplete evidence. The mutation stage remains fail-closed: this
change does not complete native pixel and lifecycle acceptance or the full
mutation inventory, and no manifest is published.

Foreground evidence under `.raven/stream-composer-test-visit/`:

- `unit.log`: exit 0, four independent Python tests passed.
- `native.log`: exit 0, native test and consumer compilation passed; the outer
  mise invocation emitted a cache permission warning. Device execution was not
  performed.
- `check.log`: exit 1 at Lean notification. `check-evidence/lean.log` records
  the rejected mise cache permission warning; later stages did not run.
- `suite.log`: `mise run test` exit 1; four sprite-cache tests could not
  initialize the GPU fixture.

The normal checkout-specific build root denied `mktemp`, so verification used
inherited temporary settings without changing HOME. No integrated acceptance
or native device result is claimed.

## Native selection clipping control, 2026-12-17

The native mutation inventory now separately replaces the selection quad's
ancestor clip with the viewport. Its clean and restored binaries must pass the
tracked GPU test; the mutant must fail specifically at the history pixel
clipping assertion, at both tested scales. This complements the background
clip and selection visibility controls. The independent Python test covers the
expanded binary inventory, expected diagnostic, statuses, artifact binding
and changed inputs. The actual device control is still unverified; the mutation
stage and manifest remain fail-closed.

Foreground evidence under `.raven/selection-clip-visit/`:

- `unit.log`: exit 0, four Python tests passed.
- `native.log`: exit 0; twelve native mutation variants compiled. The outer
  `mise` invocation reported a cache permission warning; the individual builds
  in `native-evidence/native-mutation-compile.log` exited 0 with unchanged
  inputs. None was executed on a device.
- `check.log`: exit 1 at Lean notification; `check-evidence/lean.log` records
  the rejected mise cache permission warning and incomplete control evidence.
  Later stages were not reached and no manifest was published.
- `suite.log`: `mise run test` exit 1; four sprite-cache GPU fixtures reported
  `Unavailable`.
- `setup.log`: exit 1; the checkout-specific build root denied creation of the
  prescribed private run directory. Commands used inherited temporary settings;
  HOME was not changed.

## Worker-to-device mutation handoff, 2026-12-17

`--native-mutation-handoff` executes an existing worker compilation in a fresh
verification directory. It requires a regular source inventory matching the
current checkout before and after execution, rejects symlinked paths, and uses
the existing exact binary hash, test identity, diagnostic, status and tracking
checks. A matching inventory detects accidental staleness; it is not an
attestation against deliberate replacement of both evidence and artifacts.
The integrated mutation inventory and manifest remain fail-closed.

Foreground evidence under `.raven/handoff-stage-visit/`:

- `unit-final.log`: five independent Python tests passed, exit 0, including
  stale and symlinked inventories and inputs changed during execution. The
  initial `unit.log` run had a shell wrapper error (read-only `status`), exit 1.
- `compile.log`: exit 0; all twelve native mutation variants compiled. Detailed
  commands and hashes are in `compile-evidence/native-mutation-compile.log`.
  Device execution was not performed.
- `check.log`: exit 1 at Quint; `check-evidence/quint.log` records the denied
  checkout-specific private directory. Lean and vectors completed; no manifest
  was published.
- `suite.log`: `mise run test` exit 1; four sprite-cache GPU fixtures reported
  `Unavailable`.

The normal checkout-specific build root denied `mktemp` with operation not
permitted. These foreground commands used inherited temporary settings; HOME
and the build root were not changed. Native device acceptance remains open.
# Standalone dependency stage

The integrated and standalone dependency paths now share the same executable
inventory: source closures, external visibility, direct imports and linked
libraries. The private visibility control requires compiler exit 1 and its
specific diagnostic; a timeout with partial matching output cannot pass.
Independent controls cover failed inventory steps, diagnostics, statuses,
fresh evidence and absence of a manifest.

Complete foreground evidence is under `.raven/deps-stage-visit/`:

- `unit.log`: two independent Python tests passed, exit 0.
- `deps.log`: the actual dependency inventory passed, exit 0; detailed commands
  and results are in `evidence/deps/`.
- `compile.log`: native tests and consumer compiled, exit 0; no device execution.
- `check.log`: integrated verification exited 1 at Quint; `integrated/quint.log`
  records the checkout build root denying its private temporary directory.
- `suite.log`: `mise run test` exited 1; four sprite-cache GPU fixtures reported
  `Unavailable`.
- `setup.log`: exit 1 creating the prescribed isolated run directory. These
  checks used inherited temporary settings. Native acceptance and integrated
  success remain open; no manifest was published.


## Standalone native stage

The integrated runner and `--native-stage` now use the same ordered native
inventory: test binary compilation, standalone consumer compilation, tracked
native tests, and native window smoke. Any failure stops later steps. The
standalone stage does not publish a manifest and does not claim full pixel or
lifecycle acceptance. Independent tests exercise each failure boundary,
fresh-directory enforcement, and rejection of smoke diagnostics, failed
statuses and missing or duplicate mode markers.

Foreground evidence is in `.raven/native-stage-visit/`:

- `unit.log`: three independent tests passed, exit 0.
- `compile.log`: native test and consumer compilation passed, exit 0; no
  device execution was performed by the worker.
- `suite.log`: `mise run test` exited 1; four sprite-cache GPU fixtures
  reported `Unavailable`.
- `setup.log`: the normal checkout-specific build root rejected creation of
  the required private run directory. Commands used inherited temporary
  settings; HOME and the build root were not changed.
- `check.log`: integrated check exited 1 at Quint after Lean and vectors;
  `evidence/quint.log` records the build root permission failure. No manifest
  was published.

## Standalone Lean and vector stages

`--lean-stage` runs the same audited proof and notification and split mutation
controls as integrated verification. `--vectors-stage` runs the same vector
inventory and mutation controls in both builds. Both require fresh evidence,
fail on their underlying stage failure, and never publish a manifest. The
entry-point controls cover proof and mutation-control failures and reuse of
an evidence directory. This adds standalone access to existing stages; it
does not complete native pixel or lifecycle acceptance.

Complete foreground logs are under `.raven/proof-stage-visit/`:

- `unit.log`: two entry-point tests passed, exit 0.
- `lean-run.log` and `vectors-run.log`: both stages passed, exit 0, with
  detailed proof and mutation evidence in `lean/` and `vectors/`.
- `native-run.log`: native test and consumer compilation passed, exit 0;
  no device execution was performed.
- `integrated-run.log`: exit 1 at Quint. `integrated/quint.log` records
  permission denial creating the checkout-specific private run directory.
- `suite.log`: `mise run test` exited 1; four sprite-cache tests could not
  initialize the GPU fixture.
- `setup.log`: the prescribed isolated run directory could not be created
  under the normal build root, exit 1. The other commands used inherited
  temporary settings and a writable mise cache. No manifest was published.

## Editor regression failure controls

The existing executable editor stage now exposes its source fingerprint as a
separate function so independent controls can exercise all ten inventory
positions without rerunning builds. The controls reject failed and timed-out
subprocesses, changed counts, diagnostics, missing tracking and changed source
fingerprints. They also check the standalone entry point, fresh evidence and
absence of a manifest. These controls do not establish native acceptance.

Foreground evidence is in `.raven/editor-controls-visit/`:

- `unit.log`: three Python tests passed, exit 0; the inventory test exercises
  all ten positions against five failure conditions.
- `editor-run.log`: exit 1. `editor-evidence/editor.log` contains all ten
  commands and results. In both builds, document-view (69), stream (31),
  editor (102), and editor integration (6) passed; rich-editor ran 92 tests
  with 12 GPU fixture failures due to `Unavailable`. Inputs were unchanged.
- `compile.log`: native tests and consumer compiled, exit 0; no device run.
- `suite.log`: `mise run test` exit 1, four sprite-cache GPU fixtures reported
  `Unavailable`.
- `check.log`: integrated checker exit 1 at Quint after Lean and vectors;
  `integrated/quint.log` records failure to create its private run directory.
  No manifest was published.
- `setup.log`: the normal checkout-specific build root rejected creation of
  the prescribed private run directory, exit 1. Other commands used inherited
  temporary settings and a writable mise cache.

The full native pixel and lifecycle mutation acceptance inventory and an
integrated success path remain incomplete.

## Editor focus redraw mutation control

The mutation stage now runs a detached clean, mutant and restored control for
editor focus redraw after pointer dispatch fails. It requires exactly one test,
tracking, and the specific redraw assertion failure, and rejects diagnostics.
Independent Python controls cover shifted source lines, unrelated failures,
warnings, timeouts, surviving mutants, missing tracking and failed restoration.
The stage still fails closed because the complete native pixel and lifecycle
mutation inventory is not established. The local variable in the mark-resolution
branch was renamed to satisfy Odin's shadowing vet check; behavior is unchanged.

Foreground evidence under `.raven/editor-focus-control-visit/`:

- `unit.log`: independent failure controls passed, exit 0.
- `control-retry.log`: clean, mutant and restored control passed, exit 0;
  individual complete command logs are in `control-retry/`.
- `native-retry.log`: native test and public consumer compilation passed,
  exit 0; no device execution was performed.
- `suite-retry.log`: `mise run test` exited 1; four sprite-cache GPU fixtures
  reported `Unavailable`.
- `check.log`: integrated checker exited 1 at Quint before the vet-only rename;
  `integrated/quint.log` records permission denial under the normal build root.
  Lean and vector stages had passed. No manifest was published.
- `setup.log`: prescribed private run directory creation failed, exit 1.
  Commands used inherited temporary settings and a writable mise cache.

## Clipped history sprite mutation control

The mutation stage now runs a clean, mutant and restored control for releasing
cached text sprites when the ancestor clip exposes only the history role strip.
The mutant retains the cached sprite and must fail the specific cache-accounting
assertion. Independent Python controls reject unrelated failures, diagnostics,
timeouts, surviving mutants, failed restoration and missing memory tracking.
This does not establish native pixel or lifecycle acceptance; the mutation stage
continues to fail closed.

Foreground evidence is under `.raven/strip-cache-control-visit/`:

- `unit-final.log`: independent failure controls passed, exit 0.
- `control-final.log`: real clean, mutant and restored control passed, exit 0;
  individual command logs are in `control-final/`.
- `native-retry.log`: native test and consumer compilation passed, exit 0;
  device execution was not attempted. `native.log` records the initial invalid
  evidence-directory attempt, exit 1.
- `suite.log`: `mise run test` exited 1 because four sprite-cache GPU fixtures
  reported `Unavailable`.
- The normal checkout-specific build root rejected `mktemp` with operation not
  permitted, so these commands used inherited temporary settings and a writable
  mise cache.
- `integrated.log`: integrated checker exited 1 at Quint after Lean and vectors;
  `integrated/quint.log` records the build-root permission failure. No manifest
  was published. `setup.log` records the failed private-directory attempt,
  exit 1.
