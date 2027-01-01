#+build darwin
package emaki_diagram_view

import "base:runtime"
import "core:math"
import dg "../diagram"
import gpu "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"
import ui "../../vendor/gekko/ui"

// ---------------------------------------------------------------------------------------
// Prepared generation.
// ---------------------------------------------------------------------------------------

// One tagged sequence. Spans index into stable typed arrays; only adjacent like operations
// coalesce, so expanding the spans reproduces the paint order exactly.
Op_Kind :: enum u8 {
	Quads,
	Paths,
	Sprites,
}

Span :: struct {
	kind:        Op_Kind,
	first, count: int,
}

// A shaped, rasterized and uploaded line. Immutable; shared by the cache and generations.
Sprite_Rec :: struct {
	sprite:  text.Sprite,
	metrics: text.Metrics,
	refs:    int,
	bytes:   u64,
	used:    u64, // generation counter of the last request
	alloc:   runtime.Allocator, // allocator that created this record (View.allocator)
}

// One sprite draw, fully planned at preparation: constants of the whole sprite rectangle
// and the scissor (clip ∩ sprite ∩ target) in target pixels.
Sprite_Op :: struct {
	rec:     ^Sprite_Rec,
	using prepared: text.Prepared_Sprite,
}

Frame_Key :: struct {
	scene_revision:   u64,
	overlay_revision: u64,
	camera:           dg.Diagram_Camera,
	origin, size:     [2]f64,
	clip:             gpu.Rect,
	logical:          [2]f64,
	pixels:           [2]int,
	device:           ^gpu.Device,
	has_overlay:      bool,
}

Frame :: struct {
	allocator:   runtime.Allocator,
	key:         Frame_Key,
	generation:  u64,
	target:      paths.Target,
	device:      ^gpu.Device,
	quads:       [dynamic]gpu.Quad,
	prepared:    [dynamic]^paths.Prepared, // owned, stable addresses
	draws:       [dynamic]paths.Draw,
	sprites:     [dynamic]Sprite_Op,
	spans:       [dynamic]Span,
	bytes:       u64, // retained payload charged to this generation
	in_flight:   int,
	items:       int,
}

frame_destroy :: proc(f: ^Frame) {
	if f == nil {return}
	a := f.allocator
	for pr in f.prepared {
		paths.prepared_destroy(pr)
		free(pr, a)
	}
	for op in f.sprites {
		rec_release(op.rec)
	}
	delete(f.quads)
	delete(f.prepared)
	delete(f.draws)
	delete(f.sprites)
	delete(f.spans)
	free(f, a)
}

rec_release :: proc(rec: ^Sprite_Rec) {
	if rec == nil {return}
	rec.refs -= 1
	if rec.refs <= 0 {
		text.sprite_destroy(&rec.sprite)
		free(rec, rec.alloc)
	}
}

// ---------------------------------------------------------------------------------------
// Builder: one candidate generation under construction.
// ---------------------------------------------------------------------------------------

Builder :: struct {
	v:             ^View,
	allocator:     runtime.Allocator,
	in_:           ^Prepare_Input,
	scene:         ^Scene,
	frame:         ^Frame,
	pj:            Projection,
	conv:          Conv,
	dash:          [dynamic]f64,
	route:         [dynamic][2]f64,
	arrow:         [dynamic]dg.Eval_Cmd,
	es:            dg.Eval_Scratch,
	hard_lines:    [dynamic]string,
	vis_lines:     [dynamic]string,
	eff:           gpu.Rect, // host clip ∩ canvas ∩ target, logical
	target:        paths.Target,
	scale:         [2]f64, // device pixels per logical point
	family:        string,
	sidecar:       ^Sidecar,
	overlay:       ^Overlay,
	selected:      map[string]struct{},
	label_bytes:   int,
	shaped_bytes:  u64,
	new_keys:      [dynamic]string, // cache keys inserted by this build (for rollback)
	touched:       [dynamic]Touch, // cache hits whose `used` was raised (restored on rollback)
	hits:          u64, // counters published only together with the generation
	made:          u64,
	paths_built:   u64,
}

// A pre-existing cache entry whose `used` stamp this candidate raised.
Touch :: struct {
	rec:  ^Sprite_Rec,
	prev: u64,
}

