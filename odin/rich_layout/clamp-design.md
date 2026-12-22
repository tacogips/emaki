# Rich span size limits

Proposed for independent Neon review. Implementation and verification await approval.

## Contract

At Rust revision `6937479572a8e8fa83aecd514469fa73a44d409d`,
`crates/emaki-gpui/src/kit/rich_editor/font_rules.rs` preserves an absent
size's base and clamps an explicit size to [1, 400] for shaping only.
Its tests save 24 and reload edited JSON containing 0 or 800, then recover
the original numbers after saving again. Adjacent `sized_shape.rs` projects
intersecting spans onto expanded bytes, uses the last covering size and
floors row height at the base line height. CoreText comparisons below
check the Odin renderer independently of those Rust tests.

Keep the [layout contract](design.md) and [review](review-r2.md) intact.
The [persistence fixture](../../tests/rich_layout_integration/persistence_test.odin)
checks raw spans and face sizes across saves. The [metrics fixture](../../tests/rich_layout_integration/font_metrics_test.odin)
compares a 20 pt span with CoreText. Independent native measurements at
the limits and after reload remain open. No production defect is assumed.

1. [build_commands](build.odin) borrows editor content. In [runs.odin](runs.odin),
   `size_ranges_for_segment` applies `effective_font_size` to present sizes.
   `size_fragments` selects the last covering range, clamps idempotently
   and fills gaps with the unchanged base. No operation writes effective
   sizes back to the store or JSON.
2. In [native.odin](native.odin), `apply_fonts` intersects style and size
   boundaries. `font_for` copies the base at the effective size and keys
   reuse by size, bold and italic. Failed trait copies retain the sized
   face. `native_row` reads actual CTRun fonts, glyphs and advances.
   Follow each glyph's face index into `view.faces`, including substitution.
3. For base size B and resolved line height H, [fragment_row_height](build.odin)
   takes the maximum of H and each overlapping effective size times H/B.
   Baseline is row top + (height − ascent − descent)/2 + ascent.
   A tiny isolated glyph keeps the base line box but uses its own metrics.

## Acceptance after approval

Add a separate Darwin test file `tests/rich_layout_integration/clamp_test.odin`.
Use the public editor and planner offscreen. Keep existing fixtures unchanged.
Use B = 16, H = 24, no tracking or wrap, ample viewport and one ASCII
`0` per isolated row. Use literal expectations throughout.

| Stored pt | Requested pt | Height pt |
| --- | --- | --- |
| absent | 16 | 24 |
| −8, 0, 0.75, 1 | 1 | 24 |
| 1.25, 14.5 | 1.25, 14.5 | 24 |
| 24 | 24 | 36 |
| 399.75 | 399.75 | 599.625 |
| 400, 400.25, 800 | 400 | 600 |

- Check exact range and fragment bytes and sizes. Also check adjacent
  representable f32 values on both sides of each limit at the pure boundary.
  Use absent size with base 401 to expose accidental base clamping.
  Mix base, 1 and 400 on one row, reverse overlapping explicit spans,
  then follow with a base row to detect stale size or height.
- Restore live spans, save with `to_json`, load into fresh commands,
  save and reload again. Also inject literal 0 and 800 into saved 24 JSON.
  Check text, ranges, presence, raw values and styles against independent
  inputs before and after every `build_commands`. Inspect serialized
  `fontSize` values independently. Repeat native assertions on every pass.
- Pin local Menlo by family and explicit PostScript requests
  `Menlo-Regular`, `Menlo-Bold`, `Menlo-Italic` and `Menlo-BoldItalic`.
  Create fresh CTFonts by name at literal target sizes. Verify returned
  names, sizes and character coverage before use. Record OS and resolved
  faces. Missing or substituted controls leave a reported gap and cannot
  pass as the requested face. Release owned references and finish reading
  borrowed views before plan replacement.
- Require the expected row count, exact source coverage, valid face index,
  exact PostScript name, size and nonzero glyph ID from
  `CTFontGetGlyphsForCharacters`. Compare horizontal advance from
  `CTFontGetAdvancesForGlyphs`, height, row top and baseline with absolute
  error **≤ 1/64 pt each**. Accumulate expected tops from a fixed origin.
  Use independent CTFont ascent and descent maxima separately over fonts
  present on each row. Never use planner outputs, a second layout, CTLine
  or production helpers to compute expectations.
- Repeat the matrix with a confirmed missing family before Menlo and a
  distinct installed family after it. Require Menlo. For an all-missing
  list, `pick_family` keeps the first request. Compare with a separate
  family descriptor request for that name and identify OS substitution.
  Separately exercise a character absent from Menlo at both limits, using
  `CTFontCreateForString` on the explicit sized control. Require a distinct
  covering face and check its actual glyph and metrics.
- At both limits check inherited 599.5 and 600, italic, bold italic and
  explicit false overrides. Assert piece weights and styles as well as
  faces. Preserve 400/700 span overrides, native bold at ≥600 and the
  separate [catalog](font_catalog.odin) weight clamp to [100, 900].
  Intermediate native weight axes remain a separate open gap.
- Reject nonfinite explicit sizes and nonpositive or nonfinite bases with
  `Invalid_Data` through the planner. Check the previous plan survives.
  Reject malformed JSON without changing editor state. Finite negative
  span sizes are valid clamp inputs.

## Review gate

Fix only a reproduced discrepancy within the existing API and owners.
[Layout.lean](proofs/Layout.lean) covers discrete properties such as
last-write precedence. It supplies no native metric proof. Extend the
relevant Lean invariant for changed decisions or replay changed state
transitions through public Odin operations against Quint after every step.
Preserve existing gates and retain minimized divergences.

Only the `font_rules.rs` inventory row is eligible after review. Require
direct production, executable fixture and reviewed evidence links there.
Keep it open with any precise remaining gap. The coordinator owns reference
and inventory integrity, diff and parity checks and
`mise run --jobs 1 test:rich-layout`. Require complete logs and exit
statuses before reporting results.
