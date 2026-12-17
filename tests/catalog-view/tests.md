# Catalog view tests

## Current status (supersedes all sections below)

The sections below this one are historical records of earlier runs. Their
exit statuses, test counts and open-blocker statements describe those runs
only and must not be read as the current state. This section is the current
record; it is updated from the fresh verification log of the run that
produced the checked-in sources.

Latest completed verified run before this retry pass (independent review of
`3512595`, `.raven/catalog-view-workflow.log` mtime 2026-12-18 04:55:23,
stage manifest `.raven/catalog-view-run.jp5f_gii/manifest.json`, 112 stages,
verdict pass; commands `mise run build:port-raven`,
`mise exec -- python -B tests/catalog-view/check.py`,
`mise run test:pdf-reader`, `mise run verify:packages`, all exit 0):

| Evidence class | Result in that run |
| --- | --- |
| Toolchain & baseline | PASS: Odin `dev-2026-12-nightly:709b1cf`, Lean 4.36.0, pinned `.raven/raven`, pinned Quint 0.35.0 Rust backend, reference SHA-256s verified, private scratch under the hashed Odin build root. |
| Lean proofs | PASS: `Verified.lean` (158 declarations, 123 theorems) and `Replay.lean` (300 declarations, 126 theorems) axiom-audited with standard axioms only; warnings-as-errors compile exit 0. Integer specifications only; no IEEE, allocator, concurrency or GPU claim. |
| Executable oracle & numeric controls | PASS: 7,747 oracle cases matched across Lean, Odin and the independent Python reference, plus 40 snapshot integration rows in `-o:none` and `-o:speed`, with staged-mirror mutation controls and restoration. |
| Quint models & public replay | PASS: `model.qnt` 20 named + 100 random traces replayed through the real public transitions plus 3 mutation controls; `turns.qnt` 4,122 states. Bounded finite-state coverage only. |
| Native unit & work bounds | PASS for the tests then present: 145/145 in `-o:none` and `-o:speed` with `-vet` and memory tracking; virtual-document work bounds at 100, 1,000,000 and max-u32 pages. |
| Real Metal GPU pixels & lifecycle | PASS for the fixture then present: 11 RGBA captures at 1x and 2x with `MTL_DEBUG_LAYER=1`, 3 pixel controls, GPU failure recovery and 5 lifecycle controls. That fixture had the two gaps in Findings 1-2 below. |
| External consumer | PASS: real `page_images.deck_source` + supplied OCR sidecar over one shared registry/cache with a `Reader` (`consumer: ok`), `otool -L` system libraries only. |
| Production closure & independent gates | PASS: compiler source-export closure (43 local production files, zero test sources), `test:pdf-reader` exit 0, `verify:packages` exit 0. |

That run was rejected in `tests/catalog-view/review.md` for three evidence
omissions, addressed by the retry pass that produced the current sources:

1. Failing-allocator rollback sweeps were missing for `catalog_view`
   registration (`init`/`replace`), `set_highlights`, `prepare` /
   `rd.prepare_pages` (headless and GPU) and publish credit repayment,
   `rd.frame_submit`, and failing-lease `extract`. Added:
   `odin/catalog_view/rollback_test.odin` (8 tests) and
   `test_frame_submit_inflight_rollback` in
   `odin/pdf_reader/rollback_test.odin`. Status: **written, execution
   pending the separate foreground verify step of this pass**; no pass is
   claimed here. Expected native inventory when executed: the previous
   145 tests plus the 8 new catalog tests (the gate counts dynamically).
2. The 1x/2x GPU fixture was single-column 3:4 with no letterbox or
   inter-card gutter check, and the native `clipped_pt` probe sat outside
   cell 0. Fixed in `odin/catalog_view/gpu_test.odin` and
   `tests/catalog-view/pixels.py`: `clipped_pt` now samples cell 0's clipped
   real image, and a 2:1 landscape letterbox phase adds `letterbox` and
   `letterbox-clip` captures at 1x and 2x (clear letterbox, clear gutter,
   fitted patches, clipped fitted image), audited independently in Python.
   Status: **written, execution pending the same verify step.**
3. This file was stale. This section supersedes the historical sections
   below; after the verify step of this pass, replace the two "pending"
   statuses above with that run's commands, exit statuses and log/manifest
   paths, separated by the same evidence classes.

Test-step audit of this pass (file-only, execution pending the same verify
step; no pass claimed): the cache-publish sweep now gates the cache worker
before the armed `prepare`, because the worker allocates bitmaps on the
cache allocator and could otherwise consume the injected failure position
instead of the publish allocations; its success branch opens the gate and
settles. The headless and GPU prepare sweeps' caps were raised (96 to 256
and 128 to 512) so the cap cannot sit below the last registry allocation of
a successful prepare. `check.py` gained `require_rollback_regressions`,
called from `stage_native`: it names all eight catalog rollback tests, the
`frame_submit` case in `odin/pdf_reader/rollback_test.odin`, and the GPU
letterbox/clip probes and capture frames, rejecting missing, commented-out,
assertion-free, or sweep-marker-free versions that the dynamic native count
would otherwise absorb. `test_gate.py` gained
`test_rollback_and_letterbox_regression_inventory` exercising that guard
(missing/hidden/stub/unarmed cases and missing frames must fail). This
test-step pass fixed that control's unmarked-case replacement to remove the
`fail_text`/`fail_regions` markers outright and added the symmetric
`fail_regions` case; the previous replacement still contained the marker as
a substring, so the control could not have failed for the intended reason.

Outstanding integration assumptions are unchanged from the implementation
record: no concrete PDF decoder is exercised (synthetic PDF-kind callbacks
plus a real image-book source), and Bukko host paint integration is
rechecked at embedding time.

## Independent nested-comment control and current verification

The native inventory must not count declarations inside Odin's nested block
comments. `test_nested_comments_cannot_supply_gpu_inventory` first verifies a
matching inventory, then hides the 1x capture test in a nested comment and adds
a replacement declaration to preserve the total count. The gate must reject
the missing named capture. It also checks quoted comment markers and rejects an
unterminated block comment. The comment scanner now tracks nesting and quoted
literals. This control does not establish the correctness of the GPU pixels or
the other acceptance requirements.

Reproduce the foreground checks with `ODIN_BUILD_ROOT=/private/tmp/catalog-view-odin-build`,
resolve the checkout-specific root with `python3 -B scripts/odin_paths.py`, and
set `TMPDIR`, `TMP`, and `TEMP` to a private `run.*` directory under that root.
The directory was removed after the following commands exited; each linked log
contains complete output and its final status:

* `mise exec -- python -B -m unittest discover -s tests/catalog-view -p test_gate.py`:
  exit 0, 11 tests; `.raven/catalog-view-test-turn/selftest.log`.
* `mise run build:port-raven`: exit 0, `.raven/catalog-view-test-turn/build.log`.
* `mise exec -- python -B tests/catalog-view/check.py`: exit 1,
  `.raven/catalog-view-test-turn/catalog.log`; detailed stages and manifest in
  `.raven/catalog-view-run._dopoy2g/`. Lean, oracle and numeric controls passed;
  debug native ran 48 tests with both GPU fixtures unavailable. Optimized native,
  consumer and closure stages were not reached.
* `mise run test:pdf-reader`: exit 1, `.raven/catalog-view-test-turn/reader.log`.
  Viewport tests and reader named and 100 random replays passed; 22 of 76 reader
  native tests failed because Gekko fixtures were unavailable.
* `mise run verify:packages`: exit 0, `.raven/catalog-view-test-turn/packages.log`.
* `mise run test`: exit 1, `.raven/catalog-view-test-turn/full.log`; terminal
  GPU fixtures were unavailable.

The catalog is not ready for acceptance. Shared-cache pressure isolation,
catalog Quint public-transition replay, full GPU overlay and pixel evidence,
and remaining reviewed proof, control, and integration requirements are open.
No production source was changed in this verification turn.

## Independent compiler-root audit and verification