// Half-open overlap; the zero rectangle when it is empty.
rect_intersect :: proc(a, b: gpu.Rect) -> gpu.Rect {
	r, _ := ui.area_intersect(a, b)
	return r
}

rect_empty :: proc(r: gpu.Rect) -> bool {
	return !(r.width > 0) || !(r.height > 0)
}

rect_from_corners :: proc(a, b: paths.Point) -> gpu.Rect {
	return gpu.Rect{min(a.x, b.x), min(a.y, b.y), abs(b.x - a.x), abs(b.y - a.y)}
}

@(private)
retained_total :: proc(v: ^View) -> u64 {
	total := v.cache_bytes
	if v.scene != nil {total += v.scene.bytes}
	if v.current != nil {total += v.current.bytes}
	for f in v.retired {
		total += f.bytes
	}
	return total
}

// Checked u64 sum and product; they mirror `checkedAdd` and `mulOk` in Paint.lean.
@(private)
checked_add :: proc "contextless" (a, b: u64) -> (u64, bool) {
	if a > max(u64) - b {return 0, false}
	return a + b, true
}

@(private)
checked_mul :: proc "contextless" (a, b: u64) -> (u64, bool) {
	if b != 0 && a > max(u64) / b {return 0, false}
	return a * b, true
}

// Everything retained if the candidate were published now: the cache, the published
// scene (plus the candidate scene while both are live), every generation, and the bytes
// charged to the candidate so far, with overflow treated as over budget.
@(private)
candidate_total :: proc(b: ^Builder, extra: u64) -> (u64, bool) {
	total := retained_total(b.v)
	ok: bool
	if b.scene != nil && b.scene != b.v.scene {
		if total, ok = checked_add(total, b.scene.bytes); !ok {return 0, false}
	}
	if total, ok = checked_add(total, b.frame.bytes); !ok {return 0, false}
	return checked_add(total, extra)
}

@(private)
charge :: proc(b: ^Builder, bytes: u64) -> Error {
	nb, ok := checked_add(b.frame.bytes, bytes)
	if !ok {return .Limit}
	b.frame.bytes = nb
	total, tok := candidate_total(b, 0)
	if !tok || total > b.v.limits.retained_bytes {return .Limit}
	return .None
}

@(private)
check_scratch :: proc(b: ^Builder) -> Error {
	used := u64(cap(b.conv.cmds)) * size_of(paths.Command) + u64(cap(b.dash)) * 8 + u64(cap(b.route)) * 16 + u64(cap(b.arrow)) * size_of(dg.Eval_Cmd)
	if used > b.v.limits.scratch_bytes {return .Limit}
	return .None
}

@(private)
push_span :: proc(b: ^Builder, kind: Op_Kind, first: int) -> Error {
	f := b.frame
	n := len(f.spans)
	if n > 0 && f.spans[n - 1].kind == kind {
		f.spans[n - 1].count += 1
		return .None
	}
	if n >= b.v.limits.spans {return .Limit}
	if _, aerr := append(&f.spans, Span{kind, first, 1}); aerr != nil {return .Allocation}
	return .None
}

@(private)
push_quad :: proc(b: ^Builder, bounds: gpu.Rect, color: Rgba) -> Error {
	if rect_empty(b.eff) || !(color[3] > 0) {return .None}
	f := b.frame
	if _, aerr := append(&f.quads, gpu.Quad{bounds = bounds, clip = b.eff, rgba = color}); aerr != nil {return .Allocation}
	if e := charge(b, size_of(gpu.Quad)); e != .None {return e}
	return push_span(b, .Quads, len(f.quads) - 1)
}

