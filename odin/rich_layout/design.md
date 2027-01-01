# Rich layout contract

Design for Odin dev-2026-12 on 64-bit macOS. Produce a headless, immutable
layout for a Metal client. The coordinator owns the independent Rust differential,
task integration and full suite. This stage specifies the interface and gates only.

## Public API for the differential

Import as `import l "../../odin/rich_layout"`. Declarations below omit bodies
and private storage. Aliases d, c, r, t, h and dec denote ../document,
../rich_commands, ../rich, ../typography, ../highlight and ../decor. A denotes
base:runtime.Allocator. Ranges are half-open. uint is 64-bit. Option presence
is independent of zero. Slice order is observable.

```odin
R :: d.Range // from, to: uint
Opt_Range :: r.Opt(R)
Color :: r.Rgba
Error :: enum u8 { None, Invalid_Utf8, Invalid_Data, Overflow, Out_Of_Memory, Native }
IRect :: struct { x, y, w, h: i32 }
Rect :: struct { x, y, w, h: f32 }
Point :: struct { x, y: f32 }
Anchor :: struct { id: u64, pos: uint }
Segment_Kind :: enum u8 { Text, Block }
Segment :: struct { kind: Segment_Kind, bytes: R, id: u64 }
Edge :: enum u8 { Start, End }
Owner_Kind :: enum u8 { Text, Marker_Start, Marker_End }
Owner :: struct { kind: Owner_Kind, index: uint }
Boundary :: struct { source, display: uint }
Expanded_Tabs :: struct { text: string, boundaries: []Boundary }
Size_Range :: struct { bytes: R, size: f32 }
Decoration :: struct { color: Color, thickness: f32 }
Style :: struct {
    weight: f32, italic: bool, color: Color,
    underline, strike: r.Opt(Decoration),
}
Text_Run :: struct { len: uint, style: Style }
Styles :: struct {
    base: Style, palette: ^dec.Palette, line: dec.Line_Format_Style,
    tokens: []h.Line_Token, marks: []dec.Mark, spans: []r.Rich_Span,
}
Stop :: struct { offset: uint, x: f32 }
Row_X_Map :: struct { stops: []Stop }
Total_Fit_Row :: struct { bytes: R, word_spacing: f32 }
Ime_Stop :: struct { offset: uint, x: i32 }
Ime_Glyph :: struct { bytes: R, x0, x1: i32 }
Ime_Row :: struct { rect: IRect, stops: []Ime_Stop, glyphs: []Ime_Glyph }
Geom_Run :: struct { bytes: R, rect: IRect, composing: bool }
Visual_Row :: struct { line: uint, wrap_index: u32, bytes: R, rect: IRect, runs: []Geom_Run }
Media :: struct { id: u64, rect: IRect }
Block_Ref :: struct { id: u64, start: uint }
Target :: struct { kind: Segment_Kind, id: u64, bytes: R, rect: IRect }
Row_Input :: struct {
    source: string, expanded: Expanded_Tabs, display_range: R,
    gaps, fragment_edges: []uint, line_start: uint,
    origin_x, row_y, row_height, row_width: f32, last_row: bool,
    selection: R, caret: r.Opt(uint), composition: Opt_Range,
    boundaries, marker_edges: []uint,
}
Row_Geometry :: struct {
    xmap: Row_X_Map, piece_xs: []Stop, runs: []Geom_Run, ime: Ime_Row,
    selection: r.Opt([2]f32), caret_x: r.Opt(f32),
}

Paragraph_Stack :: struct { origin_y, height: f32 }
stack_y :: proc(stack: Paragraph_Stack) -> f32
push_text :: proc(stack: Paragraph_Stack, height: f32) -> Paragraph_Stack
push_block :: proc(stack: Paragraph_Stack, x, width: i32, height: f32) -> (Paragraph_Stack, IRect)
valid_anchor :: proc(text: string, para: R, pos: uint) -> (R, bool)
segment_paragraph :: proc(text: string, para: R, elements: []Anchor, a: A) -> ([]Segment, Error)
caret_owner :: proc(head: uint, markers: []R) -> Owner
marker_caret_rect :: proc(rect: IRect, edge: Edge, stroke: f32) -> Rect
marker_ime_row :: proc(rect: IRect, index: uint, markers: []R, stroke: f32, a: A) -> (Ime_Row, Error)
expand_tabs :: proc(source: string, a: A) -> (Expanded_Tabs, Error)
display_exact :: proc(e: Expanded_Tabs, offset: uint) -> (uint, bool)
display :: proc(e: Expanded_Tabs, offset: uint) -> uint
source :: proc(e: Expanded_Tabs, offset: uint) -> uint
row_intersection :: proc(left, right: R) -> (R, bool)
display_range_for_row :: proc(e: Expanded_Tabs, start: uint, bytes, row: R) -> (R, bool)
caret_in_row :: proc(e: Expanded_Tabs, start, head: uint, row: R, last: bool) -> (uint, bool)
colored_runs :: proc(e: Expanded_Tabs, start: uint, styles: Styles, a: A) -> ([]Text_Run, Error)
effective_font_size :: proc(size: r.Opt(f32), base: f32) -> f32
size_ranges_for_segment :: proc(text: string, segment: R, e: Expanded_Tabs, spans: []r.Rich_Span, base: f32, a: A) -> ([]Size_Range, Error)
size_fragments :: proc(text: string, sizes: []Size_Range, base: f32, a: A) -> ([]Size_Range, Error)
clipped_runs :: proc(runs: []Text_Run, bytes: R, a: A) -> ([]Text_Run, Error)
wrap_breaks :: proc(stops: []Stop, break_after: []uint, width: f32, a: A) -> ([]uint, Error)
row_height :: proc(row: R, fragments: []Size_Range, base, height: f32) -> f32
alignment_offset :: proc(align: r.Block_Align, width, natural: f32) -> f32
plan_total_fit_rows :: proc(text: string, stops: []Stop, width: f32, a: A) -> ([]Total_Fit_Row, bool, Error)
justify_row :: proc(stops: []Stop, gaps: []uint, natural, width: f32, enabled: bool, a: A) -> (Row_X_Map, Error)
justify_row_with_spacing :: proc(stops: []Stop, gaps: []uint, spacing: f32, a: A) -> (Row_X_Map, Error)
x_for_byte :: proc(m: Row_X_Map, offset: uint) -> f32
byte_for_x :: proc(m: Row_X_Map, x: f32) -> uint
build_row_geometry :: proc(input: Row_Input, m: Row_X_Map, a: A) -> (Row_Geometry, Error)
split_runs :: proc(text: string, start: uint, boundaries: []uint, a: A) -> ([]R, Error)
intersect :: proc(left, right: IRect) -> IRect
is_empty :: proc(rect: IRect) -> bool
to_hit_box :: proc(rect: IRect) -> [4]i32
clipped_media :: proc(rect, viewport: IRect) -> (IRect, bool)
clip_rows :: proc(rows: []Visual_Row, viewport: IRect, a: A) -> ([]Visual_Row, Error)
snapshot_to_targets :: proc(rows: []Visual_Row, media: []Media, blocks: []Block_Ref, a: A) -> ([]Target, Error)
ime_bounds :: proc(rows: []Ime_Row, viewport: IRect, bytes: R) -> (IRect, bool)
```