The compiler export audit now accepts an external source only if its resolved
path is within the root reported by `odin root`. Its synthetic baseline accepts
an existing source in that root; controls reject an existing source outside it
and a symlink inside it that resolves outside. The self-test passed (9 tests,
exit 0): `.raven/catalog-view-independent-root-final-selftest.log`. This does
not establish that every file inside the compiler root is an approved source.
The actual compiler-export stage was not reached in this catalog run.

The following foreground verification used `ODIN_BUILD_ROOT=/private/tmp/catalog-view-independent-proof`,
the hashed checkout path from `python3 -B scripts/odin_paths.py`, and a private
`run.*` directory for `TMPDIR`, `TMP`, and `TEMP`:

* `mise run build:port-raven`: exit 0, `.raven/catalog-view-independent-root-build.log`.
* `mise exec -- python -B tests/catalog-view/check.py`: exit 1,
  `.raven/catalog-view-independent-root-catalog.log`; complete stage evidence
  `.raven/catalog-view-run.7en2tth6/combined.log`. Lean audit, oracle and
  numerical controls passed; debug native tests failed because both Gekko GPU
  fixtures returned `Unavailable`. Optimized, consumer and closure stages
  were not reached.
* `mise run test:pdf-reader`: timed out at 300 seconds (wrapper status 124),
  `.raven/catalog-view-independent-root-reader.log`. A child continued writing
  after the timeout marker, so this is not a complete final command log or a
  passing result. The later native output reported unavailable GPU fixtures.
* `mise run verify:packages`: exit 0, `.raven/catalog-view-independent-root-packages.log`.
* `mise run test`: exit 1, `.raven/catalog-view-independent-root-full.log`;
  terminal GPU fixtures returned `Unavailable`.

No production files were changed. Cache-pressure isolation, catalog Quint
public-transition replay, GPU acceptance evidence and remaining reviewed
proof and integration requirements still block acceptance.

## Independent verification of current retry

The compiler-export validator now rejects repeated external sources, including
two paths resolving through a symlink to the same file. The self-test first
accepts a valid local and external source, then requires the specific duplicate
external-source failure for each control. This is synthetic harness coverage;
the catalog gate did not reach the actual compiler-export audit in this run.

The following foreground commands used `ODIN_BUILD_ROOT=/private/tmp/catalog-view-test-turn`,
the hashed checkout root from `python3 -B scripts/odin_paths.py`, and a private
`run.*` directory for `TMPDIR`, `TMP`, and `TEMP`. The directory was removed
after the commands exited. Each log contains the command output and final exit
status:

* `mise exec -- python -B tests/catalog-view/test_gate.py`: exit 0, nine tests;
  `.raven/catalog-view-independent-turn-selftest.log`.
* `mise run build:port-raven`: exit 0;
  `.raven/catalog-view-independent-turn-build.log`.
* `mise exec -- python -B tests/catalog-view/check.py`: exit 1;
  `.raven/catalog-view-independent-turn-catalog.log` and complete stage logs in
  `.raven/catalog-view-run.ua1aileg/combined.log`. The Lean audit, oracle and
  numeric controls passed. Debug native tests ran 47 tests; only the 1x and 2x
  GPU tests were reported failing, both because Gekko returned `Unavailable`.
  The optimized, consumer and closure stages were not reached.
* `mise run test:pdf-reader`: exit 1;
  `.raven/catalog-view-independent-turn-reader.log`. Reader proof and 100
  replayed traces passed, but reader GPU fixtures were unavailable.
* `mise run verify:packages`: exit 0;
  `.raven/catalog-view-independent-turn-packages.log`.
* `mise run test`: exit 1; `.raven/catalog-view-independent-turn-full.log`.
  The terminal GPU fixtures returned `Unavailable`.

The new hide/show regression was included in the debug native run and was not
among its failures; this is not a passing GPU or full acceptance result.
Cache-pressure isolation, catalog public-transition Quint replay, complete GPU
overlay controls and other review gaps remain open. No production source was
changed in this independent test pass.

## Independent verification of shared-validation retry

The source-audit self-test now also checks that an unmarked additional Odin
file under `consumer/` is rejected, and that adding `#+test` restores the
matching baseline. `python3 -B tests/catalog-view/test_gate.py` passed all 9
tests (exit 0). Complete log and status:
`.raven/catalog-view-independent-final-selftest.log`. This checks the audit,
not the new shared target validation or native behavior.

The foreground `mise run build:port-raven`, `mise run test:pdf-reader`,
`mise run verify:packages`, and `mise run test` each exited 1 because Odin
could not create its temporary directory. Complete logs and statuses are
`.raven/catalog-view-independent-final-build.log`,
`.raven/catalog-view-independent-final-reader.log`,
`.raven/catalog-view-independent-final-packages.log`, and
`.raven/catalog-view-independent-final-test.log`. The run resolved the hashed
checkout build root with `ODIN_BUILD_ROOT=/private/tmp/catalog-view-independent-final`
and used a private `run.*` directory for `TMPDIR`, `TMP`, and `TEMP`. The
catalog gate was not run because its matching Raven rebuild failed. The shared
validation change remains uncompiled and acceptance remains blocked by cache
isolation, Quint replay, GPU controls, and remaining proof and closure gaps.
No production source was changed in this pass.

## Independent mixed alias escape control

The source-export self-test now includes a valid local source alongside an
escaping file or directory symlink reported through a different checkout alias.
Each mixed report must fail specifically as a symlink escape, even though the
valid source alone satisfies the expected closure. This covers the alias case
previously identified below; the current validator resolves each ancestor.
`python3 -B tests/catalog-view/test_gate.py` passed 9 tests, exit 0; complete
output and status are in `.raven/catalog-view-alias-mixed-control.log`. It used
`ODIN_BUILD_ROOT=/private/tmp/catalog-view-independent-controls`, a resolved
hashed checkout root, and a private temporary run directory. This is synthetic
harness evidence, not an actual compiler source export.

No production files were changed. The matching Raven build and subsequent
catalog, reader, package and full test gates remain pending for this pass;
the latest implementation verification recorded compiler temporary-directory
failures. Cache-pressure isolation, public Quint replay, complete GPU controls,
and remaining proofs and integration checks continue to block acceptance.

## Compiler export audit controls

The source-export self-test accepts a matching source inventory, then rejects
malformed JSON structures and two paths resolving to the same local source.
The alias control uses a symlink to the baseline source and requires the
specific duplicate-source failure. `python3 -B tests/catalog-view/test_gate.py`
exited 0 (8 tests); the complete output and final status are in
`.raven/catalog-view-alias-audit-selftest.log`. The run resolved a hashed build
root using `ODIN_BUILD_ROOT=/private/tmp/catalog-view-independent-build`, used a
private `run.*` directory for temporary files, and removed that directory.
This verifies the Python harness, not the actual compiler export.

The required matching Raven build and catalog, reader, package and full test
gates remain pending. Previous build attempts failed to create Odin's temporary
directory; the latest build command was rejected before execution. Cache
pressure isolation, public Quint replay, full GPU overlay controls, and the
remaining proof and closure requirements continue to block acceptance. No
production code was changed in this pass.

## External-consumer success marker control

The consumer gate requires exactly one `consumer: ok` line, as the final
output line. A matching fixture passes; substring-only markers, errors after
the marker, duplicate markers, and empty output fail. Reproduce with
`python3 -B tests/catalog-view/test_gate.py`. The foreground run passed seven
tests, exit 0; complete output and status are in
`.raven/catalog-view-consumer-marker-selftest.log`. This is harness evidence,
not a new consumer build or an acceptance result.

The latest implementation report records a failed Raven rebuild because Odin
could not create its temporary directory. The catalog gate requires a
successful matching rebuild; it and the independent reader, package, and full
test checks remain pending for this retry. Cache-pressure isolation, Quint
public-transition replay, GPU overlay controls, and remaining proof and
closure checks still block acceptance. No production source was changed.

## Linked-library audit controls

The external consumer audit now binds the `otool -L` header to the exact
consumer binary and rejects noncanonical library paths, including traversal
out of an allowed system directory. The matching fixture passes and separate
wrong-header and traversal controls fail. `python3 -B
tests/catalog-view/test_gate.py` passed all 6 tests, exit 0; the complete
output and status are in `.raven/catalog-view-test-audit.log`. Scratch was
the supplied private run directory under the resolved Odin build root.
An initial wrapper used zsh's read-only `status` variable and exited 1 before
recording a status; the log was replaced by the complete retry above.

