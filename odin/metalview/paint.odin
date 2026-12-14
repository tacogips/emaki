#+build darwin
package metalview

// Decoration geometry and painting (style_docs/design.md invariants 3 and 4).
//
// Colors never change layout: every rectangle here is measured from the very text.Line a
// row was shaped and rasterized from, through the row's Display_Map (interior mark bytes
// floor, collapsed spans measure zero). Nothing estimates x from byte counts.
//
// Staging and commit follow prepare: the overlay and the gutter marker labels are built
// into staged storage before ui.commit_frame and swapped at publication, so a failure
// leaves the previous frame's overlay, labels and draws untouched.
//
// Paint order (one Metal pass, see encode_interleaved):
//   surface -> gutter fills and bars, line backgrounds -> selection -> mark backgrounds ->
//   caret -> glyph sprites (rows, line numbers, marker labels) -> underline, strike and
//   composition strips.
// Backgrounds are spliced around the adapter's projected scene quads. The adapter slice is
// reshaped by apply_caret_shape first, so a decoration whose color and width match the
// caret never becomes the Vim caret.

import "base:runtime"
import "core:slice"
import "core:strings"
import "../decor"
import "../document"
import "../editor"
import metal "../../vendor/gekko/metal"
import text "../../vendor/gekko/text"
import ui "../../vendor/gekko/ui"
import MTL "vendor:darwin/Metal"

OVERLAY_MAX_QUADS :: 1 << 16 // per overlay list
COMPOSITION_THICKNESS :: f32(2)
MARKER_INSET :: f32(3)

// Committed decoration quads in target points, already clipped to their band, the content
// or gutter rectangle, the root and the target.
Overlay :: struct {
	gutter: [dynamic]metal.Quad, // gutter fills and bars (before the scene's selection)
	lines:  [dynamic]metal.Quad, // line backgrounds (after the surface, before selection)
	marks:  [dynamic]metal.Quad, // mark backgrounds (after selection, before the caret)
	fg:     [dynamic]metal.Quad, // underlines, strikes and composition (after glyphs)
}

overlay_init :: proc(o: ^Overlay, allocator: runtime.Allocator) {
	o.gutter = make([dynamic]metal.Quad, 0, 0, allocator)
	o.lines = make([dynamic]metal.Quad, 0, 0, allocator)
	o.marks = make([dynamic]metal.Quad, 0, 0, allocator)
	o.fg = make([dynamic]metal.Quad, 0, 0, allocator)
}

overlay_destroy :: proc(o: ^Overlay) {
	delete(o.gutter)
	delete(o.lines)
	delete(o.marks)
	delete(o.fg)
	o^ = {}
}

overlay_clear :: proc(o: ^Overlay) {
	clear(&o.gutter)
	clear(&o.lines)
	clear(&o.marks)
	clear(&o.fg)
}

// Quads that precede the glyph sprites.
@(private)
overlay_bg_count :: proc(o: ^Overlay) -> int {
	return len(o.gutter) + len(o.lines) + len(o.marks)
}

// Committed overlay inspection for tests and hosts: backgrounds before text, foreground
// strips after it.
overlay_quads :: proc(v: ^View) -> (gutter, lines, marks, fg: []metal.Quad) {
	if v == nil || !v.ready {
		return
	}
	return v.ov.gutter[:], v.ov.lines[:], v.ov.marks[:], v.ov.fg[:]
}

// A shaped gutter marker label with its own sprite (separate from line numbers).
Marker_Label :: struct {
	allocator: runtime.Allocator,
	row:       uint,
	str:       string, // owned
	color:     [4]f32,
	font_gen:  u64,
	size:      f64,
	scale:     [2]f64,
	device:    rawptr,
	line:      text.Line,
	sprite:    text.Sprite,
	mark:      u64, // prepare serial that kept it
}

@(private)
marker_bytes_of :: proc(m: ^Marker_Label) -> int {
	return len(m.str) + line_bytes(&m.line) + sprite_bytes(&m.sprite)
}

@(private)
marker_destroy :: proc(m: ^Marker_Label) {
	if m == nil {
		return
	}
	a := m.allocator
	text.sprite_destroy(&m.sprite)
	text.line_destroy(&m.line)
	if len(m.str) > 0 {
		delete(m.str, a)
	}
	free(m, a)
}

