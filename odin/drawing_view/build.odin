#+build darwin
package drawing_view

// Candidate construction. One Builder turns a validated input into a private Payload in
// strict paint order: grid, shapes in increasing z order (selection outline right after its
// shape), then the preview. Nothing here touches a slot; on any error the whole candidate
// is released and the caller's slot is exactly as before.

import "base:runtime"
import "core:math"
import "core:unicode/utf8"
import d "../drawing"
import i "../drawing_input"
import metal "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"

@(private)
Builder :: struct {
	in_:         ^Prepare_Input,
	allocator:   runtime.Allocator,
	g:           Geometry,
	p:           Payload, // the candidate
	cmds:        [dynamic]paths.Command, // scratch, reused for every path
	lo, hi:      [2]f64, // projected bounds of the commands in `cmds`
	err:         Error, // sticky staging error (append failure)
	commands:    u64,
	draws:       int,
	sprites:        int,
	lines:          int,
	label_bytes:    u64,
	omitted_bytes:  u64, // would-be retained bytes of omitted fills/sprites
	unified_memory: bool,
}

// Frees everything a candidate owns. Safe on a zero or partially built payload.
@(private)
payload_release :: proc(p: ^Payload) {
	if p == nil || !p.live {return}
	a := p.allocator
	for pr in p.prepared {
		paths.prepared_destroy(pr)
		free(pr, a)
	}
	for sp in p.sprites {
		text.sprite_destroy(sp)
		free(sp, a)
	}
	delete(p.quads)
	delete(p.prepared)
	delete(p.draws)
	delete(p.sprites)
	delete(p.text_draws)
	delete(p.ranges)
	p^ = {}
}

// ---------------------------------------------------------------------------------------
// Validation of the complete input before anything is published.
// ---------------------------------------------------------------------------------------

@(private)
Counts :: struct {
	shapes:      u64,
	points:      u64,
	label_bytes: u64,
}

@(private)
validate_point :: proc "contextless" (p: d.Pt) -> Error {
	if e := check_coord_f32(p.x); e != .None {return e}
	return check_coord_f32(p.y)
}

@(private)
validate_kind :: proc(kind: d.Shape_Kind, c: ^Counts) -> Error {
	switch k in kind {
	case nil:
		return .Bad_Input
	case d.Freehand:
		n, ok := add_ok(c.points, u64(len(k.points)), MAX_INPUT_POINTS)
		if !ok {return .Limit}
		c.points = n
		for p in k.points {
			if e := validate_point(p); e != .None {return e}
		}
	case d.Rect:
		return validate_pair(k.a, k.b)
	case d.Ellipse:
		return validate_pair(k.a, k.b)
	case d.Line:
		return validate_pair(k.a, k.b)
	case d.Arrow:
		return validate_pair(k.a, k.b)
	case d.Text:
		if e := validate_point(k.origin); e != .None {return e}
		if e := check_coord_f32(k.w); e != .None {return e}
		if e := check_coord_f32(k.h); e != .None {return e}
		if e := check_coord_f64(f64(k.origin.x) + f64(k.w)); e != .None {return e}
		if e := check_coord_f64(f64(k.origin.y) + f64(k.h)); e != .None {return e}
		// Length before traversal.
		n, ok := add_ok(c.label_bytes, u64(len(k.label)), MAX_LABEL_BYTES)
		if !ok {return .Limit}
		c.label_bytes = n
		if !text.utf8_strict_valid(k.label) {return .Bad_Input}
	}
	return .None
}

@(private)
validate_pair :: proc "contextless" (a, b: d.Pt) -> Error {
	if e := validate_point(a); e != .None {return e}
	return validate_point(b)
}

@(private)
validate_style :: proc "contextless" (stroke: d.Rgba, width: f32) -> Error {
	if e := check_color(stroke); e != .None {return e}
	return check_f32(width)
}