// Prepares the commands currently in `b.conv` with `style` and records the draw.
@(private)
finish_path :: proc(b: ^Builder, style: paths.Style, color: Rgba, clip: gpu.Rect) -> Error {
	if b.conv.err != .None {return b.conv.err}
	if b.conv.segments == 0 || !(color[3] > 0) || rect_empty(clip) {return .None}
	if e := check_scratch(b); e != .None {return e}
	a := b.allocator
	pr := new(paths.Prepared, a)
	if pr == nil {return .Allocation}
	if perr := paths.prepare(b.v.path_painter, b.target, b.conv.cmds[:], style, pr, a); perr != .None {
		free(pr, a)
		return to_error_paths(perr)
	}
	f := b.frame
	if _, aerr := append(&f.prepared, pr); aerr != nil {
		paths.prepared_destroy(pr)
		free(pr, a)
		return .Allocation
	}
	if _, aerr := append(&f.draws, paths.Draw{prepared = pr, clip = clip, color = color}); aerr != nil {
		return .Allocation
	}
	b.paths_built += 1
	bytes: u64
	if pr.edge_count > 0 {
		bytes = u64(pr.edge_count) * 16 + u64(pr.band_count + 1) * 4 + u64(pr.ref_count) * 4
	}
	if e := charge(b, bytes + size_of(paths.Draw) + 8); e != .None {return e}
	return push_span(b, .Paths, len(f.draws) - 1)
}

@(private)
fill_path :: proc(b: ^Builder, rule: paths.Fill_Rule, color: Rgba) -> Error {
	return finish_path(b, paths.fill_style(rule), color, b.eff)
}

@(private)
stroke_path :: proc(b: ^Builder, style: paths.Stroke_Style, color: Rgba, clip: gpu.Rect) -> Error {
	return finish_path(b, style, color, clip)
}

// ---------------------------------------------------------------------------------------
// Grid.
// ---------------------------------------------------------------------------------------

@(private)
build_grid :: proc(b: ^Builder) -> Error {
	zoom := b.pj.zoom
	left, top, right, bottom := dg.camera_visible_world_rect(b.in_.camera, b.in_.size.x, b.in_.size.y)
	if !(dg.is_finite(left) && dg.is_finite(top) && dg.is_finite(right) && dg.is_finite(bottom)) {return .Bad_Input}
	// The logical step is 8 points at least; doubling is bounded by the finite zoom floor.
	step := 20.0
	for step * zoom < 8.0 {
		step *= 2.0
		if !dg.is_finite(step) {return .Bad_Input}
	}
	x0 := math.ceil(left / step)
	y0 := math.ceil(top / step)
	x1 := math.floor(right / step)
	y1 := math.floor(bottom / step)
	if x1 < x0 || y1 < y0 {return .None}
	nx := x1 - x0 + 1
	ny := y1 - y0 + 1
	if !(nx >= 1) || !(ny >= 1) || nx > f64(b.v.limits.grid_dots) || ny > f64(b.v.limits.grid_dots) {return .Limit}
	cx, cy := int(nx), int(ny) // each already bounded by grid_dots
	// Guard of `mulOk` (a <= cap / b) before the product is used as a count.
	if cy != 0 && u64(cx) > u64(b.v.limits.grid_dots) / u64(cy) {return .Limit}
	color := hsl_to_rgba({0, 0, 0.5}, 0.35)
	ix0, iy0 := i64(x0), i64(y0)
	for i in 0 ..< cx {
		for j in 0 ..< cy {
			wx := f64(ix0 + i64(i)) * step
			wy := f64(iy0 + i64(j)) * step
			p := project(&b.pj, wx, wy)
			if e := push_quad(b, gpu.Rect{p.x, p.y, 1, 1}, color); e != .None {return e}
		}
	}
	return .None
}

// ---------------------------------------------------------------------------------------
// Elements.
// ---------------------------------------------------------------------------------------

BLUE :: proc(a: f64) -> Rgba {return hsl_to_rgba(BLUE_HSL, a)}
ORANGE :: proc(a: f64) -> Rgba {return hsl_to_rgba(ORANGE_HSL, a)}

@(private)
eval_element :: proc(b: ^Builder, el: ^dg.Element, shape: ^dg.Evaluated_Shape) -> (def: ^dg.Shape_Def, e: Error) {
	def = dg.catalog_get(b.in_.catalog, el.shape)
	st: dg.Status
	if def == nil {
		st = dg.fallback_shape(el, shape, b.allocator, .Full)
	} else {
		st = dg.evaluate_shape(def, el, &b.es, shape, b.allocator, .Full)
	}
	b.v.stats.evaluations += 1
	if st != .Ok {return def, .Allocation}
	return def, .None
}