// Number of committed marker labels (tests).
marker_count :: proc(v: ^View) -> int {
	if v == nil {
		return 0
	}
	return len(v.markers)
}

// Destroys what this attempt created for overlays and labels.
@(private)
paint_rollback :: proc(v: ^View) {
	for m in v.fresh_markers {
		marker_destroy(m)
	}
	clear(&v.fresh_markers)
	clear(&v.stage_markers)
	v.stage_marker_bytes = 0
	overlay_clear(&v.ov_next)
}

// Promotes the staged overlay and labels. Cannot fail: called after the scene commit,
// after the draw list was cleared (no sprite borrow outlives an eviction).
@(private)
paint_publish :: proc(v: ^View, serial: u64) {
	for m in v.stage_markers {
		m.mark = serial
	}
	for m in v.markers {
		if m.mark != serial {
			marker_destroy(m)
		}
	}
	v.markers, v.stage_markers = v.stage_markers, v.markers
	clear(&v.stage_markers)
	clear(&v.fresh_markers)
	v.marker_bytes = v.stage_marker_bytes
	v.stage_marker_bytes = 0
	v.ov, v.ov_next = v.ov_next, v.ov
	overlay_clear(&v.ov_next)
}

// ---- geometry ----------------------------------------------------------------------------

@(private)
emit_rect :: proc(dst: ^[dynamic]metal.Quad, r, clip: ui.Rect, rgba: [4]f32) -> Error {
	if !(rgba[3] > 0) || !rgba_valid(rgba) || !ui.rect_valid(r) {
		return .None
	}
	ir, ok := rect_intersect(r, clip)
	if !ok {
		return .None
	}
	if len(dst) >= OVERLAY_MAX_QUADS {
		return .Over_Budget
	}
	b := metal.Rect{f64(ir.left), f64(ir.top), f64(ir.width), f64(ir.height)}
	if _, e := append(dst, metal.Quad{bounds = b, clip = b, rgba = rgba}); e != nil {
		return .Allocation
	}
	return .None
}

// x of display byte `d` on the row's shaped line, in points from the pen origin.
@(private)
display_x :: proc(v: ^View, e: ^Row_Entry, d: int) -> (x: f32, err: Error) {
	c, cerr := text.caret_at(&e.line, d, .Primary)
	if cerr != .None || !text.finite(c.x) || abs(c.x) > f64(max(f32)) {
		v.last_text = cerr
		return 0, .Text
	}
	return f32(c.x), .None
}

// A resolved strip run: the winning underline and strike over row bytes ending at `to`.
Strip_Run :: struct {
	on:     bool,
	to:     uint,
	x0, x1: f32,
	u:      Maybe(decor.Underline),
	sc:     Maybe(decor.Rgba),
}

@(private)
strip_flush :: proc(o: ^Overlay, e: ^Row_Entry, run: ^Strip_Run, c, rclip: ui.Rect, top, h: f32, base_y: f64) -> Error {
	defer run.on = false
	if !run.on || !(run.x1 - run.x0 > 0) {
		return .None
	}
	w := run.x1 - run.x0
	// Explicit zero thickness draws nothing; transparent colors draw nothing (emit_rect).
	if u, has := run.u.?; has && u.thickness > 0 {
		t := f32(u.thickness)
		y := min(f32(base_y) + 1, top + h - t)
		if err := emit_rect(&o.fg, ui.Rect{c.left + run.x0, y, w, t}, rclip, u.color); err != .None {
			return err
		}
	}
	if sc, has := run.sc.?; has {
		y := f32(base_y - e.line.metrics.ascent * 0.35) - 0.5
		if err := emit_rect(&o.fg, ui.Rect{c.left + run.x0, y, w, 1}, rclip, sc); err != .None {
			return err
		}
	}
	return .None
}

