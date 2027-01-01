#+build darwin
#+private
package bento_view

// Frame storage and the builder helpers that lower shapes and text into one ordered span
// list. Every push is checked: the first failure is latched in the builder and later
// pushes are skipped, so a failed build publishes nothing (the caller discards the whole
// frame). Capacity is kept between frames, so a warmed repeated build makes no heap call.
// Shapes are culled against their effective clip before any record is written and text is
// culled before it is shaped.

import controls "../controls"
import draw_color "../../vendor/gekko/color"
import sc "../sprite_cache"
import "base:runtime"
import "core:unicode/utf8"
import shapes "../../vendor/gekko/shapes"
import gm "../../vendor/gekko/gpu"
import gtext "../../vendor/gekko/text"
import bi "interaction"

Inst :: shapes.Inst
Shape :: shapes.Shape

Span_Kind :: enum u8 {
	Inst,
	Text,
}

Span :: struct {
	kind:         Span_Kind,
	first, count: int,
}

Frame_Key :: struct {
	stamp:   u64,
	logical: [2]f64,
	pixels:  [2]int,
	content: u64,
	view:    uintptr,
}

Frame :: struct {
	inst:      [dynamic]Inst,
	spans:     [dynamic]Span,
	tdraws:    [dynamic]gtext.Draw,
	pins:      [dynamic]^sc.Entry,
	label_buf: [dynamic]u8,
	target:    Target,
	scale:     [2]f64,
	key:       Frame_Key,
	key_valid: bool,
}

frame_init :: proc(f: ^Frame, alloc: runtime.Allocator) {
	f^ = {}
	f.inst = make([dynamic]Inst, 0, 0, alloc)
	f.spans = make([dynamic]Span, 0, 0, alloc)
	f.tdraws = make([dynamic]gtext.Draw, 0, 0, alloc)
	f.pins = make([dynamic]^sc.Entry, 0, 0, alloc)
	f.label_buf = make([dynamic]u8, 0, 0, alloc)
}

// frame_reset releases every reference of the published content: sprite pins. Capacity and
// the instance buffer are kept. Only valid while the frame is not in flight (the lifetime
// record is idle, reserved or prepared).
frame_reset :: proc(p: ^Painter) {
	f := &p.frame
	for e in f.pins {
		sprite_unpin(p, e)
	}
	clear(&f.pins)
	clear(&f.inst)
	clear(&f.spans)
	clear(&f.tdraws)
	f.key_valid = false
}

frame_destroy :: proc(p: ^Painter) {
	f := &p.frame
	frame_reset(p)
	delete(f.label_buf)
	delete(f.pins)
	delete(f.tdraws)
	delete(f.spans)
	delete(f.inst)
	f^ = {}
}

// ---------------------------------------------------------------------------
// Builder

B :: struct {
	p:     ^Painter,
	f:     ^Frame,
	lw:    f64,
	lh:    f64,
	w:     int,
	h:     int,
	scale: [2]f64,
	err:   Status,
}

b_fail :: proc(b: ^B, st: Status) {
	if b.err == .Ok {
		b.err = st
	}
}

b_push :: proc(b: ^B, a: ^[dynamic]$T, v: T) {
	if b.err != .Ok {
		return
	}
	old := cap(a^)
	if _, e := append(a, v); e != nil {
		b.err = .Allocation_Failed
		return
	}
	if cap(a^) != old {
		b.p.stats.growth_events += 1
	}
}

// rgba_of converts once at the drawing boundary. Opacity multiplies alpha; alpha is applied
// exactly once, by the blend.
rgba_of :: proc(h: bi.Hsla, opacity: f32 = 1) -> [4]f32 {
	c := draw_color.hsla_to_rgba(h)
	c[3] *= opacity
	for i in 0 ..< 4 {
		if !(c[i] >= 0) {
			c[i] = 0
		} else if c[i] > 1 {
			c[i] = 1
		}
	}
	return c
}

