# Full demand withdrawal implementation review

Verdict: **APPROVED**

Reviewed the implementation, formal proof, Quint model, ITF replay driver, native unit tests, isolated catalog integration, and coordinator verification evidence against `odin/pdf_cache/design.md`, `odin/pdf_cache/withdraw_design.md`, `odin/pdf_cache/withdraw_design_review.md`, and `odin/pdf_cache/withdraw_integration.md`.

## Files inspected

* `odin/pdf_cache/core.odin`
* `odin/pdf_cache/cache.odin`
* `odin/pdf_cache/proofs/Withdraw.lean`
* `odin/pdf_cache/proofs/Cache.lean`
* `odin/pdf_cache/cache.qnt`
* `odin/pdf_cache/replay/main.odin`
* `odin/pdf_cache/withdraw_test.odin`
* `odin/pdf_cache/helpers_test.odin`
* `odin/catalog_view/view.odin`
* `odin/catalog_view/regress_test.odin`
* `tests/pdf_cache_oracle/mutations.py`
* `mise.toml`
* `.raven/withdraw.log`

## Findings by boundary

### 1. Core policy (`odin/pdf_cache/core.odin`)

* `withdraw_demand :: proc(c: ^Cache_Core, id: Consumer_Id)` (`core.odin:469-482`) is the only code change in `core.odin`; all existing `set_demand`, `set_visible`, `release_consumer`, `jobs_to_start`, `complete`, `fail`, `get`, `mark_painted`, `maintain`, `pop_drop`, and `discard_pending_as_window_closed` paths remain unchanged, and `cache.odin` is untouched.
* Matches the reviewed contract in `withdraw_design.md`:
  * Early-returns with no side effects for missing/released IDs (`find_consumer(c, id) < 0`) and empty/already-withdrawn demand sets (`len(cons.demand) == 0`).
  * Empties only `cons.demand` (`old := cons.demand; cons.demand = nil`), including when `cons.visible == false`, while preserving consumer registration order, ID, source, visibility, and all peer demand sets.
  * Reuses `apply_change(c, false, nil, nil)`: cancels and releases the core token once for each job outside the new visible union (reverse `ordered_remove` preserves surviving job order and generations), retains exactly deferrals still in the new visible union (including shared deferrals and peer-only deferrals even when a resident loses its last visible demander), and skips the global `resident_left` retry reset.
  * Frees `old` via `delete(old, c.allocator)` with zero allocations, no dispatch, no eviction, and no changes to entries, live bytes, ages, paint bits, pending drops, retired generations, clock, `next_id`, or config.
  * Safe on the owner thread of `Page_Bitmap_Cache`: cancelled tokens short-circuit `execute` (`cache.odin:216`) and late completions are rejected before upload by `apply_slot` (`cache.odin:468-471`).

### 2. Formal proof (`odin/pdf_cache/proofs/Withdraw.lean`)

* Self-contained Lean 4 proof establishing `first_match`, `registration`, `registration_order`, `frame_eq`, `union_iff`, `union_shrinks`, `deferred_iff`, `stable_deferred`, `retained_iff`, `cancelled_iff`, `stable_jobs`, `job_conservation`, `cancelled_nodup`, `cancelled_absent`, `valid_after`, `empty_after`, `show_after`, `hidden_withdraw`, `no_op`, and `idempotent`.
* Verified in `.raven/withdraw.log:7-8` (`exit 0`, 105 declarations, 46 theorems, only standard axioms `propext`, `Classical.choice`, `Quot.sound`, no `sorry` or `admit`).
* Proof boundary remains separate from native allocator, token lifetime, and codegen checks, which are verified by Odin tests and replay.

### 3. Quint model and ITF replay (`odin/pdf_cache/cache.qnt`, `odin/pdf_cache/replay/main.odin`)

* `cache.qnt` adds `do_withdraw`, `a_withdraw`, `s_withdraw`, includes `s_withdraw` in `step`, and adds the `"withdraw_demand"` clause to `inv_outputs` without altering `settle` or any existing transition.
* Adds 9 nontrivial reachable named runs (`shared_deferred_run`, `resident_loss_run`, `pending_cancel_run`, `disjoint_pressure_run`, `hidden_withdraw_run`, `withdraw_restart_run`, `withdraw_noop_run`, `withdraw_hidden_peer_run`, `withdraw_multi_cancel_run`), bringing the total to 14 named runs, all asserting `safe` at every step.
* Inspection of the 100 randomized replay traces in `.raven/traces.7918395514` confirms `withdraw_demand` is exercised 440 times, including 53 withdrawals from non-empty demand, 3 with job cancellations, and 7 with surviving deferrals.
* `replay/main.odin` dispatches `"withdraw_demand"` using only decoded input `s.users[a.c]` into public `pc.withdraw_demand(&s.core, s.users[a.c])`, retains job batches for token cancellation checks and destroys them before `core_destroy`, and extends `compare` (`replay/main.odin:507-522`) to verify exact live consumer registration count and ID ordering against `s.core.consumers`.

### 4. Native tests (`odin/pdf_cache/withdraw_test.odin`)

