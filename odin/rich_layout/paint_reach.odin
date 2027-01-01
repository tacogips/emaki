#+build darwin
package rich_layout

// Composition uses a two-point strip at the marked text's baseline.
PAINT_COMPOSITION_THICKNESS :: 2.0
// The painter rasterizes glyph candidates within three ems of the mask.
PAINT_GLYPH_REACH :: 3.0
// Gutter labels need twice their font size plus one line height (e.g. 2*13 + 22).
PAINT_GUTTER_MARGIN :: 48.0

paint_gutter_reach :: proc(size, line_height: f32) -> f64 {
	return 2 * f64(size) + f64(line_height)
}

// The half-open row range selected for the View's viewport, expanded vertically
// by margin points. The range describes the original row order and geometry;
// a caller that replaces either clears it. The painter can detect a changed
// viewport or row count directly.
Paint_Reach :: struct {
	rows:      [2]int,
	margin:    f64,
	viewport:  IRect,
	row_count: int,
}

// Validate the published row hint against the view. The painter can still
// refuse this range for its masks, gutter or face sizes.
paint_rows :: proc(view: View) -> (rows: [2]int, known: bool) {
	count := len(view.rows)
	hint, present := view.paint_reach.?
	lo, hi := hint.rows[0], hint.rows[1]
	if !present || hint.row_count != count || hint.viewport != view.inputs.viewport ||
	   lo < 0 || hi < lo || hi > count {return {0, count}, false}
	return hint.rows, true
}

// Bounds of the actual f32 pen positions as emitted or replayed. Include the
// baseline so an empty row has valid bounds. Unbounded rows are always kept.
@(private)
Paint_Extent :: struct {
	top, bottom: f64,
}

// lifetime: the caller owns extent for this call.
@(private)
include_paint_y :: proc(extent: ^Paint_Extent, top, bottom: f64) {
	if !(abs(top) <= f64(1 << 32) && abs(bottom) <= f64(1 << 32)) {
		extent^ = {-max(f64), max(f64)}
		return
	}
	extent.top = min(extent.top, top)
	extent.bottom = max(extent.bottom, bottom)
}

// The native ordinate is monotone under the two pen subtractions. Its
// extrema therefore give the exact view-space bounds without a glyph walk.
// lifetime: the caller owns extent for this call.
@(private)
include_piece_paint :: proc(extent: ^Paint_Extent, bounds: [2]f32, style: Style, baseline, rise: f32, ascent: f64) {
	include_paint_y(extent, f64(pen_y(baseline, bounds[1], rise)), f64(pen_y(baseline, bounds[0], rise)))
	include_paint_decoration(extent, style, baseline, rise, ascent)
}

// Underline uses the minimum of baseline + 1 and row bottom minus thickness.
// The strike uses the exact ascent of the native face, which the painter checks.
// lifetime: the caller owns extent for this call.
@(private)
include_paint_decoration :: proc(extent: ^Paint_Extent, style: Style, baseline, rise: f32, ascent: f64) {
	if style.strike.present {
		t := f64(style.strike.value.thickness)
		y := f64(baseline) - f64(rise) - 0.35 * ascent - t / 2
		include_paint_y(extent, y, y + t)
	}
	if style.underline.present {
		t := f64(style.underline.value.thickness)
		// The row's exact top and bottom are folded in at publication.
		include_paint_y(extent, f64(baseline) + 1 - t, f64(baseline) + 1 + t)
	}
}

// lifetime: the layout stage owns row during publication.
@(private)
paint_extent :: proc(row: ^Row, pens: []Piece_Measure, row_y: f32, local: Maybe(Row_Caret), row_index: int) -> Paint_Extent {
	top := f64(row_y)
	baseline := baseline_at(row_y, row.baseline_offset) if !row.block.present else row_y
	out := Paint_Extent{f64(baseline), f64(baseline)}
	underline: f64
	for piece, index in row.pieces {
		measure := pens[index]
		include_piece_paint(&out, measure.ordinates, piece.style, baseline, piece.rise, measure.ascent)
		if piece.style.underline.present {underline = max(underline, f64(piece.style.underline.value.thickness))}
	}
	bottom := top + f64(row.height)
	// Underlines starting at bottom - thickness can extend above the row.
	include_paint_y(&out, min(top, bottom - underline), max(bottom, top))
	if len(row.marked_local) > 0 {
		// The painted composition strip ends at min(baseline + 1 + thickness,
		// bottom). Its published rectangle also fits within these row bounds.
		edge := min(f64(baseline_at(row_y, row.baseline_offset)) + 1, bottom)
		include_paint_y(&out, edge - PAINT_COMPOSITION_THICKNESS, edge + PAINT_COMPOSITION_THICKNESS)
	}
	if value, ok := local.?; ok && value.row == row_index {
		caret := place_caret(row.block.present, value.rect, row_y)
		include_paint_y(&out, f64(caret.y), f64(caret.y) + f64(caret.h))
	}
	return out
}
