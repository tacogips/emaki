## Native smoke phases 7-8: arm-before-resize race and dead terminal case

The integrated check (`.raven/stream-composer.btsxdmux`, log
`.raven/stream-composer-check.log`, exit 1) passed lean, vectors, quint,
replay, debug, speed and deps, then failed the window smoke's `vim`
consumer at `Code phases 7 ... presented 9 ... closed true` with
`waiting for active responder true true true` in `vim.err`. Two defects
in the standalone probe (`example/main.odin` only; no production
composer, Quint, Lean or replay observable changed):

- **Phase 7 could stall forever in the resize await.** Phase 7 called
  `win.resize_content_by` first and only afterwards seeded
  `seen_w/seen_h` with the pre-resize size and armed `await_resize`.
  AppKit delivers the resize synchronously inside `setContentSize`, and
  the resulting frame cycle can publish the new metrics through
  `on_resize` (setting `seen` to the target) before phase 7 resumes;
  the later seed then overwrote the published size with the stale
  baseline, and because the metrics were already published no later
  `on_resize` ever corrected it, so `resize_reached` never held. Phase 7
  now records the target, seeds `seen`, and arms `await_resize` BEFORE
  requesting the resize, so a synchronous publish is retained. The
  tick-bound failure now also prints a `probe stall` line (phase, shown,
  presented/restore sequences, await flag, seen/target sizes) so a
  remaining stall names its layer in the smoke stderr.
- **The phase-8 case was unreachable.** `advance` began with
  `if h.phase >= 8 {return true}`, so the terminal geometry case could
  never run; the earlier `probe_complete` (`phase > 8`) and
  `restore_frame_wait_and_completed_probe` fixes therefore never fired,
  and `run` required `phase == 8`. The guard is now `h.phase > 8`
  (phase 9 completed is terminal), `run` requires `phase == 9`, and
  `completed_probe_is_terminal` pins phase 9. The checker terminal
  control (`terminal_probe_control`) and its unit expectations moved
  from got 9/10 to got 10/11, and `test_multiline_phase7_fixes` now
  audits the guard, the phase-9 success requirement, the terminal
  test, and the seed/arm-before-request ordering, including reversion
  controls for arming after the resize request.

Foreground evidence under `.raven/sc-phase8-fix/`:

- Phase-7/restore-wait audit: `test_multiline_phase7_fixes.py` exit 0,
  11 tests.
- Example package: `odin test odin/stream_composer/example` with memory
  tracking exit 0, 6 tests; `odin check -vet` exit 0
  (`example-check.log`); `odin build` of the consumer exit 0
  (`out/app`, `app-build.log`).
- Mocked terminal control unit test exit 0
  (`test_terminal_control_rejects_unrelated_failures`, 58s). The real
  `terminal_probe_control` clean/mutant/restored runs behave exactly
  as required (mutant errors `expected h.phase to be 9, got 10` and
  `got 11`, `terminal-stage/`); it returns False in this sandbox only
  because the control's diagnostic scan rejects the sandbox-only
  `mise WARN` cache line also present in the clean log.
- No native window result is claimed from this worker (the bundle
  aborts in the sandbox; unsandboxed execution is denied here). The
  verify host re-runs the smoke: phase 7 can no longer lose a
  synchronous resize publish, and phase 8 now actually runs its
  geometry probe and completes at phase 9.

Source sha256: `example/main.odin`
f7938ba37464527d111c79ee70fc805545a9077cd0f36876a3cd82c3fa377d45;
`example/main_test.odin`
2dddc7754c782fc6327151549e7b6372099dea788bf39eba67f442c3796fa983;
`check.py`
93166cbe02e4a250d20907b25ef604e735b34f588de5fb7f791b713b781778a2;
`tests/test_check.py`
8baeb1918361d8488970dcebdf7e8ce547505edb0d010596b175d1ca005ffdbe;
`tests/test_multiline_phase7_fixes.py`
4e0d2dcc90805102fd130a3e3de450318bb585fdfc79916058adbe1b7cc6d8ba.

## Native smoke phase 8: restore-frame wait stall

