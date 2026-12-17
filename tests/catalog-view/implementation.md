# Catalog view implementation record

## Non-finite metadata regression

The reviewed fallback invariant now has a public snapshot regression for NaN
and infinity in either metadata dimension. All four cases use the 3:4 fallback;
the new test passed in the debug run. This is coverage only and does not repair
the shared-cache protocol.

Foreground verification used a private run under the hashed build root with
`ODIN_BUILD_ROOT=/private/tmp/catalog-view-builds`. `mise run build:port-raven`
exited 0 (`.raven/catalog-view-nonfinite-build.log`). The catalog gate exited 1
(`.raven/catalog-view-nonfinite-check.log`; stage evidence and manifest under
`.raven/catalog-view-run.5bycmm6o/`). Lean audit, oracle and numeric controls
passed; 51 of 53 debug tests passed, with both GPU fixtures unavailable. Later
catalog stages did not run. `mise run test:pdf-reader` exited 1 on unavailable
GPU fixtures (`.raven/catalog-view-nonfinite-test-pdf-reader.log`);
`mise run verify:packages` exited 0 (`.raven/catalog-view-nonfinite-verify-packages.log`);
and `mise run test` exited 1 on unavailable terminal GPU fixtures
(`.raven/catalog-view-nonfinite-test.log`). All logs include final exit markers.
Cache-pressure isolation, public Quint replay, complete GPU controls and the
remaining review findings still block acceptance. Recheck the geometry API and
shared-cache assumptions at integration.

## Empty geometry demand withdrawal

The reviewed invariant is that an empty effective clip or page range has no
thumbnail demand. `set_viewport` and `set_range` now withdraw the previous
window immediately when either becomes empty, without waiting for `prepare`.
The public-transition regression checks withdrawal and subsequent republishing.
The existing withdrawal path can still clear shared cache deferrals; this change
does not implement the required cache-pressure isolation protocol.

Foreground verification: `mise run build:port-raven` exited 0 (complete log
`.raven/catalog-view-current-agent-build.log`). The catalog gate exited 1
(`.raven/catalog-view-current-agent-check.log`, complete stage evidence in
`.raven/catalog-view-run.ew8k2ton/combined.log`). Lean, executable oracle and
numeric controls passed; the debug native run executed 52 tests, including the
new regression, with only the two GPU fixtures failing at `gt.init` with
`Unavailable`. Optimized and later stages were not reached. Independent
`mise run test:pdf-reader` exited 1 on unavailable GPU fixtures (complete log
`.raven/catalog-view-current-agent-test-pdf-reader.log`); `mise run
verify:packages` exited 0 (`.raven/catalog-view-current-agent-verify-packages.log`);
and `mise run test` exited 1 on unavailable terminal GPU fixtures
(`.raven/catalog-view-current-agent-test.log`). Quint catalog replay, cache
pressure isolation, complete GPU evidence and the other review gaps remain
open. Recheck geometry and shared-cache assumptions at integration.

## Invalid dimension fallback regression

The reviewed layout invariant is that nonpositive metadata dimensions use the
same 3:4 aspect as absent metadata. A public snapshot regression now covers
zero and negative width and height independently. It passed in the debug
native run (51 tests, with the two GPU fixtures failing as unavailable).
Non-finite metadata is not covered by this test.

Foreground verification used a private run under a hashed build root in
`/private/tmp`. The complete command log and exit markers are in
`.raven/catalog-view-invalid-dimensions.log`. `mise run build:port-raven`
exited 0; `check.py` exited 1 at the unavailable GPU fixtures, with complete
stage evidence in `.raven/catalog-view-run.l49rzvok/combined.log`. Its Lean
audit, oracle and numerical controls passed; optimized and later stages did
not run. `mise run test:pdf-reader` exited 1 on unavailable GPU fixtures after
100 reader replay traces passed; `mise run verify:packages` exited 0; and
`mise run test` exited 1 on unavailable terminal GPU fixtures.

The cache isolation protocol, catalog Quint replay, complete GPU evidence and
other findings in `review.md` remain open. Recheck the geometry API and shared
cache assumptions at integration. This regression does not establish acceptance.

## Stale release hover regression

The reviewed invariant is that a Browse release from a stale frame still
releases host capture, cannot activate a page, and updates hover from the
release position and current clip. The clip-change regression now releases
outside the new clip and checks that hover clears. It passed in the debug
native suite; this adds coverage and does not repair the cache protocol.

Foreground verification: `mise run build:port-raven` exited 0 (complete log
`.raven/catalog-view-this-turn-build.log`). The catalog gate exited 1
(`.raven/catalog-view-this-turn-check.log`, with complete stage evidence in
`.raven/catalog-view-run.nmqxxbg7/combined.log`): Lean and oracle stages
passed, and 47 of 49 debug native tests passed; both GPU fixtures reported
`Unavailable`. Optimized and later catalog stages did not run. Independent
`mise run test:pdf-reader` exited 1 on unavailable GPU fixtures
(`.raven/catalog-view-this-turn-test-pdf-reader.log`); `mise run
verify:packages` exited 0 (`.raven/catalog-view-this-turn-verify-packages.log`);
and `mise run test` exited 1 on unavailable terminal GPU fixtures
(`.raven/catalog-view-this-turn-test.log`).

Acceptance remains incomplete: cache-pressure isolation, Quint public
transition replay, full GPU controls and remaining proof and closure gates
need implementation and verification. Recheck the final geometry API and
shared-cache behavior at integration.

## Invalid key regression and verification

The reviewed input invariant is that an invalid key enum is rejected without
consumption when the view is focused, while unfocused input bubbles before
argument validation. The existing navigation test now exercises both cases and
checks that focus remains unchanged. This is a regression test only; it does
not implement the missing shared-cache protocol.

Foreground verification, with private scratch under the resolved hashed Odin
build root, completed with the following statuses. The full command output and
individual exit markers are in `.raven/catalog-view-turn-verification.log`.

* `mise run build:port-raven`: exit 0.
* `mise exec -- python -B tests/catalog-view/check.py`: exit 1. The Lean audit,
  oracle comparison and numeric controls passed. The debug native suite ran
  49 tests; only the two GPU fixtures failed, reporting `Unavailable`. The
  new assertions passed. Complete stage output is in
  `.raven/catalog-view-run.e9fk8__y/combined.log`; later catalog stages were
  not reached.
* `mise run test:pdf-reader`: exit 1; 22 GPU fixtures reported `Unavailable`.
* `mise run verify:packages`: exit 0.
* `mise run test`: exit 1; 13 terminal GPU fixtures reported `Unavailable`.

Acceptance remains incomplete: registry-wide single-job scheduling and cache
pressure isolation, public Quint replay and stale-completion coverage, full GPU
overlay controls, and the remaining proof and dependency checks are not gated.
The fail-closed acceptance guard remains in place. Recheck the geometry API and
shared-cache assumptions at integration.

## Highlight rectangle capacity retry

Reviewed invariant: the sum of highlight rectangle counts never exceeds the
configured capacity, and rejection leaves the previously owned highlights
unchanged. `set_highlights` now checks each count against remaining capacity
before adding it, avoiding signed integer overflow. The new transactional
regression passed in the debug native run (49 tests, with only the two GPU
fixture tests failing). This does not implement cache-pressure isolation.

Foreground verification and complete output: `.raven/catalog-view-agent-verification.log`.
`mise run build:port-raven` exited 0; the catalog gate exited 1 at debug native
tests because both Gekko GPU fixtures returned `Unavailable` (stage evidence:
`.raven/catalog-view-run.rot6y7rc/combined.log`). Its Lean audit, oracle and
numeric controls passed; optimized tests and subsequent gate stages did not
run. `mise run test:pdf-reader` exited 1 on unavailable GPU fixtures;
`mise run verify:packages` exited 0; `mise run test` exited 1 on unavailable
terminal GPU fixtures. Cache-pressure isolation, public Quint replay, complete
GPU controls and the remaining integration obligations remain outstanding.
Recheck the geometry package and shared-cache assumptions at integration.

## Empty-document regression and current verification

Reviewed invariant: an empty source has no focused page, cells, hit, or
thumbnail demand; navigation bubbles and an empty prepared frame remains
host-owned. Added `test_empty_document_has_no_focus_hits_or_demand`. It passed
among the 48 debug tests, although the native stage failed on the two GPU
fixtures reporting `Unavailable`.

The matching `mise run build:port-raven` exited 0 (complete log
`.raven/catalog-view-retry-build.log`). `check.py` exited 1 at `native-none`;
the complete log is `.raven/catalog-view-run.mwg9d985/combined.log` and the
wrapper status is in `.raven/catalog-view-retry-check.log`. Lean, executable
oracle and numeric controls passed; optimized native, consumer and closure
stages were not reached. `mise run test:pdf-reader` exited 1 on unavailable
GPU fixtures after its parity, Lean and randomized replay stages; complete log
`.raven/catalog-view-retry-test-pdf-reader.log`. `mise run verify:packages`
exited 0 (log `.raven/catalog-view-retry-verify-packages.log`). `mise run test`
exited 1 on unavailable terminal GPU fixtures (log
`.raven/catalog-view-retry-test.log`).

Acceptance remains incomplete: the shared-cache pressure isolation protocol,
catalog Quint public-transition replay and full GPU overlay controls are not
implemented or gated. The guard in `check.py` remains in place. Recheck the
geometry package and shared-cache assumptions at integration.

## Current retry: hide/show job regression

Reviewed invariant: hiding a catalog removes its pending thumbnail demand; a
subsequent show and prepare must issue a distinct generation and eventually
make that thumbnail ready. Added `test_hide_show_reissues_cancelled_thumbnail`
using the real cache, registry, worker gate and public view transitions. This
does not establish shared-consumer isolation or the stale-result cases.

