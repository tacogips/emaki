#+build darwin
package rich_layout

import "core:math"

import r "../rich"

// baseline_at adds the center and ascent in the same order as the cold build.
baseline_at :: proc(top: f32, offset: [2]f32) -> f32 {
	return top + offset[0] + offset[1]
}

// pen_y converts an upward native pen ordinate and the piece rise to view y.
pen_y :: proc(baseline, y, rise: f32) -> f32 {
	return baseline - y - rise
}

// frame_scroll returns the scroll this View was published for.
frame_scroll :: proc(view: View) -> f32 {
	if view.inputs.pixel_scale == 0 {return view.inputs.scroll_y}
	return f32(f64(view.inputs.viewport.y) - view.translation)
}

// row_top returns the top in view coordinates of the frame this View was published for.
row_top :: proc(view: View, row: int) -> f32 {
	if row < 0 || row >= len(view.rows) {return 0}
	return project_top(view.rows[row].content_top, view.translation)
}

// row_baseline returns the baseline in view coordinates of the frame this View was published for.
row_baseline :: proc(view: View, row: int) -> f32 {
	if row < 0 || row >= len(view.rows) {return 0}
	r := &view.rows[row]
	return baseline_at(row_top(view, row), r.baseline_offset)
}

// row_rect returns the integer row rectangle in view coordinates of the frame this View was published for.
row_rect :: proc(view: View, row: int) -> IRect {
	if row < 0 || row >= len(view.rows) {return {}}
	return place_box(view.rows[row].visual.box, sat_i32(floor32(row_top(view, row))))
}

// row_ime_rect returns the IME rectangle in view coordinates of the frame this View was published for.
row_ime_rect :: proc(view: View, row: int) -> IRect {
	return row_rect(view, row)
}

// row_caret returns the caret rectangle and its presence in view coordinates of the frame this View was published for.
row_caret :: proc(view: View, row: int) -> r.Opt(Rect) {
	caret, ok := view.caret.?
	if !ok || row < 0 || row >= len(view.rows) || caret.row != selection_row_base(view) + row {return {}}
	return {!view.caret_hidden, place_caret(view.rows[row].block.present, caret.rect, row_top(view, row))}
}

// caret_row returns the row of the currently shown caret.
caret_row :: proc(view: View) -> (row: int, ok: bool) {
	caret, present := view.caret.?
	if !present || view.caret_hidden {return 0, false}
	index := caret.row - selection_row_base(view)
	if index < 0 || index >= len(view.rows) {return 0, false}
	return index, true
}

// caret_hide suppresses the published caret for an encode. Any publication,
// including a frame-only commit, shows the caret again.
// lifetime: p owns the current view.
caret_hide :: proc(p: ^Plan) -> (was_shown: bool) {
	if p == nil {return false}
	_, shown := caret_row(p.data.view)
	if shown {p.data.view.caret_hidden = true}
	return shown
}

// caret_restore restores the caret suppressed by caret_hide.
// lifetime: p owns the current view.
caret_restore :: proc(p: ^Plan, was_shown: bool) {
	if p != nil && was_shown {p.data.view.caret_hidden = false}
}

@(private)
place_caret :: proc(block: bool, local: Rect, top: f32) -> Rect {
	rect := local
	rect.y = f32(sat_i32(floor32(top))) if block else top + local.y
	return rect
}

// row_local_rect_at places a selection or marked rectangle at an already
// projected top. A block uses its placed integer top instead.
// lifetime: the caller owns row for this call.
row_local_rect_at :: proc(row: ^Row, local: Rect, top: f32) -> Rect {
	rect := local
	rect.y = f32(sat_i32(floor32(top))) if row.block.present else top
	return rect
}

// row_run_rect returns the run rectangle in view coordinates of the frame this View was published for.
row_run_rect :: proc(view: View, row, item: int) -> IRect {
	if row < 0 || row >= len(view.rows) {return {}}
	if item < 0 || item >= len(view.rows[row].visual.runs) {return {}}
	return place_box(view.rows[row].visual.runs[item].box, sat_i32(floor32(row_top(view, row))))
}