// Underlines and strikes of one row: partitions the row at the actual endpoints of the marks
// that carry either, resolves the last present underline and strike per interval (an
// explicit transparent or zero-thickness value still wins), merges equal neighbours and
// clips every strip to row band intersect content so a tight row never bleeds.
@(private)
stage_strips :: proc(
	v: ^View,
	o: ^Overlay,
	e: ^Row_Entry,
	s: ^Syntax,
	i: int,
	rs, re: uint,
	c, rclip: ui.Rect,
	r_ok: bool,
	top, h: f32,
	base_y: f64,
) -> Error {
	if !r_ok {
		return .None
	}
	pts := make([dynamic]uint, 0, 8, v.allocator)
	defer delete(pts)
	k0, k1 := s.row_start[i], s.row_start[i + 1]
	for k in k0 ..< k1 {
		mk := s.marks[s.row_idx[k]]
		if mk.from == mk.to || (mk.underline == nil && mk.strike == nil) {
			continue
		}
		lo, hi := max(mk.from, rs), min(mk.to, re)
		if lo >= hi {
			continue
		}
		if _, ae := append(&pts, lo - rs, hi - rs); ae != nil {
			return .Allocation
		}
	}
	if len(pts) < 2 {
		return .None
	}
	slice.sort(pts[:])
	n := 0
	for j in 0 ..< len(pts) {
		if n == 0 || pts[j] != pts[n - 1] {
			pts[n] = pts[j]
			n += 1
		}
	}
	run: Strip_Run
	for j in 0 ..< n - 1 {
		p, q := pts[j], pts[j + 1]
		u: Maybe(decor.Underline)
		sc: Maybe(decor.Rgba)
		for k in k0 ..< k1 {
			mk := s.marks[s.row_idx[k]]
			if mk.from == mk.to {
				continue
			}
			lo, hi := max(mk.from, rs), min(mk.to, re)
			if lo >= hi || lo - rs > p || hi - rs < q {
				continue
			}
			if mk.underline != nil {
				u = mk.underline
			}
			if mk.strike != nil {
				sc = mk.strike
			}
		}
		if u == nil && sc == nil {
			if err := strip_flush(o, e, &run, c, rclip, top, h, base_y); err != .None {
				return err
			}
			continue
		}
		x0, xerr := display_x(v, e, display_of_source(&e.dmap, int(p)))
		if xerr != .None {
			return xerr
		}
		x1, xerr2 := display_x(v, e, display_of_source(&e.dmap, int(q)))
		if xerr2 != .None {
			return xerr2
		}
		if x1 < x0 {
			x0, x1 = x1, x0
		}
		if run.on && run.to == p && run.u == u && run.sc == sc {
			run.to, run.x1 = q, max(run.x1, x1)
			continue
		}
		if err := strip_flush(o, e, &run, c, rclip, top, h, base_y); err != .None {
			return err
		}
		run = Strip_Run{on = true, to = q, x0 = x0, x1 = x1, u = u, sc = sc}
	}
	return strip_flush(o, e, &run, c, rclip, top, h, base_y)
}

