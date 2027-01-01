# Font catalog implementation record

This file records what exists and what is exercised. Every check below is owned
by `mise run --jobs 1 verify:font-catalog` or `mise run test:rich-layout`. Only
a complete verification log is evidence of success. The first run of the numeric
weight work failed on one Helvetica Neue expectation at weight 900. That
expectation was corrected and a run after the correction is still pending.

## What was written

* `typography.lower_key` trims Unicode White_Space and returns the Rust
  lowercase key of one name. The parser and tables stay in typography.
* `odin/font_catalog/catalog.odin` holds the pure catalog, `lookup`,
  `resolve_list`, `resolve_style` and `clamp_weight`. `color.odin` holds
  `validate_color` and `to_hsla`. The package imports only typography.
* `odin/rich_layout/font_catalog.odin` adds `build_catalog`, `Native_Catalog`,
  `native_catalog_get` and `enumerate_families`. `native_fonts_init`,
  `build_with` and `build_stage` gained one optional resolved family argument
  with a nil default, so `build` and `build_commands` keep their old path.
* Rich layout clamps the request and calls [Gekko's matcher](../../vendor/gekko/text/font_match.odin)
  with the exact f32 weight, following
  [the reviewed contract](../rich_layout/native-weight-design.md). It ranks
  slant, distance, lower supported weight, normal width and PostScript name.
* One rule refines that contract. Before the name tie break, a variable
  candidate whose present coordinate is nearest to the supported weight wins.
  This is meant to keep the regular and bold system faces at 400 and 700.
* Explicit shaping sizes already clamp in `effective_font_size`. Save, load and
  save for 24, 0 and 800 is already covered by
  `tests/rich_layout_integration/persistence_test.odin` and was not duplicated.

## Checks that exist

* `odin/font_catalog/alloc_test.odin` fails every allocation ordinal of
  `from_names`, `resolve_list` and `resolve_style` and checks allocation balance.
* `tests/font_catalog/catalog_test.odin` holds independent literal fixtures for
  the pinned cases, aliases, ranks, Unicode, parsing, slots, weights and colors,
  plus 1365 exhaustive vectors that restate the Lean selection.
* `tests/font_catalog/native_test.odin` shapes real CoreText text through
  `build_catalog`, compares PostScript names with independently created
  references, checks glyph ids, sizes, advances and run colors, and fails
  allocation ordinals with plan rollback.
* `proofs/Verified.lean` proves abstract selection and generic rank search.
* `catalog.qnt` with `replay/main.odin` replays directed and seeded traces
  through the public procedures. `check.py` builds six single-edit mutants in
  isolated copies and requires each to compile and fail at a predicted field.

## Behavioral mappings

* `color.rs` maps to `color.odin`. Component and alpha channels are checked in
  `catalog_test.odin`. Odin rejects nonfinite and out of range components that GPUI
  passes through, so this stays an open gap.
  `color_boundaries_are_inclusive_and_neighbors_reject` pins the exact bounds and
  the zero projection on rejection. `color_projection_round_trips_on_a_grid`
  checks the projection against an independent HSL inverse. Three further tests
  pin dark and light extrema, near ties, every hue sector, the wrap to zero and
  alpha bits with literal bit pattern expectations. `color-contract.md` holds
  the numerical contract and the historical comparison method. None of this
  proves bit equality with GPUI.
* Hue is narrowed to f32 before a rounded one maps to zero, saturation is bounded
  to [0, 1] and lightness near white is derived from the distances to one.
* `fonts.rs` maps to `catalog.odin` and `rich_layout/font_catalog.odin`. Catalog
  procedures preserve NaN weights like GPUI `f32::clamp`. `build_catalog` rejects
  nonfinite weights before native use.
* `native_test.odin` expects Menlo Regular up to the 550 midpoint and Menlo
  Bold above it, including 599.5.
* Gekko's text tests check ranking, table and axis rejection, system font
  coordinates, Core Foundation ownership and family allocation failures.
  Rich layout checks cache keys, insertion failure, CF balance and the
  family adapter's allocation failures.
* `tests/rich_layout_integration/weight_test.odin` checks Helvetica Neue faces,
  system font advances, slots, spans, fallback, cached builds and the single
  face family Monaco.
* `Verified.lean` proves clamp, projection and nearest selection on scaled
  naturals. It does not cover f32 arithmetic, slant, width or CoreText.

## Gaps

* Weight distance ranks before width. A family without a normal width face near
  the request can change width, as Helvetica Neue does at weight 900 by
  selecting `HelveticaNeue-CondensedBlack`.
* The Quint model uses a restricted token universe. Production chains are
  longer, and the model only agrees on installed names from that universe.
* `to_hsla` uses a piecewise denominator. Equality with GPUI `Into<Hsla>` is
  compared on 517 samples outside the repository under the tolerances in
  `color-contract.md` and never claimed bitwise. No Lean proof covers color.
* The plan now publishes slant, weight trait and variation coordinates for each
  face and `rich_paint` verifies them, following
  [the identity design](../rich_paint/weight-identity.md). Only a View without
  details resolves by name and size. Painting system weights 500 and 600 with
  Metal readback at 1x and 2x still needs a complete run and independent review.
* An installed equal-name pair with distinct coordinates, variable families
  other than the system font and forced CoreText failures remain unverified.
  The Lean paint lemmas and bounded Quint replay cover selection decisions only.
  They establish neither native identity nor pixels.
* Restricted axis ranges, OS/2 fallback to the weight trait on a real font and
  native creation failure have no native fixture.
* Each uncached build enumerates the family once per distinct size, weight and
  slant. No speed measurement was taken.
* The catalog's own native checks observe faces, glyph ids, advances and style
  colors in the plan, not pixels. Pixel checks for exact faces live in
  [the paint identity tests](../rich_paint/weight_identity_test.odin).
* The CoreText family symbol `CTFontManagerCopyAvailableFontFamilyNames` is
  declared by hand because no core binding was inspected. A duplicate declaration
  with other types would collide under `-o:speed`. The identical declaration of
  `CTFontCopyPostScriptName` in the test mirrors the rich_layout one.
* The native tests need Menlo or an equivalent installed family and two distinct
  installed families. They fail rather than skip when controls are missing.
* Provider family order need not equal GPUI's. The catalog preserves the order
  CoreText returns.
* Existing consumers are covered by their own `odin test` runs inside the new
  task. A separate before and after import scan was not written.
* `verify:font-catalog` is wired into the test aggregate in `mise.toml`.
