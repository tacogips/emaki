#+build darwin
package rich_layout

// Queries over a frozen Plan. None of them allocates or calls native code.

import c "../rich_commands"

@(private)
opt_range_equal :: proc(lhs, rhs: Opt_Range) -> bool {
	if lhs.present != rhs.present {
		return false
	}
	return !lhs.present || lhs.value == rhs.value
}

@(private)
inputs_equal :: proc(lhs, rhs: Inputs) -> bool {
	return(
		lhs.doc_version == rhs.doc_version &&
		lhs.fold_version == rhs.fold_version &&
		lhs.font_key == rhs.font_key &&
		lhs.content_key == rhs.content_key &&
		lhs.viewport == rhs.viewport &&
		lhs.scroll_y == rhs.scroll_y &&
		lhs.pixel_scale == rhs.pixel_scale &&
		lhs.wrap_width == rhs.wrap_width &&
		lhs.wrap == rhs.wrap &&
		opt_range_equal(lhs.marked, rhs.marked) &&
		lhs.selection == rhs.selection \
	)
}

// is_current reports whether the plan was built for exactly these live inputs.
// An absent or invalidated plan always misses.
is_current :: proc(p: ^Plan, live: Inputs) -> bool {
	if p == nil || !p.live || p.invalidated {
		return false
	}
	return inputs_equal(p.data.view.inputs, live)
}

// adopt_scroll stores exact scroll on a current plan when the published
// geometry already represents the new position.
// lifetime: p owns the published inputs being updated.
adopt_scroll :: proc(p: ^Plan, live: Inputs) -> bool {
	if p == nil || !p.live || p.invalidated || !(live.pixel_scale > 0) {return false}
	prior := p.data.view.inputs
	same_inputs := live
	same_inputs.scroll_y = prior.scroll_y
	if !inputs_equal(prior, same_inputs) || frame_translation(live) != frame_translation(prior) {return false}
	p.data.view.inputs.scroll_y = live.scroll_y
	return true
}

// wrap_metrics_changed compares only the wrap width and the font key. An
// absent plan counts as changed.
wrap_metrics_changed :: proc(p: ^Plan, width: i32, font_key: u64) -> bool {
	if p == nil || !p.live {
		return true
	}
	inputs := p.data.view.inputs
	return inputs.wrap_width != width || inputs.font_key != font_key
}

@(private)
position_better :: proc(candidate, best: Position, x: f32) -> bool {
	dc := abs(candidate.x - x)
	db := abs(best.x - x)
	if dc != db {
		return dc < db
	}
	if candidate.offset != best.offset {
		return candidate.offset < best.offset
	}
	return !candidate.secondary && best.secondary
}

// nearest_position picks the closest legal position of a row by visual x; ties
// go to the lower logical byte, then the primary position. Positions are sorted
// by x, so only the two runs of equal x around the insertion point compete.
@(private)
nearest_position :: proc(positions: []Position, x: f32) -> (Position, bool) {
	if len(positions) == 0 {
		return {}, false
	}
	lo, hi := 0, len(positions)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if positions[mid].x < x {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	best := positions[min(lo, len(positions) - 1)]
	scan_equal_x(positions, lo, 1, &best, x)
	scan_equal_x(positions, lo - 1, -1, &best, x)
	return best, true
}

@(private)
scan_equal_x :: proc(all: []Position, from, step: int, best: ^Position, x: f32) {
	if from < 0 || from >= len(all) {
		return
	}
	anchor := all[from].x
	index := from
	for index >= 0 && index < len(all) && all[index].x == anchor {
		if position_better(all[index], best^, x) {
			best^ = all[index]
		}
		index += step
	}
}

@(private)
hit_local :: proc(p: ^Plan, point: Point) -> (Hit, bool) {
	viewport := p.data.view.inputs.viewport
	if !(point.x >= f32(viewport.x) && point.x < f32(viewport.x) + f32(viewport.w)) {
		return {}, false
	}
	if !(point.y >= f32(viewport.y) && point.y < f32(viewport.y) + f32(viewport.h)) {
		return {}, false
	}
	rows := p.data.view.rows
	if len(rows) > 0 && rows[0].column[1] > rows[0].column[0] {return hit_column(p.data.view, point)}
	// First row whose bottom edge lies below the point.
	lo, hi := 0, len(rows)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if row_top(p.data.view, mid) + rows[mid].height <= point.y {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo >= len(rows) || !(row_top(p.data.view, lo) <= point.y) {
		return {}, false
	}
	position, found := nearest_position(rows[lo].positions, point.x)
	if !found {
		return {}, false
	}
	return Hit{uint(lo), position, rows[lo].block}, true
}

// hit_test maps a window-local point to the nearest legal caret position.
hit_test :: proc(p: ^Plan, live: Inputs, point: Point) -> (Hit, bool) {
	if !is_current(p, live) {
		return {}, false
	}
	return hit_local(p, point)
}

// ime_bounds_window converts a UTF-16 range to window coordinates. Reversed
// ranges and stale inputs are rejected.
ime_bounds_window :: proc(p: ^Plan, live: Inputs, units: c.UTF16_Range, origin: Point) -> (Rect, bool) {
	if !is_current(p, live) || units.from > units.to {
		return {}, false
	}
	data := &p.data
	from_at := count_le(data.scalar_units[:], units.from)
	to_at := count_le(data.scalar_units[:], units.to)
	if from_at == 0 || to_at == 0 {
		return {}, false
	}
	bytes := R{data.scalar_bytes[from_at - 1], data.scalar_bytes[to_at - 1]}
	rect, ok := frame_ime_bounds(data, bytes)
	if !ok {
		return {}, false
	}
	return Rect{f32(rect.x) + origin.x, f32(rect.y) + origin.y, f32(rect.w), f32(rect.h)}, true
}

// character_index_window maps a window point to a frozen UTF-16 offset.
character_index_window :: proc(p: ^Plan, live: Inputs, point, origin: Point) -> (uint, bool) {
	if !is_current(p, live) {
		return 0, false
	}
	hit, ok := hit_local(p, Point{point.x - origin.x, point.y - origin.y})
	if !ok {
		return 0, false
	}
	return hit.position.units, true
}
