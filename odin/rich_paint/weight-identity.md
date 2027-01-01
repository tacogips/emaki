# Resolved weight through paint

Approved at design review. Acceptance below is pending.

At `6937479572a8e8fa83aecd514469fa73a44d409d`, `crates/emaki-gpui/src/fonts.rs`
chooses the first resolved family or system stop, uses the first parsed
token without a catalog and passes a clamped f32 in [100, 900] and independent
italic flag to GPUI. Its mono test checks Menlo, italic and 600. It specifies
neither physical face choice nor raster output. Keep [catalog resolution](../rich_layout/font_catalog.odin)
and the [approved matcher](../rich_layout/native-weight-design.md) unchanged.

After eec5cbeb, [apply_fonts](../rich_layout/native.odin) uses numeric
matching but `native_faces` exports only name and size. [ensure_font](plan.odin)
passes that pair to [font_resolve](raster.odin). Four symbolic UI probes miss
hidden medium and semibold faces. Even successful name lookup or a warm hit
can silently use the default variation.

## Invariant and boundary

For every painted glyph the font used for bounds, ascent and drawing must
match its actual CTRun font, including fallback. Equal name, size and glyph
ID with different effective coordinates must never share a painter font ID
or glyph entry. Returning to the first face must restore its ink in either
insertion order. An unverifiable face fails before publishing a panel.

- Keep the two-field positional `Face`, glyph indices, build and paint calls.
  Propose one additive, zero-default borrowed slice parallel to `View.faces`
  in [plan_types](../rich_layout/plan_types.odin). Check all consumers for
  positional View construction before approval of that extension. Production
  emits one value per face. Only an absent slice denotes legacy input.
  Preserve exact public name lookup and existing verified hidden probes for
  those callers. Never downgrade a failed enriched lookup to legacy.
- In rich_layout snapshot the actual run name, exact point size, slant,
  numeric native weight trait where available and effective variation values
  by axis ID. Reuse the Face fields for name and size. Distinguish no axis
  from an axis at default. Read finite f64 values, normalize omitted values
  to advertised defaults and compare exactly after native quantization.
  Check unique IDs, ordered finite bounds, defaults and membership. Reject
  malformed present values instead of treating conversion failure as omission.
  Keep [wght limits](../../vendor/gekko/text/font_match.odin) separate from CSS clamps.
  Never round through an integer, f32 coordinate or tolerance bucket.
- Keep a reconstruction hint with the value when needed for hidden faces
  and fallback. Capture the resolved base (system or actual base name),
  source size, clamped finite request and slant from the attributed interval
  covering the run. Derive identity from the run itself even when fallback
  ignores the request. Require identity equality in addition to CF equality
  when interning. Carry the matching hint with each retained local face in
  both [cache passes](../rich_layout/cache.odin) through capture, remap,
  replay and eviction. Never infer weight from a name or surrounding style.
- Expose one checked Darwin face resolution operation in rich_layout for
  paint. For named faces try exact creation and apply recorded variations
  preserving other axes. For hidden or fallback faces reuse the sized base
  and [font_match](../../vendor/gekko/text/font_match.odin), then if needed use
  CoreText fallback on the original validated nonempty UTF-8 cluster over
  its full UTF-16 range. Verify the complete returned identity on every
  path. No new family tables, ranking, reshaping or symbolic approximation.
  Keep font_catalog portable and native types out of View.
- Validate index, slice alignment, name encoding and length, size in
  (0, 4096], hint and coordinates before cache access. Reject bad structure
  as `.Bad_Face`, a created substitute or impossible coordinate as
  `.Face_Substituted`. Keep native, allocation and capacity errors distinct.
  Check advertised support against the actual candidate. A cache hit must
  satisfy the same checks. Keep legacy entries separate. Clear face-index
  scratch per prepare. Intern by complete verified value in each painter,
  with a stable bounded ID feeding the existing [glyph key](cache.odin).
  Preserve phase, scale, color, atlas pins and label behavior.

## Ownership

[Stage](../rich_layout/build.odin) all values and nested copies with the
Plan allocator. Release temporary native references at build exit. Cache
retains and copies belong to the cache alone. Failed replacement preserves
the old View. Successful replacement or destruction ends its borrows.
During prepare borrow the cluster and View only. On a miss transfer one
verified +1 CTFont to Font_Rec and clone retained key data with the painter
allocator. Balance native accounting at transfer. Release temporaries,
failed insertions and staged copies on every error. Preserve earlier panels
and [frame ownership](design.md). No retained slice into layout or replay
storage. Destroy fonts once after pending work retires.

## Acceptance after approval

1. Through public build_catalog and ordinary builds inspect real system
   400, 500 and 600 at fixed size, including italic, size overrides, public
   static faces and mixed Latin, CJK and emoji clusters. Independently
   construct medium and semibold system references using platform numeric
   weight descriptors. Require actual hidden faces and discriminating ink
   against regular, bold and each other. Independently obtain fallback runs
   from CoreText. Check glyph IDs, slant, sizes and coordinates on cold,
   cached and restored rows, including both cache passes.
2. Require a default and intermediate collision at equal PostScript name,
   size, glyph, phase and color. Discover installed wght axes independently
   and exercise a real variable face whenever present, including omitted
   default, endpoints and distinct fractional readbacks. Report absence
   explicitly. A missing required collision or hidden control fails with
   diagnostics. Compare both faces in one layout and across A/B/A and B/A/B
   frames, separate painters and reused face indices. Check stable hits,
   no warm uploads, eviction and rerasterization after layout destruction,
   workspace invalidation and allocator reuse. Release the Plan between
   prepare and encode. Verify earlier panels and subsequent fresh builds.
3. In the existing [offscreen harness](harness_test.odin) require real Metal
   submit, completion and target readback at 1x and 2x with validation.
   Draw independent CTFontDrawGlyphs bitmaps at known pens on matching
   backgrounds without production resolution, bounds or raster helpers.
   Compare aligned ink including bearings and color against readback on
   every frame. Use exact comparisons for like bitmap formats and bound
   any compositing tolerance below measured wrong-face differences. Require
   negative controls to fail. IDs, nonempty output and self-comparison
   alone cannot pass. Missing Metal is a failed gate.
4. Test cold and warm malformed metadata, indices, invalid names, sizes,
   NaN and infinities, missing axes, impossible values, mismatched slant,
   unavailable faces and bad fallback ranges. Force capacity, allocation
   and native failures. Assert exact errors, unchanged prior output,
   balanced cleanup and successful retry.
5. Extend [Paint.lean](proofs/Paint.lean) over exact validated values.
   Prove default normalization, separation of absent axes and distinct
   coordinates, and that a hit implies equal identity. Extend [Quint](paint.qnt)
   and [executable replay](replay/main.odin) with bounded colliding faces,
   invalid input, capacity failure, repeat and restoration. Compare actual
   production lookup results and resident identities after init and every
   action using decoded inputs only. Preserve all ledger, catalog and layout
   gates. These checks cover decisions only. Native extraction, lifetimes
   and pixels require the fixtures above.

Coordinator owns inventory and parity checks and
`mise run --jobs 1 test:rich-paint ::: verify:font-catalog`. Require complete
logs and final statuses. After evidence update only the fonts.rs row in
[ODIN-PARITY.md](../../ODIN-PARITY.md) with production, executable tests
and independent review links. Keep unverified cases open. Report provider
ordering, static trait approximation, unavailable variation coverage and
GPUI pixel equivalence separately. CoreText agreement establishes no GPUI
pixel guarantee.
