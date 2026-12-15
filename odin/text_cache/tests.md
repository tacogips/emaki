# Tests and verification evidence

Run `mise exec -- python -B odin/text_cache/check.py` from the repository
root with the pinned Raven CLI built. Per-run logs are in the reported
`.raven/text-cache-*/commands.log` directory.

## Focused results

- 15 cache and 81 rich layout tests passed in both modes. The rich editor
  passed 92 tests in each mode with AppKit on the main thread.
- All 15 directed and 50 random ITF traces replayed through the production
  store without leaks or invalid frees. All 18 final-state edits produced
  the expected field mismatch or action rejection at the modified step.
  Assertions use a separate ITF action to avoid repeating the previous write.
- Raven audited 61 Lean theorems. The eviction proof uses node identities
  with a cost function so separate nodes can have the same charge. It derives
  the freed-byte bound from membership and uniqueness.
- On the warm A fixture, native line creation, typesetter creation, break
  suggestions and cache store allocations all fell to zero. The build
  allocator still saw 69 calls, down from 152 on cold A. This measures
  calls on one fixture, not wall time.

## Steps in `check.py` (foreground, stop at first failure)

1. Dependency closure: `text_cache` free of Gekko/Raven/rich_paint; replay
   requires text_cache and quint-odin; `rich_layout` requires text_cache.
2. `odin check` and `odin test` (`-vet`, `-o:none` and `-o:speed`, bad-memory
   failure, single test thread) for `text_cache` and `rich_layout`; the
   `MEASURE` counters must be identical across modes.
3. Build `replay`, read base charges, bake them into a scratch copy of
   `cache.qnt`.
4. Quint 0.35.0 `--backend rust`: typecheck, `safe` invariant run, directed
   `*Test` runs with ITF output replayed against production, random traces
   replayed, every `no_*` witness must be violated.
5. Negative controls in scratch copies (must fail real tests, not compile):
   key size comparison removed, parent double-charged, last-child parent
   reclamation removed, age comparison off by one, delta guard removed.
6. `.raven/raven lean prove odin/text_cache/proofs/Verified.lean`.

## Test inventory

- `cache_test.odin`: equality across allocations, zero-hasher collision matrix,
  malformed and non-finite keys, lifecycle, retired parent/child, stale tickets
  after destroy/reinit, duplicates, exact fit and one byte short, pressure
  ordering with pins, recent-entry eviction, index growth and OOM sweeps,
  checked exhaustion of every counter, helpers against u128 arithmetic.
- `rich_layout/cache_native_test.odin`: corpus against the uncached oracle,
  A/B/A resize, selection/scroll without reshaping, grapheme and UTF-16 stops,
  total-fit lattice fallback, rejection before mutation, store failure sweep,
  zero budget, epoch exhaustion, editor path vs public `build`, deterministic
  measurement, constrained-budget eviction.
