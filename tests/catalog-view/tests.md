# Catalog view tests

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
