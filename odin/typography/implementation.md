# Typography implementation record

Status (round 2): production code, core tests and proofs are written; round 1
was independently verified by the review (22/22 tests, oracle, Lean). Round 2
edits (proof extensions, allocator/overflow guards, test fixes) were made
**without a working shell**: `odin`, `mise exec` and `lean` all required
approval and were not run, so round 2 is unverified. Exact commands are at the
end; `mise run test:typography` runs everything for this package.

Source: Emaki `6937479572a8e8fa83aecd514469fa73a44d409d`,
`crates/emaki-core/src/typography.rs` (read with `git show`, including its four
tests). Attribution to Anomaly's Rune (MIT) is in every source header. Public
declarations match [design.md](design.md) exactly; all helpers are
`@(private = "package")` so the in-package tests can reach them.

## Files (package `typography`, all under `odin/typography`)

- `typography.odin`: public types, style builders and scaling, `default_scale`,
  `family_for_role`, `family_list_for_slot`, family-list parser with owned
  results, `first_strong_direction`/`direction_of`/`is_rtl`, canonical
  predicate, `collapse_whitespace`, `collapse_whitespace_owned`, destroyers.
- `unicode.odin`: strict UTF-8 decoder (`decode`, width 0 = malformed), scalar
  predicates, final-sigma context scans, `lower_emit` (count-or-write).
- `tables.odin`: Unicode tables. **Not authored by me.** My first version of
  this file (Rust `is_alphabetic` copied from `odin/vim/unicode_ranges.odin`,
  plus hand-written approximate Cased/Case_Ignorable tables and Odin
  `unicode.to_lower`) was replaced on disk by a Rust-generated file
  (`tests/typography_oracle/tables.rs`, Rust Unicode 18.0.0) containing
  `alpha_table`, `cased_table`, `case_ignorable_table` and `lower_table`;
  `unicode.odin` was updated to use `lower_table`/`cased_table`. I accepted
  that state. The approximation caveat of my first version no longer applies.
- `typography_test.odin`: tests (below). Also revised on disk by someone else
  after I wrote it (escape normalization, `loc = loc` fixes, family test
  expectation `\u0085`); I kept those edits.
- `proofs/Typography.lean`: models and theorems (below). design.md names
  `odin/typography/proofs/Typography.lean`; the task text said
  `proofs/Typography.lean`. I followed design.md, as `odin/justify` did.

No other package, `mise.toml` or dependency was touched. Scratch files
`.raven/typography-*.txt` are intermediate table pieces and can be deleted.

## Behavior notes and decisions to review

- **Binary32.** Every multiply is a single f32 operation in Rust order. The
  1.35 ratio is spelled by bits (`0x3FACCCCD`) to avoid decimal -> f64 -> f32
  double rounding. Factors: bit test for inf/NaN -> 1, else `<0.5` -> 0.5,
  `>4` -> 4 (so `-0` -> 0.5). Strictly positive heights scale; everything else
  (including NaN, `-0`) becomes `+0`. Not verified that LLVM emits no
  contraction (there is nothing to fuse: no add follows a multiply).
- **Strict UTF-8.** The whole consumed string is validated before any answer
  or allocation, in every raw API. Literal U+FFFD and NUL are valid.
- **Parser.** One scratch buffer of `len(raw)` bytes, growing `keys`/`names`
  arrays (doubling, checked against `max(int)`), one allocation per lowercase
  key (freed on dedup and at the end) and per surviving name, and a final
  exact-length names slice. All error paths release everything. Ordinals for
  failure injection: scratch (if `raw` nonempty), key, optional growth pair,
  name, then the final slice.
- **Collapse.** Count pass and write pass share `collapse_emit`. Whitespace-only
  input returns `owned = true`, empty text, no allocation. Output length is
  at most input length, so no size arithmetic can overflow; the only guarded
  size is `grow_capacity` (tested near `max(int)/size_of(string)`).
- **`collapse_whitespace_owned`.** Builds the replacement first, frees the old
  nonempty allocation with the supplied allocator, then updates the variable.
  `text == nil` is treated as a no-op `.Ok` (a contract violation otherwise).
- **`family_for_role`.** An out-of-range `Role` value returns the zero
  (System) slot.
- **`family_list_for_slot`.** An out-of-range `Font_Kind` returns empty/absent.
- The direction depth counter is `int` (<= consumed bytes), so deep nesting
  cannot wrap as Rust's `u32` could.

## Proof scope (`proofs/Typography.lean`, unchecked)

Proved on paper-to-Lean models (core Lean only, no `sorry`/axioms intended):
last-base overwrite, noncollapsible subsequence preservation, encoded-length
bound, leading-mark exception and lost prefix, pending-at-EOF discard, fixed
points of collapsible-free text; direction first-event rules, hiding at
positive depth, saturating close, depth bound, balanced-isolate hiding
(`isolate_hidden`); strict step decrease and steps <= encoded length.

### Round 2 (resolves review Medium #1 and #2; written, NOT checked by Lean)