The foreground build command was rejected before execution because its scratch
cleanup used `rm -rf`; it produced no terminal status or complete log. The new
test has not been compiled or run. The latest completed workflow gate remains
exit 1, with complete output in
`.raven/catalog-view-run.69zpzt7i/combined.log`. Quint replay, cache-pressure
isolation, GPU overlay controls and the other acceptance gaps remain open.
The verifier must run the ordered checks in the approved design and recheck
the geometry and shared-cache assumptions at integration.

## Maximum-overlap proof

`Verified.lean` now characterizes maximum row and viewport intersection:
for a reachable row with positive possible overlap, legal offsets attain the
maximum exactly in the clamped reveal interval. This includes zero scroll
when the viewport covers the document. It is an integer theorem, not a proof
of floating-point rendering or degenerate zero overlap. Cache isolation,
replay, and GPU gaps remain open; this result does not establish acceptance.

The pinned Raven build exited 0; full output is
`.raven/catalog-view-current-build.log`. The catalog gate exited 1; full
output and stage evidence are in `.raven/catalog-view-current-check.log` and
`.raven/catalog-view-run.3ah4wx65/combined.log`. The Lean audit, oracle and
numeric controls passed, but both real GPU tests reported Gekko fixture
`Unavailable` in this sandbox. The gate stopped at debug native tests; speed,
consumer and closure stages were not reached. Independent reader and package
checks and the full suite were not run in this attempt.

## Shared target validation

Reviewed invariant: reader and catalog frame preparation reject the same invalid
target before requesting cache demand or creating a ticket, with the same error
precedence. `reader_prepare` now calls the target validation already used by
`prepare_pages`; both use the registry's cache, which is bound to the reader's
cache at initialization. This removes the duplicated validation noted in the
review. The change has not been compiled or tested.

The foreground `mise run build:port-raven`, `mise run test:pdf-reader`,
`mise run verify:packages`, and `mise run test` each exited 1 because Odin
could not create its compiler temporary directory. The catalog check was not
run because the matching Raven build failed. Complete output and exit statuses
are in `.raven/catalog-view-shared-validation.log`. The prior workflow gate
still fails closed; cache isolation, Quint replay, GPU overlay controls, and
the remaining proof and closure checks remain outstanding. Recheck the final
geometry API and shared-cache behavior at integration.

## Current retry: compiler export symlink validation

Invariant: a compiler source reached through any alias of the checkout must
not escape the canonical checkout, including through an intermediate directory
symlink. `validate_source_export` now checks resolved ancestors as well as the
lexical paths. The self-test covers an intermediate-directory escape with
different aliases for the source and checkout. The existing alias and source
symlink controls also pass.

`mise exec -- python -B tests/catalog-view/test_gate.py` exited 0 (9 tests);
complete log and exit status: `.raven/catalog-view-harness-latest.log`.
`mise run build:port-raven`, `mise run test:pdf-reader`, `mise run
verify:packages`, and `mise run test` each exited 1 because Odin could not
create its compiler temporary directory. The catalog gate was not run because
the required matching Raven build failed. Complete outputs and statuses are
in `.raven/catalog-view-implementation-latest.log`. The acceptance guard and
the outstanding isolation, Quint replay, GPU, proof and integration gaps in
the review remain. Recheck the final geometry API and cache behavior at
integration; this harness fix does not resolve those gaps.

## Current retry: row product bounds

The reviewed arithmetic invariant is that a row boundary formed by multiplying
two u32-bounded natural numbers is strictly below 2^64. `row_product_u64` proves
that bound and `row_successor_product_u64` applies it to the next row when the
successor itself is u32-bounded. The latter premise must be checked against the
final geometry integration; these results do not establish the maximum-overlap
reveal theorem or the complete cache isolation protocol.

The foreground Lean check exited 0; complete output and status are in
`.raven/catalog-view-retry-lean.log`. The required `mise run build:port-raven`
exited 1 because Odin could not create its compiler temporary directory; its
complete output and status are in `.raven/catalog-view-retry-build.log`. The
catalog gate and independent checks were not run without a matching rebuilt
Raven. The acceptance guard remains in place, and the Quint replay, cache
isolation, GPU controls, integration checks and remaining proof obligations
are still outstanding.

## Current retry: widened focus bound

Reviewed invariant: the local focus index plus a u32 column count fits in a
u64 before the saturated focus step narrows its result. Added
`focus_intermediate_bound` to `proofs/Verified.lean`. This does not establish
the outstanding row-product or maximum-overlap theorems, nor does it change
the catalog implementation.

Verification remains incomplete. `mise run build:port-raven` exited 1 because
Odin could not create its compiler temporary directory; the complete build
output and status are in `.raven/catalog-view-current-verification.log`.
The subsequent check used the old Raven binary and was interrupted while its
Lean proof stage was running, so it has no final exit status and is not passing
evidence. Its partial stage logs are in `.raven/catalog-view-run.tkbafgn8/`.
`mise run test:pdf-reader`, `mise run verify:packages`, and `mise run test`
each exited 1 on the compiler temporary-directory failure; complete output and
statuses are in `.raven/catalog-view-independent-verification.log`. Private
scratch was resolved under `ODIN_BUILD_ROOT=/private/tmp/catalog-view-builds`
and cleaned after each attempt. The theorem itself has not been verified.
The acceptance guard remains in place: shared-cache pressure isolation, public
Quint replay, GPU overlay controls, remaining proofs and closure checks are
still outstanding. Recheck the final geometry API and cache behavior at
integration.

## Current retry: lasso origin regression

Reviewed invariant: a Select gesture projects all samples using the pane origin captured at press time, even if the pane moves before release. `test_select_press_survives_a_pane_origin_move` now compares the completed stroke against a copied control stroke made before moving the pane, including the `Lasso_Done` event and every normalized sample. The borrowed control samples are copied before the next mutation.

Verification: `mise run build:port-raven` exited 1 because Odin could not create its compiler temporary directory. The catalog gate used the pre-existing Raven binary and exited 1 at `native-none`: 46 tests ran, with the two GPU tests failing because `gputest` reported `Unavailable`; the new lasso regression was not among the failures. Lean proof, oracle comparison and both numeric controls passed in this run, but these do not establish a matching rebuilt baseline. The complete combined log and individual stages are `.raven/catalog-view-implement-verification.log` and `.raven/catalog-view-run.ubfchuzv/`. `mise run test:pdf-reader`, `mise run verify:packages`, and `mise run test` each exited 1 on the compiler temporary-directory error. The acceptance gate remains incomplete: cache-pressure isolation, Quint public-transition replay, GPU overlay controls, and remaining Lean and closure checks are still outstanding. Recheck the geometry worker's final API and shared-cache behavior at integration.

## Current retry: nearest-reveal uniqueness

Reviewed invariant: among all offsets in the optimal reveal interval, the chosen
offset is the unique one with minimum absolute displacement from the original
scroll. `proofs/Verified.lean` now states and proves this as
`nearest_unique_minimum`, using `displacement` to express absolute difference.
This is an interval-clamping theorem; it does not prove the outstanding
max-overlap equivalence or row-product bounds.

The required `mise run build:port-raven` exited 1 before compiling because Odin
could not create its temporary directory. Complete output and status:
`.raven/catalog-view-current-build.log`. A catalog check was attempted using
the pre-existing `.raven/raven`; its Lean proof, olean and Lean oracle stages
exited 0, including the new theorem. The process was interrupted during the
Odin oracle build, so the overall check is incomplete and is not a pass. Its
output is `.raven/catalog-view-current-catalog.log`, and its stage logs are
under `.raven/catalog-view-run.k52cqr8u/`; the interrupted outer wrapper did
not record a numeric catalog exit status. The required matching rebuilt Raven
and executable Lean/Odin comparison remain pending.

Independent `mise run test:pdf-reader`, `mise run verify:packages`, and
`mise run test` each exited 1 on the same compiler temporary-directory error;
their complete outputs and statuses are respectively
`.raven/catalog-view-current-reader.log`, `.raven/catalog-view-current-packages.log`,
and `.raven/catalog-view-current-test.log`. Scratch was created under the
resolved hashed build path using `ODIN_BUILD_ROOT=/private/tmp/catalog-view-builds`
and removed on exit. Cache-pressure isolation, Quint public-transition replay,
GPU overlay controls and the other gaps in the review remain blocking. Recheck
the geometry worker's final API and shared-cache behavior at integration.

## Registry guard correction and verification attempt

`registry_subscribe_mailbox`, `registry_release_consumer`, and `registry_frames`
now reject nil, uninitialized, and copied registry owners before dereferencing
their fields. A catalog regression exercises nil and uninitialized owners. This
is a narrow guard correction; it does not implement cache-pressure isolation.

Verification is pending. `mise run build:port-raven` exited 1 because Odin could
not create its compiler temporary directory. Complete output is in
`.raven/catalog-view-implementation-build.log`. The catalog gate, independent
reader/package gates, and `mise run test` were not run after this change. The
cache isolation, Quint replay, GPU controls, Lean and closure gaps recorded in
the review and the fail-closed check remain unresolved. The new guard test has
not been compiled or executed.

## Current retry: snapshot lifetime and clip regression

The GPU test now saves the first page identity before `prepare`, because its
snapshot cell slice is borrowed only until the next mutation. Added a Browse
capture regression for a clip-only viewport change and stale release. Neither
edit has been compiled or run.

`mise run build:port-raven` exited 1: Odin could not create a temporary
directory under `/private/tmp/catalog-view-odin-builds/emaki-93dde711cb38`.
The command output was captured by the tool, not to a complete log file. The
subsequent verification gates were not run. The isolation protocol, Quint
replay, GPU controls, Lean extensions and other gaps in review.md remain open;
the acceptance gate remains fail-closed.

