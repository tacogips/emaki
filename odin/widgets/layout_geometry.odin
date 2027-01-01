package widgets

import controls "../controls"
import "core:math"
import ui "../gekko/ui"

// Intersections are half-open. Empty intersections have a canonical zero
// representation, so touching edges cannot create visible geometry.
@(private)
Tick_Bounds :: struct { left, top, right, bottom: i64 }

@(private)
intersect_ticks :: proc(a, b: Tick_Bounds) -> (Tick_Bounds, bool) {
	r := Tick_Bounds{max(a.left, b.left), max(a.top, b.top),
		min(a.right, b.right), min(a.bottom, b.bottom)}
	if r.left >= r.right || r.top >= r.bottom { return {}, false }
	return r, true
}

// Layout uses 1/64-point ticks; derived sums require separate bounds checks.
@(private)
coordinate_ticks :: proc(value: f64) -> (i64, bool) {
	if !coordinate_valid(value) { return 0, false }
	scaled := value * 64
	rounded := math.floor(scaled)
	if scaled >= rounded + 0.5 { rounded += 1 }
	if rounded < -(1 << 23) || rounded > (1 << 23) { return 0, false }
	return i64(rounded), true
}

@(private)
metric_ticks :: proc(value: f64) -> (i64, bool) {
	if !finite(value) || value < 0 || value > 131072 { return 0, false }
	return i64(math.ceil(value*64)), true
}

// Calculate the unclipped row envelope in ticks. Callers must validate every
// metric before relying on row-order range errors; this helper also validates
// its own inputs so it cannot silently construct an invalid envelope.
@(private)
row_envelope :: proc(origin: [2]f64, metrics: []Metric) -> (left, top, right, bottom: i64, err: Error) {
	ok: bool
	left, ok = coordinate_ticks(origin[0])
	if !ok { return 0, 0, 0, 0, .Invalid_Origin }
	top, ok = coordinate_ticks(origin[1])
	if !ok { return 0, 0, 0, 0, .Invalid_Origin }
	for metric in metrics {
		_, advance_ok := metric_ticks(metric.advance)
		_, height_ok := metric_ticks(metric.height)
		if !advance_ok || !height_ok { return 0, 0, 0, 0, .Invalid_Metric }
	}
	if len(metrics) == 0 { return left, top, left, top, .None }
	limit: i64 = 1 << 23
	width, height: i64
	for metric, i in metrics {
		advance, _ := metric_ticks(metric.advance)
		h, _ := metric_ticks(metric.height)
		if i > 0 { width += i64(controls.WIDGET_GAP * 64) }
		width += advance + i64(2 * controls.WIDGET_PAD * 64)
		height = max(height, h)
		if width > limit { return 0, 0, 0, 0, .Range }
	}
	height += i64(2 * controls.WIDGET_PAD_Y * 64)
	if height > limit || left + width > limit || top + height > limit {
		return 0, 0, 0, 0, .Range
	}
	return left, top, left + width, top + height, .None
}

// Check that Gekko's origin-plus-extent representation preserves endpoints.
@(private)
tick_rect :: proc(left, top, right, bottom: i64) -> (ui.Rect, bool) {
	limit: i64 = 1 << 23
	if left < -limit || left > limit || top < -limit || top > limit ||
		right < -limit || right > limit || bottom < -limit || bottom > limit ||
		left > right || top > bottom || right-left > limit || bottom-top > limit {
		return {}, false
	}
	r := ui.Rect{f32(left)/64, f32(top)/64, f32(right-left)/64, f32(bottom-top)/64}
	b, ok := ui.rect_bounds(r)
	if !ok || b.x1 != f32(right)/64 || b.y1 != f32(bottom)/64 { return {}, false }
	return r, true
}