This is harness evidence only; the audit has not been run against a rebuilt
consumer. The matching Raven build, full catalog gate, independent reader
and package checks, and `mise run test` remain pending. Earlier attempts to
create a new private run directory under the resolved root were denied; no
refused command was repeated. The gate remains fail-closed on the outstanding
cache isolation, Quint, GPU, proof and closure requirements.

## Independent platform-guard audit

The source audit now requires the exact `#+build darwin` directive on the
second line of each platform-specific native test, and reports a normal gate
failure for an empty or truncated file. The self-test first accepts a valid
fixture, then rejects empty and truncated files, a commented-out directive,
and a directive broadened to Linux. `python3 -B tests/catalog-view/test_gate.py`
exited 0 (five tests); complete output and final status are in
`.raven/catalog-view-audit-selftest.log`. This checks the harness only.

The matching Raven build and required catalog, reader, package and full test
gates remain pending. The latest implementation attempt could not create its
private scratch directory, and previous build attempts failed to create Odin's
temporary directory. The existing acceptance failure and the cache isolation,
Quint replay, GPU, proof and dependency-closure gaps remain open. No production
source was changed in this retry.

## Independent tester verification

The harness self-test now exercises the source audit against a clean temporary
fixture, then checks that removing a test marker, adding an uninventoried
native test, and adding an unmarked driver each fail for the intended reason.
Restoring the markers returns the fixture to a passing audit. The five Python
self-tests passed (exit 0); complete output and status are in
`.raven/catalog-view-tester-latest-harness.log`. This does not verify native
catalog behavior.

The foreground prerequisite `mise run build:port-raven` exited 1: Odin could
not create its temporary directory. Its complete log and status are in
`.raven/catalog-view-tester-latest-build.log`. The required catalog `check.py`
was not run because that build failed. The independent `mise run
test:pdf-reader`, `mise run verify:packages`, and `mise run test` also each
exited 1 before substantive verification for the same reason; complete logs
and statuses are in `.raven/catalog-view-tester-latest-reader.log`,
`.raven/catalog-view-tester-latest-packages.log`, and
`.raven/catalog-view-tester-latest-test.log`, respectively. The commands used
`ODIN_BUILD_ROOT=/private/tmp/catalog-view-test-builds`, resolved the hashed
checkout root with `scripts/odin_paths.py`, and used a private `run.*` for
`TMPDIR`, `TMP`, and `TEMP`, which was removed afterward.

Acceptance remains blocked by the missing cache-pressure isolation protocol,
public Quint replay and stale-completion coverage, full GPU overlay controls,
and remaining Lean and dependency-closure checks. No production code was
changed in this tester pass.

## Current tester pass

The source audit exempts only `consumer/main.odin`, the intended external
consumer; other Odin files under `consumer/` must have `#+test`. A foreground
Python control ran the unmodified audit successfully, added a temporary
`consumer/audit_control.odin` without the marker, checked that the audit failed
specifically for that file, removed it, and reran the clean audit successfully
(exit 0). This checks the audit only, not the catalog implementation.

The required `mise run build:port-raven` exited 1. Its complete foreground log
and final status are in `.raven/catalog-view-test-current-build.log`: Odin
could not create its temporary directory under the hashed build root, despite
`TMPDIR`, `TMP`, and `TEMP` pointing to a private run directory. The private
run directory was removed. Consequently the dependent `check.py` run is pending;
the prior independent `test:pdf-reader`, `verify:packages`, and `mise run test`
attempts also failed at the compiler temporary-directory step as recorded below.
The latest production changes remain unverified, and the fail-closed acceptance
gaps listed below remain open.

## Current verification attempt

The current implementation and the changes below are **not verified**. The
foreground setup resolved the checkout's hashed build root with
`ODIN_BUILD_ROOT=$ODIN_BUILD_ROOT`, but creating its private
`run.*` directory failed with `PermissionError: [Errno 1] Operation not permitted`.
The setup exited 1 before starting `mise run build:port-raven`; there is no
build log or completion marker. The earlier shell wrapper was rejected by the
command policy before execution. The required build, `check.py`, `test:pdf-reader`,
`verify:packages`, and `mise run test` remain pending. Older workflow logs do not
verify the current source.

The driver now inventories `gpu_test.odin`, requires the inventory to match all
`*_test.odin` files in the package, counts its tests, and sets
`MTL_DEBUG_LAYER=1` for both native configurations. It deliberately fails after
the existing stages until the missing acceptance checks are implemented, so a
partial run cannot report an overall pass. Python syntax was checked with
`ast.parse` (exit 0); no Odin, GPU, or proof command ran in this attempt. The GPU
tests themselves and the updated driver have not been executed.

The blocking gaps in `review.md` remain, including shared-cache pressure isolation,
Quint public-transition replay and stale completions, full GPU pixel and negative
controls, remaining Lean theorems, and acceptance coverage. The existing GPU test
file is partial evidence code, not proof of successful hardware capture.

Status (Retry 11): Retry 10 was verified (29/29 native tests, 20 `check.py` stages,
`test:pdf-reader`, `verify:packages`). Retry 11 added four tests to `regress_test.odin` (rejected
prepare keeps the completion, Escape/miss press repaint, hidden view reads no metadata, registry
bindings via public API). They were **not compiled or run** (program execution needed approval);
`check.py` still lists `regress_test.odin`, so the next verification covers them (expected 33
tests). Gaps in `implementation.md` remain open.

Status (Retry 10): the post-Retry 9 verification run passed 20 `check.py` stages, `test:pdf-reader`
and `verify:packages` (see `review.md`). The Retry 10 edits, including the new
`odin/catalog_view/regress_test.odin` (10 tests, added to `TEST_SOURCES` and `stage_native` in
`check.py`), were **not compiled or run** because program execution needed approval. Still absent:
Quint model and ITF replay, real GPU pixel checks, view/replay/pixel controls and the remaining
acceptance matrix (see `implementation.md`, "Outstanding gaps"). Evidence classes stay separate.
Text below that says "never executed" predates the Retry 9 verification run.

## Tester pass after Retry 26 (not executed)

`mise run build:port-raven` needed approval and was refused, so no stage of `check.py`,
`test:pdf-reader`, `verify:packages` or `mise run test` ran. The Retry 26 edits to `view.odin`
(`set_visible(false)` no longer calls `cache_request(nil)`; `publish` replaces stale demand while the
consumer is off and re-enables only after `registry_protect_readers` succeeds) are uncompiled and
untested, as are Retries 18-25 on top of the last passing run (`.raven/catalog-view-run.axjjezsi`:
20 stages, 37/37 native). No production edits were made by this pass. No regression test covers the
`consumer_off` paths. Still open: quiescence gate and single-key launch, Quint model and ITF replay,
real Metal captures at 1x/2x with `MTL_DEBUG_LAYER=1`, Lean extensions, `check.py` audits and the
remaining acceptance matrix. This work is not approvable.

## Tester pass after Retry 11 (not executed)

`mise run build:port-raven` was refused for approval again, so no stage of `check.py`,
`test:pdf-reader`, `verify:packages` or `mise run test` ran. Nothing from Retry 11 is verified:
the registry binding table, `commit_layout` metadata deferral, dirty marking and completion
restore are unexecuted, and the 33-test expectation is unconfirmed. No production edits were made.
Still open: cache-pressure isolation, Quint/ITF replay, real Metal captures at 1x/2x, Lean
extensions, extra `check.py` audits and remaining acceptance tests. This work is not approvable.

## Tester pass (static only)

The test step also could not execute anything: `mise run build:port-raven` was refused for approval,
and so was every chained command. Only reading was possible. Checked by reading and `grep`:

- Both mutation anchors in `check.py` occur exactly once in `odin/catalog_view/nav.odin`
  (`return min(max(s, lo), hi)` at line 81, `off := u64(id - span.start)` at line 27), so the
  controls' anchor-uniqueness guard should pass.
- `@(test)` counts are 9 in `nav_test.odin` and 10 in `view_test.odin`, 19 in total, matching
  `stage_native`'s expected count and the figure above.