Allocating pure functions take a caller scratch allocator (normally a scoped
arena). Results belong to that scope. With a freeing allocator delete each
nonempty result slice, including each nested slice and expanded text, once
with a. Return exact independent arrays, including copied xmap stops and
clipped run lists. No retained input pointers. Free partial results on error
or reclaim with the enclosing arena. Nonallocating helpers assume valid UTF-8,
finite metrics, validated expansion tables and sorted unique logical stops,
gaps and disjoint markers. Invalid anchor candidates always miss. Missing
options return zero payload. Failed allocating calls return zero outputs.

## Plan, native shaping and queries

```odin
Content :: struct {
    text: string, selection: d.Selection, marked: Opt_Range, revision: u64,
    spans: []r.Rich_Span, blocks: []r.Block_Entry, elements: []r.Rich_Element,
}
Cursor :: enum u8 { Bar, Block, Underline }
Inputs :: struct {
    doc_version, fold_version, font_key, content_key: u64,
    viewport: IRect, scroll_y: f32, wrap_width: i32, wrap: bool,
    marked: Opt_Range, selection: d.Selection,
}
Options :: struct {
    inputs: Inputs, font: t.Text_Style_Spec, cursor: Cursor,
    foreground: Color, palette: ^dec.Palette, tokens: [][]h.Line_Token,
    formats: []dec.Resolved_Line_Format, marks: []dec.Mark,
}
Glyph :: struct {
    id: u16, face: uint, bytes: R, display: R, pen: Point, advance: Point,
}
Face :: struct { postscript_name: string, size: f32 }
Piece :: struct { display: R, pen: Point, style: Style, glyphs: []Glyph, rtl: bool, rise: f32 }
Position :: struct { offset: uint, units: uint, x: f32, secondary: bool }
Content_Top :: distinct i64
content_top :: proc(points: f32) -> (Content_Top, Error)
Row :: struct {
    visual: Row_Visual, ime: Row_Ime, segment: R, display: R,
    content_top: Content_Top, height, origin_x: f32, baseline_offset: [2]f32,
    pieces: []Piece, positions: []Position,
    selection, marked: []Rect, caret: r.Opt(Rect), block: r.Opt(u64),
}
Background :: struct { rect: Rect, color: Color }
View :: struct {
    text: string, translation: f64, inputs: Inputs, faces: []Face, rows: []Row, heights: []f32,
    visible: []Visual_Row, media, raw_media: []Media, backgrounds: []Background,
}
Hit :: struct { row: uint, position: Position, media: r.Opt(u64) }
Workspace :: struct { /* private */ }
Plan :: struct { /* private */ }
content :: proc(commands: ^c.Rich_Commands) -> Content
workspace_init :: proc(w: ^Workspace, a: A) -> Error
workspace_destroy :: proc(w: ^Workspace)
plan_destroy :: proc(p: ^Plan)
build :: proc(p: ^Plan, w: ^Workspace, data: Content, options: Options) -> Error
build_commands :: proc(p: ^Plan, w: ^Workspace, commands: ^c.Rich_Commands, options: Options) -> Error
view :: proc(p: ^Plan) -> View
is_current :: proc(p: ^Plan, live: Inputs) -> bool
wrap_metrics_changed :: proc(p: ^Plan, width: i32, font_key: u64) -> bool
hit_test :: proc(p: ^Plan, live: Inputs, point: Point) -> (Hit, bool)
ime_bounds_window :: proc(p: ^Plan, live: Inputs, units: c.UTF16_Range, origin: Point) -> (Rect, bool)
character_index_window :: proc(p: ^Plan, live: Inputs, point, origin: Point) -> (uint, bool)
```