// Every shape, hidden or not, the selection and the preview.
@(private)
validate_scene :: proc(doc: ^d.Canvas_Doc, preview: ^i.Preview) -> (c: Counts, err: Error) {
	if doc == nil {return c, .Bad_Input}
	items := d.shapes(doc)
	total := u64(len(items))
	if preview != nil {total += 1}
	if total > MAX_SHAPES {return c, .Limit}
	for s in items {
		if e := validate_style(s.stroke, s.stroke_width); e != .None {return c, e}
		if s.fill.present {
			if e := check_color(s.fill.value); e != .None {return c, e}
		}
		if e := validate_kind(s.kind, &c); e != .None {return c, e}
	}
	if preview != nil {
		if e := validate_style(preview.stroke, preview.stroke_width); e != .None {return c, e}
		// Controller previews only: a gesture kind and no fill.
		if preview.fill.present {return c, .Bad_Input}
		if _, is_text := preview.kind.(d.Text); is_text {return c, .Bad_Input}
		if e := validate_kind(preview.kind, &c); e != .None {return c, e}
	}
	c.shapes = total
	return c, .None
}

// ---------------------------------------------------------------------------------------
// Staging helpers.
// ---------------------------------------------------------------------------------------

@(private)
push_range :: proc(b: ^Builder, kind: Range_Kind, first: int) -> Error {
	rs := &b.p.ranges
	if n := len(rs); n > 0 && rs[n - 1].kind == kind {
		rs[n - 1].count += 1
		return .None
	}
	if _, e := append(rs, Range{kind, first, 1}); e != nil {return .Allocation}
	return .None
}

@(private)
charge_limit :: proc "contextless" () -> u64 {
	return test_hooks.max_bytes if ODIN_TEST && test_hooks.max_bytes > 0 else MAX_RETAINED_BYTES
}

@(private)
charge :: proc(b: ^Builder, bytes: u64) -> Error {
	limit := charge_limit()
	cur, ok1 := add_ok(b.p.bytes, b.omitted_bytes, limit)
	if !ok1 {return .Limit}
	if _, ok2 := add_ok(cur, bytes, limit); !ok2 {return .Limit}
	b.p.bytes += bytes
	return .None
}

@(private)
charge_omitted :: proc(b: ^Builder, bytes: u64) -> Error {
	limit := charge_limit()
	cur, ok1 := add_ok(b.p.bytes, b.omitted_bytes, limit)
	if !ok1 {return .Limit}
	if _, ok2 := add_ok(cur, bytes, limit); !ok2 {return .Limit}
	b.omitted_bytes += bytes
	return .None
}

// True when the stored quad bounds and reconstructed effective clip have an empty
// half-open logical intersection with the target, matching the exact early rejection of
// `metal.quad_pixel_box`. Returns false on any invalid input so validation failures are
// never treated as clipping.
@(private)
rect_fill_disjoint :: proc(bounds, clip: metal.Rect, logical: [2]f64) -> bool {
	if !metal.rect_valid(bounds) || !metal.rect_valid(clip) {return false}
	left := max(bounds.x, clip.x, 0.0)
	top := max(bounds.y, clip.y, 0.0)
	right := min(bounds.x + bounds.width, clip.x + clip.width, logical.x)
	bottom := min(bounds.y + bounds.height, clip.y + clip.height, logical.y)
	return left >= right || top >= bottom
}

@(private)
push_rect_fill :: proc(b: ^Builder, bounds: metal.Rect, color: [4]f32) -> Error {
	if !(color[3] > 0) || !(bounds.width > 0) || !(bounds.height > 0) {return .None}
	clip := box_rect(b.g.eff)
	if metal.color_valid(color) && rect_fill_disjoint(bounds, clip, b.p.target.logical) {
		if e := charge_omitted(b, size_of(metal.Quad)); e != .None {return e}
		b.p.has_omitted = true
		return .None
	}
	return push_quad(b, bounds, color)
}

@(private)
push_quad :: proc(b: ^Builder, bounds: metal.Rect, color: [4]f32) -> Error {
	if !(color[3] > 0) || !(bounds.width > 0) || !(bounds.height > 0) {return .None}
	q := metal.Quad {
		bounds = bounds,
		clip   = box_rect(b.g.eff),
		rgba   = color,
	}
	if _, e := append(&b.p.quads, q); e != nil {return .Allocation}
	if e := charge(b, size_of(metal.Quad)); e != .None {return e}
	return push_range(b, .Quads, len(b.p.quads) - 1)
}

// ---------------------------------------------------------------------------------------
// Path construction. Points are projected immediately; `lo`/`hi` track their bounds.
// ---------------------------------------------------------------------------------------

@(private)
path_begin :: proc(b: ^Builder) {
	clear(&b.cmds)
	b.lo = {math.INF_F64, math.INF_F64}
	b.hi = {-math.INF_F64, -math.INF_F64}
}