@(private)
build_element :: proc(b: ^Builder, el: ^dg.Element) -> Error {
	doc := b.in_.doc
	shape: dg.Evaluated_Shape
	def, ee := eval_element(b, el, &shape)
	if ee != .None {return ee}
	defer dg.evaluated_shape_destroy(&shape)

	defaults: Maybe(dg.Visual_Style)
	if def != nil {defaults = def.style_defaults}
	sw := dg.resolved_stroke_width(doc, defaults, el.class, el.style)
	if !dg.is_finite(sw) {return .Bad_Input}
	fields := resolve_fields(doc, b.sidecar, el.shape, def != nil, el.class, el.id, false)
	opacity := opacity_of(&fields)
	if !dg.is_finite(opacity) {return .Bad_Input}
	zoom := b.pj.zoom

	fill_base: Rgba
	has_fill := false
	if s, ok := fields.fill.?; ok {
		fill_base, has_fill = parse_hex_color(s, opacity)
	}
	stroke_color := hsl_to_rgba(GRAY_15_HSL, clamp(opacity, 0.0, 1.0))
	if s, ok := fields.stroke.?; ok {
		if c, cok := parse_hex_color(s, opacity); cok {stroke_color = c}
	}
	width_pt := sw * zoom
	n_paths := min(len(shape.paths), len(shape.local_paths))
	for i in 0 ..< n_paths {
		wp := &shape.paths[i]
		lp := &shape.local_paths[i]
		fill_color: Rgba
		do_fill := false
		if has_fill {
			fill_color, do_fill = shade_fill_color(fill_base, wp.fill)
		}
		do_stroke := wp.stroke && width_pt > 0
		if !do_fill && !do_stroke {continue}
		conv_reset(&b.conv)
		conv_local(&b.conv, &b.pj, el, lp.cmds[:])
		if do_fill {
			if e := fill_path(b, .Even_Odd, fill_color); e != .None {return e}
		}
		if do_stroke {
			phase, dok := resolve_dash(&fields, shape.missing_shape, zoom, &b.dash)
			if !dok {return .Allocation}
			st := stroke_style_of(&fields, width_pt, b.dash[:], phase)
			if e := stroke_path(b, st, stroke_color, b.eff); e != .None {return e}
		}
	}
	if b.conv.err != .None {return b.conv.err}

	font_world := 14.0
	if fs, ok := fields.font_size.?; ok {font_world = fs}
	for &tr in shape.text_rects {
		str: string
		have := false
		if overlay := b.overlay; overlay != nil {
			if ed, ok := overlay.editing_label.?; ok && ed.id == el.id {
				str = ed.text
				have = true
			}
		}
		if !have {
			str, have = sidecar_element_label(b.sidecar, el.id, tr.slot)
		}
		if !have {continue}
		pa := project(&b.pj, tr.aabb.min_x, tr.aabb.min_y)
		pb := project(&b.pj, tr.aabb.max_x, tr.aabb.max_y)
		if e := draw_label(b, str, rect_from_corners(pa, pb), font_world * zoom); e != .None {return e}
	}
	if shape.missing_shape {
		pa := project(&b.pj, el.x, el.y)
		pb := project(&b.pj, el.x + el.w, el.y + el.h)
		if e := draw_label(b, el.shape, rect_from_corners(pa, pb), 12.0 * zoom); e != .None {return e}
	}

	if _, sel := b.selected[el.id]; sel {
		if e := build_selection(b, el, &shape); e != .None {return e}
	}
	return build_ports(b, el, &shape, def != nil)
}

@(private)
build_selection :: proc(b: ^Builder, el: ^dg.Element, shape: ^dg.Evaluated_Shape) -> Error {
	hs := dg.selection_handles_world(el, b.pj.zoom)
	// Outline through the corner handles 0, 2, 4, 6, closed, one point wide.
	corners: [4]paths.Point
	for k in 0 ..< 4 {
		h := hs.resize[2 * k]
		corners[k] = project(&b.pj, h.x, h.y)
	}
	conv_reset(&b.conv)
	conv_polyline(&b.conv, corners[:], true)
	if e := stroke_path(b, paths.stroke_style(1.0), BLUE(1.0), b.eff); e != .None {return e}
	if len(b.selected) == 1 {
		for &h in shape.handles {
			p := project(&b.pj, h.world_x, h.world_y)
			r := DIAMOND_RADIUS_PT
			d := [4]paths.Point{{p.x, p.y - r}, {p.x + r, p.y}, {p.x, p.y + r}, {p.x - r, p.y}}
			conv_reset(&b.conv)
			conv_polyline(&b.conv, d[:], true)
			if e := fill_path(b, .Nonzero, ORANGE(1.0)); e != .None {return e}
		}
	}
	square :: proc(bld: ^Builder, wx, wy: f64) -> Error {
		c := project(&bld.pj, wx, wy)
		return push_quad(bld, gpu.Rect{c.x - HANDLE_HALF_PT, c.y - HANDLE_HALF_PT, HANDLE_SIZE_PT, HANDLE_SIZE_PT}, BLUE(1.0))
	}
	for hp in hs.resize {
		if e := square(b, hp.x, hp.y); e != .None {return e}
	}
	return square(b, hs.rotate.x, hs.rotate.y)
}

