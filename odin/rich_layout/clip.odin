package rich_layout

// Rectangle clipping, lasso targets and IME bounds (layout.rs IRect,
// clip_rows, snapshot_to_targets, SurfaceState::ime_bounds; rich_text_element.rs
// clipped_media). All i32 rectangle arithmetic saturates.

intersect :: proc(left, right: IRect) -> IRect {
	x := max(left.x, right.x)
	y := max(left.y, right.y)
	edge_x := min(add_i32(left.x, left.w), add_i32(right.x, right.w))
	edge_y := min(add_i32(left.y, left.h), add_i32(right.y, right.h))
	return IRect{x, y, max(sub_i32(edge_x, x), 0), max(sub_i32(edge_y, y), 0)}
}

is_empty :: proc(rect: IRect) -> bool {
	return rect.w <= 0 || rect.h <= 0
}

// to_hit_box returns left, top, right, bottom.
to_hit_box :: proc(rect: IRect) -> [4]i32 {
	return [4]i32{rect.x, rect.y, add_i32(rect.x, rect.w), add_i32(rect.y, rect.h)}
}

clipped_media :: proc(rect, viewport: IRect) -> (IRect, bool) {
	left := max(rect.x, viewport.x)
	top := max(rect.y, viewport.y)
	right := min(add_i32(rect.x, rect.w), add_i32(viewport.x, viewport.w))
	bottom := min(add_i32(rect.y, rect.h), add_i32(viewport.y, viewport.h))
	if right > left && bottom > top {
		return IRect{left, top, sub_i32(right, left), sub_i32(bottom, top)}, true
	}
	return {}, false
}

visual_rows_destroy :: proc(rows: []Visual_Row, a: A) {
	for row in rows {
		free_slice(row.runs, a)
	}
	free_slice(rows, a)
}

// clip_rows clips rows and runs independently to positive viewport
// intersections. Rows that clip away are dropped; every result list is exact
// and independent of the input.
clip_rows :: proc(rows: []Visual_Row, viewport: IRect, a: A) -> ([]Visual_Row, Error) {
	kept := 0
	for row in rows {
		if !is_empty(intersect(row.rect, viewport)) {
			kept += 1
		}
	}
	out, out_ok := alloc_slice(Visual_Row, kept, a)
	if !out_ok {
		return nil, .Out_Of_Memory
	}
	filled := 0
	for row in rows {
		rect := intersect(row.rect, viewport)
		if is_empty(rect) {
			continue
		}
		visible := 0
		for run in row.runs {
			if !is_empty(intersect(run.rect, viewport)) {
				visible += 1
			}
		}
		runs, runs_ok := alloc_slice(Geom_Run, visible, a)
		if !runs_ok {
			// Rows from filled on are zero, so this releases the initialized runs and the
			// whole outer array exactly once, with its original size.
			visual_rows_destroy(out, a)
			return nil, .Out_Of_Memory
		}
		cursor := 0
		for run in row.runs {
			clipped := intersect(run.rect, viewport)
			if !is_empty(clipped) {
				runs[cursor] = Geom_Run{run.bytes, clipped, run.composing}
				cursor += 1
			}
		}
		out[filled] = Visual_Row{row.line, row.wrap_index, row.bytes, rect, runs}
		filled += 1
	}
	return out, .None
}

// snapshot_to_targets lists every non-composing text run with its block-local
// byte range (saturating start subtraction) and then every media box. A row
// whose line has no block entry is Invalid_Data.
snapshot_to_targets :: proc(rows: []Visual_Row, media: []Media, blocks: []Block_Ref, a: A) -> ([]Target, Error) {
	total := len(media)
	for row in rows {
		if row.line >= uint(len(blocks)) {
			return nil, .Invalid_Data
		}
		for run in row.runs {
			if !run.composing {
				total += 1
			}
		}
	}
	out, ok := alloc_slice(Target, total, a)
	if !ok {
		return nil, .Out_Of_Memory
	}
	cursor := 0
	for row in rows {
		block := blocks[row.line]
		for run in row.runs {
			if run.composing {
				continue
			}
			bytes := R{sub_sat(run.bytes.from, block.start), sub_sat(run.bytes.to, block.start)}
			out[cursor] = Target{.Text, block.id, bytes, run.rect}
			cursor += 1
		}
	}
	for item in media {
		out[cursor] = Target{.Block, item.id, {}, item.rect}
		cursor += 1
	}
	return out, .None
}

// ime_bounds returns the first visible row whose geometry matches `bytes`.
// An empty range needs an exact stop (zero width); otherwise the box spans
// both edges of every overlapping glyph. y is clipped by row and viewport,
// x by the viewport (touching edges are allowed). Reversed ranges miss.
ime_bounds :: proc(rows: []Ime_Row, viewport: IRect, bytes: R) -> (IRect, bool) {
	if bytes.to < bytes.from {
		return {}, false
	}
	for row in rows {
		if bounds, hit := ime_row_bounds(row, viewport, bytes); hit {
			return bounds, true
		}
	}
	return {}, false
}

// lifetime: data owns the published rows and their IME slices for this call.
@(private)
frame_ime_bounds :: proc(data: ^Plan_Data, bytes: R) -> (IRect, bool) {
	if bytes.to < bytes.from {return {}, false}
	v := data.view
	for index in data.viewport_rows[0] ..< data.viewport_rows[1] {
		ime := &v.rows[index].ime
		row := Ime_Row{row_rect(v, index), ime.stops, ime.glyphs}
		if bounds, hit := ime_row_bounds(row, v.inputs.viewport, bytes); hit {
			return bounds, true
		}
	}
	return {}, false
}

@(private)
ime_row_bounds :: proc(row: Ime_Row, viewport: IRect, bytes: R) -> (IRect, bool) {
	visible := intersect(row.rect, viewport)
	if is_empty(visible) {
		return {}, false
	}
	left, right: i32
	if bytes.from == bytes.to {
		found := false
		for stop in row.stops {
			if stop.offset == bytes.from {
				left, right = stop.x, stop.x
				found = true
				break
			}
		}
		if !found {
			return {}, false
		}
	} else {
		found := false
		for glyph in row.glyphs {
			if glyph.bytes.from < bytes.to && bytes.from < glyph.bytes.to {
				low, high := min(glyph.x0, glyph.x1), max(glyph.x0, glyph.x1)
				if !found {
					left, right = low, high
					found = true
				} else {
					left, right = min(left, low), max(right, high)
				}
			}
		}
		if !found {
			return {}, false
		}
	}
	viewport_right := add_i32(viewport.x, viewport.w)
	if right < viewport.x || left > viewport_right {
		return {}, false
	}
	x := max(left, viewport.x)
	edge := min(right, viewport_right)
	return IRect{x, visible.y, sub_i32(edge, x), visible.h}, true
}