// clip_px maps a logical clip to a half-open pixel box inside the attachment. ok is false
// for an empty scissor.
clip_px :: proc(b: ^B, r: bi.Rect) -> (box: [4]int, ok: bool) {
	if bi.rect_empty(r) {
		return {}, false
	}
	x0 := bi.device_edge(r.x, b.scale.x, b.w)
	y0 := bi.device_edge(r.y, b.scale.y, b.h)
	x1 := bi.device_edge(r.x + r.w, b.scale.x, b.w)
	y1 := bi.device_edge(r.y + r.h, b.scale.y, b.h)
	if x0 >= x1 || y0 >= y1 {
		return {}, false
	}
	return {x0, y0, x1, y1}, true
}

b_note :: proc(b: ^B, kind: Span_Kind, pos: int) {
	if b.err != .Ok {
		return
	}
	f := b.f
	n := len(f.spans)
	if n > 0 && f.spans[n - 1].kind == kind && f.spans[n - 1].first + f.spans[n - 1].count == pos {
		f.spans[n - 1].count += 1
		return
	}
	b_push(b, &f.spans, Span{kind = kind, first = pos, count = 1})
}

// b_shape appends one record whose rasterized quad is `bbox` (target pixels) clipped by the
// logical `clip`. Invisible shapes consume nothing.
b_shape :: proc(b: ^B, kind: Shape, bbox: [4]f32, clip: bi.Rect, color: [4]f32, a, bb: [4]f32) {
	if b.err != .Ok || !(color[3] > 0) {
		return
	}
	cb, ok := clip_px(b, clip)
	if !ok {
		return
	}
	x0 := max(bbox[0], f32(cb[0]))
	y0 := max(bbox[1], f32(cb[1]))
	x1 := min(bbox[2], f32(cb[2]))
	y1 := min(bbox[3], f32(cb[3]))
	if !(x1 > x0) || !(y1 > y0) {
		return
	}
	b_inst(b, Inst {
		box   = {x0, y0, x1, y1},
		clip  = {f32(cb[0]), f32(cb[1]), f32(cb[2]), f32(cb[3])},
		color = color,
		a     = a,
		b     = bb,
		meta  = {u32(kind), 0, 0, 0},
	})
}

b_inst :: proc(b: ^B, rec: Inst) {
	if b.err != .Ok {
		return
	}
	pos := len(b.f.inst)
	if pos >= b.p.cfg.max_instances {
		b_fail(b, .Limit)
		return
	}
	b_push(b, &b.f.inst, rec)
	b_note(b, .Inst, pos)
}

// b_panel paints a filled rounded rectangle with its border drawn inside the edge. Gekko
// snaps the outer edges to device pixels. It takes one scale and edges up to 2^20 pixels;
// anything else keeps the two unsnapped records.
b_panel :: proc(b: ^B, r: bi.Rect, radius, border: f32, fill, border_color: [4]f32, clip: bi.Rect) {
	if bi.rect_empty(bi.rect_intersect(r, clip)) {
		return
	}
	recs: [3]Inst
	n, ok := 0, b.scale.x == b.scale.y
	if ok {
		n, ok = shapes.panel_records(
			{rect = rect_f64(r), radius = f64(radius), border = f64(border), fill = fill, border_color = border_color},
			rect_f64(clip), b.scale.x, {b.w, b.h}, &recs,
		)
	}
	if !ok {
		b_rrect(b, r, radius, fill, clip)
		b_border(b, r, radius, border, border_color, clip)
		return
	}
	for rec in recs[:n] {
		b_inst(b, rec)
	}
}

rect_f64 :: proc(r: bi.Rect) -> gm.Rect {
	return {f64(r.x), f64(r.y), f64(r.w), f64(r.h)}
}

// b_rrect fills a rounded rectangle (radius 0 is a plain fill). Edges are antialiased at
// fractional device positions.
b_rrect :: proc(b: ^B, r: bi.Rect, radius: f32, color: [4]f32, clip: bi.Rect) {
	if bi.rect_empty(r) {
		return
	}
	sx, sy := f32(b.scale.x), f32(b.scale.y)
	x0, y0, x1, y1 := r.x * sx, r.y * sy, (r.x + r.w) * sx, (r.y + r.h) * sy
	b_shape(b, .Fill, {x0 - 1, y0 - 1, x1 + 1, y1 + 1}, clip, color, {radius * sx, 0, 0, 0}, {x0, y0, x1, y1})
}

