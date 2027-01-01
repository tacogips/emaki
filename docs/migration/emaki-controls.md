# Controls: one geometry for labels, buttons and bars (`emaki-controls`)

Base: `f8a9924a`. Evidence: the notes folder of this slice (`evidence.md`, `shots/`). The second slice,
`bukko-controls`, moves Bukko to the same package; its calls are listed in "Bukko" below.

Done for this design: source read at the base commit, a font measurement, a trial of the `place`
code below, and a trial proof of the Lean file below. Not done: any project test, type check or build.
No production code or test was changed.

## 1. Verified gap

There is no shared way to place a label. Each place computes its own pen, and the results disagree.

| Fault | Where |
|---|---|
| Three left edges in one pane: header title 8, pane title 6, tools 4 points | `strip_window/compose.odin:474`, `workspace_host/pane.odin:39,730`, `workspace_host/tool_band/band.odin` (`GAP` inset) and `rich_tools/tools.odin` (`PADDING`) |
| Labels drawn from a fixed left offset in a wider, fixed box | `workspace_host/book_tools.odin:12-36` (60 wide, steps of 64 from x+78), `workspace_host/range.odin:69` (x+38), `range.odin:80` (x+12), `rich_editor/canvas.odin:461` (x+3) |
| Width is a constant | `drawing_tools/tools.odin:69` (56/74/68/54), `terminal/view/view.odin:496` (104), `book_tools.odin:14` |
| A label that is too long is cut at the edge without an ellipsis | header title, pane title, hint, `paint_vim_status` (`code.odin:475`), drawing status line, terminal header |
| Baseline is a constant | `document_host/native/viewer_action.odin` (`r.y + 17` in a 24 point box) |
| Line numbers start at 8 in a 34 point gutter, so four digits nearly touch the text | `workspace_host/code.odin:27,366` |
| Centred on the advance, not on the ink | `bento_view/build.odin:355`, `chart_view/build.odin:376`, `drawing_window/toolbar.odin:65` |

Two parts of the audit are outdated. `widgets` is used: `rich_tools` and `workspace_host/rich_tools.odin`
use its state (only `widgets/paint` has no window). Bento and chart already measure their slots and share
them with the hit test; only their last step, pen and baseline, needs changing.

**Measured on this Mac** (pixels with at least 1/4 coverage, scale 2):

| Font, size | rows of "H" | ascent - descent | "1": left rest - right rest when centred on the advance | "日本語" |
|---|---|---|---|---|
| system 11 | 16 | 16.6 | -1.3 | 2.1 |
| system 13 | 19 | 19.7 | -1.9 | 3.0 |
| Menlo 12 | 18 | 16.6 | 0.6 | 3.0 |
| Helvetica 13 | 19 | 14.0 | -3.5 | 3.0 |
| Hiragino Sans 13 | 20 | 19.8 | -3.1 | 3.0 |

So the rule in use (ascent and descent, advance) is nearly right for the system font, 2.5 pixels off
vertically for Helvetica, and breaks the one pixel limit horizontally for digits and Japanese. Japanese
text also changes the ascent and descent of a line, which moves its baseline against a Latin neighbour.
Centring must use the capital height of the **font** and the ink of the **label**.

The trial of `place` covered 4 fonts, 4 sizes, 2 scales, 9 labels, 3 origins, 5 heights and 3 icons:
12 960 cases, edges taken from `gpu.edge_to_pixel`. 12 870 met every limit. The other 90 are labels whose
ink is wider than their advance, such as a lone "j" in Hiragino Sans: one pixel of ink enters the padding.

## 2. User journey

1. The user opens a workspace. Column title, pane title, tools, line numbers and document text start
   at the same distance from the pane edge.
2. Each button is as wide as its text needs; its text and icon stand in the middle.
3. The user narrows the window. Hints shorten first, then titles; each ends with "…" before the padding.
4. The user clicks anywhere on a painted button, including its edge pixels. The button reacts. A click
   outside does not.
5. On a 1x and a 2x display, and with a Japanese title, the same is true.

Colours, font sizes, order of controls, heights and key handling stay as they are.

## 3. Invariants

- **C1** For a centred control that fits, left and right rest differ by at most 1 device pixel.
- **C2** The rows above and below the capitals of its label differ by at most 1 device pixel. The
  rule depends on font, size, box and scale only, never on the characters, so neighbours share a baseline.
- **C3** Icon, gap and label are centred as one group.
- **C4** No ink in the padding. Exception: ink that is wider than its own advance, by that difference.
- **C5** A label wider than its room ends with "…", and the cut is at a grapheme boundary.
- **C6** A control is at least as wide as `natural_width` of its text. A constant may only be a minimum.
  Where the place itself is limited (equal columns, a narrow window) C5 applies.
- **C7** Hit area = painted box, intersected with the clip. Both come from the same procedure.
- **C8** One left edge (`EDGE` = 8) for title, labels and content of a pane; rows of a panel end at one right edge.
- **C9** Distances, paddings and heights come from `controls`, not from a window.
- **C10** Running text (code rows, rich text, terminal rows, stream) keeps its present baseline rule.

## 4. Packages

### Why a new package

`odin/controls` is new. `widgets` does not fit: it is an interactive state machine with IDs, actions and
captures, imports `gekko/ui`, lays out in 1/64 point ticks and has proofs tied to them. Bukko and most
Emaki windows need the geometry alone. `controls` is the lower layer and `widgets` uses it:

