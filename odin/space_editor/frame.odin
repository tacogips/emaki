#+build darwin
package space_editor

// Frame publication and geometry queries. frame() finishes pending panel
// layout, copies space records/paint/spans into caller storage, rebuilds
// editor work priorities from displayed paint only, and issues a fresh
// token. Geometry and IME bounds consume a current view synchronously and
// map all four rectangle corners back to client space individually.

import space "../space"
import re "../rich_editor"
import rc "../rich_commands"
import rl "../rich_layout"

Work_Item :: struct {
	key:        Key,
	handle:     space.Handle,
	generation: u64,
	raster_scale: f64,
	focused:    bool,
	changed:    u64,
}

Frame_Out :: struct {
	token:   Token,
	records: []space.Plane_Record,
	paint:   []space.Handle,
	spans:   []space.Connector_Span,
	work:    []Work_Item,
}

Quad :: struct {
	tl, tr, br, bl: space.Vec2,
	min, max:       space.Vec2,
}

Geometry_Out :: struct {
	caret:           Quad,
	caret_valid:     bool,
	selection_count: int,
	marked_count:    int,
}

work_before :: proc(a, b: Work_Item) -> bool {
	if a.focused != b.focused {
		return a.focused
	}
	return a.changed > b.changed
}

frame :: proc(host: ^Host, records_buf: []space.Plane_Record, paint_buf: []space.Handle, spans_buf: []space.Connector_Span, work_buf: []Work_Item) -> (Frame_Out, Status) {
	if sts := enter(host); sts != .Ok {
		return {}, sts
	}
	defer leave(host)
	st := host.st
	if !rev_ok(st) {
		return {}, .Exhausted
	}
	if len(records_buf) < st.capacities.planes || len(paint_buf) < st.capacities.planes || len(work_buf) < st.capacities.planes || len(spans_buf) < st.capacities.spans {
		return {}, .Invalid
	}
	// Finish reveal/layout before the token is issued or generations are
	// recorded, so geometry reads a current view without mutating panels.
	for i in 0 ..< len(st.bindings) {
		if st.bindings[i].occupied {
			if e := re.layout(&st.bindings[i].panel); e != .None {
				return {}, map_panel(host, e)
			}
		}
	}
	fr, sst := space.frame(&st.scene, &st.scratch)
	if sst != .Ok {
		return {}, map_space(sst)
	}
	if len(fr.records) > len(records_buf) || len(fr.paint) > len(paint_buf) || len(fr.spans) > len(spans_buf) {
		return {}, .Invalid
	}
	copy(records_buf, fr.records)
	copy(paint_buf, fr.paint)
	copy(spans_buf, fr.spans)
	st.revision += 1
	token := Token{epoch = st.epoch, revision = st.revision}
	inter := space.interaction_of(&st.scene)
	for i in 0 ..< len(st.bindings) {
		b := &st.bindings[i]
		if b.occupied {
			gen := re.state(&b.panel).generation
			if gen != b.last_gen {
				b.last_gen = gen
				b.last_change = token.revision
			}
		}
	}
	// Work priorities: displayed paint only, front to back (paint is
	// back-to-front, so scan it in reverse), focused first, then most
	// recently changed panels first.
	work_n := 0
	for pi := len(fr.paint) - 1; pi >= 0; pi -= 1 {
		h := fr.paint[pi]
		idx := find_binding(st, u64(h))
		if idx < 0 {
			continue
		}
		b := &st.bindings[idx]
		raster: f64 = 1
		for rec in fr.records {
			if rec.handle == h {
				raster = rec.raster_scale
			}
		}
		work_buf[work_n] = Work_Item {
			key = Key{epoch = st.epoch, serial = b.serial},
			handle = h,
			generation = b.last_gen,
			raster_scale = raster,
			focused = inter.focus == h,
			changed = b.last_change,
		}
		work_n += 1
	}
	// Stable insertion sort by work_before.
	for i in 1 ..< work_n {
		v := work_buf[i]
		j := i
		for j > 0 && work_before(v, work_buf[j - 1]) {
			work_buf[j] = work_buf[j - 1]
			j -= 1
		}
		work_buf[j] = v
	}
	return Frame_Out {
		token = token,
		records = records_buf[:len(fr.records)],
		paint = paint_buf[:len(fr.paint)],
		spans = spans_buf[:len(fr.spans)],
		work = work_buf[:work_n],
	}, .Ok
}

