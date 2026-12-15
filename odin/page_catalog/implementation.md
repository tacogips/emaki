# Page catalog geometry and interaction: implementation

Implements the approved `design.md` (see `design-review.md`) as the headless
Odin package `emaki:page_catalog`. It ports
`crates/emaki-pdf-gpui/src/catalog_grid.rs` and the catalog_view wheel policy
from baseline 6937479572a8e8fa83aecd514469fa73a44d409d. The reference copy is
under `.raven/reference/page-catalog/`.

## Status

The first fully executed verification run (`page-catalog-run.o0dpk55o`) passed
every stage (78/78): native tests in debug and speed with memory tracking, Lean
proofs (119 declarations, 89 theorems), 11,365 compared cases, 14 directed and
100 random Quint traces by the Rust backend, and eight staged mutants. The
review of that run requested changes (F1 to F4). This revision answers them:

- **F1** `check.py` no longer reads, writes or truncates
  `.raven/page-catalog-check.log`, which the calling workflow owns and holds
  open. All gate output goes to stdout and to `.raven/page-catalog-run.*`.
- **F2** (a) the cross-stage contamination guard now matches the real staging
  root (`<run>/stage/`); (b) all eight staged mutants build with `-vet`
  (`omit-range-base` now edits `base := u64(d.pages.start)` to
  `base := u64(0)` in `pages_for_rows`, which keeps the variable used and the
  same semantic mutation); (c) random replay also asserts
  `leaks=0 bad_frees=0`.
- **F3** new native tests: `test_bad_point_precedes_storage_full`,
  `test_enter_on_empty_document`, `test_fractional_device_scale`
  (gesture_test), `test_offsets_near_extent`,
  `test_fractional_scale_layout_and_hits` (grid_test), and trailing-gutter
  assertions in `range_test`. The weak 4e12 layout case was replaced by a
  layout with `rows * dy = 4.4e15` (98% of 2^52) exercised across
  `visible_rows`, `visible_pages`, `page_rect`, `hit_candidate` and `page_hit`.
- **F4** the corrections table below.

### Retry after verify attempt 3

The workflow run `page-catalog-run.08569wtk` stopped at `test-package-debug`
with one failure: `test_fractional_device_scale` (`gesture_test.odin:489`,
"fractional logical point"). Cause: the test point `Point{100.5, 130.25}`
divided by scale 1.5 gives x = 67 exactly, so it was not fractional. This was a
test-input defect, not a production defect. The point is now `Point{100.75,
130.25}`, which is fractional at both 1.25 (80.6, 104.2) and 1.5 (67.1666...,
86.8333...). Production sources were not changed. The 34 tests otherwise
passed in that run; the stages after `test-package-debug` did not run.

### Not executed in this session

Local execution of `odin`, `mise`, `python` and `raven` was denied, so the
edits above have **not been compiled, run or checked**. The workflow's
independent run is the first evidence. Unverified steps: Odin compile and
`-vet` of the three edited test files, the new native tests, the `check.py`
edits (including the staged `-vet` mutant builds and the `omit-range-base`
edit text being unique), and the unchanged proof, compare and replay stages.

Look first if it fails:

- The exact expectations of the new float tests. The 2^52-scale rectangle
  edges are derived by hand and are exact integers by construction. The 1.25
  and 1.5 scale tests assume exact binary division for the chosen points.
- The test count: `check.py` derives it from the sources, so new tests change
  the expected total on their own.
- The `omit-range-base` mutant: the compare witness `P.10.3.8.2.1.2` is
  expected to change from `5 7` to `2 4`. If the `V` family also differs
  because `visible_pages` goes through `pages_for_rows`, the predicted
  `no-range-base` reference already models that.

Not done: an extra `fit_page` case for an overflowing or underflowing `w / h`
ratio (review note 1), and a staged native-test mutant (note 3). The compare
and replay mutants plus the shrink control remain the negative controls.

Commands for the workflow, from the repo root:

```
mise run build:port-raven
mise exec -- python -B odin/page_catalog/check.py
```

`check.py` records commands, seeds and exit codes per run in
`.raven/page-catalog-run.*/manifest.json` and `combined.log`. It fails closed.
An incomplete log is not a pass. It uses the Rust Quint evaluator only.

## File map

| File | Role |
| --- | --- |
| `range.odin` | Row/page range mapping, overscan expansion, page-count and row arithmetic in u64 |
| `grid.odin` | Grid metrics, layout, origins, hit testing, `to_norm`, wheel policy |
| `gesture.odin` | Gesture state machine, caller-owned storage |
| `helpers_test.odin`, `range_test.odin`, `grid_test.odin`, `gesture_test.odin` | Native tests, each `#+test` |
| `consumer/consumer.odin`, `consumer/consumer_test.odin` | External-package usage check of the public surface |
| `proofs/Verified.lean` | Pure Nat/Int theorems for range and ownership arithmetic |
| `proofs/Oracle.lean` | Oracle evaluated against Odin and an independent Python reference |
| `compare/main.odin` | Reads a case file, prints Odin results for the oracle comparison |
| `gesture.qnt` | Quint model with 14 directed runs and the random runs |
| `replay/main.odin` | Raven replay driver, 28 witnesses, per-op input checks |
| `check.py` | The gate |

Tests and replay are kept out of production compiler inputs. Every test-only
source has `#+test`.

## Coordinate convention