@(private)
build_ports :: proc(b: ^Builder, el: ^dg.Element, shape: ^dg.Evaluated_Shape, has_def: bool) -> Error {
	if !has_def || b.overlay == nil {return .None}
	show_all := false
	if id, ok := b.overlay.show_ports_for.?; ok && id == el.id {show_all = true}
	hover_port: string
	hover_here := false
	if hp, ok := b.overlay.hovered_port.?; ok && hp.element == el.id {
		hover_here = true
		hover_port = hp.port
	}
	if !show_all && !hover_here {return .None}
	for &port in shape.ports {
		hovered := hover_here && port.id == hover_port
		if !hovered && !show_all {continue}
		p := project(&b.pj, port.world_x, port.world_y)
		ring: [PORT_RING_SEGMENTS + 1]paths.Point
		for i in 0 ..= PORT_RING_SEGMENTS {
			ang := math.TAU * f64(i) / f64(PORT_RING_SEGMENTS)
			ring[i] = paths.Point{p.x + math.cos(ang) * PORT_RING_RADIUS_PT, p.y + math.sin(ang) * PORT_RING_RADIUS_PT}
		}
		conv_reset(&b.conv)
		conv_polyline(&b.conv, ring[:], false)
		color := ORANGE(1.0) if hovered else BLUE(1.0)
		if e := stroke_path(b, paths.stroke_style(PORT_RING_WIDTH_PT), color, b.eff); e != .None {return e}
	}
	return .None
}

// ---------------------------------------------------------------------------------------
// Connectors.
// ---------------------------------------------------------------------------------------