## Current retry: unchanged viewport

Reviewed invariant: an identical viewport preserves the hit transform, hover, and clean
paint state; a successful mutating entry still expires a borrowed completion. `set_viewport`
now returns after `begin` when the validated pane and target are unchanged and metadata is
current. Deferred metadata still takes the normal layout path. Added
`test_identical_viewport_keeps_hover_and_clean_frame`.

This edit is unverified. The foreground build command was rejected before execution by the
shell command policy because its cleanup trap contained an `rm` command. It produced no log
or terminal exit status; no verification command was run in this retry. The separate
verification must run the full sequence in `design.md`. The cache-pressure protocol,
Quint public-transition replay, full GPU overlay controls, remaining Lean proofs and closure
audits, and acceptance coverage remain blocking. The prior workflow log's check.py exit 1
and complete log `.raven/catalog-view-run.nulxg7cn/combined.log` document those gaps.
Recheck the final geometry API and shared-cache behavior at integration.

## Current retry: viewport frame correction (unverified)

The reviewed invariant is that one viewport mutation advances the geometry frame at most once,
while any changed layout, origin, or effective clip invalidates an older Browse press. When
`commit_layout` already advanced the frame, `set_viewport` no longer advances it a second time
for the same mutation. A regression test changes both the pane origin and width and expects one
advance. This is a narrow correction; it does not resolve the blocking findings in `review.md`.

Verification is pending. The initial `mise run build:port-raven` exited 1 because the compiler
could not create its temporary directory under the default build root; that invocation's output
was captured only in the tool transcript, not a complete log file. A second foreground build with
`ODIN_BUILD_ROOT` under `.raven` also failed to create the compiler's temporary directory; its
output is in `.raven/catalog-view-build-current.log`. The shell then exited 1 on zsh's read-only
`status` variable, so the log has no completion marker and is not passing evidence. The private
scratch directory was cleaned. No catalog tests or required independent gates were run in this
retry. Cache-pressure isolation, Quint replay, GPU captures, the remaining Lean proofs, control
audits, and acceptance coverage remain outstanding. Recheck the geometry worker's final API and
invariants at integration.

## Retry 27 (latest, unverified)

Fixes for the three Retry 26 regressions in `odin/catalog_view/view.odin`. Not compiled or run: shell approval for `odin test` was refused, so the verifier must run it.
- `publish` recovery: a `consumer_off` view on a visible pane replaces its demand while disabled, then re-enables the consumer and calls `cache_request` again so the jobs start. The old path called `cache_set_visible(true)` after the request and never dispatched, leaving placeholders permanently.
- `registry_protect_readers` now runs after that launch, so in-flight generations are older than the refreshed reader ages.
- `snapshot.wanted` is empty while `consumer_off` is set, so a hidden or disabled view no longer reports stale demand.

Still absent: the full cache-pressure isolation protocol (quiescence gate, single-key launch, `age<=g`, credit repayment, `State.scheduled`), the Quint model and Rust-backend ITF replay, Gekko gputest verification, the extra Lean theorems, the `check.py` audits and the remaining regression and acceptance tests, including recovery tests for hide, show and prepare. The change is not complete and should not be approved on this evidence.

## Retry 25 (latest, unverified)

One edit, not compiled or run (shell approval refused): `view.odin` `set_visible` no longer
clears `consumer_off` on hide and does not touch the cache consumer while it is off. A
consumer left holding unprotected demand after a failed `cache_request` therefore stays out of
the cache union across hide/show until a successful non-empty `publish` re-enables it. This
addresses finding 1(a) only. Findings 1(b)/(c) (hide still calls `publish(v, nil)` when
`v.demand` is non-empty, and disabling still clears shared deferrals), the rest of the
isolation protocol, the Quint model and ITF replay, real Metal gputest, the Lean theorems, the
`check.py` audits and the missing tests are still open. Do not approve on this evidence.

## Retry 24 (unverified)

Scope: one defect from the Retry 23 review. Nothing was compiled or run (program execution
needs approval that was not granted), so the verifier must run `mise run build:port-raven`,
`check.py`, `mise run test:pdf-reader`, `mise run verify:packages` and `mise run test`.

`odin/catalog_view/view.odin` `publish`:
- A failed `pc.cache_request` now always disables this consumer (`cache_set_visible(false)`,
  `consumer_off = true`). `cache_request` installs the demand before it can fail, so the old
  `was_off`-only guard left unprotected demand in the core union.
- An empty publication while `consumer_off` returns `.None` without re-enabling the consumer or
  calling `cache_request(nil)`. The old path briefly re-enabled unprotected demand and could
  clear shared deferrals and dispatch peer jobs.

No regression test was added for these two paths because the change could not be compiled here.

Still open and not started in this retry (unchanged from Retry 23): the rest of the
cache-pressure isolation protocol (quiescence gate, single-key launch, reader-side protection,
visibility-only withdrawal, local refusal suppression, credit repayment, `State.scheduled`), the
Quint model and Rust-backend ITF replay, real Metal `gputest` 1x/2x captures with
`MTL_DEBUG_LAYER=1`, the remaining Lean theorems, the extra `check.py` audits and the
acceptance-matrix tests listed in `review.md`.

---

## Retry 12 (latest)

Trigger: the Retry 11 verification (`.raven/catalog-view-workflow.log`) compiled and ran
everything and failed in exactly one place: `pdf_reader.test_init_rollback_registry`
(`expected e.reg.consumer_releases to be 1, got 0`). Cause: Retry 11 made `reader_init` call the
allocating `registry_bind` *before* `cache_register`, so an injected registry allocation failure
returned without the consumer-release count the existing rollback test expects per failure.

Fix (`odin/pdf_reader/reader.odin`): `reader_init` now checks `registry_source_compatible`
(non-allocating, prevents the `cache_register` trap), registers the consumer, then calls
`registry_bind`. A bind failure releases the consumer, counts `consumer_releases`, flushes and
returns the error, exactly like a subscription failure. The later `registry_unbind` calls stay
valid. Also `apply_outcome` in `view.odin` now sets `v.dirty` for Cancelled/Overflow/Invalid.

**Not compiled or run in this session** (program execution needed approval that was not
granted). Pending for the verifier: `mise run build:port-raven`, `check.py`,
`mise run test:pdf-reader` (the previously failing stage), `mise run verify:packages`,
`mise run test`.

Still-open gaps, stated honestly and not started in Retry 12: cache-pressure isolation protocol,
Quint model and Rust-backend ITF replay, real Metal `gputest` 1x/2x captures, remaining Lean
theorems (`nearestAB` uniqueness, row-product bounds), extra `check.py` audits and the remaining
acceptance-matrix tests listed in `review.md`.

---

Workflow catalog-view-session-2, step `implement`, Retry 11 (after the Retry 10 rejection in
`review.md`). Retry 10 itself was verified by the separate run
(`.raven/catalog-view-run.b1f9n846`: 20 `check.py` stages, 29/29 headless native tests in debug
and speed with `-vet` and memory tracking, `test:pdf-reader`, `verify:packages`, all exit 0).

## Evidence state for Retry 11

**Nothing was compiled or run in this session.** Every command that executes a program (`odin`,
`mise`, `python3`, chained shell) needed approval and none was granted, so the edits below were
made with file tools only. Pending for the verifier: `mise run build:port-raven`, `check.py`,
`mise run test:pdf-reader`, `mise run verify:packages`, `mise run test`. Expect possible compile
errors in the new tests (`regress_test.odin`, last four tests) and in the named-result `defer`
restores in `view.odin`.

## Changed in Retry 11 (unverified)

| Review item | Change |
| --- | --- |
| 2 private-symbol shortcut | `registry_source_compatible` / `registry_source_live` no longer read `pdf_cache`'s private `Source_Rec` table. `Registry` now owns a `bindings` table (id, state, table, refcount) maintained through new public `registry_bind` / `registry_unbind`. `reader_init` binds before `cache_register` (so a conflicting live binding returns `Bad_Input` instead of trapping) and unbinds on every failure path and in `reader_release`; the catalog `view_build` / `view_destroy` do the same. Both query procs fail closed (`false`) on nil or uninitialized registries. Consumers registered behind the registry's back are not tracked (documented). |
| 5.1 eager metadata | `commit_layout` uses `FALLBACK_ASPECT` and no `page_meta` call while the view is hidden or its outer clip is empty, and records `meta_stale`. `set_visible(true)` and any layout commit that becomes visible and unclipped refresh the cells (the same-geometry shortcut is skipped while `meta_stale`). |
| 5.2 missing repaint | `apply_outcome` sets `v.dirty` for every non-`None` outcome (Escape, cancel, Invalid, Overflow, Activate, Lasso_Done). `pointer_down` sets `dirty` and `invalidate` when a miss press (clip miss or gutter) retires an active capture. |
| 5.3 premature `begin(v)` | `prepare`, `set_viewport`, `set_card_size`, `set_range` snapshot the pending completion and restore it on any error return; `set_mode` restores it on `Invalid`; `set_highlights` calls `begin(v)` only after validation and allocation succeeded. |

New tests in `odin/catalog_view/regress_test.odin` (4): rejected `prepare` keeps a pending
`Lasso_Done` extractable; Escape and a miss press retiring a lasso mark the view dirty; a hidden
view reads no metadata until shown; registry bindings conflict/live/unbind through the public API
(`init` with a conflicting state returns `Bad_Input`, nil registry fails closed).

## Outstanding gaps (unchanged, still blocking)

1. Cache-pressure isolation protocol (`design.md` lines 85-97): quiescence gate, single-key
   launch, protection touches, visibility-only withdrawal, local refusal suppression, dispatch
   credit repayment, `State.scheduled`. Not implemented.