@(private)
path_point :: proc(b: ^Builder, verb: paths.Verb, p: [2]f64) {
	b.lo = {min(b.lo.x, p.x), min(b.lo.y, p.y)}
	b.hi = {max(b.hi.x, p.x), max(b.hi.y, p.y)}
	cmd := paths.Command {
		verb = verb,
		p    = {0 = paths.Point{p.x, p.y}},
	}
	if _, e := append(&b.cmds, cmd); e != nil {b.err = .Allocation}
}

@(private)
path_close :: proc(b: ^Builder) {
	if _, e := append(&b.cmds, paths.Command{verb = .Close}); e != nil {b.err = .Allocation}
}

@(private)
world :: proc "contextless" (b: ^Builder, x, y: f64) -> [2]f64 {
	return project(&b.g, x, y)
}

// Prepares the commands in `b.cmds` as one stroke and records its draw. Shapes whose
// projected bounds cannot reach the effective rectangle are skipped after the checked
// counts; every drawn point must stay within the physical ceiling (never clamped).
@(private)
path_stroke :: proc(b: ^Builder, width: f32, color: [4]f32, zoomed: bool) -> Error {
	if b.err != .None {return b.err}
	n := len(b.cmds)
	if n == 0 {return .None}
	if n > MAX_COMMANDS_PER_PATH {return .Limit}
	total, ok := add_ok(b.commands, u64(n), MAX_COMMANDS)
	if !ok {return .Limit}
	b.commands = total

	w := f64(width) // already the effective logical width when `zoomed` is false
	if zoomed {w = stroke_width_of(width, b.g.zoom)}
	if !width_ok(&b.g, w) {return .Limit}
	if !(color[3] > 0) {return .None}
	// Culling: pad by the miter reach (limit 4 gives at most 2 widths) plus a point.
	pad := 2 * w + 1
	e := b.g.eff
	if b.hi.x + pad <= e.x0 || b.lo.x - pad >= e.x1 || b.hi.y + pad <= e.y0 || b.lo.y - pad >= e.y1 {
		return .None
	}
	if !phys_ok(&b.g, b.lo) || !phys_ok(&b.g, b.hi) {return .Limit}

	limit := test_hooks.max_draws if ODIN_TEST && test_hooks.max_draws > 0 else MAX_PATH_DRAWS
	if b.draws >= limit {return .Limit}
	a := b.allocator
	pr := new(paths.Prepared, a)
	if pr == nil {return .Allocation}
	perr := paths.prepare(b.p.painters.paths_painter, b.p.target, b.cmds[:], paths.stroke_style(w), pr, a)
	if perr != .None {
		free(pr, a)
		return paths_error(perr)
	}
	if _, aerr := append(&b.p.prepared, pr); aerr != nil {
		paths.prepared_destroy(pr)
		free(pr, a)
		return .Allocation
	}
	b.draws += 1
	if _, aerr := append(&b.p.draws, paths.Draw{prepared = pr, clip = box_rect(e), color = color}); aerr != nil {
		return .Allocation
	}
	bytes: u64
	if pr.edge_count > 0 {
		bytes = u64(pr.edge_count) * 16 + u64(pr.band_count + 1) * 4 + u64(pr.ref_count) * 4
	}
	if ce := charge(b, bytes + size_of(paths.Draw)); ce != .None {return ce}
	return push_range(b, .Paths, len(b.p.draws) - 1)
}

// ---------------------------------------------------------------------------------------
// Grid.
// ---------------------------------------------------------------------------------------

@(private)
build_grid :: proc(b: ^Builder) -> Error {
	g := &b.g
	// Clipped local intervals relative to the viewport origin.
	lx, hx := g.eff.x0 - g.origin.x, g.eff.x1 - g.origin.x
	ly, hy := g.eff.y0 - g.origin.y, g.eff.y1 - g.origin.y
	ax, ex := grid_axis(g.pan.x, g.zoom, lx, hx)
	if ex != .None {return ex}
	ay, ey := grid_axis(g.pan.y, g.zoom, ly, hy)
	if ey != .None {return ey}
	// Padded product guard by division before any iteration.
	if ax.count == 0 || ay.count == 0 {return .None}
	if _, ok := mul_ok(ax.count, ay.count, MAX_GRID_CANDIDATES); !ok {return .Limit}
	color := GRID_COLOR
	for kx in 0 ..< ax.count {
		px := ax.phase + f64(ax.first + kx) * ax.step
		if !grid_hit(px, lx, hx, g.size.x) {continue}
		for ky in 0 ..< ay.count {
			py := ay.phase + f64(ay.first + ky) * ay.step
			if !grid_hit(py, ly, hy, g.size.y) {continue}
			bounds := metal.Rect{g.origin.x + px, g.origin.y + py, GRID_DOT, GRID_DOT}
			if e := push_quad(b, bounds, color); e != .None {return e}
		}
	}
	return .None
}