@(private)
build_connector :: proc(b: ^Builder, conn: ^dg.Connector) -> Error {
	doc := b.in_.doc
	need := dg.route_capacity(conn)
	if resize(&b.route, need) != nil {return .Allocation}
	routed, st := dg.route_connector(doc, b.in_.catalog, conn, nil, &b.es, b.route[:])
	if st != .Ok {return .Geometry}
	if routed.count < 1 || routed.count > need {return .Geometry}
	pts := b.route[:routed.count]

	sw := dg.resolved_stroke_width(doc, nil, conn.class, conn.style)
	if !dg.is_finite(sw) {return .Bad_Input}
	fields := resolve_fields(doc, b.sidecar, "", false, conn.class, conn.id, true)
	opacity := opacity_of(&fields)
	if !dg.is_finite(opacity) {return .Bad_Input}
	zoom := b.pj.zoom
	color := hsl_to_rgba(GRAY_15_HSL, 1.0)
	if s, ok := fields.stroke.?; ok {
		if c, cok := parse_hex_color(s, opacity); cok {color = c}
	}
	width_pt := sw * zoom

	label, has_label := sidecar_connector_label(b.sidecar, conn.id)
	// lifetime: this local list owns one reference per prepared sprite until
	// draw_label_line takes it, or cleanup releases it.
	sprites: [dynamic]^Sprite_Rec
	sprites.allocator = b.allocator
	defer {
		for rec in sprites {rec_release(rec)}
		delete(sprites)
	}
	gap, label_bounds: gpu.Rect
	label_size: f64
	if has_label {
		p := project(&b.pj, routed.label_pos.x, routed.label_pos.y)
		box := LABEL_BOX_PT
		font_world := 14.0
		if fs, fok := fields.font_size.?; fok {font_world = fs}
		label_size = max(font_world * zoom, 1)
		label_bounds = {p.x - box.x / 2, p.y - box.y / 2, box.x, box.y}
		if e := label_lines(b, label, label_bounds, font_world * zoom); e != .None {return e}
		if err := resize(&sprites, len(b.vis_lines)); err != nil {return .Allocation}
		width: f64
		rgba := hsl_to_rgba(GRAY_15_HSL, 1.0)
		for line, i in b.vis_lines {
			if line == "" {continue}
			rec, e := sprite_acquire(b, line, label_size, rgba)
			if e != .None {return e}
			sprites[i] = rec
			width = max(width, rec.metrics.advance - rec.metrics.trailing_whitespace)
		}
		if width > 0 && width_pt > 0 && routed.count >= 2 {
			width = min(width, box.x)
			height := min(1.2 * label_size * f64(len(sprites)), box.y)
			gap = {p.x - width / 2 - 3, p.y - height / 2 - 3, width + 6, height + 6}
			if fits, dir := label_gap_fits(b, pts, gap); !fits {
				gap = {}
				if abs(dir.x) >= abs(dir.y) {label_bounds.y -= height / 2 + 3}
				else {label_bounds.x += width / 2 + 3}
			}
		}
	}
	if width_pt > 0 && routed.count >= 2 {
		phase, dok := resolve_dash(&fields, false, zoom, &b.dash)
		if !dok {return .Allocation}
		stl := stroke_style_of(&fields, width_pt, b.dash[:], phase)
		if e := stroke_connector(b, pts, gap, stl, color); e != .None {return e}
	}
	if len(sprites) > 0 {
		clip := rect_intersect(b.eff, label_bounds)
		line_h := 1.2 * label_size
		y0 := label_bounds.y + (label_bounds.height - line_h * f64(len(sprites))) / 2
		cx := label_bounds.x + label_bounds.width / 2
		for &rec, i in sprites {
			if rec == nil {continue}
			item := rec
			rec = nil
			if e := draw_label_line(b, item, cx, y0 + line_h * f64(i), line_h, clip); e != .None {return e}
		}
	}

	Head :: struct {
		kind: Maybe(dg.Arrowhead_Kind),
		tip:  [2]f64,
		dir:  [2]f64,
	}
	heads := [2]Head{{conn.heads.start, pts[0], routed.start_dir}, {conn.heads.end, pts[len(pts) - 1], routed.end_dir}}
	for h in heads {
		kind, has := h.kind.?
		if !has || kind == .None {continue}
		capn := dg.arrow_capacity(kind)
		if resize(&b.arrow, capn) != nil {return .Allocation}
		res, hst := dg.arrowhead_geometry(kind, h.tip, h.dir, sw, b.arrow[:])
		if hst != .Ok {return .Geometry}
		if !res.present || res.count == 0 {continue}
		if !res.filled && !(width_pt > 0) {continue} // an open head with no stroke paints nothing
		conv_reset(&b.conv)
		conv_world(&b.conv, &b.pj, b.arrow[:res.count])
		if res.filled {
			if e := fill_path(b, .Nonzero, color); e != .None {return e}
		} else if width_pt > 0 {
			stl := stroke_style_of(&fields, width_pt, nil, 0)
			if e := stroke_path(b, stl, color, b.eff); e != .None {return e}
		}
	}
	return .None
}

// ---------------------------------------------------------------------------------------
// Previews and overlays after all committed items.
// ---------------------------------------------------------------------------------------

