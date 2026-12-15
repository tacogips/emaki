# Catalog view implementation record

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
