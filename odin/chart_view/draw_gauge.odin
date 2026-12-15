#+build darwin
package chart_view

// Host decorations and the two gauges. Composition follows donut_gauge.rs and quota_bar.rs;
// the color, geometry, threshold, text and fraction rules all come from the interaction and
// charts packages, never from a fork. Each gauge is clipped to its assigned box.

import "core:math"
import charts "../charts"
import gm "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"
import ci "interaction"

// A host rectangle (control, button, click feedback). radius 0 is a plain fill.
Fill_Item :: struct {
	rect:   charts.Rect2,
	color:  ci.Hsla,
	radius: f32,
}

// A host text line in a box; `width` places Center and Right alignment (0 for Left).
Text_Item :: struct {
	text:    string, // borrowed only during painter_prepare
	x, top:  f32,
	width:   f32,
	height:  f32,
	size:    f32,
	color:   ci.Hsla,
	opacity: f32, // 1 opaque
	align:   Align,
}

// A donut occupies a square of d.size at (x, y).
Donut_Item :: struct {
	x, y: f32,
	d:    ci.Donut,
}

// A quota bar occupies `rect.width`; its height is quota_height. rect.height is ignored.
Quota_Item :: struct {
	rect: charts.Rect2,
	q:    ci.Quota,
}

QUOTA_ROW_GAP :: f64(4)
QUOTA_READOUT_MIN :: f64(32)
QUOTA_READOUT_GAP :: f64(6)

// quota_height is the stacked height of the optional label, the bar row and the optional
// subtitle with their 4 point gaps.
quota_height :: proc(q: ci.Quota) -> f32 {
	row := max(f64(q.bar_height), f64(ci.LINE_HEIGHT))
	h := row
	if q.label.present {
		h += f64(ci.LINE_HEIGHT) + QUOTA_ROW_GAP
	}
	if q.reset_subtitle.present {
		h += f64(ci.LINE_HEIGHT) + QUOTA_ROW_GAP
	}
	return f32(h)
}

draw_fill :: proc(b: ^B, it: Fill_Item) {
	r := rect_of(it.rect)
	if !(r.width > 0) || !(r.height > 0) {
		return
	}
	rgba := rgba_of(it.color)
	rad := f64(it.radius)
	if rad > 0 {
		rad = min(rad, r.width * 0.5, r.height * 0.5)
		rrect_commands(b, r.x, r.y, r.width, r.height, rad, rad, rad, rad)
		if b_fill_path(b, b.clip, rgba) {
			return
		}
	}
	b_fill(b, r.x, r.y, r.width, r.height, b.clip, rgba)
}

draw_text_item :: proc(b: ^B, it: Text_Item) {
	size := it.size
	if !(size > 0) {
		size = ci.TEXT_SIZE
	}
	h := f64(it.height)
	if !(h > 0) {
		h = f64(ci.LINE_HEIGHT)
	}
	op := it.opacity
	b_text(b, it.text, size, rgba_of(it.color, op), f64(it.x), f64(it.top), f64(it.width), h, it.align, b.clip)
}

@(private = "file")
cap_of :: proc(c: ci.Line_Cap) -> paths.Cap_Style {
	switch c {
	case .Butt:
		return .Butt
	case .Square:
		return .Square
	case .Round:
		return .Round
	}
	return .Round
}

// arc_commands writes cubic arcs as one subpath (closed for a full circle).
@(private = "file")
arc_commands :: proc(b: ^B, arcs: charts.ArcCubics, close: bool) {
	if arcs.count <= 0 {
		return
	}
	first := arcs.segments[0].p0
	b_cmd(b, .Move, {f64(first.x), f64(first.y)})
	for i in 0 ..< arcs.count {
		s := arcs.segments[i]
		b_cmd(b, .Cubic, {f64(s.c1.x), f64(s.c1.y)}, {f64(s.c2.x), f64(s.c2.y)}, {f64(s.p1.x), f64(s.p1.y)})
	}
	if close {
		b_cmd(b, .Close)
	}
}

draw_donut :: proc(b: ^B, it: Donut_Item) {
	d := it.d
	box := charts.Rect2{it.x, it.y, d.size, d.size}
	clip := clip_isect(rect_of(box), b.clip)
	if clip_empty(clip) {
		return
	}
	geom, ok := charts.compute_donut_ring_geometry(box, d.stroke_width)
	if !ok {
		return
	}
	tau := f32(math.TAU)

	// Closed track from noon, clockwise, butt caps and round joins.
	clear(&b.f.cmds)
	arc_commands(b, charts.donut_arc_cubics(geom.center, geom.radius, 0, tau), true)
	st := paths.stroke_style(f64(geom.stroke_width))
	st.cap = .Butt
	st.join = .Round
	_ = b_stroke_path(b, st, clip, rgba_of(d.track_color))

	sweep := charts.progress_to_sweep_rad(d.fraction)
	if sweep > 0 {
		full := charts.is_full_circle(d.fraction)
		clear(&b.f.cmds)
		arc_commands(b, charts.donut_arc_cubics(geom.center, geom.radius, 0, sweep), full)
		fst := paths.stroke_style(f64(geom.stroke_width))
		fst.cap = full ? paths.Cap_Style.Butt : cap_of(d.line_cap)
		fst.join = .Round
		_ = b_stroke_path(b, fst, clip, rgba_of(ci.donut_arc_color(d)))
	}

	// Value above the optional label, centered as a block.
	dst: [32]u8
	value := ci.donut_text(d, dst[:])
	value_h, label_h := f64(20), f64(0)
	if d.label.present && len(d.label.text) > 0 {
		label_h = f64(ci.LINE_HEIGHT)
	}
	top := f64(geom.center.y) - (value_h + label_h) * 0.5
	b_text(b, value, 14, rgba_of(d.value_color), f64(box.x), top, f64(box.width), value_h, .Center, clip)
	if label_h > 0 {
		b_text(b, d.label.text, ci.TEXT_SIZE, rgba_of(d.label_color), f64(box.x), top + value_h, f64(box.width), label_h, .Center, clip)
	}
}

