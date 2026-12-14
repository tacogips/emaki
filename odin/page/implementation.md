# Page core implementation record

Design: [design.md](design.md). Target: Odin dev-2026-12, package `page`, all files under `odin/page`.

See [test evidence](tests.md) for the Odin suite and Lean audit.

## Files

| File | Contents |
| --- | --- |
| `coords.odin` | `NORM_SCALE`, `Norm_Pt`, `Norm_Rect`, `Px_Rect`, `Coord_Error`, well-formed and area predicates, bounding box, `norm_rect_to_px` (u64 widening, truncating low cast, clamped high edge), `norm_pt_from_local` (f32 order of operations, clamp), `norm_rect_from_unit` (1e-6 snap in scaled units, floor lows, ceil highs), `norm_format` (`Q.RRRR` in a `[6]u8`), `parse_decimal_f64` (Rust f64 syntax pre-validated, then `strconv`). |
| `embed_spec.odin` | `Pdf_Embed_Spec` (allocator + tagged `Pdf_Embed_Page` / `Pdf_Embed_Book`), `Page_Sel`, `Embed_View`, `pdf_embed_spec_parse` / `_parse_named` / `_destroy` / `_resolve`. |
| `model.odin` | `Resource_Error`, `Source_Kind`, `Page_Meta`, `Word_Box`, `Text_Block`, `Text_Layer`, `Image_Region`, `Page_Highlight`, word validation, leases, `Cancel_Token`, `Render_Error`, `Rgba_Bitmap`, `Page_Source_Table` / `Page_Source` with forwarding procedures. |
| `search.odin` | `find_text_in_layer`, `find_text`, `Match_List` owner. |
| `selection.odin` | exact i64/i128 geometry, `lasso_polygon_valid`, `rect_overlaps_polygon`, `expand_sentence`, `select_lasso`, `Selection_Extracted` owner. |
| `*_test.odin` | unit, exhaustive, differential and allocation-failure tests (below). |
| `proofs/Verified.lean` | Lean theorems (below). |

## Decisions where the design left room

- **Errors.** Domain failures are `Spec_Error` / `Coord_Error` / `Render_Error`; resource failures are a
  separate `Resource_Error { None, Overflow, Out_Of_Memory }` returned alongside, never folded into a
  domain value. An invalid lasso is `ok = false, res = .None` with no allocation.
- **Raw rectangles.** `rect_overlaps_polygon` follows `emaki_core::lasso::overlaps` exactly: fewer
  than three vertices never overlap, and the box is used as given with no min/max swap, so a
  reversed raw box fails the contains test and only its corners, center and edges can hit.
- **`Page_Source_Table` result types are unnamed** (documented in comments) so any proc with a
  matching signature type-checks.
- **Cancellation.** `Cancel_Token` is a handle to a heap cell `{refs, flag}`; `retain`/`release` use
  atomics, `cancel`/`is_cancelled` use relaxed store/load. The reference-count decrement relies on
  `intrinsics.atomic_sub_explicit` returning the previous value. A zero or released handle: `cancel`
  and `release` are no-ops, `is_cancelled` is false, `retain` traps with `ensure`.
- **Backend message.** `render_error_backend` rejects invalid UTF-8 (`ok = false`) rather than replace it.
- **Embed source.** `pdf_embed_spec_parse` rejects invalid UTF-8 in `src` as `.Invalid` before any
  allocation (the fragment grammar is ASCII only).
- **Joined text and counts** use `checked_add`; the packed bitmap size is checked as the design says.
  Dynamic array counts come from existing slices, so only the join sum needed an explicit check.

## Tests

- **coords:** literals and a full 10001-value format/parse round trip; quantize `0.00074 -> [7,8]`;
  rejects (`-0.0001`, `1.00001`, NaN, inf, reversal); predicates and bounding box; `[1,2]` at sizes
  1/120/1000/4000; full page at 120x160; 260-case differential; extreme extents (0, max u32) and raw u16
  maxima against the u128 oracle; local-point clamp/nonfinite cases; decimal syntax accept/reject lists.