@(private)
build_previews :: proc(b: ^Builder) -> Error {
	ov := b.overlay
	if ov == nil {return .None}
	// Every preview input is finite before any evaluation, including pathless shapes, so a
	// NaN or infinite preview can never reach projection, labels or a published frame.
	for &pe in ov.preview_elements {
		el := &pe.element
		if !(dg.is_finite(el.x) && dg.is_finite(el.y) && dg.is_finite(el.w) && dg.is_finite(el.h) && dg.is_finite(el.rot)) {return .Bad_Input}
	}
	if mq, ok := ov.marquee_world.?; ok {
		if !(dg.is_finite(mq.min_x) && dg.is_finite(mq.min_y) && dg.is_finite(mq.max_x) && dg.is_finite(mq.max_y)) {return .Bad_Input}
	}
	if pc, ok := ov.preview_connector.?; ok {
		if !(dg.is_finite(pc.from.x) && dg.is_finite(pc.from.y) && dg.is_finite(pc.to.x) && dg.is_finite(pc.to.y)) {return .Bad_Input}
	}
	for &pe in ov.preview_elements {
		el := &pe.element
		shape: dg.Evaluated_Shape
		_, ee := eval_element(b, el, &shape)
		if ee != .None {return ee}
		defer dg.evaluated_shape_destroy(&shape)
		n_paths := min(len(shape.paths), len(shape.local_paths))
		for i in 0 ..< n_paths {
			wp := &shape.paths[i]
			lp := &shape.local_paths[i]
			do_fill := wp.fill != .None
			if !do_fill && !wp.stroke {continue}
			conv_reset(&b.conv)
			conv_local(&b.conv, &b.pj, el, lp.cmds[:])
			if do_fill {
				if e := fill_path(b, .Even_Odd, BLUE(0.2)); e != .None {return e}
			}
			if wp.stroke {
				if e := stroke_path(b, paths.stroke_style(1.0), BLUE(0.7), b.eff); e != .None {return e}
			}
		}
		if b.conv.err != .None {return b.conv.err}
	}
	dash_4_3 := [2]f64{4, 3}
	if mq, ok := ov.marquee_world.?; ok {
		a := project(&b.pj, mq.min_x, mq.min_y)
		c := project(&b.pj, mq.max_x, mq.max_y)
		pts := [4]paths.Point{a, {c.x, a.y}, c, {a.x, c.y}}
		conv_reset(&b.conv)
		conv_polyline(&b.conv, pts[:], true)
		stl := paths.stroke_style(1.0)
		stl.dash = dash_4_3[:]
		if e := stroke_path(b, stl, BLUE(1.0), b.eff); e != .None {return e}
	}
	if pc, ok := ov.preview_connector.?; ok {
		from := project(&b.pj, pc.from.x, pc.from.y)
		mid := project(&b.pj, pc.to.x, pc.from.y)
		to := project(&b.pj, pc.to.x, pc.to.y)
		conv_reset(&b.conv)
		if pc.routing == .Orthogonal {
			pts := [3]paths.Point{from, mid, to}
			conv_polyline(&b.conv, pts[:], false)
		} else {
			pts := [2]paths.Point{from, to}
			conv_polyline(&b.conv, pts[:], false)
		}
		stl := paths.stroke_style(1.0)
		stl.dash = dash_4_3[:]
		if e := stroke_path(b, stl, BLUE(1.0), b.eff); e != .None {return e}
	}
	return .None
}

// ---------------------------------------------------------------------------------------
// The whole candidate.
// ---------------------------------------------------------------------------------------

@(private)
builder_destroy :: proc(b: ^Builder) {
	delete(b.conv.cmds)
	delete(b.dash)
	delete(b.route)
	delete(b.arrow)
	delete(b.hard_lines)
	delete(b.vis_lines)
	delete(b.selected)
	delete(b.new_keys)
	delete(b.touched)
	dg.eval_scratch_destroy(&b.es)
}