// Builds the staged overlay for the window's rows. Reads only the viewport copies the
// syntax pass produced (marks, per-row buckets, dense formats) and the staged rows.
@(private)
overlay_stage :: proc(v: ^View, p: ^Syntax_Pass, win: Window, count: uint, scroll: f32, g: Geometry) -> Error {
	o := &v.ov_next
	overlay_clear(o)
	if count == 0 {
		return .None
	}
	s := &v.syntax
	eng := v.eng
	doc := editor.engine_doc(eng)
	hm := &eng.hm
	c := g.content
	cclip, c_ok := rect_intersect(c, g.root)
	gclip, g_ok := rect_intersect(g.gutter, g.root)
	comp, comp_on := editor.engine_composition(eng)
	comp_on = comp_on && comp.to > comp.from
	comp_color: [4]f32
	if comp_on {
		pal, perr := editor.engine_palette(eng)
		if perr != .None {
			return map_engine_error(v, perr)
		}
		comp_color = pal.composition
	}
	for i in 0 ..< int(count) {
		r := win.first + uint(i)
		if i >= len(v.stage_rows) {
			break
		}
		e := v.stage_rows[i]
		top, h := row_band(hm, c.top, scroll, r)
		if !ui.finite(top) || !ui.finite(h) || !(h > 0) || e == nil || !e.line.ready {
			continue
		}
		rng := document.document_line_range(doc, r)
		rclip, r_ok := rect_intersect(cclip, ui.Rect{c.left, top, c.width, h})
		r_ok = r_ok && c_ok
		rs, re := rng.from, rng.to
		base_y := text.baseline_y(e.line.metrics, f64(top), f64(h))
		if p.decor_on {
			if f, ok := slot_format(s, uint(i)); ok {
				if bg, has := f.background.?; has && c_ok {
					if err := emit_rect(&o.lines, ui.Rect{c.left, top, c.width, h}, cclip, bg); err != .None {
						return err
					}
				}
				if g_ok {
					if gb, has := f.gutter_background.?; has {
						if err := emit_rect(&o.gutter, ui.Rect{g.gutter.left, top, g.gutter.width, h}, gclip, gb); err != .None {
							return err
						}
					}
					if bc, has := f.bar_color.?; has {
						if bw, hasw := f.bar_width.?; hasw && finite32(bw) && bw > 0 {
							w := min(bw, g.gutter.width)
							if err := emit_rect(&o.gutter, ui.Rect{g.gutter.left, top, w, h}, gclip, bc); err != .None {
								return err
							}
						}
					}
				}
			}
			if c_ok && int(i) + 1 < len(s.row_start) {
				for k in s.row_start[i] ..< s.row_start[i + 1] {
					mk := s.marks[s.row_idx[k]]
					is_point := mk.from == mk.to
					a, b: uint
					if is_point {
						if mk.from < rs || mk.from > re {
							continue
						}
						a, b = mk.from - rs, mk.from - rs
					} else {
						lo, hi := max(mk.from, rs), min(mk.to, re)
						if lo >= hi {
							continue
						}
						a, b = lo - rs, hi - rs
					}
					x0, xerr := display_x(v, e, display_of_source(&e.dmap, int(a)))
					if xerr != .None {
						return xerr
					}
					x1, xerr2 := display_x(v, e, display_of_source(&e.dmap, int(b)))
					if xerr2 != .None {
						return xerr2
					}
					if x1 < x0 {
						x0, x1 = x1, x0
					}
					w := x1 - x0
					if bg, has := mk.background.?; has {
						bw := w
						if mw, hasw := mk.min_width.?; hasw && finite32(mw) && mw > 0 {
							bw = max(bw, mw)
						}
						if bw > 0 {
							if err := emit_rect(&o.marks, ui.Rect{c.left + x0, top, bw, h}, cclip, bg); err != .None {
								return err
							}
						}
					}
				}
				if err := stage_strips(v, o, e, s, i, rs, re, c, rclip, r_ok, top, h, base_y); err != .None {
					return err
				}
			}
		}
		if comp_on && c_ok {
			lo, hi := max(comp.from, rs), min(comp.to, re)
			if lo < hi {
				x0, xerr := display_x(v, e, display_of_source(&e.dmap, int(lo - rs)))
				if xerr != .None {
					return xerr
				}
				x1, xerr2 := display_x(v, e, display_of_source(&e.dmap, int(hi - rs)))
				if xerr2 != .None {
					return xerr2
				}
				if x1 < x0 {
					x0, x1 = x1, x0
				}
				if x1 > x0 && r_ok {
					y := min(f32(base_y) + 1, top + h - COMPOSITION_THICKNESS)
					if err := emit_rect(&o.fg, ui.Rect{c.left + x0, y, x1 - x0, COMPOSITION_THICKNESS}, rclip, comp_color); err != .None {
						return err
					}
				}
			}
		}
	}
	return .None
}