// pill_commands writes the part of a pill (stadium) of size (w, h) at (x, y) that lies at
// or left of x + fw, as one polygon: exactly the intersection of the fill rectangle with
// the pill silhouette, also for fractions narrower than the cap radius.
@(private = "file")
pill_commands :: proc(b: ^B, x, y, w, h, fw_in: f64) {
	clear(&b.f.cmds)
	clear(&b.f.pts)
	fw := min(fw_in, w)
	if !(fw > 0) || !(h > 0) {
		return
	}
	r := h * 0.5
	if r > w * 0.5 {
		r = w * 0.5
	}
	cy := y + h * 0.5
	STEPS :: 16
	// Left cap: x = r (1 - cos phi), half height = r sin phi.
	lim := min(fw, r)
	phi_max := math.acos(clamp(1 - lim / max(r, 1e-9), -1, 1))
	for i in 0 ..= STEPS {
		phi := phi_max * f64(i) / STEPS
		b_push(b, &b.f.pts, [2]f64{x + r * (1 - math.cos(phi)), cy - r * math.sin(phi)})
	}
	// Straight run to the end of the flat top or the cut.
	flat_end := min(fw, w - r)
	if flat_end > r {
		b_push(b, &b.f.pts, [2]f64{x + flat_end, cy - r})
	}
	// Right cap: x = (w - r) + r sin psi, half height = r cos psi.
	if fw > w - r {
		psi_max := math.asin(clamp((fw - (w - r)) / max(r, 1e-9), -1, 1))
		for i in 1 ..= STEPS {
			psi := psi_max * f64(i) / STEPS
			b_push(b, &b.f.pts, [2]f64{x + (w - r) + r * math.sin(psi), cy - r * math.cos(psi)})
		}
	}
	n := len(b.f.pts)
	if b.err != .Ok || n < 2 {
		return
	}
	for i in 0 ..< n {
		pt := b.f.pts[i]
		b_cmd(b, i == 0 ? paths.Verb.Move : paths.Verb.Line, pt)
	}
	for i := n - 1; i >= 0; i -= 1 {
		pt := b.f.pts[i]
		b_cmd(b, .Line, [2]f64{pt.x, 2 * cy - pt.y})
	}
	b_cmd(b, .Close)
}

draw_quota :: proc(b: ^B, it: Quota_Item) {
	q := it.q
	x, w := f64(it.rect.x), f64(it.rect.width)
	if !(w > 0) {
		return
	}
	total_h := f64(quota_height(q))
	box := gm.Rect{x, f64(it.rect.y), w, total_h}
	clip := clip_isect(box, b.clip)
	if clip_empty(clip) {
		return
	}
	lh := f64(ci.LINE_HEIGHT)
	y := f64(it.rect.y)
	text_rgba := rgba_of(q.text_color)
	if q.label.present && len(q.label.text) > 0 {
		shown := b_shown(b, q.label.text, ci.TEXT_SIZE, f32(w))
		b_text(b, shown, ci.TEXT_SIZE, text_rgba, x, y, 0, lh, .Left, clip)
	}
	if q.label.present {
		y += lh + QUOTA_ROW_GAP
	}

	dst: [32]u8
	readout := ci.quota_text(q, dst[:])
	readout_w := max(QUOTA_READOUT_MIN, f64(b_measure(b, readout, ci.TEXT_SIZE)))
	track_w := max(w - readout_w - QUOTA_READOUT_GAP, 0)
	bar_h := max(f64(q.bar_height), f64(ci.QUOTA_MIN_HEIGHT))
	row_h := max(bar_h, lh)
	ty := y + (row_h - bar_h) * 0.5

	if track_w > 0 {
		pill_commands(b, x, ty, track_w, bar_h, track_w)
		if !b_fill_path(b, clip, rgba_of(q.track_color)) {
			b_fill(b, x, ty, track_w, bar_h, clip, rgba_of(q.track_color))
		}
		frac := f64(ci.quota_fill_fraction(q))
		if frac > 0 {
			pill_commands(b, x, ty, track_w, bar_h, track_w * frac)
			fill := rgba_of(ci.quota_fill_color(q))
			if !b_fill_path(b, clip, fill) {
				b_fill(b, x, ty, track_w * frac, bar_h, clip, fill)
			}
		}
	}
	b_text(b, readout, ci.TEXT_SIZE, text_rgba, x + w - readout_w, y, readout_w, row_h, .Right, clip)
	y += row_h
	if q.reset_subtitle.present && len(q.reset_subtitle.text) > 0 {
		y += QUOTA_ROW_GAP
		shown := b_shown(b, q.reset_subtitle.text, ci.TEXT_SIZE, f32(w))
		b_text(b, shown, ci.TEXT_SIZE, rgba_of(q.muted_color), x, y, 0, lh, .Left, clip)
	}
}
