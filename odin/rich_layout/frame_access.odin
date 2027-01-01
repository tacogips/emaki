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
	if row < 0 || row >= len(view.rows) {return {}}
	return caret_at(&view.rows[row], row_top(view, row))
}

// caret_at places a row-local caret at an already projected row top.
// lifetime: the caller owns row for this call.
caret_at :: proc(row: ^Row, top: f32) -> r.Opt(Rect) {
	value := row.caret_local
	// A consumer can suppress drawing for one encode without erasing the box.
	if value.present || value.value != (Rect{}) {
		if row.block.present {
			value.value.y = f32(sat_i32(floor32(top)))
		} else {
			value.value.y = top + value.value.y
		}
	}
	return value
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

// row_selection_rect returns the selection rectangle in view coordinates of the frame this View was published for.
row_selection_rect :: proc(view: View, row, item: int) -> Rect {
	if row < 0 || row >= len(view.rows) {return {}}
	if item < 0 || item >= len(view.rows[row].selection_local) {return {}}
	return row_local_rect_at(&view.rows[row], view.rows[row].selection_local[item], row_top(view, row))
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