- `check.py` fails closed: non-zero exit, a result set that differs from the case set, and an
  empty predicted mutation set each raise `Fail`.

### Second tester pass (after Retry 3, static only)

`mise run build:port-raven` again needed approval and was not run, so nothing below was executed.
Prior run `.raven/catalog-view-run.wsogmel8` (`manifest.json`, verdict fail) stopped at
`directed case 'N 136 2 168 200 304': reference None` after the four tool-version stages passed.
Checked by hand against the Retry 3 fix (`make_cases` now adds `DIRECTED`):

- `N 0 1 168 200 304` -> 136, `N 136 2 168 200 304` -> 304 (both bounds clamp to 304),
  `N 304 1 168 200 304` -> 168, `W 7 12 8 5` -> `S 1`, `W 7 12 12 5` -> `N`, and
  `F 7 12 2 8 3`, `F 7 12 2 11 1`, `F 7 12 2 10 3` -> `S 10`, `S 11`, `S 11`: all agree with the
  Python reference, so the directed-literal check should now pass.
- The control mirror holds only `odin/page` and `odin/page_catalog`. `nav.odin` imports only
  `../page_catalog`, and `page_catalog` imports only `core:math` and `../page`, so the
  nav-only mirror closes and the oracle driver's `cv`/`grid` imports resolve there.
- The `span` control's predicted set is non-empty (any valid slot with `start > 0`), and
  `top` differs from baseline whenever the clamped offset is not the row top.

Still pending, in order: `lean`, `oracle`, `controls`, `native`, `consumer`, `deps`, then
`mise run test:pdf-reader` and `mise run verify:packages`. Expect compile errors first in
`view.odin`, `pages.odin` and the two test files. None of this is evidence that anything builds
or passes. Production code was not modified.

## Proof (Lean)

`tests/catalog-view/proofs/Verified.lean`: checked window slot (sound, complete, inverse, unique,
no wrap, rejection outside), four-arrow focus step (exact saturated moves, edge stability, empty
and zero-column rejection), row bounds (`row * cols <= i < (row + 1) * cols`, `row < rowCount`),
nearest reveal (legal, ordered endpoints, idempotent, preserves optimal offsets, moves to the
nearest endpoint, row containment for fitting rows, viewport containment for oversized rows).
Pending: `.raven/raven lean prove`, olean build with warnings as errors.

## Executable comparison

`check.py` generates one case set (about two thousand directed cases plus seeded random cases,
seed 12345) and compares three independent producers line by line: the Lean oracle, the public
Odin procedures (`tests/catalog-view/oracle/main.odin`, staged without its `#+test` line exactly
three directories below the checkout root, built with `-vet`) and a Python reference. Literal
directed cases pin the design example (136, 304, 168). Pending.

## Negative controls

Staged mirror with a matching baseline first, then one mutation at a time: nearest-offset
always aligned to the top (the first Down of the `[7,12)` example gives 168, not 136) and a
window slot that omits the span base. Each must build and run successfully and differ from
the baseline in exactly the Python-predicted case set (a non-empty predicted set is required).
Pending.

## Native tests (`odin test odin/catalog_view`, debug `-o:none` and `-o:speed`, `-vet`)

Memory tracking and fail-on-bad-memory defines are set. Nineteen tests: nine pure
(`nav_test.odin`) and ten against the real cache worker, registry and reader (`view_test.odin`):
handle generations and replace, arrow reveal on the design example, wheel bubbling at both ends,
pointer activate / Enter / Escape, Select lasso and single-use extraction, hidden view inertness,
window-only demand with frame budget and manual retirement on a one-million-page source, close
while loading with a shared reader, Ready thumbnails moved into a frame as leases, bad-input
setters leaving state intact. Pending. The cache is headless, so these do **not** exercise
Metal drawing.

## Consumer and package closure

`tests/catalog-view/consumer/main.odin` (shared registry and cache with a real Reader) built with
`-collection:emaki=odin -vet` and run; `deps.py` closure with the required and forbidden
directories of the design. Pending.

## Not covered (no test exists)

Quint model and ITF replay, stale-completion directed traces with a gated worker, hardware
captures at 1x and 2x with `MTL_DEBUG_LAYER=1`, overlay and lasso pixel checks, cache-pressure
isolation, failing-allocator sweeps, `Gpu_Inject` partial-encode paths, the large-document work
gate for `max u32`, two catalogs plus a reader on distinct sources. See `implementation.md`.

## Tester run (retry 4 verification attempt)

`mise run build:port-raven` was refused for approval in the tester sandbox, so
nothing was executed: no build, no `check.py` stage, no `test:pdf-reader`, no
`verify:packages`. Every "Pending" above remains pending; there is no passing
evidence and no log. Order to run: `mise run build:port-raven`, then
`mise exec -- python -B tests/catalog-view/check.py`, then `mise run test:pdf-reader`
and `mise run verify:packages`. The Not-covered list above is unchanged and each
item is still a gap against the acceptance criteria.

## Tester run (retry 5 verification attempt)

`mise run build:port-raven` again required approval and was not granted, so no
command was executed: no build, no `check.py` stage, no `test:pdf-reader`, no
`verify:packages`. There is no log and no passing evidence. Retry 5 Lean edits
(`focusStep_none_of_zero_cols` plain `simp`, `_hM` rename) are unverified. All
"Pending" items and the "Not covered" list remain open gaps. Commands to run, in
order: `mise run build:port-raven`; `mise exec -- python -B tests/catalog-view/check.py`;
`mise run test:pdf-reader`; `mise run verify:packages`.

## Tester run (retry 6 verification attempt)

`mise run build:port-raven` required approval and was not granted, so nothing was
executed: no build, no `check.py` stage, no `test:pdf-reader`, no `verify:packages`.
There is no log and no passing evidence. By reading only: `Oracle.lean` no longer calls
`String.trim`; `loop` maps `\n`, `\r` and `\t` to spaces, splits on spaces and filters empty
tokens, using only `String.map`, `splitOn`, `isEmpty` and `intercalate`. Whether it compiles
under the installed Lean is unverified. All "Pending" items and the "Not covered" list stay
open. Order to run: `mise run build:port-raven`; `mise exec -- python -B tests/catalog-view/check.py`;
`mise run test:pdf-reader`; `mise run verify:packages`.

## Tester run (retry 9 verification attempt)

`mise run build:port-raven` and `mise exec -- python -B tests/catalog-view/check.py`
both required approval and were not granted. Nothing was executed: no build, no
`check.py` stage, no `odin test`, no `test:pdf-reader`, no `verify:packages`. There is
no log and no passing evidence for the Retry 9 `view.odin` changes. The last passing
`check.py` run (20 stages, `.raven/catalog-view-run.kexeyi6c`) predates them. The
"Not covered" list and the open findings 1, 2, 3, 5, 6, 8, 9, 10 in `implementation.md`
remain open gaps. Order to run: `mise run build:port-raven`;
`mise exec -- python -B tests/catalog-view/check.py`; `mise run test:pdf-reader`;
`mise run verify:packages`.

## Tester run (retry 16 verification attempt)