* content borrows c.text, selection, revision, spans, blocks and elements.
  Convert present c.marked_text_range via c.utf16_range_to_bytes on that
  text. The public API floors stale raw marks. Preserve reversed endpoints
  and ignore reversed marks in geometry. build_commands calls build with
  content. Both overwrite the Inputs document revision, marked range and
  selection from data. The host supplies content_key, changed on every
  other change affecting output including formatting, media, cursor,
  colors, tokens and decorations. Command revision alone is insufficient.
  Use the resulting view.inputs for comparison. Compare presence and values,
  including scroll, viewport, wrap, fold and font. An absent plan always
  misses. wrap_metrics_changed compares only width and font on a present plan.
* Plan and Workspace are serialized, zero-initializable, move-only owners.
  Initialize workspace with a live, failure-reporting freeing allocator.
  Build into a zero or live Plan. Stage all storage using the workspace
  allocator, including text, face names, style values, UTF-16 prefixes,
  glyphs, run indices, all rows and query tables. Commit by infallible
  swap and destruction. A failed call preserves every previous Plan and
  borrow. Reset temporary lengths and release all native references on
  every exit. Destroy zeroes and is repeatable. Allocator outlives both.
  Read-only view borrows expire only on successful replacement of that
  Plan or its destruction. Input edits, frees, workspace reuse/destruction
  and builds into other Plans cannot affect it. Never read caller text
  after return. The caller may pass prior view data during replacement.
