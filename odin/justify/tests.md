# justify tests

Scope: `odin/justify` only. Odin dev-2026-12, macOS. Reviewed against
`design.md` and `implementation.md`. Original Rust cases come from Emaki
`6937479572a8e8fa83aecd514469fa73a44d409d`
(`crates/emaki-core/src/justify/tests.rs`); the attribution to Anomaly's Rune
(MIT) is in every source header.

## Status: NOT RUN

**No test, check, vet or proof was executed by this stage.** The shell
refused `odin`, `mise exec` and `lean` ("requires approval"), and the
sandbox was not bypassed. Everything below is written by static review and
hand derivation. Treat every expectation as unverified until the commands at
the end are run. Nothing here is a pass claim.

| Command | Exit status | Log |
| --- | --- | --- |
| `odin check` (vet) | not run | none |
| `odin test` (-vet, memory checks) | not run | none |
| `odin test -o:speed` | not run | none |
| `raven lean prove` | not run | none |

Likely first failures: `-vet` shadowing or unused warnings and Odin syntax
slips in the new file, a hand-derived constant that is off, tactic errors in
`proofs/Justify.lean`.

## Files

- `justify_test.odin` (implementer): the six original Rust cases, validation
  matrix, callback order, builder protocol, prefix formulas, checked limits,
  and allocation sweeps for `from_text`, `push_word` growth, `solve`,
  `pretty_breaks`.
- `justify_independent_test.odin` (this stage, new): differential, boundary,
  allocation and integration tests. It reuses the helpers of the first file.
- Not touched: `justify.odin`, `solve.odin`, `pretty.odin`, `tests/`,
  `mise.toml`. No implementation bug was found by review, so no source
  change was made.

## What the new tests assert and why they are independent

Solve differential (`tracking = 11`, `emergency_stretch = 0`):

- Eleven pixels of tracking per scalar exceed a word's ten pixels, so the
  monotone bound fails for every word and the early exit is off. Rounded
  addition is monotone, so the DP must equal the exhaustive minimum bit for
  bit. `brute_force_min` enumerates all `2^(n-1)` partitions (n <= 10) and
  sums line costs left to right, adding the jump price from the class
  sequence. It shares only `fit` with the package, not the search.
- `emergency_stretch = 0` keeps pass zero finite, so no emergency retry.
- Covered: both presets, both modes, both endings, adjacent penalty 0 and
  100 (one and four fitness slots), widths `{140}`, `{60}`, `{100,180,260}`.
- Single width: `candidates == n(n+1)/2` exactly (every prefix reachable,
  each start tried once), and the full line list equals `ref_dp_ends`, a
  separate one-dimensional DP scanning newest start first with strict `<`.
  This pins tie order.
- The reported cost also equals `partition_cost` of the returned starts, and
  every returned line is a contiguous nonempty partition.
- Exactly(k) for every k in 1..n: exactly k lines and cost equal to the
  exhaustive minimum over k-line partitions. Pruning is off here, which is
  why exact counts hold for k < 4 (the implementer's test only asserts k >= 4
  because pruning can leave no finite final slot).
- Ragged with varying widths: line count equals an independent greedy height
  (`ref_greedy_height`), cost equals the exhaustive minimum for that count.
- Pruning enabled (presets as shipped): result is a real partition, cost is
  `>=` the exhaustive minimum, equals the left-to-right sum of its own lines,
  and `n <= candidates <= n(n+1)/2`. Pruning equivalence to the exhaustive
  optimum is intentionally not asserted; design.md scopes it out.

Pretty differential:

- `ref_pretty` re-derives greedy, the keep-greedy conditions and the tail
  re-balance from design.md. The tail is solved by exhaustive search over
  compositions, rejecting multi-word overwide lines and breaking ties by the
  smallest last start (smallest start per (line, end) in the DP). Widths and
  penalties are integers, so all costs are exact and the tie rule is sound.
- Randomized over tail limits `{0,1,2,3,4,100,max u64}`, last-line
  multipliers `{0,1,4}`, short fractions `{0,1/3,1/2,1}`, orphan penalties
  `{0,37,10000}`, integer widths 40..300, 1..12 words. Includes overwide
  singletons, equal scores (multiplier 0) and threshold equality.
- NaN and +infinity last-line multipliers leave the terminal cell infinite,
  so greedy is returned. A zero short fraction and a 0.5 threshold equality
  also keep greedy.