// ---------------------------------------------------------------------------------------
// Shapes.
// ---------------------------------------------------------------------------------------

@(private)
build_kind :: proc(b: ^Builder, kind: d.Shape_Kind, stroke: d.Rgba, fill: d.Opt(d.Rgba), width: f32) -> Error {
	switch k in kind {
	case nil:
		return .Bad_Input
	case d.Freehand:
		if len(k.points) < 2 {return .None}
		if len(k.points) > MAX_COMMANDS_PER_PATH {return .Limit}
		path_begin(b)
		for p, idx in k.points {
			verb := paths.Verb.Move if idx == 0 else paths.Verb.Line
			path_point(b, verb, world(b, f64(p.x), f64(p.y)))
		}
		return path_stroke(b, width, stroke, true)
	case d.Rect:
		p0 := world(b, f64(min(k.a.x, k.b.x)), f64(min(k.a.y, k.b.y)))
		p1 := world(b, f64(max(k.a.x, k.b.x)), f64(max(k.a.y, k.b.y)))
		if fill.present {
			if e := push_rect_fill(b, metal.Rect{p0.x, p0.y, p1.x - p0.x, p1.y - p0.y}, fill.value); e != .None {return e}
		}
		path_begin(b)
		path_point(b, .Move, p0)
		path_point(b, .Line, {p1.x, p0.y})
		path_point(b, .Line, p1)
		path_point(b, .Line, {p0.x, p1.y})
		path_close(b)
		return path_stroke(b, width, stroke, true)
	case d.Ellipse:
		// Midpoint and absolute half axes (each floored at one world unit) in f64.
		cx := (f64(k.a.x) + f64(k.b.x)) * 0.5
		cy := (f64(k.a.y) + f64(k.b.y)) * 0.5
		rx := max(abs(f64(k.b.x) - f64(k.a.x)) * 0.5, 1.0)
		ry := max(abs(f64(k.b.y) - f64(k.a.y)) * 0.5, 1.0)
		path_begin(b)
		for step in 0 ..= ELLIPSE_SEGMENTS {
			theta := (f64(step) / f64(ELLIPSE_SEGMENTS)) * math.TAU
			p := world(b, cx + rx * math.cos(theta), cy + ry * math.sin(theta))
			verb := paths.Verb.Move if step == 0 else paths.Verb.Line
			path_point(b, verb, p)
		}
		return path_stroke(b, width, stroke, true)
	case d.Line:
		path_begin(b)
		path_point(b, .Move, world(b, f64(k.a.x), f64(k.a.y)))
		path_point(b, .Line, world(b, f64(k.b.x), f64(k.b.y)))
		return path_stroke(b, width, stroke, true)
	case d.Arrow:
		ax, ay := f64(k.a.x), f64(k.a.y)
		bx, by := f64(k.b.x), f64(k.b.y)
		dx, dy := bx - ax, by - ay
		angle := 0.0
		if dx != 0 || dy != 0 {angle = math.atan2(dy, dx)}
		pb := world(b, bx, by)
		left := world(b, bx - ARROW_HEAD * math.cos(angle - ARROW_SPREAD), by - ARROW_HEAD * math.sin(angle - ARROW_SPREAD))
		right := world(b, bx - ARROW_HEAD * math.cos(angle + ARROW_SPREAD), by - ARROW_HEAD * math.sin(angle + ARROW_SPREAD))
		path_begin(b)
		path_point(b, .Move, world(b, ax, ay))
		path_point(b, .Line, pb)
		path_point(b, .Move, pb)
		path_point(b, .Line, left)
		path_point(b, .Move, pb)
		path_point(b, .Line, right)
		return path_stroke(b, width, stroke, true)
	case d.Text:
		return build_text(b, k, stroke)
	}
	return .None
}