check_token :: proc(st: ^Storage, token: Token) -> Status {
	if token.epoch != st.epoch || token.revision != st.revision {
		return .Stale_Frame
	}
	return .Ok
}

map_panel_point :: proc(st: ^Storage, b: ^Binding, point: space.Vec2) -> (space.Vec2, Status) {
	if !panel_point_ok(point) {
		return {}, .Invalid
	}
	local := local_from_panel(b.body, point)
	client, sst := space.to_client(&st.scene, b.handle, local)
	if sst != .Ok {
		return {}, map_space(sst)
	}
	return client, .Ok
}

clip_panel_rect :: proc(r: rl.Rect, pw, ph: f64) -> (rl.Rect, bool) {
	left := max(r.x, f32(0))
	top := max(r.y, f32(0))
	right := min(r.x + r.w, f32(pw))
	bottom := min(r.y + r.h, f32(ph))
	if !(bottom > top) {
		return {}, false
	}
	if r.w == 0 {
		if r.x < 0 || r.x > f32(pw) {
			return {}, false
		}
		return rl.Rect{r.x, top, 0, bottom - top}, true
	}
	if !(right > left) {
		return {}, false
	}
	return rl.Rect{left, top, right - left, bottom - top}, true
}

// quad_of maps all four corners separately and propagates the
// first mapping status, so a hidden plane reports Hidden instead
// of collapsing to an empty quad or a Miss.
quad_of :: proc(st: ^Storage, b: ^Binding, r: rl.Rect) -> (Quad, Status) {
	x := f64(r.x)
	y := f64(r.y)
	w := f64(r.w)
	h := f64(r.h)
	tl, e1 := map_panel_point(st, b, space.Vec2{x, y})
	if e1 != .Ok {
		return {}, e1
	}
	tr, e2 := map_panel_point(st, b, space.Vec2{x + w, y})
	if e2 != .Ok {
		return {}, e2
	}
	br, e3 := map_panel_point(st, b, space.Vec2{x + w, y + h})
	if e3 != .Ok {
		return {}, e3
	}
	bl, e4 := map_panel_point(st, b, space.Vec2{x, y + h})
	if e4 != .Ok {
		return {}, e4
	}
	q := Quad{tl = tl, tr = tr, br = br, bl = bl}
	q.min = space.Vec2{min(min(tl.x, tr.x), min(br.x, bl.x)), min(min(tl.y, tr.y), min(br.y, bl.y))}
	q.max = space.Vec2{max(max(tl.x, tr.x), max(br.x, bl.x)), max(max(tl.y, tr.y), max(br.y, bl.y))}
	return q, .Ok
}

