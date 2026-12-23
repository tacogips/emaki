# CoreText ranges

Design approved. The [comparison tests](coretext_ranges_test.odin) implement
it. This page records no execution result or parity verdict.

For a left-aligned, unwrapped line without tabs or tracking, the public
[layout](../../odin/rich_layout/build.odin) must preserve CoreText's visual
glyph sequence and map each cluster back to its logical half-open UTF-8
range. Selection, IME and hits must describe that same line.

## Independent reference

Use a new Darwin test file here with `#+test`. Build a separate attributed
string from literal text and style ranges with the system UI font at regular
weight. Use `CTLineCreateWithAttributedString` directly. Share only fixture
inputs with `build`. Never derive expected cuts, faces, offsets or rectangles
from the plan or [native helpers](../../odin/rich_layout/native.odin).
Release created and copied objects, borrow runs only while the line lives
and finish reading the view before rebuilding or destroying its plan.

Count UTF-8 bytes and UTF-16 units independently at each scalar boundary.
Read CTRuns in line order, retaining direction, string range, resolved
font, glyph IDs, indices, positions and advances. For each index use the
next greater distinct index in its run or the run end as cluster end.
Map both ends through the boundary table. Preserve repeated indices and
descending RTL indices in the comparison.

Compare flattened public pieces in paint order, including direction,
glyph count, IDs, source and display ranges, resolved PostScript names,
sizes, row-relative x and advances. Check total advance against line width
without trailing spaces. Require exact discrete values and finite numbers.
Allow 1/64 pt absolute error per floating measurement, including totals
and rectangle edges. For integer geometry allow one point per edge only
when rounding near an integer can change the floor. Never relax order,
presence or range checks.

## Required witnesses

- Shape Latin pairs such as `AV`, `To` and `Wa` at 32 pt. Compare default
  shaping with a second native line with kern explicitly zero. Require
  identical glyphs and a width or position change over 1/16 pt. Compare
  Odin with the default line, including a selection ending inside the pair.
- Shape `A日本😀אבגדZ` at 18 pt with `בג` at 28 pt. The cut is bytes
  [13,17) and units [6,8). Require visible Japanese and Hebrew glyphs,
  actual fallback relative to the base face, an RTL span split by size
  and reversed visual fragment order. Check both sides of each cut and
  the following Latin glyph. Compare with a uniform-size native control.
  Try alternate system faces or strings with independently specified
  boundaries if necessary. Fail with observed faces and deltas if no
  witness qualifies. Never assume a fallback name or silently skip.

## Geometry checks

Use explicit line height scaled by the largest size, integral nonzero
viewport coordinates and a distinct nonzero window translation. Derive
row top from viewport y minus scroll. Compare the full row first.

- For Latin use CTLine endpoint offsets. For mixed text select from
  `本` through `ב`, then select only `בג`. In logical run order compare
  each [selection rectangle](../../odin/rich_layout/geometry.odin) with
  the min and max of intersecting cluster advance edges in that run,
  translated to the row and spanning its height. Require a disjoint
  selection with a visible gap. Reject a single enclosing rectangle.
- Compare primary and distinct secondary CTLine offsets with positions
  ordered by visual x. Probe interior points on either side of a caret
  midpoint away from rounding ambiguity. For [hit_test and
  character_index_window](../../odin/rich_layout/query.odin) check local
  bytes and translated UTF-16 units against the nearest reference stop.
  Break exact ties by lower byte then primary. Include RTL and post-emoji
  hits and reject points outside the half-open viewport.
- For `ime_bounds_window` check emoji units [3,5), [4,5) and [4,4).
  Floor interior surrogate endpoints to unit 3. Empty ranges use the
  primary caret with zero width. Nonempty mixed ranges use one envelope
  of floored cluster edges, including across a visual gap. Repeat with
  positive scroll and a narrow viewport cutting through a selected glyph.
  [Clip](../../odin/rich_layout/clip.odin) the integer row and envelope
  before adding the window translation. Require reduced width and height,
  no bounds wholly beyond the edge and rejection of reversed ranges.
  Keep row selection distinct from clipped IME output.

## Acceptance and limits

Run the same comparator against real alternate outputs. Require specific
mismatches for disabled kerning, an Odin build missing the size span,
a shifted selection endpoint and queries using zero window translation.
Each control must build or shape successfully and differ at the intended
observable. Report case, run, range, expected and actual values.

The coordinator owns `mise run --jobs 1 test:rich-layout`. Preserve
[font metrics](font_metrics_test.odin), [media clipping](media_clip_test.odin)
and existing controls. The [Lean proof](../../odin/rich_layout/proofs/Layout.lean)
covers abstract properties including caret ownership and intersection,
not native shaping. No new transition or algorithm is proposed.

At pin `6937479572a8e8fa83aecd514469fa73a44d409d` these three files under
`crates/emaki-gpui/src/kit` set the review scope. Keep unresolved rows open.

- `rich_editor/row_geometry.rs` shares a row x map across consumers.
  Native agreement alone leaves original ligature and CRLF geometry unpaired.
- `rich_editor/sized_shape.rs` shapes clipped size fragments separately.
  Compare original GPUI fragment placement across the same RTL cuts before
  claiming equivalence to a single attributed line.
- `text_element.rs` publishes clipped rows and IME rows to the host.
  Package queries cannot establish that the platform candidate window uses
  the translated clipped bounds or that painting clips selection pixels.
  Those require host observations at the same scroll and origin.

Neon should check reference independence, readable fixtures and executable
positive and negative evidence before accepting any later row mapping.