// The four-world-unit outline of the document bounding box, 1.5 logical points wide.
@(private)
build_selection :: proc(b: ^Builder, kind: d.Shape_Kind) -> Error {
	box, ok := d.bbox(kind)
	if !ok {return .None}
	p0 := world(b, f64(box.min_x) - SELECTION_PAD, f64(box.min_y) - SELECTION_PAD)
	p1 := world(b, f64(box.max_x) + SELECTION_PAD, f64(box.max_y) + SELECTION_PAD)
	path_begin(b)
	path_point(b, .Move, p0)
	path_point(b, .Line, {p1.x, p0.y})
	path_point(b, .Line, p1)
	path_point(b, .Line, {p0.x, p1.y})
	path_close(b)
	return path_stroke(b, f32(SELECTION_WIDTH), SELECTION_COLOR, false)
}

// ---------------------------------------------------------------------------------------
// Text.
// ---------------------------------------------------------------------------------------

@(private)
text_error :: proc "contextless" (e: text.Error) -> Error {
	switch e {
	case .None:
		return .None
	case .Allocation:
		return .Allocation
	case .Too_Large:
		return .Limit
	case .Not_Ready:
		return .Not_Ready
	case .Metal:
		return .Metal
	case .Stale_Scale:
		return .Stale
	case .Invalid_UTF8:
		return .Bad_Input
	case .Hard_Break, .Bad_Size, .Bad_Input, .Native, .Inconsistent_Ranges:
		return .Text
	}
	return .Text
}

// Splits `s` at `text.is_hard_break`, consuming CRLF once. A trailing break leaves a blank
// final line, like every other break.
@(private)
next_line :: proc(s: string, at: int) -> (line: string, next: int, more: bool) {
	i := at
	for i < len(s) {
		r, w := utf8.decode_rune_in_string(s[i:])
		if text.is_hard_break(r) {
			line = s[at:i]
			i += w
			if r == '\r' && i < len(s) && s[i] == '\n' {i += 1}
			return line, i, true
		}
		i += w
	}
	return s[at:], len(s), false
}

@(private)
build_text :: proc(b: ^Builder, t: d.Text, stroke: d.Rgba) -> Error {
	if !(t.w > 0) || !(t.h > 0) || len(t.label) == 0 || !(stroke[3] > 0) {return .None}
	g := &b.g
	o := world(b, f64(t.origin.x), f64(t.origin.y))
	far := world(b, f64(t.origin.x) + f64(t.w), f64(t.origin.y) + f64(t.h))
	box := box_intersect(Box{o.x, o.y, far.x, far.y}, g.eff)
	if box_empty(box) {return .None}
	size := TEXT_SIZE * g.zoom
	lh := TEXT_LINE * g.zoom
	if !derived_ok(size) || size > text.MAX_FONT_SIZE {return .Limit}
	// Count every line (including blanks) before shaping any of them.
	nlines := 0
	{
		at := 0
		more := true
		for more {
			_, at, more = next_line(t.label, at)
			nlines += 1
			if b.lines + nlines > MAX_TEXT_LINES {return .Limit}
		}
	}
	b.lines += nlines
	clip := box_rect(box)
	// Ink starts at the pen; a pen far right of the clip cannot reach it.
	if !derived_ok(lh) || !phys_ok(g, o) {return .Limit}

	at := 0
	more := true
	idx := 0
	for more {
		line: string
		line, at, more = next_line(t.label, at)
		top := o.y + f64(idx) * lh
		idx += 1
		if len(line) == 0 {continue}
		// Whole lines only; skip those whose box (with a font size of margin) misses the clip.
		if !derived_ok(top) || !phys_ok(g, {o.x, top}) || !phys_ok(g, {o.x, top + lh}) {return .Limit}
		if top + lh + size <= box.y0 || top - size >= box.y1 {continue}
		if e := build_line(b, line, size, top, lh, o.x, clip, stroke); e != .None {return e}
	}
	return .None
}