Viewport-local logical pixels. Stride origins are `X(j) = j*dx` and
`Y(j) = j*dy - scroll_y`. A cell owns `[origin, next)`. Fitted edges are closed.
Hits outside the viewport are rejected. u32 page and row arithmetic goes
through u64; the largest value, (2^32-1)^2, fits.

The host divides device input by one finite positive scale before layout and
hit tests, and multiplies returned edges by the same scale once for paint
(`test_fractional_device_scale`).

Layout revalidation recomputes the canonical `layout` and requires exact
equality.

## Gesture ownership, lifetimes, atomicity

- The owner is a self-pointer, non-reentrant, and uses caller-owned fixed storage.
- A zero or nil owner, or a copied owner, is rejected (`test_nil_zero_and_copied_owner`).
- Serials are never reused.
- Overflow publishes nothing and reports `Storage_Full`. The stroke is retired.
- Returned slices borrow caller storage until the next mutating call.
- On any error return, no state is changed except the documented retire/cancel.
- The hot path does not allocate (`test_hot_path_never_allocates`).

## Intentional corrections versus Rust parity

Parity is the default. Corrections are limited to the following. Each one has
a native test and, where the logic is pure, a compare, Lean or replay row.

| Area | Rust baseline | Odin | Evidence |
| --- | --- | --- | --- |
| Normalization | `NormPt::from_local(.., 1.0, 1.0)` already clamps to 0..10000 (parity); a nonfinite axis silently maps to 0 | Clamp to [0, 1], convert once to f32 and call the shared `page.norm_pt_from_local`; **reject** a nonfinite coordinate on either axis (`ok = false`) | `test_to_norm_dyadic_table`, compare family N, Lean `norm_*` |
| Width | `width <= 0` forces one column | `grid_metrics` rejects `width <= 0` and nonfinite input | `test_grid_hit_and_fit` and malformed-input tests |
| Hit region | only `x >= 0 && y >= 0` | hits are clipped to `[0, width) x [0, height)` | `test_seam_and_fractional_scroll`, `test_offsets_near_extent` |
| Precision | f32 geometry; `cell_h * aspect` can overflow | f64 geometry, translated origins, a safe `fit_page` branch chosen by the ratio `w / h` | `test_fit_page`, `test_offsets_near_extent`, `test_fractional_scale_layout_and_hits` |
| Gesture storage full | Unbounded Vec | Bounded caller storage; `Overflow` with `Storage_Full`, nothing published; a nonfinite point on a full buffer is `Bad_Point` first | `test_storage_exhaustion`, `test_bad_point_precedes_storage_full`, traces `overflow*Test` |
| Stale activation | A press can outlive a replaced document, mode or frame | Down always retires the prior capture (also on a miss or an invalid down); serials are monotonic and never reused; a changed frame cancels a Browse release (`Stale_Frame`); Enter retires an open press; setters disarm even for an equal value | `test_down_precedence`, `test_enter_on_empty_document`, traces `replacementStaleTest`, `frameCancelTest`, `enterActivateTest`, `modeCancelTest`, `documentCancelTest` |
| Page/row arithmetic | `usize`/`u32` casts can wrap | u64 temporaries; reject if the result exceeds u32 | `test_two_pow_32_pages`, compare families A, L, P, W, V, Lean |
| Non-finite inputs | NaN and infinity propagate | Rejected with a typed reason | Compare and gesture tests |
| Layout equality | Fields trusted | Recompute canonical layout, require equality | `layout_valid` tests |
| Overlap at seams | Boundary handling differs by edge | Half-open ownership `[origin, next)` | `test_seam_and_fractional_scroll` |
| Aspect collapse after translation | Unchecked | Rejected | `test_aspect_collapse_after_translation` |

Parity (not corrections): the constants (card 120..360, 4:3 cell height),
ordinary fit and hit results, selection ordering, closed fitted rectangles and
the wheel direction. `wheel_consumes` follows the Rust view policy; nonfinite
wheel inputs bubble, which only differs for invalid input.

Exact inputs and expected outputs are in the named tests. Cases not in this
table are parity.

## Proof scope, model coverage, native tests

Reported separately:

- Lean proves only the pure Nat/Int arithmetic facts: range monotonicity and
  bounds, visibility bounds, expansion length, absolute page translation and
  normalized bounds. It does not prove the f64 geometry. The oracle checks
  specific points against Odin and Python.
- Quint covers the gesture state machine over two frames, four documents,
  eight points, and the encoded out kinds and reason codes. It does not cover
  float geometry. It uses a point table whose hits are derived by hand.
- Native float tests cover geometry, `to_norm`, seams, fractional device scale
  and extents up to 2^52. No proof covers them.

## Mutant controls

Compare mutants: `omit-upper-overscan`, `omit-range-base`,
`normalization-endpoint`, `absolute-off-by-one`.
Replay mutants: `skip-release-sample`, `silent-finish-full-stroke`,
`ignore-frame-change`, `open-release-edge`.
Each is a single-edit staged copy under `.raven`, built with `-vet`, with
symlinks to `odin/page` and `vendor`. Each must be rejected, with the predicted
reference row or diagnostic.

## Known risks, to check first on a failed run

- FMA contraction in `y_origin` could change the last bit of f64 results
  (the earlier run found zero fused instructions in `-o:speed`).
- f32 `to_norm` table values (`0.9999`, `1 - 2^-24`, `0.0001`) are hand-derived.
- `grid.odin` imports `../page`, and `gesture.odin` and `replay/main.odin` alias
  it as `page_core`.
