#+build darwin
#+private
package chart_view

// Frame storage and the builder helpers that lower geometry, paths and text into one
// ordered span list. Every push is checked: the first failure is latched in the builder
// and later pushes are skipped, so a failed build publishes nothing (the caller discards
// the whole frame). Capacity is kept between frames, so a warmed repeated build makes no
// heap call.

import "base:runtime"
import "core:mem"
import "core:unicode/utf8"
import gm "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"
import gtext "../../vendor/gekko/text"
import MTL "vendor:darwin/Metal"
import NS "core:sys/darwin/Foundation"
import ci "interaction"

MAX_PATHS :: 256
QUAD_ALIGN :: 8 // 8 records * 32 bytes = 256: Metal's constant buffer offset alignment

Span_Kind :: enum u8 {
	Quads,
	Paths,
	Text,
}

// One maximal run of one emitter in strict paint order. For Quads, `first` is the record
// index of an aligned run start; otherwise an index into the path or text draw list.
Span :: struct {
	kind:         Span_Kind,
	first, count: int,
}

Frame_Key :: struct {
	chart:       uintptr,
	scene_rev:   u64,
	content_rev: u64,
	logical:     [2]f64,
	pixels:      [2]int,
	clip:        [4]f32,
	background:  ci.Hsla,
	has_bg:      bool,
}

Frame :: struct {
	inst:       [dynamic]gm.Quad_Constants,
	spans:      [dynamic]Span,
	pdraws:     [dynamic]paths.Draw,
	tdraws:     [dynamic]gtext.Draw,
	pins:       [dynamic]^Sprite_Entry,
	cmds:       [dynamic]paths.Command, // scratch path commands
	pts:        [dynamic][2]f64, // scratch polygon points
	label_buf:  [dynamic]u8, // scratch for truncated text
	tops:       [dynamic]Top_Rec,
	prepared:   [MAX_PATHS]paths.Prepared,
	n_prepared: int,
	buf:        ^MTL.Buffer, // persistent shared instance storage
	buf_bytes:  int,
	target:     paths.Target,
	scale:      [2]f64,
	key:        Frame_Key,
	key_valid:  bool,
}

Top_Rec :: struct {
	series: int,
	rect:   gm.Rect, // window points
	radius: f64,
	rgba:   [4]f32,
}

frame_init :: proc(f: ^Frame, alloc: runtime.Allocator) {
	f^ = {}
	f.inst = make([dynamic]gm.Quad_Constants, 0, 0, alloc)
	f.spans = make([dynamic]Span, 0, 0, alloc)
	f.pdraws = make([dynamic]paths.Draw, 0, 0, alloc)
	f.tdraws = make([dynamic]gtext.Draw, 0, 0, alloc)
	f.pins = make([dynamic]^Sprite_Entry, 0, 0, alloc)
	f.cmds = make([dynamic]paths.Command, 0, 0, alloc)
	f.pts = make([dynamic][2]f64, 0, 0, alloc)
	f.label_buf = make([dynamic]u8, 0, 0, alloc)
	f.tops = make([dynamic]Top_Rec, 0, 0, alloc)
}

// frame_reset releases every reference of the published content: sprite pins and prepared
// paths. Capacity and the instance buffer are kept. Only valid while the frame is not in
// flight (the lifetime record is idle, reserved or prepared).
frame_reset :: proc(p: ^Painter) {
	f := &p.frame
	for e in f.pins {
		sprite_unpin(e)
	}
	clear(&f.pins)
	for i in 0 ..< f.n_prepared {
		paths.prepared_destroy(&f.prepared[i])
	}
	f.n_prepared = 0
	clear(&f.inst)
	clear(&f.spans)
	clear(&f.pdraws)
	clear(&f.tdraws)
	clear(&f.tops)
	f.key_valid = false
}

