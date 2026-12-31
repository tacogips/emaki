#+build darwin
package rich_layout

import "core:math"

import r "../rich"

// row_top returns the top in view coordinates of the frame this View was published for.
row_top :: proc(view: View, row: int) -> f32 {
	if row < 0 || row >= len(view.rows) {return 0}
	return view.rows[row].y
}

// row_baseline returns the baseline in view coordinates of the frame this View was published for.
row_baseline :: proc(view: View, row: int) -> f32 {
	if row < 0 || row >= len(view.rows) {return 0}
	return view.rows[row].baseline
}

// row_rect returns the integer row rectangle in view coordinates of the frame this View was published for.
row_rect :: proc(view: View, row: int) -> IRect {
	if row < 0 || row >= len(view.rows) {return {}}
	return view.rows[row].visual.rect
}

// row_ime_rect returns the IME rectangle in view coordinates of the frame this View was published for.
row_ime_rect :: proc(view: View, row: int) -> IRect {
	if row < 0 || row >= len(view.rows) {return {}}
	return view.rows[row].ime.rect
}

// row_caret returns the caret rectangle and its presence in view coordinates of the frame this View was published for.
row_caret :: proc(view: View, row: int) -> r.Opt(Rect) {
	if row < 0 || row >= len(view.rows) {return {}}
	return view.rows[row].caret
}

// row_run_rect returns the run rectangle in view coordinates of the frame this View was published for.
row_run_rect :: proc(view: View, row, item: int) -> IRect {
	if row < 0 || row >= len(view.rows) {return {}}
	if item < 0 || item >= len(view.rows[row].visual.runs) {return {}}
	return view.rows[row].visual.runs[item].rect
}

// row_selection_rect returns the selection rectangle in view coordinates of the frame this View was published for.
row_selection_rect :: proc(view: View, row, item: int) -> Rect {
	if row < 0 || row >= len(view.rows) {return {}}
	if item < 0 || item >= len(view.rows[row].selection) {return {}}
	return view.rows[row].selection[item]
}

// row_marked_rect returns the marked rectangle in view coordinates of the frame this View was published for.
row_marked_rect :: proc(view: View, row, item: int) -> Rect {
	if row < 0 || row >= len(view.rows) {return {}}
	if item < 0 || item >= len(view.rows[row].marked) {return {}}
	return view.rows[row].marked[item]
}

// piece_origin returns the piece origin in view coordinates of the frame this View was published for.
piece_origin :: proc(view: View, row, item: int) -> Point {
	if row < 0 || row >= len(view.rows) {return {}}
	if item < 0 || item >= len(view.rows[row].pieces) {return {}}
	return view.rows[row].pieces[item].origin
}

// glyph_origin returns the glyph origin in view coordinates of the frame this View was published for.
glyph_origin :: proc(view: View, row, item, glyph: int) -> Point {
	if row < 0 || row >= len(view.rows) {return {}}
	if item < 0 || item >= len(view.rows[row].pieces) {return {}}
	if glyph < 0 || glyph >= len(view.rows[row].pieces[item].glyphs) {return {}}
	return view.rows[row].pieces[item].glyphs[glyph].origin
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
rows_reaching :: proc(view: View, top, bottom: f32) -> [2]int {
	if math.is_nan(top) || math.is_nan(bottom) || top > bottom {return {}}
	lo, hi := 0, len(view.rows)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		row := view.rows[mid]
		if row.y + row.height < top {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	end := lo
	for end < len(view.rows) && view.rows[end].y <= bottom {end += 1}
	return {lo, end}
}