* Marked `#+test` so production builds exclude it; zero absolute checkout paths added anywhere in `odin/pdf_cache` or `odin/catalog_view`.
* 12 focused tests cover:
  * Interior pending-job removal preserving surviving job order and generations, single cancellation on retained tokens, and inert late complete/fail.
  * Shared deferral retention, exclusive deferral removal, and idempotence (`jobs_to_start` remains empty).
  * Hidden stored demand withdrawal and verification that subsequent `set_visible(..., true)` does not restore demand or start work.
  * Resident loss under pressure preserving peer deferrals, queued drops, live bytes, and clock.
  * Missing, empty, and released consumer no-ops.
  * Late fail and completion before and after a fresh generation restarts the same key.
  * Zero-allocation guarantee under `Fail_Alloc` with `deny = true`.
  * Unchanged ordinary retry path after withdrawal + `set_demand` and unchanged `set_visible(..., false)` behavior.
  * Hidden peer non-retention (`P(k)` requires a visible peer) and fresh restart upon showing the hidden peer.
  * Disjoint peer withdrawal under pressure and multi-deferral/multi-drop/entry frame preservation.
  * Exact 4-field key identity across source, page, LOD, and width.
* Every test uses `begin_track`/`end_track`, destroys retained job batches before `core_destroy`, releases retained tokens, and runs `check_invariants`.

### 5. Isolated catalog integration (`odin/catalog_view/view.odin`, `odin/catalog_view/regress_test.odin`)

* `odin/catalog_view/view.odin:711-715` replaces only the body of `withdraw_changed_layout` with unconditional `clear(&v.wanted)`, `pc.withdraw_demand(pc.cache_core(v.cache), v.consumer)`, and `clear(&v.demand)`, preserving `v.consumer_off` synchronization and leaving `withdraw_nonresident` and `publish` staging/partial-withdrawal/join/retry paths intact.
* Logical (`wanted`) and published (`published_demand`, `demand_active`) snapshots stay coherent with `Cache_Core` stored demand across hide, empty range, replaced range, and empty inherited clip.
* No edits to `odin/pdf_reader` or `vendor/`.
* As documented in `odin/pdf_cache/withdraw_integration.md`, the coordinator resolved the prior post-close contract conflict in `odin/catalog_view/regress_test.odin:434-460` so `test_hidden_catalog_withdraws_exclusive_demand_under_peer_deferral` checks both withdrawal-before-close (peer stays `Deferred`) and release-on-close (`clear(&c.deferred)` per `design.md` §6 and `do_release`, peer stays demanded and subscribed with `Lookup.Missing`, `deferred_count == 0`, and zero retries before and after notification).

## Verification evidence audit

* `.raven/withdraw.log` (finished `2026-12-17 23:32:30`, identical to the `verify` command log) is newer than all Odin, Quint, and Lean source files (last modified `23:26:33`) and exits `0` across all checks:
  * `mise run build:port-raven`: exit `0`.
  * `.raven/raven lean prove odin/pdf_cache/proofs/Withdraw.lean`: axiom audit ok (105 declarations, 46 theorems), exit `0`.
  * `odin test odin/catalog_view` (`-vet -o:none` and `-vet -o:speed` with `ODIN_TEST_TRACK_MEMORY=true` and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`): `115/115` passing in both modes, exit `0`.
  * `mise run test:pdf-cache`:
    * `parity:pdf-cache`: matched Rust for 8192 transitions (both builds).
    * `deps.py odin/pdf_cache`: only `odin/page`, `odin/pdf_cache`, `vendor/gekko/gpu`, `vendor/gekko/images`, `vendor/gekko/metal` (independent of `catalog_view` and `pdf_reader`).
    * `.raven/raven lean prove odin/pdf_cache/proofs/Cache.lean`: axiom audit ok (49 declarations, 36 theorems).
    * `.raven/raven quint check odin/pdf_cache/cache.qnt`: passed.
    * `quint test --match '_run$'`: `14/14` named runs passing; replayed `14` traces with `leaks=0 bad_frees=0`.
    * `RAVEN_RUNNER=odin/pdf_cache/replay .raven/raven quint test odin/pdf_cache/cache.qnt safe 100 60 12345`: `No violation found`, replayed `100` traces with `leaks=0 bad_frees=0`.
    * `quint run odin/pdf_cache/cache.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend rust`: `No violation found`.
    * `odin test odin/pdf_cache` (`-vet -debug` and `-vet -o:speed` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and Metal API Validation Enabled): `60/60` passing in both modes (including all 12 tests in `withdraw_test.odin`).
* Note on harness freshness: `mise.toml` (adding `Withdraw.lean` and the 14-trace non-empty check into `[tasks."test:pdf-cache"]`) and `tests/pdf_cache_oracle/mutations.py` (adding `shared_deferred` and `pending_cancel` withdrawal tamper probes) were updated at `23:31:07`, after the `mutations.py` step of `.raven/withdraw.log` had already run. `.raven/withdraw.log` therefore does not contain the new `check_withdrawal` probe lines; this review independently verified `python3 -B tests/pdf_cache_oracle/mutations.py` in a foreground isolated scratch copy of `.raven/pdf-cache.x3GOOTZX`, which exited `0` and verified both withdrawal tamper rejections (`shared_deferred` step 6 `deferred` and `pending_cancel` step 4 `cancelled`) plus all existing `close_run` mutations.

## Integration rerun

After the review snapshot, commit `8b20787` passed the complete
`mise run test:pdf-cache` task with the updated controls. The task audited
both proofs, replayed all 14 named traces and 100 random traces, detected
the missing peer deferral at step 6 and missing cancellation at step 4,
and passed both restored runs. All 60 native tests passed in each build.
This result covers the cache. The full catalog gate is separate.