* Reuse scratch capacity only. Each build starts logically empty. No
  semantic cache, controller/heightmap write, painting, GPU setup, event
  handling or window creation. [Surface publication](frame-design.md) adds a
  revision and invalidation flag to Plan. A new stateful cache would
  require a separately reviewed Quint init and transitions, Raven safety
  check and real Odin replay of all operations and observables including
  failure, invalidation, stale installs and eviction before acceptance.
* Validate UTF-8, ordered in-bounds scalar segment ranges, positive base
  size and resolved line height, finite geometry, nonnegative dimensions,
  and checked lengths, products, accumulated widths, indices and native
  conversions before use. Invalid UTF-8 → Invalid_Utf8, malformed inputs
  or incomplete run coverage → Invalid_Data, limits/arithmetic → Overflow,
  allocator failure (including dependencies) → Out_Of_Memory, failed native
  calls or inconsistent native indices → Native. No silent skipped rows.
  Use signed 64-bit CFIndex on this platform, u16 glyph IDs, native f64
  points and checked f32 plan values. Use saturating i32 rectangle arithmetic.

A row's top is a checked sum in content coordinates with 24 fractional bits.
A published View translates it by the viewport top minus scroll. A manually
assembled View defaults to zero translation. The baseline stores the center
and ascent separately to preserve the original order of float additions.
Piece and glyph pens store their view x and native upward ordinate. Read a
published row, its integer rectangles and its pens through the procedures in
`frame_access.odin`. Selection, marked ranges, carets, backgrounds and clipped
rows and media are published in view coordinates.

## Invariants reviewed against the sources

Reference revision `6937479572a8e8fa83aecd514469fa73a44d409d` under
`crates/emaki-gpui/src/kit`. The following rules trace to layout.rs and
rich_editor/{layout_rules,caret_rules,font_rules,text_rows,sized_shape,
row_map,row_geometry,stack_rules,rich_text_element,rich_text_tests}.rs.
Use Rust pure outputs with identical supplied measurements as the oracle.
Native differences below have independent CoreText checks.

### Source, expansion and styles

1. Split like d.document_line_range, excluding LF and keeping the last
   empty line. Keep CR in the source. Represent CR and other Gekko-rejected
   non-LF hard controls by zero-advance boundaries in the native adapter,
   preserving source and display offsets. Each paragraph is covered once by
   increasing nonempty segments. Accept only a complete three-byte U+FFFC
   inside it, checking addition before slicing. First element at a position
   wins, irrespective of display mode. Unmatched markers remain text. Keep
   the winning element index for metrics. Empty segmentation yields one
   empty text row in the planner only.
2. All source bytes are absolute except expansion pairs and segment-local
   tokens. Display bytes are segment-local throughout, including wrapped
   stops. Reset column per segment. Each scalar adds one column except tab,
   which adds 4 minus column modulo 4 ASCII spaces. Start at (0,0), append
   both ends after each scalar. Both projections strictly increase. Exact
   source boundary lookup round trips. Floor either coordinate to its
   predecessor, clamping past end. Intersect source with segment, project,
   intersect display with row, reject empty. Interior wrap ends belong to
   the following row, final end to the last, including empty text.
3. Rebase line tokens after clipping to segment. Sort unique clamped source
   endpoints of tokens, marks and spans with both ends. Emit positive
   differences of floor-mapped display boundaries. Preserve separate runs
   even when equal. First covering token supplies palette color if found,
   line color takes precedence, else base fallback. Nil palette disables
   syntax. Apply line weight/style, ordered overlapping marks (color then
   alpha, weight, italic, underline with thickness, strike at 1), then
   ordered spans by present field (bold 700 or normal 400, italic, color,
   underline, strike). Explicit false clears. Enabled span decoration captures
   current foreground at thickness 1. Line opacity multiplies foreground
   last via dec.rgba_mul_alpha. Emit line background under span highlights
   then mark backgrounds in order, with selection above. Geometry consumes
   block alignment only. Keep persisted data intact.
4. For size, intersect nonempty source span with segment first, reject
   invalid clipped UTF-8 endpoints and require exact expansion. Clamp
   explicit sizes to [1,400], preserve absent base. size_fragments rejects
   malformed display ranges and partitions at every distinct endpoint.
   Last covering size wins. clipped_runs intersects checked cumulative run
   lengths with the requested interval and preserves style and coverage.
   shape_sized_runs is the native stage of build. Validate complete display coverage
   before passing style and size intersections to the native adapter.

