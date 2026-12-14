# Diff implementation record

Package `diff` in `odin/diff`, Odin dev-2026-12, 64-bit macOS. Baseline:
`.raven/emaki-baseline` (`crates/emaki-core/src/diff.rs`, `tests/lean_oracle.rs`
`diff`, `proofs/Emaki/Diff.lean`). Contract: [design.md](design.md), which holds
the exact public types and procedure signatures for the coordinator's Rust
comparison. See [verification results](tests.md) and run `mise run test:diff`
to reproduce the native, differential and formal checks.

## Files

| File | Contents |
| --- | --- |
| `diff.odin` | `Op_Kind`, `Diff_Op($T)`, `Status`, `Hunk`, `Split_Hunk_Alignment`, `myers_diff`, `apply_diff`, `align_hunk` and private search helpers. |
| `diff_test.odin` | Reference transcription, exhaustive and fixture tests, fault sweeps. |
| `proofs/Diff.lean` | Core Lean model and theorems (namespace `Emaki.DiffOdin`). |
| `diff.qnt` | Bounded model, invariant `safe`, 15 `*_run` witnesses. |
| `replay/main.odin` | Typed `Driver` replay running the real package on trace inputs. |

## Design decisions

- **Frontier storage.** Rows are one flat `[]Point` (`x`, `y` as `u64`). Row `d` has
  `d + 1` slots in ascending slot order and starts at the number of points already
  stored, so no row table is needed: the predecessor row starts `d` points earlier.
  Rows are immutable once complete, which makes them exactly the Rust snapshots
  (`trace[d]` holds the row for depth `d - 1` at the parities the walk reads).
  Memory is `O((r + 1)^2)` for a search that reaches depth `r`; nothing is sized by
  `max_cost`. Growth doubles from 16 points, capped at `max(int) / size_of(Point)`;
  a failed growth leaves the old buffer with its owner.
- **Recurrence.** Same as Rust: slot 0 inserts, slot `d` deletes, interior inserts
  iff `prev[j-1].x < prev[j].x`; extension while `x < n && y < m && a[x] == b[y]`;
  first slot (ascending) with `x >= n && y >= m` wins. Coordinates are unsigned;
  diagonals are never computed as signed values. The walk recovers the slot as
  `(x + step - y) / 2` after checking parity and range (`slot_recovery` in Lean).
- **Two-pass walk.** `walk` counts (output `nil`) and then fills the result from the
  back, so the script is allocated once at its exact size and no reverse is needed.
  The walk validates its own invariants (endpoint equals `(n, m)`, predecessor
  reached after every edit, coordinates exhausted at the end). A violation, which
  the first-finish argument says cannot occur, returns `.Overflow` rather than
  indexing out of range.
- **Early exits.** `gap > min(max_cost, n + m)` returns `.Limit_Exceeded` before any
  allocation (`gap_bound` in Lean). Empty sides skip the search and build the
  all-insert or all-delete script directly; `myers_diff_impl(..., shortcut=false)`
  runs the general search and the tests assert both paths agree on every exhaustive
  case. Both empty returns `nil, .Ok`.
- **Application.** One validating pass (cursor, count of outputs), then one fill pass.
  Invalid scripts never allocate. Unknown tags are `.Invalid_Script`.
- **Alignment.** Branch before subtracting; fillers are the other side's excess.
  Total, no signed casts, no addition of lengths. `proc "contextless"`.
- **Guards.** Lengths are summed with `overflow_add`; row width, point count, byte
  counts and coordinate increments are checked; `fits_bytes` bounds every
  allocation by `max(int)`. Allocation errors map to `.Allocation_Failed` and every
  owned buffer has a `defer`.

## Tests (`diff_test.odin`)

- `check_one` per `(a, b, budget)`: status class; exact equality with `ref_myers`, a
  literal transliteration of the Rust recurrence (signed diagonals, full-width
  frontier, per-depth snapshots) so tie breaking and operation order are checked;
  optimality against a prefix-LCS table (`n + m - 2 * LCS`, no substitution);
  non-Equal count equals the optimum; source and target projections by filtering;
  checked round trip; agreement of the shortcut and general paths.
