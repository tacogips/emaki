# Full demand withdrawal

`withdraw_demand :: proc(c: ^Cache_Core, id: Consumer_Id)` runs on the
owner thread of an initialized core. Use it when a consumer has **no**
window to publish. This is a separate transition from the ordinary change
policy in [design.md](design.md). It offers no retry opportunity.

## Contract

For each registered consumer i let Dᵢ be its stored set of complete keys,
including source, page, LOD and width. For target t define P(k) to mean
that some registered, visible i ≠ t has k in Dᵢ before the call.

* Keep all registrations in order, including IDs, sources and visibility.
  Empty only Dₜ, even when hidden. Missing IDs and empty sets return
  immediately. Showing a withdrawn consumer cannot restore its old set.
* The new visible union is exactly {k | P(k)}, a subset of the old union.
  Subtracting Dₜ from the old union would incorrectly remove shared keys.
* Keep exactly the old jobs j with P(j.key), in order with unchanged
  generations and tokens. Cancel every other current job once and release
  only its core token reference. A retained caller token remains observable.
  A late completion is Stale and a late failure does nothing, including
  after a fresh generation starts for the same key.
* Keep exactly the old deferred keys satisfying P. This covers shared
  deferrals and unrelated peer deferrals even if a resident loses its last
  visible demander. An exclusive deferred key disappears.
* Preserve entries, live bytes, ages, paint bits, pending drops, retired
  generations, clock, next ID and configuration. No dispatch, retry,
  eviction, lookup tick or allocation. Repetition has no further effects.

## Core and catalog boundaries

Find the consumer, guard missing and empty, save its owned slice and
publish nil in its place. Call `apply_change(c, false, nil, nil)` and
delete the saved slice with `c.allocator`. Here false suppresses the
global retry reset even when a resident leaves the union. Both nil lists
suppress the changed-owner reset. The existing reverse scans now test
only post-publication union membership. Ordered removal preserves the
surviving sequence. Freeing existing storage needs no new capacity.
Leave all ordinary change, visibility, release, start and completion paths
intact. No wrapper dispatch or worker barrier is needed.

In the isolated catalog, replace the entire body of
`withdraw_changed_layout` with these unconditional owner-thread steps.

```odin
clear(&v.wanted)
pc.withdraw_demand(pc.cache_core(v.cache), v.consumer)
clear(&v.demand)
```

Remove the local empty-demand guard and the deferral branch. Only the core
can decide whether its stored set is already empty. Leave `v.consumer_off`
unchanged even when true, so `publish` remains synchronized with cache
visibility. Snapshots immediately have empty wanted and published slices
and false demand_active. This includes hide, empty range, empty
inherited clip and the gap before preparing a replacement range. A later
nonempty prepare can have wanted keys while publication is blocked.
Keep its existing staging, partial withdrawal, join and retry rules.
In particular, `withdraw_nonresident` during blocked nonempty publication
must preserve the staged window. No reader changes or catalog dependencies
belong in the cache.

### Catalog acceptance conflict

Keep the full 115-test catalog gate, including the missing metadata on page 8
and the settled first disjoint window. Full withdrawal addresses shared empty
range, hidden disjoint demand through show, the gap on range replacement and
empty inherited clip. It cannot satisfy the subsequent **close** assertions in
`test_hidden_catalog_withdraws_exclusive_demand_under_peer_deferral`.

At `odin/catalog_view/regress_test.odin:436`, `close(h1)` calls `view_destroy`,
then `rd.registry_release_consumer`, `pc.cache_release_consumer` and
`release_consumer`. Even after a complete withdrawal, h1 remains registered.
Successful release unconditionally executes `clear(&c.deferred)` at
`core.odin:742`, as required by design.md and Quint's `do_release`. The peer
still demands page 8, but its lookup becomes Missing and the count becomes
zero. Lines 441–442 and 450–451 require Deferred and one, immediately and
after notification. Preflight recorded these failures in
`.raven/catalog-preflight.LqaOJi0b/fixture.log:28–31`.

Report this conflict separately from the independent cache checks. A full
catalog pass remains blocked pending a decision on the release contract or
the post-close expectations. Keep release, close, pdf_reader and every
acceptance check unchanged. Do not synthesize a failure or retry to restore
the deferral.

## Proof boundary

[Withdraw.lean](proofs/Withdraw.lean) models the registration list and
ordered jobs. A key code is an injective identity for a full key. The
opaque frame represents all unchanged fields. The cancellation list
records this call's effects, separate from accumulated token history.