// Builds the staged gutter marker labels. A label is reused when the committed one has the
// same row, text, color, font, size, scale and device; otherwise it is shaped and uploaded
// into fresh storage that rollback destroys. Bytes count against the label limit together
// with the staged line numbers.
@(private)
markers_stage :: proc(v: ^View, p: ^Syntax_Pass, win: Window, count: uint, g: Geometry) -> Error {
	clear(&v.stage_markers)
	clear(&v.fresh_markers)
	v.stage_marker_bytes = 0
	s := &v.syntax
	if !p.decor_on || count == 0 || !(g.gutter.width > 0) || !(g.gutter.height > 0) {
		return .None
	}
	device := rawptr(v.renderer.device)
	fresh_bytes := 0 // created this attempt; committed labels are live until publish
	for i in 0 ..< int(count) {
		f, ok := slot_format(s, uint(i))
		if !ok || !f.has_marker || f.marker_len == 0 || !rgba_valid(f.marker_color) || !(f.marker_color[3] > 0) {
			continue
		}
		if f.marker_off < 0 || f.marker_off + f.marker_len > len(s.marker_blob) {
			return .Syntax
		}
		row := win.first + uint(i)
		str := string(s.marker_blob[f.marker_off:f.marker_off + f.marker_len])
		if !text.utf8_strict_valid(str) {
			continue
		}
		var_m: ^Marker_Label
		for old in v.markers {
			if old.row == row && old.str == str && old.color == f.marker_color && old.font_gen == v.font_gen && old.size == v.size &&
			   old.scale == v.scale && old.device == device {
				var_m = old
				break
			}
		}
		if var_m == nil {
			nm, nerr := new(Marker_Label, v.allocator)
			if nerr != nil {
				return .Allocation
			}
			nm.allocator = v.allocator
			if _, aerr := append(&v.fresh_markers, nm); aerr != nil {
				free(nm, v.allocator)
				return .Allocation
			}
			nm.row, nm.color, nm.font_gen, nm.size, nm.scale, nm.device = row, f.marker_color, v.font_gen, v.size, v.scale, device
			cs, cerr := strings.clone(str, v.allocator)
			if cerr != nil {
				return .Allocation
			}
			nm.str = cs
			if lerr := text.line_init(&nm.line, nm.str, v.family, v.size, v.allocator); lerr != .None {
				return map_text_error(v, lerr)
			}
			v.stats.label_shaped += 1
			// Peak = retained + staged line numbers + committed markers + fresh markers.
			room := v.limits.max_label_bytes - sat_add(label_live(v), fresh_bytes)
			shaped := sat_add(len(nm.str), line_bytes(&nm.line))
			if shaped > room {
				return .Over_Budget
			}
			if serr := make_sprite(v, &nm.line, nm.color, &nm.sprite, room - shaped); serr != .None {
				return serr
			}
			fresh_bytes = sat_add(fresh_bytes, marker_bytes_of(nm))
			v.stats.label_uploaded += 1
			var_m = nm
		}
		bytes := marker_bytes_of(var_m)
		// After publish only the staged set lives alongside the line numbers.
		if sat_add(v.stage_marker_bytes, bytes) > v.limits.max_label_bytes - sat_add(v.usage.label, v.stage_extra.label) {
			return .Over_Budget
		}
		v.stage_marker_bytes += bytes
		if _, aerr := append(&v.stage_markers, var_m); aerr != nil {
			return .Allocation
		}
	}
	return .None
}

// Appends the committed marker label draws (gutter clip, left aligned). Capacity was
// reserved before the commit.
@(private)
build_marker_draws :: proc(v: ^View, scroll: f32) {
	clip_g, g_ok := rect_intersect(v.gutter, v.root)
	if !g_ok {
		return
	}
	hm := &v.eng.hm
	for m in v.markers {
		if _, ok := window_lookup(v.win, m.row); !ok {
			continue
		}
		top, h := row_band(hm, v.content.top, scroll, m.row)
		if !ui.finite(top) || !ui.finite(h) || !(h > 0) {
			continue
		}
		band := ui.Rect{v.root.left, top, v.root.width, h}
		clip, ok := rect_intersect(clip_g, band)
		if !ok {
			continue
		}
		append(
			&v.draws,
			text.Draw {
				sprite = &m.sprite,
				baseline = {f64(v.gutter.left + MARKER_INSET), text.baseline_y(m.line.metrics, f64(top), f64(h))},
				clip = metal.Rect{f64(clip.left), f64(clip.top), f64(clip.width), f64(clip.height)},
			},
		)
	}
}

// ---- encode ------------------------------------------------------------------------------