geometry :: proc(host: ^Host, key: Key, token: Token, selection_out: []Quad, marked_out: []Quad) -> (Geometry_Out, Status) {
	if sts := enter(host); sts != .Ok {
		return {}, sts
	}
	defer leave(host)
	st := host.st
	if tst := check_token(st, token); tst != .Ok {
		return {}, tst
	}
	idx, lst := lookup(host, key)
	if lst != .Ok {
		return {}, lst
	}
	b := &st.bindings[idx]
	plane, gst := space.get(&st.scene, b.handle)
	if gst != .Ok {
		return {}, map_space(gst)
	}
	// Hidden takes precedence over absent fragments: a hidden plane
	// whose rects are all clipped away must still report Hidden,
	// not an empty Ok geometry.
	if !plane.visible {
		return {}, .Hidden
	}
	if e := re.layout(&b.panel); e != .None {
		return {}, map_panel(host, e)
	}
	view, ok := re.view(&b.panel)
	if !ok {
		return {}, .Miss
	}
	pw, ph := panel_size(b.body, plane)
	out: Geometry_Out
	// Visible-rect counts, so a too-small caller buffer is an
	// explicit Full instead of a silent truncation. A nil buffer
	// means the caller declined that output entirely.
	sel_need := 0
	mark_need := 0
	for row, i in view.rows {
		caret := rl.row_caret(view, i)
		if caret.present && !out.caret_valid {
			if cr, cok := clip_panel_rect(caret.value, pw, ph); cok {
				q, qst := quad_of(st, b, cr)
				if qst == .Hidden {
					return {}, .Hidden
				}
				if qst == .Ok {
					out.caret = q
					out.caret_valid = true
				}
			}
		}
		for j in 0 ..< rl.row_selection_count(view, i) {
			sr := rl.row_selection_rect(view, i, j)
			if cr, cok := clip_panel_rect(sr, pw, ph); cok {
				q, qst := quad_of(st, b, cr)
				if qst == .Hidden {
					return {}, .Hidden
				}
				if qst == .Ok {
					if sel_need < len(selection_out) {
						selection_out[sel_need] = q
					}
					sel_need += 1
				}
			}
		}
		for j in 0 ..< len(row.marked_local) {
			mr := rl.row_marked_rect(view, i, j)
			if cr, cok := clip_panel_rect(mr, pw, ph); cok {
				q, qst := quad_of(st, b, cr)
				if qst == .Hidden {
					return {}, .Hidden
				}
				if qst == .Ok {
					if mark_need < len(marked_out) {
						marked_out[mark_need] = q
					}
					mark_need += 1
				}
			}
		}
	}
	if selection_out != nil && sel_need > len(selection_out) {
		return {}, .Full
	}
	if marked_out != nil && mark_need > len(marked_out) {
		return {}, .Full
	}
	out.selection_count = sel_need if selection_out != nil else 0
	out.marked_count = mark_need if marked_out != nil else 0
	return out, .Ok
}

ime_bounds :: proc(host: ^Host, key: Key, token: Token, units: rc.UTF16_Range) -> (Quad, Status) {
	if sts := enter(host); sts != .Ok {
		return {}, sts
	}
	defer leave(host)
	st := host.st
	if tst := check_token(st, token); tst != .Ok {
		return {}, tst
	}
	idx, lst := lookup(host, key)
	if lst != .Ok {
		return {}, lst
	}
	if units.from > units.to {
		return {}, .Invalid
	}
	b := &st.bindings[idx]
	plane, gst := space.get(&st.scene, b.handle)
	if gst != .Ok {
		return {}, map_space(gst)
	}
	// Hidden outranks Miss: a hidden plane reports Hidden even when
	// the requested range is out of range or scrolled off, instead
	// of falling through to the bounds query and reporting Miss.
	if !plane.visible {
		return {}, .Hidden
	}
	// A range starting beyond the active text has no fragment: the
	// underlying query clamps it to an end caret, which would falsely
	// report a hit for absent text.
	active := rc.text(&b.panel.cmds)
	if b.panel.comp.active {
		active = rc.text(&b.panel.preview)
	}
	if units.from > rc.byte_to_utf16(active, uint(len(active))) {
		return {}, .Miss
	}
	if e := re.layout(&b.panel); e != .None {
		return {}, map_panel(host, e)
	}
	r, ok := re.bounds_for_range(&b.panel, units)
	if !ok {
		return {}, .Miss
	}
	pw, ph := panel_size(b.body, plane)
	cr, cok := clip_panel_rect(r, pw, ph)
	if !cok {
		return {}, .Miss
	}
	q, qst := quad_of(st, b, cr)
	if qst == .Hidden {
		return {}, .Hidden
	}
	if qst != .Ok {
		return {}, .Miss
	}
	return q, .Ok
}
