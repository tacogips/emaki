#+build darwin
package rich_layout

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

// Underline uses the minimum of baseline + 1 and row bottom minus thickness.
// Strike also needs the painter's resolved native font ascent. Keep that row
// without assuming a bound on that ascent from the shaped row's metrics.
// lifetime: the caller owns extent for this call.
@(private)
include_paint_decoration :: proc(extent: ^Paint_Extent, style: Style, baseline: f32) {
	if style.strike.present {
		extent^ = {-max(f64), max(f64)}
	}
	if style.underline.present {
		t := f64(style.underline.value.thickness)
		// The row's exact top and bottom are folded in at publication.
		include_paint_y(extent, f64(baseline) + 1 - t, f64(baseline) + 1 + t)
	}
}

// lifetime: the layout stage owns row during publication.
@(private)
paint_extent :: proc(row: ^Row, off: Row_Offsets) -> Paint_Extent {
	top := f64(row.y)
	out := off.paint
	if row.block.present {
		out = {top, top}
	}
	bottom := top + f64(row.height)
	// Underlines starting at bottom - thickness can extend above the row.
	include_paint_y(&out, min(top, bottom - off.underline), max(bottom, top))
	if len(row.marked) > 0 {
		// The painted composition strip ends at min(baseline + 1 + thickness,
		// bottom). Its published rectangle also fits within these row bounds.
		edge := min(f64(row.baseline) + 1, bottom)
		include_paint_y(&out, edge - 2, edge + 2)
	}
	if row.caret.present {
		caret := row.caret.value
		include_paint_y(&out, f64(caret.y), f64(caret.y) + f64(caret.h))
	}
	return out
}