2. Quint model, Rust-backend ITF replay (named + 100 random), stale-completion traces and replay
   mutation controls. Not written.
3. Real Metal GPU verification with Gekko `gputest` at 1x/2x and `MTL_DEBUG_LAYER=1`. Not written;
   `pages.odin` GPU paths remain unexercised.
4. Lean: `nearestAB` unique minimum displacement / max-overlap equivalence / row-product bounds.
5. `check.py`: mirror dependency digests, view/replay/pixel controls, post-control rerun,
   `otool -L`, source-list and symlink audits.
6. Acceptance matrix: `page_images.deck_source`, non-empty extract parity, edge-case matrix,
   failing-allocator and `Gpu_Inject` sweeps, two-catalog + reader sharing, 100/1M/max-u32 work gate.
7. Nits from `review.md`: shared `validate_target`, `set_card_size` negative clamp, `set_viewport`
   double frame bump, `push_rects_f64` f32 cast.

---

# Earlier record (Retry 10 and before)


Workflow catalog-view-session-2, step `implement`, Retry 10 (after the Retry 9 rejection in
`review.md`). This record replaces the earlier "never compiled" text.

## Evidence state

* **Executed by the verification step after Retry 9** (`.raven/catalog-view-workflow.log`,
  `.raven/catalog-view-run.zcyfkgka`): all 20 `check.py` stages (Lean prove/olean, 7,720-case
  oracle, 2 nav controls, 19 headless native tests in debug and speed with `-vet` and memory
  tracking, headless consumer, `deps.py`), `mise run test:pdf-reader` and
  `mise run verify:packages`, all exit 0.
* **Not executed in this Retry 10 session.** Every command that runs a program (`odin`, `mise`,
  `python3`) required approval and none was granted, so the edits below were made with file
  tools only and were **never compiled or run**. Expect the separate verification to find compile
  errors, especially in `regress_test.odin` and in the `rd.registry_source_*` helpers, which read
  the private `Source_Rec` fields of `pc.Page_Bitmap_Cache.sources` (`id`, `source`) from
  another package.

## Changed in Retry 10 (unverified)

| Review item | Change |
| --- | --- |
| 4 `Enter` in Select | `key(.Enter)` returns early unless mode is Browse; Browse sets `release_capture` only when the gesture was active before and is inactive after. No `begin(v)` on inert Select Enter. |
| 5 source-id conflict | New `rd.registry_source_compatible` (in `odin/pdf_reader/registry.odin`) reads the live cache source table; `init` and `replace` return `Bad_Input` on a conflicting state/table before `cache_register` can trap. |
| 5 `set_viewport` | Validates `pixels/logical` scale and its `f32` image (finite, positive) before any state change; advances `frame` when the outer clip or pane origin changes. |
| 5 `prepare` | Calls `begin(v)` first (expires an unconsumed completion); translates both endpoints once and skips cells whose translated rect collapses or is non-finite. |
| 5 hover | `pointer_down` updates hover on clip miss and on Invalid/Overflow; `pointer_up` updates hover also after Cancelled. |
| 5 zero width | `geometry` falls back to the card default width for a zero-width pane, so arrows no longer return `Geometry`. |
| 5 `State` | Adds `token`, `effective_clip`, `samples`. |
| 6 registry | `MAX_REGISTRY_FRAMES = 256` cap in `prepare_pages` (`Overflow`); `registry_init`/`registry_destroy` keep `next_frame` and `next_id`; `prepare_pages` rejects a key whose source id is not live (`registry_source_live`). |
| 7 oracle | `oracle/main.odin` no longer casts a `u64` length above `max(int)`; it answers `N` explicitly. |
| 7 tests | New `odin/catalog_view/regress_test.odin` (10 tests) covers: Select/Browse Enter, retired serial inertness, live-frame budget across `replace`, nil callbacks, conflicting binding, foreign owner / notified / `pointer_leave` completion expiry, origin-change frame bump and scale rejection, zero-width arrows, hover on clip miss, unbound key and 256-frame cap. |

Retry 9 fixes already in the tree (capture_live active-serial check, replace frame-budget
preservation, six-callback `source_valid`, registry allocator for tickets, `Event.owner`,
`Completion.notes`, press-time `cap_origin`) now have regression tests in the same file.

## Outstanding gaps (not done, not claimed)

1. **Cache-pressure isolation** (design "Protecting residents under pressure"): the view still
   publishes its window with plain `pc.cache_request`. Quiescence gating, single-key launch,
   protection touches, visibility-only withdrawal, local refusal suppression and dispatch-credit
   repayment are **absent**. A catalog under a full cache can still evict a reader's pages.
   Blocking.
2. **Quint model and Rust-backend ITF replay** (named, 100 random, stale-completion,
   same-key reissue, last-consumer close, stale mailbox, late manual completion, mutation
   controls): **not written**. Blocking.
3. **Real Metal GPU verification** (`gputest`, 1x and 2x, `MTL_DEBUG_LAYER=1`, pixel evidence and
   negative controls): **not written**. The GPU draw path in `pages.odin` is unexercised. Blocking.
4. **Lean**: minimum-displacement uniqueness, max-overlap equivalence and row-product bounds
   are not proved.
5. **check.py**: no mirror dependency-export/digest check, no view/replay/pixel controls, no
   post-control clean rerun, no `otool -L`/source-list/symlink audit.
6. **Acceptance tests still missing**: real `page_images.deck_source`, non-empty extract parity,
   empty/fractional/aspect-fallback/highlight/invalid-enum matrix, failing-allocator and
   `Gpu_Inject` sweeps, two-catalog plus reader sharing, and the 100 / 1M / max-u32 work gate.
7. Non-blocking notes in `review.md` (duplicate `validate_target`, `set_card_size` negative
   input, no-op `set_viewport` dirtiness, `push_rects_f64` f32 cast) are untouched.

## Pending checks (for the verification step)

`mise run build:port-raven`, then `mise exec -- python -B tests/catalog-view/check.py`, then
`mise run test:pdf-reader`, `mise run verify:packages` and `mise run test`.

## Retry 10 (fix for `native-none` failures in run azvoc3js)

The prior run passed all stages through `control-span-run` and failed at `native-none` with two
failing regression tests. Both were diagnosed from `stages/015-native-none.log`:

- `test_press_origin_survives_a_pane_move_and_clip_changes_retire_browse`: `set_viewport`
  advanced `v.frame` on an origin or clip change but kept the retained layout (same geometry)
  with the old frame stamp, so a later press/release saw a frame mismatch and returned
  `None`. Fix in `view.odin`: the retained layout now carries the advanced frame
  (`v.layout.frame = v.frame`).
- `test_replace_preserves_the_live_frame_budget`: the test left its last prepared frame live
  at close (host-owned frames are not aborted by `close`). The test now aborts that frame.

These edits are **not executed** in this turn (shell approval was refused). The checks stay
pending for the verifier: `mise run build:port-raven`, `check.py`, `test:pdf-reader`,
`verify:packages`. The blocking gaps listed above (cache-pressure isolation, Quint/ITF replay,
real Metal GPU verification, Lean extensions, check.py audits, remaining acceptance tests)
are still open and unchanged.

## Retry 13

Edits in this turn (not executed; shell approval was refused for anything but single reads):

- `odin/pdf_reader/registry.odin`: `registry_source_compatible` and `registry_bind` now fail
  closed on a nil `source.table` or nil `source.table.source_id` before `page_source_id`.
  New exported `registry_frame_room` reports whether `prepare_pages` can accept another frame
  (`MAX_REGISTRY_FRAMES`, `next_frame` overflow).
- `odin/catalog_view/view.odin`:
  - `prepare` checks `registry_frame_room` before any cache demand is published, so a
    registry-full rejection no longer leaves demand behind.
  - `set_visible` reads deferred metadata (`commit_layout`) before mutating visibility, cache
    visibility or dirty state; a failure leaves the view and a pending completion unchanged.
  - wheel and arrow keys run the fallible `commit_layout` before `begin(v)`; a failure keeps
    the pending completion valid.

Still pending for the verifier: `mise run build:port-raven`, `check.py`, `test:pdf-reader`,
`verify:packages`. No regression tests were added for these three fixes this turn.

Still open and not attempted: cache-pressure isolation protocol (design.md 85-97), Quint model
and Rust-backend ITF replay with mutation controls, real Metal GPU verification, the Lean
extensions (nearestAB uniqueness, max-overlap equivalence, row-product bounds), the check.py
audits (mirror digests, post-control rerun, otool -L, source-list, symlink), the two
regress_test.odin gaps, and the remaining acceptance matrix (deck_source, extract parity,
edge-case matrix, allocator/Gpu_Inject sweeps, shared-consumer encode, work gate). The
change is therefore not complete.

## Retry 14

Verifier run `.raven/catalog-view-run.xituctow` failed only at stage `native-none`:
`test_hidden_view_reads_no_metadata_until_shown` (regress_test.odin:389). Cause:
`set_visible(true)` called `commit_layout` while `v.visible` was still false, so the deferred
metadata read was skipped again. Fix (view.odin `set_visible`): set `v.visible = true` for the
call and restore `false` on failure, so the failure still leaves the view unchanged.

Not run: I could not execute `odin test` or `check.py` this turn because shell execution needed
approval. The fix is unverified until the verifier reruns. All gaps listed under the previous
turn remain open and unattempted, so the change is still incomplete.

## Retry 15

Verifier run `.raven/catalog-view-run.2qqar1um` passed all 20 `check.py` stages (33/33 native tests), `test:pdf-reader` and `verify:packages` after Retries 13-14, so the Retry 14 fix above is verified.

