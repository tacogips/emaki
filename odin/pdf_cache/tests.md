# pdf_cache tests

## Status

Round 1: 42/42 passed in the independent review (`review.md`). Round 2 added
`release_test.odin` (6 tests) and edited `cache.odin`; **these were not compiled or run**
(the shell required approval for `odin test` and `mise run test:pdf-cache`). Run
`mise run test:pdf-cache` for the full gate.

## Added in this pass

| File | Test | What it checks |
| --- | --- | --- |
| `differential_test.odin` | `test_core_matches_independent_reference_model` | A second implementation of the policy, written from `design.md` alone with naive arrays, is run beside the production core. Five configs (including 1 entry, zero bytes and an entry-bound-only limit) times 12 seeds times 400 steps. Compared after every step: job batch (keys and generations in order), clock, per-key `inspect` (lookup, generation, age, bytes, painted) and `demanded` over 37 keys, live entries and bytes, deferred, job, retired and consumer counts, pending drop count, cancel flags of every issued token, the drop stream (as a set after a last release, otherwise in order) and `check_invariants`. |
| | (same) | Operations: shuffled or duplicated or wrong-source demand, visibility, start, complete (stale generation, oversized, `max(u64)` bytes), fail (stale generation), get, paint, release (unknown, repeated, re-register), maintain and closed-window discard with drops pending. |
| | `test_unchanged_set_and_visibility_are_pure_noops` | Reordered or duplicated unchanged sets, unchanged visibility and unknown ids cancel nothing, start nothing and do not tick. |
| | `test_inspect_is_pure_and_get_ticks_on_a_miss` | `inspect`, `demanded` and paint never tick. A miss and a hit tick once each. |
| `integration_test.odin` | `test_wrapper_residency_matches_union_with_exact_pixels_and_bytes` | Real worker and `Page_Source` table. A shared key renders once. Height, byte charge and pixel content are recomputed independently. A repeated request renders nothing. Residents outlive withdrawn demand until the last release, then three `Source_Released` events arrive. |
| | `test_wrapper_eviction_under_entry_pressure_keeps_pinned_lease_pixels` | Entry pressure evicts the oldest undemanded painted image as `Lru`. The pinned lease keeps its pixels after eviction and delivery. |

The model is a second reading of the written policy, not the pinned Rust
code. Agreement shows `core.odin` matches that reading on bounded random
schedules. It does not show equivalence with Rust. The Rust differential
stays with the coordinator.

## Limitations

- Existing tests already cover the Rust ports, the memory-failure sweeps, the
  refusing allocator, the worker barriers and the Metal gate. I did not
  duplicate them.
- The differential does not exercise the clock near `max(u64)` or allocation
  failure. The existing core tests do.
- No wrapper-level differential against the model exists. Worker completion
  order is not controlled, so only quiescent results are compared.
- `metal_test.odin` fails when no Metal device exists.
- No failing trace exists, so `odin/pdf_cache/tests` has no fixture.
- Bounded random schedules say nothing about concurrent safety.

## Commands to run (repository root, foreground)

```sh
odin test odin/pdf_cache -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf-cache-tests
odin test odin/pdf_cache -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf-cache-tests-speed
```

For one test, add `-define:ODIN_TEST_NAMES=pdf_cache.test_core_matches_independent_reference_model`.
A differential failure prints the config label, seed and step. Reproduce by
keeping that seed and lowering `DIFF_STEPS` until the failure is minimal, then
keep the minimized case as a fixed test under `odin/pdf_cache/tests`.
The Lean, Quint, replay and Metal commands are in `design.md`.