### Measurement and rows

* Use pinned ../../vendor/gekko/text line_init, line_metrics and line_stops
  for uniform lines. Keep each Line at a stable address until line_destroy.
  Read the legal caret lattice of a segment from caret_boundaries: it needs no
  font and no line. Use t.family_list_for_slot, parse present lists via t.parse_font_family_list,
  release via t.destroy_family_list and use the system face for absent lists.
  Use t.direction_of
  and t.resolved_line_height. Gekko Color_Run cannot change fonts. For
  rich lines apply actual CTFont size, family, weight and italic traits,
  tracking and writing direction to UTF-16 ranges of one attributed
  paragraph. Use CoreText typesetter lines for the chosen row ranges,
  preserving contextual shaping and fallback. Extract CTRun glyph IDs,
  positions, advances, resolved faces, direction and string indices in bulk.
  Group equal cluster starts, derive logical ends from sorted distinct
  starts and run ends, map to UTF-8 with prefix tables. Preserve visual
  order separately. Each glyph names its face index and covering source
  and display interval. Never infer advance from scalar count or subtract
  unrelated visual carets at a bidi boundary.
* Build logical cumulative advances from measured cluster widths, including
  trailing whitespace. Use Gekko composed stops to restrict native breaks
  and hits, preserving combining, emoji modifier, flag and ZWJ sequences.
  Respect native ligature carets. Where a cluster has no interior caret,
  use its leading position for interior scalar IME stops and its full
  extent for overlapping queries. Apply a style crossing an indivisible
  cluster at its leading scalar. Keep the pure scalar mapping unchanged.
  Read CTLine primary and distinct secondary offsets on the final row.
  Use per-direction run extents for disjoint selections, highlights and
  marked ranges. Never sort logical bytes by visual x. Position.x, glyph
  and piece origins are surface-local logical points, y down, glyph origins
  on the adjusted baseline. Use Gekko baseline_y with final row metrics.
* No wrap means a single row per text segment. With wrap, use width
  max(1,wrap_width). For unsized normal text use native line suggestions
  at safe boundaries as the macOS counterpart to GPUI wrapped lines. For
  sized text use wrap_breaks with measured stops. Start at first stop
  (empty input gives [0]). Allow whitespace to hang. At first nonspace
  overflow take the last break just after whitespace, otherwise the last
  fitting stop, advancing by at least one. End at terminal stop. The
  planner special-cases empty text. Row height is max(base height, each
  overlapping size × base height / base size). Center/right shift by half/all
  positive spare width, else zero. Use trimmed row width for sized rows and
  shared capped wrapped segment width for unsized rows.
* For wrapped Justify try total fit first. Return false with None error
  for nonfinite width or width ≤ 1, empty text, fewer than two stops or
  Unicode nonspace words, first strong RTL, nonpositive/nonfinite first
  gap or no feasible solution. Fall back to greedy. Measure predecessor x
  differences in f32, clamp at zero then widen to f64. Use ../justify
  init with first gap, push_gap(actual,1), push_word(width,scalar count,0),
  set_end_hang for measured trailing is_hanging_punctuation capped at word
  width, solve with one width and word_spacing_only. Release layout lines
  and destroy Paragraph. Propagate resource errors. Nonfinal end is start
  of word at exclusive line.end. Cover leading and trailing space from
  zero to text length, last spacing zero.
* A gap is the last whitespace start between words. At byte b count k
  gaps strictly before b. Greedy nonfinal justified rows distribute
  S = floor(max(0,width − trimmed width)) over g gaps by adding
  k × (S div g) + min(k,S mod g). Disabled or gapless is identity.
  Explicit spacing adds k × spacing and clamps x at zero, except identity
  for no gaps or abs(spacing) < 1e-4. Rust has no individual 1px gap
  clamp. x_for_byte uses predecessor or first, byte_for_x nearest absolute
  distance with first logical tie, empty gives zero. **Amended in round 2:**
  a row that contains any RTL CTRun is never justified. Its map is the
  identity (natural CoreText offsets), neither the greedy distribution nor
  total-fit word spacing is applied, and `justify_row`/`justify_row_with_spacing`
  remain pure logical-stop functions for the Rust differential. The earlier
  "visual gap order" wording is withdrawn: visual-order spacing of whole runs
  has no Rust counterpart and cannot be checked by the differential.

