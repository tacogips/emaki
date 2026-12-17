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