Changes this turn:
- `view.odin` `prepare`: the frame is now built with `rd.prepare_pages` before any cache demand is published. A rejected build (Allocation, Paths, Text, Metal, Injected, Cache, Bad_Input) leaves `v.demand` and the cache jobs untouched. Demand is published after the frame exists; if that publish fails the frame is aborted with `rd.frame_abort`. Consequence: the first prepare after a window change paints placeholders and the new thumbnails are requested for the next prepare, as before for uncached pages.
- `registry.odin`: new `registry_frame_ids_exhausted`. `prepare` returns `.Overflow` when frame ids are exhausted and `.Capacity` only for the 256-frame cap.
- `regress_test.odin`: `test_rejected_prepare_publishes_no_demand` (full registry gives Capacity, exhausted ids give Overflow, neither publishes demand, recovery publishes) and `test_browse_press_is_retired_by_an_origin_move`.

Not run: shell execution (`mise exec`, `odin`) needed approval and was refused, so none of this turn's edits are compiled or tested. Expected native test count is 35. The two new tests rely on `env.reg.next_frame` and `rd.MAX_REGISTRY_FRAMES` being accessible from the test package; the verifier will show whether that holds.

Still open and not attempted: cache-pressure isolation protocol (design.md 85-97), Quint model and Rust-backend ITF replay with mutation controls, real Metal GPU verification, the Lean extensions (nearestAB uniqueness, max-overlap equivalence, row-product bounds), the check.py audits (mirror digests, post-control rerun, otool -L, source-list, symlink), the Select-origin-move and cancelled-release hover test gaps, set_card_size clamping nit, and the remaining acceptance matrix (deck_source, extract parity, edge-case matrix, allocator/Gpu_Inject sweeps, shared-consumer encode, work gate, final `mise run test`). The change is not complete.

## Retry 16

Verifier run `.raven/catalog-view-run.l0p6xxdn` passed all 20 `check.py` stages (35/35 native tests), `test:pdf-reader` and `verify:packages`, so the Retry 15 changes are verified.

Change this turn:
- `view.odin` `prepare`: the `!active` branch no longer calls `publish(v, nil)` before `rd.prepare_pages`. Withdrawal of retained demand now happens after the frame exists, in the same single publish step as the active path. If that publish fails the frame is aborted with `rd.frame_abort`. A failed `prepare_pages` therefore leaves demand and jobs untouched in both branches.

Not run: shell execution needed approval and was refused, so this edit is not compiled or tested. No new regression test was added for it, because no test hook injects an `rd.prepare_pages` failure.

Still open and not attempted this turn: cache-pressure isolation protocol (design.md 85-97), Quint model and Rust-backend ITF replay with mutation controls, real Metal GPU verification, the Lean extensions, the check.py audits, the Select-origin-move, Browse Stale_Frame and cancelled-release hover test gaps, tests for the Retry 13-14 fixes, and the remaining acceptance matrix. The change is not complete.

## Retry 17

Verifier run `.raven/catalog-view-run.pczbzo8b` passed all 20 `check.py` stages (35/35 native tests), `test:pdf-reader` and `verify:packages`, so the Retry 16 reorder is verified.

Changes this turn (source edits only; shell execution needed approval and was refused, so nothing below is compiled or run):
- `regress_test.odin`: `test_browse_press_is_retired_by_an_origin_move` now also asserts `reason == Stale_Frame`, `release_capture` and a cleared capture. New `test_select_press_survives_a_pane_origin_move` and `test_cancelled_press_never_activates_on_release`. Expected native count is 37. These assertions about reason, release_capture and capture clearing are unverified against the implementation; a failure would point at a real behaviour gap, not a test fix.
- `view.odin`: corrected the stale `prepare` docstring.

Still open and not attempted: cache-pressure isolation protocol (design.md 85-97, a multi-file change across `view.odin` and `pdf_reader/{registry,reader}.odin` that needs compile-and-test cycles I cannot run), Quint model and Rust-backend ITF replay with mutation controls, real Metal GPU verification, the Lean extensions (nearestAB uniqueness, max-overlap equivalence, row-product bounds), the check.py audits (mirror digests, post-control rerun, otool -L, source-list, symlinks), tests for the Retry 13-14 fixes and injected `rd.prepare_pages` failure, the remaining acceptance matrix, and the final `mise run test`. The change is not complete and should not be approved on this evidence.

## Retry 18

Verifier run `.raven/catalog-view-run.axjjezsi` passed 20 `check.py` stages (37/37 native tests), `test:pdf-reader` (76/76) and `verify:packages`, so the Retry 17 tests and docstring are verified.

Changes this turn (source edits only; shell execution needed approval and was refused, so nothing below is compiled or run; native count would become 38):
- `view.odin` `set_card_size`: a finite negative card is now clamped to `[MIN_CARD, MAX_CARD]` per design.md line 62 instead of returning `Bad_Input`. NaN/Inf still return `Bad_Input` (`test_setters_reject_bad_input_without_changing_state` is unaffected).
- `view.odin` `apply_outcome`: removed the redundant duplicate `v.dirty = true` (the `out.kind != .None` branch still sets it).
- `pdf_reader/pages.odin` `push_rects_f64`: page-pixel size is truncated in f64 through new `trunc_u32_f64` (clamped to [1, max(u32)]) instead of round-tripping through f32.
- `regress_test.odin`: new `test_card_size_clamps_instead_of_rejecting_finite_values`.

Still open and not attempted: cache-pressure isolation protocol (design.md 85-97), Quint model and Rust-backend ITF replay with mutation controls, real Metal GPU verification, the Lean extensions, the check.py audits, injected `rd.prepare_pages` failure tests, Retry 13-14 regression tests, the remaining acceptance matrix, and the final `mise run test`. The change is not complete and should not be approved on this evidence.

## Retry 19

Verifier run `.raven/catalog-view-run.lg5wq0z8` passed 20 `check.py` stages (38/38 native tests), `test:pdf-reader` (76/76) and `verify:packages`, so the Retry 18 edits are verified. Review still rejects on the missing protocol, Quint/ITF replay and GPU verification.

Changes this turn (shell execution needed approval and was refused, so NOTHING below is compiled or run; native count would become 39):
- `pdf_reader/registry.odin`: new `registry_protect_readers`. It refreshes recency of every Ready key demanded by a subscribed, visible reader using only public `pc.inspect`, `pc.cache_get` and `pc.image_release`. It stops at the first lookup error.
- `catalog_view/view.odin` `publish`: after a successful non-empty `cache_request` it calls `registry_protect_readers`. On failure it disables its own consumer with `cache_set_visible(false)` and returns the mapped error. This is a partial implementation of design.md step 3. The refreshed ages exceed every job generation already in flight, so those catalog jobs cannot pick a live reader's resident page as victim.
- `regress_test.odin`: new `test_catalog_launch_protects_live_reader_residents`, which checks reader page ages exceed catalog job generations while the catalog jobs are in flight. It adds a `pdf_cache` import.

Not implemented from the protocol: quiescence gate, single-key launch, reader-side touches in `publish_demand` (step 4), visibility-only withdrawal, local refusal suppression, dispatch-credit repayment, `State.scheduled`. Unsubscribed readers are not protected. Also still open: Quint model and Rust-backend ITF replay with mutation controls, real Metal GPU verification, the Lean extensions, the check.py audits, injected `rd.prepare_pages` failure tests, the remaining acceptance matrix, and the final `mise run test`. The change is not complete and should not be approved on this evidence. The new code and test have never been compiled; a compile error is possible and the verifier must confirm.

## Retry 20

Verifier run `.raven/catalog-view-run.d5f4d1ej` passed 20 `check.py` stages (39/39 native tests), `test:pdf-reader` and `verify:packages`, so Retry 19 compiles and passes.

Change this turn (shell execution for build/test was not run by me; unverified until the verifier reruns):
- `view.odin` `publish`: a failed `registry_protect_readers` no longer leaves a visible view with a permanently disabled consumer and stale `v.demand`. It now clears `v.demand`, withdraws via `cache_request(nil)`, and only if that fails disables the consumer and sets the new `consumer_off` flag. The next `publish` on a visible view re-enables it; `set_visible` clears the flag.

Still open and not attempted: quiescence gate, single-key launch, reader-side protection touches in `publish_demand`, visibility-only withdrawal, local refusal suppression, dispatch-credit repayment, `State.scheduled`, protection of unsubscribed readers and the `age<=g` check in `registry_protect_readers`; Quint model and Rust-backend ITF replay with mutation controls; real Metal GPU verification; Lean extensions; check.py audits; remaining regression and acceptance-matrix tests. The change is still not approvable.

## Retry 21

Verifier run `.raven/catalog-view-run.djgqxuew` failed at `oracle-build`: `view.odin` had a syntax error around line 1439. The Retry 20 edit to `publish` had overwritten the end of `publish` and the header of `prune_frames`, leaving `} :: proc(v: ^View) {`.

Change this turn: restored the closing braces and `return .None` of `publish`, and the `@(private) prune_frames :: proc(v: ^View)` header. No other logic changed. Shell execution needed approval and was refused, so this is not compiled or run. Pending: `mise run build:port-raven`, then `check.py`.

The outstanding gaps listed under Retry 20 are unchanged and not attempted this turn. The change is still not approvable.

## Retry 22

Verifier run `.raven/catalog-view-run.49ocq9_j` passed all 20 `check.py` stages (39/39 native tests), `test:pdf-reader` (76/76) and `verify:packages`, so Retries 20-21 compile and pass.

Change this turn (shell execution needed approval and was refused; NOT compiled or run, pending the verifier):
- `view.odin` `publish`: a failed `registry_protect_readers` no longer calls `pc.cache_request(v.cache, v.consumer, nil)`. That call cleared shared cache deferrals and dispatched unrelated peers' jobs, which the review flagged. The view now disables its own consumer with the infallible `pc.cache_set_visible(false)` and sets `consumer_off`. `v.demand` is left mirroring the demand held in the core, and the next `publish` on a visible view re-enables the consumer and replaces that demand.