// Exact mirror of `gekko/text.clip_pixel_box` using public `metal.edge_to_pixel`.
@(private)
clip_pixel_box_exact :: proc(c: metal.Rect, lw, lh: f64, w, h: int) -> (box: metal.Pixel_Box, ok: bool) {
	if !(c.width > 0) || !(c.height > 0) {
		return {}, false
	}
	left := max(c.x, 0.0)
	top := max(c.y, 0.0)
	right := min(c.x + c.width, lw)
	bottom := min(c.y + c.height, lh)
	if left >= right || top >= bottom {
		return {}, false
	}
	box = metal.Pixel_Box {
		left   = 0 if left == 0 else metal.edge_to_pixel(left, lw, w),
		top    = 0 if top == 0 else metal.edge_to_pixel(top, lh, h),
		right  = w if right == lw else metal.edge_to_pixel(right, lw, w),
		bottom = h if bottom == lh else metal.edge_to_pixel(bottom, lh, h),
	}
	if box.left >= box.right || box.top >= box.bottom {
		return {}, false
	}
	return box, true
}

// True only when a valid uploaded sprite for `bm` at `baseline` with `clip` is guaranteed
// invisible under `text.plan_draw`. Returns false on any uncertainty so the caller falls
// back to the original retained path.
@(private)
bitmap_draw_invisible :: proc(bm: ^text.Bitmap, baseline: [2]f64, clip: metal.Rect, target: paths.Target, scale: [2]f64) -> bool {
	if bm == nil || bm.width <= 0 || bm.height <= 0 {return false}
	if !derived_ok(baseline.x) || !derived_ok(baseline.y) {return false}
	if !metal.rect_valid(clip) {return false}
	lw, lh := target.logical.x, target.logical.y
	w, h := target.pixels.x, target.pixels.y
	if !derived_ok(lw) || !derived_ok(lh) || !(lw > 0) || !(lh > 0) || w <= 0 || h <= 0 {return false}
	px := baseline.x * scale.x
	py := baseline.y * scale.y
	LIMIT :: 1.0e9
	if !(abs(px) < LIMIT) || !(abs(py) < LIMIT) {return false}
	if bm.left < -text.MAX_BITMAP_OFFSET || bm.left > text.MAX_BITMAP_OFFSET ||
	   bm.top < -text.MAX_BITMAP_OFFSET || bm.top > text.MAX_BITMAP_OFFSET ||
	   bm.width > text.MAX_BITMAP_DIM || bm.height > text.MAX_BITMAP_DIM {
		return false
	}
	box, ok := clip_pixel_box_exact(clip, lw, lh, w, h)
	if !ok {
		return true
	}
	ox := int(math.floor(px + 0.5)) + bm.left
	oy := int(math.floor(py + 0.5)) + bm.top
	l := max(box.left, ox, 0)
	t := max(box.top, oy, 0)
	r := min(box.right, ox + bm.width, w)
	bt := min(box.bottom, oy + bm.height, h)
	return l >= r || t >= bt
}

@(private)
build_line :: proc(b: ^Builder, str: string, size, top, lh, pen_x: f64, clip: metal.Rect, color: [4]f32) -> Error {
	a := b.allocator
	tp := b.p.painters.text_painter
	scale, sok := text.scale_for_target(b.p.target.logical.x, b.p.target.logical.y, b.p.target.pixels.x, b.p.target.pixels.y)
	if !sok {return .Bad_Input}
	limit := test_hooks.max_sprites if ODIN_TEST && test_hooks.max_sprites > 0 else MAX_SPRITES
	if b.sprites >= limit {return .Limit}

	line: text.Line
	if e := text.line_init(&line, str, "", size, a); e != .None {return text_error(e)}
	defer text.line_destroy(&line)
	m := text.line_metrics(&line)
	bm: text.Bitmap
	if e := text.rasterize(&bm, &line, color, scale, a); e != .None {return text_error(e)}
	defer text.bitmap_destroy(&bm)
	if text.bitmap_empty(&bm) {return .None}
	pix, ok1 := mul_ok(u64(bm.width), u64(bm.height), MAX_RETAINED_BYTES)
	texels, ok2 := mul_ok(pix, 4, MAX_RETAINED_BYTES)
	if !ok1 || !ok2 {return .Limit}
	cost := texels + size_of(text.Sprite) + size_of(text.Draw)
	baseline := text.baseline_y(m, top, lh)
	if bitmap_draw_invisible(&bm, {pen_x, baseline}, clip, b.p.target, scale) {
		if e := charge_omitted(b, cost); e != .None {return e}
		if verr := text.bitmap_validate(&bm); verr != .None {return text_error(verr)}
		if !b.unified_memory {
			pitch := ((4 * bm.width + 255) / 256) * 256
			if bm.height > text.MAX_BITMAP_BYTES / pitch {return .Limit}
		}
		b.sprites += 1
		if !phys_ok(&b.g, {pen_x, baseline}) {return .Limit}
		b.p.has_omitted = true
		return .None
	}
	if e := charge(b, cost); e != .None {return e}

	sp := new(text.Sprite, a)
	if sp == nil {return .Allocation}
	if e := text.upload(sp, tp, &bm); e != .None {
		free(sp, a)
		return text_error(e)
	}
	if _, e := append(&b.p.sprites, sp); e != nil {
		text.sprite_destroy(sp)
		free(sp, a)
		return .Allocation
	}
	b.sprites += 1
	if !phys_ok(&b.g, {pen_x, baseline}) {return .Limit}
	if _, e := append(&b.p.text_draws, text.Draw{sprite = sp, baseline = {pen_x, baseline}, clip = clip}); e != nil {
		return .Allocation
	}
	return push_range(b, .Sprites, len(b.p.text_draws) - 1)
}

