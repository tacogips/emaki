# Catalog replay integration

The integration branch combines the parallel replay implementation with
the cache and overlay changes. The earlier design review predates two
changes that need review here.

* A hidden first replacement is legal after f7a9c04. Keep both the
  generated trace and the checked-in eight-state regression. Compare the
  variable list and every state before replay. Disabling the replacement
  consumer in an isolated source copy must cause the first discrepancy
  at step 7 on prepare, in cache.pending.
* The parent catalog pressure protocol limits dispatch to one missing
  thumbnail per available credit. The three-cell window requests page 9
  before overscan pages 7 and 8. Abort the ticket and drain one render
  before preparing again. Verify the logical window, physical publication,
  worker entry, empty queue, generation and completed attempts separately.
  The final warm frame acquires only the visible page.

The earlier eager-dispatch model disagreed with the implementation at
windowTest step 5 (three published keys versus one) and in the random
suite. After updating the model, the regenerated window witness and the
other 19 directed traces passed the vetted Odin binary together with zero
leaks and bad frees. The Python harness passed 35 tests. Those checks do
not establish a full random replay, mutation-suite or catalog verdict.

Run the focused gate after building the pinned Raven CLI.

```sh
mise run build:port-raven
mise exec -- python -B tests/catalog-view/check.py --replay-only
```

## Returning a catalog slot without polling

A last-consumer release waits for the worker and discards the source's
completed results. When this releases the catalog slot, no subsequent
poll is guaranteed to wake another view. Likewise a failed reservation
can return the slot before any work is queued. Both paths now call
wake_reconciled. An unrelated source cannot repay this slot. With
uncertain reader demand the mailbox remains blocked until reconciliation.

The added Lean model covers one waiting mailbox and a single owner. It
proves preservation on failed or non-final releases, arbitrary unrelated
release sequences, exactly one consumable wake on a final release and
deferred notification while demand is uncertain. The model assumes
the cache has already executed the final source barrier. The native test
uses an actual blocked worker to check that assumption.

Before the fix the new test failed at the first take_dirty after releasing
the last reader. The repaired catalog passed 131 tests in both build modes.
The registry allocation sweep now starts each failure position with a
fresh registry so retained capacity cannot hide the snapshot allocation.
Four independent staged regressions removed notification, released credit
early, failed to release credit, or skipped bind failure accounting. Each
failed at its expected assertions and passed again after restoration.

Quint generated 20 named and 100 random traces with 4,000 random steps.
Four random steps replaced hidden sources. A freshly built Odin driver
with the notification fix replayed all 120 traces with no leaks or bad
frees. These results do not prove arbitrary cache schedules or GPU safety.