`first_match` equates first-match clearing with mapping over all records
under distinct IDs. `registration`, `registration_order` and `frame_eq`
preserve the registration sequence, peer demand and untouched state.
`empty_after`, `union_iff` and `union_shrinks` derive the post-union.
`hidden_withdraw` proves that for valid input a hidden target loses its
stored keys with unchanged union, jobs and deferrals and no cancellations.
`show_after` proves that setting its visibility true after withdrawal
leaves the union unchanged. `deferred_iff`,
`retained_iff` and `cancelled_iff` characterize both sides of each filter
using pre-state peer witnesses. `stable_jobs` and `stable_deferred` preserve
survivor order. `job_conservation` counts every original job across both
outputs. `cancelled_nodup` excludes repeat cancellations given distinct jobs.
`cancelled_absent` excludes every surviving job for a cancelled
key. For later generations see `stale_cannot_consume` in Cache.lean.
`no_op` justifies early return using the existing invariant that jobs and
deferrals lie in the visible union. `valid_after` establishes that invariant
for the output, so `idempotent` gives equal state and no second cancellation.

The native refinement assumes unique registered IDs, unique live job keys
and generations, exact key comparison and one token per generation. Lean
does not verify allocator behavior, token lifetimes or Odin code generation.
Run `.raven/raven lean prove odin/pdf_cache/proofs/Withdraw.lean` independently
of the catalog.

## Implementation checks

In `cache.qnt`, define `do_withdraw(s, c)` returning s for released or
empty slots. Otherwise replace only slot c's dem with Set(), compute u
as uni of the updated list, retain jobs with keys in u, intersect deferred
with u and union the removed generations into cancelled. Preserve every
other state field. Keep `settle` and all existing actions unchanged.

```quint
action a_withdraw(c: int): bool =
  commit("withdraw_demand", c, Set(), true, NOKEY, 0, 0, wrap(do_withdraw(cur, c)))
action s_withdraw = {
  nondet c = 0.to(1).oneOf()
  a_withdraw(c)
}
```

Include `s_withdraw` in `step`. Add this clause to `inv_outputs`.

```quint
op == "withdraw_demand" implies and {
  cons.nth(in_c).dem == Set(), out_jobs == List(), out_adm == "", out_look == "",
},
```

Start each run with `initWith([1, 1], 2, 4)`, install both sets and call
`a_start` unless specified otherwise. Assert `safe` at each step. Withdraw
slot 0 unless specified otherwise.

| Run | Slot 0 / slot 1 | Before withdrawal | Required observations |
| --- | --- | --- | --- |
| shared_deferred_run | KA,KB / KA | Fail KA generation 1 and KB generation 2 | Only KA stays deferred. Repeat and start yield no work. |
| resident_loss_run | KA,KB,KC / KA,KB | Complete KA/1 for 1 byte, KB/2 for 2, paint KB, complete KC/3 for 2 | Pressure evicts KB. KC loses demand but stays resident. KB stays deferred, its drop remains queued and live bytes stay 3. |
| pending_cancel_run | KA,KB,KC / KA,KB | Start all three and retain tokens | Only KC/3 cancels. KA/1 then KB/2 survive. Late KC/3 completion is Stale. |
| disjoint_pressure_run | KA,KB / KC,KE | Repeat resident_loss_run through KC/3 admission with KE/4 pending | Withdraw slot 1. KC leaves the union but stays resident, KE/4 cancels and peer-only KB stays deferred. |
| hidden_withdraw_run | KA,KB,KC / KA,KB | Hide slot 0 before start. Verify KA,KB,KC remain stored. Start KA/1 and KB/2, fail KA/1. | Withdraw while hidden, then show slot 0 and call a_start. At each step slot 0 has empty demand, KC stays outside the KA,KB union, shared KA stays deferred, KB/2 stays pending, cancelled stays empty and clock stays 2. Start returns no jobs. |

In replay/main.odin dispatch `"withdraw_demand"` using only the decoded
index via `pc.withdraw_demand(&s.core, s.users[a.c])`. Compare registrations,
stored sets, union, per-key observations, counts, clock, bytes, queues and
all retained token flags. The current ID search in `compare` ignores
registration order. Also compare the ordered list of live slot IDs
(filtered from s.users by expected alive bits) against the complete
s.core.consumers ID sequence, including length. Quint jobs form a set,
so check survivor order separately in native tests with an interior
removal. Cover hidden stored demand, show after clearing, missing and repeated withdrawal, a refusing
allocator, late fail and completion before and after restart, and ordinary
retry behavior. Destroy retained batches before core teardown.

Run the cache proof, model, named and randomized replay and native checks
independently. Report the full catalog result separately.
