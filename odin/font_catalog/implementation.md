# Font catalog implementation record

This file records what exists and what is exercised. Every check below is owned
by `mise run --jobs 1 verify:font-catalog`. The task passed in the recorded
verification log, which is the only evidence of success.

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
* Weight is clamped before the planner. The planner still requests bold at 600
  and above and italic independently. Numeric weight axes are not requested.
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
  checks the projection against an independent HSL inverse. Neither proves
  equality with GPUI.
* `fonts.rs` maps to `catalog.odin` and `rich_layout/font_catalog.odin`. Catalog
  procedures preserve NaN weights like GPUI `f32::clamp`. `build_catalog` rejects
  nonfinite weights before native use.
* `native_test.odin` asserts that weights 100, 300, 500 and 599 share the regular
  native face, that 700 and 800 share the bold face, and that the planner keeps
  each numeric weight. This pins the loss of GPUI numeric weight axes and does
  not claim equivalence.

## Gaps

* The Quint model uses a restricted token universe. Production chains are
  longer, and the model only agrees on installed names from that universe.
* `to_hsla` is a mathematical fixture. Equality with GPUI `Into<Hsla>` is
  unverified because that conversion body is absent from the pinned source.
* Native checks observe faces, glyph ids, advances and style colors in the plan.
  They do not observe final pixels. `rich_paint` is not exercised by the new
  tests, and its existing tests are unchanged.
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
