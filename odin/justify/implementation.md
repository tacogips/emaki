# Justify implementation record

Status: code, tests and proofs are written but **nothing has been compiled or run**.
The shell in this session refused `odin`, `mise exec` and `lean` (approval required),
and no approval was available. Every check below is therefore unverified.

Source: Emaki `6937479572a8e8fa83aecd514469fa73a44d409d`
(`crates/emaki-core/src/justify.rs`, `justify/{solve,pretty,tests}.rs`, read with
`git show`; copies in `.raven/jsrc/`). Attribution to Anomaly's Rune (MIT) is in every
source header. See [design.md](design.md) for the frozen public declarations.

## Files (all under `odin/justify`, package `justify`)

- `justify.odin`: public types and presets, `Paragraph` ownership (`init`, `destroy`,
  `push_word`, `push_gap`, setters, `set_protrusions`), prefix queries (`natural`,
  `opportunities`, private `characters`), `set_width`, `from_text`, Rust `min`/`max`,
  checked arithmetic helpers (`checked_add`, `checked_mul`, `checked_inc`,
  `next_capacity`, `alloc_slice`).
- `solve.odin`: `validate`, `fit`, `finish`, shape and target computation, the DP with
  early exit and emergency retry, reconstruction.
- `pretty.odin`: `pretty_breaks`.
- `justify_test.odin`: tests (below).
- `proofs/Justify.lean`: Lean models and theorems (below). The task text said
  `proofs/Justify.lean`; I followed design.md (`odin/justify/proofs/`) to stay inside
  the target directory.

Public declarations match design.md exactly; `tests/justify_oracle/main.odin` (not
touched) uses only those.

## Decisions and deviations to review

- **Rust `min`/`max`.** Own `rust_min`/`rust_max`: a lone NaN yields the other operand;
  for `+0`/`-0` min returns `-0` and max returns `+0` (aarch64 `fminnm`/`fmaxnm`, what
  Rust lowers to on this Mac). On x86 Rust may differ for signed zeros.
- **Operation order.** Each formula in `fit`/`finish`/`solve` was transcribed with the
  same left-associative grouping as Rust (e.g. `((s*r)*B)/g`, `(w+H)+A`,
  `((1+strain*m)+failure)+E`). No FMA is requested; no reassociation.
- **Infinity.** Built from bits, not a literal.
- **`from_text`.** Counts words first and reserves exact capacity once in a temporary
  owner, then replaces `p` only on success (old storage freed afterwards). Measurement
  order is Rust's: space, then per word the width, the trailing hanging run, the
  leading quote. UTF-8 is validated before any callback.
- **Structural errors.** Unfinished trailing gap, invalid enum tags and wrong
  protrusion lengths return `Invalid_Input` (outside the Rust protocol). Range queries
  `ensure` their preconditions instead of returning a status.
- **Overflow.** Slot grid `(n+1)*S`, byte counts, row growth and the candidate counter
  are checked. `Overflow` never falls back to greedy or emergency.
- **Free errors** from `delete` on temporaries are ignored (cannot be reported once the
  result exists); allocation errors return `Allocation_Failed` with zero results and
  all temporaries released by `defer`.
- **Solve terminal.** As in Rust, if neither pass leaves a finite final slot the first
  final slot is followed through stored predecessors (default predecessor 0).
- The Rust `Layout.candidates` is `usize`; Odin uses `u64` as in the design.

## Tests (`justify_test.odin`)

Original Rust cases: empty paragraph, invalid inputs (Measure, Line_Count, Policy,
Space), "In olden times" balance (word-spacing-only, 320), hanging punctuation
(105), pretty orphan (`[0,1)`, `[1,4)`), pretty untouched (`[0,2)`, `[2,3)`).
Additional: presets; policy matrix (each numeric option below zero, NaN, ±inf, above
one only for the five fraction options, signed zero); validation precedence and
`Exactly(max u64)`; callback order; empty text; whitespace set (VT and NBSP do not
split), combining scalars and CJK; invalid UTF-8 and nil callback; builder protocol
and pending-gap preservation; prefix formulas with cancellation-prone sums;
`set_width`; Rust min/max semantics; line-count targets; partition invariants across
presets, modes, endings and adjacent penalties; overwide singleton and results that
outlive the paragraph; pretty variants (invalid widths, tail 0/1/max, single line,
`m == t`, empty); checked-limit helpers at and past the limits; allocation-failure
sweeps for `from_text` (with replacement), `push_word` growth, `solve` (4 allocations)
and `pretty_breaks` (3 allocations) with tracking-allocator leak checks.

Not covered here (coordinator's Rust oracle): exhaustive differential comparison of
costs, candidates and pruning, and threshold-neighbour cases.

Caveat on `test_line_count_targets`: counts are asserted only for k >= 4 because for
fewer lines the pruning can leave no finite final slot and Rust then returns the first
final slot's chain; only the partition is checked there.

## Proofs (`proofs/Justify.lean`, Lean core only)

Executable models over `Nat`, no `sorry`, no axioms:

1. Greedy: `grow_bounds`, `greedy_end_range` (end in `[start+1, n]` also after a failed
   first extension), `chunks_part`/`greedy_partition` (contiguous nonempty cover).
2. Strict progress: `stop_lt`, `trace_part`, `trace_covers`, `trace_length_le`
   (traversal leaves the slot grid within `n` steps; reversed it is an ordered
   partition of `[0, n)`) under the explicit hypothesis that each stored predecessor
   lies in a smaller prefix.
3. Layered pretty: `reach_back` (reachable `(l, e)` rebuilds exactly `l` edges),
   `shift_part`, `splice_part`, `pretty_rebuild` (translation and prefix splice keep
   coverage and the greedy count).
4. Selection: `pick_mem`, `pick_min`, `pick_eq_none`, `pick_keeps`, `pick_first_min`,
   `pick_decomp` (earliest among equals); DP lift `dp_selects`, `dp_absent`; terminal
   scan `scan_mem`, `scan_min`, `scan_all_none`, `scan_finite`.
5. Fallback: `ordinary_keeps`, `absence_selects_emergency`, `both_absent_default`,
   `pretty_bypass`, `pretty_nonfinite`, `pretty_result_partition`.

Scope limits (not proved): pruning equivalence, binary64 evaluation, infinite/NaN
scores beyond the model, memory safety, and the correspondence between the Lean models
and the Odin code. The proofs were written without a Lean toolchain run, so tactic
errors are possible; several steps use `first | ... | ...` fallbacks.

## Verification plan (all unrun)

From the repository root, foreground, logs under `.raven/`:

```sh
mise exec -- odin check odin/justify -no-entry-point -vet >.raven/justify-check.log 2>&1
mise exec -- odin test odin/justify -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/justify-test >.raven/justify-test.log 2>&1
mise exec -- odin test odin/justify -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/justify-speed >.raven/justify-speed.log 2>&1
mise exec -- .raven/raven lean prove odin/justify/proofs/Justify.lean >.raven/justify-proof.log 2>&1
```

Record each final exit status next to its log. Likely first failures to look for:
`-vet` shadowing warnings, a test expectation I could not execute, and Lean tactic
errors in `proofs/Justify.lean`.

No git writes, dependency changes, `mise.toml` edits, network or GUI use. Only
`odin/justify/**` and `.raven/jsrc/` (Rust source copies) were written.
