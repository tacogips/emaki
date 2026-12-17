# Full demand withdrawal design review

Verdict: **APPROVED**

Reviewed revised `odin/pdf_cache/withdraw_design.md` and `odin/pdf_cache/proofs/Withdraw.lean` against `odin/pdf_cache/design.md`, `odin/pdf_cache/core.odin`, `odin/pdf_cache/cache.odin`, `odin/pdf_cache/cache.qnt`, `odin/pdf_cache/replay/main.odin`, `odin/pdf_cache/core_test.odin`, `odin/pdf_cache/proofs/Cache.lean`, `odin/pdf_reader/registry.odin`, `odin/catalog_view/view.odin`, `odin/catalog_view/regress_test.odin`, and `.raven/catalog-preflight.LqaOJi0b/fixture.log`.

## Verification run

* Foreground Lean proof and axiom audit via `.raven/raven lean prove odin/pdf_cache/proofs/Withdraw.lean` (isolated `TMPDIR`/`TMP`/`TEMP` via `scripts/odin_paths.py`): **exit 0** — `axiom audit ok: odin/pdf_cache/proofs/Withdraw.lean (105 declarations, 46 theorems, only propext/Classical.choice/Quot.sound)`. Matches the complete proof log at `odin/pdf_cache/.raven/withdraw.GABa2pVR/proof4.log` (`exit 0`).
* `.raven/withdraw.log` does not exist yet in this checkout; no coordinator implementation or full-suite pass is claimed.

## Resolution of prior review findings

1. **Catalog acceptance conflict (`withdraw_design.md:64-86`) — Resolved.**
   * Explicitly documents that `withdraw_demand` in `withdraw_changed_layout` resolves `test_empty_range_withdraws_under_shared_deferral`, `test_nonempty_range_withdraws_exclusive_demand_under_peer_deferral`, `test_empty_clip_withdraws_exclusive_demand_under_peer_deferral`, and the hide/prepare/show assertions of `test_hidden_catalog_withdraws_exclusive_demand_under_peer_deferral`, while `close(h1)` at `odin/catalog_view/regress_test.odin:436` still invokes `release_consumer` -> `clear(&c.deferred)` (`core.odin:742`), leaving lines 441-442 and 450-451 blocked (matching `.raven/catalog-preflight.LqaOJi0b/fixture.log:28-31`).
   * Keeps independent `pdf_cache` verification separate from the blocked 115-test catalog gate and preserves existing release, close, `pdf_reader`, and test contracts without workarounds.

2. **Formal proofs in `odin/pdf_cache/proofs/Withdraw.lean` — Resolved.**
   * `first_match` proves exact equivalence between first-match clearing (`clearFirst`, modeling `core.odin:find_consumer`) and `map (clearFor id)` under `(cs.map Consumer.id).Nodup`.
   * `registration`, `registration_order`, and `frame_eq` preserve consumer count, ordering, `(id, source, visible)` identity fields, peer demand sets, and all untouched state (`Frame`).
   * `union_iff`, `union_shrinks`, `deferred_iff`, `stable_deferred`, `retained_iff`, `cancelled_iff`, `stable_jobs`, `job_conservation`, `cancelled_nodup`, and `cancelled_absent` establish exact visible-union membership, survivor order stability, exact job partition conservation, duplicate-free cancellation, and key disjointness between cancelled and retained jobs.
   * `empty_after`, `hidden_withdraw`, `show_after`, `valid_after`, `no_op`, and `idempotent` cover hidden-consumer clearing (preserving union, jobs, and deferrals with no cancellations), post-withdrawal show (cannot resurrect demand), early-return soundness under `Valid`, and idempotence.
   * Refinement assumptions and out-of-scope boundaries (allocator, token lifetimes, Odin codegen) are stated accurately in `withdraw_design.md:113-117`.

3. **Core, catalog, Quint, and replay contracts — Resolved.**
   * **Core (`withdraw_design.md:31-41`):** `withdraw_demand :: proc(c: ^Cache_Core, id: Consumer_Id)` reuses `apply_change(c, false, nil, nil)` after saving and clearing `cons.demand = nil`, then `delete(old, c.allocator)`. Verified against `core.odin:182-197, 387-408`: `keys_contains(nil, k)` is always `false`, `resident_left = false` suppresses `clear(&c.deferred)`, reverse `ordered_remove` preserves surviving `jobs` and `deferred` order, and no allocation occurs. Safe on the owner thread of `Page_Bitmap_Cache` (`cache.odin:216, 468-471`) without a worker barrier.
   * **Catalog (`withdraw_design.md:43-62`):** Unconditional 3-line body for `withdraw_changed_layout` (`clear(&v.wanted)`, `pc.withdraw_demand(pc.cache_core(v.cache), v.consumer)`, `clear(&v.demand)`) removes the stale deferral branch and local empty-demand guard while leaving `v.consumer_off` synchronized with cache visibility and preserving `withdraw_nonresident` and `publish` staging/join/retry paths (`view.odin:1533-1754`).
   * **Quint (`withdraw_design.md:119-155`):** `do_withdraw`, `a_withdraw`, `s_withdraw`, and the `"withdraw_demand"` `inv_outputs` clause preserve all `safe` invariants in `cache.qnt` (including `cons.nth(in_c).dem == Set()` for released slots, which `do_release` clears at `cache.qnt:252`). All five named runs (`shared_deferred_run`, `resident_loss_run`, `pending_cancel_run`, `disjoint_pressure_run`, `hidden_withdraw_run`) are verified arithmetically reachable under `initWith([1, 1], 2, 4)` and `CLOCKMAX = 14`.
   * **Replay & native tests (`withdraw_design.md:156-166`):** Specifies input-only dispatch for `"withdraw_demand"`, adding an ordered live consumer ID sequence check (`s.users` filtered by expected `alive` bits vs complete `s.core.consumers` ID sequence including length) in `replay/main.odin:compare`, and native tests covering interior surviving-job order, hidden withdrawal/show, missing/repeated withdrawal, refusing allocator, late fail/completion before and after restart, and unchanged ordinary retry behavior.

## Note for implementation

* Proceed to implement `withdraw_demand` in `odin/pdf_cache/core.odin`, the Quint/replay extensions, native `pdf_cache` tests, and the isolated `withdraw_changed_layout` update in `odin/catalog_view/view.odin`.
* Report the independent `pdf_cache` verification gates separately from the 115-test catalog gate, where `test_hidden_catalog_withdraws_exclusive_demand_under_peer_deferral` lines 441-442 and 450-451 remain an expected contract conflict unless the release policy or post-close test expectations are later revised out of scope.