// ---------------------------------------------------------------------------------------
// The whole candidate.
// ---------------------------------------------------------------------------------------

@(private)
painters_ready :: proc "contextless" (p: Painters) -> bool {
	r := p.renderer
	if r == nil || r.state != .Ready || r.device == nil || r.queue == nil || r.pipeline == nil {return false}
	pp := p.paths_painter
	if pp == nil || !pp.ready || pp.renderer != r {return false}
	tp := p.text_painter
	if tp == nil || !tp.ready || tp.renderer != r || tp.pipeline == nil || pp.pipeline == nil {return false}
	return true
}

// Builds the candidate for `in_`. On error everything acquired is released and the
// returned payload is zero.
@(private)
build_payload :: proc(painters: Painters, in_: ^Prepare_Input, allocator: runtime.Allocator) -> (p: Payload, err: Error) {
	if in_ == nil || in_.doc == nil {return {}, .Bad_Input}
	if !painters_ready(painters) {return {}, .Not_Ready}
	g, gerr := validate_geometry(in_)
	if gerr != .None {return {}, gerr}
	if _, verr := validate_scene(in_.doc, in_.preview); verr != .None {return {}, verr}

	b: Builder
	b.in_ = in_
	b.allocator = allocator
	b.g = g
	b.unified_memory = bool(painters.renderer.device->hasUnifiedMemory())
	b.p = Payload {
		allocator  = allocator,
		painters   = painters,
		device     = painters.renderer.device,
		target     = in_.target,
		quads      = make([dynamic]metal.Quad, 0, 0, allocator),
		prepared   = make([dynamic]^paths.Prepared, 0, 0, allocator),
		draws      = make([dynamic]paths.Draw, 0, 0, allocator),
		sprites    = make([dynamic]^text.Sprite, 0, 0, allocator),
		text_draws = make([dynamic]text.Draw, 0, 0, allocator),
		ranges     = make([dynamic]Range, 0, 0, allocator),
		live       = true,
	}
	b.cmds.allocator = allocator
	defer delete(b.cmds)
	if reserve(&b.cmds, 64) != nil {
		payload_release(&b.p)
		return {}, .Allocation
	}

	err = fill_payload(&b)
	if err == .None && b.err != .None {err = b.err}
	if err != .None {
		payload_release(&b.p)
		return {}, err
	}
	return b.p, .None
}

@(private)
fill_payload :: proc(b: ^Builder) -> Error {
	if b.g.empty {return .None}
	if e := build_grid(b); e != .None {return e}
	doc := b.in_.doc
	sel := doc.selected_id
	for s in d.shapes(doc) {
		if e := build_kind(b, s.kind, s.stroke, s.fill, s.stroke_width); e != .None {return e}
		if sel.present && sel.value == s.id {
			if e := build_selection(b, s.kind); e != .None {return e}
		}
	}
	if pv := b.in_.preview; pv != nil {
		if e := build_kind(b, pv.kind, pv.stroke, {}, pv.stroke_width); e != .None {return e}
	}
	// The whole ordered path array at once: aggregate sample work across ranges.
	if perr := paths.validate_draws(b.p.painters.paths_painter, b.p.target, b.p.draws[:]); perr != .None {
		return paths_error(perr)
	}
	return b.err
}