- Exhaustive: binary words to length 5 (3,969 pairs), ternary to 4 (14,641),
  quaternary to 3 (7,225), each with budgets `0 .. n + m + 1`, `2^63` and max `u64`.
- Hand-derived scripts: `ab -> ba` (Delete a, Equal b, Insert a), `aa -> a`,
  `a -> aa`, replacement deletes first, identical, empty sides, limit boundaries.
- Rust unit examples (lines at 16, hunk `(2,7,2,4)` -> `(2,3,0,0,3)`).
- Elements: distinct buffers with equal bytes (payload provenance), CRLF, NUL, 255,
  empty strings, comparable structs, large `u64`, no mutation, overlapping inputs.
- Application: 14 fixtures (accept and every rejection class) and an exhaustive
  comparison against filtered projections for all scripts of length <= 3 over
  six symbols and all binary sources of length <= 3.
- Alignment: boundary table (reversed, empty, nested, `2^63`, max `u64`) and a
  9^4 grid checked in `u128` for balance, heights, paired and excess identities.
- Lean oracle rows: all 204 rows (seed `0x0123456789abcdef`, shifts 13/7/17,
  moduli at 0/8/16/24 bits, first row zero, `head = v0` on even rows), independent
  signed-arithmetic expectation, apply accepts exactly when `head == v0`.
- Scratch: allocation bytes for huge budgets on identical, empty-vs-full and
  one-edit inputs are bounded independent of `max_cost`; 100,000 identical lines.
- Size guards: `fits_bytes`, `fits_ops`, `grow_points` with synthetic counts.
- Fault sweeps: fail each allocation in turn for search (with growth, limit miss,
  identical, one-sided) and apply; assert `.Allocation_Failed`, nil result, zero
  net live allocations, and successful reuse after failure. Growth failure keeps
  the old buffer intact.

The Rust unit test's exact script for lines is not asserted by value because the
design only requires the round trip there; value-level equality with Rust is the
coordinator's differential job, and `ref_myers` already pins the recurrence.

## Proofs (`proofs/Diff.lean`)

`applyDiff_sound`, `applyDiff_complete`, `applyDiff_iff` (accepted iff projections are
`a` and `b`), `applyDiff_none_iff` (rejected iff source differs),
`diffSource_take_prefix`; `diffSource_append`, `diffTarget_append`, `cost_append`,
`len_source`, `len_target`, `cost_eq_counts`, `script_balance`
(`n + m = 2 * equals + cost`), `gap_bound`; `build` (initial run plus single edits
each followed by a run) with `build_source`, `build_target`, `build_cost`,
`build_apply`, and `back_reverse` (backward accumulator reversed is forward order);
`advanceX_eq_max`, `advanceX_ge_candidates`, `advanceX_equal`,
`tie_prefers_insertion`, `slot_insert`, `slot_delete`, `boundary_slots_valid`,
`extend_diag`, `slot_recovery`, `retreat_insert`, `retreat_delete`, `retreat_count`;
`alignHunk_balanced`, `alignHunk_heights`, `alignHunk_excess`, `alignOdin_eq`,
`alignHunk_reversed_a`. No `sorry`, `admit` or `axiom`.

Not proved (covered by tests, the Rust transcription and the minimum-cost oracle):
global shortest-path optimality of the search, that the first finish has
`(x, y) = (n, m)`, machine integer ranges, allocation behavior and aliasing.

## Model and replay (`diff.qnt`, `replay/main.odin`)

Variables `op`, `inp`, `res`; actions `diff`, `apply`, `align`. Expected values come
from filtering projections, subsequence-enumeration LCS and branch-before-subtract
hunk lengths, none shared with the Odin code. `step` samples `apply` sources as a
valid projection, a random word, truncated, extended or with a changed last value,
so rejections occur. Replay runs `myers_diff`, `apply_diff` (on supplied scripts,
valid or not) and `align_hunk` on decoded inputs only and compares acceptance, the
exact status tag, output, cost, projections, round trip and all five alignment
fields. Overflow and allocation failure fail the step. The `State` owns clones and
frees them each step. This is sampled coverage, not a proof and not Rust parity.
