package emaki_strip_layout

import strip "../strip"

// Overview presentation geometry. The reducer keeps every coordinate in normal
// viewport units; the overview only scales x and width at presentation time.

Overview_Column :: struct {
	x: f64, // (left - origin) * scale, local to the overview origin
	w: f64, // resolved width * scale
}

@(private)
zoom_of :: #force_inline proc "contextless" (zoom_pct: u32) -> u32 {
	return clamp(zoom_pct, strip.OVERVIEW_ZOOM_MIN, strip.OVERVIEW_ZOOM_MAX)
}

// overview_scale is zoom / 100 with the reducer's [20, 100] clamp.
overview_scale :: proc "contextless" (zoom_pct: u32) -> f64 {
	return f64(zoom_of(zoom_pct)) / 100
}

// overview_geometry reports, in one scan, every column as
// ((left - origin) * s, width * s) for an explicit integer origin (which may
// lie outside the scroll range) plus the ordered indexes visible in
// [origin, origin + extent). Returns the counts written and the extent.
// `columns` and `visible` must not overlap (Invalid_Input, nothing written).
overview_geometry :: proc(
	s: ^strip.Strip,
	viewport: u64,
	zoom_pct: u32,
	origin: u64,
	columns: []Overview_Column,
	visible: []u64,
) -> (
	ncols, nvisible: int,
	extent: u64,
	status: Status,
) {
	snap, ok := strip.snapshot(s)
	if !ok {
		return 0, 0, 0, .Invalid_Strip
	}
	if snap.columns > u64(len(columns)) || snap.columns > u64(len(visible)) {
		return 0, 0, 0, .Insufficient_Capacity
	}
	// Both outputs are written in the same pass: they must not share bytes.
	if slices_overlap(columns[:int(snap.columns)], visible[:int(snap.columns)]) {
		return 0, 0, 0, .Invalid_Input
	}
	extent = strip.overview_extent(viewport, zoom_pct)
	end := sat_add(origin, extent)
	scale := overview_scale(zoom_pct)
	cur := strip.scan_columns(s, viewport)
	for span in strip.cursor_next(&cur) {
		i := int(span.index)
		columns[i] = Overview_Column {
			x = f64(i128(span.left) - i128(origin)) * scale,
			w = f64(span.width) * scale,
		}
		ncols += 1
		if origin < end && span.left < span.right && span.left < end && origin < span.right {
			visible[nvisible] = span.index
			nvisible += 1
		}
	}
	return ncols, nvisible, extent, .Ok
}

// overview_limit is the largest overview position, max(0, S - E).
overview_limit :: proc(s: ^strip.Strip, viewport: u64, zoom_pct: u32) -> (limit: u64, status: Status) {
	if _, ok := strip.snapshot(s); !ok {
		return 0, .Invalid_Strip
	}
	e := strip.overview_extent(viewport, zoom_pct)
	return sat_sub(strip.strip_width(s, viewport), e), .Ok
}

// overview_clamp clamps an independent (possibly fractional) overview
// position to [0, max(0, S - E)].
overview_clamp :: proc(s: ^strip.Strip, viewport: u64, zoom_pct: u32, position: Position) -> (Position, Status) {
	if !position_valid(position) {
		return {}, .Invalid_Input
	}
	limit, st := overview_limit(s, viewport, zoom_pct)
	if st != .Ok {
		return {}, st
	}
	return pos_clamp(position, limit), .Ok
}

// overview_initial is clamp(camera_x - D, 0, max(0, S - E)) with
// D = floor(max(0, E - V) / 2), from the reducer's own helper.
overview_initial :: proc(s: ^strip.Strip, viewport: u64, zoom_pct: u32) -> (Position, Status) {
	if _, ok := strip.snapshot(s); !ok {
		return {}, .Invalid_Strip
	}
	return pos_from_u64(strip.overview_initial_position(s, viewport, zoom_pct)), .Ok
}

// Exit_Plan is what the consumer applies to leave overview by clicking a
// column: toggle (45) then focus; then set the spring to `start` and
// retarget it to the resulting normal camera. Building it has no side effect.
Exit_Plan :: struct {
	start:     Position, // clamped continuous position + D, saturated
	focus:     u64,
	toggle:    strip.Command,
	focus_cmd: strip.Command,
}

// overview_exit builds the exit plan for column `index` from the current
// overview position. The strip must be in Overview mode.
overview_exit :: proc(s: ^strip.Strip, viewport: u64, position: Position, index: u64) -> (plan: Exit_Plan, status: Status) {
	snap, ok := strip.snapshot(s)
	if !ok {
		return {}, .Invalid_Strip
	}
	if snap.mode.kind != .Overview || !position_valid(position) {
		return {}, .Invalid_Input
	}
	zoom := zoom_of(snap.mode.zoom_pct)
	e := strip.overview_extent(viewport, zoom)
	d := sat_sub(e, viewport) / 2
	hi := sat_sub(strip.strip_width(s, viewport), e)
	p := pos_clamp(position, hi)
	whole := p.whole + i128(d)
	start: Position
	if whole >= i128(MAX_COORD) {
		start = pos_from_u64(MAX_COORD)
	} else {
		start = Position {
			whole = whole,
			frac  = p.frac,
		}
	}
	return Exit_Plan{start = start, focus = index, toggle = strip.cmd_toggle_overview(45), focus_cmd = strip.cmd_focus_column(index)},
		.Ok
}

// overview_scroll is the wheel update in overview: subtract delta / s, floor
// the nonnegative result and clamp it to [0, max(0, S - E)].
overview_scroll :: proc(s: ^strip.Strip, viewport: u64, zoom_pct: u32, position: Position, delta: f64) -> (Position, Status) {
	if !position_valid(position) || !is_finite(delta) {
		return {}, .Invalid_Input
	}
	limit, st := overview_limit(s, viewport, zoom_pct)
	if st != .Ok {
		return {}, st
	}
	z := f64(zoom_of(zoom_pct))
	moved := delta * 100 / z
	if !is_finite(moved) {
		moved = delta * (100 / z) // delta * 100 alone overflowed
	}
	if !is_finite(moved) {
		// Overflowed finite delta: saturate as pos_add's failure does below.
		if delta > 0 {
			return {}, .Ok
		}
		return pos_from_u64(limit), .Ok
	}
	np, ok := pos_add(position, -moved)
	if !ok {
		if moved > 0 {
			return {}, .Ok
		}
		return pos_from_u64(limit), .Ok
	}
	return pos_from_u64(min(pos_floor_u64(np), limit)), .Ok
}