- `row_envelope` and `build_boxes` take 8/4/4 points from `controls.WIDGET_PAD`, `WIDGET_PAD_Y`, `WIDGET_GAP`
  (same values, so the Lean constants 1024/512/256 and all vectors stay true);
- `widgets/paint/frame.odin:75` takes pen and baseline from `controls.place` and drops its own formula;
- `widgets/pixel_geometry.odin` stays. It is the integer form of the edge rule, bound to Lean vectors and a
  replay. A test compares it with `controls.edge`.

```
odin/controls           pure; imports core:math only
odin/controls/measure   darwin; imports controls and vendor/gekko/text
odin/controls/inkcheck  test support; pure pixel measurement and picture files
```

`controls` must not import Gekko or any Emaki package. `measure` must not itself import gpu, window or `sprite_cache` (Gekko's text package brings `gekko/metal` with it).
No production file may import `inkcheck`.

### `odin/controls/place.odin`

Use this code. It is the version that was tried out. Names and the marked lines are anchors of the fault controls.

```odin
// The geometry of controls: where a label and its icon stand in a box, and how wide a box
// must be for its text. Pure, no window, no font, no allocation.
package emaki_controls

import "core:math"

Rect :: struct {x, y, w, h: f64} // points

// One measured line. cap and ink are device pixels of the scale that `place` gets.
Text :: struct {
	advance, ascent, descent: f64, // points
	cap: int,    // rows of a capital H above the baseline; 0: unknown
	ink: [2]int, // first ink column and the column after the last, from the pen; equal: unknown
}

Align :: enum u8 {Center, Start, End}

Spec :: struct {
	align: Align,
	pad:   f64,    // kept free of ink at the left and at the right
	icon:  [2]f64, // zero: no icon
	gap:   f64,    // between icon and label; unused when one of them is missing
}

Placed :: struct {
	pen:  [2]f64, // x of the pen and y of the baseline, both on whole device pixels
	icon: Rect,   // on whole device pixels; zero without an icon
	clip: Rect,   // the box without its horizontal padding
	fits: bool,   // icon, gap and ink fit between the paddings
}

// The pixel an edge is painted on: a pixel is covered when its centre is inside.
// The same rule as gpu.edge_to_pixel.
edge :: proc "contextless" (points, scale: f64) -> int {
	return int(math.ceil(points*scale - 0.5))
}

@(private)
length :: proc "contextless" (points, scale: f64) -> int {
	return max(int(math.floor(points*scale + 0.5)), 0)
}

// The free pixels before a run of `k` in `n`: both rests differ by at most one.
@(private)
lead :: proc "contextless" (n, k: int) -> int {
	return (n - k) >> 1 // rounds down, also below zero                          <- control shifted-label
}

// The baseline row of a line whose capitals stand in the middle of the rows [top, bottom).
@(private)
baseline_row :: proc "contextless" (top, bottom: int, t: Text, scale: f64) -> int {
	cap := t.cap if t.cap > 0 else length(t.ascent - t.descent, scale) //         <- control no-cap-height
	return top + lead(bottom - top, cap) + cap
}

baseline :: proc "contextless" (top, height: f64, t: Text, scale: f64) -> f64 {
	return f64(baseline_row(edge(top, scale), edge(top + height, scale), t, scale)) / scale
}

place :: proc "contextless" (box: Rect, t: Text, s: Spec, scale: [2]f64) -> (p: Placed) {
	pad := length(s.pad, scale.x)
	x0, x1 := edge(box.x, scale.x) + pad, edge(box.x + box.w, scale.x) - pad
	y0, y1 := edge(box.y, scale.y), edge(box.y + box.h, scale.y)
	x1 = max(x1, x0)
	advance := int(math.ceil(t.advance * scale.x))
	ink := t.ink
	if ink[1] <= ink[0] {ink = {0, advance}}
	icon := [2]int{length(s.icon.x, scale.x), length(s.icon.y, scale.y)}
	before := 0 // pixels of the group before the ink of the label
	if icon.x > 0 {before = icon.x + (length(s.gap, scale.x) if advance > 0 else 0)}
	group := before + ink[1] - ink[0]
	p.fits = group <= x1 - x0
	at := x0 // left end of the group
	pen: int
	switch {
	case s.align == .Center && p.fits:
		at = x0 + lead(x1 - x0, group)
		pen = at + before - ink[0]
	case s.align == .End && p.fits:
		pen = x1 - max(advance, ink[1])
		at = pen + min(ink[0], 0) - before
		if at < x0 {at = x0; pen = at + before - min(ink[0], 0)}
	case: // a group that is too wide shows its beginning
		pen = at + before - min(ink[0], 0)
	}
	p.pen = {f64(pen) / scale.x, f64(baseline_row(y0, y1, t, scale.y)) / scale.y}
	if icon.x > 0 {
		p.icon = {f64(at) / scale.x, f64(y0 + lead(y1 - y0, icon.y)) / scale.y, f64(icon.x) / scale.x, f64(icon.y) / scale.y}
	}
	p.clip = {f64(x0) / scale.x, f64(y0) / scale.y, f64(x1 - x0) / scale.x, f64(max(y1 - y0, 0)) / scale.y}
	return
}

// The width a control needs, in whole points and at least `minimum`.
natural_width :: proc "contextless" (advance: f64, s: Spec, minimum: f64 = 0) -> f64 {
	icon := s.icon.x + (s.gap if advance > 0 else 0) if s.icon.x > 0 else 0
	return max(math.ceil(2*s.pad + icon + advance - 1e-6), minimum)
}

// The points a label may take in `box`; a wider one has to be shortened.
label_room :: proc "contextless" (box: Rect, s: Spec) -> f64 {
	icon := s.icon.x + s.gap if s.icon.x > 0 else 0
	return max(box.w - 2*s.pad - icon, 0)
}
```

Remove the `<- control` remarks when copying. Input contract: finite numbers, `scale > 0`, magnitudes below
2^31 pixels; callers already validate their rectangles. `Start` and `End` align the pen and the advance, not
the ink, so that labels stand exactly above running text of the same edge and columns of digits line up. Ink
that starts before the pen is pulled inside. Gekko adds the sprite offset to `floor(pen*scale + 0.5)`
(`vendor/gekko/text/painter.odin:426`), so a pen on a whole pixel is not rounded again.

### `odin/controls/sizes.odin`

```odin
Density :: enum u8 {Compact, Standard, Airy}
Corner  :: enum u8 {Compact, Balanced, Rounded}

Sizes :: struct {
	row_h:       f64, // one row of a list or menu, a chrome or status bar
	row_pad:     f64, // left and right inside a row
	menu_pad:    f64, // around the rows of a menu
	tool_h:      f64, // a button in a tool row
	pad:         f64, // left and right of a label in a button, badge or tab
	gap:         f64, // between two controls of one row
	icon_gap:    f64, // between icon and label
	field_inset: f64, // text from the edge of its field
	card_inset:  f64, // content from the edge of a card or panel
	line_gap:    f64, // extra distance of two lines of one paragraph
	item_gap:    f64, // between two entries
	section_gap: f64, // between two sections
}

@(rodata)
SIZES := [Density]Sizes {
	.Compact  = {24,  8, 4, 20,  8, 4, 4, 8,  8, 0, 4,  6},
	.Standard = {26, 12, 5, 22,  8, 6, 6, 8, 12, 0, 6, 10},
	.Airy     = {28, 16, 6, 26, 10, 8, 6, 8, 16, 0, 8, 14},
}

Radii :: struct {card, pill, control: f64}
@(rodata)
RADII := [Corner]Radii {.Compact = {4, 6, 4}, .Balanced = {10, 10, 8}, .Rounded = {16, 9999, 10}}

EDGE :: 8.0          // left and right edge of everything in an Emaki pane
BADGE_PAD :: 3.0     // Hop badge: it must not hide the characters beside its target
CHROME_BUTTON_INSET :: 2.0
DRAWING_TOOL_H :: 30.0
SWATCH :: 10.0
SWATCH_LARGE :: 14.0
WIDGET_PAD :: 8.0
WIDGET_PAD_Y :: 4.0
WIDGET_GAP :: 4.0
```

`row_*`, `menu_pad` and `gap` of the three rows equal Bukko's `library_app/cmd/theme.odin:65`; `card_inset`,
`section_gap`, `item_gap` and the radii equal Bukko's `appearance/look.odin:205-213`, so Bukko can delete both
copies. Emaki has no density setting and uses `.Compact` in the workspace.

### `odin/controls/measure/measure.odin` (darwin)

```odin
INK_ALPHA :: 64 // a pixel is ink from a quarter of full coverage

// Columns and rows of ink, from the pen and the baseline. Both are {0, 0} without ink.
// `alpha` is the alpha of the text colour, because the bitmap is premultiplied.
scan :: proc "contextless" (bm: ^text.Bitmap, alpha: f32 = 1) -> (columns, rows: [2]int)

// Rows of "H" above the baseline. 0 when the font cannot draw it.
// A refused allocation is returned as .Allocation; every other failure is (0, .None).
cap_rows :: proc(font: ^text.Font, scale: [2]f64, allocator := context.allocator) -> (rows: int, err: text.Error)

// Capital heights of one family, kept by value. Zero value is ready; nothing to destroy.
Caps :: struct {items: [16]Cap_Item, next: int}
Cap_Item :: struct {size: f64, scale: [2]f64, weight: text.Weight, rows: int}
caps_get :: proc(c: ^Caps, family: string, size: f64, scale: [2]f64, weight := text.Weight.Regular,
                 allocator := context.allocator) -> (rows: int, err: text.Error)

of_bitmap :: proc "contextless" (m: text.Metrics, bm: ^text.Bitmap, cap: int, alpha: f32 = 1) -> controls.Text

ELLIPSIS :: "…"
// Writes the longest beginning of `s` that fits `width` together with the ellipsis to dst, or returns
// `s` itself when it fits. Without room for the ellipsis the result is "". ok is false when shaping
// failed or dst is too small. `shown` borrows from s or dst.
shorten :: proc(dst: []u8, font: ^text.Font, s: string, width: f64, allocator := context.allocator) -> (shown: string, cut, ok: bool)
```

`caps_get` overwrites the oldest item when all 16 are in use. One `Caps` serves one family, which the comment
on the type must say. `shorten` measures `s` with `font_measure`, then calls `text.fit` with
`width - advance("…")`, drops white space before the ellipsis, and measures the result once more. `fit`
returns at least one cluster even when it is too wide (`over`); then the result is `"…"`.

### `odin/sprite_cache`

`Made` and `Entry` get `cap: int` and `ink: [2]int`. `Native` gets `caps: measure.Caps`. `native_render` fills them from the
bitmap that it holds anyway; `cache.odin:440` copies them. Backends of tests leave zero, which means
"unknown" and is handled by `place`. Add

```odin
label_text :: proc "contextless" (e: ^Entry) -> controls.Text
```

A font that cannot draw "H" gives `cap = 0` and does not refuse the entry. A refused allocation does refuse it, like
every other allocation of the entry. Otherwise the entry would keep the wrong baseline for its whole life. Measure the
capitals before the sprite is uploaded, so that nothing has to be released on this path.

### `odin/strip_window/label.odin`

```odin
// One label in a box. A label wider than its room ends with an ellipsis. Returns where it stands,
// so that the caller paints the icon. An empty text places the icon alone.
canvas_label :: proc(c: ^Canvas, str: string, box: Rect, spec: controls.Spec, size: f64, rgba: [4]f32,
                     emphasis: gtext.Emphasis_Flags = {}) -> (placed: controls.Placed, ok: bool)
```

Steps: (1) the checks of `canvas_text`; (2) text over 512 bytes is first cut at a rune boundary and counts as
too long; (3) `tc_get` the text; (4) if `entry.advance > label_room + 1/scale.x`, release that pin, `shorten` into a stack
buffer of 528 bytes and `tc_get` the result; (5) `place` with `label_text(entry)`; (6) append pin, draw and item exactly as `canvas_text`
does, with the same rollback. The draw clip is `c.clip` intersected with `box`, or with `placed.clip` when
`!placed.fits`. Move the append part of `canvas_text` to a private procedure used by both. `canvas_text` keeps its
signature and its baseline (C10).

### `odin/controls/inkcheck`

```odin
Image :: struct {pixels: []u8, width, height, stride: int} // BGRA, borrowed
Found :: struct {ink: [4]int, first: [2]int, any: bool}    // left, top, right, bottom; rows of the first glyph
measure :: proc(img: Image, box: [4]int, back, ink: [3]u8) -> Found
Row :: struct {window, control: string, scale: int, box: [4]int, found: Found, align: controls.Align, pad: int, note: string}
verdict :: proc(r: Row) -> (ok: bool, why: string)
report :: proc(dir, name: string, img: Image, rows: []Row) -> bool // <name>.ppm and <name>.tsv
```

`measure` projects each pixel on the line from `back` to `ink` in the channel with the largest difference. 1/4 and more is
ink. A border column or row between 0.15 and 0.35 is doubtful, because blending rounds differently from the
bitmap; the reading that favours the control is taken. `first` is the row range of the columns from the first ink
column to the first empty one. `verdict` applies C1, C4 and, for labels that begin with one of `ABDEFHIKLMNPRTVWXYZ`, C2.
Round letters overshoot and are only listed.

## 5. Ownership and failure

- `controls` owns nothing. All values are copied. `inkcheck` borrows pixels for the call.
- `measure` releases each line and bitmap in the procedure that created it (`defer` directly after success).
  `shown` borrows from `s` or `dst`; the cache copies the text, so a stack buffer is enough.
- The pin of the long text is released before the short one is requested. No path holds two pins for one label.
- Failures: a font without capitals → `ascent - descent`, today's rule. A refused allocation while measuring capitals →
  the allocation error of the caller, never a silent `cap = 0`. Shaping or cache failure → the draw reports it as
  `canvas_text` does (`failed`, `text_status`), so the strip and the Hop rollback work unchanged. `.Busy` is passed on.
  A box without room draws nothing for the label and returns ok.
- No new threads, callbacks or globals.

## 6. Places in Emaki

"label" means `canvas_label` or, in windows with their own sprites, `place`. C = `SIZES[.Compact]`.

| Place | Now | After |
|---|---|---|
| `strip_window/compose.odin:474` column title | x+8, cut | label, Start, pad `EDGE`, "…" |
| `strip_window/refusal.odin:79` | x+8 in the clip | label, Start, pad `EDGE` in the same 24 point row |
| `workspace_host/pane.odin:715` number and title | x+6, two draws | `chrome_boxes`; title box starts at `EDGE`; "…" |
| same, hint, feedback, warnings | cut by the clip | box up to `EDGE` before the right edge, "…" |
| `workspace_host/draw.odin:405` refused Hop note | at `hint_at` | the hint box, "…" |
| `lasso_control.odin:61,209` button | 16 wider than its text, label x+8 | `chrome_boxes().lasso`, Center |
| `book_tools.odin:12-36` Browse, Text, Lasso | 60 wide at 78+64i | `chrome_boxes().tools`, natural width, Center, gap C.gap |
| `canvas.odin:80,305` Draw and Diagram tools | ceil(text)+16, x+8, swatch y+5 | `natural_width`, swatch as icon, Center |
| `tool_band/band.odin` | inset 4, gap 4, cell 20 | left and right inset `EDGE`, top and bottom C.gap, C.tool_h |
| `range.odin:69` "Page n / m" | x+38 | Center between the arrows |
| `range.odin:80` arrows | x+12, size 18 | Center in 32 points, pad 0 |
| `rich_tools.odin:187`, `rich_tools/tools.odin` | inset 4, label x+8 | inset `EDGE`, height C.row_h, Center |
| `workspace_host/rich.odin` Rich content | starts at the focus border | content viewport inset by `EDGE`, with the same body background |
| `code.odin:366` line numbers | x+8, gutter 34 | End in [`EDGE`, gutter - `EDGE`], gutter 42; row baseline unchanged |
| `code.odin:475` Vim line | x+6, gaps 8, cut | Start at `EDGE`; the pending keys get their width first, the message ends with "…" |
| `document.odin:22` `DOC_PAD` | 10 | `EDGE` |
| `composer/native/render.odin:28` `PANE_PAD` | 6 on all sides | left and right `EDGE`; top and bottom stay 6 (`PANE_PAD_Y` = `STANDARD_GAP`), because C8 concerns the left and right edge only |
| Hop badges: `code_editor/hop.odin`, `hop/overlay.odin:271`, `document_hop.odin` | pad 3 or 2, old baseline | `baseline` from `controls`; widths and x stay (section 12) |
| `drawing_tools/tools.odin:69` widths | fixed | minimum of `natural_width` |
| `drawing_window/toolbar.odin:65-208` | centred on the advance, swatch x+6 | `place`; swatch as icon, gap C.icon_gap + 2 |
| same, status line | x+6, cut | Start, pad `EDGE`, "…" |
| `terminal/view/paint.odin:300` button | 104 wide | `natural_width`, minimum 104, Center |
| same, mode badge, process status, hint | `asc/2 - 1`, cut | `baseline`; the hint ends with "…" |
| `rich_editor/canvas.odin:461` canvas tools | x+3, equal columns | Center, pad 2, "…" when the column is too narrow; the painted face (1 point inside the cell) is the hit area |
| `rich_editor/blocks.odin:626`, `media_label/label.odin` | x+4 in an 18 point row | `place`, Start, pad 4, "…" |
| `document_host/native/viewer_action.odin` | bitmap width+16, baseline +17 | `natural_width`, Center |
| `vim_status/presenter.odin:179` | `baseline_y` | `controls.baseline` |
| `bento_view/build.odin:355` `b_text` | advance | `place`, pad 0; for bold add the second pass to `ink[1]` and `advance` |
| `chart_view/build.odin:376` `b_text` | advance | `place`, pad 0 |
| `chart_view/draw_chart.odin:79` y axis ticks | right aligned, a long one lost its beginning | shortened by `b_shown` to the strip less 6 points, End |
| `widgets/paint/frame.odin:75` | own formula | `place` |

Not controls, unchanged: code rows, rich text, terminal rows, stream text, diagram and drawing labels, PDF
page number of an empty page (`pdf_reader/frame.odin:458`), document Hop and stream dots in `overlay.odin`, and page numbers on Catalog thumbnail placeholders.
AppKit draws the file-window labels. Diagram shape labels belong to the diagram content.

### `chrome_boxes`

New file `workspace_host/chrome_layout.odin`:

```odin
Chrome_Boxes :: struct {title, lasso, hint: dec.Rect, tools: [3]dec.Rect, has_tools: bool}
chrome_boxes :: proc(b: ^Pane_Box) -> Chrome_Boxes
```

It works from the unclipped `b.chrome`, so a panned pane only crops its chrome. From left to right: `EDGE`; title
(measured number + title); `CHROME_GAP` 10; the Lasso button if `lasso_offered`; for a reader the three tools with C.gap between them;
`CHROME_GAP`; hint up to `EDGE` before the right edge. If title and buttons do not fit, the title
gets what the buttons leave, at least 40 points. If that is not enough either, the tools of a reader are hidden
(`has_tools = false`), which replaces the limit of 270 points. A Lasso button stays and is clipped, as today.
`lasso_button_frame` and `book_button` return these boxes, so paint and hit test agree (C7).

### Drawing window

`verify:drawing-layout` compares `layout_compute(w, h)` with a frozen fixture and a Lean bound. Keep both true:

```odin
layout_compute        :: proc(w, h: f64) -> Layout // with ctl_min_widths(); unchanged results
layout_compute_widths :: proc(w, h: f64, widths: [CTL_COUNT]f64) -> Layout
```

The host measures the labels once per font in `host_init` and passes `natural_width(advance, spec, ctl_cell_width(c))`. With the system font at 13 points
no label exceeds its minimum (widest: "Width +" 47.5 + 16 = 64 of 68, "Ellipse" 39.2 + 16 = 56 of 56, "Green" 14 + 6 + 36.5 + 16 = 73 of
74), so today's cells stay, and the tests that pin them stay valid. Another font or language makes the cells grow.

## 7. Bukko

Nothing here is changed in this slice. The interface was checked against each place. Bukko imports Gekko through
`vendor/emaki/odin/gekko`, so `measure` and its own sprites share the same types.

| Place | Call in `bukko-controls` |
|---|---|
| `preferences_panel/view.odin:85,220` `button`, `control_button` | `natural_width` for the row item, `place` Center when painted |
| `appearance/view.odin:111` `pill`, `:95` `label_leaf`, theme cards | `natural_width(advance, {pad = 10})`; measured advance instead of `text_width`; cards: `SIZES.card_inset`, one height for all |
| Settings paragraphs | `SIZES.line_gap` inside a paragraph, `item_gap` between entries; same `EDGE` for title, navigation and content |
| `library_window/controller/plan.odin:79,284` `plan_text`, `mode_button` | the plan keeps the box; the painter (`host.odin:513`) calls `place` |
| `library_window/controller/{menus,tags,zoom_pill}.odin`, `empty.odin:14` | `natural_width`; `place` Center; rows from `SIZES` |
| `library_window/render.odin:203,584` `cache_fit`, `label_fit` | `measure.shorten` |
| `canvas_view/paint.odin:348` `pill_badge`, `scaled.odin:91` `pill_screen` | `place` with the **screen** box after the camera, pad 0, Center |
| `canvas_view/paint.odin:354,778,875,920,969` (5.6 points per letter) | `natural_width(advance, {pad = 6}, minimum)` with minimum 28, 24, 44, 34, 18 |
| `canvas_view/panel.odin:116` `panel_text` | `place`, Start or Center |
| `canvas_window/cards.odin:212,674` `card_button_width`, `card_button` | `natural_width` without a minimum; the old widths go; Center |
| `canvas_window/pane_layout.odin:121`, `canvas_menu_layout.odin:146` | tabs, buttons, class buttons: `natural_width`, Center; rows: Start, `SIZES.row_pad` |
| `canvas_window/{popup_tags,link_mode,bar}.odin` | `natural_width`, Center; `bar` has icons only: `place` with empty text |
| `doc_pane/buttons.odin:33,85` | `natural_width` instead of 90 and 104; icon through `Spec.icon` |
| `reader_window/toolbar.odin:13,204` `bar_widths` | `natural_width`, minimum for icon buttons; "Vertical": icon + gap + label as one group |
| `reader_window/popover_view.odin:241`, `connections.odin:387`, `strip_labels.odin` | `place` Center for buttons, Start with `field_inset` for the note; swatches as icons in the same rows |
| `find_bar/strip.odin:95-129` | `baseline`; `field_inset` |
| `text_vim/strip.odin:138-159` | `baseline`; `place` for the badge |
| `split_window/toolbar.odin:47-118` | `place`; one `pad` for "Saved", "Text" and icon buttons |
| `typeset_view/pane.odin:194,276` | `place`, Start, `card_inset` |

Zoomed canvas text: `text_pick` may draw a sprite of another size scaled by `k`. Then `advance`, `ascent` and `descent` are multiplied by
`k`, `cap` and `ink` rounded after multiplication. At rest `k` is 1 and the limits hold exactly.
Bukko must not copy `controls`; it takes it from the Emaki submodule.

## 8. Gekko gaps

None blocks this slice. They are also in `gekko-gaps.md` of the notes folder.

| Gap | API | Done without it |
|---|---|---|
| G1 capital height | `cap_height: f64` in `text.Metrics` or `font_cap_height(font)` | scan of an "H" bitmap, kept per size and scale |
| G2 ink of a line | `line_ink(line, scale) -> [2]int`, or fields on `Bitmap` | scan of the bitmap |
| G3 shortened line | `fit_ellipsis(dst, text, font, width)` | `measure.shorten`. Duplicates today: bento, chart, Bukko `cache_fit`, `label_fit`, `panel_fit` |
| G4 draw one line | shape, rasterise, upload, draw in one call | `media_label`, `rich_editor/canvas`, `pdf_reader`, `drawing_window` and Bukko `strip_labels`, `doc_pane/strip` each repeat it |
| G5 edge rule without a target size | `edge_to_pixel(points, scale)` | `controls.edge`; also in `widgets/pixel_geometry.odin`, `bento_view/interaction/geom.odin` |

## 9. Proof

Only rounding needs one. No Quint: there is no state. `odin/controls/proofs/Verified.lean` is exactly this text, which
`bin/raven lean prove` accepted as a scratch file (axiom audit ok):

```lean
/- Centring on whole device pixels. `n` is the free length inside the padding, `k` the length
   of the ink group; the group starts at `start n k`. -/
namespace Controls

def start (n k : Int) : Int := (n - k) / 2

def trail (n k : Int) : Int := n - k - start n k

theorem centre_rests (n k : Int) (h : k ≤ n) :
    0 ≤ start n k ∧ start n k ≤ trail n k ∧ trail n k ≤ start n k + 1 := by
  unfold trail start
  omega

theorem centre_sum (n k : Int) : start n k + k + trail n k = n := by
  unfold trail
  omega

/- Icon, gap and label are one group: the rest after the label has the same bound. -/
theorem group_rests (n icon gap label : Int) (h : icon + gap + label ≤ n) :
    let s := start n (icon + gap + label)
    let after := n - (s + icon + gap + label)
    0 ≤ s ∧ s ≤ after ∧ after ≤ s + 1 := by
  simp only [start]
  omega

/- Padding on both sides adds the same length to both rests. -/
theorem padded_rests (n pad k : Int) (h : k + 2 * pad ≤ n) :
    let before := pad + start (n - 2 * pad) k
    let after := n - (before + k)
    pad ≤ before ∧ before ≤ after ∧ after ≤ before + 1 := by
  simp only [start]
  omega

end Controls
```

The proof covers the integers. That the Odin code computes them is shown by the tests, and that the painter
shows them by the pixels.

## 10. Acceptance tests

**T1 `odin/controls/place_test.odin`** (no font). Values by hand, scale 2, box {10, 4, 60, 20}, `Text{advance = 30, cap = 16, ink = {2, 59}}`, pad 8:
inside [36, 124) = 88 pixels, ink 57, left rest 15, so ink starts at 51 and the pen is pixel 49 → 24.5 points;
rows 8..48, 40 - 16 = 24, baseline row 8 + 12 + 16 = 36 → 18 points. With a 10 point icon and gap 4: group 20 + 8 + 57 = 85, left rest 1, icon at 37 → 18.5,
pen 37 + 28 - 2 = 63 → 31.5; icon top 8 + 10 = 18 → 9. `End`: pen 124 - 60 = 64 → 32. `Start`: pen 36 → 18. Property test, 20 000
cases from a fixed seed: box origins in 1/8 points, scales 1 and 2, all three alignments; the test computes the rests with its own integer code and checks
C1 to C4, and `natural_width` always fits when `ink ≤ advance`. Also: empty text, icon alone, zero and negative room, `cap = 0`, cap larger than the box.

**T2 `odin/controls/measure/measure_test.odin`** (fonts, no GPU). Fonts system, Menlo, Helvetica, Hiragino Sans; sizes 11, 12, 13, 18; scales 1 and 2; labels
"Lasso", "Width +", "1", "‹", "日本語", "j", "W", "Jump to source". The expected ink is found by a separate scan in the test over the placed bitmap. Limits C1, C2, C4. Latin and Japanese in
one font get the same baseline. Edges equal `gpu.edge_to_pixel` and the `widgets` rule. `shorten`: result ends with "…", fits by a new measurement, one
more cluster would not fit, does not split "e\u0301" or a family emoji; width 0 gives ""; refused allocations leak nothing.

**T3 windows**, offscreen, scales 1 and 2. Each test calls `inkcheck.report` and then requires every `verdict`.

| Test | Package | Content |
|---|---|---|
| `control_pixels_at_1x`, `_at_2x` | `workspace_host/consumer` | every pane kind: header, chrome, Lasso, reader tools, Draw and Diagram tools, rich tools, page bar, line numbers, Vim line |
| `chrome_shortens` | `workspace_host/consumer` | a 200 point pane, Latin and Japanese titles of 80 characters: ink ends before the padding and "…" is there |
| `control_edges` | `workspace_host/consumer` | C8: first ink of header title, pane title and the left edge of the first tool box, number column and text, each against its own formula |
| `control_hits` | `workspace_host/consumer` | C7: first and last pixel of each painted button hit, one pixel outside does not |
| `control_pixels` | `drawing_window` | all 16 controls and the status line; a window 360 wide |
| `control_widths` | `drawing_window` | widths of 90 for each label move the neighbours and the canvas; the default equals `layout_compute` |
| `control_pixels` | `terminal/view` | button, mode badge, hint at 300 and 900 points |
| `canvas_tool_pixels` | `rich_editor` | 192 and 480 points wide |
| `action_pixels` | `document_host/native` | the action button, Latin and Japanese |
| `control_pixels` | `bento_view/tests/render_consumer`, `chart_view/tests/render_consumer` | pills, badges, chips, tooltip, legend |
| `label_cases` | `strip_window` | fake backend: shortened text, pins after success, `.Busy` and a refused append |

The box of a control comes from the production layout, its ink from the pixels. Neither side calls `place` to form an expectation.

**Fault controls** (run with `ODIN_CHECK_CONTROLS=1`). Each must be refused:

| Name | File | Change | Refused by |
|---|---|---|---|
| `shifted-label` | `controls/place.odin` | `return (n - k) >> 1` → `return (n - k) >> 1 + 2` | `workspace_host/consumer` `control_pixels_at_2x` |
| `fixed-width` | `controls/place.odin` | `return max(math.ceil(2*s.pad + icon + advance - 1e-6), minimum)` → `return max(60, minimum)` | `controls` `natural_width_fits` |
| `no-ellipsis` | `strip_window/label.odin` | the condition that calls `shorten` → `false && …` | `workspace_host/consumer` `chrome_shortens` |
| `no-cap-height` | `controls/place.odin` | `t.cap if t.cap > 0 else length(…)` → `length(…)` | `controls/measure` `label_rests` (Helvetica) |
| `old-hit-area` | `workspace_host/book_tools.odin` | in `book_tool_at` only, `book_button(b,i)` → `dec.Rect{b.chrome.x+78+f64(i)*64,b.chrome.y+2,60,max(b.chrome.h-4,0)}` | `workspace_host/consumer` `control_hits` |

In Odin `>>` binds tighter than `+`, so the first control adds 2 pixels. Write each anchor as one line that occurs once in its file.

## 11. Task

Add to `mise.toml` after `verify:hand6`, and append `"verify:control-layout"` to `[tasks.test] depends`:

```toml
[tasks."verify:control-layout"]
description = "Verify that labels, icons and hit areas of every window follow the shared control geometry"
depends = ["builds:prepare", "build:port-raven"]
env = { RAVEN_KEEP_TEST_SCRATCH = "1", MTL_DEBUG_LAYER = "1" }
shell = "bin/raven builds run -- sh -e -c"
run = '''
set -eu
deps=.agents/skills/odin-package-design/scripts/deps.py
mise exec -- python -B "$deps" odin/controls --forbid vendor/gekko --forbid-tests-under odin
mise exec -- python -B "$deps" odin/controls/measure --require odin/controls --require vendor/gekko/text --forbid vendor/gekko/gputest --forbid vendor/gekko/window --forbid odin/sprite_cache --forbid-tests-under odin
mise exec -- python -B "$deps" odin/workspace_host --require odin/controls --forbid odin/controls/inkcheck --forbid vendor/gekko/gputest
mise exec -- python -B scripts/formal_part.py odin/controls/proofs/Verified.lean
mise exec -- python -B tests/control_layout/check.py "$RAVEN_RUN_DIR/control-layout"
'''
```

`tests/control_layout/check.py` follows `tests/hand6/check.py`: it loads the runner of `tests/hand4/check.py`, sets `SUITES` and `CONTROLS` from section 10,
takes the controls from `fault_controls.wanted("verify:control-layout", table)` and calls `run_all`. Tests write to `$RAVEN_RUN_DIR/pictures`, which the
runner already sets for each suite. Afterwards, also after a failure, the script converts each `.ppm` to PNG with `zlib` from the standard library, and
writes `pictures/` and `table.md` (window, control, scale, box, ink, four rests, verdict) to its output directory and prints their path. It fails when a suite that
should write pictures wrote none. No other task needs a new name.

The `workspace_host` line has no `--forbid-tests-under`: at the base commit that flag already refuses
`odin/lasso/layout/adapter_test.odin`, which is not part of this slice.

## 12. Implementation steps

Before writing Odin read `odin-safety/SKILL.md` and `GUIDE.md`. After each step run the type check of the brief; run only the tests named here.

1. Create `odin/controls/{place.odin, sizes.odin, place_test.odin}` and `proofs/Verified.lean`. Run T1 and the proof.
2. Create `odin/controls/measure` with T2, and `odin/controls/inkcheck` with a small test on a painted array: a centred bar passes, a bar 2 pixels off fails.
3. `sprite_cache`: new fields, `label_text`, `caps`. Extend `native_test.odin`: `cap` and `ink` of "H" and "日本語" against a scan in the test. Run `test:sprite-cache`.
4. `strip_window/label.odin` with `label_cases`; move `compose.odin:474` and `refusal.odin:79`. Keep the order and number of cache requests for a text that fits, because the rollback tests count them.
5. `workspace_host`: `chrome_layout.odin`, then `pane.odin`, `lasso_control.odin`, `book_tools.odin`, `draw.odin`. Delete `CHROME_INSET`, `TOOL_INSET`, `TOOL_PAD` and the limit 270.
6. `canvas.odin`, `tool_band`, `range.odin`, `rich_tools.odin` and `rich_tools/tools.odin`. In the band only the left and right insets change, so heights stay and wrapping widths shrink by 8.
7. `code.odin`: gutter 42, numbers with `End` and the row's own baseline, Vim line. `DOC_PAD` and the horizontal `PANE_PAD` become `controls.EDGE`.
8. `drawing_tools`, `drawing_window`: `layout_compute_widths`, `place`, status line. `host.odin` already has 1163 lines; put new code in `toolbar.odin` or a new file, and add only the call there.
9. `terminal/view`: `Label` gets `text: controls.Text`, filled from the uncomposed ink bitmap. `button_rect(width, button := BUTTON_W)`; the view keeps the measured button width and both paint and the press at `view.odin:517` pass it.
10. `rich_editor/canvas.odin`, `blocks.odin`, `media_label`, `document_host/native/viewer_action.odin` (the overlay sprite keeps its `controls.Text`), `vim_status/presenter.odin`.
11. `bento_view` and `chart_view`: port `b_text`. Shorten Chart y-axis ticks before drawing. `hop/overlay.odin`, `code_editor/hop.odin`: only the baseline. `widgets`: constants and `paint`.
    The Widgets compiler closures, privacy fixtures and reference painter tests also change when Widgets starts importing Controls.
12. Window tests T3, `tests/control_layout/check.py`, the task and the entry in `[tasks.test] depends`. `tests/suite_tasks` must accept it.
13. Changed expectations. Likely: `tool_band/band_test.odin` (inset 8: three cells of 50 need 174, not 166), `rich_tools` height and hit tests, Lasso chrome tests, tests that read `CODE_GUTTER`, `DOC_PAD` or `PANE_PAD` as numbers,
    exact baselines in strip, bento and chart (at most 1 pixel). Give the reason in one line at each. An expectation that moves for another reason is a bug. Do not regenerate answers recorded from the original: if one
    changes, undo that place and list it in `implementation.md`.
    Packages copied by a script into a private tree need `odin/controls` in that copy: `workspace_host/decision_controls.py`,
    `vim_status/mutation_check.py` (`COPY_DIRS`) and `tests/scan_reader/check.py` (`COPY_TREES`).
14. Run the task with `ODIN_CHECK_CONTROLS=1` once. Run the tests of each changed package, `verify:widgets`, `verify:drawing-layout`, `verify:safety` and `verify:packages`. The complete `mise run test` is left for the merge.
15. Open every picture at full size. Describe in `implementation.md` what is still wrong, with the picture's name.

Search at the end: `grep -rnE "baseline_y|centered_pen_x" odin` may list running text only.

## 13. Scope and open points

One pass covers all rows of section 6. If time runs out, finish steps 1 to 8 and 12 to 15 completely, and list the windows of steps 9 to 11 that did not move as open.

Left open on purpose:

- Hop badges keep their narrow padding and their x. A wider badge would hide the characters beside its target. Their vertical position is corrected.
- Line numbers from 100 000 on do not fit the gutter of 42 points. A gutter that follows the number of lines changes the wrapping width and belongs to the code editor.
- The tools of a canvas inside a rich document stay in eight equal columns. Below about 290 points "Undo" and "Redo" are shortened.
- Heights of bento and chart controls and their own paddings stay; their layouts are compared with recorded answers.
- At scales that are not whole numbers a box may lose one pixel against its natural width. Macs paint at 1 and 2.
- No density setting in Emaki. The table is ready for one.
- Gekko gaps G1 to G5.
- Everything in Bukko.