Not done, and not attempted this turn: the remaining cache-pressure isolation protocol (quiescence gate, single-key launch, reader-side touches, visibility-only withdrawal, refusal suppression, dispatch-credit repayment, `State.scheduled`, unsubscribed-reader protection, the `age<=g` check), the Quint model and Rust-backend ITF replay with mutation controls, real Metal GPU verification, the Lean extensions, the check.py audits, and the remaining regression and acceptance-matrix tests (including coverage for `consumer_off` re-enable and the Retry 13-14, 20-21 fixes). The change is not complete and should not be approved on this evidence.

## Retry 23

- `set_visible(true)` no longer re-enables a consumer disabled by a failed protection (`consumer_off`); only `publish` re-enables it.
- `publish` restores the disabled state if `cache_request` fails after a re-enable, so unprotected demand never rejoins the cache union.
- Not run (shell approval refused): `odin test odin/catalog_view`, `check.py`. Pending.
- Still absent: full isolation protocol, Quint model and ITF replay, real Metal gputest, remaining Lean theorems and audits.

## Retry 26
- `set_visible(false)` no longer calls `publish(v, nil)` / `cache_request(nil)`. It only disables the consumer (`cache_set_visible(false)`) and sets `consumer_off`, leaving the stored demand dormant.
- `publish` now replaces stale demand with `cache_request` while the consumer is still disabled. It re-enables the consumer only after `registry_protect_readers` succeeds.
- Not run (shell approval refused): `odin test odin/catalog_view` and `check.py`. Both are pending.
- Still absent: the full isolation protocol (quiescence gate, single-key launch, credit accounting), the Quint model and ITF replay, Gekko gputest, the remaining Lean theorems and the check.py audits.

## Resident protection after notification unsubscribe

A Reader joins the registry's intrusive list only after initialization succeeds.
Unsubscribing removes its notification token but leaves its cache consumer live.
Release unlinks the reader before releasing its consumer. No allocation is needed
to traverse, link or unlink readers. Registry ownership is checked against the
cache consumer count before catalog creation, replacement and nonempty publication.
An unregistered consumer blocks publication even when its source matches an
existing binding.

With a worker held at render entry, the regression originally observed reader
age 1 against catalog generation 15. It now checks that every resident demanded
by an unsubscribed visible reader has a newer age than the catalog jobs. Additional
tests cover non-LIFO release, repeated release and recovery after a foreign
consumer leaves. This is partial isolation. Single-key launch, physical queue
credits and protection of demand changes during flight still need verification.
## Retry 28

Verifier run `.raven/catalog-view-run.5g7bt2mb` passed 20 `check.py` stages (39/39 native tests), `test:pdf-reader` (76/76) and `verify:packages`, so Retry 27 compiles and passes.

Changes this turn (source edits only; NOT compiled or run, pending the verifier; native count would become 40):
- `view.odin` `publish`: recovery from `consumer_off` now issues ONE `cache_request`. The consumer is re-enabled (`cache_set_visible(true)`, infallible, never dispatches) immediately before the single replacing request, so the old double request that dispatched peers and stripped shared deferrals is gone. A failed request or failed protection disables the consumer again.
- `publish(v, nil)` no longer calls `cache_request(nil)`: it disables the consumer, sets `consumer_off` and clears `v.demand`, so inactive-prepare and hide withdraw without dispatching peers or clearing shared deferrals, and `State.wanted` becomes empty at once. `set_visible(false)` calls it.
- New test `test_hide_show_prepare_withdraws_then_republishes_wanted` (hide empties wanted; show alone publishes nothing; the next prepare republishes).

Still open and not attempted: quiescence gate, single-key launch, age<=g check, unsubscribed-reader/visible-catalog protection, reader-side touches, local refusal suppression, physical credit repayment, `State.scheduled`, withdrawal on geometry setters; Quint model and Rust-backend ITF replay with mutation controls; real Metal gputest verification; Lean extensions; check.py audits; remaining regression and acceptance-matrix tests. The change is not complete and should not be approved on this evidence.

## Verification retry: GPU test coordinate type

The previous gate stopped at `native-none` because the GPU test assigned the
`u32` normalized scale to `u16` rectangle fields. The full-scale value is
10,000 and fits; the test now explicitly converts both endpoints to `u16`.
This does not address the outstanding isolation, model, proof, and acceptance
gaps identified in `review.md` and the gate remains fail-closed.

Verification is pending. `mise run build:port-raven` exited 1 because Odin
could not create a temporary directory under the default build root. A retry
using `ODIN_BUILD_ROOT=/private/tmp/catalog-view-odin-builds` also failed to
create the compiler temporary directory; its output is recorded in
`.raven/catalog-view-retry-build.log`. The shell then exited 1 on zsh's
read-only `status` variable, so that shell exit must not be interpreted as a
successful build. No catalog checks were run after this edit.

## GPU failure cleanup retry

The GPU fixture now releases its worker gate in a defer before view and cache
teardown. This prevents a failed placeholder capture from leaving a blocked
worker during cleanup. The existing explicit release before settling remains.
This edit has not been compiled or executed.

The foreground `mise run build:port-raven` prerequisite exited 1 because Odin
could not create its compiler temporary directory under the private build root.
The complete output and exit status are in `.raven/catalog-view-codex-build.log`.
The catalog gate and independent checks were not run after the failed build.
Cache-pressure isolation, public Quint replay, full GPU overlay controls, and
the remaining proof and closure obligations remain open; acceptance fails.
## Current implementation retry

The card-size regression now compares first-cell geometry and maximum scroll at
both explicit clamp endpoints, including negative and zero inputs. It remains
uncompiled and unexecuted. Comments in `publish` now acknowledge that visibility
changes can clear shared deferrals and recovery can dispatch peer work; the
underlying isolation defect remains open.

The foreground `mise run build:port-raven` exited 1 because Odin could not create
its temporary directory. Complete output and exit status are in
`.raven/catalog-view-current-build.log`. The hashed build root was resolved with
`scripts/odin_paths.py` and the private run directory was removed. The catalog
gate and independent checks were not run without the required successful build.
Cache isolation, Quint replay, GPU overlay coverage, and remaining proof and
closure obligations remain blocking; no acceptance claim is made.

## Verification retry: card-size regression syntax

The latest completed gate, `.raven/catalog-view-run.wowshxft/combined.log`,
exited 1 at `native-none`: Odin rejected the unparenthesized slice literal in
the card-size regression's range expression. The literal is now parenthesized;
this change has not been compiled or tested.

A foreground build attempt did not start: creating the private run directory
under the root returned by `scripts/odin_paths.py` failed with `PermissionError`
(operation not permitted), and the wrapper exited 1 before opening its intended
build log. No new build log or verification result was produced. The catalog
gate, independent reader and package checks, and `mise run test` remain pending.
The cache isolation, Quint replay, GPU controls, proof, and closure gaps listed
in `review.md` remain unresolved; the implementation is not ready for approval.

## Linked-library audit retry

The external consumer gate now runs `otool -L` and requires nonempty,
well-formed, unique system-library entries. The harness self-test exercises
the accepted form and rejects empty, malformed, duplicate and non-system
entries. `python3 -B tests/catalog-view/test_gate.py` exited 0 (six tests);
complete output and exit status: `.raven/catalog-view-gate-selftest.log`.

The required build did not start: creating the private run directory under
the root from `scripts/odin_paths.py` failed with `PermissionError` (operation
not permitted). The wrapper exited 1 before opening its build log. Therefore
the new audit has not been run against the actual consumer, and the catalog
gate, independent reader and package checks, and `mise run test` remain
pending. Cache isolation, Quint replay, GPU controls, proof and remaining
closure obligations are still blocking; acceptance remains incomplete.


## Compiler source-export audit retry

The dependency gate now independently exports the Odin compiler's source list,
checks individual local files against the dependency closure, rejects test
sources and duplicate entries, and rejects checkout symlinks that resolve
outside the checkout. The source list is retained in the gate evidence and
manifest. The harness self-test includes a matching baseline and negative
controls for malformed or empty exports, duplicate and missing files, a closure
mismatch, a test-marked source, and an escaping symlink.

`python3 -B tests/catalog-view/test_gate.py` exited 0 (8 tests); complete log
and status: `.raven/catalog-view-source-audit-selftest.log`. The actual Odin
export remains unverified. The attempted foreground build command was rejected
before execution by automatic command review because its cleanup used `rm -rf`;
there is no build log or exit status for that command. The catalog gate,
independent reader and package checks, and `mise run test` remain pending after
this change. Cache-pressure isolation, Quint replay, full GPU overlay controls,
and remaining Lean and closure obligations still block acceptance.

## Source-export symlink test retry

The latest verification failed in `harness-selftest`: on macOS a temporary
checkout path can contain a symlinked ancestor (for example `/var` resolving
to `/private/var`). The source-export audit now checks containment against
both the lexical checkout path and its resolved path before accepting an
external compiler source. This retains the escaping-source rejection while
allowing the negative control to exercise it through such an ancestor.

`python3 -B tests/catalog-view/test_gate.py` passed all 8 tests, exit 0;
complete log: `.raven/catalog-view-retry-selftest.log`. The required
`mise run build:port-raven` failed, exit 1, because Odin could not create its
temporary directory; complete log: `.raven/catalog-view-retry-build.log`.
The catalog gate and independent checks have not been rerun. The substantive
cache isolation, Quint replay, GPU controls and proof gaps documented above
remain open; this retry does not establish acceptance.

## Ordered GPU highlight retry