### Shared geometry

* stack_y adds origin_y and height. push_text and push_block return the
  updated stack by value. Stack from viewport.y minus scroll_y, x at viewport.x including any
  host gutter. Reset wrap_index per logical line, counting blocks. Block
  uses full viewport width, floor y and max(1,ceil(metrics.height)).
  Accumulate text heights without integer rounding. Publish per-line sums,
  all raw rows, clipped visible rows, clipped media and corresponding
  original media boxes for visible blocks.
* Row_Input.source is the segment. The pure map is row-relative. Piece
  starts are sorted unique row start, interior ends of gap scalars and
  interior fragment edges. Native pieces also split by style, face and
  direction. Use the same adjusted map for glyph placement, caret,
  selection, IME and hit testing. Truncate origin and row width, floor y,
  floor height with minimum one. split_runs excludes Unicode whitespace
  and cuts before specified absolute boundaries (token edges in build).
  Run x adds floored relative x to integer origin, width is at least one
  after flooring the difference. Split visual runs at direction changes
  and use positive extents. Flag composition on interval overlap. Clip
  rows and runs independently to positive viewport intersections. Targets
  omit composing runs, use blocks indexed by line with saturating start
  subtraction, then append media. Hit boxes are left, top, right, bottom.
* Text IME glyphs cover each source scalar intersecting the display row,
  including each portion of a split tab. Stops belong to scalar starts
  in the row plus final segment end on the last row, excluding marker
  edges. Pass caret only for collapsed selection and Text ownership.
  Marker start beats any marker end, then Text. Marker glyph fills block,
  start stop at left and owned end at truncated right minus stroke (truncate
  after subtraction). Marker caret fills height. Text bar is 2 wide, block
  and underline 0.6 × base size, underline bottom 2 high. Selected marker
  uses whole box. Keep marked rectangles separate from selection.
* Reject stale live inputs and reversed IME queries. Convert each UTF-16
  endpoint by frozen scalar prefix floor, clamping past end. ime_bounds
  returns first visible matching row, exact stop for empty range (zero
  width), otherwise min/max of both edges of overlapping glyphs. Clip y
  by row and viewport and x by viewport, allowing touching x edges.
  Add window origin once after clipping. Inverse queries subtract it once.
  Hit inside half-open viewport and row y band uses nearest visual legal
  position including secondary offsets, ties by logical byte then primary.
  Expanded spaces map only to real tab endpoints. Block hits choose nearest
  edge and carry media ID, resolving shared ownership for the caret.
  Outside viewport or missing row returns false. Return frozen UTF-16 units
  for character_index_window. No native call or allocation during queries.

## Round 2 contract (review.md findings 1-10)

The exported API above is unchanged. Everything below is behavior of existing
procedures, recorded here so `rich_paint` and the coordinator's differential
can rely on it.

* **Empty and reversed ranges split.** `colored_runs` and `size_fragments`
  treat every endpoint of every token, mark, span and size range as a split
  point, as text_rows.rs and sized_shape.rs push all endpoints into
  `boundaries`. An empty, reversed or fully clamped interval is never active
  but still cuts: `size_fragments("ab", [{1..1}])` is `0..1, 1..2`, and a span
  `{1,1}` on `"ab"` gives two runs of length 1 with equal styles. A reversed
  size range is still `Invalid_Data` (Rust returns `None`). The syntax fallback
  stays `Styles.base.color` (design rule 3); Rust falls back to `palette.text`,
  so the differential must pass `base.color = palette.text` when it supplies a
  palette.