// A consumer can replace the rows with a contiguous copy when decorating
// a frame. Its first row identifies the corresponding document interval.
@(private = "file")
selection_row_base :: proc(view: View) -> int {
	rows := view.document_rows
	if len(rows) == 0 || len(view.rows) == 0 || raw_data(view.rows) == raw_data(rows) {return 0}
	first := view.rows[0].visual
	lo, hi := 0, len(rows)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		visual := rows[mid].visual
		if visual.line < first.line || (visual.line == first.line && visual.wrap_index < first.wrap_index) {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo == len(rows) || rows[lo].visual.line != first.line ||
	   rows[lo].visual.wrap_index != first.wrap_index {return len(rows)}
	return lo
}

// selection_rects_for_row borrows the selection rectangles of one row.
@(private)
selection_rects_for_row :: proc(view: View, row: int) -> []Rect {
	if row < 0 || row >= len(view.rows) {return nil}
	index := selection_row_base(view) + row
	lo, hi := 0, len(view.selection_rows)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if view.selection_rows[mid].row < index {lo = mid + 1} else {hi = mid}
	}
	if lo == len(view.selection_rows) || view.selection_rows[lo].row != index {return nil}
	span := view.selection_rows[lo].rects
	return view.selection_rects[span[0]:span[1]]
}

// row_selection_count returns the number of selection rectangles in a row.
row_selection_count :: proc(view: View, row: int) -> int {
	return len(selection_rects_for_row(view, row))
}

// row_selection_rect returns the selection rectangle in view coordinates of the frame this View was published for.
row_selection_rect :: proc(view: View, row, item: int) -> Rect {
	rects := selection_rects_for_row(view, row)
	if item < 0 || item >= len(rects) {return {}}
	return row_local_rect_at(&view.rows[row], rects[item], row_top(view, row))
}

// row_marked_rect returns the marked rectangle in view coordinates of the frame this View was published for.
row_marked_rect :: proc(view: View, row, item: int) -> Rect {
	if row < 0 || row >= len(view.rows) {return {}}
	if item < 0 || item >= len(view.rows[row].marked_local) {return {}}
	return row_local_rect_at(&view.rows[row], view.rows[row].marked_local[item], row_top(view, row))
}

// piece_origin returns the piece origin in view coordinates of the frame this View was published for.
piece_origin :: proc(view: View, row, item: int) -> Point {
	if row < 0 || row >= len(view.rows) {return {}}
	if item < 0 || item >= len(view.rows[row].pieces) {return {}}
	piece := &view.rows[row].pieces[item]
	return {piece.pen.x, pen_y(row_baseline(view, row), piece.pen.y, piece.rise)}
}

// glyph_origin returns the glyph origin in view coordinates of the frame this View was published for.
glyph_origin :: proc(view: View, row, item, glyph: int) -> Point {
	if row < 0 || row >= len(view.rows) {return {}}
	if item < 0 || item >= len(view.rows[row].pieces) {return {}}
	if glyph < 0 || glyph >= len(view.rows[row].pieces[item].glyphs) {return {}}
	piece := &view.rows[row].pieces[item]
	pen := piece.glyphs[glyph].pen
	return {pen.x, pen_y(row_baseline(view, row), pen.y, piece.rise)}
}

// background_count returns the number of backgrounds in the published frame.
background_count :: proc(view: View) -> int {
	return len(view.backgrounds)
}

// background returns the colour and rectangle in view coordinates of the frame this View was published for.
background :: proc(view: View, index: int) -> Background {
	if index < 0 || index >= len(view.backgrounds) {return {}}
	return view.backgrounds[index]
}

// rows_reaching returns a half-open range of stacked rows intersecting the
// inclusive band, in view coordinates of the frame this View was published for.
// A reversed band or a NaN endpoint returns an empty range.
rows_reaching :: proc(view: View, top, bottom: f32) -> [2]int {
	if math.is_nan(top) || math.is_nan(bottom) || top > bottom {return {}}
	lo, hi := 0, len(view.rows)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if row_top(view, mid) + view.rows[mid].height < top {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	end := lo
	for end < len(view.rows) && row_top(view, end) <= bottom {end += 1}
	return {lo, end}
}
