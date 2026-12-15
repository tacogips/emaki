#+build darwin
package chart_view

// Host decorations and the two gauges. Composition follows donut_gauge.rs and quota_bar.rs;
// the color, geometry, threshold, text and fraction rules all come from the interaction and
// charts packages, never from a fork. Each gauge is clipped to its assigned box.

import "core:math"
import "core:slice"
import charts "../charts"
import gm "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"
import ci "interaction"

// Horizontal placement of a text line inside its box.
Align :: enum u8 {
	Left,
	Center,
	Right,
}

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

@(private)
QUOTA_ROW_GAP :: f64(4)
@(private)
QUOTA_READOUT_MIN :: f64(32)
@(private)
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

@(private)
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
		if b_fill_path(b, b.clip, rgba) || b.err != .Ok {
			return
		}
		b.p.stats.fallback_fills += 1 // counted: the rounding is lost, the fill is not
	}
	b_fill(b, r.x, r.y, r.width, r.height, b.clip, rgba)
}

@(private)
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

// arc_commands_rev appends the arcs traversed backwards (counterclockwise). With `move` it
// starts a new subpath at the arc end; without, it continues the current subpath, which
// must already be at that point.
@(private = "file")
arc_commands_rev :: proc(b: ^B, arcs: charts.ArcCubics, move, close: bool) {
	if arcs.count <= 0 {
		return
	}
	if move {
		last := arcs.segments[arcs.count - 1].p1
		b_cmd(b, .Move, {f64(last.x), f64(last.y)})
	}
	for i := arcs.count - 1; i >= 0; i -= 1 {
		s := arcs.segments[i]
		b_cmd(b, .Cubic, {f64(s.c2.x), f64(s.c2.y)}, {f64(s.c1.x), f64(s.c1.y)}, {f64(s.p0.x), f64(s.p0.y)})
	}
	if close {
		b_cmd(b, .Close)
	}
}

@(private = "file")
ROUND_CAP_STEPS :: 10

// ring_point is the point at `radius` on ring angle `a` (0 at noon, clockwise).
@(private = "file")
ring_point :: proc(c: charts.Point2, radius, a: f64) -> [2]f64 {
	return {f64(c.x) + radius * math.sin(a), f64(c.y) - radius * math.cos(a)}
}

// cap_commands writes the cap joining the two edges of the ring at angle `a`. The sweep end
// (forward) runs outer to inner and bulges along the travel direction; the start runs inner
// to outer and bulges backwards. Butt is straight, Square extends by half the width, Round
// is a half circle of that radius around the ring center line.
@(private = "file")
cap_commands :: proc(b: ^B, c: charts.Point2, rad, sw, a: f64, cap: paths.Cap_Style, forward: bool) {
	h := sw * 0.5
	to, ti := ring_point(c, rad + h, a), ring_point(c, max(rad - h, 0), a)
	tang := [2]f64{math.cos(a), math.sin(a)}
	radial := [2]f64{math.sin(a), -math.cos(a)}
	s := forward ? 1.0 : -1.0
	src, dest := forward ? to : ti, forward ? ti : to
	switch cap {
	case .Butt:
	case .Square:
		b_cmd(b, .Line, [2]f64{src.x + s * tang.x * h, src.y + s * tang.y * h})
		b_cmd(b, .Line, [2]f64{dest.x + s * tang.x * h, dest.y + s * tang.y * h})
	case .Round:
		mid := ring_point(c, rad, a)
		for i in 1 ..< ROUND_CAP_STEPS {
			phi := math.PI * f64(i) / ROUND_CAP_STEPS
			rc, tc := s * math.cos(phi), s * math.sin(phi)
			b_cmd(b, .Line, [2]f64{mid.x + h * (rc * radial.x + tc * tang.x), mid.y + h * (rc * radial.y + tc * tang.y)})
		}
	}
	b_cmd(b, .Line, dest)
}

// ring_commands writes a ring (track or progress arc) as one filled outline. A full ring is
// the outer circle plus the reversed inner circle (nonzero leaves the hole); a partial one
// is an annular sector with the requested caps. Work does not depend on stroke or scale.
@(private = "file")
ring_commands :: proc(b: ^B, g: charts.DonutRingGeometry, sweep: f32, full: bool, cap: paths.Cap_Style) {
	clear(&b.f.cmds)
	h := g.stroke_width * 0.5
	outer := charts.donut_arc_cubics(g.center, g.radius + h, 0, sweep)
	inner := charts.donut_arc_cubics(g.center, max(g.radius - h, 0), 0, sweep)
	if outer.count <= 0 {
		return
	}
	if full {
		arc_commands(b, outer, true)
		arc_commands_rev(b, inner, true, true)
		return
	}
	arc_commands(b, outer, false)
	rad, sw := f64(g.radius), f64(g.stroke_width)
	cap_commands(b, g.center, rad, sw, f64(sweep), cap, true)
	arc_commands_rev(b, inner, false, false)
	cap_commands(b, g.center, rad, sw, 0, cap, false)
	b_cmd(b, .Close)
}

