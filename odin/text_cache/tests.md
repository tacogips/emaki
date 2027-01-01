# Tests and verification evidence

Run `mise run verify:text-cache` from the repository root. It depends on
`test:rich-layout-native` for the full layout suite. The focused check
writes `text-cache-*/commands.log` under the directory reported by
`bin/raven home`.

## Verified results

The 2026-12-15 run of `mise run verify:text-cache` inside the Emaki test
suite reached `ALL CHECKS PASSED`. See [the review](review-loop.md) for
the source audit and the focused run in `.raven/text-cache-check.log`.
The gate covers the store and layout integration. The rich editor host
has a separate suite.

- 20 cache tests and 93 rich layout tests passed in both modes.
- The Rust Quint simulator checked 2,000 samples of up to 40 steps.
  All 15 directed and 50 random ITF traces replayed through the production
  store without leaks or invalid frees. All 18 final-state edits produced
  the expected field mismatch or action rejection at the modified step.
- Raven audited 61 Lean theorems. The eviction proof uses node identities
  with a cost function so separate nodes can have the same charge. It derives
  the freed-byte bound from membership and uniqueness.
- On the warm A fixture, native line creation, typesetter creation, break
  suggestions and cache store allocations all fell to zero. The build
  allocator saw 71 calls on the first warm frame and 69 on subsequent
  frames, down from 152 on cold A. These are allocation counts for one
  fixture.

Each source mutation required a successful clean suite followed by exit
code 1 from a completed test run with the named failing test.

| Mutation | Observed failing test |
| --- | --- |
| `size-compare` | `collision_matrix_distinguishes_every_field` |
| `double-charge` | `exact_fit_after_an_unpinned_clear_includes_the_index` |
| `last-child` | `retired_parent_is_kept_alive_by_a_retired_child_pin` |
| `age` | `admission_and_clock_helpers_match_exact_arithmetic` |
| `delta-guard` | `exact_fit_and_one_byte_short_include_the_index` |
| `live-reinit` | `reinitialising_a_live_cache_is_rejected_unchanged` |
| `key-bytes-overflow` | `key_byte_sums_are_checked` |
| `lattice` | `total_fit_rejects_interior_grapheme_offsets` |
| `live-workspace-reinit` | `reinitialising_a_live_workspace_is_rejected_without_leaking` |
| `cf-release` | `cf_creates_retains_and_releases_balance_on_every_lifecycle_path` |

## Steps in `check.py` (foreground, stop at first failure)

1. Dependency closure: `text_cache` free of Gekko/Raven/rich_paint; replay
   requires text_cache and quint-odin; `rich_layout` requires text_cache.
2. Check both packages and run the complete `text_cache` suite in the
   selected modes with bad-memory failure and one test thread. In each
   mode, run five `rich_layout` tests covering the measurements and clean
   baselines for the three layout mutants. The `MEASURE` counters must
   match across modes in the release check.
3. Build `replay`, read base charges, bake them into a scratch copy of
   `cache.qnt`.
4. Quint 0.35.0 `--backend rust`: typecheck, `safe` invariant run, directed
   `*Test` runs with ITF output replayed against production, random traces
   replayed, every `no_*` witness must be violated.
5. Negative controls in scratch copies (must fail real tests, not compile):
   key size comparison removed, parent double-charged, last-child parent
   reclamation removed, age comparison off by one, delta guard removed,
   live-cache re-init guard removed, unchecked key-table product. For
   `rich_layout` (copied into a scratch tree with symlinked siblings):
   lattice membership check removed, live-workspace re-init guard removed,
   a CoreFoundation release dropped from shape entry destruction.
6. `bin/raven lean prove odin/text_cache/proofs/Verified.lean`.

## Test inventory

- `cache_test.odin`: equality across allocations, zero-hasher collision matrix,
  malformed and non-finite keys, lifecycle, retired parent/child, stale tickets
  after destroy/reinit, duplicates, exact fit and one byte short, pressure
  ordering with pins, recent-entry eviction, index growth and OOM sweeps,
  checked exhaustion of every counter, helpers against u128 arithmetic.
- `cache_test.odin` re-init of a live cache
  (`Busy`, unchanged), checked key-table products, eviction that avoids table
  growth, stale-parent-after-recent-child planner order (recency set directly
  because the public API refreshes a parent with its child), exact fit after an
  unpinned clear. `rich_layout/acceptance_test.odin`: CF creates + retains ==
  releases after lifecycle, constrained budgets and store-failure ordinals
  (per-thread ledger in `native.odin`, counting every Create/Copy, CFRetain and
  CFRelease made by the package; Gekko's own line objects are outside it),
  live workspace re-init, hard controls U+000D/000B/000C/0085/2028/2029,
  reordered font-fallback segments, preflight over palette/formats/marks/
  blocks/elements and a bad last segment, finite sizes 0.1 and 800,
  nonpositive line height, reversed/empty/mid-scalar ranges, mark background
  recolouring, moving a mark along existing style boundaries and a prepended
  line without reshaping, and caller-owned family/run/
  fragment storage freed after publication.
- `rich_layout/cache_native_test.odin`: corpus against the uncached oracle,
  A/B/A resize, selection/scroll without reshaping, grapheme and UTF-16 stops,
  total-fit lattice fallback, rejection before mutation, store failure sweep,
  zero budget, epoch exhaustion, editor path vs public `build`, deterministic
  measurement, constrained-budget eviction.

## Mutation evidence

The clean suites must pass before running the ten mutants. Each mutant
requires exit 1, a diagnostic from its named test in `EXPECTED_TEST` and
a completed Odin test summary. A crash or an unrelated failure is insufficient.

The total-fit tests supply candidate breaks directly because a particular
font and width need not cause the heuristic to choose an invalid break.
For a space followed by U+0301, removing the exact boundary comparison
accepts both the start of the combining mark and a byte within it.
The regression exercises both positions and their valid neighbours.


## Pipe tables and editor geometry

`rich_editor/source_resize_test.odin` exercises budget growth through the source panel and checks misses during resize.
`victims_follow_the_scan_order` compares the next victim and both age lists
against a full scan before each step of a seeded sequence. It covers publication,
acquisition, release, frame advance, clear and invalidation. The
`victim-order` control in `verify:pipe-tables` makes recent entries eligible
first and requires this test to fail.