frame_destroy :: proc(p: ^Painter) {
	f := &p.frame
	frame_reset(p)
	if f.buf != nil {
		NS.scoped_autoreleasepool()
		f.buf->release()
	}
	delete(f.tops)
	delete(f.label_buf)
	delete(f.pts)
	delete(f.cmds)
	delete(f.pins)
	delete(f.tdraws)
	delete(f.pdraws)
	delete(f.spans)
	delete(f.inst)
	f^ = {}
}

// ---------------------------------------------------------------------------
// Builder

B :: struct {
	p:     ^Painter,
	f:     ^Frame,
	c:     ^ci.Chart,
	theme: ci.Chart_Theme,
	lw:    f64,
	lh:    f64,
	w:     int,
	h:     int,
	scale: [2]f64,
	clip:  gm.Rect, // host clip, window points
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

rgba_of :: proc(h: ci.Hsla, opacity: f32 = 1) -> [4]f32 {
	c := ci.hsla_to_rgba(h)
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

clip_isect :: proc(a, c: gm.Rect) -> gm.Rect {
	x0 := max(a.x, c.x)
	y0 := max(a.y, c.y)
	x1 := min(a.x + a.width, c.x + c.width)
	y1 := min(a.y + a.height, c.y + c.height)
	if !(x1 > x0) || !(y1 > y0) {
		return gm.Rect{}
	}
	return gm.Rect{x0, y0, x1 - x0, y1 - y0}
}

clip_empty :: proc(c: gm.Rect) -> bool {
	return !(c.width > 0) || !(c.height > 0)
}

// b_note records one more item of `kind` at index `pos`, merging into the previous span
// when compatible and adjacent (order is preserved).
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

// b_quad appends one flat fill clipped to `clip` (already intersected with the host clip
// by the caller where needed). Invisible quads consume nothing.
b_quad :: proc(b: ^B, bounds, clip: gm.Rect, rgba: [4]f32) {
	if b.err != .Ok {
		return
	}
	q := gm.Quad {
		bounds = bounds,
		clip   = clip,
		rgba   = rgba,
	}
	box, visible := gm.quad_pixel_box(q, b.lw, b.lh, b.w, b.h)
	if !visible {
		return
	}
	f := b.f
	n := len(f.spans)
	contiguous := n > 0 && f.spans[n - 1].kind == .Quads && f.spans[n - 1].first + f.spans[n - 1].count == len(f.inst)
	// Alignment padding counts against the instance limit together with the quad itself, so
	// the staged record count never exceeds max_instances.
	pad := 0
	if !contiguous {
		pad = (QUAD_ALIGN - len(f.inst) % QUAD_ALIGN) % QUAD_ALIGN
	}
	if len(f.inst) > b.p.cfg.max_instances || pad + 1 > b.p.cfg.max_instances - len(f.inst) {
		b_fail(b, .Limit)
		return
	}
	for _ in 0 ..< pad {
		b_push(b, &f.inst, gm.Quad_Constants{})
	}
	pos := len(f.inst)
	b_push(b, &f.inst, gm.Quad_Constants {
		rect = {gm.ndc_x(box.left, b.w), gm.ndc_y(box.top, b.h), gm.ndc_x(box.right, b.w), gm.ndc_y(box.bottom, b.h)},
		color = rgba,
	})
	b_note(b, .Quads, pos)
}

// b_fill is a plain rectangle in window points clipped by `clip`.
b_fill :: proc(b: ^B, x, y, w, h: f64, clip: gm.Rect, rgba: [4]f32) {
	b_quad(b, gm.Rect{x, y, w, h}, clip, rgba)
}

b_cmd :: proc(b: ^B, verb: paths.Verb, p0: [2]f64 = {}, p1: [2]f64 = {}, p2: [2]f64 = {}) {
	b_push(b, &b.f.cmds, paths.Command{verb = verb, p = {p0, p1, p2}})
}

KAPPA :: 0.5522847498307936

// rrect_commands writes a closed rounded rectangle with independent corner radii.
rrect_commands :: proc(b: ^B, x, y, w, h, tl, tr, br, bl: f64) {
	clear(&b.f.cmds)
	rrect_append(b, x, y, w, h, tl, tr, br, bl)
}

// rrect_append adds one more closed rounded rectangle subpath to f.cmds.
rrect_append :: proc(b: ^B, x, y, w, h, tl, tr, br, bl: f64) {
	k := KAPPA
	b_cmd(b, .Move, {x + tl, y})
	b_cmd(b, .Line, {x + w - tr, y})
	if tr > 0 {
		b_cmd(b, .Cubic, {x + w - tr + k * tr, y}, {x + w, y + tr - k * tr}, {x + w, y + tr})
	}
	b_cmd(b, .Line, {x + w, y + h - br})
	if br > 0 {
		b_cmd(b, .Cubic, {x + w, y + h - br + k * br}, {x + w - br + k * br, y + h}, {x + w - br, y + h})
	}
	b_cmd(b, .Line, {x + bl, y + h})
	if bl > 0 {
		b_cmd(b, .Cubic, {x + bl - k * bl, y + h}, {x, y + h - bl + k * bl}, {x, y + h - bl})
	}
	b_cmd(b, .Line, {x, y + tl})
	if tl > 0 {
		b_cmd(b, .Cubic, {x, y + tl - k * tl}, {x + tl - k * tl, y}, {x + tl, y})
	}
	b_cmd(b, .Close)
}

// b_prepare builds one prepared path from f.cmds. Returns nil when the pool is exhausted
// (counted in stats.pool_exhausted; the caller either falls back with a counted plain fill
// or latches Limit through b_required) or on failure (the error is latched).
b_prepare :: proc(b: ^B, style: paths.Style) -> ^paths.Prepared {
	f := b.f
	if b.err != .Ok || len(f.cmds) == 0 {
		return nil
	}
	if f.n_prepared >= MAX_PATHS {
		b.p.stats.pool_exhausted += 1
		return nil
	}
	pr := &f.prepared[f.n_prepared]
	mem.arena_free_all(&b.p.arena)
	err := paths.prepare(&b.p.pp, f.target, f.cmds[:], style, pr, mem.arena_allocator(&b.p.arena))
	if err != .None {
		#partial switch err {
		case .Allocation:
			b_fail(b, .Allocation_Failed)
		case .Limit:
			b_fail(b, .Limit)
		case:
			b_fail(b, .Path_Failed)
		}
		return nil
	}
	f.n_prepared += 1
	b.p.stats.path_rebuilds += 1
	return pr
}

b_path_draw :: proc(b: ^B, pr: ^paths.Prepared, clip: gm.Rect, rgba: [4]f32) {
	if b.err != .Ok || pr == nil || clip_empty(clip) || !(rgba[3] > 0) {
		return
	}
	pos := len(b.f.pdraws)
	b_push(b, &b.f.pdraws, paths.Draw{prepared = pr, clip = clip, color = rgba})
	b_note(b, .Paths, pos)
}

// b_required latches Limit when a primitive without a faithful fallback (donut arcs, the
// quota pill, the tooltip border) could not take a path slot. Nothing is dropped silently:
// the whole frame fails and is discarded.
b_required :: proc(b: ^B, drawn: bool) {
	if !drawn && b.err == .Ok {
		b_fail(b, .Limit)
	}
}

// b_fill_path prepares f.cmds as a nonzero fill and draws it. False when the pool is
// exhausted or the build already failed.
b_fill_path :: proc(b: ^B, clip: gm.Rect, rgba: [4]f32) -> bool {
	if b.err != .Ok {
		return false
	}
	pr := b_prepare(b, paths.fill_style(.Nonzero))
	if pr == nil {
		return false
	}
	b_path_draw(b, pr, clip, rgba)
	return true
}

b_stroke_path :: proc(b: ^B, st: paths.Stroke_Style, clip: gm.Rect, rgba: [4]f32) -> bool {
	if b.err != .Ok {
		return false
	}
	style: paths.Style = st
	pr := b_prepare(b, style)
	if pr == nil {
		return false
	}
	b_path_draw(b, pr, clip, rgba)
	return true
}

// b_circle fills a disc: a round swatch. Falls back to a square when the pool is full; the
// fallback is counted in stats.fallback_fills.
b_circle :: proc(b: ^B, x, y, d: f64, clip: gm.Rect, rgba: [4]f32) {
	r := d * 0.5
	rrect_commands(b, x, y, d, d, r, r, r, r)
	if !b_fill_path(b, clip, rgba) && b.err == .Ok {
		b_fill(b, x, y, d, d, clip, rgba)
		b.p.stats.fallback_fills += 1
	}
}

// ---------------------------------------------------------------------------
// Text

// b_text draws one line. `x` and `box_w` place the pen by `align`; `top` and `box_h` give
// the line box whose center holds the glyph box. The sprite is shaped, rasterized and
// uploaded with exactly the size, scale and color of the measured style.
b_text :: proc(b: ^B, text: string, size: f32, rgba: [4]f32, x, top, box_w, box_h: f64, align: Align, clip: gm.Rect) {
	if b.err != .Ok || len(text) == 0 || clip_empty(clip) || !(rgba[3] > 0) {
		return
	}
	e, st := sprite_get(b.p, text, f64(size), rgba, b.scale)
	if st != .Ok {
		b_fail(b, st)
		return
	}
	pins_before := len(b.f.pins)
	b_push(b, &b.f.pins, e) // counts growth like every other frame array
	if len(b.f.pins) == pins_before {
		sprite_unpin(e)
		b_fail(b, .Allocation_Failed)
		return
	}
	pen := x
	switch align {
	case .Left:
	case .Center:
		pen = x + (box_w - e.advance) * 0.5
	case .Right:
		pen = x + box_w - e.advance
	}
	base := top + (box_h - e.ascent - e.descent) * 0.5 + e.ascent
	pos := len(b.f.tdraws)
	b_push(b, &b.f.tdraws, gtext.Draw{sprite = &e.sprite, baseline = {pen, base}, clip = clip})
	b_note(b, .Text, pos)
}

b_measure :: proc(b: ^B, text: string, size: f32) -> f32 {
	if len(text) == 0 {
		return 0
	}
	return measure_width_proc(&b.p.measure, text, size)
}

// b_shown returns text unchanged when it fits `max_w`, otherwise the longest fitting prefix
// plus an ellipsis, built in the scratch buffer (valid until the next call).
b_shown :: proc(b: ^B, text: string, size: f32, max_w: f32) -> string {
	if len(text) == 0 || b.err != .Ok {
		return ""
	}
	if b_measure(b, text, size) <= max_w + FIT_TOLERANCE {
		return text
	}
	ell := b_measure(b, "…", size)
	n := measure_fit_proc(&b.p.measure, text, size, max(max_w - ell, 0))
	return b_with_ellipsis(b, text, n)
}

// b_with_ellipsis returns text[:n] followed by an ellipsis in the scratch buffer.
b_with_ellipsis :: proc(b: ^B, text: string, n: int) -> string {
	clear(&b.f.label_buf)
	m := clamp(n, 0, len(text))
	// never split a rune
	for m > 0 && m < len(text) && !utf8.rune_start(text[m]) {
		m -= 1
	}
	for i in 0 ..< m {
		b_push(b, &b.f.label_buf, text[i])
	}
	ellipsis := "…"
	for i in 0 ..< len(ellipsis) {
		b_push(b, &b.f.label_buf, ellipsis[i])
	}
	if b.err != .Ok {
		return ""
	}
	return string(b.f.label_buf[:])
}
