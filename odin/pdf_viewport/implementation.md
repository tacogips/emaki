# PDF viewport implementation record

Implements [design.md](design.md). Only `odin/pdf_viewport` changed; no other
package, `mise.toml`, dependency or git state was touched.

## Verification status

Round 1 (independently verified by the reviewer, see review.md; logs under
`.raven/`): Lean audit exit 0 (104 declarations, 82 theorems, standard axioms
only); 32/32 Odin tests under `-vet -debug -o:none`, `-vet -o:speed` and
`-disable-assert` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`; oracle parity 8192
cases; 4-way Rust/Odin differential 7,677 cases, 0 diffs.

Round 2 changed the tests and proofs. The first audit rejected a redundant
premise of `overflow_covers`. The clamped-offset bounds already imply that
the page is at least as wide as the view. Removing the premise strengthened
the theorem. The rerun passed (111 declarations, 89 theorems, standard axioms).
See `.raven/co-viewport-r2b.log` or run `mise run test:pdf-viewport`.

## Files

- `pdf_viewport.odin`: package `pdf_viewport`, importing `../heightmap`. It has
  the ten constants, `ScrollbarGeometry`, `PageWindow`, `Bounds`, and every
  proc in the design signature list, with Rust names kept. Pure functions
  that never read the heightmap are `proc "contextless"`.
- `pdf_viewport_test.odin`: ports of all seven Rust tests, the
  `reader_lod_and_quad` assertion, Bukko pruning and `page_bounds_for` cases,
  extra pathological inputs, a tracking-allocator test (zero allocations, no
  slice or map mutation) and a 4e9-page test showing no window enumeration.
- `proofs/Viewport.lean`: Nat/Int models and theorems listed below.

## Decisions

- **Rust float primitives** are private helpers: `fmax`, `fmin`, `fclamp`,
  `fround`, `fceil`, `sat_u32`, `is_finite`. A single NaN selects the numeric
  operand. `fclamp` uses ordered comparisons and preserves NaN.
- **Signed-zero ties** follow aarch64 `fmaxnm`/`fminnm` (max prefers +0, min
  prefers −0). This is the design's "match the pinned target" rule. The
  existing `heightmap.fmax` returns the second operand on a tie instead, so
  I did not reuse it. The Rust reference build must target the same
  architecture for bitwise differentials to agree on zero signs.
- **`round` and `ceil`** are exact integer-truncation implementations. They
  avoid the `floor(x + 0.5)` form, which double-rounds for values just below a
  half. Magnitudes of at least 2^23 are returned unchanged.
- **`as u32`**: `!(x > 0)` gives 0 (NaN, negatives, −0), `x >= 2^32` gives
  `max(u32)`, otherwise truncation.
- **`keep_window`** is one pass, no allocation. Because `m < max(u32)`, the
  `hi + 1` step cannot wrap.
- **`last_rendered_retain_window`** saturates only, with no cap or reordering.
  `should_prune_last_rendered` expands the original keep window once.
- **`scroll_limits`** and **`page_bounds_for`** call only
  `heightmap.line_start` and `heightmap.text_height` with `uint(page)`. They
  neither copy nor mutate the map; the revision is unchanged.
- **Optional results** return a zero payload with `ok = false`.

## Lean theorems

- Zoom: `clampZoom_bounds`, `clampZoom_idem`.
- Prefix extrema: `fold_lo`, `fold_hi`, `fold_hi_le`, `fold_lo_attained`,
  `fold_hi_attained`, `extrema_spec`.
- Keep window: `keepWindow_none_iff`, `keepWindow_tight` and `keepWindow_spec` (ordered, end below
  n, coverage of every capped page and its valid neighbour, gaps included).
- Retention and pruning: `retain_bounds`, `retain_contains`, `prune_none`,
  `prune_iff` (the complement of inclusive retained membership, including
  absence).
- Stable filtering: `mem_keepIf`, `keepIf_partition`, `keepIf_sorted`.
- Navigation: `keyPageUp_some`, `keyPageDown_some`, `keyPageDown_lt`,
  `keyPageUp_lt`.
- Raster: `retina_range`.
- Scroll (Int model of ordered finite arithmetic): `high_ge_low`,
  `scrolled_down_monotone`, `scrolled_down_bound`, `scrolled_inside`,
  `scrolled_up_bound`.
- Horizontal: `clampX_bounds`, `clampX_inside`, `limitX_fit`, `limitX_nonneg`,
  `fit_centered`, `overflow_covers`.

Scope: the proofs cover integer and ordered-real behaviour only. They do not
cover IEEE binary32, the heightmap representation, memory safety or
Odin/Lean equivalence. Model coverage and proof scope are separate from the
Odin test evidence.

## Proof boundary

`keepIf_partition` proves the sum of the two partition lengths.
The actual membership and ordering checks are separate.