- **embed:** page 3 with crop, bare book, catalog 2-3 at count 5, page 6 out of range, manual specs;
  about 45 page and 30 book rejects including zero, duplicates, negative, equal/excessive/NaN crops,
  empty fragment/value, reversed ranges, unknown keys, mixed kinds, repeated delimiters, view alone,
  plus signs, u32 max and successor, and a positive crop collapsed by snapping; verbatim `src`;
  allocation failure at the clone.
- **model:** `猫😀` retains `[0,3)` and `[3,7)`; drop rules, equal starts, overlaps, last-per-block reset;
  combining-mark boundaries; invalid UTF-8 rejected; lease counts (acquire = release, empty views
  released); cancellation shared across clones; bitmap overflow before allocation; backend message
  ownership; every callback through fake sources; allocation failure.
- **search:** `猫` in `猫 😀 猫` at `[0,3)` and `[9,12)`; empty query (no allocation, no source call);
  missing layer; `aa` in `aaa`; matches without boxes; duplicate and overlapping words; combining marks;
  a differential against scalar-boundary enumeration (12 texts x 14 queries); never across blocks;
  source-level search (skips absent layers, ignores kind and metadata, leases balanced); failure at
  every allocation site with a leak-tracking allocator.
- **selection:** Alpha/Beta/Gamma fixture (`Beta two.`, two spans across blocks, merge within a block,
  equal block ids not merged), image versus crop, no layer, invalid polygons (2 points, collinear, bow
  tie, repeated vertices) allocate nothing, either winding, `犬です。`, adjacent sentences, every
  terminator, Unicode whitespace and LF, unvalidated ranges, edge-only crossing, point contact,
  degenerate boxes, an exhaustive 22 500-case grid of rectangular lassos against closed-interval
  intersection, allocation failure at every site, independence from borrowed inputs.

## Corrective pass (review findings 1-5)

1. `rect_overlaps_polygon`: `len(poly) < 3` guard and raw (unswapped) box, as Rust.
2. `pdf_embed_spec_parse`: invalid UTF-8 in `src` is `.Invalid`.
3. `cancel_token_cancel` / `cancel_token_is_cancelled`: nil-cell safe (no-op / false).
4. Docs: stale "NOT VERIFIED" notes and speculative caveats removed; [tests.md](tests.md) records results.
5. Tests added for each gap (list in [tests.md](tests.md)); test count 57 -> 65.

The reviewer already confirmed `strconv.parse_f64` behavior, `atomic_sub_explicit` returning the previous
value and the `.5`/`1.`/`1e-400` cases (57/57 passing, no leaks). **Status of this pass:** the shell denied
`odin` and `raven`, so the corrective edits were not compiled or run here. The coordinator must run the
commands in [tests.md](tests.md). `proofs/Verified.lean` is unchanged: its overlap theorems concern closed
intervals, not the raw reversed-box rule.

## Lean (`proofs/Verified.lean`, namespace `Emaki.Page`)

Universal statements over `Nat`, `omega` plus core lemmas only, no `sorry`, no admits, no axioms:

- `lo_mul_le`, `le_hi_mul`, `hi_le`, `lo_le_hi`, `lo_lt_hi`, `axis_covers`: for `a <= b <= 10000`,
  `L <= H <= d`, `L*S <= a*d`, `b*d <= H*S`, and strict `L < H` when `a < b` and `d > 0`.
- `project_in_bounds`, `project_positive`, `project_point_ordered`, `project_zero_extent`: lifted to
  both axes (in-bounds for well-formed, at least one pixel for positive rectangles).
- `widen_bound` (`a*d + 9999 < 2^48` for u16 x u32), `hi_fits_u32`, `lo_fits_extent`.
- `format_digits`: quotient at most 6, each remainder digit below 10, digits reassemble the u16.
- `overlap_symm`, `overlap_iff_common_point`, `boxes_share_point_iff`: inclusive overlap is exactly a
  shared point on both axes (the specification of a rectangular lasso hit).
- `merge_covers_current`, `merge_covers_next`, `merge_no_gap`, `merge_disjoint`: the span merge step.

Scope: these say nothing about float parsing or snapping, the Odin code, allocation, UTF-8, or general
polygon predicates; those rest on the tests. No state machine was introduced.
