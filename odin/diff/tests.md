# odin/diff test report

## Verified on macOS with Odin dev-2026-12

Run `mise run test:diff` at the repository root. Both debug and speed
builds matched 17,689 Rust edit scripts and 1,296 hunk alignments.
All 27 native tests passed. Raven audited 179 Lean theorems and replayed
15 fixed and 100 generated cases with no leaks or invalid frees.

## What `diff_test.odin` covers

All package allocations go through the test runner's tracking allocator, and
`ODIN_TEST_FAIL_ON_BAD_MEMORY=true` turns leaks and bad frees into failures.

| Test | Independent evidence | Gap it closes |
| --- | --- | --- |
| `exhaustive_binary_len5`, `_ternary_len4`, `_quaternary_len3` | `min_cost_dp` (prefix LCS table, `n+m-2*LCS`) and `ref_myers` (a literal transcription of the Rust recurrence with signed diagonals and per-depth snapshots). Each pair runs at budgets `0..n+m+1`, `2^63` and max `u64`. `check_one` asserts: <br>- status is `Limit_Exceeded` exactly when `min(budget, n+m) < optimum`, with a nil result; <br>- the script is identical to `ref_myers`; <br>- the script is identical to the no-shortcut general search; <br>- cost equals the DP optimum; <br>- projections are checked by filtering; <br>- the checked round trip reproduces `b`. | Repeated-symbol minimum cost, tie breaking, limit semantics and shortcut agreement. Pair counts 3,969, 14,641 and 7,225 are asserted. |
| `fixture_*` | Hand-derived scripts: `ab→ba` is Delete(a), Equal(b), Insert(a); `aa→a`; `a→aa`; replacement deletes first; identical inputs give all-Equal at budget 0; empty sides. Budget edges at 0, 1, 2, 3 and a length gap above the budget. | Order and tie examples independent of `ref_myers`. |
| `rust_unit_lines`, `rust_unit_alignment` | The two Rust unit examples (lines at budget 16; hunk (2,7,2,4) gives (2,3,0,0,3)). Minimum cost 3 is confirmed by a miss at budget 2. | Rust parity for its own tests. |
| `elements_*` | NUL and 255 bytes, empty and repeated strings, distinct buffers with equal bytes (payload provenance by pointer), CRLF, a comparable struct, large `u64`, no mutation of inputs, overlapping inputs. | Generic comparable elements and ownership of borrowed data. |
| `apply_fixtures` | Fourteen cases: the empty script, insert-only, delete-only, interleaved, wrong Equal, wrong Delete, missing input, trailing input, a bad final op after a valid prefix, and unknown tags 7 and 3. Result and exact status are compared. | Checked application. |
| `apply_exhaustive_against_projections` | All 259 scripts of length ≤3 over 3 kinds × 2 values, against all 15 binary sources of length ≤3. The verdict comes from filtered projections rather than from `apply_diff`. Exact output and nil-ness are compared. | Acceptance iff the source projection matches. |
| `align_boundaries`, `align_grid_invariants` | Hand-computed fields at 0, 2^63 and max `u64`, reversed ranges, and a 9^4 grid checked with `u128` arithmetic: balance, paired = min, at most one filler side, no wrap. | Saturating split alignment. |
| `lean_oracle_rows` | The 204 Rust oracle rows, with the expectation recomputed in signed `int` arithmetic. The Lean oracle executable itself is not invoked. | Oracle-row parity of the Odin side. |
| `trivial_inputs_do_not_reserve_budget` | Counts requested bytes at budget max `u64`. Identical inputs request about `n` ops plus one 16-point block. Empty vs full requests exactly the script. One middle edit stays within the script plus one 16-point block. | No allocation proportional to `max_cost`. |
| `large_identical_lines` | 100,000 string lines at budget 0. | Large depth-0 path and `string` elements. |
| `size_guards`, `grow_failure_retains_old_owner` | `fits_bytes` and `fits_ops` boundaries. `grow_points` returns `.Overflow` before allocating. A failed growth keeps the old buffer intact. | Overflow guards without forging huge slices. |
| `alloc_failure_*` | `Fault` allocator fails allocation k for every k. Covers growth, limit misses, the one-sided path, the identical path and apply. The expectations are: <br>- `.Allocation_Failed` with a nil result; <br>- no leak (`live == 0`); <br>- same call count and result on reuse; <br>- invalid scripts never allocate. | Recoverable allocation failure and cleanup. |

## Limitations

- **Optimality:** it is tested exhaustively only for small alphabets and
  lengths (binary ≤5, ternary ≤4, quaternary ≤3). The Lean file does not prove
  global shortest-path optimality.
- **Machine arithmetic:** the overflow paths (`.Overflow` from the size guards
  and row-width growth) are exercised only through the guard helpers. Real
  input of that size cannot be built.
- **Allocator:** `fault_proc` returns `Mode_Not_Implemented` for resize, so
  any in-place resize in the package would fail the sweeps.
- **Runtime:** the exhaustive tests run about 180k `check_one` calls. If the
  Odin test runner times out, split them into one test per alphabet. They are
  already separate tests.
- **Regression traces:** no failing trace exists, so nothing is checked in
  under `tests`. Minimize any replay divergence first, per AGENTS.md.
