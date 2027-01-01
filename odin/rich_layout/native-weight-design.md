# Native font weight contract

Approved by independent design review before implementation. Results, one added
tie rule and open gaps are in
[the implementation record](../font_catalog/implementation.md).

## Request and invariant

At `6937479572a8e8fa83aecd514469fa73a44d409d`, `crates/emaki-gpui/src/fonts.rs`
passes a clamped f32 and independent italic flag to GPUI. It specifies no
physical face or tie rule. The matching policy below belongs to Odin.

[build_catalog](font_catalog.odin) already resolves the family and clamps
the weight. [runs.odin](runs.odin) applies line, mark and span overrides.
Today [apply_fonts](native.odin) reduces the result to a bit at 600 and
`font_for` caches that bit. [The native tests](../../tests/font_catalog/native_test.odin)
explicitly expect that loss.

For every nonempty run and size intersection, pass the effective finite
weight clamped to [100, 900] to native matching as an exact f32, widened
without rounding where needed. Preserve fragment size, tracking and italic.
Explicit normal and bold overrides still mean 400 and 700. Preserve raw
ordinary plan styles and clamped catalog styles. Reject NaN and both
infinities before native work with `.Invalid_Data`. Pure catalog operations
still preserve NaN and clamp infinities to the endpoints.

## Matching policy

Gekko text supplies both [the base font](../../vendor/gekko/text/font.odin) and [the matcher](../../vendor/gekko/text/font_match.odin).

Keep catalog order, system stops, configured slots, absent catalog parsing
and ordinary family probing unchanged. Start from the actual sized base,
including the system UI or substituted base. Restrict alternatives to that
family. Keep CoreText glyph fallback for missing characters.

1. Consider same-family descriptors and the base. Prefer the requested
   slant, including a supported italic variant, before comparing weights.
   If unavailable, use the available slant. Resolve slant before applying
   weight so a symbolic copy cannot erase the chosen weight.
2. For a valid OpenType `wght` axis, project the request onto its advertised
   finite interval. Set that numeric coordinate on the selected font,
   preserving other axes. Check actual family, slant and variation on the
   result, accounting for an omitted default and native quantization.
3. For static faces use a valid OpenType OS/2 weight class (1 through
   1000) from bounds-checked big-endian table bytes. When absent, estimate
   from the numeric CoreText weight trait by linear interpolation between
   the platform ultra-light, thin, light, regular, medium, semibold, bold,
   heavy and black anchors mapped to 100 through 900. Saturate outside
   the anchors. Record this approximation as a limitation.
4. Across eligible static and variable candidates minimize absolute
   distance to the request in weight units. Break ties by lower supported
   weight, then normal width preference, then lexical PostScript name.
   Use the nearest available coordinate if the provider quantizes. Discard
   substitutions outside the family. With no usable weight data retain the
   sized base with best available slant. Missing capabilities are ordinary
   fallback. Required native creation failures return `.Native`.

## Lifetime and cache

Keep font_catalog portable. Rich layout passes its clamped request to Gekko. Within a
single resolved base, key `Font_Entry` by size, exact clamped request and
italic, even when two requests select the same face. Preserve separate
actual face interning and the [shape and layout cache](cache.odin) keys
including base and run weights. Keep catalog builds uncached.

Scan family candidates one at a time, retaining only the current winner
and temporary candidate beyond the provider collection. Check counts and
offsets before conversion. Use existing CF accounting for every owned
create, copy and retain. Borrow collection entries only while live.
Release losers and temporaries on every exit. Transfer one owned font per
distinct interval key on successful insertion and return a borrow.
Release on insertion failure and return `.Out_Of_Memory`. Preserve
[staged rollback](build.odin), build-end destruction and separately retained
cache faces. No process-wide variant cache or new dependencies.

## Acceptance after approval

- Extend [Verified.lean](../font_catalog/proofs/Verified.lean) with exact
  scaled clamp bounds, identity and idempotence, interval projection and
  minimum distance with lower-weight ties over nonempty candidate sets.
  Check empty fallback separately. Strengthen [Quint](../font_catalog/catalog.qnt)
  from range alone to exact expected half-unit values independent of the
  clamp helper. Replay changes through 599.5, 600, endpoints, slot and
  italic changes against production resolution. Preserve all existing
  proof, replay and mutation gates. These check abstract decisions only.
- Exercise production matching on installed fonts. Independently inspect
  actual CTFont variation coordinates against directly constructed reference
  fonts at three or more distinct in-range weights including a fractional
  pair within one integer. Bound tolerance by measured provider resolution
  and require distinct reference values. Check axis endpoints, default,
  italic and restricted ranges. For static faces independently map known
  family members to names and weights. Check exact, between, midpoint,
  single-face, missing italic and mixed candidate cases. Include malformed
  tables, invalid axes and unordered candidates in deterministic tests.
- Replace only the loss assertions in the catalog native suite. In
  tests/rich_layout_integration shape identical covered text through
  `build_catalog` and inspect glyph-bearing pieces via `view`. Require
  three independently predicted distinct PostScript faces or discriminating
  reference advances at fixed size, including two below 600. The old
  switch must fail. Never count request fields, cache IDs or identical
  advances as evidence. Fail with fixture diagnostics if required native
  controls cannot be found. Report actual families and observations.
- Repeat through mixed-case aliases, missing-first lists, system stops,
  absent catalog and configured sans, serif and mono slots. Cover glyph
  fallback, italic, size fragments and overlapping overrides. Check
  invalid UTF-8, nonfinite inputs, extreme finite clamps and adjacent f32
  requests. Alternate weights, sizes and slants within one native cache
  and across ordinary cached builds. Compare cold, warm and uncached
  outcomes. Check repeated hits, eviction, allocation and native failures,
  unchanged prior plan, successful retry and balanced releases.
- Coordinator runs the supplied inventory and parity checks and
  `mise run --jobs 1 verify:font-catalog ::: test:rich-layout` with pinned
  tools and isolated temporary storage. Require checked and speed coverage,
  dependency checks and complete logs with exit statuses. Keep generated
  evidence under `.raven`. Report proof scope separately from native results.
  Update only the fonts.rs inventory row after evidence and independent
  review, linking implementation, proofs, tests and review. Keep residual
  limitations visible. No claim of continuous support, identical GPUI
  provider ordering or pixel equivalence.