* **Measured rows (planner only).** Pure `build_row_geometry` keeps the Rust
  scalar mapping bit for bit. For rows shaped natively:
  * `Ime_Glyph` of a scalar inside an indivisible cluster spans the whole
    cluster: x0 is the floor stop of the scalar start, x1 the first stop at or
    after its end. Interior scalar `Ime_Stop`s keep the leading position, so
    `ime_bounds_window` of `e` or the accent in `"é"` equals the cluster,
    and an empty range is a zero width stop.
  * A row with an RTL run uses per-CTRun extents (min of x, max of x + advance
    over the run's glyphs overlapping the range, found by binary search in a
    monotone run) for `Geom_Run`, `Ime_Glyph`, `row_selection_rect`, `row_marked_rect` and
    highlight backgrounds. Logical runs split at CTRun boundaries; every box is
    positive and boxes of different runs are disjoint. No two carets are
    subtracted across a bidi boundary. Backgrounds of the selection are the
    very rectangles of `row_selection_rect`, so they cannot diverge.
  * Sized alignment of a row with RTL runs uses its logical width: the sum of
    glyph advances of clusters before the trimmed end, not the primary offset
    of the logical end (which is 0 in an RTL run).
* **Hit positions.** A block row lists both of its own edges (`marker.from`
  and `marker.to`, ordered by x), whatever caret ownership gives the IME
  stops; the right half of a block chooses its end edge even when the next
  block owns the shared IME stop. A text row keeps positions on marker edges
  (only `ime.stops` drop them), so text between two markers is hit testable.
  `Row.positions` is always sorted by x.
* **Native shaping.** A CTRun's cluster ends come from its sorted distinct
  string-index starts and the run end, found by binary search, so
  non-monotone runs shape; glyphs are emitted in visual order. A cluster whose
  display range is empty is `Native`. `Out_Of_Memory` is reported exactly for
  allocator failure everywhere (`cf_to_owned`, lattice storage); `Native` only
  for failed native calls and inconsistent indices. CoreFoundation, CoreText
  and CoreGraphics symbols that Odin's core bindings declare are called
  through them; the few remaining declarations use `CF.Index`, `CG.Float`,
  `CG.Point` and `CF.Range`.
* **Fonts.** A family list resolves to the first name that CoreText maps to
  a face of that family (case-insensitive); generic or absent names use the
  first name and CoreText's own fallback.
* **Cost.** Block anchors are found by an advancing cursor (linear in anchors
  plus markers per paragraph). Run lookup for bidi geometry is logarithmic per
  query over the CTRuns sorted by logical start.
* **Guards and visibility.** A nil `Plan`, `Workspace` or commands pointer is
  `Invalid_Data` (`build`, `build_commands`, `workspace_init`) or a no-op
  (`plan_destroy`, `workspace_destroy`, `view`, `content`). Helpers and the
  native adapter are package private; the exported surface is this document's
  API plus the owner releases `expanded_destroy`, `row_map_destroy`,
  `row_geometry_destroy`, `visual_rows_destroy` and `free_slice`.

## Complexity and proof gates

Index anchors once by position and original ordinal. Sweep sorted boundary
events with ordered active sets for first token and last field writers.
Compose mark color resets and alpha factors in order (check rounding against
Rust). Enumerate backgrounds proportional to emitted intersections. Merge
logical stops, fragments, rows and gap prefixes with advancing cursors.
Use contiguous slabs and offsets, finalize slices after growth. No per-glyph
heap allocation, prefix reshaping, full span scan per row or suffix scan per
stop. Target O(n log n + output) preprocessing and linear storage plus
native shaping and ../justify solver cost. Index y and visual x for logarithmic
hits and byte intervals for IME plus matching output. Measure native and
solver work separately.

In proofs/Layout.lean through Raven, prove over Nat lists and ordered
intervals, without sorry, admits or new axioms, the following obligations.

1. Checked marker containment and stable dedup imply disjoint complete
   segmentation. At every marker edge exactly one owner supplies a stop.
2. Positive scalar increments imply strict prefix growth, exact round trip,
   floor bounds and idempotence for tab and UTF-16 projections.
3. Ordered cuts partition the covered interval, clipping conserves covered
   length, last present override wins and absent fields preserve prior values.
4. Greedy choice progresses within the remaining stops and terminates.
   Increasing word cuts yield contiguous total-fit coverage. Interior wrap
   boundaries and final endpoint have unique owners.
5. Quotient/remainder prefix shifts are monotone, sum to S and differ by
   at most one per gap. Positive row heights preserve stack order. Rectangle
   clipping is contained and idempotent for valid boxes. First visible
   match has no earlier eligible row.