Hand-derived `fit` pins on `"aaaa bbbb cccc"` (natural(0,2) = 90, one
opportunity, space 10, `word_spacing_only`):

- Fitness classes at -0.52, exactly -0.5, exactly 0.5, just above 0.5,
  exactly 1, above 1, and zero capacity with zero, positive and negative
  delta.
- Width 93: spacing 3, residual 0, cost 13.5. Width 100: relaxed to spacing
  10, residual snapped to 0, ordinary cost `+inf`, emergency cost
  25.4140625. Width 85: spacing -2.5, residual -2.5, Balanced emergency cost
  1062891.625, Strict cost 10826. A paragraph-wide line from word 0 costs 1.
  Last line after word 0, Soft about 6.07 and Fit about 1758.6.
- `Exactly(1)` over `"aaaa bbbb cccc"` at 100 forces the emergency retry:
  one line `[0,3)`, residual -35, `candidates == 6`, cost 13254160.375.

Boundaries and structure: one-word layout (all `Line` fields, cost 1,
candidates 1), Exactly(n) gives singletons, Exactly(n+1..) equals
unconstrained, every error status returns a zero `Layout` and leaves the
paragraph unchanged (including invalid enum tags and an unfinished gap
ahead of measure validation), no-allocator-procedure growth, word counter at
`max(int)`, row growth one past `max(int)` bytes using a fake storage slice
(no giant allocation), setter index limits, empty optical arrays.

Integration: a proportional-font measure through the `data` pointer over a
17-word paragraph, four target widths. Natural widths of every span and
every line match an independent sum, end hangs are checked against the
trailing mark, drawn width matches `width + hang + opening - residual` on
non-last lines, and `pretty_breaks` equals `ref_pretty`. A second test sets
optical protrusions (and checks the arrays were copied) and verifies each
line's hanging is `max(own end hang * hanging, end protrusion * protrusion)`
and opening is `start protrusion * protrusion`.

Allocation: `solve` fails each of its four allocations (costs, predecessors,
reachable list, result) for four configurations (preset, Exactly(3), Ragged,
default with adjacent penalty); each failure returns a zero layout, leaves
the paragraph intact, a retry equals the reference, and a tracking
allocator shows no leaks or bad frees. `pretty_breaks` is swept on four
paths: greedy kept (1 allocation), one range per word (1), one line (1),
re-balance (3). `from_text` failure keeps a pending gap and old storage,
empty text needs no allocation, a replaced owner forgets protrusions, and
separate allocators for paragraph and results free independently.

## Limitations

- Nothing was executed. See the status table.
- Differentials are against in-repo references, not pinned Rust. The
  cross-language comparison (`tests/justify_oracle`, `reference.rs`,
  `reference.py`) is owned by the coordinator and was not changed or run.
- `fit` is shared by the DP and the brute-force reference, so a wrong `fit`
  formula is only caught by the hand-derived pins and the Rust oracle, not
  by the differential.
- Both-passes-fail (Rust follows the first final slot with infinite cost) and
  candidate-counter overflow are not reached; no small input was found that
  forces them without private state surgery.
- The `-0` ordering of `rust_min`/`rust_max` follows aarch64; x86 Rust may
  differ.
- Hand constants (13.5, 25.4140625, 1062891.625, 10826, 13254160.375, 6
  candidates, ~6.07, ~1758.6) were derived from the design formulas by
  hand. If one fails, check the derivation before blaming the code.
- Seeds: solve differential `20261215`, exact targets `0xC0FFEE`, ragged
  `0xBADC0DE`, pruning `0x5EED5`, pretty `0xFEEDFACE`, all through the LCG in
  the test file. Minimize any mismatch before adding a permanent case.

## Commands (repository root, foreground, logs under `.raven/`)

```sh
mise exec -- odin check odin/justify -no-entry-point -vet >.raven/justify-check.log 2>&1
mise exec -- odin test odin/justify -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/justify-test >.raven/justify-test.log 2>&1
mise exec -- odin test odin/justify -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/justify-speed >.raven/justify-speed.log 2>&1
mise exec -- .raven/raven lean prove odin/justify/proofs/Justify.lean >.raven/justify-proof.log 2>&1
```

Record the exit status and complete log path for each. An absent or partial
log is not a pass.