The catalog GPU fixture now captures two overlapping translucent highlights in
both input orders at each existing 1x and 2x scale. It compares the sampled
pixel against an independent source-over calculation, requires the two orders
to produce distinguishable pixels, and checks the inherited clip after the
reversed draw. This is only part of the required GPU evidence: lasso, focus,
hover, comprehensive regions and mutation controls remain outstanding.

Verification is pending. `mise run build:port-raven` exited 1 with the complete
log in `.raven/catalog-view-ordered-build.log`: Odin could not create its own
temporary directory even after setting `ODIN_BUILD_ROOT` inside `.raven` and
using a private run directory for TMPDIR, TMP and TEMP. The catalog gate and
independent reader, package, and full-suite checks were not run after this edit.
The preceding verification in `.raven/catalog-view-workflow.log` exited 1 at the
intentional incomplete-acceptance gate. Cache-pressure isolation, Quint replay,
remaining Lean obligations and the other previously documented gaps remain
open. The new pixel assertions have not been validated on hardware.
## Nearest displacement proof retry

`Verified.lean` now proves `nearest_minimum`: among all offsets in the
optimal interval, `nearestAB` has minimum displacement from the original
offset. Together with `nearest_unique_minimum`, this establishes uniqueness
of that minimum. This is an integer mathematical result; it does not prove
floating-point correspondence or maximum overlap.

`mise exec -- lean tests/catalog-view/proofs/Verified.lean` exited 0; complete
log: `.raven/catalog-view-nearest-lean.log`. The pinned Raven proof audit was
interrupted and exited 130; its output is in
`.raven/catalog-view-nearest-audit.log`, so the audit remains pending.
`mise run build:port-raven` exited 1 because Odin could not create its temporary
directory; complete log and exit status: `.raven/catalog-view-foreground-build.log`.
The required catalog gate, independent checks, and full suite were not run.
Cache isolation, Quint replay, GPU controls, maximum-overlap proof and the
other acceptance gaps in `review.md` remain open.

## Maximum-overlap uniqueness retry

`nearest_optimal_unique` combines the existing maximum-overlap
characterization with the minimum-displacement and uniqueness lemmas. Under
the stated positive geometry and reachability assumptions, it proves that
the selected legal offset has maximum overlap and is the unique closest such
offset. This is an integer result, not a floating-point or integration proof.

`mise run build:port-raven` exited 0 (complete log:
`.raven/catalog-view-optimal-build.log`). The catalog gate exited 1
(`.raven/catalog-view-optimal-check.log`; complete stage logs and manifest in
`.raven/catalog-view-run.vwn1haat/`). Its pinned Lean audit, executable
oracle and numerical controls passed; the debug native suite failed both GPU
tests because `gt.init` returned `Unavailable`. No pixel evidence was
produced. `mise run test:pdf-reader` exited 1
(`.raven/catalog-view-optimal-reader.log`), also at unavailable GPU fixtures;
its 100 reader replay traces passed. `mise run verify:packages` exited 0
(`.raven/catalog-view-optimal-packages.log`). `mise run test` exited 1
(`.raven/catalog-view-optimal-full-test.log`) at unavailable terminal GPU
fixtures. All commands ran in the foreground. The requested catalog replay,
cache-pressure isolation, complete GPU controls and other gaps in `review.md`
remain open; acceptance is not established.

## Document row bounds retry

`document_row_product_bounds` proves that for a row below the row count,
both integer row boundaries are ordered and bounded by the total document
stride, and that the natural-number maximum scroll and total stride fit the
stated u64 bound when both factors fit u32. This does not establish floating
point exactness or integration with the view.

Foreground verification: `mise exec -- lean tests/catalog-view/proofs/Verified.lean`
exited 0 (`.raven/catalog-view-row-bounds-lean.log`); `mise run build:port-raven`
exited 0 (`.raven/catalog-view-row-bounds-build.log`); and `mise run
verify:packages` exited 0 (`.raven/catalog-view-row-bounds-packages.log`).
The catalog check exited 1 before the proof audit because creation of its
private run directory was denied (`.raven/catalog-view-row-bounds-check.log`,
manifest and stage logs under `.raven/catalog-view-run.6g69t9og/`). The
independent reader check was interrupted during its Lean audit, exit 130
(`.raven/catalog-view-row-bounds-reader.log`); its partial output is not a
passing result. `mise run test` exited 1 because terminal GPU fixtures returned
`Unavailable` (`.raven/catalog-view-row-bounds-test.log`). The requested
cache-pressure isolation, Quint public replay, GPU evidence and other gaps
remain open; this proof does not establish acceptance.

# Worker-gate cleanup retry

The hide/show reissue regression now opens its render gate on every exit,
before closing the view and shutting down the cache. Previously an early
assertion failure could leave the worker blocked and hang cleanup. This is a
test-lifecycle fix; it does not implement the missing cache-pressure protocol.

`python3 -B tests/catalog-view/test_gate.py` completed with exit 0 (10 tests);
its complete terminal output is recorded in `.raven/catalog-view-gate-retry.log`.
The attempted `mise run build:port-raven` wrapper was rejected before execution
because its cleanup contained `rm -rf`; no build log or exit status exists.
The required catalog verification and independent suites remain pending after
this edit. The previous complete catalog log is `.raven/catalog-view-workflow.log`
(exit 1), with the gaps reported there still open.

## Partial-row hit regression

Added a public `hit` regression for the nonzero range `[7,12)`: after
navigating to its final row, page 11 is hittable and the empty right-hand
slot is not. The same test checks the 0.75 aspect and 120 by 160 rectangle
for page 8, whose fixture deliberately returns absent metadata. It does not
cover other invalid metadata values or cache-pressure isolation.

`mise run build:port-raven` exited 0 (complete log:
`.raven/catalog-view-current-build.log`). The foreground catalog gate exited
1 (complete log: `.raven/catalog-view-current-check.log`; stage logs and
manifest: `.raven/catalog-view-run.7nmlnfxp/`). Lean audit, oracle and
numerical controls passed. The debug native run executed 50 tests; the new
regression passed, while both GPU tests failed because `gt.init` returned
`Unavailable`. The gate stopped there; optimized tests, consumer and closure
stages were not reached. The independent reader and package checks and full
suite were not rerun. Cache-pressure isolation, Quint public replay, complete
GPU evidence and the remaining review findings still block acceptance.

### Independent Metal captures

The native stage now saves 11 RGBA frames at each of 1× and 2× in each
build mode. The Python probes check asymmetric source patches, label ink,
hover and focus, both highlight orders, the open lasso before and across
the clip edge, and cancellation. Both native builds passed 127 tests each
with Metal validation and memory tracking. The probes passed on all 44
frames.

The control stage builds a separate source mirror and checks compiler
inputs. Reversing the highlight loop swapped both overlap images and failed
both native cases. Replacing the inherited image clip with the full bounds
passed the native assertions but failed the independent probe at (64,130)
at both scales. After each restoration all 22 frame hashes matched the
baseline. This verifies the overlay checks in isolation. The full gate
still requires the remaining replay, pressure and proof checks.

### Hover propagation and clean checkout comparison

The follow-up control suppresses only the catalog cell hover flag in
view.odin. Both native hover assertions failed and the independent probes
rejected the missing outer band at (68,9) for both scales. The entire hover
frame matched the unhovered image. The order mutation also has to trigger
the two explicit reversed-reference checks added to each native test.

The combined control run passed with each dependency read-only during
compilation. All 22 hashes from the original checkout, staged baseline,
three independent restorations, and final checkout capture matched. The
compiler input checks require both view.odin and pages.odin in every run.

### Hidden replacement and first visible demand

A new registration starts enabled with no keys. Copying the hidden flag
to the view is sufficient. Disabling its consumer separately left
consumer_off false, so the next visible prepare reported active demand
while the cache still ignored that consumer. Preserve the empty demand
until visible prepare, as for ordinary hide/show.

The native regression exercises both same-source replacement and a new
source restricted to [7,8). It checks the stale handle, no dispatch while
hidden or on show, then checks actual union membership and Pending before
releasing the worker and requiring Ready. The shared catalog checkout ran
129 tests in each build mode, including the parallel launch-credit test.

The reduced Quint witness hidden-replace.itf.json has eight states. In an
isolated copy of the catalog replay model and driver, allow a first hidden
replacement while keeping the second-generation and invalid-source guards.
Use this directed run with seed 12345.

```quint
  run hiddenReplaceTest = init.expect(safe)
    .then(actCardS(A0)).then(actViewportS({ ...A0, panesel: 0 }))
    .then(actVisibleS({ ...A0, vis: false }))
    .then(actReplaceS({ ...A0, srcsel: 2 })).expect(not(view.visible) and view.gen == 2 and view.src == 2)
    .then(actVisibleS({ ...A0, vis: true })).expect(worker.phase == 0)
    .then(actRangeS({ ...A0, rangesel: 2 }))
    .then(actPrepareS(A0)).expect(view.wanted == [thumbKey(2, 7)] and entryOf(cache, thumbKey(2, 7)).st == 1)
```

The old implementation (a0d395e) failed at step 7, prepare, with
cache.pending false instead of true and zero jobs instead of one.
The repaired implementation passed the same witness before and after
the negative run with zero leaks and bad frees. The longer run also
checked hidden frame abort, draining the worker, Ready and close.
The separate general replay workflow still excludes hidden replacement
until its model and driver are integrated with this fix. Its existing
approval does not cover this extension.

### Protect the prepared window before first paint

Prepare now stages cells and keys together. Only a successful prepare publishes
the incoming window. Both the reader and the catalog protect that window at
worker launch and during flight, without publishing new demand or refreshing
resident ages on every poll. The worker regression checks that a warm prefetch
survives older catalog work but yields to newer visible demand. Removing either
peer protection or the prefetch priority check reproduced the targeted failures.