@(private)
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

	// Closed track from noon, clockwise. Rings are filled outlines, not strokes: a stroke of
	// a clamped width at 2x overflows the path band limits, a filled annulus does not.
	ring_commands(b, geom, tau, true, .Butt)
	fill_required(b, clip, rgba_of(d.track_color))

	sweep := charts.progress_to_sweep_rad(d.fraction)
	if sweep > 0 {
		full := charts.is_full_circle(d.fraction)
		ring_commands(b, geom, full ? tau : sweep, full, full ? paths.Cap_Style.Butt : cap_of(d.line_cap))
		fill_required(b, clip, rgba_of(ci.donut_arc_color(d)))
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

// fill_required draws the prepared commands as a fill. Empty commands (a sliver too thin
// to outline) draw nothing; a refused path slot fails the frame.
@(private = "file")
fill_required :: proc(b: ^B, clip: gm.Rect, rgba: [4]f32) {
	if len(b.f.cmds) > 0 {
		b_required(b, b_fill_path(b, clip, rgba))
	}
}

// rr_half is the half height, at distance u from the left edge, of a rounded rectangle of
// size (w, h) whose four corners have radius r (r <= min(w, h) / 2). Zero outside [0, w].
@(private = "file")
rr_half :: proc(u, w, h, r: f64) -> f64 {
	if u < 0 || u > w {
		return 0
	}
	d := max(r - u, u - (w - r), 0)
	return h * 0.5 - r + math.sqrt(max(r * r - d * d, 0))
}

// pill_half is the half height at u of (the quota fill) intersected with (the track pill).
// The track is a stadium of size (w, h). The fill is a rounded rectangle of width fw and
// height h whose corner radius is h / 2 clamped to fw / 2 (the clamp GPUI applies), clipped
// by the track silhouette (`overflow_hidden`). Where fw >= h this is exactly the pill of
// width fw; narrower fills keep the rounded ends of both shapes.
@(private = "file")
pill_half :: proc(u, w, h, fw: f64) -> f64 {
	ro := min(h * 0.5, w * 0.5)
	rf := min(h * 0.5, fw * 0.5)
	return min(rr_half(u, w, h, ro), rr_half(u, fw, h, rf))
}

@(private = "file")
less_x :: proc(a, c: [2]f64) -> bool {
	return a.x < c.x
}

// pill_commands writes the fill of width fw_in on a pill track of size (w, h) at (x, y) as
// one polygon, the exact intersection of the rounded fill with the track silhouette, also
// for fractions narrower than the cap radius. The outline is sampled densely where the
// curvature is (angle steps on each cap) and at cosine spacing elsewhere. The scratch
// points hold (u, half height) and are reused between frames.
@(private = "file")
pill_commands :: proc(b: ^B, x, y, w, h, fw_in: f64) {
	clear(&b.f.cmds)
	clear(&b.f.pts)
	fw := min(fw_in, w)
	if !(fw > 0) || !(h > 0) || !(w > 0) {
		return
	}
	CAP_STEPS :: 12
	COS_STEPS :: 48
	ro := min(h * 0.5, w * 0.5)
	rf := min(h * 0.5, fw * 0.5)
	for i in 0 ..= COS_STEPS {
		b_push(b, &b.f.pts, [2]f64{fw * (1 - math.cos(math.PI * f64(i) / COS_STEPS)) * 0.5, 0})
	}
	for i in 0 ..= CAP_STEPS {
		cosv := 1 - math.cos(math.PI * 0.5 * f64(i) / CAP_STEPS)
		b_push(b, &b.f.pts, [2]f64{min(ro * cosv, fw), 0}) // track left cap
		b_push(b, &b.f.pts, [2]f64{min(rf * cosv, fw), 0}) // fill left cap
		b_push(b, &b.f.pts, [2]f64{max(fw - rf * cosv, 0), 0}) // fill right cap
		if w - ro * cosv < fw {
			b_push(b, &b.f.pts, [2]f64{w - ro * cosv, 0}) // track right cap inside the fill
		}
	}
	if b.err != .Ok {
		return
	}
	slice.sort_by(b.f.pts[:], less_x)
	// Evaluate in place, dropping repeated positions.
	n := 0
	for i in 0 ..< len(b.f.pts) {
		u := b.f.pts[i].x
		if n > 0 && u - b.f.pts[n - 1].x < 1e-9 {
			continue
		}
		b.f.pts[n] = [2]f64{u, pill_half(u, w, h, fw)}
		n += 1
	}
	resize(&b.f.pts, n)
	if n < 2 {
		return
	}
	cy := y + h * 0.5
	for i in 0 ..< n {
		pt := b.f.pts[i]
		b_cmd(b, i == 0 ? paths.Verb.Move : paths.Verb.Line, [2]f64{x + pt.x, cy - pt.y})
	}
	// Back along the lower edge, skipping the points that coincide with a pinched end.
	for i := n - 1; i >= 0; i -= 1 {
		pt := b.f.pts[i]
		if pt.y < 1e-9 && (i == 0 || i == n - 1) {
			continue
		}
		b_cmd(b, .Line, [2]f64{x + pt.x, cy + pt.y})
	}
	b_cmd(b, .Close)
}

@(private)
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
		// The track and the fill are curved: a plain rectangle would escape the pill
		// silhouette, so a full path pool fails the frame instead of degrading.
		pill_commands(b, x, ty, track_w, bar_h, track_w)
		fill_required(b, clip, rgba_of(q.track_color))
		frac := f64(ci.quota_fill_fraction(q))
		if frac > 0 {
			pill_commands(b, x, ty, track_w, bar_h, track_w * frac)
			fill_required(b, clip, rgba_of(ci.quota_fill_color(q)))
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