// True when the bridge would project `c` (mirror of bridge.command_quad's filters; only
// used to locate where the adapter's selection and caret quads begin, so a drift can only
// misplace background ordering, never index out of range).
@(private)
command_projects :: proc(c: ui.Command) -> bool {
	if c.clip.empty || !(c.clip.b.x0 < c.clip.b.x1 && c.clip.b.y0 < c.clip.b.y1) {
		return false
	}
	if !metal.color_valid(c.color) || c.color[3] == 0 {
		return false
	}
	b, valid := ui.rect_bounds(c.rect)
	if !valid {
		return false
	}
	x0 := max(f32(0), b.x0, c.clip.b.x0)
	y0 := max(f32(0), b.y0, c.clip.b.y0)
	x1 := min(b.x1, c.clip.b.x1)
	y1 := min(b.y1, c.clip.b.y1)
	if !ui.finite(x0) || !ui.finite(y0) || !ui.finite(x1) || !ui.finite(y1) {
		return false
	}
	return x1 > x0 && y1 > y0
}

// Number of projected quads up to and including the content surface (the target command).
@(private)
scene_prefix_quads :: proc(v: ^View, limit: int) -> int {
	n := 0
	for c in ui.window_commands(v.scene) {
		if command_projects(c) {
			n += 1
		}
		if c.kind == .Target {
			break
		}
	}
	return min(n, limit)
}

// Splices the overlay backgrounds into `scene` (the adapter projection, already shaped):
// gutter fills and line backgrounds after the surface, mark backgrounds after the
// selection and ahead of the single caret quad (index `ci`, or -1). Returns the count
// written to v.merged. Capacity was reserved by the caller.
@(private)
splice_overlay :: proc(v: ^View, scene: []metal.Quad, k, ci: int) -> []metal.Quad {
	m := &v.merged
	clear(m)
	end := len(scene) if ci < 0 else ci
	append(m, ..scene[:k])
	append(m, ..v.ov.gutter[:])
	append(m, ..v.ov.lines[:])
	append(m, ..scene[k:end])
	append(m, ..v.ov.marks[:])
	append(m, ..scene[end:])
	return m^[:]
}

@(private)
encode_text_error :: proc(v: ^View, terr: text.Error) -> Error {
	v.last_text = terr
	#partial switch terr {
	case .Stale_Scale:
		return .Stale_Target
	case .Not_Ready, .Metal:
		return .Target_Mismatch
	case .Bad_Input:
		return .Text
	}
	return .Encode
}

// One Metal pass on a borrowed encoder: background quads, glyph sprites, then foreground
// strips. Everything is validated before the descriptor changes or an encoder opens, so
// a rejected frame leaves the command buffer and descriptor untouched.
@(private)
encode_interleaved :: proc(
	v: ^View,
	cmd: ^MTL.CommandBuffer,
	rpd: ^MTL.RenderPassDescriptor,
	target: ^MTL.Texture,
	bg, fg: []metal.Quad,
) -> Error {
	if terr := text.validate_pass_descriptor(&v.painter, cmd, rpd, target, v.logical, true, v.style.clear); terr != .None {
		return encode_text_error(v, terr)
	}
	if terr := text.validate_draws(&v.painter, target, v.logical, v.draws[:]); terr != .None {
		return encode_text_error(v, terr)
	}
	att := rpd->colorAttachments()->object(0)
	prev_load, prev_store, prev_clear := att->loadAction(), att->storeAction(), att->clearColor()
	att->setLoadAction(.Clear)
	att->setStoreAction(.Store)
	att->setClearColor(v.style.clear)
	enc := cmd->renderCommandEncoderWithDescriptor(rpd)
	if enc == nil {
		att->setLoadAction(prev_load)
		att->setStoreAction(prev_store)
		att->setClearColor(prev_clear)
		v.last_text = .Metal
		return .Target_Mismatch
	}
	defer enc->endEncoding()
	w, h := int(target->width()), int(target->height())
	enc->setViewport(MTL.Viewport{0, 0, f64(w), f64(h), 0, 1})
	metal.emit_quads(v.renderer, enc, v.logical, {w, h}, bg, nil)
	if terr := text.emit_draws(&v.painter, enc, target, v.logical, v.draws[:], nil); terr != .None {
		v.last_text = terr
		return .Encode
	}
	metal.emit_quads(v.renderer, enc, v.logical, {w, h}, fg, nil)
	return .None
}