// Validate every metric before calculating any row range, then reject overlap
// between visible row envelopes. Inputs must already have passed validate.
@(private)
validate_layout :: proc(viewport: [2]f64, rows: []Row, metrics: []Metric) -> Error {
	count := 0
	for row in rows { count += len(row.items) }
	if len(metrics) != count || (len(metrics) > 0 && raw_data(metrics) == nil) {
		return .Invalid_Count
	}
	for metric in metrics {
		_, advance_ok := metric_ticks(metric.advance)
		_, height_ok := metric_ticks(metric.height)
		if !advance_ok || !height_ok { return .Invalid_Metric }
	}
	// All range failures precede overlap failures, including later rows.
	checked_offset := 0
	for row in rows {
		_, _, _, _, err := row_envelope(row.origin, metrics[checked_offset:checked_offset+len(row.items)])
		if err != .None { return err }
		checked_offset += len(row.items)
	}
	viewport_right, _ := coordinate_ticks(viewport[0])
	viewport_bottom, _ := coordinate_ticks(viewport[1])
	viewport_bounds := Tick_Bounds{0, 0, viewport_right, viewport_bottom}
	offset := 0
	for row, index in rows {
		left, top, right, bottom, err := row_envelope(row.origin, metrics[offset:offset+len(row.items)])
		if err != .None { return err }
		offset += len(row.items)
		clip_left, _ := coordinate_ticks(row.clip.left)
		clip_top, _ := coordinate_ticks(row.clip.top)
		clip_right, _ := coordinate_ticks(row.clip.right)
		clip_bottom, _ := coordinate_ticks(row.clip.bottom)
		visible, ok := intersect_ticks(Tick_Bounds{left, top, right, bottom}, Tick_Bounds{clip_left, clip_top, clip_right, clip_bottom})
		if ok { visible, ok = intersect_ticks(visible, viewport_bounds) }
		if !ok { continue }
		prior_offset := 0
		for prior in rows[:index] {
			pl, pt, pr, pb, prior_err := row_envelope(prior.origin, metrics[prior_offset:prior_offset+len(prior.items)])
			if prior_err != .None { return prior_err }
			prior_offset += len(prior.items)
			cl, _ := coordinate_ticks(prior.clip.left)
			ct, _ := coordinate_ticks(prior.clip.top)
			cr, _ := coordinate_ticks(prior.clip.right)
			cb, _ := coordinate_ticks(prior.clip.bottom)
			other, other_ok := intersect_ticks(Tick_Bounds{pl, pt, pr, pb}, Tick_Bounds{cl, ct, cr, cb})
			if other_ok { other, other_ok = intersect_ticks(other, viewport_bounds) }
			if other_ok {
				_, overlaps := intersect_ticks(visible, other)
				if overlaps { return .Overlap }
			}
		}
	}
	return .None
}

// Populate caller-owned storage only after input and layout validation succeed.
// The caller supplies one slot per item; labels and borrowed slices are not kept.
@(private)
build_boxes :: proc(viewport: [2]f64, scale: int, rows: []Row, metrics: []Metric, out: []Box) -> Error {
	err := validate(viewport, scale, rows)
	if err != .None { return err }
	err = validate_layout(viewport, rows, metrics)
	if err != .None { return err }
	if len(out) != len(metrics) || (len(out) > 0 && raw_data(out) == nil) { return .Invalid_Count }
	vr, _ := coordinate_ticks(viewport[0])
	vb, _ := coordinate_ticks(viewport[1])
	viewport_bounds := Tick_Bounds{0, 0, vr, vb}
	offset := 0
	for row in rows {
		left, top, _, bottom, _ := row_envelope(row.origin, metrics[offset:offset+len(row.items)])
		cl, _ := coordinate_ticks(row.clip.left)
		ct, _ := coordinate_ticks(row.clip.top)
		cr, _ := coordinate_ticks(row.clip.right)
		cb, _ := coordinate_ticks(row.clip.bottom)
		clip := Tick_Bounds{cl, ct, cr, cb}
		for item, i in row.items {
			advance, _ := metric_ticks(metrics[offset+i].advance)
			right := left + advance + i64(2 * controls.WIDGET_PAD * 64)
			rect, ok := tick_rect(left, top, right, bottom)
			if !ok { return .Range }
			visible_bounds, visible := intersect_ticks(Tick_Bounds{left, top, right, bottom}, clip)
			if visible { visible_bounds, visible = intersect_ticks(visible_bounds, viewport_bounds) }
			bounds: ui.Bounds
			if visible {
				bounds = {f32(visible_bounds.left)/64, f32(visible_bounds.top)/64,
					f32(visible_bounds.right)/64, f32(visible_bounds.bottom)/64}
			}
			out[offset+i] = {id = item.id, action = item.action, selected = item.selected,
				disabled = item.disabled, rect = rect, bounds = bounds, visible = visible}
			left = right + i64(controls.WIDGET_GAP * 64)
		}
		offset += len(row.items)
	}
	return .None
}