// b_border strokes the inside edge of a rounded rectangle with width `stroke`.
b_border :: proc(b: ^B, r: bi.Rect, radius: f32, stroke: f32, color: [4]f32, clip: bi.Rect) {
	if bi.rect_empty(r) || !(stroke > 0) {
		return
	}
	sx, sy := f32(b.scale.x), f32(b.scale.y)
	x0, y0, x1, y1 := r.x * sx, r.y * sy, (r.x + r.w) * sx, (r.y + r.h) * sy
	b_shape(b, .Border, {x0 - 1, y0 - 1, x1 + 1, y1 + 1}, clip, color, {radius * sx, stroke * sx, 0, 0}, {x0, y0, x1, y1})
}

b_disc :: proc(b: ^B, c: [2]f32, radius: f32, color: [4]f32, clip: bi.Rect) {
	b_rrect(b, bi.Rect{c.x - radius, c.y - radius, 2 * radius, 2 * radius}, radius, color, clip)
}

b_line :: proc(b: ^B, p0, p1: [2]f32, width: f32, color: [4]f32, clip: bi.Rect, butt := false) {
	sx, sy := f32(b.scale.x), f32(b.scale.y)
	hw := width * 0.5 * sx
	ax, ay, bx, by := p0.x * sx, p0.y * sy, p1.x * sx, p1.y * sy
	m := hw + 1
	kind := Shape.Butt_Line if butt else Shape.Round_Line
	b_shape(b, kind, {min(ax, bx) - m, min(ay, by) - m, max(ax, bx) + m, max(ay, by) + m}, clip, color, {ax, ay, bx, by}, {hw, 0, 0, 0})
}

b_arc :: proc(b: ^B, c: [2]f32, radius, width, start, sweep: f32, color: [4]f32, clip: bi.Rect) {
	sx, sy := f32(b.scale.x), f32(b.scale.y)
	hw := width * 0.5 * sx
	cx, cy, r := c.x * sx, c.y * sy, radius * sx
	m := r + hw + 1
	b_shape(b, .Arc, {cx - m, cy - m, cx + m, cy + m}, clip, color, {cx, cy, r, hw}, {start, sweep, 0, 0})
}

// b_prims lowers icon or spinner primitives with one tint.
b_prims :: proc(b: ^B, prims: []bi.Prim, color: [4]f32, clip: bi.Rect) {
	for pr in prims {
		switch pr.kind {
		case .Line:
			b_line(b, pr.p0, pr.p1, pr.width, color, clip)
		case .Disc:
			b_disc(b, pr.p0, pr.r, color, clip)
		case .Arc:
			b_arc(b, pr.p0, pr.r, pr.width, pr.start, pr.sweep, color, clip)
		}
	}
}

// ---------------------------------------------------------------------------
// Text

b_with_ellipsis :: proc(b: ^B, text: string, n: int) -> string {
	clear(&b.f.label_buf)
	m := clamp(n, 0, len(text))
	for m > 0 && m < len(text) && !utf8.rune_start(text[m]) {
		m -= 1
	}
	for i in 0 ..< m {
		b_push(b, &b.f.label_buf, text[i])
	}
	ell := "…"
	for i in 0 ..< len(ell) {
		b_push(b, &b.f.label_buf, ell[i])
	}
	if b.err != .Ok {
		return ""
	}
	return string(b.f.label_buf[:])
}