- **Normalization.** `NormSpec` is an independent maximal-run specification
  (`takeRun`/`dropRun` split, last-base `summ`, `gap`, continue after the first
  noncollapsible scalar). `go_spec`: `go` satisfies it; `normSpec_unique`: it
  is functional; `normSpec_iff`: `NormSpec .. out <-> out = go ..`.
  `summ_snoc`, `takeRun_dropRun`, `takeRun_ws`, `dropRun_head` pin last-base
  overwrite and run maximality. `canonical` mirrors `canonical_valid` (leading
  `' '` + mark exception, single interior spaces, no trailing space).
  `canon_out` (output is canonical), `canon_id` (canonical input is fixed),
  `canonical_iff` (borrow predicate iff `go .. = l`, both directions),
  `go_idem`, `canonical_iff_spec`.
- **Direction.** `visibleOf` projects the plain events whose prefix depth is 0
  (`pdepths_get` ties the depth before event k to the fold of `depthStep` over
  the first k events, saturating close). `scan_eq_firstVisible`:
  `scan d l = firstVisible (visibleOf d l)`; `firstVisible_neutrals` fixes the
  meaning of `firstVisible`.
- **Progress.** The vacuous `step_no_overshoot` is removed. `ScanRun` models a
  byte-indexed loop over an abstract decoder under `DecContract` (failure, or
  `1 <= w` with `i + w <= n`): `run_exists` (termination), `run_bounds` (no
  overshoot, `i + k <= n`, normal exit ends at `n`), `run_invalid_immediate`
  (decode failure exits with zero iterations), `step_in_range`,
  `run_terminates_bounded` (<= n iterations from 0). Loop state never affects
  the index, so the delimiter-only, neutral and pending-run paths of every loop
  listed in review.md are instances.

Model hypotheses the tests must keep covering: `ws sp`, `isSp sp`, `base sp`,
`isSp c -> c = sp` (separator is ASCII space), the ASCII byte fast path of
`canonical_valid` agreeing with the Unicode path (exhaustive short-alphabet
test), decoding, classification, tables. **Lean was not run on round 2**; the
likeliest tactic repairs are `simp` closings in `canon_out`, `canon_id`,
`mid_id`, `scan_eq_firstVisible`, `pdepths_get`, and constructor-field naming
in `normSpec_unique`/`run_invalid_immediate`. Do not quote these as proved
until `mise run test:typography` passes.

## Round 2 production and test changes (unrun)

- `alloc_bytes` and `parser_grow` treat a zero allocator (and a short slice)
  as `.Allocation_Failed` instead of returning empty success (review Low #1).
- `parser_flush` returns `.Overflow` when a trimmed name exceeds `max(int)/2`,
  so `lower_emit`'s worst-case 3/2 growth cannot overflow (review Low #2).
- Tests: new `zero_allocator_is_an_allocation_failure` (23 tests now);
  `nested_isolates_hide_their_contents` keeps the trailing `a` after an
  unclosed isolate; invalid-UTF-8 variant 4 puts bad bytes after a paragraph
  break; Rune attribution added to the test header (Low #4 partly).
- Not done: `@(rodata)` tables (Low #3 needs the coordinator to change
  `tests/typography_oracle/tables.rs`; `tables.odin` is untouched), 12 distinct
  families in the role test, populated `.Serif`/`.Mono` pointer identity,
  live-byte tracking in `Inject`.

Assumptions the theorems make and tests must cover instead: decoding and
widths, scalar classification and Unicode tables, binary32 execution, Odin
memory behavior.

## Tests (`typography_test.odin`)

Original four Rust tests (same names) and: default table cells, builders
without mutation and named equality by content, every role, slot selection
with nil/empty/populated/invalid overrides, binary32 scaling edges (adjacent
floats around both clamps, signed zeros, tiny/max/inf/NaN, overflow,
underflow), family quoting/edge/dedup rules (İ, final sigma, ß, composed vs
decomposed), owned results outliving the source, direction endpoints and
neighbors/isolates/separators, collapse ranges and mark exception, owned entry
point (frees, pointer identity, failure and retry), exhaustive 10^4 short
strings, invalid UTF-8 across all raw APIs (zero allocator calls), allocation
injection for every ordinal of parser and collapse, rejecting allocator with
canonical inputs, growth guard, 3000 seeded strings, nested isolates to depth
60. Not done here: Unicode-version comparison against Rust (the oracle's job).

## Commands to run (from the repository root; none has been run)

```sh
mkdir -p .raven
mise exec -- .raven/raven lean prove odin/typography/proofs/Typography.lean > .raven/typography-proof.log 2>&1
mise exec -- odin test odin/typography -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/typography-tests > .raven/typography-vet.log 2>&1
mise exec -- odin test odin/typography -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/typography-speed > .raven/typography-speed.log 2>&1
python3 tests/typography_oracle/check.py   # coordinator: Rust differential (both -o modes)
mise run test > .raven/typography-suite.log 2>&1   # coordinator, after task wiring
```

Likeliest first-compile problems, since nothing was compiled: `-vet` shadowing
or unused-variable complaints in tests, `delete` on strings/slices returning
a value I discard with `_ =`, implicit `{...}` slice literals passed to
`[]string`, and Lean `simp` closing steps in `go_filter`, `go_enc` and
`scan_skip`.
