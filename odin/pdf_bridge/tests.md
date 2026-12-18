# PDF bridge tests

All checks below are run by the controller's verify step
(`.riela/workflows/pdf-bridge/verify.py`); this file records scope and
limitations, not results. Results and complete logs land in
`.raven/pdf-bridge-verify.log` (and the proof gate in
`.raven/pdf-bridge-prove.log`). Unobserved outcomes are pending until that
log exists for the current inputs.

## Directed unit tests (`odin test odin/pdf_bridge`, `#+test` files)

Decision core (`decision/decision_test.odin`, headless, counted fake
upload; the same scenarios' core cases also run under `odin test
odin/pdf_bridge` as `decision_core_directed`/`decision_limits_and_sweep`
in `bridge_test.odin`):

- hit/miss counters and single-field mismatches (revision, id, kind,
  payload, page are Stale; width change is a miss)
- persistent failure suppression: repeated paint returns the recorded
  reason with no render attempts; retry (exact revision/key only) recovers;
  a different admissible width recovers without retry
- pre-cancel and hidden preserve the failure record; cancel during render
  clears the superseded record
- cold acquire failure terminates the provisional mount (acquire/drop
  balanced); upload failure keeps the warm mount and records GPU, with
  later paints suppressed without upload attempts
- page selection: same-page no-op, changed page releases the texture,
  wrong-page demand is Stale, oversized index resolves on demand as
  Out_Of_Range
- same-revision delete/undo (tombstone mount restored, texture re-rendered
  at page zero) and same-ID payload swap (texture released immediately)
- newer revision retires everything; empty-to-empty advance with a mounted
  tombstone commits and drops the mount
- allocation-fault report is atomic (revision, rows and retained bytes
  unchanged); allocator sweep over sync failure points rolls back or
  commits cleanly with balanced leases
- hook-free nested probe: during a newer-revision sync the controlled
  allocator invokes paint/set_page, both return Busy, the outer sync
  returns Out_Of_Memory and state is unchanged
- limits: invalid limits rejected at init, over-cap paint is Limit with the
  existing texture preserved, multi-demand prepare pins exact hits so a
  miss cannot evict them
- closed semantics: destroy idempotent, every other operation Closed,
  counters balanced, re-init works

Bridge (`bridge_test.odin`, real views through gputest fixtures and the
shared render-frame helper):

- anisotropic fit and raster-dimension boundaries (4096 accepted, 4097 and
  non-positive/non-finite rejected without narrowing)
- panel binding: first/same-revision mismatch Stale, zero revision Stale,
  live re-init Invalid, set_visible before first sync Stale, newer switch
  commits, old panel rejected afterwards, failed switch (allocator fault)
  keeps the old binding and does no render work
- invalid limits and invalid encode inputs (nil renderer/painter/command,
  routing-marker fallback, wrong revision) rejected with zero provider
  renders
- encode at 1x draws the PDF pixel, second encode is a cache hit with no
  new renders, hidden encode blanks the slot with no renders and reshowing
  hits the cache
- release during flight: submit, destroy, finish and complete succeed,
  leases balanced
- media observer video routing plus ordinary fallback forwarding, with the
  PDF rendered exactly once
- nested bridge probe: set_page/destroy/sync inside the staging allocator
  all return Busy, outer sync Out_Of_Memory, binding and revision unchanged

## Differential vectors (controls stage)

`controls.py` evaluates 24 Lean vectors in a private appended-main copy
of the audited proof and checks them against a fixed list. Its isolated
production harness checks 17 named outcomes and compares 15 directly to
corresponding Lean results. The added comparisons cover id, kind, payload,
width and height, failed lease acquisition, and repeated retirement. Size
changes are observed as new production renders, corresponding to a cache
publication miss in Lean. The proof's host identity is fixed by each bridge
instance and is not exercised as a mutable production key here. Several
suppression, admission and ledger cases still lack matching production
vectors, so a controls marker alone cannot close the differential gap.

## Quint replay

`raven quint test bridge.qnt safe 100 60 12345` with
`RAVEN_RUNNER=odin/pdf_bridge/replay`: 100 randomized traces of 60 steps
replayed against the production decision core and real registry (status,
ordered effects, drawn key, mounts via rows/FIFO, charge, failed key,
revision and ownership counters after every step).

## Consumer (both `-o:none` and `-o:speed`, Metal validation on)

External `emaki:pdf_bridge` composition with a test-only CoreGraphics
provider over the real `pages.pdf`/`corrupt.pdf` fixtures: 1x and 2x
completed-frame probes (page-one red/blue, top-half crop white/yellow
under asymmetric ancestor clipping with the outside-clip region checked
against the clear color, book pages 2 then 3 green/yellow changing to
cyan/magenta-strip/white), neighbor-text ink between slots, provider
render/acquire/drop counts proving cache reuse, hidden blanking, changed
page rendering only the book, replacement panel with corrupt blank and
old-panel rejection, release during flight, native handle balance and
tracking-allocator balance. `PDF_BRIDGE_CONSUMER_OK` prints exactly once,
after cleanup.

## Mutation controls

In an isolated mirror (copied `odin/` tree, symlinked `vendor/`), the
harness baselines for revision reuse, page selection and release must pass;
each single mutation (same-revision skip for unchanged keys at any
revision, ignored `set_page` index, skipped texture release in destroy)
must build, run, and fail at its named assertion
(`PDF_BRIDGE_CONTROL_REVISION_REUSE`, `PDF_BRIDGE_CONTROL_WRONG_PAGE`,
`PDF_BRIDGE_CONTROL_RELEASE_BALANCE`); restored sources must pass again.
Compilation failures are rejected as unrelated (the harness build itself
must succeed before the mutation run counts as detection).

## Independent tests added in the test step

New files only (no production changes; `design.md`, `proofs/PdfBridge.lean`
and `bridge.qnt` untouched). All outcomes are **pending** the controller's
verify step — shell execution was disabled in the test step, so nothing
below was run there.

- [independent_test.odin](independent_test.odin) (package `pdf_bridge`, run
  by `odin test odin/pdf_bridge` in both builds):
  - `independent_numerical_boundaries` — hand-computed `raster_dim` table
    (ceil, 4096/4097 boundary, NaN/±Inf sentinels), `dec.limits_valid`
    field boundaries, and `fit` cases computed by hand from
    `x = bmp_w/scale.x`, `y = bmp_h/scale.y`, uniform minimum factor,
    centered (including extreme anisotropy `{0.1, 10}`), plus rejected
    zero/negative/NaN/Inf bitmap, scale and slot inputs.
  - `independent_failure_precedence_counterexamples` — after a recorded
    Backend failure, size (`Limit`), pre-cancel (`Cancelled`) and hidden
    (`Hidden`) outcomes each precede exact-key suppression without
    clearing it; exact match stays suppressed with no attempt; a
    height-only size change recovers without retry; returning to the old
    size re-renders and releases the replaced texture exactly once.
  - `independent_exact_cap_eviction_and_pinning` — 16-byte cap with three
    keys: exact-fill admission, single-paint eviction in row order
    (k3 evicts k1, then k1 evicts k2), `prepare` pinning of exact hits
    (k2 `Limit`, no frees), and over-cap `4096x4096` demand as `Limit`
    with no render.
  - `independent_alloc_sweep_prior_state` — fail-at 1..28 on a
    newer-revision sync with a live texture: either clean commit
    (rev 2, retained 0) or full rollback (rev 1, retained 8, hit still
    served with no renders); leases and textures balanced per iteration.
  - `independent_alloc_sweep_paint_and_init` — fail-at 1..20 on paint
    (no partial texture; retry+paint recovers) and 1..16 on init
    (closed-but-reusable owner, valid re-init succeeds).
  - `independent_ownership_page_and_lifecycle` — same-page no-op,
    changed-page single release and idempotent re-selection,
    `pdf-page` accepting only index zero (`Out_Of_Range` otherwise).
  - `independent_closed_zero_and_nil` — nil owner `Invalid`, zero owner
    `Closed` with idempotent destroy, invalid-limits init table leaving
    the owner reusable, closed-owner operations, re-init recovery with
    balanced acquires/drops and uploads/frees.
  - `independent_replay_script` — deterministic hand-derived sequence
    (miss/hit, page change, stale wrong-page demand, same-revision
    delete/undo with warm mount, hidden, stale visibility revision,
    absent-key retry, newer-revision retirement, same-revision no-op
    sync) asserting exact attempts/hits/uploads/retained counters.
  - `independent_charge_and_sync_limits` — atomic `Limit` rejections
    (payload over the configured maximum and 65 keys commit no
    revision) and the full-charge boundary at a 24-byte cap (`1x4096`
    is Limit by charge, `3x2` exactly admitted, `3x3` Limit with the
    retained hit preserved; destroy balances uploads/frees and leases).
  - `independent_mismatch_preserves_failure` — counterexample:
    single-field mismatches (id, kind, payload, page) after a recorded
    Backend failure are Stale, render nothing and keep the record; a
    stale-revision retry also keeps it, only exact retry recovers.
  - `independent_empty_advance_and_payload_swap` — same-revision
    delete frees the texture while the tombstone mount survives, an
    empty-to-empty advance drops exactly that mount (repeating it at
    the same revision is a no-op), and a same-ID payload swap releases
    the old texture immediately before the swapped key paints.
  - `independent_prepare_duplicate_and_wrong_rev` — counterexample: a
    duplicated demand in one `prepare` batch renders/uploads once and
    hits on the second copy (attempts 2, hits 1 for two keys); a
    wrong-revision batch yields per-demand `Stale` with no renders and
    leaves the retained hit intact.
  - `independent_upload_failure_releases_prior_texture` —
    counterexample against stale display: a size-miss paint evicts the
    prior texture before rendering, so upload failure leaves retained
    0, keeps the warm mount (`drops` 0), records `GPU` with suppressed
    repaint (no upload calls), and exact retry recovers.
  - `independent_alloc_sweep_same_rev_delete` — fail-at 1..20 on a
    same-revision delete sync with two live textures: either clean
    commit (one row, retained 8, deleted key `Stale`, survivor hits)
    or full rollback (two rows, retained 16, deleted row still hits),
    balanced leases/textures per iteration.
  - `independent_numerical_boundaries` extensions — `raster_dim`
    near-boundaries (`0.9999`→1, `4095.9999`→4096, `4096.5`→4097,
    `-0.0`→0), infinite slot height rejected, `max(u32)` bitmap at
    scale `1e-300` rejected (logical extent overflows to +Inf), and
    the opposite extreme (`1x100` at scale `{1, 1e-300}` fits to
    width `1e-300`, height 100, centered). The pre-existing
    `fit_and_raster_dim` expectation for a 200x100 bitmap at scale
    `{2, 1}` was corrected by hand derivation: logical extents are
    100x100, so the fit fills the 100x100 slot (was `100x50` at
    `y=25`, which no reading of the divide-by-scale rule produces).
  - `independent_cancel_during_render_clears_record` — a fresh
    admissible raster supersedes the recorded failure before
    rendering, so cancellation during that render leaves no record
    and the same demand then paints without retry (attempts 3,
    retained 4).
  - `independent_same_rev_reorder_preserves_state` — a same-revision
    key reorder stages and commits through report; the transfer
    carries the live texture and the recorded Backend failure to the
    reordered rows (hit stays a hit, failure stays suppressed, no
    re-renders).
  - `independent_set_page_clears_failure` — changing the selected
    page clears the failure record, so the new page paints without
    retry and changing back re-renders (attempts 3, uploads 2,
    retained 8).
  - `independent_lower_revision_atomic_and_eviction_mounts` —
    revision zero first and any lower revision are Stale before
    staging (no acquires, committed texture still hits); eviction
    releases textures only, so an evicted key re-renders warm with
    its mount lease retained (acquires 3, drops 0 throughout).
- [decision/independent_test.odin](decision/independent_test.odin)
  (headless package `decision`, run additionally with
  `odin test odin/pdf_bridge/decision`): `independent_limits_and_zero_nil`,
  `independent_dim_limits_record_nothing` (size/full-charge `Limit`
  creates no failure record and preserves a retained hit),
  `independent_exact_cap_eviction`, `independent_alloc_sweep_with_prior_state`
  (fail-at 1..28), `independent_replay_script_core`,
  `independent_mismatch_preserves_failure_core` (the mismatch
  counterexample above against the headless core),
  `independent_set_page_clears_failure_core`, and
  `independent_lower_rev_and_reorder_core` (zero/lower revision
  atomicity plus same-revision reorder transfer against the headless
  core).
- Reproducible evidence: after the controller runs
  `.riela/workflows/pdf-bridge/verify.py`, the `odin test odin/pdf_bridge`
  stages in `.raven/pdf-bridge-verify.log` must show
  `Finished N tests ... All tests were successful.` in both `-o:none`
  and `-o:speed` (the count includes the tests listed above); the
  decision-package file is exercised by running
  `odin test odin/pdf_bridge/decision` (not part of `verify.py`).
  Until that log exists for the current inputs these are pending, not
  passing.
- Last-failure regression: verification run 2 failed at the
  `deps.py` stage compiling `consumer/main.odin` — an unreachable
  `defer ctx_global = nil` after the diverging `os.exit(1)` (exit 1,
  complete log `.raven/pdf-bridge-verify.log`; Lean audit and Quint
  check passed there). That stage is the regression gate for this
  class: `deps.py` compiles the consumer package, so any recurrence
  (unreachable defer, stack-escape of `ctx_global`) fails before the
  unit tests run. The implement step's fix (package-level `c: Ctx`
  storage, defer removed) is production code and was not changed
  here; its effect is pending the controller's next `verify.py` run,
  as are all results above. No production files, `design.md`,
  `proofs/PdfBridge.lean`, or `bridge.qnt` were modified in this
  test step.
- Last-failure regression (run 3): verification run 3 failed at the
  same `deps.py` compile stage (exit 1, complete log
  `.raven/pdf-bridge-verify.log`) because the consumer's package-level
  `c: Ctx` collided with its `core:c` import name. The import is now
  aliased `cc` (`import cc "core:c"`) with only the foreign signatures
  and `cc.size_t`/`cc.long` conversions updated; the `deps.py` stage
  remains the gate for this class, and all later stages are still
  pending the controller's next run.

## Limitations

- The Lean proof covers the key/publication, suppression, admission and
  ledger functions only; it does not prove Odin, callback, geometry or GPU
  retention behavior.
- Replay abstracts upload/emit through counted fakes; native upload/emit
  calls are verified by the consumer and bridge GPU tests instead.
- Randomized replay is seeded (12345, 100x60 by the controller command);
  directed traces for delete/undo, empty advance with tombstone, payload
  swap, cancellation, cold/warm failures and nested probes live in the
  unit tests above rather than checked-in Quint traces.
- The consumer uses a tall offscreen panel; windowed presentation through
  `run_window` remains out of scope (no pre-encode hook in
  `rich_editor.Client`).

## Latest controller verification and replay repair

The complete `.raven/pdf-bridge-verify.log` records exit 0 for the Lean
axiom audit, Quint type check, dependency and GPU boundary checks, both
27-test builds, and both Metal-validation consumer builds. The Quint
simulation reported no violations, but replay exited 1 on step 0 because
`mounts` is encoded as an ITF set and the decoder expected a list. Replay
now decodes that field as a set; comparison was already order-independent.
The first failing trace is `.raven/traces.0027186293/0.itf.json`. The fix
and all later stages, including the executable controls, are pending a
fresh controller verification. No executable check was run in this step.

## Initial set-decoding regression

`tests/init_mounts_set.itf.json` preserves the first state of that failing
trace, the minimal prefix needed to reproduce its step-0 `#set` decode
failure. `tests/mounted_set.itf.json` retains the first seven states of the
same trace, including an acquired mount and its nonempty set. The controls
stage builds the replay runner and runs both fixtures, requiring exit 0 and
exactly one `Replayed 2 traces` line. Its build and
run output are written to `replay-regression-build.log` and
`replay-regression.log` in the private controls evidence directory. This
new regression has not been executed; its result and all checks after the
previous replay failure are pending. The randomized replay remains required
and also exercises later states and nonempty mounts.

## Latest controls failure and repair (pending verification)

The latest controller verification exited 1 in `controls/lean-vectors.log` after both replay regression fixtures passed. The generated Lean key literal failed to parse and ledger equality lacked a Decidable instance. Controls now construct the key without layout-sensitive fields and compare the ledger fields, parse wrapped vector output, directly compare eight shared Lean and production observations, and require exact mutant assertion lines. No check was executed in this file-only repair step. A complete rerun, including all controls and `mise run test`, remains pending; the incomplete differential coverage described above remains open.

## Additional test-step changes (pending verification)

`independent_translated_anisotropic_fit` checks a hand-calculated 30 by 15
fit and translation invariance. The controls now compare five additional
key-field observations and two lease lifecycle observations with Lean.
The private appended Lean evaluation remains the regression gate for the
last failure: it must compile and emit all 24 expected values before the
production harness can run. All these additions are unexecuted.

The latest complete log is `.raven/pdf-bridge-verify.log`, with final exit
1 at `lean-vectors`; the log identifies the private evidence directory and
its `controls/lean-vectors.log`. Earlier unit, consumer, replay, and saved
trace checks in that run passed, but predate these changes. The controller
must rerun `.riela/workflows/pdf-bridge/verify.py`, `mise run test`, and
the separate headless decision tests to terminal exit, retaining complete
logs and final statuses. None is reported as passing for current inputs.