`mise run build:port-raven` required approval and was not granted, so nothing was
executed: no build, no `check.py` stage, no `odin test`, no `test:pdf-reader`, no
`verify:packages`. There is no log and no passing evidence for the Retry 16 `prepare`
reorder in `view.odin`. Retry 15 was reported as passing the previous verification
(by the implementer's note, not re-confirmed here). Production was not modified. The
"Not covered" list and the open gaps in `implementation.md` (cache-pressure isolation,
Quint/ITF replay, real Metal gputest at 1x/2x, remaining Lean theorems, `check.py`
audits, remaining acceptance matrix) stay open. Order to run:
`mise run build:port-raven`; `mise exec -- python -B tests/catalog-view/check.py`;
`mise run test:pdf-reader`; `mise run verify:packages`; `mise run test`.

## Tester run (retry 17 verification attempt)

`mise run build:port-raven` required approval and was not granted, so nothing was
executed: no build, no `check.py` stage, no `odin test`, no `test:pdf-reader`, no
`verify:packages`. There is no log and no passing evidence for the Retry 17 test
additions (`test_select_press_survives_a_pane_origin_move`,
`test_cancelled_press_never_activates_on_release`, strengthened
`test_browse_press_is_retired_by_an_origin_move`; expected native count 37). If they fail,
the failing `reason`/`release_capture`/capture-clear assertion indicates a behaviour gap
in `view.odin`, not a test bug to be weakened. Production was not modified. The open gaps
(cache-pressure isolation, Quint/ITF replay, real Metal gputest at 1x/2x, remaining Lean
theorems, `check.py` audits, remaining acceptance matrix) stay open; the change is not
approvable on this evidence. Order to run: `mise run build:port-raven`;
`mise exec -- python -B tests/catalog-view/check.py`; `mise run test:pdf-reader`;
`mise run verify:packages`; `mise run test`.

## Tester run (retry 22 verification attempt)

`mise run build:port-raven` required approval and was not granted, so nothing was
executed: no build, no `check.py` stage, no `odin test`, no `test:pdf-reader`, no
`verify:packages`. No log exists for the Retry 22 `publish` edit (`cache_set_visible(false)`
plus `consumer_off` instead of `cache_request(nil)`). A read-only inspection of
`odin/catalog_view/view.odin` `publish` (lines ~1413-1439) found the Retry 21 syntax damage
repaired and the new code well-formed, but that is not compile evidence. The last executed
state remains the earlier run (20/20 stages, 39/39 native, `test:pdf-reader` 76/76,
`verify:packages` pass), which predates Retries 18-22. There is still no test for the
`consumer_off` re-enable path. Production was not modified. Open gaps (full cache-pressure
protocol, Quint/ITF replay, real Metal gputest at 1x/2x, remaining Lean theorems,
`check.py` audits, remaining acceptance matrix) stay open; not approvable on this evidence.
Order to run: `mise run build:port-raven`; `mise exec -- python -B tests/catalog-view/check.py`;
`mise run test:pdf-reader`; `mise run verify:packages`; `mise run test`.

## Tester run (retry 23 verification attempt)

`mise run build:port-raven` again required approval and was not granted, so nothing was
executed: no build, no `check.py` stage, no `odin test`, no `test:pdf-reader`, no
`verify:packages`. The Retry 23 edits to `set_visible` and `publish` (consumer stays off
until `publish` re-protects; `cache_request` failure re-disables) are uncompiled and
untested, and no regression test covers the `consumer_off` recovery paths. The last executed
state (20/20 stages, 39/39 native, `test:pdf-reader` 76/76, `verify:packages` pass)
predates Retries 18-23. Production was not modified. Open gaps are unchanged: full
cache-pressure protocol, Quint/ITF replay, real Metal gputest at 1x/2x, remaining Lean
theorems, `check.py` audits, remaining acceptance matrix. Not approvable on this evidence.
Order to run: `mise run build:port-raven`; `mise exec -- python -B tests/catalog-view/check.py`;
`mise run test:pdf-reader`; `mise run verify:packages`; `mise run test`.

## Gated worker regressions

Run `odin test odin/catalog_view -vet -debug -o:none -define:ODIN_TEST_NAMES=catalog_view.test_hidden_worker_completion,catalog_view.test_reader_reissues_before_poll -out:.raven/hidden-none` and repeat with `-o:speed` and a separate output path.

Both tests passed in both modes with memory tracking enabled. A real worker returns
a bitmap despite cancellation while a reader holds the source open. The first
test checks immediate withdrawal of public demand, processing without uploading,
and a new generation when the catalog becomes visible again. The second test
requests the same 120-pixel thumbnail from the reader before polling. It blocks
the new render, polls the old result alone, checks the pending generation and
then verifies the new generation and pixel marker through a cache lease.
These CPU tests do not exercise GPU submission or cache pressure.
# Verification retry: current checkout

The required `mise run build:port-raven` exited 1 before producing a verified
Raven binary: Odin reported that it could not create its temporary directory.
Complete foreground log and final status: `.raven/catalog-view-test-build.log`.
The commands used `ODIN_BUILD_ROOT=/private/tmp/catalog-view-verification-builds`,
resolved the checkout build root with `python3 -B scripts/odin_paths.py`, and
set `TMPDIR`, `TMP`, and `TEMP` to a private `run.*` directory under that root;
the run directory was removed afterward. The required `check.py` run remains
pending because its prerequisite build failed.

Independent foreground checks also exited 1 with the same Odin temporary
directory error, before their substantive tests: `mise run test:pdf-reader`
(`.raven/catalog-view-test-test-pdf-reader.log`), `mise run verify:packages`
(`.raven/catalog-view-test-verify-packages.log`), and `mise run test`
(`.raven/catalog-view-test-test.log`). Each log includes the final exit status.

The harness now checks the test-only source markers under this test directory,
requires both named GPU test entry points, and repeats the clean Odin oracle
after mutation controls. Python `ast.parse` passed for the edited driver and
the current staged oracle has `#+test`; these are syntax/inventory checks only.
The modified driver and GPU tests have not been executed. The existing explicit
acceptance failure remains: public Quint replay, cache-pressure isolation, full
GPU overlay controls, and remaining Lean and closure checks are not gated.

# Independent verification retry

The acceptance result remains **fail / incomplete**. The reviewed cache-pressure
protocol, public Quint replay, full GPU overlay controls, and remaining Lean and
dependency checks are not established by the existing gate. No production files
were changed in this retry.

The build prerequisite was run in the foreground with `ODIN_BUILD_ROOT` set to
`/private/tmp/catalog-view-test-builds`, with a private `run.*` directory for
`TMPDIR`, `TMP`, and `TEMP`. `mise run build:port-raven` exited **1**: Odin
reported that it could not create its compiler temporary directory. The complete
output and numeric status are in `.raven/catalog-view-test-build-foreground.log`.
The default hashed root also denied creation of the private run directory before
the build could start. The catalog driver was not run because its prerequisite
failed; `test:pdf-reader`, `verify:packages`, and `mise run test` remain pending.

The driver now rejects extra or missing mutation-baseline cases, requires the
native runner to confirm memory tracking and Metal validation, and checks exact
allowed dependency directories rather than accepting similarly prefixed paths.
A foreground Python syntax and targeted harness check exited **0**, testing all
7,720 baseline cases plus missing/extra cases and invalid closure entries; its
complete output and status are in `.raven/catalog-view-test-harness-check.log`.
This does not execute Odin, prove the implementation, or establish GPU coverage.


## Current independent test retry

The acceptance result remains **incomplete**. The dependency-closure gate now
requires expected directories in its output, rejects duplicates and unexpected
entries, and checks each resolved directory remains inside the checkout. This
is only a directory-level check; it does not replace the missing compiler
source-list and linked-library audits.

`python3 -B` exercised the closure validator with a matching baseline and four
negative controls (empty output, missing directory, duplicate directory and an
unexpected similarly named directory). It exited **0**; the complete output and
status are in `.raven/catalog-view-closure-control.log`.

For the required build, `python3 -B scripts/odin_paths.py` resolved the checkout
root to `$ODIN_BUILD_ROOT/catalog-view-tree.IdeS6Pyj-24b62274e2e8`.
The following foreground `mktemp -d "$root/run.XXXXXXXX"` exited **1** with
`Operation not permitted`; consequently `mise run build:port-raven` did not run
and no build log was created. The tool output is the complete evidence for this
setup failure. The catalog gate, independent reader and package checks, and
`mise run test` remain pending for this checkout. Prior build attempts also
failed, so they do not establish a current prerequisite.

Cache-pressure isolation, Quint replay, full GPU overlay controls, remaining
Lean proofs and dependency-closure audits are still blocking acceptance. No
production code was modified in this retry.

## Independent gate self-test

`python3 -B tests/catalog-view/test_gate.py` exited **0**; the complete output
and exit status are in `.raven/catalog-view-gate-selftest-current.log`. The
test enumerates small legal scroll offsets and independently calculates row
overlap and minimum displacement, including viewports taller than the whole
document. It also checks that the result comparator accepts a matching baseline
and rejects missing, extra, changed, duplicate and malformed evidence. The
catalog gate now runs this self-test before its toolchain checks. This finite
enumeration is neither a Lean proof nor an Odin integration test.

For this retry, `python3 -B scripts/odin_paths.py` exited **0** and resolved
`$ODIN_BUILD_ROOT/catalog-view-tree.IdeS6Pyj-24b62274e2e8`.
Creating `run.XXXXXXXX` there with `mktemp -d` exited **1** with `Operation
not permitted`; that command's tool output is the complete setup evidence.
The required build did not run, so the catalog gate and subsequent independent
`test:pdf-reader`, `verify:packages`, and `mise run test` remain pending. The
acceptance gate remains fail-closed and the gaps above remain open.

# Verification retry: harness controls

The acceptance verdict remains **fail / incomplete**. The current retry adds
independent harness checks for empty or duplicate comparison inputs, an extra
expected result, and incomplete, duplicate, unexpected, or symlink-escaping
production closure evidence. These checks exercise the verification code, not
the catalog's ownership or rendering behavior.

* `python3 -B tests/catalog-view/test_gate.py`: exit 0, three tests;
  complete log `.raven/catalog-view-test-harness.log`.
* `mise run build:port-raven`: exit 1; complete log
  `.raven/catalog-view-test-retry-build.log`. The retry set
  `ODIN_BUILD_ROOT=/private/tmp/catalog-view-build`, resolved the hashed root
  with `python3 -B scripts/odin_paths.py`, and set `TMPDIR`, `TMP`, and `TEMP`
  to a private run directory under that root. Odin still reported that it could
  not create its compiler temporary directory. The private run was removed.

The original configured build root also rejected creation of the private run
directory before the build started. Since a matching Raven rebuild failed, the
catalog gate, `test:pdf-reader`, `verify:packages`, and `mise run test` are
pending for this retry. The earlier stage logs above do not establish acceptance
of the current checkout. In particular, public Quint replay, shared-cache
pressure isolation, complete GPU overlay controls, and remaining proof and
closure requirements remain open as described in `review.md` and
`implementation.md`.

# Independent verification retry: native summary controls

The native gate now requires exactly one complete successful Odin test-runner
summary with the expected test count, in addition to the existing memory and
Metal validation markers. Its matching baseline and negative controls cover a
failed summary, duplicate summaries, missing markers, skipped tests, missing
summary, and an incorrect count. `python3 -B tests/catalog-view/test_gate.py`
exited 0 (4 tests); complete output and status:
`.raven/catalog-view-harness-selftest.log`. These are harness tests, not proof
that the native catalog tests or GPU captures pass.

The foreground verification retry is recorded in
`.raven/catalog-view-test-verification.log`: `mise run build:port-raven`,
`mise run test:pdf-reader`, `mise run verify:packages`, and `mise run test`
each exited 1 because Odin could not create its compiler temporary directory.
`mise exec -- python -B tests/catalog-view/check.py` was not run because its
required matching Raven rebuild failed. The private scratch directory was
created under the hashed Odin build root and removed after the commands.

Acceptance remains blocked by the shared-cache isolation protocol, public
Quint transition replay, full GPU overlay controls, and remaining proof and
dependency-closure checks described in the existing review. No production
source was changed in this retry.

## Independent verification retry: oracle evidence syntax

The oracle result parser now requires a well-formed W, F, or N case and a
result of the corresponding shape. Its baseline checks all 7,720 generated
reference cases, and negative controls reject empty, truncated, wrong-kind,
and invalid result lines. `python3 -B tests/catalog-view/test_gate.py` exited 0
(four tests); complete output and final status are in
`.raven/catalog-view-parser-selftest.log`. This is a harness check, not an
execution of the Lean or Odin oracle.

The required foreground `mise run build:port-raven` exited 1 because Odin could
not create its compiler temporary directory. Complete output and final status:
`.raven/catalog-view-parser-build.log`. The run used a private directory under
the hashed root obtained from `scripts/odin_paths.py` with
`ODIN_BUILD_ROOT=/private/tmp/catalog-view-parser-build`, and removed that run
afterward. The catalog gate was not run without its successful prerequisite;
the independent reader, package, and full test checks are pending for this
retry. The existing acceptance failure and previously documented cache,
Quint replay, GPU, proof, and dependency-closure gaps remain open. No production
source was modified.

## Independent verification retry: symlinked checkout parent

Added a source-export harness regression covering both canonical and symlinked
checkout paths, with a matching local-source baseline and explicit escaping
symlink controls. `python3 -B tests/catalog-view/test_gate.py` exited **0**
(9 tests); complete log and exit status:
`.raven/catalog-view-independent-symlink-final.log`. This exercises the audit
with synthetic reports; it does not validate a compiler export.

The audit still has a limitation: when its supplied root is canonical but a
reported source uses an unrelated symlink alias to that root, an escaping
source through that alias is treated as external. If another valid source
supplies the expected closure, that escape is not independently rejected.
This needs a fail-closed origin policy and a matching control before treating
the export audit as complete.

`mise run build:port-raven` exited **1** because Odin could not create its
compiler temporary directory. Complete output and exit status:
`.raven/catalog-view-independent-current.log`. The run resolved the hashed
checkout root with `ODIN_BUILD_ROOT=/private/tmp/catalog-view-independent-check`
and used a private run directory for `TMPDIR`, `TMP`, and `TEMP`. The catalog
gate was not run without the required successful rebuild. `test:pdf-reader`,
`verify:packages`, and `mise run test` remain pending in this retry. Cache
isolation, public Quint replay, GPU controls, and remaining proof and closure
requirements remain blocking. No production files were changed.

## Independent verification: contradictory native summaries

The native-output validator now requires exactly one test summary, including
failed summaries. The regression first accepts a matching successful baseline,
then rejects an additional failing summary before or after it. This checks the
evidence parser only; it does not execute native or GPU tests.

With `ODIN_BUILD_ROOT=/private/tmp/catalog-view-odin`, the run resolved the
hashed checkout root through `scripts/odin_paths.py` and set `TMPDIR`, `TMP`,
and `TEMP` to a private run directory. `mise exec -- python -B
tests/catalog-view/test_gate.py` exited **0** (9 tests). `mise run
build:port-raven`, `mise run test:pdf-reader`, `mise run verify:packages`, and
`mise run test` each exited **1** because Odin could not create its temporary
directory. The full output and individual exit statuses are in
`.raven/catalog-view-test-independent.log`. The catalog gate was not run
without its matching successful Raven rebuild. The ordered-highlight GPU test
and the current Lean and native changes therefore remain unverified.

Acceptance remains blocked by cache-pressure isolation, public Quint replay,
full GPU controls, and remaining proof and closure checks. No production
source was changed in this verification retry.

## Independent verification: native evidence markers

The native output validator now requires the observed complete runner memory
tracking line and Metal validation line. A matching baseline succeeds; controls
with diagnostics merely mentioning either phrase are rejected. Reproduce with
`mise exec -- python -B tests/catalog-view/test_gate.py`: 9 tests, exit 0,
complete log and final status `.raven/catalog-view-test-markers.log`. This is a
parser check, not evidence of GPU execution.

Using `ODIN_BUILD_ROOT=/private/tmp/catalog-view-verification`, the hashed root
from `scripts/odin_paths.py`, and a private run directory for TMPDIR, TMP and
TEMP, the foreground verification produced the following completed results in
`.raven/catalog-view-marker-verification.log`:

* `mise run build:port-raven`: exit 0.
* `mise exec -- python -B tests/catalog-view/check.py`: exit 1. The rebuilt
  Raven Lean audit, Lean oracle, numeric comparisons and controls passed, but
  both catalog GPU tests failed because the Gekko fixture returned Unavailable.
  The optimized native and later consumer/closure stages were not reached.
  Complete stage evidence and verdict are in
  `.raven/catalog-view-run.yq5gy0_6/combined.log`.
* `mise run test:pdf-reader`: exit 1, with Metal fixtures unavailable. Its
  reader proof and model stages passed before the native failures.
* `mise run verify:packages`: exit 0.
* `mise run test`: exit 1, with terminal GPU fixtures unavailable.

The marker syntax is based on observed runner output and may require updating
if the runner's log format changes. Acceptance remains blocked by the GPU
failure and the cache isolation, catalog Quint replay, proof and other gaps
listed in the existing review. No production source was modified.

# Independent verification: test-only source directives

The production compiler-source audit now rejects `#+test` when it follows
another build directive. Its synthetic matching source passes, and the new
`#+build darwin` / `#+test` control fails as intended. This is a harness
control, not evidence that the compiler export was reached in this run.

Reproduce from the checkout using `ODIN_BUILD_ROOT=/private/tmp/catalog-view-independent-final`,
the hashed root from `python3 -B scripts/odin_paths.py`, and a private `run.*`
directory under that root for `TMPDIR`, `TMP`, and `TEMP`. The complete
foreground output and individual final statuses are in
`.raven/catalog-view-independent-final.log`:

* `mise exec -- python -B tests/catalog-view/test_gate.py`: exit 0 (9 tests).
* `mise run build:port-raven`: exit 0.
* `mise exec -- python -B tests/catalog-view/check.py`: exit 1. Lean audit,
  oracle comparisons and numeric controls passed; the debug native run failed
  because both GPU fixtures reported `Unavailable`. Optimized native,
  consumer and closure stages were not reached. Full gate evidence:
  `.raven/catalog-view-run.4n8_d_r4/combined.log`.
* `mise run test:pdf-reader`: exit 1; reader GPU fixtures reported
  `Unavailable` after its proof and model checks.
* `mise run verify:packages`: exit 0.
* `mise run test`: exit 1; terminal GPU fixtures reported `Unavailable`.

Acceptance remains blocked by shared-cache pressure isolation, catalog Quint
public-transition replay, GPU acceptance evidence, and the remaining proof and
closure requirements documented in the review. No production files were
changed in this retry.

# Independent verification: external source existence

The compiler-source export validator now rejects nonexistent or non-Odin
external files instead of silently accepting them as toolchain sources. Its
synthetic test first accepts an existing external Odin source alongside the
local baseline, then deletes it and requires the intended failure. This does
not establish that an existing external source belongs to the toolchain.

The foreground run used `ODIN_BUILD_ROOT=/private/tmp/catalog-view-tester-current`,
resolved the checkout root using `python3 -B scripts/odin_paths.py`, and used a
private `run.*` directory for `TMPDIR`, `TMP`, and `TEMP`, removed on exit.
Complete output and individual final statuses are in
`.raven/catalog-view-tester-current.log`:

* `mise exec -- python -B tests/catalog-view/test_gate.py`: exit 0 (9 tests).
* `mise run build:port-raven`: exit 0.
* `mise exec -- python -B tests/catalog-view/check.py`: exit 1. The Lean audit,
  oracle comparisons and numeric controls passed; both debug GPU tests failed
  because the Gekko fixture returned `Unavailable`. Optimized native, consumer,
  and source-export stages were not reached. Complete gate evidence is
  `.raven/catalog-view-run.ly9nhru9/combined.log`.
* `mise run test:pdf-reader`: exit 1; reader GPU fixtures were unavailable.
* `mise run verify:packages`: exit 0.
* `mise run test`: exit 1; terminal GPU fixtures were unavailable.

The catalog remains unapproved: cache-pressure isolation, catalog Quint
public-transition replay, full GPU acceptance controls, and other review gaps
remain open. No production files were modified for this verification.

# Independent verification: native test inventory

The native inventory now strips comments before counting test annotations and
checking the two named GPU capture declarations. The harness self-test accepts
a matching ten-test baseline, then requires the intended missing-capture failure
when either declaration is commented out; it separately checks the count after
a removal. This is a source-inventory control, not evidence that a capture
test actually renders or that its assertions are adequate. The comment stripper
is not a full Odin lexer, so this check does not establish semantic discovery.

Reproduce using `ODIN_BUILD_ROOT=/private/tmp/catalog-view-independent-20261216`,
resolve the hashed build root with `python3 -B scripts/odin_paths.py`, and use a
private `run.*` directory beneath it for `TMPDIR`, `TMP`, and `TEMP`. The run
removed its private directory after completion. Complete foreground command
output and final statuses: `.raven/catalog-view-independent-inventory.log`.

* `mise exec -- python -B tests/catalog-view/test_gate.py`: exit 0 (10 tests).
* `mise run build:port-raven`: exit 0.
* `mise exec -- python -B tests/catalog-view/check.py`: exit 1. Lean audit,
  oracle comparison, and numeric mutation controls passed. Debug native tests
  reported 48 tests and two failures: the 1x and 2x GPU fixtures returned
  `Unavailable`. Optimized native, consumer, and closure stages were not
  reached. Complete gate log: `.raven/catalog-view-run.85sywrk5/combined.log`.
* `mise run test:pdf-reader`: exit 1; reader GPU fixtures returned `Unavailable`.
* `mise run verify:packages`: exit 0.
* `mise run test`: exit 1; terminal GPU fixtures returned `Unavailable`.

Acceptance remains closed: shared-cache pressure isolation, catalog Quint
public-transition replay, full GPU overlay controls and other review findings
remain unresolved. No production source was modified in this retry.

# Independent verification: literal inventory control

The native inventory masks quoted Odin literals as well as comments before
counting tests or looking for GPU declarations. A matching baseline passes;
controls replace each GPU declaration with identical text inside a raw string
and add a replacement test to preserve the count. Each fails specifically for
the missing GPU declaration. An unterminated literal also fails closed. This is
an inventory control, not evidence that a capture actually validates pixels.

The foreground run set `ODIN_BUILD_ROOT=/private/tmp/catalog-view-independent-literal`,
resolved the checkout-specific root with `python3 -B scripts/odin_paths.py`, and
used and removed a private `run.*` directory for `TMPDIR`, `TMP`, and `TEMP`.
Complete output and final statuses are under `.raven/catalog-view-independent-literal/`:

* `mise exec -- python -B tests/catalog-view/test_gate.py`: exit 0, 12 tests (`selftest.log`).
* `mise run build:port-raven`: exit 0 (`build.log`).
* `mise exec -- python -B tests/catalog-view/check.py`: exit 1 (`catalog.log`,
  detailed evidence `.raven/catalog-view-run.llfy2hvl/combined.log`). Lean,
  oracle, and numeric controls passed; the debug suite ran 49 tests and both
  GPU tests failed because Gekko returned `Unavailable`. Optimized tests,
  consumer, and dependency closure stages were not reached.
* `mise run test:pdf-reader`: exit 1 (`reader.log`); GPU fixtures returned
  `Unavailable`.
* `mise run verify:packages`: exit 0 (`packages.log`).
* `mise run test`: exit 1 (`full.log`); terminal GPU fixtures returned
  `Unavailable`.

The catalog remains unapproved: shared-cache pressure isolation, catalog
Quint public-transition replay, complete GPU evidence and other reviewed
integration requirements remain open. No production sources were modified.

# Focus arithmetic boundary verification

The oracle now includes three fixed cases with a maximum `u32` column count,
including a nonzero range start. Two downward moves overflow a 32-bit local
addition before saturation; the independent harness control verifies that a
wrapping calculation disagrees with the fixed expected results. The upward
case checks saturation at the nonzero start. These are pure query checks, not
public-transition replay or a proof of the view's integration.

Reproduce with `ODIN_BUILD_ROOT=/private/tmp/catalog-view-focus-test`, resolve
the checkout-specific root with `python3 -B scripts/odin_paths.py`, and set
`TMPDIR`, `TMP`, and `TEMP` to a private `run.*` directory under that root.
Complete foreground output and final statuses are in
`.raven/catalog-view-focus-test/`:

* `mise exec -- python -B tests/catalog-view/test_gate.py`: exit 0, 13 tests
  (`selftest.log`).
* `mise run build:port-raven`: exit 0 (`build.log`).
* `mise exec -- python -B tests/catalog-view/check.py`: exit 1 (`catalog.log`;
  detailed evidence `.raven/catalog-view-run.5r460v_k/combined.log`). Lean,
  executable oracle and numerical controls passed; the debug native run failed
  because both GPU fixtures returned `Unavailable`. Optimized native and later
  consumer and closure stages were not reached.
* `mise run test:pdf-reader`: exit 1 (`reader.log`), with GPU fixtures unavailable.
* `mise run verify:packages`: exit 0 (`packages.log`).
* `mise run test`: exit 1 (`full.log`), with terminal GPU fixtures unavailable.

Acceptance remains blocked by shared-cache pressure isolation, catalog Quint
public-transition replay and stale-completion coverage, GPU evidence and the
remaining reviewed integration requirements. No production source was edited.

# Independent reference check and foreground verification (2026-12-16)

Added `test_window_and_focus_references_against_enumerated_pages` in
`test_gate.py`. It derives expected window slots and arrow destinations from
concrete page lists, covering empty and reversed ranges, varying column counts,
partial rows, and boundaries. This checks the Python reference, not public
catalog transitions or the missing Quint replay.

Run from the checkout with `ODIN_BUILD_ROOT=/private/tmp/catalog-view-odin-build`;
resolve `python3 -B scripts/odin_paths.py`, create a private `run.*` directory
there, and set `TMPDIR`, `TMP`, and `TEMP` to it. Run the following in order:

| Command | Exit | Result |
| --- | --- | --- |
| `mise run build:port-raven` | 0 | Pinned Raven rebuilt. |
| `mise exec -- python -B tests/catalog-view/check.py` | 1 | 14 harness tests, Lean, oracle and numeric controls passed. Debug native ran 49 tests; both GPU fixtures returned `Unavailable`. Optimized native and subsequent stages did not run. |
| `mise run test:pdf-reader` | 1 | GPU fixtures returned `Unavailable`. |
| `mise run verify:packages` | 0 | Package verification passed. |
| `mise run test` | 1 | Terminal GPU fixtures returned `Unavailable`. |

Complete command output and final statuses: `.raven/catalog-view-independent-current.log`.
Catalog stage logs and manifest: `.raven/catalog-view-run.if1o3m65/combined.log`.
The private scratch directory was removed after the foreground commands exited.
Acceptance remains blocked by shared-cache pressure isolation, public Quint
transition replay including stale completion, full GPU controls, and remaining
proof and integration checks. No production files were changed by this test pass.

# Independent verification, 2026-12-16

The catalog is **not accepted**. The test inventory now rejects duplicated
test declarations and bare test markers; the harness self-test includes a
passing matching baseline and controls for both defects. No production source
was changed in this verification turn.

The commands below ran in the foreground with `ODIN_BUILD_ROOT` set to
`/private/tmp/catalog-view-build`, a private `run.*` directory created below
the checkout-specific path returned by `python3 -B scripts/odin_paths.py`, and
`TMPDIR`, `TMP`, and `TEMP` pointing there. The run directory was removed after
the commands completed. The complete command output and final statuses are in
`.raven/catalog-view-independent-test-current.log`.

| Command | Exit | Result |
| --- | --- | --- |
| `mise run build:port-raven` | 0 | Pinned Raven rebuilt. |
| `mise exec -- python -B tests/catalog-view/check.py` | 1 | Harness self-test, Lean audit, Lean/Odin oracle, and numerical controls passed. Debug native run: 50 tests, 2 GPU fixture initializations returned `Unavailable`. Optimized native, consumer, and dependency stages were not reached. Complete stage evidence: `.raven/catalog-view-run.autazjki/combined.log`. |
| `mise run test:pdf-reader` | 1 | Reader proof and model stages ran; GPU tests failed with fixture `Unavailable`. |
| `mise run verify:packages` | 0 | Package verification passed. |
| `mise run test` | 1 | Terminal GPU fixtures returned `Unavailable` (13 of 24 tests failed); later suite stages were not established. |

The fail-closed acceptance guard remains necessary. Shared-cache pressure
isolation, catalog public-transition Quint replay including stale completion,
full GPU pixel controls, and other outstanding proof and closure obligations
still require implementation and successful verification. Passing partial
stages do not establish these requirements.

# Independent native evidence control, 2026-12-16

The native evidence validator now rejects an Odin test-runner `[ERROR] ---`
line even if the output also contains an otherwise matching successful summary.
The harness self-test first accepts a matching baseline, then requires the
specific error-report failure for contradictory evidence. This is a log
validation control; it does not replace GPU pixel checks or prove isolation.
No production source was edited in this test pass.

Reproduce from the checkout by setting `ODIN_BUILD_ROOT` to
`/private/tmp/catalog-view-test-run`, resolving the checkout-specific root with
`python3 -B scripts/odin_paths.py`, and setting `TMPDIR`, `TMP`, and `TEMP` to
a private `run.*` directory under that root. The run removed that directory.
Commands ran in the foreground in the order below; the complete output and
final statuses are in `.raven/catalog-view-tester-error-control.log`.

| Command | Exit | Evidence |
| --- | --- | --- |
| `mise run build:port-raven` | 0 | Pinned Raven rebuilt. |
| `mise exec -- python -B tests/catalog-view/check.py` | 1 | Harness self-test, Lean audit, oracle and numeric controls passed. Debug native tests failed because both GPU fixtures reported `Unavailable`; optimized native and later stages were not reached. Detailed log: `.raven/catalog-view-run.50zw6g74/combined.log`. |
| `mise run test:pdf-reader` | 1 | GPU fixtures reported `Unavailable`. |
| `mise run verify:packages` | 0 | Package verification passed. |
| `mise run test` | 1 | Terminal GPU fixtures reported `Unavailable`. |

Acceptance remains blocked by shared-cache pressure isolation, public Quint
transition replay including stale completion, complete GPU evidence, and the
other outstanding proof and integration requirements in `review.md`.

# Independent GPU inventory control (2026-12-16)

The GPU inventory check now requires the capture's test marker to be at the
start of a line, matching the rule used to count native declarations. The
harness accepts a matching baseline and rejects each capture when its marker
is moved mid-line and another test preserves the count. This checks the source
inventory only; it does not establish that GPU tests render or verify pixels.
No production source was changed in this test pass.

To reproduce, set `ODIN_BUILD_ROOT=/private/tmp/catalog-view-independent-check-20261216`,
resolve the checkout-specific root with `python3 -B scripts/odin_paths.py`,
create a private `run.*` directory under it, and set `TMPDIR`, `TMP`, and
`TEMP` to that directory. The foreground run removed its scratch directory
after completion. Full output and individual exit statuses are recorded in
`.raven/catalog-view-independent-marker-check.log`:

| Command | Exit | Result |
| --- | --- | --- |
| `mise exec -- python -B tests/catalog-view/test_gate.py` | 0 | 15 harness tests passed. |
| `mise run build:port-raven` | 0 | Pinned Raven rebuilt. |
| `mise exec -- python -B tests/catalog-view/check.py` | 1 | Lean audit, oracle and numerical controls passed; debug native failed because both GPU fixtures returned `Unavailable`. Optimized and subsequent stages were not reached. Full gate log: `.raven/catalog-view-run.88wisjk7/combined.log`. |
| `mise run test:pdf-reader` | 1 | Reader GPU fixtures returned `Unavailable`. |
| `mise run verify:packages` | 0 | Package verification passed. |
| `mise run test` | 1 | Terminal GPU fixtures returned `Unavailable`. |

Acceptance remains blocked by shared-cache pressure isolation, catalog Quint
public-transition replay including stale completion, complete GPU evidence,
and the remaining proof and integration requirements documented in the review.

### Virtual document work

The native test test_virtual_document_work opens 100, 1,000,000 and
4,294,967,295 virtual pages with a fixed 248 by 200 viewport, 120 point
cards and a 32-cell budget. It scrolls to the middle and end via wheel.
At each position the cache worker blocks for 32 warm prepare/abort cycles.
The test checks every owner metadata ID, the worker metadata and render ID,
span membership, one outstanding job, eventual completion and no synchronous
render. View allocations use a separate tracking allocator. Its peak excludes
registry, cache and ticket costs. The headless test does not measure GPU time.

Each CATALOG_WORK row records document size, position index, owner metadata
calls, wanted keys, cumulative worker metadata calls and renders, cumulative
view allocations, peak view bytes, cell capacity, and mean warm prepare plus
abort time in nanoseconds. The gate checks the nine rows in each build,
including the odd last row at max-u32. Time is diagnostic. The gate enforces
work and storage bounds independently of machine load.