Round 2 adds to Layout.lean: stable first-wins deduplication (`dd_strict`,
`dd_mem`), marker-edge stop supply (`edge_owner_unique`,
`non_edge_no_marker_stop`), unique row ownership of every caret point including
the final endpoint (`half_chain`, `caret_unique_owner`, `caret_no_owner_outside`)
and 2D rectangle intersection (`isect_contained`, `isect_idem_x`,
`isect_idem_w`).

These are discrete model obligations. Review Odin correspondence separately.
They do not establish native shaping, allocator behavior, font availability,
floating-point equivalence or solver optimality.

## Acceptance matrix

| Gate | Required cases and observations |
|---|---|
| layout_rules and stack_rules | Out-of-order A/object/B/object/C, adjacent duplicates first wins, invalid emoji interior and max uint remain text. At y=5 text 12, block 19, text 12 give block y=17, next y=36 and height 43. |
| caret_rules and layout | Isolated 300-wide block stops 0 and 298, adjacent first omits end. Two emoji then marker maps units 4..5 to bytes 8..11 and clipped (0,20,250,60). |
| font_rules and sized_shape | Real command save/load preserves 0, 800, 14.5 while resolving 1, 400, 14.5. A猫B interior size skipped, invalid direct fragment rejected. Tab then X maps X to 4..5. Overlap store order, clipped lengths 2,2 and short coverage error. |
| rich_text_tests and text_rows | 猫 + tab + X gives lengths 3,3,1 with explicit bold and underline off on tab. Line/token/mark/span precedence and opacity, highlights, alignment 30/60/0, media height clipped to 10 or absent. |
| Wrapping | Ten-point stops through 8, spaces 2,5 at widths 35/55 give [0,3,6,8] and [0,6,8]. Long word through 10 gives [0,3,6,9,10]. Heights 20+40=60. Empty, LF, CRLF, trailing LF, narrow and zero viewport. |
| row_map | One gap 50→70 moves byte 2 to 40, inverse nearest. Final/gapless/overflow identity. Seven over three gives 13,25,37. Alpha through zeta at 140 contiguous, last zero. Spacing −2 gives 50,58. RTL, single word, invalid width, zero gap, hanging punctuation. |
| row_geometry and layout | In ab cd byte 3 gives 50 justified or 30 natural for piece, run, glyph, selection and caret. Suppress both marker endpoints. 猫😀 tab 。犬。 cuts 3,11. Clip partial rows, skip offscreen and composing targets, block-relative offsets, repeated tab glyph first visible, zero-width stop, stale scroll/version/mark and discarded plan. |
| Headless native | Compare uniform Gekko advances and stops and attributed CoreText runs with actual system, Japanese 日本語, emoji 😀 and family ZWJ, combining accents, ligatures, mixed Hebrew/Arabic and Latin. Assert real fallback faces, positive measured advances, changed wraps with size, secondary affinity, disjoint selection, marked ranges, nonzero fractional window origin and inverse hits. Record OS and resolved fonts. No GUI or GPU. |
| Lifetime and cost | Mutate and free original buffers, edit/undo/destroy commands, reuse/destroy workspace, query old plan. Fail each allocation and inject native failures during replacement. Assert prior pointers and results intact, no leaks or double frees. Double long tabbed, dense span, many block and narrow wrap fixtures, count allocations, scans and native calls. |

Compare all Rust discrete fields exactly, finite pure f32 within 1e-4 points
and native metrics against the same resolved face within 1/64 point.
Run from repository root after implementation with the existing toolchain.

```sh
.raven/raven lean prove odin/rich_layout/proofs/Layout.lean
mise exec -- odin test odin/rich_layout -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-layout-default
mise exec -- odin test odin/rich_layout -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-layout-speed
```

Capture complete foreground logs and final exit statuses under .raven for
each gate. The coordinator runs the differential and `mise run test` after
integration. This design makes no implementation, proof or passing-test claim.


## Pipe tables and editor geometry

`Column_Box` partitions one logical line into byte segments with separate x origins, widths, alignment and wrap settings. All cells start at a shared top. The tallest cell determines the logical line height.