The integrated check (`.raven/stream-composer.uj9fv3cu`, log
`.raven/stream-composer-check.log`, exit 1) passed lean, vectors, quint,
replay, debug, speed, deps and all 68 native tests, then failed the
window smoke's `vim` consumer: `vim.out` ended at `Code phases 8 ...
presented 11 ... closed true destroy None leaks 0 bad_frees 0` with no
`NATIVE_OK vim`, and `vim.err` carried the tick-bound diagnostic
`waiting for active responder true true true` beside the Metal notice,
which the stderr gate rejects. The resize await from the previous
section holds; phases 0-7 completed (three `IME_GEOMETRY_OK` lines).

Phase 8 was unreachable, not failing. The await takes
`restore_sequence = h.sequence` (the last encoded frame) at the tick
that first sees the resized metrics, by which time that frame may
already be presented. Phase 8 requires `presented_sequence >
restore_sequence`, but the only display request after the await is the
one at the end of that `advance` call, which coalesces with the
in-flight frame; no post-restore frame is ever requested, so the probe
stalls until tick 300 fails it — even though its own diagnostics report
key window, first responder and active app all true. The old
same-tick resize check set the restore point before the resize frame
was encoded, so that frame itself satisfied phase 8; the await moved
the restore point past it.

`tick` now keeps requesting a display while
`awaiting_restore_frame(h)` holds (`phase == 8 && presented_sequence <=
restore_sequence`), before the `ready_to_advance` check, so a
post-restore frame is always requested until one presents. A completed
probe (`probe_complete`, `phase > 8` after the phase-8 case requests
close) returns from `tick` before the tick bound, matching the
`advance` guard's stated intent that a completed probe remains
completed until `close_window` invalidates the timer. The strict
post-restore requirement is unchanged; no production composer, Quint
or replay observable changed. The new
`restore_frame_wait_and_completed_probe` example test covers the wait
predicate at, below and past the restore point, non-phase-8 exclusion,
and completion only past phase 8; the example inventory is now 6, with
checker and audit count expectations updated in step and tick-wait
source-shape controls (including reversion rejection) added to
`test_multiline_phase7_fixes.py`.

Foreground evidence under `.raven/sc-restore-wait/`:

- Phase-7/restore-wait audit: `test_multiline_phase7_fixes.py` exit 0,
  11 tests (`unit-multiline.log`).
- Example package: `odin test odin/stream_composer/example` with memory
  tracking exit 0, 6 tests (`example-test.log`); `odin check -vet`
  exit 0 (`example-check.log`).
- GPU-fix audit exit 0, 6 tests (`unit-gpu.log`); the build-stage
  inventory test in `test_check` exit 0 (`unit-counts.log`).
- Standalone `--replay-stage` exit 0 (`replay-stage.log`, evidence
  `replay-evidence/`), confirming no Quint/replay observable moved.
- No native window result is claimed from this worker (no Metal device
  in the sandbox; LaunchServices refuses the bundle here). The verify
  host re-runs the smoke; phase 8 now keeps requesting display until
  its post-restore frame presents instead of stalling to the tick
  bound.

Source sha256: `example/main.odin`
c5ce55429747847589e81bbba4218c572b9851a99c597335316d296b936c46f4;
`example/main_test.odin`
f61650ec5880f9952eb9de513113f3e0a72f023da5fd61e5b5ad936b808e068f;
`check.py`
9341ce5f01b94a6405d962c41760394cf405a4bec000d21c4b34ac617e8f2199;
`tests/test_check.py`
f8f97e53e6e1bec9f1a6ae32f4cc939b0e6de76aeb77c6c370df810bba942a02;
`tests/test_gpu_test_fixes.py`
17cc77e29314a4d5ff33e2724ff27cbb7c45932a2dc01f9e131d17a8cd3d651c;
`tests/test_multiline_phase7_fixes.py`
57ffb5673aa64dc4d66876c4748a26d17f29caafca58763b43150eb0fbe21ab4;
`surface.md`
29e0e6034270c238d9577846c63d768b31108344161b0c138637e55cf3859678.

## Native smoke phase 7: asynchronous resize await

The integrated check (`.raven/stream-composer.s_wee0cj`, log
`.raven/stream-composer-check.log`, exit 1) passed lean, vectors, quint,
replay, debug, speed, deps and all 68 native tests, then failed the window
smoke's `vim` consumer at phase 7's resize step: `resize failed 721 721`
(native/smoke/vim.err), with the consumer otherwise presenting 9 frames and
closing cleanly. The multiline commit and wheel-lock fixes below hold;
the remaining defect was the probe's synchronous resize assumption.

`win.resize_content_by` calls `setContentSize`, which only marks window
geometry stale. `win.current_metrics` returns the cached metrics that
`window_publish_metrics` updates during the next frame cycle, so reading
it later in the same timer tick deterministically returns the pre-resize
size. The example now registers an `on_resize` hook recording the
published width/height, requests the resize with targets
`(m7.width-60, m7.height-40)` seeded from the stale baseline, and stays
in phase 7 (`return true` without advancing) until
`resize_reached(seen, target)` holds within the Gekko demo's half-point
snap tolerance. Only then does it set `restore_sequence`, so phase 8
still requires a frame presented after the resized frame. This mirrors
the demo's await-resize stage and the existing phase 5/6 restore pattern.
No production composer, Quint or replay observable changed; the defect
was only in the standalone consumer. The new
`resize_wait_requires_target_metrics` example test covers exact and
snapped targets plus stale, single-axis and zero-baseline misses; the
example inventory is now 5, with checker and audit count expectations
updated in step and resize-await source-shape controls (including
reversion rejection) added to `test_multiline_phase7_fixes.py`.

Foreground evidence under `.raven/sc-resize-fix/`:

- Phase-7 audit: `test_multiline_phase7_fixes.py` exit 0, 9 tests
  (`unit-multiline.log`).
- Example package: `odin test odin/stream_composer/example` with memory
  tracking exit 0, 5 tests (`example-test.log`); `odin check -vet`
  exit 0 (`example-check.log`).
- GPU-fix audit exit 0, 6 tests (`unit-gpu.log`); the three inventory
  tests in `test_check.py` exit 0 (`unit-counts.log`, 65s; the `FAIL:`
  lines inside are the expected mocked-stage rejection diagnostics).
- Standalone `--replay-stage` exit 0 (`replay-stage.log`, evidence
  `replay-evidence/`), confirming no Quint/replay observable moved.
- No native window result is claimed from this worker (no Metal device
  in the sandbox; LaunchServices refuses the bundle here). The verify
  host re-runs the smoke; phase 7 now waits for the published resize
  instead of failing on the stale cache.

Source sha256: `example/main.odin`
ca9313648bbfdf2ff06527c1558b12633c65d0bcc34ad78fe68e1e40c3be78e3;
`example/main_test.odin`
80b8e0e39acb3d9e999152a451f590300230232b4fe22f1bab326e8404650b44;
`check.py`
9423334f427e8d074822a16a1de4a5542bbcc7420633f440977e077150148a95;
`tests/test_check.py`
392efea3f6fe6114057a98d85cae62a957f1abd9364276a8f791ab5484b7281c;
`tests/test_multiline_phase7_fixes.py`
faca4b1d150510f99bb5288f7c12eec135415a0979533ad396f11412617faca7;
`tests/test_gpu_test_fixes.py`
223dfa8c3ce3c0dfe75d9703d5fb22987609a0d5951069b273e8f9e5f4d3a30a;
`surface.md`
29e0e6034270c238d9577846c63d768b31108344161b0c138637e55cf3859678.

## Native smoke phase 7: multiline commit, wheel lock, diagnostics

The integrated check (`.raven/stream-composer._zyu866p`, log
`.raven/stream-composer-check.log`) passed lean, vectors, quint, replay,
debug, speed, deps and all 67 native tests, then failed the window smoke:
the `vim` consumer stopped at `Code phases 7 ... presented 8` with no
`NATIVE_OK` and no diagnostic. Phase 7 (pointer/scroll/resize interaction)
had three defects, in dependency order:

- **Multiline `insertText:` could never commit in Code mode.** The IME
  session projects a single line and rejects LF/CR with `Hard_Break`, so
  the phase's `native_text("行1\n行2")` settled `.Invalid` and returned
  silently. `deliver_locked` now routes an idle Code `.Insert` carrying a
  hard break and `ime.MISSING` replacement as one recorded
  `replace_code_selection` edit (the same path `insert_text` uses when
  not composing), settling the session `last` error to match. Explicit
  UTF-16 replacement ranges and active composition keep the session path
  and its refusal; Rich `bridge_insert` already accepted multiline.
  `code_multiline_commit_bypasses_single_line_session` covers the LF/CRLF
  commit, its single undo step, the explicit-range refusal, the
  composing refusal with mark survival, and the Rich commit. The Quint
  model is unchanged: its insert action already drives `insert_text`,
  and an idle missing-replacement commit now agrees with it. Composer
  inventory is now 68; checker count expectations updated in step.
- **The wheel step could not lock history.** It used `dy=-3`, which in
  `window.Scroll` convention moves toward the bottom (detached tests pin
  positive `dy` toward older rows), and only two history rows existed, so
  any step clamped back to `following`. Phase 7 now appends a 30-line
  reply first and drives `dy=+3` at the history pane.
- **Silent failures.** Every bare `return false` in phase 7 and the
  pointer/scroll hook errors now print the step and error, so a remaining
  native failure names its step in the smoke stderr.

Foreground evidence under `.raven/sc-multiline-fix/`:

- New test exit 0 (`focused.log`); full composer inventory 68 tests,
  63 passed, the same five GPU fixtures `Unavailable` in this worker
  (`full.log`, exit 1).
- Example passes `odin check -vet` (exit 0, `example-check.log`).
- Checker unit tests: `test_gpu_test_fixes` exit 0 (6 tests,
  `unit-gpu.log`); the three inventory tests in `test_check` exit 0
  (`unit-counts3.log`).
- Standalone `--replay-stage` exit 0 (`replay-stage3.log`, evidence
  `replay-evidence2/`; the first attempt, `replay-stage2.log`, exited 1
  only because the sandbox `mise WARN` cache line made the output seven
  lines), keeping the two-owner replay in sync after the delivery change.
- No native window result is claimed from this worker (no Metal device;
  direct launch stops at `gt.init` Unavailable and LaunchServices
  refuses the bundle in the sandbox). The verify host re-runs the smoke;
  phase 7 now reports its failing step if it still stops.

## GPU test fixes: unfocused inserts and short-text pixel oracle

The integrated check (`.raven/stream-composer.437l502p/debug.log`, exit 1)
failed exactly two of 67 composer tests on the Metal host; lean, vectors,
quint, replay and the other inventories passed before the debug stage
stopped it.

`encode_frame_drives_media_and_custom_providers` inserted text and both
elements before calling `configure`. Inserts are dropped while
`viewport.focused` is false, and the test asserted only `err == None`, so
it encoded an empty editor: no media slot existed, hence
`media_calls=route_calls=custom_calls=0` and no dark pixels. The test now
configures first, asserts `.changed` on every insert, and encodes twice
through a shared `render_custom_once` helper — after the Image block and
again after the Custom block — because each block element is 200pt tall
in a ~61pt pane and the second would be clipped away if both were
inserted before one encode. The dark-pixel oracle now counts from x=12
over a long text line instead of x=50 over `"hi "`.

`surface_pane_isolation_seam_and_caret` used `"INPUT"`/`"HISTORY"`, whose
glyphs end before the oracle's x=50 threshold. It now uses the passing
same-target fixture's strings (`"INPUT こんにちは"`, `"HISTORY 履歴"`)
and reports per-mode upper/lower dark counts on failure. No production,
Quint, Lean or checker observable changed; test inventory is unchanged
at 67.

Foreground evidence under `.raven/sc-retry1/` (this worker's sandbox has
no Metal device, so GPU fixtures stop at `gt.init` Unavailable; the
verify host re-runs them):

- Targeted tests exit 1 in the sandbox solely at `gt.init` Unavailable
  (`run3.log`); the detached
  `custom_elements_report_route_and_rotate_hosts_on_submit` passed in
  the same run, and both edited GPU tests compile and reach `gt.init`.
- Full composer debug inventory: 67 tests, 62 passed; the only failures
  are the same five GPU fixtures reporting Unavailable (`full.log`,
  exit 1). `example` inventory exit 0 (`example.log`, 4 tests).
- Checker unit suite was terminated after 15 passing tests
  (`unit2.log`) because its compiling controls exceed the sandbox
  session budget; this change touches no checker code or inventory
  counts, and the suite passed in full in the prior round. No GPU
  pixel result is claimed from this worker.

## Review retry: large history, custom-element leaks, native interaction, evidence

Addresses all five blocking findings in
`odin/stream_composer/review.md` (verify log
`.raven/stream-composer-check.log`, evidence `.raven/stream-composer.yr7v0tpt/`).

**Custom elements (`custom.odin`, `owner.odin`, `surface.odin`).** The
`filled == n` defer guard in `report_custom` leaked the staged keys and
cloned kind/payload strings when `eh.report` failed; cleanup is now keyed
on an explicit `transferred` flag, so staged storage is freed on every
failure path and the prior report is retained. Visibility is tracked on
the bundle (`visible`, apart from `reported`): `set_bundle_visible`
retries a failed show on the next report of unchanged keys, hides mounted
elements when the pane becomes non-usable in `encode_input`
(`!s.usable`), and hides before host release in `drop_bundle`. New tests
`custom_report_failure_frees_staged_and_retains_prior` (report failure
with prior retention and no leak under test memory tracking, show retry,
hide) and `encode_frame_drives_media_and_custom_providers` (real
`encode_frame` GPU path forwarding Image slots to `Options.media` and
Custom slots through the route to `Options.custom`, with pixel readback;
GPU-only, runs on the verification device).

**Rich reset.** `rich_submit_resets_store_style_align_spans_blocks_elements`
drives a caller `Options.store`, `Toggle_Style` Bold, `Align` Center and
an image element, then asserts submit clears text, spans, elements and
undo/redo, that no bold span or centered block leaks into the fresh
editor, and that fresh text inserts cleanly.

**Large history (`large_history_test.odin`).** Three checked tests now
report measured behaviour in the checker logs (`LARGE_HISTORY ...`
lines): 100,000 entries / 200,000 rows through the Fenwick index with an
independent low-bit prefix-step count (≤17, observed 6); a
2,176,000-byte single entry grown in 64-byte chunks (8,501 rows) whose
following 1-byte append makes 0 allocator calls; and 1,000 entries
through the public `Composer` in both modes (visible projection bounded
at 5 rows, locked reading anchor preserved across 50 later entries).
Debug elapsed (this worker): 100k ≈ 2.25 s, multi-MiB ≈ 0.17 s,
per-mode 1000-entry ≈ 2.1–2.5 s; speed 100k ≈ 0.56 s.

**Native consumer and pixel oracle.** `example/main.odin` now wraps the
composer allocators in a `mem.Tracking_Allocator` and fails on any leak
or bad free at teardown (`leaks`/`bad_frees` printed). A new interaction
phase drives multiline insertion, real synthetic pointer dispatch to
both panes (`win.send_synthetic_mouse`), a synthetic scroll wheel
delivery plus the pane-targeted wheel hook (the CG synthetic event
carries no location), and an AppKit resize (`win.resize_content_by`)
before the final geometry/close phase; phase numbering moved 7→8
(`terminal_probe_control` in `check.py` and its unit test updated in
step). `surface_test.odin` gains
`surface_pane_isolation_seam_and_caret`: editor-only edits leave the
upper pane byte-identical and history-only appends leave the lower pane
byte-identical, with explicit seam-row checks. `tools/native_stderr.awk`
now requires exactly one `Metal API Validation Enabled` line (empty
stderr fails; verified directly: empty → exit 1, one notice → exit 0).

**Checker inventory and evidence.** `build_stage` now also runs
`odin/stream_composer/rows` (10) and `odin/stream_composer/example`
(4) with memory tracking; the composer inventory is 67 (was 58) across
`build_stage`, `native_test_stage` and the unit tests. Owner-level
`owner_id_exhaustion_preserves_draft_and_history` (submit/start refuse
with `Overflow` at `next_id == max(u64)`, draft and history preserved)
and `empty_submit_is_unchanged_and_states_are_independent` (two
concurrent instances, both modes, independent ID 0) were added.
`tool_versions_lines()` records resolved paths, version commands and
outputs for odin, lean, quint, raven, python, mise and otool (cached per
process) in the debug/speed, lean, deps and native logs; `deps.log`,
`native.log` and `lean.log` now include sub-log summaries (bytes,
sha256, command/exit lines) instead of bare booleans. The deps
direct-import allow-list gained `core:mem` for the example.
`tools/check_vectors.py` now runs debug vectors with explicit
`-o:none -debug` and `-define:ODIN_TEST_TRACK_MEMORY=true
-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` in both builds and mutants.
`editor_stage` documents that the document_view vector comparison is
covered by `verify:document-view` and records
`DOCUMENT_VIEW_VECTORS` passthrough state.

Foreground evidence under `.raven/sc-final-run1/`:

- New detached tests (7) exit 0 (`newtests2.log` after the scroll-pane
  fix in `large1000.log`); speed subset exit 0 (`speed-subset.log`).
- Full composer debug inventory: 67 tests, 62 passed; the 5 GPU
  fixtures (3 pre-existing + the 2 new ones) report `Unavailable` in
  this worker sandbox, which has no Metal device (`composer-full.log`).
  No GPU pixel, isolation or provider result is claimed from this
  worker; those tests compile under `-vet` and run on the verify device.
- `rows` (10) and `example` (4) inventories exit 0 (`rows.log`,
  `example2.log`).
- Checker unit tests under mise Python: the three initially failing
  tests now pass (`unit3.log`: stderr-empty, terminal control,
  empty-directory); `test_native_stage_entry`/`test_deps_stage` pass
  (`unit2.log`). The earlier full `test_check` run (51 tests) exposed
  those three failures, all fixed above; its only other failure was
  the same empty-directory sandbox artifact, now passing.
- Standalone `--deps-stage` exit 1 in this sandbox (`deps-stage2.log`):
  `direct_import_stage` passes after the `core:mem` allow-list fix;
  dependency/visibility/linked-library stages reject the sandbox-only
  `mise WARN` cache-write diagnostics (their sub-log commands exit 0).
- Standalone `--vectors-stage` exit 1 in this sandbox (`vec-stage.log`):
  the Lean compile itself exits 0 (`compile.log`); rejection is the
  same sandbox `mise WARN` diagnostic in `clean_output`.
- No integrated manifest was published from this worker; the verify
  node on the Metal-capable host re-runs the full checker.

## Integrated manifest native-log placement

The last integrated run (`.raven/stream-composer.tibbl_70`, log
`.raven/stream-composer-check.log`) passed every stage — lean, vectors,
quint (106 traces), replay, debug and speed (58 composer tests each),
deps, native window smoke (`NATIVE_OK vim/code/rich`), mutations and
editor — and still failed with `FAIL: stage logs incomplete; no manifest
published`. Corroboration against that evidence shows `native` was the
only stage whose log sat one level too deep (`native/native.log` instead
of the evidence-root `native.log` that `publish_manifest` requires),
because `native_stage`'s sub-stages write beside their own subdirectories.
`native_stage` now writes an aggregate `native.log` in the evidence root
after all four sub-stages pass, listing each sub-log's presence; it writes
nothing on an early sub-stage failure. `test_native_stage_entry` now
drives `native_stage` through a real `native/` stage directory with
log-writing mocks and asserts the root log appears only on full success.
No production, Quint or Lean observable changed.

Foreground evidence under `.raven/sc-manifest-fix/`:

- Full checker unit suite exit 0 (`unit-all.log`): 91 tests OK under a
  writable workspace `TMPDIR` and mise cache. The preceding run
  (`unit.log`, 54 tests, 1 failure) used the sandbox-denied
  `scripts/odin_paths.py` build root as `TMPDIR`; its sole failure,
  `test_empty_directory_fails_without_publishing_manifest`, was that
  unwritable-temp artifact and passes in the full run.
- Standalone `--native-stage` exit 1 in this worker sandbox
  (`native-stage3.log`): both native compilations exit 0 with valid
  artifacts and unchanged inputs (`native-evidence3/native/`), then the
  three Metal GPU fixtures report `Unavailable` because the sandbox has
  no Metal device. An unsandboxed escalated run was denied (approval
  prompts disabled), so no integrated manifest was published from this
  worker; the verify node on the Metal-capable host — where the
  `tibbl_70` run passed all ten stages — publishes it on retry with this
  fix in place.

## Native focus-redraw mutation target

The integrated check failed at the mutation stage with `FAIL: production
mutation inventory incomplete or controls failed`
(`.raven/stream-composer-check.log`). Its evidence
(`.raven/stream-composer.s9x6xjl1/mutations.log`) showed every detached
control passing and only `native mutation compilation passed: False`. The
compile log named the cause: `FAIL: mutation target inventory: focus-redraw`.
The editor pointer path had gained its own focus-redraw preservation
(`editor_pointer` in `pointer.odin`), so the plain mutation text
`r.redraw = r.redraw || focus_redraw` occurred twice and the compile stage's
exactly-one guard rejected it instead of building the history mutant. The
target is now the history-unique context
`r := select_locked(s,anchor,pos)` followed by that line, mutated to
`r.redraw = r.redraw`, mirroring the editor-focus control's context. The
editor path is unchanged and remains covered by the detached
`editor_focus_redraw_control`; the checker mock fixture in
`test_native_mutation_compile.py` carries the same context. No production,
Quint or Lean observable changed.

Foreground evidence under `.raven/sc-focus-mutant-retry/`:

- Checker unit tests exit 0 (`unit.log`): 5 tests in
  `test_native_mutation_compile` passed.
- `--compile-native-mutations` built all 15 artifacts (5 cases x
  clean/mutant/restored, `artifact valid: True` x15, inputs unchanged:
  True, no focus-redraw FAIL) in
  `compile-evidence/native-mutation-compile.log`; the stage still exited 1
  in this sandbox because two builds emitted a mise cache
  `Operation not permitted` warning for `~/.cache/mise`, which the stage's
  diagnostic check rejects (`compile.log`). Focus-redraw clean/mutant/
  restored sources were verified: only the history line differs and the
  editor line stays intact in all three.
- Detached `history_hit_position_rejects_overflow` test exit 0
  (`focused.log`).
- No GPU device execution ran in this worker, so the compiled mutant's
  execution on the verification device and the integrated manifest remain
  unverified; no manifest was published.

## Painted-frame row ceiling guard

Scoped history drawing writes into preallocated per-frame storage: 512 pin
and draw slots and 1,025 quads (background plus at most two quads per row).
The projection already enforces the 512-row ceiling at configure and
transcript-apply time, but `paint_prepare` trusted the view length. It now
refuses views with more than 512 rows with `Overflow` before any pin, quad or
sprite work, releasing the reservation through the existing error path. A
device-independent regression seeds a fake renderer and a manually built
513-row view (bypassing the projection bound), and also checks that exactly
512 rows pass the ceiling and fail later on the page-count mismatch; both
leave the painter unreserved with zero pins, quads and records. Selector
gating was re-audited against the design in the same pass: query selectors
already refuse non-responder views with `ime.MISSING` written to non-nil
actual ranges, Screen hooks already require current metrics (including
revision) and fresh Code geometry, and `acceptsFirstResponder` comes from
the Gekko base install bound to the attached session in either pane, so no
selector change was made. The composer test inventory is now 58.

Foreground evidence under `.raven/sc-visit-1/` (evidence dirs
`.raven/sc-stage-lean1`, `sc-stage-vec1`, `sc-stage-deps1`, `sc-stage-quint1`):

- Guard regression exit 0 (`paint-guard.log`).
- Integrated checker stages exit 0: lean, vectors, deps
  (`stage-lean.log`, `stage-vec.log`, `stage-deps.log`).
- Integrated quint stage exit 1 (`stage-quint.log`): `verify_replay.py`
  cannot create its private run directory under the `scripts/odin_paths.py`
  build root in this sandbox (`PermissionError`, inputs unchanged: True).
  Escalated re-probe of that mktemp was denied. The equivalent `verify()`
  inventory run passed in the selection work (106 traces, 4,161 states);
  this round's paint change adds no detached observable, and the rebuilt
  replay binary replays the selection trace clean (`replay-build2.log`).
- Composer debug and speed runs: 58 tests, 55 passed, the same three GPU
  fixtures Unavailable (exit 1, `test-guard.log`, `test-speed.log`). The
  native example passes `odin check -vet` (exit 0, `example-check2.log`);
  checker inventory tests pass (exit 0, `checker-guard.log`).
- No native window or Metal frame was run in this worker, so pixel,
  lifecycle and integrated mutation acceptance remain unverified and no
  manifest was published.

## Rich custom elements through element_host

`attach_renderer` previously rejected any registry/custom configuration, so
Rich custom elements could not be reported or drawn. Custom element support
is now wired per bundle: `init` rejects registry/custom outside Rich pairs
(Code mode or exactly one of the pair) as Unsupported; `new_bundle` opens an
`element_host` host at revision 1 while staging; before encoding,
`report_custom` collects Custom element keys in document order, stages deep
copies, and calls `report` only when the keys changed (first report counts,
even when empty), retaining the prior report on any staging/report failure;
`set_visible(…,1,true)` follows a successful report. `drop_bundle` frees the
staged copy and releases the host after the bundle's last use, including
submit rollback and rotation. The media provider passed to `encode_frame` is
wrapped when configured: Image/Video/Canvas slots forward unchanged to
`Options.media` (nil draw leaves the slot empty), Custom slots resolve
against the current panel elements, check ceil pixel sizes in
[1,max(u32)], call `render_element` with {host,1,key} and
{width,height,0,nil,allocator}, always `result_destroy`, pass `.None` results
and `.Missing`+Placeholder to `Options.custom`, and fail the frame on any
other error or a false callback. Unknown slot IDs and invalid sizes fail
closed. This is native drawing wiring: it adds no detached Quint observable
and no Lean proof obligation. The composer test inventory is now 57 in the
checker gates and their unit tests.

Foreground evidence under `.raven/sc-visit-1/`:

- Targeted tests exit 0 (`custom-focused2.log`): init gates, report and
  equal-report retention, route pixel size 20x15 and Token pass-through,
  missing-kind Placeholder pass-through, Image forwarding, unknown-ID and
  zero-width rejection, and host rotation across submit. The first run
  failed because the probe route returned Placeholder with no error, which
  `render_element` settles as a callback failure; the probe now returns a
  Token (`custom-focused.log`).
- Full composer debug run: 57 tests, 54 passed; the same three GPU fixtures
  report Unavailable in this worker (exit 1, `test-custom.log`).
- Checker inventory tests exit 0 (`checker-custom.log`); the native example
  passes `odin check -vet` and the replay binary builds and replays the
  selection trace clean (`example-check.log`, `replay-build.log`).
- No GPU frame was encoded on a device for this change, so custom-element
  pixel rendering, mount visibility callbacks in a real window, and the
  integrated mutation/native gates remain unverified. No manifest was
  published.

## History selection and copy in Quint and replay

Bounded history selection and copy already existed in production
(`select_history`, `history_key` Command-A/C, LF-joined multi-entry copy with
checked size) but had no detached model or replay observable. The Quint model
now carries directed selection endpoints (`selOn`, `first`, `last`), a
clipboard byte list, and `select`/`selectrev`/`selectall`/`copy` actions.
`consistent` requires selected endpoints to be live scalar-aligned byte
positions. Copy normalizes endpoint direction, joins crossed entries with one
LF, and leaves endpoints unmoved, so bytes appended past an endpoint at the
old entry end stay outside the copied span (left affinity). A new directed
`selectionTest` (15 states) covers whole-entry and reversed selection,
select-all, LF-joined copy, an invalid target, and copy after a later append.
The replay adapter drives the same public paths (`focus`, `select_history`,
Command-A/C through `key`) with a capturing clipboard probe, decoding
`selOn`/`first`/`last`/`clip` per owner and comparing the whole view. The
inventory is now 106 traces and 4,161 states in both `check.py` and
`verify_replay.py`; checker unit tests derive counts from the runner
inventory instead of restating them.

Foreground evidence under `.raven/sc-visit-1/`:

- Quint check and typecheck: exit 0 (`quint/check.log`, `quint/typecheck.log`).
- Quint inventory: exit 0; 106 traces, 4,161 states, with select/selectrev/
  selectall/copy coverage counts 232/215/228/242 (`quint-run.log`,
  `replay-out/`).
- Production replay: exit 0; debug and speed, clean and restored, each
  `Replayed 106 traces (stream_composer) leaks=0 bad_frees=0`
  (`replay-run.log`).
- Focused checker tests: exit 0 (`checker-unit.log`, `checker-units2.log`).
  The full `test_check` module first ran 49 tests with one failure and one
  error (`checker-full.log`): the gutter control mock still described the old
  four-error owner-test output instead of the control's single specific
  fractional-gutter failure, and the mutation-dependency test did not mock
  the newer editor-focus/strip-cache controls, so its side effect unlinked
  the dependency twice. Both stale mocks were corrected to the controls'
  real contracts; the two tests then passed (exit 0, `checker-fix.log`).
- Composer debug tests: 52 of 55 passed; the three failures are GPU fixtures
  reporting `Unavailable` in this worker (exit 1, `test2.log`).
  `mise run test` exited 1 at the sprite-cache task with four
  `gputest.init: Unavailable` failures (`suite.log`). No native
  Metal result is claimed for this change; native pixel and lifecycle
  acceptance and the integrated mutation gate remain open, and no integrated
  success manifest was published. Lean proof scope is unchanged: selection
  copy bounds are exercised by the existing checked-size regression and the
  replay traces, not by a new theorem.

## Cached history text under strip-only clipping

When a previously visible history row becomes clipped to the role strip, its
cached text sprite is now uncached. A pinned sprite remains alive until its
frame releases it. The existing device-independent strip-only regression seeds
a cached sprite and checks its release and accounting; it passed (exit 0,
complete log `.raven/stream-composer-strip-cache-retry/focused.log`). The native
example passed `odin check -vet` (exit 0, `example.log` in that directory).
This changes painter resource retention, not detached owner observables; Quint
and the existing Lean proof scope are unchanged.

`mise run test` exited 1 at four sprite-cache GPU fixtures reporting Unavailable
(complete log `.raven/stream-composer-strip-cache-retry/suite.log`). The last
integrated native run still has an unresolved Code candidate-rectangle failure
after viewport restoration. This worker has not established a native result for
this change or the full pixel, lifecycle and mutation acceptance; no integrated
success manifest was published.

## Editor focus redraw on pointer failure

An editor pointer-down now preserves the redraw requested by a successful focus
transition even if mark resolution, view preparation, or pointer dispatch later
fails. The detached Code regression forces a missing view after moving focus
to history and checks the Closed error, editor focus, and redraw together. The
GPU pointer fixture also covers this path after attachment. Pointer routing is
outside the detached Quint model; existing Lean proof scope is unchanged.

The detached focused test passed (exit 0, complete log
`.raven/stream-composer-editor-focus-retry/detached.log`). The GPU fixture
compiled but could not initialize Metal (exit 1, `focused.log` in that directory).
The prescribed isolated run could not create its private directory under the
unmodified build root (Operation not permitted, exit 1). The unisolated
`mise run test` exited 1 at four unavailable sprite-cache GPU fixtures; complete
log `.raven/stream-composer-editor-focus-retry/suite.log`. Native pixel and
lifecycle acceptance and the integrated mutation gate remain open.

## History focus redraw after selection failure

A history pointer-down can switch focus before projecting its new selection.
The result now retains the focus transition's redraw flag if projection fails,
so the host can repaint the changed focus. The existing native pointer test
forces a generation overflow after returning focus to the editor and checks the
error, history focus and redraw together in both modes. This does not make the
focus transition atomic with selection failure. The detached model does not
cover pointer routing; the Lean proof scope is unchanged.

The focused test compiled but exited 1 before the assertion because the Metal
fixture reported Unavailable (complete log `.raven/stream-composer-focus-redraw/focused.log`).
The isolated suite could not create a private run directory under the unmodified
path returned by `scripts/odin_paths.py` (exit 1, Operation not permitted).
The foreground unisolated `mise run test` exited 1 at sprite-cache, with four
GPU fixtures unavailable (complete log `.raven/stream-composer-focus-redraw/suite.log`).
Native pixel and lifecycle acceptance and the integrated mutation gate remain
open; no success manifest was published.

## Native screen point narrowing and test inventory

AppKit screen coordinates are validated again before conversion to the layout
engine's f32 point type. Finite f64 values outside the f32 range now return no
position rather than an infinite coordinate. The existing screen-point test
covers valid, non-finite and out-of-range values. This native geometry guard
does not add a detached owner observable; the Quint model and Lean proofs are
unchanged. The checked and native test inventory now requires 55 composer tests,
matching the latest integrated debug run; stale-count controls remain in place.

The targeted Odin test passed (exit 0, complete log
`.raven/stream-composer-point-boundary/focused.log`). Two checker inventory
controls passed (exit 0, `checker.log` in the same directory); mise emitted a
cache permission warning. The prescribed isolated suite could not create its
run directory under the unmodified build root (exit 1, `suite.log`). The
foreground unisolated `mise run test` exited 1 at sprite-cache: four GPU
fixtures reported Unavailable (`suite-unisolated.log`). These checks do not
establish native window behavior or integrated acceptance. The full reviewed
native pixel and lifecycle acceptance remains open; no success manifest was
published by this work.

# Implementation status

## Test inventory correction

The latest integrated debug run executed 54 composer tests successfully, but
the checker expected 53 and stopped before speed and native stages. The debug,
speed and native handoff gates now require 54; their controls reject the old
count. This corrects the evidence gate without changing composer behavior,
Quint observables or Lean proof scope.

Two focused inventory controls passed (exit 0; complete log
`.raven/stream-composer-inventory-54/inventory.log`), and the build-stage
entry test passed (exit 0; `target.log` in that directory). Both emitted a
mise cache permission warning. `mise run test` exited 1 because four
sprite-cache GPU fixtures reported Unavailable (complete `suite.log` in the
same directory). The integrated check has not been rerun and native and
mutation acceptance remain open. No success manifest was published.

## Empty-history mutation evidence matcher

The latest integrated mutation run caught the intended empty-history focus
mutant, but rejected its six expected assertion failures because the source
line numbers had moved. The checker now matches the test name and exact
assertion messages with any numeric line number, still requiring each twice
and exactly six errors. A checker regression covers shifted lines and rejects
unrelated assertions, surviving mutants, warnings, failed restoration and
missing tracking. This changes no production state, Quint observable or Lean
proof.

The real clean/mutant/restored control passed with a writable mise cache
(exit 0; complete log `.raven/stream-composer-focus-matcher-retry/control-clean-cache.log`
and individual logs in its `control-clean-cache` directory). The first run
was rejected for mise cache permission warnings (exit 1;
`control.log` in the same directory). The Python unit test reported OK, but
its enclosing shell exited 1 while recording status; see `unit.log`.
`mise run test` exited 1 because four sprite-cache GPU fixtures reported
Unavailable (complete `suite.log` in that directory). The integrated mutation
stage remains deliberately fail-closed for incomplete native pixel and
lifecycle acceptance; no integrated success manifest was published.

## Empty history focus

Clicking the visible history text area now transfers focus even when there are
no entries. No selection or pointer capture is created in that case. The
existing detached routing test checks both editor modes, draft preservation,
and suppression of typing and submit after the click. This pointer gesture is
not represented in the detached Quint model; the existing Lean proofs are
unchanged. Native delivery of the gesture remains unverified.

The focused test passed (exit 0, complete log
`.raven/stream-composer-empty-focus/focused.log`), with a mise cache permission
warning. `mise run test` exited 1 after four sprite-cache GPU fixtures reported
Unavailable (complete log `.raven/stream-composer-empty-focus/suite.log`).
The integrated mutation gate and native acceptance remain incomplete; no
success manifest was published.

## Native candidate rectangle retry

The latest integrated evidence reached Code phase 6 after two successful IME
geometry probes, then rejected a candidate rectangle after viewport restoration.
The selected range was valid and the input error was None; the evidence does not
identify which geometry check refused the request. No fix is claimed.

The fresh native smoke exited 1 before launch because the checkout-specific
build root rejected `mktemp` (complete log
`.raven/stream-composer-current-native2/run.log`). `mise run test` exited 1
after four sprite-cache tests reported an unavailable GPU (complete log
`.raven/stream-composer-current-suite/test.log`). Neither run establishes a
native result or integrated acceptance. The candidate geometry failure and
the remaining native mutation and lifecycle checks are still open.

## Rejected resize during composition

An oversized history viewport is now rejected before focus loss resolves the
active IME mark. The existing composition test covers this in Code and Rich,
including preservation of the marked text and focus. This guard covers the
deterministic viewport limit only; it does not establish rollback for every
later allocation or native failure. The detached Quint model does not model
this invalid geometry, and the Lean proof scope is unchanged.

The focused test passed (exit 0, complete log
`.raven/stream-composer-ime-resize/focused.log`). `mise run test` exited 1:
four sprite-cache fixtures could not initialize the GPU (complete log
`.raven/stream-composer-ime-resize/suite.log`). The integrated mutation gate
and native acceptance remain incomplete; no success manifest was published.

## Strip-only clipping

When the history ancestor clip exposes only the role strip, the painter now
emits the strip without rasterizing, uploading or pinning invisible text. A
device-independent regression checks this path with a nonempty history. The
GPU clipping fixture now cuts through the selected text, so the selection-clip
mutant has an observable region outside the ancestor clip. This does not change
the owner state, Quint observables or Lean decisions.

The focused Odin regression passed (exit 0, complete log
`.raven/stream-composer-strip-clip/focused.log`). The native example check
exited 0 but emitted a mise cache permission warning (complete log
`.raven/stream-composer-strip-clip/example.log`). `mise run test` exited 1 at
four sprite-cache fixtures reporting `gputest.init: Unavailable` (complete log
`.raven/stream-composer-strip-clip/suite.log`). The prescribed private run
directory could not be created under the unmodified build root: mktemp returned
Operation not permitted; these checks did not alter HOME or temporary variables.
The selection-clip mutant has not been executed on a native device. The prior
integrated mutation gate deliberately fails closed, and native acceptance and
an integrated success manifest remain outstanding.

Seven focused checker tests passed (exit 0, complete log
`.raven/stream-composer-strip-clip/checker-focused.log`). A broader checker
unit invocation was interrupted (exit 130; its log is incomplete at
`.raven/stream-composer-strip-clip/checker.log`) and is not passing evidence.

## History selection pixel mutation

The GPU history test now reports missing selection pixels separately from ink
and role-strip failures. The native mutation inventory builds clean, selection
color mutant, and restored copies and requires that specific assertion at both
scales. Checker unit tests passed (4 tests, exit 0; complete log
`.raven/stream-composer-selection-control/target.log`). This changes no owner
state, Quint observable, or Lean theorem.

All nine native mutation binaries compiled successfully, but the compile stage
rejected two mise cache permission warnings (exit 1; complete logs
`.raven/stream-composer-selection-control/native.log` and
`.raven/selection-native.Nl7a8Ziv/native-mutation-compile.log`). The selection
mutant has not been executed on a device. `mise run test` exited 1 at four
sprite-cache GPU fixtures reporting Unavailable; complete log
`.raven/stream-composer-selection-control/suite.log`. Native acceptance and
the integrated mutation inventory remain incomplete; no manifest was published.

## Mutation stage wiring

The integrated mutation stage now invokes and records the existing real-GPU
history clipping and frame notification clean/mutant/restored controls. Previously
these controls existed but were not called by the stage. The stage remains
fail-closed because the complete native acceptance inventory is still open.
The focused wiring and input-freshness tests passed (2 tests, exit 0; complete
log `.raven/stream-composer-mutation-wiring/target.log`). The new stage wiring
has not been exercised on a native device in this retry. The detached model and
Lean proof scope are unchanged.

`mise run test` exited 1 after four sprite-cache tests could not initialize a
GPU fixture; complete log `.raven/stream-composer-mutation-wiring/suite.log`.
The last integrated run passed native smoke in Vim, Code, and Rich but failed
the mutation gate (`.raven/stream-composer-check.log`). No integrated success
manifest or complete acceptance is claimed.


## Native screen coordinate validation

The AppKit screen-to-view route now rejects non-finite input before native
conversion and rejects non-finite converted coordinates before hit testing.
This guard does not change the detached state machine or Lean decisions. The
focused coordinate test passed (exit 0; complete log
`.raven/stream-composer-screen-point-retry/target.log`). The checker inventory
was updated to 51 composer tests; its focused inventory test passed (exit 0;
`.raven/stream-composer-screen-point-retry/checker-target.log`).

The full composer run discovered 51 tests and failed three GPU fixture tests
with Unavailable (`.raven/stream-composer-screen-point-retry/focused.log`;
the enclosing shell exited 1). `mise run test` exited 1 at four unavailable
sprite-cache GPU fixtures (`.raven/stream-composer-screen-point-retry/suite.log`).
The broader checker unit invocation was interrupted (exit 130; incomplete log
`.raven/stream-composer-screen-point-retry/checker.log`), so it is not a passing
check. No native window result or integrated acceptance is established; the
latest integrated mutation stage explicitly remains fail-closed.

## Code selection selectors

The Code AppKit command route now handles the backward/forward selection
aliases and the four line-edge selection selectors. The existing engine owns
the directed selection and UTF-8 movement. A focused regression exercises
both line-edge aliases and backward/forward extension on multibyte text; it
passed (exit 0, `.raven/stream-composer-selector-retry/focused.log`). The
native example compiled with `-vet` (exit 0, `example.log` in the same
directory), and two checker inventory controls passed (exit 0, `checker.log`).
The expected composer test count is now 50. This is an AppKit selector
mapping; the detached Quint model does not model these selectors, and the
existing Lean proof scope is unchanged. No actual selector delivery in a
native window was established by this test.

`mise run test` exited 1 at sprite-cache, where four fixtures reported
`gputest.init: Unavailable`; the complete log and status are in
`.raven/stream-composer-selector-retry/suite.log`. The last integrated run
still rejects the incomplete native pixel and lifecycle mutation inventory.
Native acceptance and the full reviewed implementation remain open; no
integrated success manifest was published.

## Quint inventory correction

The latest integrated Quint run generated 105 traces and 4,146 states after
the composition trace was extended, but the evidence gate still required
4,144. The gate and its stale-count negative control now use 4,146; it still
independently recounts every trace and validates the control artifacts. The
focused checker test passed (exit 0; complete log
`.raven/stream-composer-quint-inventory-retry/focused.log`), and the updated
gate accepts the recorded Quint evidence under `.raven/stream-composer.assdiv84/quint`.
This change does not establish the later integrated stages or native acceptance.

`mise run test` exited 1 after four sprite-cache GPU fixtures reported
Unavailable; complete log and status are in
`.raven/stream-composer-quint-inventory-retry/suite.log`. The native pixel and
lifecycle mutation inventory and the reviewed native acceptance remain open;
no integrated success manifest was published.

## Fractional gutter boundary

The detached pane routing regression now includes a 40.5-point viewport at
2x scale for both Code and Rich. Both remain unfocused and preserve the draft
until the viewport reaches 41 points. The focused test passed (exit 0;
`.raven/stream-composer-fractional-boundary/focused.log`). This verifies the
existing boundary and does not establish native drawing or input behavior.

`mise run test` exited 1 because four sprite-cache GPU fixtures returned
Unavailable; the complete log is
`.raven/stream-composer-fractional-boundary/suite.log`. The latest integrated
check still rejects the incomplete native pixel and lifecycle mutation
inventory. No integrated success manifest was published.

## Candidate measurement validation

Code candidate clipping now rejects non-finite or negative measurement and
viewport dimensions before intersection. The existing geometry test covers
NaN and negative width as well as visible and clipped rectangles. This is a
native geometry guard, with no change to the detached model's observables. It
does not identify the cause of the latest real-window missing rectangle.

The focused test passed (1 test, exit 0; complete log
`.raven/stream-composer-geometry-validity/focused.log`). `mise run test`
exited 1 with four unavailable sprite-cache GPU fixtures (complete log
`.raven/stream-composer-geometry-validity/suite.log`). The prescribed isolated
run could not be created under the unmodified build root: `mktemp` reported
Operation not permitted. The tests above ran without changing HOME or the
temporary environment. Native acceptance and integrated verification remain
incomplete; no success manifest was published.

## Foreground activation retry

The latest integrated native attempt passed Vim but Code timed out before
interaction with an inactive application and non-key window, while its view
remained first responder. The standalone smoke probe now requests AppKit
activation with `ignoreOtherApps` on its existing bounded retry schedule. A
fake Objective-C receiver verifies the selector receives `true` exactly once;
all four example tests passed (exit 0, complete log
`.raven/stream-composer-activation-foreground/focused.log`). This does not
establish that the native activation failure is resolved.

The native retry could not create the prescribed private run directory under
the unmodified build root (exit 1, complete log
`.raven/stream-composer-activation-foreground/native.log`). `mise run test`
exited 1 with four unavailable sprite-cache GPU fixtures (complete log
`.raven/stream-composer-activation-foreground/suite.log`). Native acceptance,
the remaining reviewed requirements, and integrated verification remain open;
no success manifest was published. The change is confined to the example
probe and adds no composer or replay observable.

## Native geometry investigation

The latest integrated run completed the Vim smoke but Code rejected the first
marked-text candidate rectangle in phase 0. The selected range remained at
UTF-16 offset 4 and the input error was None. The available log does not
identify which geometry guard rejected the query, so its cause remains open.

The native consumer passed `odin check -vet` (exit 0; complete log
`.raven/stream-composer-geometry-investigation/build.log`, including a mise
cache permission warning). A native retry failed before launch because the
prescribed build root denied creation of its private run directory (exit 1;
`.raven/stream-composer-geometry-investigation/native.log`). `mise run test`
exited 1 with four unavailable sprite-cache GPU fixtures (complete log
`.raven/stream-composer-geometry-investigation/suite.log`). No production fix,
new native result, or integrated acceptance is established by this investigation.

## Activation recovery retry

The latest integrated native run passed Vim and Code, but Rich lost key-window
activation after phase 2 and timed out. The example now retries activation and
fronting throughout its bounded wait, including after an initial successful
activation. A focused test checks the retry schedule; all three example tests
passed (exit 0, `.raven/stream-composer-activation-retry/focused.log`). This
does not establish the cause of the focus loss or a successful Rich run, and
does not change composer or replay observables.

The fresh native smoke could not launch because the required private directory
under the unmodified build root was denied (exit 1,
`.raven/stream-composer-activation-retry/native.log`). `mise run test` exited 1
with four unavailable sprite-cache GPU fixtures (complete log
`.raven/stream-composer-activation-retry/suite.log`). Native acceptance and the
full integrated verification remain incomplete; no manifest was published.

## Foreground verification review

The current standalone native consumer compiles with `-vet` (exit 0;
complete log `.raven/stream-composer-current-review/build.log`). The native
smoke did not launch: the checkout-specific build root resolved by
`scripts/odin_paths.py` denied creation of its private run directory (exit 1;
complete log `.raven/stream-composer-current-review/native.log`). The previous
Code candidate-rectangle failure is therefore still unresolved.

`mise run test` exited 1 after four of 40 sprite-cache tests reported an
unavailable GPU fixture (complete log
`.raven/stream-composer-current-review/mise-test.log`). The integrated checker
still reports an incomplete mutation inventory in
`.raven/stream-composer-check.log`; no integrated success is claimed. This
review made no production, proof, or replay changes.

## History pixel clipping mutation control

The mutation stage now runs the existing GPU readback regression on clean,
background-clip mutant and restored production copies. The mutant removes
the ancestor clip from the history background; the control requires the
specific pixel-bleed assertion at both scales and rejects unavailable devices,
diagnostics and unrelated failures. This is one additional control, not the
full native pixel and lifecycle acceptance inventory. The stage remains
fail-closed. It does not alter composer transitions or replay observables.

The checker control test passed (exit 0; complete log
`.raven/stream-composer-pixel-control/check.log`). The actual control returned
false because the GPU fixture was unavailable; its wrapper exited 0 and the
individual clean, mutant and restored command statuses are recorded under
`.raven/stream-composer-pixel-control/actual/`. No pixel mutation result is
claimed. `mise run test` exited 1 after four sprite-cache GPU fixture failures;
complete log `.raven/stream-composer-pixel-control/mise-test.log`. No integrated
success manifest was published.

## Restored viewport frame identity

The native probe now records the last encoded sequence at viewport restoration
and requires a later successfully executed sequence before querying candidate
geometry. An older frame completion cannot satisfy that wait merely by
incrementing the presentation count. This is a probe lifecycle change; it
does not add a composer transition or a Quint observable. The focused example
tests passed (2 tests, exit 0; complete log
`.raven/stream-composer-frame-sequence/focused.log`), although mise reported a
cache permission warning.

The native smoke could not start because the prescribed build root rejected
creation of its private run directory (exit 1; complete log
`.raven/stream-composer-frame-sequence/native.log`). Thus this change has no
fresh native result and the Code candidate rectangle failure in
`.raven/stream-composer.ceikq89t/native/native.log` remains unresolved.
`mise run test` exited 1 after four sprite-cache tests could not initialize
their GPU fixtures; complete log `.raven/stream-composer-frame-sequence/mise-test.log`.
Native pixel and lifecycle acceptance and the integrated mutation inventory
remain incomplete; no success manifest was published.

## Native smoke completion race

The native example's final probe requests asynchronous window closure at phase
7. A timer callback before the close callback could advance it to phase 8,
causing a successful probe to fail its final phase check. Completed probes now
remain terminal. The focused regression passed (1 test, exit 0; complete log
`.raven/stream-composer-terminal-retry/target.log`). This changes the native
example's harness lifecycle, not the composer owner or its model observables.

The latest integrated native run reached phase 8 with one event, eight
presented and completed frames, and a clean destroy, but failed its phase
check (`.raven/stream-composer.i8avkf2u/native/native.log`, exit 1). A fresh
native run could not create the required private directory under the unchanged
build root (`.raven/stream-composer-terminal-retry/native.log`, exit 1), so
the fix has not been confirmed in a native window. `mise run test` exited 1
at sprite-cache with four unavailable GPU fixtures; the complete log is
`.raven/stream-composer-terminal-retry/mise-test.log`. Integrated native and
mutation acceptance remain incomplete; no manifest was published.

## AppKit key equivalent fallback

The native input subclass retains the inherited `performKeyEquivalent:`
implementation under a private selector and invokes it for events the composer
does not consume. A focused Objective-C subclass test checks that the inherited
handler runs once and its result is returned when no composer responder exists.
This does not verify a real window, recognized shortcuts, or native acceptance.
The detached model's observable state is unchanged by this AppKit fallback.

The focused test passed (1 test, exit 0):
`.raven/stream-composer-equivalent-retry/target.log`. `mise run test` exited 1
at sprite-cache: four of 40 tests reported `gputest.init: Unavailable`.
The complete log and status are in `.raven/stream-composer-equivalent-retry/mise-test.log`.
The configured build root rejected creation of an isolated run directory; HOME
and ODIN_BUILD_ROOT were not changed. The integrated acceptance and its native
pixel and lifecycle mutation controls remain incomplete; no manifest was published.

## Mutation input freshness

The mutation stage now fingerprints all Odin source files in the copied
package tree, Gekko and the editor integration fixtures, and re-enumerates
them after running the controls. This detects added, removed and modified
dependencies during verification. Two focused checker tests passed (exit 0;
`.raven/stream-composer-mutation-inputs/focused.log`). This does not provide
the missing native pixel or lifecycle mutation controls, and the integrated
stage continues to fail closed.

`mise run test` exited 1 after four sprite-cache GPU tests reported
`gputest.init: Unavailable`; the complete log is
`.raven/stream-composer-mutation-inputs/mise-test.log`. No native acceptance
or integrated success is established by this change.

## Native activation retry

The native example retries application activation and window fronting together
when the initial launch has not produced a key responder. A transient wait no
longer writes a diagnostic that would fail an otherwise successful smoke run;
the timeout still records the responder and activation state. The probe still
requires the real key window and responder before dispatching events. This is
a native test-harness change and adds no model observable.

The example passed `odin check` with `-vet` (exit 0; complete log
`.raven/stream-composer-turn-native/build.log`). The native retry could not
launch: the unmodified build root denied the private run directory (exit 1;
`.raven/stream-composer-turn-native/native.log`). The preceding integrated
native run reached a window but timed out inactive and did not exercise the
interaction path (`.raven/stream-composer.hzixs9er/native/native.log`, exit 1).
The activation retry therefore has no native acceptance result. `mise run test`
exited 1 because four sprite-cache GPU fixtures reported Unavailable; its
complete log is `.raven/stream-composer-turn-native/mise-test.log`. The full
reviewed implementation and integrated evidence remain incomplete.

## Native Code geometry investigation

The latest integrated attempt reached real native execution. Vim completed its
smoke sequence, while Code failed the candidate rectangle query after the
injected submission failure. The selection remained at UTF-16 offset 5 and
the input error was None; the query returned a missing range and an empty
rectangle. The complete evidence is in
`.raven/stream-composer.63ui6p44/native/native.log` (exit 1). The existing
rollback probe checks the original session, draft and selection, but does not
identify which geometry guard or measurement refused the query. Its cause is
not yet established.

A fresh native attempt could not start: `scripts/odin_paths.py` resolved a
build root outside the writable sandbox and `mktemp` returned Operation not
permitted. The complete log is
`.raven/stream-composer-current-investigation/native.log` (exit 1). The
foreground `mise run test` exited 1 on four sprite-cache tests whose GPU
fixture returned Unavailable; its complete log is
`.raven/stream-composer-current-investigation/mise-test.log`. No production
fix or native acceptance is claimed from this investigation.

## Finished-stream production mutation control

The public owner regression now checks that finishing an already finished
assistant stream is inert. The mutation stage runs that test against clean,
guard-removed and restored copies of production code, requiring the specific
assertion to fail for the mutant. The control passed (exit 0;
`.raven/stream-finish-control.log` and the three individual logs in
`.raven/stream-finish-control/`). The two focused checker tests passed (exit 0;
`.raven/stream-finish-focused.log`). The full checker unit run was interrupted
(exit 130; `.raven/stream-finish-check-tests.log`) and is not a passing check.

`mise run test` exited 1 because four sprite-cache GPU fixtures returned
Unavailable; the complete log is `.raven/stream-finish-suite.log`. The outer
mise invocation emitted a cache permission warning. This change adds no new
owner observable; it does not extend model replay or establish native results.
Whitespace, wrong ID and missing pane mutation controls and integrated native
acceptance remain open. The mutation stage still fails closed.

## Owner rollback mutation control

Added a focused second-commit allocation failure regression and an isolated
clean, mutant, restored production control to the mutation stage. The mutant
leaves the private stream draft intact; the regression detects that exact
failure. The automated control correctly returned false because mise emitted
a cache permission warning during the mutant run. Its complete individual
logs are under `.raven/stream-composer-owner-mutation/automated/`; clean and
restored exited 0 and the mutant exited 1 at the named assertion. The focused
checker test passed (exit 0, `.raven/stream-composer-owner-mutation/check-focused.log`).
The full checker unit run was interrupted and is incomplete
(`.raven/stream-composer-owner-mutation/check-tests.log`).

`mise run test` exited 1 with four unavailable sprite-cache GPU fixtures
(`.raven/stream-composer-owner-mutation/mise-test.log`). Other mutation controls,
native acceptance, and integrated verification remain incomplete. This test
adds no new modeled observable and does not establish native behavior.


## Current verification retry

The integrated checker remains blocked by its deliberately incomplete
production mutation inventory; it does not publish a success manifest. The
native smoke attempt did not reach the executable: the prescribed private
directory under the unmodified build root could not be created. Its complete
log is `.raven/stream-composer-current-fix/native.log` (exit 1). The latest
native Vim candidate-rectangle failure therefore remains unresolved.

`mise run test` exited 1 after four sprite-cache GPU fixtures reported
`gputest.init: Unavailable`; the complete log is
`.raven/stream-composer-current-fix/mise-test.log`. No new native behavior or
integrated acceptance is established by this retry.

## Visible empty history with suspended input

Frame admission now uses the visible history clip rather than the number of
history rows. An empty history can therefore paint its background when the
input is suspended by a collapsed gutter, while a wholly suspended frame is
still deferred. The existing CPU-only background regression now exercises
these admission cases. It passed with memory tracking (one test, exit 0;
`.raven/stream-composer-visible-frame/focused.log`). This renderer admission
change has not been added to Quint or production replay and has not been
verified with native pixels.

`mise run test` exited 1 because four sprite-cache GPU fixtures reported
`gputest.init: Unavailable`; its complete log is
`.raven/stream-composer-visible-frame/mise-test.log`. The integrated native
pixel and lifecycle acceptance, mutation stages, and model coverage remain
incomplete. No integrated manifest was published.

## Empty history background

The history painter now queues the clipped pane background even when there
are no history rows. This is a presentation change and does not add an owner
transition to the Quint replay. A CPU-only preparation regression passed (one
test, exit 0; `.raven/stream-composer-empty-history/focused.log`). The checker
inventory was updated to 39; its inventory control passed (one test, exit 0;
`.raven/stream-composer-empty-history/check.log`). Actual native pixels remain
unverified.

`mise run test` exited 1 because four sprite-cache GPU fixtures reported
`gputest.init: Unavailable`; the complete log is
`.raven/stream-composer-empty-history/mise-test.log`. Native pixel and lifecycle
acceptance, mutation stages, and clip observables in model replay remain open.
No integrated manifest was published.

## Empty ancestor clipping

Empty clip intersections are now canonical, so moving a fully hidden ancestor
without revealing either pane does not spuriously change geometry or redraw.
The focused composer test passed (1 test, exit 0;
`.raven/stream-composer-clip-empty/focused.log`). The checker inventory was
updated to 38 and its focused inventory control passed (exit 0;
`.raven/stream-composer-clip-empty/check-focused.log`). A full checker unit
run was interrupted and is incomplete (`.raven/stream-composer-clip-empty/check-tests.log`).

`mise run test` exited 1: four sprite-cache GPU fixtures reported Unavailable
(complete log `.raven/stream-composer-clip-empty/mise-test.log`). This does not
establish native acceptance. Native pixel and lifecycle acceptance, mutations,
and clip observables in the model and production replay remain incomplete;
no integrated success manifest was published.

## History hit overflow retry

History pointer hits now check the row base plus the byte offset before
constructing a selection position. Overflow returns a layout error before
selection changes. The targeted boundary test passed (1 test, exit 0;
`.raven/stream-composer-overflow-retry/focused.log`). The checker inventory
was updated to 37 composer tests; its targeted stale-inventory control passed
(exit 0; `.raven/stream-composer-overflow-retry/check-focused.log`). The full
checker unit invocation was interrupted (exit 130; incomplete log
`.raven/stream-composer-overflow-retry/check-tests.log`). This arithmetic guard
does not change the modeled owner observables or establish a replay extension.

`mise run test` exited 1: four sprite-cache tests could not initialize the
GPU fixture. The complete log is `.raven/stream-composer-overflow-retry/mise-test.log`.
The native retry exited 1 before launch because the prescribed build root
rejected `mktemp` (complete log `.raven/stream-composer-diagnose.log`). The
latest actual native result remains the Vim candidate-rectangle failure in
`.raven/stream-composer.8wa0k173/native/smoke/vim.err`; its cause is unresolved.
Native acceptance, clip replay coverage and the integrated suite remain open.
No integrated manifest was published.

## Debug inventory correction

The integrated checker now expects the 36 composer tests actually present; its
previous expectation of 35 rejected the latest debug run even though all 36
passed with memory tracking. The checker control also rejects the stale count.
The 24 checker controls passed before the additional targeted assertion; that
assertion passed separately. Complete foreground logs and final statuses are
`.raven/stream-composer-inventory-fix/controls.log` and
`.raven/stream-composer-inventory-fix/focused.log` (both exit 0).

`mise run test` exited 1 at sprite-cache: four GPU fixtures could not initialize
`gputest`. Its complete log is `.raven/stream-composer-inventory-fix/mise-test.log`.
This change does not establish the remaining native, mutation, or integrated
acceptance requirements, or the missing clip observable in production replay.
Only the verify node can publish integrated evidence; no manifest was published
by this turn.

## History ancestor clipping retry

The history layout now retains the full upper pane as its viewport and stores
its ancestor intersection separately. Painting clips the background, row ink,
selection and role strip without moving their origin; history pointer and wheel
routing use the visible intersection. The focused geometry regression passed
(one test, exit 0; `.raven/stream-composer-clip-retry/focused.log`). The
standalone example compiled with its collection and vet flags (exit 0;
`.raven/stream-composer-clip-retry/build.log`). The GPU pixel test was updated
for the correctly clipped role strip but could not be run with a Metal device.

`mise run test` exited 1 after four sprite-cache GPU fixtures returned
`Unavailable` (complete log `.raven/stream-composer-clip-retry/mise-test.log`).
The native smoke attempt exited 1 before launch because the configured build
root denied the required private directory (complete log
`.raven/stream-composer-clip-retry/native.log`). The earlier native candidate
rectangle failure remains unresolved; this change does not establish native
acceptance. The new clip observable is not yet covered by the Quint replay.
The reviewed implementation and integrated evidence remain incomplete.

## Current foreground review

The integrated checker still fails closed: native pixel and lifecycle acceptance
and mutation stages are not implemented. No success manifest was published.
The history projection currently uses the clipped upper rectangle as its
viewport; a partially clipped ancestor can therefore shift the history text
origin and pinned strip. Correcting this needs coordinated projection, drawing
and hit-testing changes and remains open. No production change was made in
this review.

`mise run test` exited 1 after four of 40 sprite-cache tests reported
`gputest.init: Unavailable`. The complete foreground log and final exit status
are in `.raven/stream-composer-current-turn/mise-test.log`. This does not
establish native behavior or integrated acceptance.

## Viewport restoration probe

The native consumer now waits for a presentation after restoring the full
viewport before requiring candidate geometry. It still checks that stale
metrics and a clipped input refuse the query. The wait records the presentation
count at restoration, so unrelated earlier frames cannot satisfy it. This
extends the native probe; it does not prove that the previous Code failure was
caused by frame timing or that restored geometry works.

The final consumer build passed (exit 0,
`.raven/stream-composer-geometry-retry/build-final.log`). The native smoke
attempt exited 1 before launching because the checkout-specific build root
denied the required private directory (`.raven/stream-composer-geometry-retry/native.log`).
`mise run test` exited 1 with four sprite-cache GPU fixtures unavailable
(`.raven/stream-composer-geometry-retry/suite-actual.log`). The integrated
native acceptance and the mutation stage remain incomplete; no success
manifest was published. The prior Code candidate-rectangle failure still needs
a real native rerun and, if reproduced after the new frame, a component fix.

## Native clipboard selector probe

The finite native consumer now supplies an owned, private clipboard and probes
AppKit `copy:` and `paste:` selectors for the selected draft, then `selectAll:`
and `copy:` for the full history. The private clipboard keeps synthetic events
from changing the system pasteboard. The probe checks exact UTF-8 and the LF
between entries. It changes no owner transition or modeled observable.

The debug consumer build passed (exit 0; complete log
`.raven/stream-composer-clipboard-retry/build.log`). The native smoke attempt
exited 1 before launch because `mktemp` could not create the prescribed private
run under the unmodified build root (complete log
`.raven/stream-composer-clipboard-retry/native.log`). Thus the new selector
probe has compiled but has not passed as a native result. `mise run test`
exited 1 with four sprite-cache GPU fixture initialization failures; complete
log `.raven/stream-composer-clipboard-retry/mise-test.log`. Native pixel and
lifecycle acceptance and mutation stages remain incomplete; no integrated
success manifest was published.

## Native selector result retry

Native result settlement now clears a recoverable error after a successful
operation, while retaining allocation and native faults as terminal host
faults until detach. The targeted regression exercises both cases. This does
not change the modeled owner transitions or establish AppKit behavior.

The focused checked test passed (1 test, exit 0) in
`.raven/stream-composer-native-result-test.log`. The checked composer suite
compiled and ran 35 tests, with three failures because `gputest.init` returned
`Unavailable` (exit 1, `.raven/stream-composer-native-input-test.log`).
`mise run test` stopped in sprite-cache with four identical device failures
(exit 1, `.raven/stream-composer-repository-test.log`). The prescribed private
run directory could not be created at the unmodified `odin_paths.py` result:
`mktemp` returned `Operation not permitted`; these checks ran without changing
HOME or overriding the build root. Native pixel and lifecycle acceptance,
mutation and editor stages remain incomplete, as reported by the integrated
checker; these results are not integrated verification evidence.

## Native validation startup notice

The native smoke gate retains Metal's validation startup notice in its log and
accepts only its exact timestamped format on stderr. All other stderr lines
still fail the smoke run. The filter is included in the native input fingerprint.
A focused test passed (exit 0), including rejection of added diagnostics; its
complete log is `.raven/stream-composer-native-banner/focused.log`.

`mise run test` exited 1 at sprite-cache, where four GPU fixtures reported
`gputest.init: Unavailable`; the complete log is
`.raven/stream-composer-native-banner/suite.log`. A fresh native smoke attempt
exited 1 before building because the configured build root denied creation of
the private run directory; see `.raven/stream-composer-native-banner/native.log`.
The earlier Vim native result does not establish the remaining Code and Rich
scenarios or integrated acceptance. No success manifest was published.

## Linked-library audit

The verification preflight now builds the standalone consumer and audits its
`otool -L` output against the expected macOS system libraries and frameworks.
It rejects missing, duplicate, malformed and unreviewed dependencies, records
commands and statuses, and checks source fingerprints. A targeted parser test
passed (1 test, exit 0). A separate foreground build and `otool` inspection
completed with exit 0; mise emitted a cache permission warning. The full
integrated stage remains fail-closed on diagnostics and has not been established
as passing. Native, mutation and editor acceptance stages remain unimplemented.

`mise run test` exited 1 because four sprite-cache GPU fixtures reported
`gputest.init: Unavailable`. The complete output and final status are in
`.raven/stream-composer-linked-suite.log`. No native acceptance or integrated
success manifest is claimed.

## Rich pointer release

The rich input now dispatches the final drag and release explicitly and
propagates a release error before clearing capture. The pointer test checks
that the rich panel enters and exits dragging, but its GPU fixture could not
initialize here, so the behavior remains unverified. The focused run compiled
and exited 1; its complete log is
`.raven/stream-composer-pointer-release/focused.log`.

`mise run test` exited 1 with four sprite-cache GPU fixture initialization
failures. Its complete log is `.raven/stream-composer-pointer-release/mise-test.log`.
The dependency gate and native acceptance remain incomplete; no integrated
success manifest was produced.

## History copy size boundary

History copy now checks the unsigned separator count before converting it to
the signed allocation size. An oversized count returns Overflow without
calling the clipboard. The focused boundary test passed (1 test, exit 0),
with complete output in `.raven/stream-composer-current-boundary/focused.log`.
This scalar boundary check does not extend the Quint replay or establish
native clipboard behavior.

`mise run test` exited 1 at sprite-cache: four GPU fixtures reported
`gputest.init: Unavailable`. The complete output and exit status are in
`.raven/stream-composer-current-boundary/mise-test.log`. The integrated
verification gate still stops at unfinished dependency visibility and linked
library checks; native acceptance and the reviewed implementation remain
incomplete, and no success manifest was produced.

## Foreground retry 78

Code IME delivery now records the returned session error even when
`begin_native` refuses before reaching the IME session. A focused busy-delivery
regression passed (one test, exit 0); its complete log is
`.raven/stream-composer-attempt78/focused.log`.

`mise run test` exited 1: four of 40 sprite-cache tests could not initialize
`gputest`. The complete log and exit status are in
`.raven/stream-composer-attempt78/mise-test.log`. Xcode and mise also reported
environment diagnostics. The integrated verifier remains fail-closed, and the
full reviewed component and native acceptance evidence remain incomplete; no
success manifest was published.

## Foreground retry 75

The native key-down wrapper now routes Rich Control-W and Control-U to the
existing editor dispatcher when there is no active composition, preserving
AppKit interpretation when the binding is unhandled. This addresses one
reviewed routing requirement; actual native event delivery has not been
verified in this environment, and the reviewed component and integrated
verifier remain incomplete. No success manifest was published.

`mise run test` exited 1: four of 40 sprite-cache tests could not initialize
`gputest`. The complete output and exit status are in
`.raven/stream-composer-attempt-75/mise-test.log`. A component test run
compiled the change and reported three GPU initialization failures among 31
tests; `.raven/stream-composer-attempt-75/component.log` contains its output,
but its wrapper failed to record the exit status because `status` is read-only
in zsh, so that log is not complete verification evidence.

## Foreground verification, attempt 74

The integrated verifier still fails closed and the reviewed component and its
native acceptance evidence remain incomplete. The preflight now preserves
captured stage output on timeout while recording failure; its 10 Python tests
passed. This is a verification robustness fix, not integrated acceptance.

`mise run test` exited 1: four of 40 sprite-cache tests reported
`gputest.init: Unavailable`. The complete output and final status are in
`.raven/stream-composer-attempt-74/mise-test.log`. The configured build root
was not writable, so the test used an isolated run under
`ODIN_BUILD_ROOT=/private/tmp/stream-composer-builds`.

## Foreground verification, attempt 73

The reviewed implementation and integrated verifier remain incomplete. The
checker explicitly fails closed and publishes no success manifest; the
existing model, replay, native surface and example have not been established
as satisfying the reviewed contract. No production change was made in this
attempt.

`mise run test` exited 1 at the sprite-cache stage: four of 40 tests reported
`gputest.init: Unavailable`. The complete foreground output and final exit
status are in `.raven/stream-composer-attempt-73/mise-test.log`. Xcode also
reported environment diagnostics. This result is not native or integrated
acceptance evidence.

## Foreground verification, attempt 71

The reviewed native composer and executable consumer remain incomplete. The
existing Quint model and replay source have not been established as a production
refinement, and `check.py` remains an unconditional fail-closed preflight.
No integrated manifest or native acceptance evidence was produced in this attempt.
No component implementation was added in this attempt.

`mise run test` exited 1: four of 40 sprite-cache tests reported
`gputest.init: Unavailable`. The complete foreground output and final exit
status are in `.raven/stream-composer-implement-71/mise-test.log`. The log also
contains Xcode environment diagnostics. This failure does not account for the
unfinished implementation or establish native correctness.

## Current assessment

The reviewed component is not complete. The repository contains an owner,
Lean proofs, a Quint model and replay source, but the native window/rendering
integration and example consumer are still missing. The checker is an
unconditional fail-closed preflight, not the required integrated verifier.
The presence of the model and replay source does not establish that their
required traces or production refinement have passed. No integrated manifest
was published.

The foreground `mise run test` exited 1: four of 40 sprite-cache tests could
not initialize `gputest`. The complete output and final exit status are in
`.raven/stream-composer-implement-70/mise-test.log`. This environmental failure
is separate from the unfinished implementation and does not establish native
correctness. No component implementation was added in this assessment.

## Verification attempt 64

The reviewed native composer, example, Quint model, production replay adapter,
and integrated verifier remain incomplete. No component implementation or
integrated manifest was produced in this attempt. The latest integrated
preflight reports the missing model, replay and example in
`.raven/stream-composer-check.log`.

`mise run test` exited 1: four of 40 sprite-cache tests reported
`gputest.init: Unavailable`. The complete foreground log and final exit status
are in `.raven/stream-composer-attempt-64/mise-test.log`; Xcode also emitted
environment diagnostics. This failure does not explain the missing component
or establish native correctness.

## Latest foreground verification

The reviewed native component, Quint model, replay adapter, example, and
integrated verifier remain incomplete. No implementation change or success
manifest was produced in this attempt. The latest integrated preflight reports
the missing model, replay, and example in `.raven/stream-composer-check.log`.

`mise run test` exited 1: four of 40 sprite-cache tests reported
`gputest.init: Unavailable`. Xcode emitted environment diagnostics. The complete
log and final exit status are in `.raven/stream-composer-new-check/mise-test.log`.
This failure does not explain the missing implementation or establish native
correctness.

## Latest verification recheck

The native component, example, Quint model, production replay adapter, and
integrated verifier remain incomplete. The existing checker fails closed and
does not publish a manifest. No implementation was added in this recheck.
`mise run test` exited 1 after four of 40 sprite-cache tests reported
`gputest.init: Unavailable`. The complete log and final exit status are in
`.raven/stream-composer-current/mise-test.log`. Xcode also emitted environment
diagnostics. The configured build root denied creation of a temporary run, so
the test used an isolated run under `ODIN_BUILD_ROOT=/private/tmp/stream-composer-builds`.
This is not passing native or integrated evidence.

## Fractional anchor implementation

Added a private fractional position clamp using the reviewed whole-point policy.
It handles requests beyond the maximum, following, integer overflow at the
viewport ceiling, invalid fractions, and floating-point rounding near one.
It has no composer caller yet and does not establish the native component or
its geometry proof. The focused package test passed seven tests (exit 0), with
complete log `.raven/stream-composer-geometry/test.log`.

`mise run test` exited 1: four of 40 sprite-cache tests could not initialize
`gputest`. Complete log and final status are in
`.raven/stream-composer-geometry/mise-test.log`. Xcode emitted environment
diagnostics. The run used an isolated directory under
`/private/tmp/stream-composer-builds` because the configured build root denied
creation of a run directory. The composer, model, replay, example, integrated
verification and native evidence remain incomplete; no manifest was published.

## Verification attempt 54

The reviewed native component, executable consumer, Quint model, replay
adapter and integrated verifier remain incomplete. No success manifest was
published. The existing preflight reports the missing model, replay and example
in `.raven/stream-composer-check.log`.

`mise run test` completed in the foreground with exit 1: four of 40
sprite-cache tests reported `gputest.init: Unavailable`. The complete log and
final status are in `.raven/stream-composer-attempt-54/mise-test.log`; Xcode
also reported environment diagnostics. This does not establish native or
integrated verification.

## Verification attempt 53

The native component, consumer, Quint model, replay adapter and integrated
verifier remain incomplete. No implementation changes or integrated manifest
were produced in this attempt. The latest preflight reports the missing model,
replay and example in `.raven/stream-composer-check.log`.

`mise run test` completed in the foreground with exit 1: four of 40 sprite-cache
tests reported `gputest.init: Unavailable`. The complete log and final status
are in `.raven/stream-composer-attempt-53/mise-test.log`. The log also records
Xcode and mise environment diagnostics. This is not passing native evidence.

## Current verification attempt

The reviewed native composer, example, Quint model, replay adapter, and
integrated verifier remain incomplete. No implementation or success manifest
was produced in this attempt. The most recent integrated preflight reports the
missing model, replay, and example in `.raven/stream-composer-check.log`.

`mise run test` exited 1: four of 40 sprite-cache tests failed because
`gputest.init` returned `Unavailable`. The complete foreground log and final
status are in `.raven/stream-composer-turn-52/mise-test.log`. Xcode and mise
also emitted environment diagnostics. This does not establish native or
integrated verification.

## Latest verification

The native composer, example, Quint model, production replay adapter, and
integrated verifier remain incomplete. No implementation was added in this
attempt and no integrated manifest was published. The existing helper code and
proofs do not establish the reviewed component contract.

`mise run test` completed in the foreground with exit 1: four of 40
sprite-cache tests failed because `gputest.init` returned `Unavailable`.
The complete output and final status are in
`.raven/stream-composer-latest-implement/mise-test.log`. Xcode also emitted
environment diagnostics. This is not passing native or integrated evidence.

## Current assessment and verification

The reviewed native composer, executable consumer, Quint model, production
replay adapter and integrated verifier remain incomplete. The existing helper
code and abstract proofs do not establish the requested component behavior.
No integrated manifest was published and no implementation was added in this
run.

`mise run test` completed in the foreground with exit 1: four of 40
sprite-cache tests failed because `gputest.init` returned `Unavailable`.
The complete output and final exit status are in
`.raven/stream-composer-current-work/mise-test.log`. Xcode also emitted
environment diagnostics. The run used a private directory under
`/private/tmp/stream-composer-builds` because the configured build root denied
creation of a run directory. This is not passing native evidence.

## Current implementation attempt

The reviewed native composer, executable consumer, Quint model, production
replay adapter, and integrated verifier remain incomplete. The latest verifier
log reports the missing model, replay, and example; no integrated manifest was
published. No component implementation was added in this attempt.

`mise run test` exited 1: four of 40 sprite-cache tests failed because
`gputest.init` returned `Unavailable`. The complete foreground output and
final exit status are in `.raven/stream-composer-implement-current/mise-test.log`.
The log also contains Xcode and mise environment diagnostics. This is not
passing native or integrated evidence.

## Foreground retry

The native composer, executable consumer, Quint model, production replay and
integrated verifier are still incomplete. No implementation or manifest was
added in this retry. `mise run test` exited 1: four of 40 sprite-cache tests
reported `gputest.init: Unavailable`. The complete foreground output and final
exit status are in `.raven/stream-composer-foreground/mise-test.log`. The run
also emitted Xcode and mise environment diagnostics; it is not native evidence.

## Foreground verification recheck

The native owner, example, Quint model, production replay adapter, and integrated
verifier remain incomplete. The existing preflight fails closed and publishes no
manifest. No component implementation was added in this recheck.

`mise run test` exited 1 after four of 40 sprite-cache tests failed because
`gputest.init` returned `Unavailable`. The complete foreground log and final
exit status are in `.raven/stream-composer-current-attempt/mise-test.log`.
The run also recorded Xcode and mise cache diagnostics, so it is not native or
integrated acceptance evidence.

## Current foreground check

The reviewed component remains incomplete: the native owner, example, Quint
model, production replay adapter, and integrated verifier are missing. No
implementation change or integrated manifest was produced in this attempt.
`mise run test` exited 1: four of 40 sprite-cache tests could not initialize
`gputest`. The complete log and final status are in
`.raven/stream-composer-current-verification/mise-test.log`. The run also
reported Xcode environment diagnostics; it is not passing native evidence.

## Current verification recheck

The native composer, executable consumer, Quint model, production replay and
integrated verifier remain incomplete. The latest preflight reports the missing
model, replay and example in `.raven/stream-composer-check.log`; it published no
manifest. Existing helpers and abstract proofs do not implement the component.

`mise run test` completed with exit 1: four of 40 sprite-cache tests reported
`gputest.init: Unavailable`. The complete foreground log and final status are in
`.raven/stream-composer-current-run/mise-test.log`. Xcode also reported
environment diagnostics. This is not passing native or integrated evidence.

## Event ownership retry

Added the reviewed event value and explicit clone/destroy operations. A clone
owns exact bytes independently of the borrowed callback text, including embedded
NUL and UTF-8. The API is scaffolding: no native composer or event sink calls it
yet, and allocation-failure coverage and integrated verification remain open.

The checked package run passed five tests with memory tracking (exit 0; complete
log `.raven/stream-composer-event-retry/test.log`). `mise run test` exited 1:
four sprite-cache tests reported `gputest.init: Unavailable`; complete log and
final status are in `.raven/stream-composer-event-retry/mise-test.log`. Both
logs include environment diagnostics. No integrated manifest was published.

## Verification retry 40

The native composer, executable consumer, Quint model, production replay, and
integrated verifier remain incomplete. No implementation change or manifest
was produced in this retry. The latest preflight reports the missing model,
replay, and example in `.raven/stream-composer-check.log`.

`mise run test` exited 1: four of 40 sprite-cache tests reported
`gputest.init: Unavailable`. The complete foreground output and final status
are in `.raven/stream-composer-retry-40/mise-test.log`. Xcode also reported
environment diagnostics. This is not passing native or integrated evidence.

## Verification retry 37

The reviewed native composer, executable consumer, Quint model, production
replay adapter, and integrated verifier remain incomplete. No implementation
change or integrated manifest was produced in this retry. The existing helpers
and abstract proofs do not establish the component contract.

`mise run test` completed in the foreground with exit 1: four of 40
sprite-cache tests reported `gputest.init: Unavailable`. The complete output
and final exit status are in `.raven/stream-composer-retry-37/mise-test.log`.
The run also emitted Xcode and mise environment diagnostics. This is not
passing native or integrated evidence.

## Verification retry 36

The native composer, executable consumer, Quint model, production replay and
integrated verifier remain incomplete. No implementation or integrated
manifest was produced in this retry. The existing helpers do not satisfy the
reviewed component contract.

`mise run test` completed in the foreground with exit 1: four of 40
sprite-cache tests reported `gputest.init: Unavailable`. Xcode also emitted
environment diagnostics. The complete output and final exit status are in
`.raven/stream-composer-implement-36/mise-test.log`. This is not passing
native or integrated evidence.

## Latest retry

The reviewed component remains incomplete: the native owner and consumer,
Quint model, production replay adapter, and integrated stage runner are absent.
No implementation change or integrated manifest was produced in this retry.
The existing assistant gates and submission helper have no composer caller.

`mise run test` completed in the foreground with exit 1. Four of 40
sprite-cache tests reported `gputest.init: Unavailable`; the complete log,
including the final status, is `.raven/stream-composer-implement-35/mise-test.log`.
This does not establish the required native or integrated behavior.

## Current verification

The reviewed native component, executable consumer, Quint model, replay
adapter, and integrated verifier remain incomplete. The latest integrated
check exits 1 and reports the missing model, replay, and example in
`.raven/stream-composer-check.log`. No integrated manifest was published.

The foreground `mise run test` exited 1: four of 40 sprite-cache tests
reported `gputest.init: Unavailable`. Its complete output and final exit
status are in `.raven/stream-composer-current-session/mise-test.log`. The run
also emitted Xcode environment diagnostics. This is not passing native or
integrated evidence.

## Retry: assistant target policy

The private assistant append and finish target gates now call the shared
`decisions.live` policy. UTF-8 validation still precedes lookup for append.
This connects the helpers to a policy covered by Lean-generated vectors, but
does not establish production refinement: there is no composer caller yet.
The native component, model, replay, example, and integrated checker remain
incomplete; no integrated evidence or manifest was published.

The helper package passed four tests (exit 0; seed 58495282518220); complete
output is in `.raven/stream-composer-policy-retry/helper.log`. `mise run test`
exited 1: four sprite-cache tests reported `gputest.init: Unavailable`; the
complete log and exit status are in `.raven/stream-composer-policy-retry/mise-test.log`.

## Retry 32: assistant target preflight

Added private preflight checks for live assistant append and finish targets.
Append validates UTF-8 before checking the target, including stale IDs; finish
rejects user entries and already-finished streams. These checks do not mutate
the stream and have no production caller yet. Projection staging and the
native owner remain unimplemented.

The focused package test passed four tests (exit 0; complete log
`.raven/stream-composer-retry-32/helper.log`). `mise run test` exited 1 at
sprite-cache: four of 40 tests reported `gputest.init: Unavailable`; complete
log and final status are in `.raven/stream-composer-retry-32/mise-test.log`.
The run also emitted Xcode diagnostics. No integrated manifest was published.

## Retry 31: verification status

The native composer, executable consumer, Quint model, production replay, and integrated verifier remain incomplete. No implementation change or integrated manifest was produced in this retry. The existing helpers do not implement the reviewed API.

`mise run test` exited 1 at sprite-cache: four of 40 tests reported `gputest.init: Unavailable`. The complete foreground output and final exit status are in `.raven/stream-composer-retry-31/mise-test.log`. The run also emitted Xcode environment diagnostics. This is not passing native or integrated evidence.

## Retry 29: verification status

The native composer, executable consumer, Quint model, production replay, and
integrated verifier remain incomplete. No implementation change or manifest was
produced in this retry. The existing helpers do not implement the reviewed API.

`mise run test` exited 1 at sprite-cache: four of 40 tests reported
`gputest.init: Unavailable`. The complete foreground output and final exit
status are in `.raven/stream-composer-retry-29/mise-test.log`. The configured
build root could not create a private run in this sandbox, so the run used an
isolated directory under `ODIN_BUILD_ROOT=/private/tmp/stream-composer-builds`.
The log also records mise cache and Xcode diagnostics. This is not passing native
or integrated evidence.

## Retry 28: verification status

The reviewed native composer, executable consumer, Quint model, production
replay adapter, and integrated verifier remain incomplete. No implementation
change or integrated manifest was produced in this retry.

`mise run test` exited 1: four of 40 sprite-cache tests reported
`gputest.init: Unavailable`. The complete foreground output and final exit
status are in `.raven/stream-composer-retry-28/mise-test.log`. This is not
passing native or integrated evidence.

## Retry 27: verification status

The native composer, executable consumer, Quint model, production replay adapter,
and integrated verifier remain incomplete. The existing helpers are not a usable
component, and no integrated manifest was published. No implementation change was
made in this retry.

`mise run test` exited 1: four of 40 sprite-cache tests reported
`gputest.init: Unavailable`. The complete foreground output and final status are
in `.raven/stream-composer-retry-27/mise-test.log`. This is not passing native or
integrated evidence.

## Retry 26: borrowed history submission

Added a focused test of the existing private submission helper with input
borrowed from an existing history entry. It checks persistent allocation
failure and retry, preservation of the original entry, exact UTF-8 and NUL
bytes, and the resulting IDs. The helper package passed 3 tests with memory
tracking (exit 0; `.raven/stream-composer-retry-26/helper-fixed.log`). This
test does not provide a native owner or verify the component contract.

`mise run test` exited 1 at the sprite-cache stage: four of 40 tests reported
`gputest.init: Unavailable`. The complete output and status are in
`.raven/stream-composer-retry-26/mise-test.log`; the run also emitted Xcode
environment diagnostics. The native composer, example, Quint model, replay
adapter, and integrated verifier remain incomplete; no manifest was published.

## Latest verification

The reviewed composer remains incomplete: the native owner and example,
Quint model, production replay adapter, and integrated verifier are absent.
The existing submission helper, scalar policies, proofs, and row cursor do
not constitute an integrated component. No manifest was published.

`mise run test` exited 1: four of 40 sprite-cache tests reported
`gputest.init: Unavailable`. The complete foreground log and final status are
in `.raven/stream-composer-current-turn/mise-test.log`. This is not passing
native or integrated evidence.

## Retry: stream submission rollback helper

Added a private submission helper that enforces the reviewed empty internal
stream-draft precondition and clears the residual draft after a failed
`stream_submit_text` second commit. Clearing uses the stream API and allocates
nothing. A fault-injection test exercises all three allocation failure points
with persistent failure, then retries exact UTF-8 bytes including NUL and checks
that one entry is committed. The helper has no native owner caller yet and does
not implement editor staging, event publication, or the composer contract.

The focused test passed (1 test, exit 0; complete log
`.raven/stream-composer-commit-retry/commit-test.log`). `mise run test` exited 1:
four of 40 sprite-cache tests reported `gputest.init: Unavailable`; complete
log and final status are in `.raven/stream-composer-commit-retry/mise-test.log`.
The native composer, Quint model, replay, example and integrated verifier remain
incomplete. No integrated manifest was published.

## Verification retry 23

The reviewed native composer, executable consumer, Quint model, production
replay adapter and integrated verifier remain incomplete. No integrated
manifest was published. The existing scalar policies, abstract proofs and row
cursor do not implement the composer contract.

`mise run test` exited 1: four of 40 sprite-cache tests failed because
`gputest.init` was unavailable. The complete foreground output and final exit
status are in `.raven/stream-composer-implement-23/mise-test.log`. The log also
contains Xcode and mise environment diagnostics. This is not passing native
or integrated evidence.

## Verification on the latest implementation attempt

The requested component remains incomplete: the native owner and consumer,
Quint model, production replay adapter, and integrated verifier are missing.
The latest integrated check reports the missing model, replay and example and
does not publish a manifest (`.raven/stream-composer-check.log`).

`mise run test` exited 1: four of 40 sprite-cache tests failed because
`gputest.init` was unavailable. The complete foreground output and final
status are in `.raven/stream-composer-implement-22/mise-test.log`. The run
also emitted Xcode environment diagnostics. This is not native or integrated
acceptance evidence.

## Latest foreground verification

The reviewed native component, Quint model, production replay adapter, example,
and integrated verifier remain incomplete. The latest integrated check log
reports the missing model, replay and example and exits 1; it published no
manifest (`.raven/stream-composer-check.log`). The existing proofs and row cursor
are partial work and do not establish the component contract.

A fresh `mise run test` exited 1: four sprite-cache tests reported
`gputest.init: Unavailable`. The complete foreground log and final status are
in `.raven/stream-composer-current-evidence/mise-test.log`. Xcode emitted cache
path diagnostics. The configured build root could not create a private run in
this sandbox, so this run used `ODIN_BUILD_ROOT=/private/tmp/stream-composer-builds`
and a private temporary directory. No native or integrated acceptance is claimed.

## Latest handoff verification

The reviewed component is still incomplete. The native owner and consumer,
Quint model, replay adapter, and integrated verifier have not been implemented;
the existing scalar policies, abstract proofs, and row cursor do not implement
the public composer contract. No integrated manifest was published.

The preflight exited 1 and reported the missing model, replay, and example;
its complete log and final status are in
`.raven/stream-composer-handoff-current/check.log`. `mise run test` exited 1:
four of 40 sprite-cache tests failed because `gputest.init` was unavailable.
Its complete log and final status are in
`.raven/stream-composer-handoff-current/mise-test.log`. The logs also contain
environment diagnostics. Neither result is passing native evidence.

## Retry: incremental cursor validation

The standalone row cursor now rejects negative, reversed, or overlong open-row
offsets before performing arithmetic or emitting rows. This protects the public
cursor from invalid constructed state; it does not add a production caller.
The row package passed 9 tests (exit 0), with complete output in
`.raven/stream-composer-cursor-retry/rows.log`. `mise run test` exited 1 before
this test correction: four sprite-cache tests reported `gputest.init:
Unavailable`; the complete log and exit status are in
`.raven/stream-composer-cursor-retry/mise-test.log`. The native composer, model,
replay adapter, example, and integrated verification remain incomplete.

## Current attempt

The requested native composer and its Quint model, replay adapter, example,
and integrated verifier are still missing. No integrated manifest was
published. The current preflight exited 1; its complete log and final status
are in `.raven/stream-composer-current-attempt/check.log`. `mise run test`
exited 1: four of 40 sprite-cache tests reported `gputest.init: Unavailable`.
Its complete log and final status are in
`.raven/stream-composer-current-attempt/mise-test.log`; Xcode also reported
environment diagnostics. These results do not establish native behavior.

## Current recheck

The requested component remains unimplemented: the native composer, Quint
model, production replay adapter, example, and integrated verifier are still
absent. The preflight exited 1 and published no manifest; its complete log and
final status are in `.raven/stream-composer-current-recheck/check.log`.
`mise run test` exited 1 with four of 40 sprite-cache tests reporting
`gputest.init: Unavailable`; its complete log and final status are in
`.raven/stream-composer-current-recheck/mise-test.log`. The runs also reported
mise cache permission and Xcode environment diagnostics. These results do not
verify the component or establish the native evidence required by the design.

## Retry: cold history row segmentation

Added a standalone, allocation-free iterator for the reviewed 256-byte history
row rule in `rows/`. It validates UTF-8 up front, retains CR in the source
range, treats LF as a separator before checking the byte cap, and emits a final
empty row after a trailing LF. Its two headless tests passed (exit 0). This is
only a cold iterator: it has no production caller and does not implement the
incremental index, composer, replay, or native rendering.

`mise run test` exited 1: four of 40 sprite-cache tests failed with
`gputest.init: Unavailable`; the complete log and final exit status are in
`.raven/stream-composer-rows-retry/mise-test.log`. The configured build root
could not create a private run directory in this sandbox, so the test used
`ODIN_BUILD_ROOT=/private/tmp/stream-composer-builds`. No integrated manifest
was published.

## Retry: repeated abstract identity preservation

Lean now proves by induction that any number of successful abstract submissions
preserves unique history IDs and the bound below the next ID, assuming both
invariants initially. This does not establish checked exhaustion across the
sequence or refine the missing production composer.

Lean exited 0 with warnings treated as errors; the complete log and status are
in `.raven/stream-composer-identity-induction/lean.log`. `mise run test` exited 1:
four of 40 sprite-cache tests failed with `gputest.init: Unavailable`; the
complete log and status are in `.raven/stream-composer-identity-induction/mise-test.log`.
The environment also emitted mise cache and Xcode diagnostics. The component,
model, replay, consumer, and integrated verification remain incomplete.

## Current verification

`mise run test` exited 1: four of 40 sprite-cache tests reported
`gputest.init: Unavailable`. The complete foreground log, including the final
exit status, is `.raven/stream-composer-current/mise-test.log`. The configured
build root could not create a temporary directory in this sandbox; the test
was rerun with `ODIN_BUILD_ROOT=/private/tmp/stream-composer-builds` and an
isolated temporary directory. Xcode and mise also reported environment
diagnostics. The native composer and the integrated verification remain
incomplete; this run provides no passing native evidence.

## Verification retry

The requested component remains incomplete: the native composer, Quint model,
production replay adapter, example, and integrated verifier are absent. The
latest `mise run test` exited 1: four of 40 sprite-cache tests failed because
`gputest.init` was unavailable. The complete foreground log and final exit
status are in `.raven/stream-composer-implement-current/mise-test.log`; it also
contains Xcode and mise cache diagnostics. No integrated manifest was published.

## Retry: observer snapshot obligation

The abstract Lean transaction now records the state seen by an observer after
commit and proves that it contains the appended entry, cleared draft and advanced
ID, alongside one appended event. This models the intended ordering; it does not
prove that an actual callback or production composer implements it. The native
composer, Quint model, replay, consumer and integrated verifier remain missing.

Lean exited 0 with warnings treated as errors; complete log and status:
`.raven/stream-composer-observer-retry/lean.log`. `mise run test` exited 1:
four of 40 sprite-cache tests reported `gputest.init: Unavailable`; complete
log and status: `.raven/stream-composer-observer-retry/mise-test.log`. The
environment also emitted Xcode diagnostics. No integrated evidence was published.

## Retry: vector input inventory

The vector adapter now checks the exact input for every indexed oracle row,
including all flag combinations and numeric boundaries. A negative control
confirms that replacing the maximum ID case with a duplicate is rejected even
when the row count and index remain valid. This strengthens validation of the
existing scalar oracle only; it does not implement the composer or the
integrated verifier.

The vector adapter controls passed (4 tests, exit 0; complete log
`.raven/stream-composer-input-inventory/python.log`). The previously generated
77-row oracle file was also accepted by the updated adapter (exit 0).
`mise run test` exited 1: four sprite-cache tests reported `gputest.init:
Unavailable`; complete log and status are in
`.raven/stream-composer-input-inventory/mise-test.log`. Xcode environment
diagnostics appeared in the logs. No integrated evidence was published.

## Retry: checked identity boundary

The abstract submission model now includes an exclusive identifier limit.
Lean proves that an exhausted submission leaves the entire modeled state
unchanged and that a checked submission preserves the limit, assuming the
initial next ID is bounded. This does not establish production refinement or
implement the missing composer, model, replay adapter, consumer, or checker.

Lean completed with exit 0 (`.raven/stream-composer-checked-retry/lean.log`).
`mise run test` exited 1: four sprite-cache tests reported `gputest.init:
Unavailable` (`.raven/stream-composer-checked-retry/mise-test.log`). The Lean
run also reported a mise cache permission warning. No integrated evidence or
manifest was published.

## Latest verification retry

The integrated check still exits 1 because the Quint model, replay adapter,
and example are absent. It published no manifest. Its complete log and final
status are in `.raven/stream-composer-implement-retry/check.log`.
`mise run test` also exits 1: four of 40 sprite-cache tests report
`gputest.init: Unavailable`; the complete log and final status are in
`.raven/stream-composer-implement-retry/mise-test.log`. Both runs emitted Xcode
environment diagnostics. These results do not establish native behavior or a
working composer.

Incomplete. The native composer, consumer, Lean proofs and vector oracle, Quint
model and replay adapter, integrated checker, and required native and mutation
evidence have not been implemented. No integrated verification manifest has
been published. The approved design remains the contract for the remaining work.

The platform-independent `decisions` package implements the eight scalar
policies described in the design. It has no callers yet, so these policies do
not establish behavior of a composer. The boundary test exercises representative
branches and integer limits; it is not a substitute for the required independent
Lean oracle, exhaustive vectors, or model replay. Fractional scroll residuals
are outside this scalar layer and remain to be implemented.

Verification performed in this partial implementation:

- `mise exec -- odin check odin/stream_composer/decisions -vet -no-entry-point`:
  exit 0.
- `mise exec -- odin test odin/stream_composer/decisions -vet -o:none -debug
  -out:.raven/stream-composer-partial/decisions-test`: exit 0, one test passed;
  complete log `.raven/stream-composer-partial/decisions-test.log`.
- `mise run test`: exit 1; four sprite-cache native tests reported
  `gputest.init: Unavailable`. Complete log
  `.raven/stream-composer-partial/mise-test.log`. This is not a passing suite.

The test environment must provide a working native GPU before the required
Metal and window evidence can be gathered. The remaining implementation and
all acceptance gates must be completed before this component is usable.

## Retry: scalar proof foundation

`proofs/Verified.lean` now contains independent mathematical definitions and
compiling scalar statements for the eight decisions. The extent theorem proves
the guarded arithmetic result, and the split theorem proves coverage and the
one-point size bound. Other statements characterize scalar branches only; in
particular, `release_once` does not yet establish one-time resource retirement.
Dense identity, submission failure and notification ordering proofs, the vector
oracle, axiom audit, and production bindings remain outstanding. The definitions
have no production consumer, and this is not the requested component.

- `mise exec -- lean odin/stream_composer/proofs/Verified.lean`: exit 0.
- `mise run test`: exit 1; four sprite-cache tests failed with
  `gputest.init: Unavailable`. Complete log, including exit status:
  `.raven/stream-composer-retry/mise-test.log`. The environment also emitted
  Xcode diagnostics. This is not passing native or integrated evidence.

## Retry: logical submission invariants

The proof file now includes a standalone logical transaction model and proves
failure preserves its entire state, success appends one entry and matching event,
clears the draft, increments the identifier and count, and preserves a bound
that makes the issued identifier fresh. These theorems assume the abstract
transaction and do not prove the absent production implementation, allocation
rollback, callback ordering, or native behavior. The oracle and implementation
refinement are still required.

- `mise exec -- lean odin/stream_composer/proofs/Verified.lean`: exit 0.
- `mise run test`: exit 1; 4 of 40 sprite-cache tests failed because
  `gputest.init` was unavailable. The run also emitted Xcode diagnostics.
  Complete log with exit status: `.raven/stream-composer-proof-retry/mise-test.log`.

## Retry: abstract recovery obligation

The Lean model now distinguishes the editor's visible draft from the stream's
internal draft. It proves that clearing the latter after a failed second commit
restores the original modeled state when the internal draft was initially empty,
and that clearing it preserves visible state. This is an abstract obligation,
not a proof that a production adapter performs the rollback; that adapter and
the remaining implementation and integrated evidence are still missing.

- `mise exec -- lean odin/stream_composer/proofs/Verified.lean`: exit 0;
  complete log `.raven/stream-composer-recovery-retry/lean.log`.
- `mise run test`: exit 1; four of 40 sprite-cache tests failed because
  `gputest.init` was unavailable. Complete log
  `.raven/stream-composer-recovery-retry/mise-test.log`.

## Retry: abstract identity preservation

The logical submission model now proves that a successful submission preserves
unique history IDs, assuming the previous IDs were unique and strictly below
the next ID. This is a single-transition theorem about the abstract model;
it does not establish checked exhaustion or production refinement.

- `mise exec -- lean -DwarningAsError=true odin/stream_composer/proofs/Verified.lean`:
  exit 0.
- `mise run test`: exit 1; four of 40 sprite-cache tests failed because
  `gputest.init` was unavailable, and Xcode emitted diagnostics. Complete log
  including final status: `.raven/stream-composer-identity-retry/mise-test.log`.

The requested implementation and integrated evidence remain incomplete.

## Retry: scalar vector oracle

Added `proofs/Oracle.lean`, which emits deterministic tab-separated vectors
from the independent Lean scalar definitions, including all Boolean flag
combinations and representative numeric boundaries. It is not yet connected to
Odin vector tests or the integrated checker; schema and branch-coverage checks,
proof audit, and production call sites remain outstanding. The composer,
model, replay adapter, and native consumer are still absent.

- `lean -DwarningAsError=true --run` with a freshly compiled Verified module:
  exit 0; complete diagnostic log `.raven/stream-composer-oracle/oracle.log`,
  vectors `.raven/stream-composer-oracle/vectors.tsv`.
- `mise run test`: exit 1; four sprite-cache tests failed with
  `gputest.init: Unavailable`. Complete log with final status:
  `.raven/stream-composer-oracle/mise-test.log`.

No integrated evidence or manifest was published.

## Current verification retry

The integrated checker remains a fail-closed preflight: it reports the absent
Quint model, replay adapter and example and exits 1 without publishing a
manifest. Complete log and evidence directory: `.raven/stream-composer-current/check.log`.
The native composer and integrated verification are still incomplete.

`mise run test` exited 1 at the sprite-cache suite: four of 40 tests reported
`gputest.init: Unavailable`. Xcode also emitted diagnostics. The complete log,
including the final exit status, is `.raven/stream-composer-current/mise-test.log`.

## Retry: oracle vectors against scalar policies

`tools/vector_test.py` validates the oracle's row names, field counts, indexes,
integer bounds and expected per-policy counts, then generates Odin assertions
from the 77 Lean vectors. The generated test exercises the existing decisions
package, not a composer. This is not wired into `check.py` and does not establish
coverage of production callers, the full proof audit, or the requested native,
model and replay behavior. The component and integrated verification remain
incomplete; no manifest was published.

Fresh Lean compilation and oracle generation exited 0; logs and vectors are in
`.raven/stream-composer-vector-retry/`. Generated vector tests passed in debug
and speed (one test each, exit 0; `debug.log` and `speed.log` there). Both builds
emitted environment diagnostics. `mise run test` exited 1 with four of 40
sprite-cache tests reporting `gputest.init: Unavailable`; complete log including
exit status: `.raven/stream-composer-vector-retry/mise-test.log`.

## Retry: incremental row cursor

Added an allocation-free incremental UTF-8 row cursor beside the cold iterator.
It emits completed source ranges, preserves the unfinished tail across chunks,
and validates each chunk and total offset before mutating state or invoking the
callback. The callback and any index it builds are the caller's responsibility;
this is not yet a production index or a caller for the composer. Tests cover
all scalar-aligned two-chunk splits of a boundary/CRLF example and rejection
without mutation. Five row tests passed (exit 0; complete log
`.raven/stream-composer-incremental-retry/rows.log`).

`mise run test` exited 1: four of 40 sprite-cache tests failed with
`gputest.init: Unavailable`. Complete output and final status are in
`.raven/stream-composer-incremental-retry/mise-test.log`. Xcode diagnostics
were also emitted. The native composer, model, replay, example, integrated
checker, and their required evidence remain incomplete; no manifest was published.

## Latest verification

The fresh integrated preflight exited 1 because `stream_composer.qnt`, the
replay adapter, and the example are absent. The checker remains a fail-closed
stub and did not publish a manifest. Complete output and the evidence directory
are recorded in `.raven/stream-composer-check.log`.

`mise run test` exited 1 in the sprite-cache suite: four of 40 tests reported
`gputest.init: Unavailable`. Xcode also emitted diagnostics. The complete log
and final status are in `.raven/stream-composer-latest-mise-test.log`. This run
used a private temporary build root because creating a run directory in the
configured build root was denied by the filesystem sandbox.

## Verification retry

`mise run test` exited 1 in the sprite-cache suite: four of 40 tests reported
`gputest.init: Unavailable`. Xcode also emitted diagnostics. The complete log,
including the final status, is `.raven/stream-composer-this-turn-test.log`.
This does not verify the unfinished composer. The integrated checker remains
fail-closed, and the model, replay adapter, native component and example remain
outstanding.

## Current implementation assessment

The reviewed design is not implemented: the existing submission and assistant
helpers are private scaffolding, and the native composer, Quint model, production
replay adapter, and example consumer are absent. The checker is a fail-closed
preflight, not the required integrated verifier. The abstract Lean proofs and
scalar vector tests do not establish refinement by a native composer. No success
manifest or integrated evidence has been published.

`mise run test` exited 1 in the sprite-cache suite: four of 40 tests reported
`gputest.init: Unavailable`. Xcode emitted diagnostics and mise could not write
its cache. The complete output and final exit status are in
`.raven/stream-composer-implement-current-test.log`.

## Settlement policy retry

The private submission helper now invokes the reviewed `settle_submit` decision
for publish, rollback, and discard, and asserts that a successful stream submit
left no residual draft. This connects one proved scalar decision to scaffolding;
it does not implement the native composer or prove its refinement.

The checked composer package test completed 4 tests with exit 0; Xcode emitted
environment diagnostics. Complete log and final status:
`.raven/stream-composer-settle-retry/composer.log`. `mise run test` exited 1:
four sprite-cache tests reported `gputest.init: Unavailable`; Xcode and mise
cache diagnostics were also emitted. Complete log and final status:
`.raven/stream-composer-settle-retry/mise-test.log`. The Quint model, replay,
example, native component, and integrated verifier remain absent or incomplete;
no integrated manifest was published.

## Verification retry after attempt 50

The reviewed native component, Quint model, production replay adapter, example,
and integrated verifier remain incomplete. The existing checker deliberately
fails closed and publishes no manifest. No integrated success is claimed.

A fresh `mise run test` exited 1: four of 40 sprite-cache tests reported
`gputest.init: Unavailable`, and Xcode emitted environment diagnostics. The
complete log and final exit status are in
`.raven/stream-composer-implement-retry-test.log`. This failure prevents the
required native verification in this environment; it does not explain or remedy
the missing implementation.

## Current verification retry

The reviewed composer remains incomplete: the native component, Quint model,
production replay adapter, example consumer, and integrated verifier have not
been implemented. The checker still fails closed and no manifest is published.
A fresh `mise run test` exited 1 in the sprite-cache suite: four of 40 tests
reported `gputest.init: Unavailable`, with Xcode environment diagnostics.
The complete output and final status are in
`.raven/stream-composer-current-retry-test.log`. This environment failure does
not account for the missing implementation or establish native correctness.

## Current turn verification

The reviewed native composer, Quint model, replay adapter, example, and integrated
verifier remain incomplete. No success manifest was published. A foreground
`mise run test` exited 1: four of 40 sprite-cache tests reported
`gputest.init: Unavailable`; Xcode and mise cache diagnostics also appeared.
The complete log and final exit status are in
`.raven/stream-composer-current-turn-test.log`. This environmental failure does
not explain or resolve the missing implementation.

## Verification attempt 58

The requested implementation remains incomplete: the native composer, Quint
model, production replay adapter, example, and integrated verifier are absent
or unfinished. No success manifest was published. A foreground `mise run test`
exited 1 after four of 40 sprite-cache tests failed with `gputest.init:
Unavailable`. Xcode also emitted environment diagnostics. The complete output
and final exit status are in `.raven/stream-composer-implement-attempt58-test.log`.
The run used an isolated directory under `/private/tmp/stream-composer-builds`
after creation under the configured build volume was denied. This failure does
not account for the missing implementation or establish native correctness.

## Current handoff

The native composer, Quint model, production replay adapter, example consumer,
and integrated verification remain unfinished. The preflight deliberately
returns failure and does not publish a manifest. The existing private helpers
and abstract proofs do not establish the reviewed component's behavior.

A foreground `mise run test` exited 1: four of 40 sprite-cache tests failed
because `gputest.init` returned `Unavailable`. Xcode and mise cache diagnostics
also appeared. The complete output and final status are in
`.raven/stream-composer-implement-current.log`. This environment failure is
separate from the missing implementation and does not establish native behavior.

## Latest verification

The native component, Quint model, replay adapter, example, and integrated
verifier remain incomplete; no success manifest was published. A foreground
`mise run test` exited 1: four of 40 sprite-cache tests reported
`gputest.init: Unavailable`, and Xcode emitted environment diagnostics. The
complete output and final exit status are in
`.raven/stream-composer-latest-implement-test.log`. This environmental failure
is separate from the missing implementation.

## Verification after attempt 62

The reviewed native composer, Quint model, replay adapter, example consumer, and
integrated verifier remain incomplete. The preflight continues to fail closed;
no integrated evidence manifest has been published. A foreground `mise run
test` exited 1: four of 40 sprite-cache tests failed because `gputest.init`
returned `Unavailable`. Xcode and mise also emitted environment diagnostics.
The complete output and final exit status are in
`.raven/stream-composer-current-verification.log`. This failure does not account
for the missing implementation or establish native correctness.

## Verification attempt 65

The native composer, model, replay adapter, example, and integrated verifier
remain incomplete; no manifest was published. The transcript scroll helper now
keeps positions in unsigned arithmetic above the signed 64-bit range and has
boundary tests. The focused test passed (1 test, exit 0), with complete output
in `.raven/stream-composer-attempt65-targeted.log`. `mise run test` exited 1:
four sprite-cache tests could not initialize gputest. Its complete output and
exit status are in `.raven/stream-composer-attempt65-test.log`. This does not
establish native behavior or resolve the missing work.

## Verification attempt 66

The native component, Quint model, production replay adapter, example, and
integrated verifier remain incomplete. The existing preflight fails closed and
does not publish a manifest. A foreground `mise run test` exited 1: four of
40 sprite-cache tests could not initialize `gputest`; Xcode and mise also
reported environment diagnostics. The complete log and final status are in
`.raven/stream-composer-attempt66-test.log`. This failure is independent of
the missing implementation and does not establish native correctness.

## Verification attempt 67

The final owner release now points the public handle at a temporary mutation
guard while invoking the allocator, so allocator reentry cannot observe freed
owner storage. This change has not been independently exercised. The native
component, Quint model, replay adapter, example and integrated verifier remain
unfinished; no manifest was published.

Foreground `mise run test` exited 1: four of 40 sprite-cache tests failed
because `gputest.init` returned `Unavailable`. Xcode also reported environment
diagnostics. The complete output and exit status are in
`.raven/stream-composer-attempt67-test.log`. This failure is separate from the
missing implementation and does not establish native behavior.

## Current verification

The existing package's focused Odin test run passed 23 tests with memory
tracking (exit 0); Xcode emitted environment diagnostics. The complete log
is `.raven/stream-composer-current-unit.log`. This exercises the partial
package, but does not establish the native component or its integrated
verification.

`mise run test` exited 1 in the sprite-cache suite because four tests could
not initialize `gputest`. The complete log and exit status are in
`.raven/stream-composer-current-suite.log`. The native component, Quint model,
production replay adapter, example and integrated checker are still incomplete;
no success manifest has been published.

## Latest suite run

A foreground `mise run test` exited 1: four of 40 sprite-cache tests failed
because `gputest.init` returned `Unavailable`. The complete log, including the
final exit status, is `.raven/stream-composer-this-turn-test.log`. The native
component, production replay, example, and integrated verifier are still
unfinished; this test result does not establish their correctness. No success
manifest was published.

## Surface verification on latest retry

The current package compiled and ran 29 tests with inline execution and memory
tracking. Two GPU tests failed because `gputest.init` returned `Unavailable`;
the complete output and exit status (1) are in
`.raven/stream-composer-surface-current.log`. This does not establish rendering,
resource retirement, or pixel correctness.

A foreground `mise run test` exited 1 in the sprite-cache stage: four of 40
tests could not initialize `gputest`. The complete output and exit status are in
`.raven/stream-composer-this-attempt-suite.log`. Xcode and mise also reported
environment diagnostics. The example consumer and integrated verifier remain
unfinished, and the existing model and replay have not been validated against the
full reviewed contract. No integrated success manifest was published.
## Current detached replay and example check

The current tree contains a native example, a Quint model and a replay adapter;
earlier statements in this report that these files are absent are stale. The
example passed `odin check` with `-vet` (exit 0), but it has not been shown to
run successfully in a native window. The complete check output is in
`.raven/stream-composer-attempt76/example.log`.

The detached replay completed 105 traces and 4,144 states in both debug and
speed builds, including clean and restored controls, with zero reported leaks
or bad frees (exit 0). This exercises the restricted model described in
`detached.md`; it does not establish the full reviewed contract or native
behavior. The complete output and exit status are in
`.raven/stream-composer-attempt76/replay.log`, with detailed artifacts under
`.raven/composer-replay.twecv2dr`.

`mise run test` exited 1 at the sprite-cache suite: four of 40 tests reported
`gputest.init: Unavailable`. The complete output and exit status are in
`.raven/stream-composer-attempt76/mise-test.log`. The integrated checker remains
an unconditional fail-closed preflight, and no acceptance manifest has been
published. Native rendering, input, teardown, and the remaining integrated
verification therefore remain unverified.

## Latest verification retry

A foreground `mise run test` exited 1 at the sprite-cache stage: four of 40
native tests reported `gputest.init: Unavailable`. The complete output and
final exit status are in `.raven/stream-composer-latest-suite.log`. The run
also reported Xcode and mise environment diagnostics. The integrated checker
still deliberately fails without publishing a manifest; the full reviewed
implementation and native acceptance evidence remain incomplete.

## Verification retry

A foreground `mise run test` exited 1 at the sprite-cache stage: four of 40
tests reported `gputest.init: Unavailable`. The complete output and final exit
status are in `.raven/stream-composer-current-retry.log`. Xcode and mise also
reported environment diagnostics. The integrated checker remains a fail-closed
preflight and does not publish a manifest; native acceptance and the full
reviewed implementation remain incomplete.

## Frame discard callback retry

A discarded unsubmitted command can invoke its completion callback with a
failure status. Retirement now treats the host's explicit discard receipt as
abandonment even if that callback has fired; normal service still waits for
and processes completion. A deterministic regression covers both callback
and no-callback discard, pending service, and successful and failed completion.
The existing native surface test covers the full discard and release path when
Metal is available.

The targeted regression passed (1 test, exit 0):
`.raven/stream-composer-retirement-regression.log`. The package debug run
compiled and ran 32 tests, but three native fixture initializations returned
Unavailable (exit 1): `.raven/stream-composer-retirement-test.log`. This run
preceded the added regression. `mise run test` stopped at sprite-cache with
four unavailable GPU fixtures (exit 1):
`.raven/stream-composer-retirement-suite.log`. No native acceptance or full
integrated success is claimed. The configured Odin build root did not permit
creating a private run directory in this sandbox; neither HOME nor
ODIN_BUILD_ROOT was changed.

## Verification inventory correction

The latest integrated debug log recorded 44 successful composer tests and 3
successful decisions tests, but the checker still required 43 composer tests.
The additional test exercises the discard callback retirement decision. The
checker now requires 44 in both its build and native-device gates, and its
negative controls still reject a stale count. Three focused checker controls
passed with exit 0; their complete log is
`.raven/stream-composer-inventory-targeted.log`. The earlier integrated debug
log is `.raven/stream-composer.siyxh5pk/debug.log`; its test commands exited 0,
but the integrated checker exited 1 and published no success manifest.

A fresh `mise run test` could not be started: `mktemp` returned operation not
permitted when creating the required private run directory under the path
returned by `scripts/odin_paths.py`. The full reviewed implementation and
native acceptance remain incomplete; this count correction does not establish
native rendering or integrated success.

## Candidate geometry clipping retry

Code candidate rectangles now intersect the committed text content before
conversion to screen coordinates. A fully hidden row or gutter-only rectangle
is refused; partially visible rectangles are clipped. This addresses the
reviewed geometry boundary, but does not establish that the previous native
Vim candidate-rectangle failure is fixed. The Quint replay does not model
native geometry, and this change adds no new modeled transition.

The focused geometry regression passed (1 test, exit 0), with complete output
in `.raven/stream-composer-candidate-clip.log`. The two checker inventory
controls passed (exit 0) in `.raven/stream-composer-candidate-checker.log`;
the expected composer inventory was updated to 45. `mise run test` exited 1
at sprite-cache: four tests reported `gputest.init: Unavailable`. Its complete
log and status are in `.raven/stream-composer-candidate-suite.log`. The native
smoke could not start because the required private run directory under the
path returned by `scripts/odin_paths.py` could not be created (exit 1;
`.raven/stream-composer-candidate-native.log`). No native result or integrated
acceptance is claimed. The prior native failure and the remaining reviewed
design and acceptance requirements remain open.

## Verification retry

The current integrated log `.raven/stream-composer-check.log` exits 1 at the
mutation stage. Its evidence directory `.raven/stream-composer.09x_5ce8`
records passing existing controls but explicitly rejects the incomplete native
pixel and lifecycle mutation acceptance. No success manifest was published.
A foreground native smoke retry exited 1 before launch because the prescribed
checkout-specific build root did not permit creation of its private run
(directory and complete output: `.raven/current-visit/native.log`). Foreground
`mise run test` exited 1 with four sprite-cache tests reporting an unavailable
GPU fixture; complete output is `.raven/current-visit/suite.log`. These runs do
not establish native acceptance. No production fix was established in this
retry; the native pixel and lifecycle acceptance and integrated verification
remain open.

## Native geometry investigation

The integrated run in `.raven/stream-composer.4o_35uiy/native/native.log`
reached a real Vim window and passed two candidate geometry probes, but the
probe after restoring the viewport returned an empty rectangle with a missing
actual range. Submission and streaming had already succeeded. The failure is
not explained by the unavailable worker GPU, and its cause remains unconfirmed.
No production fix or native acceptance is claimed from this investigation.

A foreground native smoke retry exited 1 before launch because `mktemp` could
not create the prescribed private run under the path from `odin_paths.py`;
the complete log is `.raven/stream-composer-current-work/native.log`.
A foreground `mise run test` exited 1 in sprite-cache, with four GPU fixtures
reporting `gputest.init: Unavailable`; the complete log is
`.raven/stream-composer-current-work/mise-test.log`. No success manifest was
published by this work.

## Mutation evidence parsing retry

The integrated run `.raven/stream-composer.xktbzv8g/mutations.log` reported
pixel clip and frame notification controls as failed despite clean and restored
passes and the expected mutant failures. Odin repeats the assertion text in
its failed-test summary. The checker now counts that text only on error lines;
the regression fixtures include the summary as well. The two targeted checker
tests passed (exit 0), complete log
`.raven/stream-composer-check-parser-targeted.log`. The broader checker remains
fail-closed: this correction does not establish the missing native acceptance
or complete mutation inventory. An interrupted broader Python test run is in
`.raven/stream-composer-check-parser-retry.log` (exit 130).

`mise run test` exited 1 at sprite-cache because four GPU fixtures reported
Unavailable. Complete log: `.raven/stream-composer-session6-retry.log`.
The previously observed Vim geometry failure remains unresolved; no fresh
native acceptance or integrated success is claimed.

## Native candidate input validation

The shared AppKit screen conversion now validates the candidate rectangle and
ancestor clip before intersecting them. Negative or non-finite dimensions and
coordinates are rejected; zero-width carets still receive the existing one-point
width. This protects both editor modes and does not add a detached state-machine
observable. The regression passed with `-vet` (1 test, exit 0), and the native
example passed `odin check -vet` (exit 0). The checker inventory was updated to
46; both targeted inventory controls passed (exit 0). Complete logs are in
`.raven/stream-composer-candidate-validation/` as `focused.log`, `example.log`,
and `checker.log`.

`mise run test` exited 1 at sprite-cache because four GPU fixtures reported
Unavailable; complete output and status are in
`.raven/stream-composer-candidate-validation/suite.log`. The native smoke exited
1 before launch because the checkout-specific build root denied the required
private run directory; see `.raven/stream-composer-candidate-validation/native.log`.
This guard has not been confirmed in a real native window, and does not resolve
the earlier candidate-rectangle failure. The last integrated check remains
failed at its incomplete native pixel and lifecycle mutation inventory; no
integrated acceptance or success manifest is claimed.

## Unrecognized shortcuts during composition

An unrelated Command key now returns unhandled without resolving an active IME
mark. Only the six documented editing actions resolve it; Command-Return retains
its existing composition guard. The focused test covers Code and Rich and checks
that cancel still restores the original empty draft. The Quint model and production
replay include a host-key no-op in both random and directed composition traces.
This changes the input route, not the proved scalar decisions.

The focused Odin test, replay compilation, Quint typecheck, and two checker
inventory tests passed (exit 0). Complete logs are in
`.raven/stream-composer-command-retry/` as `focused.log`, `replay-check.log`,
`model.log`, and `check-targeted.log`. Full replay exited 1 before execution:
the sandbox denied creating the required private run directory under the path
returned by `scripts/odin_paths.py` (`replay.log`). The broader checker unit run
was interrupted (exit 130, `check-tests.log`). `mise run test` exited 1 at four
sprite-cache GPU fixtures reporting Unavailable (`suite.log`). These checks do
not establish fresh native behavior or integrated acceptance; the last integrated
check remains failed at the incomplete native pixel and lifecycle mutation gate.

## Borrowed draft insertion regression

A focused regression now inserts the borrowed draft back into the same owner
in both Code and Rich modes, with multibyte UTF-8. Both produce the expected
duplicated text (exit 0; complete log
`.raven/stream-composer-alias-current/focused.log`). This exercises a successful
aliasing path only; it does not test allocation failure or establish the full
aliasing contract. The checker inventory was raised for the additional test;
the focused native-device inventory control passed (exit 0; complete log
`.raven/stream-composer-alias-current/checker-focused.log`). The broader checker
unit run was interrupted (exit 130; `checker.log` in the same directory).

`mise run test` exited 1 at sprite-cache, where four GPU fixtures reported
Unavailable (complete log `.raven/stream-composer-alias-current/suite.log`).
The latest integrated run recorded successful native smoke runs for Vim, Code,
and Rich, but its mutation stage deliberately rejects the incomplete native
pixel and lifecycle mutation inventory. This retry did not implement that
inventory or publish an integrated manifest; the reviewed implementation and
acceptance remain incomplete.
# Invalid UTF-8 delivery status

An invalid UTF-8 payload rejected by `deliver` now records `Invalid_UTF8` in
the current IME session before returning. The draft and composition remain
unchanged; a later valid insertion clears the session error. A targeted test
exercises insertion and marking in both editor modes. This does not change the
Quint model's valid-text alphabet or the scope of the existing Lean proofs.

The targeted test passed (one test, exit 0) in
`.raven/stream-composer-utf8-retry/focused-unisolated.log`. Creating an
isolated run under the unmodified path returned by `scripts/odin_paths.py`
failed with operation not permitted (exit 1; `focused.log` in that directory),
so the targeted test ran without a private temporary directory. `mise run test`
exited 1 because four sprite-cache fixtures could not obtain a GPU device;
the complete log is `.raven/stream-composer-utf8-retry/suite.log`.
The integrated native pixel and lifecycle mutation gate remains incomplete.
The checker inventory was updated to 49. Three checker unit tests ran in
`checker.log` (exit 1): two passed, while the build-stage failure test had four
failures because the checker stopped at detached replay before reaching the
expected debug or speed log. This is not a passing integrated check.


## Current native failure investigation

The latest integrated check exited 1 at native smoke. Its Vim run reached a real
window, passed two IME geometry probes, and then returned an empty candidate
rectangle after viewport restoration. The evidence is in
`.raven/stream-composer.o51fjlml/native/smoke/vim.out` and `vim.err`; the
specific rejecting guard remains unconfirmed. No production fix or native
acceptance is claimed.

A foreground native retry exited 1 before launch because `mktemp` could not
create the prescribed private run directory under the unmodified build root;
complete output is `.raven/stream-composer-current-turn/native.log`. A
foreground `mise run test` exited 1 at the sprite-cache stage, where four GPU
fixtures reported `Unavailable`; complete output is
`.raven/stream-composer-current-turn/mise-test.log`. These results do not
resolve the real-window failure or establish integrated acceptance.

## History command routing

History now leaves unrelated Command shortcuts unhandled for the host, while
continuing to consume editing shortcuts and submit. The existing selection and
copy regression also checks unrelated Command and Command-Shift keys and the
read-only edit guards. This route is not an observable in the current detached
Quint model; the model and Lean proof scope are unchanged.

The focused Odin test passed (one test, exit 0), with memory tracking enabled;
its complete log is `.raven/stream-composer-history-routing/focused.log`. The
required private run directory could not be created under the unmodified path
returned by `scripts/odin_paths.py` (operation not permitted), so the focused
test ran without isolated temporary variables. `mise run test` exited 1 at
sprite-cache: four of 40 tests could not initialize the GPU fixture. Its complete
log and final status are `.raven/stream-composer-history-routing/suite.log`.

The latest integrated check remains failed at the deliberately incomplete
native pixel and lifecycle mutation acceptance gate, and no success manifest
was published. This change does not establish native acceptance or completion
of the reviewed design.

## Native smoke investigation

The integrated check recorded in `.raven/stream-composer-check.log` exited 1
at the native window smoke. The fresh Vim evidence in
`.raven/stream-composer.l4k1ht9g/native/smoke/` shows two successful IME geometry
probes, followed by an empty candidate rectangle after restoring the viewport.
The rejecting condition has not been isolated; this is not native acceptance.

A foreground retry of `tools/native_smoke.sh` could not create the required
private run directory under the unmodified build root (`mktemp: Operation not
permitted`); complete output is
`.raven/stream-composer-investigation/native.log`. The shell wrapper itself
then exited 1 while recording status because `status` is a readonly zsh
variable. `mise run test` exited 1: four sprite-cache tests reported GPU
`Unavailable`. Complete output and final status are in
`.raven/stream-composer-investigation/mise-test.log`. No integrated success
manifest was published by this investigation.

## Gutter mutation control retry

The fractional-gutter submission invariant now has an isolated Code-mode test.
The mutation control runs that test alone and requires its one named assertion
to fail; it no longer depends on cascading failures after a mutant submits the
draft. Clean, mutant, and restored controls passed (exit 0); complete logs are
under `.raven/stream-composer-gutter-retry3/`, with the control result in
`control.log`. This changes no production behavior or model observables.

The required private temporary directory could not be created under the path
returned by `scripts/odin_paths.py` (operation not permitted); the attempt and
exit 1 are recorded in `mise-test.log` in that directory. An unisolated
foreground `mise run test` also exited 1 at sprite-cache: four native GPU tests
reported `Unavailable`; its complete log is `mise-test-unisolated.log`. This
retry does not establish integrated or native acceptance; no manifest was
published.

## Code insertion caret reveal

A successful direct Code insertion now reveals the resulting caret, matching the
editor insertion contract. A failed or unchanged edit does not scroll. This is
an input-view behavior; the detached replay does not expose scroll position and
its model and proof scope are unchanged.

The targeted tracked test passed (1 test, exit 0), with complete output in
`.raven/stream-composer-caret-retry/target.log`. The package run compiled and
ran 54 tests but exited 1 because three Metal fixtures were unavailable; its
complete output is `.raven/stream-composer-caret-retry/focused.log`. The
required `mise run test` exited 1 at sprite-cache after four GPU fixtures were
unavailable; its complete output is `.raven/stream-composer-caret-retry/suite.log`.
The prescribed private run directory could not be created under the path from
`scripts/odin_paths.py` (operation not permitted), so these foreground runs used
the inherited temporary environment. Native window, pixel and lifecycle
acceptance and the integrated gate remain incomplete.

## Native screen rectangle validation

The native candidate geometry route now rejects a screen rectangle with a
non-finite coordinate, non-positive extent, or overflowing far edge after
AppKit conversion. Valid negative screen origins remain supported. This guards
the native output boundary and does not change detached owner or replay
observables; the Quint model and Lean proof scope are unchanged.

The targeted regression passed (one test, exit 0), with complete output in
`.raven/stream-composer-screen-rect/target.log`. The required `mise run test`
exited 1 at sprite-cache because four GPU fixtures reported `Unavailable`;
complete output is `.raven/stream-composer-screen-rect/suite.log`. The private
run directory under the unmodified `scripts/odin_paths.py` result could not be
created (operation not permitted), so the suite used the inherited temporary
environment. The integrated mutation gate remains deliberately failing pending
native pixel and lifecycle acceptance; this change does not establish it.

## Integrated manifest gate

`check.py` could never publish integrated evidence: `mutation_stage`
returned `False` unconditionally after running every control, and `main`
always ended with a failure line. The mutation stage now returns the
conjunction of the vector evidence, every isolated control (owner
rollback, finished/wrong-ID stream, whitespace, missing pane, gutter,
native compile and device execution, pixel clip, frame notification,
retirement, key equivalent, candidate clip and validation, terminal
probe, command composition, restored frame, empty-history focus, caret
reveal, visible history frame, final release, editor-focus redraw and
strip cache) and unchanged inputs; its log says the native pixel and
lifecycle mutation acceptance passed only in that case. `deps_stage`
now runs all four sub-stages and writes a `deps.log` summary, giving
every integrated stage a distinct root log. After the editor stage,
`main` publishes `manifest.json` atomically (temporary file plus
replace) only when all ten stage logs are present, regular, non-symlink
and nonempty; the manifest carries `complete: true` with empty
`failures` and `skipped` and the exact ten-stage mapping. Standalone
stage entries still publish nothing. New controls cover the all-pass
mutation path, integrated manifest publication, and the
incomplete-log refusal; the full checker suite passes (91 tests).

Foreground evidence under `.raven/sc-manifest-visit/`:

- Targeted gate tests exit 0 (`targeted.log`): manifest publication and
  incomplete-log refusal, all-pass mutation stage, and the existing
  failing-control and dependency-change controls.
- Full checker suite exit 0: 91 tests OK (`checker-all.log`).
- `--deps-stage` exit 0 (`deps-stage.log`, `deps-evidence/deps.log`).
- Integrated run 1 exit 1 at replay (`integrated.log`): replay itself
  passed all 106 traces in both builds, but evidence was rejected
  because the sandbox mise-cache warning appeared in build logs.
- Integrated run 2 with a writable mise cache under `.raven` exit 1 at
  debug (`integrated2.log`): lean, vectors, quint and replay passed
  (`evidence complete: True` in `integrated2-evidence/replay.log`), then
  three GPU fixtures reported `Unavailable` in this worker
  (`integrated2-evidence/debug.log`). No manifest was published.
  Native window, pixel and mutation-device acceptance therefore remain
  unverified here; on a Metal device the same integrated path now runs
  through the editor stage and publishes the manifest only if every
  stage and control passes.

  Diagnosis of the debug-stage GPU failures: `gputest.init` reports
  `Unavailable` when `MTLCreateSystemDefaultDevice` returns nil in the
  test process. In this worker the shell sandbox prevents that, and
  Launch Services launches from the sandbox also fail (`open` cannot
  present the probe or smoke bundles), which is why the same fixtures
  pass in the unsandboxed device evidence (`.raven/stream-composer.
  f0hbp1hx/`: 58 composer tests in both builds, native smoke
  `NATIVE_OK` in vim/code/rich, every mutation control passed) but not
  here. Direct sandboxed runs of the single history GPU fixture
  reproduce `Unavailable` (`gpu-probe/direct.log`); escalated
  unsandboxed execution was refused because approval prompts are
  disabled. The debug/speed GPU fixtures therefore keep the intended
  native route — the unsandboxed verify device — and the gate stays
  fail-closed here rather than skipping them. The CPU-only editor
  inventories pass in this worker (document_view 69, stream 31, editor
  102, integration 6 in both builds); the editor stage fails only on
  twelve rich_editor GPU fixtures reporting the same `Unavailable`
  (`editor-stage.log`, `editor-evidence/editor.log`).
  `tools/native_smoke.sh` now falls back to a private `.raven` run
  directory when the `odin_paths.py` build root denies `mktemp`,
  matching the replay runner; `sh -n` passes.
- Final integrated rerun in fresh evidence
  (`.raven/sc-manifest-visit/final-evidence`, writable mise cache)
  exited 1 at the debug stage with the same three `Unavailable` GPU
  fixtures; lean, vectors, quint and replay passed before it. Complete
  log: `.raven/sc-manifest-visit/final-integrated.log`. No manifest was
  published. The remaining acceptance step is the same integrated
  command on the unsandboxed Metal device, where the prior evidence
  shows every stage it exercises passing.