// Builds the candidate generation for `scene`. On any error the candidate and every new
// cache entry are released and the view is untouched.
frame_build :: proc(v: ^View, scene: ^Scene, in_: ^Prepare_Input, key: Frame_Key) -> (frame: ^Frame, err: Error) {
	a := v.allocator
	frame = new(Frame, a)
	if frame == nil {return nil, .Allocation}
	frame.allocator = a
	frame.key = key
	frame.generation = v.generation + 1
	frame.target = in_.target
	frame.device = device_of(v.renderer)
	frame.quads = make([dynamic]gpu.Quad, 0, 0, a)
	frame.prepared = make([dynamic]^paths.Prepared, 0, 0, a)
	frame.draws = make([dynamic]paths.Draw, 0, 0, a)
	frame.sprites = make([dynamic]Sprite_Op, 0, 0, a)
	frame.spans = make([dynamic]Span, 0, 0, a)

	b: Builder
	b.v = v
	b.allocator = a
	b.in_ = in_
	b.scene = scene
	b.frame = frame
	b.sidecar = &scene.sidecar
	b.overlay = in_.overlay
	b.family = scene.sidecar.font_family
	b.target = in_.target
	b.pj = Projection{in_.origin, in_.camera, dg.camera_zoom_f64(in_.camera)}
	b.conv.cmds = make([dynamic]paths.Command, 0, 64, a)
	b.conv.limit = v.limits.commands
	b.conv.arc_limit = v.limits.arc_segments
	b.dash = make([dynamic]f64, 0, 8, a)
	b.route = make([dynamic][2]f64, 0, 8, a)
	b.arrow = make([dynamic]dg.Eval_Cmd, 0, 20, a)
	b.hard_lines = make([dynamic]string, 0, 4, a)
	b.vis_lines = make([dynamic]string, 0, 4, a)
	b.new_keys = make([dynamic]string, 0, 0, a)
	b.touched = make([dynamic]Touch, 0, 0, a)
	b.selected = make(map[string]struct{}, a)
	dg.eval_scratch_init(&b.es, a)
	defer builder_destroy(&b)

	sx := f64(in_.target.pixels.x) / in_.target.logical.x
	sy := f64(in_.target.pixels.y) / in_.target.logical.y
	b.conv.max_scale = max(sx, sy)
	if s, ok := text.scale_for_target(in_.target.logical.x, in_.target.logical.y, in_.target.pixels.x, in_.target.pixels.y); ok {
		b.scale = s
	} else {
		err = .Bad_Input
	}

	if err == .None && b.overlay != nil {
		for id in b.overlay.selected_ids {
			if map_insert(&b.selected, id, struct{}{}) == nil {
				err = .Allocation
				break
			}
		}
	}
	if err == .None {
		err = frame_fill(&b)
	}
	if err != .None {
		builder_rollback(&b)
		frame_destroy(frame)
		return nil, err
	}
	v.stats.shaped_bytes += b.shaped_bytes
	v.stats.sprite_hits += b.hits
	v.stats.sprites_made += b.made
	v.stats.paths_built += b.paths_built
	return frame, .None
}

@(private)
frame_fill :: proc(b: ^Builder) -> Error {
	in_ := b.in_
	// The candidate budget holds even when nothing is drawn (empty scene, empty clip or
	// everything off-screen): cache + published scene + candidate scene + generations.
	if total, tok := candidate_total(b, 0); !tok || total > b.v.limits.retained_bytes {return .Limit}
	// Effective clip: target ∩ host clip ∩ canvas.
	target_rect := gpu.Rect{0, 0, in_.target.logical.x, in_.target.logical.y}
	canvas := gpu.Rect{in_.origin.x, in_.origin.y, in_.size.x, in_.size.y}
	b.eff = rect_intersect(rect_intersect(target_rect, in_.clip), canvas)
	if rect_empty(b.eff) {return .None}

	if e := build_grid(b); e != .None {return e}

	left, top, right, bottom := dg.camera_visible_world_rect(in_.camera, in_.size.x, in_.size.y)
	pad := SCREEN_PAD_PT / b.pj.zoom
	query := dg.rect_expand(dg.rect_from_xywh(left, top, right - left, bottom - top), pad)
	handles, qerr := scene_query(b.scene, query)
	if qerr != .None {return qerr}
	if len(handles) > b.v.limits.items {return .Limit}
	doc := in_.doc
	for h in handles {
		ref := b.scene.slots[h]
		if ref.connector {
			if ref.index >= len(doc.connectors) {return .Stale}
			if e := build_connector(b, &doc.connectors[ref.index]); e != .None {return e}
		} else {
			if ref.index >= len(doc.elements) {return .Stale}
			if e := build_element(b, &doc.elements[ref.index]); e != .None {return e}
		}
		b.frame.items += 1
	}
	if e := build_previews(b); e != .None {return e}

	// Whole ordered path array at once so text cannot reset the work budget.
	if perr := paths.validate_draws(b.v.path_painter, b.target, b.frame.draws[:]); perr != .None {
		return to_error_paths(perr)
	}
	return validate_frame(b.v, b.frame)
}

@(private)
builder_rollback :: proc(b: ^Builder) {
	for key in b.new_keys {
		dk, dv := delete_key(&b.v.cache, key)
		if dv != nil {
			b.v.cache_bytes -= dv.bytes
			rec_release(dv)
			delete(dk, b.allocator)
		}
	}
	clear(&b.new_keys)
	// Pre-existing entries this candidate touched get their stamp back.
	for t in b.touched {
		t.rec.used = t.prev
	}
	clear(&b.touched)
}