// b_text draws one measured line. `shown` bytes of `text` are drawn, followed by an
// ellipsis when `ellipsis` is set. The sprite is shaped, rasterized and uploaded with
// exactly the size, scale and color of the measured style, and only when the clipped box
// is visible. The semibold weight is a second sprite one BOLD_EXTRA to the right.
b_text :: proc(b: ^B, text: string, shown: int, ellipsis: bool, font: bi.Font, rgba: [4]f32, box: bi.Rect, align: bi.Align, clip: bi.Rect) {
	if b.err != .Ok || shown <= 0 && !ellipsis || !(rgba[3] > 0) {
		return
	}
	vis := bi.rect_intersect(box, clip)
	if _, ok := clip_px(b, vis); !ok {
		return // culled before shaping
	}
	n := clamp(shown, 0, len(text))
	line: string
	if ellipsis {
		line = b_with_ellipsis(b, text, n)
		if b.err != .Ok {
			return
		}
	} else {
		line = text[:n]
	}
	if len(line) == 0 {
		return
	}
	size := f64(bi.font_size(font))
	e, st := sprite_get(b.p, line, size, rgba, b.scale)
	if st != .Ok {
		b_fail(b, st)
		return
	}
	pins_before := len(b.f.pins)
	b_push(b, &b.f.pins, e)
	if len(b.f.pins) == pins_before {
		sprite_unpin(b.p, e)
		b_fail(b, .Allocation_Failed)
		return
	}
	bold := bi.font_bold(font)
	m := sc.label_text(e)
	if bold {
		m.advance += f64(BOLD_EXTRA)
		if m.ink[1] > m.ink[0] {
			m.ink[1] += controls.edge(f64(BOLD_EXTRA), b.scale.x)
		}
	}
	bounds := controls.Rect{f64(box.x), f64(box.y), f64(box.w), f64(box.h)}
	c := rect_f64(clip)
	spec := controls.Spec{align = .Start}
	switch align {
	case .Left: spec.align = .Start
	case .Center: spec.align = .Center
	case .Right: spec.align = .End
	}
	placed := controls.place(bounds, m, spec, b.scale)
	pos := len(b.f.tdraws)
	b_push(b, &b.f.tdraws, gtext.Draw{sprite = &e.sprite, baseline = placed.pen, clip = c})
	b_note(b, .Text, pos)
	if bold {
		pos = len(b.f.tdraws)
		b_push(b, &b.f.tdraws, gtext.Draw{sprite = &e.sprite, baseline = placed.pen + [2]f64{f64(BOLD_EXTRA), 0}, clip = c})
		b_note(b, .Text, pos)
	}
}

b_measure :: proc(b: ^B, text: string, font: bi.Font) -> f32 {
	if len(text) == 0 {
		return 0
	}
	return measure_width_proc(&b.p.measure, text, bi.font_size(font), bi.font_bold(font))
}

// b_fit returns how much of `text` is shown in `avail`: all of it, the longest fitting
// prefix plus an ellipsis, or nothing.
b_fit :: proc(b: ^B, text: string, font: bi.Font, avail: f32) -> (shown: int, ellipsis: bool) {
	if len(text) == 0 || !(avail > 0) {
		return 0, false
	}
	if b_measure(b, text, font) <= avail + FIT_TOLERANCE {
		return len(text), false
	}
	ell := b_measure(b, "…", font)
	if ell > avail + FIT_TOLERANCE {
		return 0, false
	}
	n := measure_fit_proc(&b.p.measure, text, bi.font_size(font), bi.font_bold(font), max(avail - ell, 0))
	return n, true
}

// ---------------------------------------------------------------------------
// Upload

// upload_instances copies the staged records into the persistent shared buffer, growing it
// (by doubling, checked) only when too small. The one frame is not in flight here, so the
// old buffer is free to replace. An unchanged range is not uploaded again.
upload_instances :: proc(p: ^Painter) -> Status {
	f := &p.frame
	n := len(f.inst)
	if n == 0 {
		return .Ok
	}
	if n > MAX_INSTANCES_LIMIT {
		return .Overflow
	}
	grew, err := shapes.upload(&p.shapes, f.inst[:])
	switch err {
	case .Limit:  return .Limit
	case .Failed: return .Metal_Failed
	case .None:
	}
	if grew {p.stats.buffer_creations += 1}
	p.stats.buffer_uploads += 1
	p.stats.uploaded_bytes += u64(n * size_of(Inst))
	return .Ok
}