Trace 85 (seed 12346) also exposed a show before the first viewport that changed
max_scroll from zero to 2656. The minimized regression requires empty geometry
until layout succeeds. The corrected build passed 134 tests in each of debug
and speed, and the debug replay passed 20 named and 100 random traces with
zero leaks or invalid frees.

### Shared jobs after the initiating catalog closes

A second catalog can join a pending thumbnail. Closing the initiator then
removes its mailbox while the physical job remains live. The registry now
owns the single launch key and generation. Dispatch requires quiescence, so
there cannot be two live catalog generations. Incoming protection compares
the retained generation with the actual pending cache entry. This removes
the per-publication mailbox scan. Poll credit remains separate from identity.

The one-entry regression warms page 8, blocks page 9, joins the pending job,
closes its initiator, then shows the page 8 window before painting. Before
the fix page 8 became Missing and page 9 Ready. The corrected run retains
the original generation of page 8 and defers page 9. Additional cases cover
wakeup on consumer release and destruction while a reservation is outstanding.

The focus proof now connects successful movement to a bounded local row,
characterizes rejection and covers saturated down movement. The Lean,
independent reference and Odin query results agreed on 7,747 cases. Both
staged arithmetic mutations produced their expected differences, and the
restored and checkout queries agreed again. These results do not establish
the remaining scheduling fairness requirements.

### Fair dispatch across catalog windows

Each successful mailbox subscription reserves a place in a FIFO owned by
the registry. Only visible prepared windows with missing keys join it.
A busy owner cannot reserve the next turn by redrawing. Each other mailbox
can wait once. At quiescence a caller skips obsolete entries and yields to
an older eligible waiter. Only a successful reservation removes the winner
for dispatch. Withdrawal on hide, geometry change, failure or unsubscribe
wakes the next waiter without fabricating a poll notification.

In a fixed A/B/C paint order, the original code dispatched A's second
thumbnail on the second turn. The regression expects B's first thumbnail
and checks all twelve turns. Repeated redraws also reproduced a separate
early-reservation defect. The withdrawal case verifies that B hiding and
C closing let A resume without another worker result.

The turns.qnt model uses three non-overlapping four-page windows. Prepare,
drain and reset (hide then show a non-owner) are the only actions. The
native test receives only operation bytes and observes real cache entries,
dispatch credit and mailbox order. It checks the initial state and each
following state against two directed and 100 randomized traces. The model
assumes the host services dirty windows and polls submitted jobs. It does
not guarantee progress across permanent reader deferral or a stalled host.

### Keep failed thumbnails local to a window

The registry checks the generation before polling and records a failed
catalog job against the interested windows before a release can erase the
cache deferral. For each bounded span, absolute page modulo capacity indexes
a preallocated flag. The refusal_slot_unique theorem proves that two pages
in the same span cannot alias. Visible-first reordering preserves the flags.
Removing protected demand permits a new attempt. Releasing an empty consumer
or merely redrawing does not.

The next successful frame preparation drops the failed catalog contribution
after pending shared work settles. Reader deferrals remain intact. Dropping
the last deferral wakes waiting mailboxes without incrementing poll counts.

With missing metadata for page 3, page 4 previously stayed Missing. The
regression now checks admission of page 4, no repeats across redraws, and
one new attempt after pressure decreases. It also runs with a release that
clears global deferrals between poll and prepare. A second regression covers
the peer that consumed its poll delivery before cleanup. Before the wakeup
fix the peer stayed clean indefinitely.

### Integrated catalog acceptance

The catalog gate now runs pressure regressions and five lifecycle controls
after the full native tests. Each control compares compiler source digests
between a clean build and a staged build, changes one source, requires the
specific test and diagnostic sequence, restores the file and runs the
staged and original builds again. The controls exercise incoming reader
prefetch, existing and incoming catalog windows, partial command encoding
and generation-aware paint marking. No control edits the live checkout.

The device fixture evicts and reloads page 1 via page 2 in a one-entry
cache between preparation and encoding. The old frame must leave the new
generation unpainted. Two submitted frames retain independent leases after
the view closes until the host commits and retires them. The fixture uses
the Gekko public test API. Production imports are unchanged.

The external host also opens a generated RGB PNG through page_images,
attaches a Japanese OCR sidecar and selects the first word through the
catalog pointer API. It checks both the raw UTF-8 span and expanded sentence.
This exercises supplied OCR data, not recognition. The PDF-kind callback
fixture remains synthetic. No PDF decoder is exercised by this host.

The previous unconditional failure is replaced by checks on the current
run's evidence, including the named and random replay, mutation outcomes,
Lean audit, both native modes and production closure. A replay-only pass
cannot approve the complete workflow. Independent review remains required.

## Review retry: allocation rollback, GPU letterbox/gutter, evidence record

This pass addresses the three blocking findings in
`tests/catalog-view/review.md` (run against `3512595`). No production
behavior changes were needed for the rollback paths themselves; the sweeps
below pin the existing rollback contracts. One small production guard was
added from the review's non-blocking notes.

Failing-allocator sweeps (`odin/catalog_view/rollback_test.odin`, new, plus a
`frame_submit` case in `odin/pdf_reader/rollback_test.odin`):

- `test_init_rollback_sweeps` sweeps view-, registry- and cache-allocator
  positions through `view_build`/`init`; every failure leaves zero consumers,
  subscriptions, frames and leases, and the sweep ends at a successful init.
- `test_replace_rollback_sweeps` sweeps the same three allocators through
  transactional `replace` with a fresh env per position; failures keep the
  old generation, consumer and subscription intact.
- `test_set_highlights_rollback_sweep` fails the outer slice and nested
  `rects` copies mid-staging and verifies the prior ordered highlights and
  rectangle total survive byte-for-byte, then a successful install.
- `test_prepare_registry_rollback_sweep` sweeps headless `prepare` over the
  registry allocator (frame table, ticket, lease/image reserves).
- `test_prepare_cache_publish_rollback_sweep` sweeps the cache allocator
  through `publish` (`set_demand`/`cache_request`) with a fresh single-cell
  view per position; each failure withdraws demand, issues no frame, and the
  recovery prepare must actually launch the key, proving the physical credit
  was repaid through `registry_catalog_request_failed` rather than stranded.
- `test_prepare_gpu_rollback_sweep` sweeps GPU `prepare` with a ready image
  cell, a missing (label) cell, hover/focus bands, an ordered highlight and
  an open Select stroke live, crossing `push_label`, `push_band`,
  `push_rects_f64` and `push_stroke_pts` allocations.
- `test_frame_submit_inflight_rollback` (pdf_reader) fails the
  `reg.inflight` reserve inside `ticket_submit` via public `frame_submit`;
  the frame stays Prepared and abortable with nothing appended.
- `test_extract_failing_leases_balance_and_stay_consumed` covers absent
  text, failing `text_layer` (regions never reached) and failing
  `image_regions` (text lease released), each with balanced lease counters
  and a `Stale` retry. `test_extract_select_lasso_rollback_sweep` sweeps the
  extract allocator through `select_lasso` with the same balance and
  non-replayable checks. The shared fixture gained opt-in fail/has-text and
  fail/has-regions modes; defaults are unchanged for existing tests.

`sweep corpus: 8 new catalog_view tests + 1 new pdf_reader test; all run in
both -o:none and -o:speed under the existing check.py native stage.`

GPU geometry (`odin/catalog_view/gpu_test.odin`,
`tests/catalog-view/pixels.py`):

- The native `clipped_pt` probe now samples inside cell 0's real image below
  the inherited clip (`pane + (60, 145)`; clip ends at y=128.75, image to
  y=168.25) instead of the empty area right of column 0, so the
  `pixels-clip` control now fails the Odin GPU tests at 1x and 2x as well as
  the Python probes (which also gained the `(70, 150)` clear box).
- `run_gpu_pixels` gained a letterbox phase: all pages report 2:1 landscape,
  fitted 120x60 into the 120x160 cell. New captures `letterbox` and
  `letterbox-clip` (1x and 2x) verify clear letterbox above/below the fitted
  image, clear inter-card gutter between rows, known fitted-image patches,
  and the clipped portion of the fitted real image under a clip cutting it
  at y=108.25. `pixels.py` audits both frames independently; the main
  clear-box loop now covers only the original eleven frames.

Production guard from review notes: `commit_window` no longer emits
overscan keys for translation-collapsed cells that `prepare` would skip.
Deliberate divergence from `design.md` line 89, recorded here: the approved
design predates public `pc.withdraw_demand`/`pc.demanded` in
`odin/pdf_cache/core.odin`; `catalog_view` and `pdf_reader` use only those
public owner-thread procedures and never write cache-core fields.

Execution status for this pass is recorded in `tests/catalog-view/tests.md`;
the sweeps and GPU additions were written in the editing step and are
verified by the separate foreground verify step, not claimed here.

## Retry re-audit (file-only, execution pending verify)

Re-read the three review blockers against the current tree. No further
source defects were found by inspection: `rollback_test.odin` sweeps cover
init/replace (view/registry/cache allocators), staged `set_highlights`,
headless and GPU `prepare`/`publish` credit repayment, and failing-lease
`extract` with non-replayable `Stale` retries, plus
`test_frame_submit_inflight_rollback` in `pdf_reader`; the GPU fixture's
`clipped_pt` samples cell 0 below the inherited clip and the 2:1 landscape
phase captures `letterbox`/`letterbox-clip` at 1x and 2x (native probes and
independent `pixels.py` audit, with the `pixels-clip` control expecting the
native messages); `tests.md`'s current-status section supersedes the
historical records and reports only the previously verified run, with the
new sweeps/captures marked pending the separate foreground verify step
(`build:port-raven`, `check.py`, `test:pdf-reader`, `verify:packages`).
No execution result is claimed in this pass.
