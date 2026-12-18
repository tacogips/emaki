# Heightmap implementation record

The coordinator verified this package with Odin dev-2026-12, Raven and the
Lean oracle. See [test evidence](tests.md).

## Files (all under `odin/heightmap`)

- `heightmap.odin`: package `heightmap`. Types `Line_Region`, `Block_Entry`,
  `Text_Update`, `Heightmap`. Procedures `init`, `destroy`, `clone`,
  `line_height`, `line_count`, `revision`, `set_line_height`, `set_line_count`,
  `set_blocks`, `set_text_heights`, `text_height`, `block_above`, `block_below`,
  `line_start`, `line_top`, `total_height`, `line_at_height`, `max_scroll`,
  `clamp_scroll`, `visible_range`.
- `heightmap_test.odin`: tests (listed below).
- `ordered_test.odin` checks ordered and unordered updates, widget retention,
  sparse capacity, rejected values, duplicate keys and revision stability.
- `proofs/Heightmap.lean`: the Lean spec copied unchanged from
  `6937479:proofs/Emaki/Heightmap.lean`, plus five small lemmas
  (`lineStart_succ`, `lineStart_le_lineTop`, `lineAtHeight_empty`,
  `lineAtHeight_ge_total`, `clampScroll_le_scroll`). The `sorted_text_lookup`
  theorem proves that filtering strictly increasing updates and taking the
  first matching line agrees with last-valid-wins lookup for an arbitrary
  validity predicate. Floating-point validation and merge storage are tested
  separately.

## Decisions

- Rust `usize` maps to `uint`. A `#assert` requires a 64-bit `uint`, because the
  float-to-uint saturation bound is 2^64.
- Document view supplies strictly increasing lines. For that input,
  `set_text_heights` counts valid entries during the order check and merges
  the borrowed slice directly with old widgets, skipping rejected heights.
  This takes O(B + M) time for B existing blocks and M updates, with no
  hashing, sorting or intermediate update array. Temporary block capacity
  is bounded by B plus the number of valid entries.
- Widget updates and unordered or repeated text updates aggregate by
  distinct line in a temporary `map[uint]` (map allocator, freed on return):
  widgets accumulate `above` and `below` separately in input order from zero
  (same f32 order as before and as the source), text heights are last-valid-wins.
  Only the K distinct keys are sorted, so cost is expected
  O(B + M + K log(K+1)) time and O(B + K) working storage, as in design.md.
  New entries are merged with the old by a two-pointer pass into a temporary
  array that `commit` always frees.
- `commit` compares fieldwise; on a change it builds an exact-capacity copy of
  the entries and a fresh prefix first, then frees the old arrays and installs
  the new ones. No spare capacity survives, so clearing to empty retains
  capacity 0 for `blocks` (prefix keeps capacity 1).
- `set_line_count` likewise builds exact-sized replacement `blocks` and prefix
  before freeing the old arrays (the previous in-place `resize` kept capacity).
- Ownership guards (always-on `ensure`): `init` traps on an already initialized
  map, `clone` traps when `dst == src` or `dst` is initialized. Destroying a
  map makes it a valid fresh destination again, and destroying a zeroed or
  destroyed map is harmless. Guards are not tested by trapping, because a
  failed `ensure` ends the test process.
- Prefix delta is `(above + below) + (custom - H)`, then `prev + delta`. The
  start is `f32(line) * H + prefix[idx]`. There is no reassociation.
- `max` follows Rust `f32::max` (NaN picks the other operand). When the operands
  tie, such as `-0.0` against `0.0`, it returns the second operand, so `x.max(0.0)`
  gives `+0.0`. This matches the Rust behavior only up to the sign of zero.
- Always-on checks use `ensure`: `H` finite and positive, allocation size
  overflow, allocation failure, revision exhaustion. Use-before-init uses
  `assert`, which `-disable-assert` removes.
- Odin has no private fields. `ready` marks an initialized map, and the doc
  comment asks callers to use the procedures only.

## Tests

`test_rust_unit_case`, `test_scroll_examples`, `test_oracle_rows` (220 rows,
seed `0x0123456789abcdef`, compared with a dense integer reference that mirrors
the Lean model; a separate executable also checks the rows against Lean), `test_multi_entry_dense`
(300 random multi-entry maps, all line geometry, every integer `y`, many
scroll/viewport pairs, plus an `H` change), `test_revision_rules`,
`test_explicit_height_equal_to_h_still_applies`, `test_set_blocks_rules`,
`test_set_text_heights_rules`, `test_epsilon_neighbors`, `test_clone_independence`,
`test_queries_edge_cases`, `test_fractional_values`, `test_overflow_aggregation`,
`test_saturating_uint`, `test_zeroed_struct_is_uninitialized`. Leak checks use
`mem.Tracking_Allocator` and require an empty allocation map and no bad frees.

Added in the correction pass: `test_no_dead_capacity` (exact `cap` of blocks and
prefix after set_blocks, set_text_heights, shrink, clear), `test_duplicate_summation_order`
(non-associative f32 duplicates, mixed rejected text heights) and
`test_reinit_after_destroy_and_clone_reuse`.

## Ownership and verification

Reinitializing a live map, cloning onto an initialized destination, or
self-cloning violates the ownership contract. Always-on guards reject those
calls. Both batch setters check map growth errors before publishing the new
state. The task `mise run test:heightmap` checks the package, five fatal
preconditions, the Lean model and the executable oracle. See [test evidence](tests.md).
