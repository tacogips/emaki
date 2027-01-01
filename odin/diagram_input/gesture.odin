#+build darwin
// gesture.odin: pointer press, move and release, double click label drafts.
//
// Every procedure stages new input state privately (selection, drag, draft, strings) and
// publishes it with infallible swaps, so an allocation failure or rejected input leaves the
// previous input state intact. A pointer sample is staged against a shallow copy of the drag
// (`Staged`); a release that carries a final sample builds its edit from the staged copy and
// publishes nothing until the edit is accepted. Edits are consumed through edit_ops.odin.
package emaki_diagram_input

import dg "../diagram"
import edit "../diagram_edit"
import "core:math"
import "core:mem"
import "core:unicode/utf8"

// Installs a staged gesture (superseding the old drag and any draft) and, when given, a staged
// selection. Infallible.
commit_press :: proc(c: ^Controller, nd: ^Drag, sel: ^[dynamic]string) {
	serial := nd.serial
	drag_destroy(c.allocator, &c.drag)
	draft_destroy(c.allocator, &c.draft)
	c.drag = nd^
	nd^ = Drag{}
	c.serial = serial
	if sel != nil {
		list_free(c.allocator, &c.selected)
		c.selected = sel^
		sel^ = nil
	}
	c.has_sample = false
	c.dirty = true
}

finish_drag :: proc(c: ^Controller) {
	drag_destroy(c.allocator, &c.drag)
	c.has_sample = false
	c.dirty = true
}

find_doc_element :: proc(doc: ^edit.Doc, id: string) -> int {
	for i in 0 ..< len(doc.elements) {
		if doc.elements[i].id == id {return i}
	}
	return -1
}

find_doc_connector :: proc(doc: ^edit.Doc, id: string) -> int {
	for i in 0 ..< len(doc.connectors) {
		if doc.connectors[i].id == id {return i}
	}
	return -1
}

// ---------------------------------------------------------------------------------------
// Press
// ---------------------------------------------------------------------------------------

press :: proc(c: ^Controller, live: Live, ev: Pointer_Down) -> Status {
	if !finite2(ev.pos) {return .Invalid_Input}
	if c.serial == max(u64) {return .Capacity}
	nd: Drag
	defer drag_destroy(c.allocator, &nd)
	nd.button = ev.button
	nd.key = current_key(c, live)
	nd.serial = c.serial + 1
	if ev.button == .Middle || c.space_held {
		nd.kind = .Pan
		nd.start = ev.pos
		commit_press(c, &nd, nil)
		return .Ok
	}
	wx, wy := dg.camera_screen_to_world_f64(c.camera, ev.pos.x, ev.pos.y)
	if !dg.is_finite(wx) || !dg.is_finite(wy) {return .Invalid_Input}
	switch c.tool {
	case .Insert:
		shape, ok := own_str(c.allocator, c.tool_shape)
		if !ok {return .Allocation}
		nd.kind = .Insert
		nd.shape = shape
		nd.start = {wx, wy}
		nd.cur = {wx, wy}
		commit_press(c, &nd, nil)
		return .Ok
	case .Connect_Straight, .Connect_Orthogonal:
		return press_connect(c, live, &nd, wx, wy)
	case .Select:
	}
	return press_select(c, live, ev, &nd, wx, wy)
}

press_connect :: proc(c: ^Controller, live: Live, nd: ^Drag, wx, wy: f64) -> Status {
	s: Scope
	scope_init(&s, c.allocator)
	defer scope_destroy(&s)
	zoom := dg.camera_zoom_f64(c.camera)
	snap, sst := dg.snap_port(live.snap.geo, live.shapes, zoom, wx, wy, &s.es)
	if sst != .Ok {return map_dg(sst)}
	if snap.found {
		p, pst := port_own(c.allocator, snap.el, snap.port)
		if pst != .Ok {return pst}
		nd.source = p
		nd.from = snap.pt
	} else {
		nd.from = {wx, wy}
	}
	nd.kind = .Connect
	nd.routing = dg.Routing_Kind.Straight if c.tool == .Connect_Straight else dg.Routing_Kind.Orthogonal
	nd.start = {wx, wy}
	nd.cur = {wx, wy}
	commit_press(c, nd, nil)
	return .Ok
}

press_select :: proc(c: ^Controller, live: Live, ev: Pointer_Down, nd: ^Drag, wx, wy: f64) -> Status {
	geo := live.snap.geo
	zoom := dg.camera_zoom_f64(c.camera)
	s: Scope
	scope_init(&s, c.allocator)
	defer scope_destroy(&s)
	sel, sst0 := sel_clone(c.allocator, c.selected[:])
	if sst0 != .Ok {return sst0}
	defer if sel != nil {list_free(c.allocator, &sel)}

	// A sole unlocked selected element: adjustment handles, rotation, then resize handles.
	if len(sel) == 1 {
		i := find_geo_element(geo, sel[0])
		if i >= 0 && !geo.elements[i].locked {
			el := &geo.elements[i]
			def := dg.catalog_get(live.shapes, el.shape)
			handles: []dg.Evaluated_Handle
			shape: dg.Evaluated_Shape
			have := false
			if def != nil {
				if st := dg.evaluate_shape(def, el, &s.es, &shape, s.ra); st != .Ok {return map_dg(st)}
				have = true
				handles = shape.handles[:]
			}
			defer if have {dg.evaluated_shape_destroy(&shape)}
			hit := dg.hit_selection_handles(el, handles, zoom, wx, wy)
			if hit.kind != .None {
				id, ok1 := own_str(c.allocator, el.id)
				if !ok1 {return .Allocation}
				nd.id = id
				nd.orig = {el.x, el.y, el.w, el.h, el.rot}
				#partial switch hit.kind {
				case .Adjust:
					adj, ast := adj_clone(c.allocator, el.adj)
					if ast != .Ok {return ast}
					nd.kind = .Adjust
					nd.handle_idx = hit.index
					nd.adj = adj
				case .Rotate:
					nd.kind = .Rotate
					nd.rot = el.rot
					nd.start_angle = dg.rotate_start_angle(el, wx, wy)
				case .Resize:
					nd.kind = .Resize
					nd.handle = dg.Resize_Handle(hit.index)
					nd.rect = {el.x, el.y, el.w, el.h}
				}
				commit_press(c, nd, nil)
				return .Ok
			}
		}
	}

	if st := scope_scene(&s, live); st != .Ok {return st}
	hit, hst := dg.scene_hit_point(&s.scene, &s.qs, wx, wy, zoom)
	if hst != .Ok {return map_dg(hst)}
	if hit.kind == .None {
		if !ev.shift {sel_clear(c.allocator, &sel)}
		nd.kind = .Marquee
		nd.start = {wx, wy}
		nd.cur = {wx, wy}
		commit_press(c, nd, &sel)
		return .Ok
	}
	idx, found := sel_find(sel[:], hit.id)
	if ev.shift {
		if found {
			free_str(c.allocator, sel[idx])
			ordered_remove(&sel, idx)
			commit_press(c, nd, &sel) // the press ends: no gesture
			return .Ok
		}
		if ist := sel_insert(c.allocator, &sel, hit.id); ist != .Ok {return ist}
	} else if !found {
		sel_clear(c.allocator, &sel)
		if ist := sel_insert(c.allocator, &sel, hit.id); ist != .Ok {return ist}
	}
	// Ordered move targets: unlocked selected elements in document order.
	count := 0
	for k in 0 ..< len(geo.elements) {
		if _, in_sel := sel_find(sel[:], geo.elements[k].id); in_sel && !geo.elements[k].locked {count += 1}
	}
	if count > 0 {
		ids, lst := make_list(string, count, c.allocator)
		if lst != .Ok {return lst}
		for k in 0 ..< len(geo.elements) {
			if _, in_sel := sel_find(sel[:], geo.elements[k].id); in_sel && !geo.elements[k].locked {
				cp, cok := own_str(c.allocator, geo.elements[k].id)
				if !cok {
					list_free(c.allocator, &ids)
					return .Allocation
				}
				append(&ids, cp)
			}
		}
		nd.kind = .Move
		nd.start = {wx, wy}
		nd.ids = ids
	}
	commit_press(c, nd, &sel)
	return .Ok
}

// ---------------------------------------------------------------------------------------
// Move
// ---------------------------------------------------------------------------------------

// Resize about the original center in the original rotated frame (resize_element in input.rs).
resize_rect :: proc(o: [5]f64, h: dg.Resize_Handle, world: [2]f64, shift: bool) -> (r: [4]f64, ok: bool) {
	ow := o[2]
	oh := o[3]
	cx := o[0] + ow / 2.0
	cy := o[1] + oh / 2.0
	rad := dg.to_radians(o[4])
	sn := math.sin(rad)
	cs := math.cos(rad)
	dx := world.x - cx
	dy := world.y - cy
	lx := dx * cs + dy * sn
	ly := -dx * sn + dy * cs
	l := -ow / 2.0
	rr := ow / 2.0
	t := -oh / 2.0
	b := oh / 2.0
	if h == .Nw || h == .W || h == .Sw {l = min(lx, rr - 1.0)}
	if h == .Ne || h == .E || h == .Se {rr = max(lx, l + 1.0)}
	if h == .Nw || h == .N || h == .Ne {t = min(ly, b - 1.0)}
	if h == .Sw || h == .S || h == .Se {b = max(ly, t + 1.0)}
	if shift {
		ratio := ow / oh
		w := rr - l
		hh := b - t
		if w / hh > ratio {
			b = t + w / ratio
		} else {
			rr = l + hh * ratio
		}
	}
	lcx := (l + rr) / 2.0
	lcy := (t + b) / 2.0
	ccx := cx + lcx * cs - lcy * sn
	ccy := cy + lcx * sn + lcy * cs
	w := rr - l
	hh := b - t
	x := ccx - w / 2.0
	y := ccy - hh / 2.0
	if !dg.is_finite(w) || !dg.is_finite(hh) || !dg.is_finite(x) || !dg.is_finite(y) {return {}, false}
	return [4]f64{x, y, w, hh}, true
}

set_camera_outcome :: proc(c: ^Controller, out: ^Outcome, cam: dg.Diagram_Camera) {
	out.kind = .Camera
	out.camera = cam
	out.camera_changed = cam != c.camera
	c.camera = cam
}

// The drag as it would be after one pointer sample. `d` is a shallow copy of the controller's
// drag with the sample-dependent fields replaced; its owned fields (id, shape, ids, source)
// still belong to the controller, while `adj` and `target` borrow the call scope or the live
// snapshot. Nothing here is retained or published.
Staged :: struct {
	d:       Drag,
	cam:     dg.Diagram_Camera, // valid for Pan
	pos:     [2]f64,
}

stage_move :: proc(c: ^Controller, live: Live, s: ^Scope, pos: [2]f64, shift: bool) -> (sg: Staged, st: Status) {
	sg.d = c.drag
	sg.pos = pos
	d := &sg.d
	if d.kind == .None {return sg, .Ok}
	if !finite2(pos) {return sg, .Invalid_Input}
	zoom := dg.camera_zoom_f64(c.camera)
	wx, wy := dg.camera_screen_to_world_f64(c.camera, pos.x, pos.y)
	if !dg.is_finite(wx) || !dg.is_finite(wy) {return sg, .Invalid_Input}
	geo := live.snap.geo
	switch d.kind {
	case .None:
		return sg, .Ok
	case .Pan:
		dx := pos.x - d.start.x
		dy := pos.y - d.start.y
		nx := f64(c.camera.pan_x) / 100.0 - dx / zoom
		ny := f64(c.camera.pan_y) / 100.0 - dy / zoom
		if !dg.is_finite(nx) || !dg.is_finite(ny) {return sg, .Invalid_Input}
		sg.cam = dg.camera_from_f64(nx, ny, zoom)
		d.start = pos
	case .Insert, .Marquee:
		// Two finite endpoints can still span an infinite extent.
		if !dg.is_finite(abs(wx - d.start.x)) || !dg.is_finite(abs(wy - d.start.y)) {return sg, .Invalid_Input}
		d.cur = {wx, wy}
	case .Move:
		dx := wx - d.start.x
		dy := wy - d.start.y
		if !dg.is_finite(dx) || !dg.is_finite(dy) {return sg, .Invalid_Input}
		for k in 0 ..< len(geo.elements) {
			if ids_has(d.ids[:], geo.elements[k].id) {
				if !dg.is_finite(geo.elements[k].x + dx) || !dg.is_finite(geo.elements[k].y + dy) {return sg, .Invalid_Input}
			}
		}
		d.cur = {dx, dy}
	case .Resize:
		r, ok := resize_rect(d.orig, d.handle, {wx, wy}, shift)
		if !ok {return sg, .Invalid_Input}
		d.rect = r
	case .Rotate:
		i := find_geo_element(geo, d.id)
		if i < 0 {return sg, .Stale}
		rot := dg.rotate_drag_degrees(&geo.elements[i], d.start_angle, wx, wy, shift)
		if !dg.is_finite(rot) {return sg, .Invalid_Input}
		d.rot = rot
	case .Adjust:
		i := find_geo_element(geo, d.id)
		if i < 0 {return sg, .Stale}
		el := &geo.elements[i]
		def := dg.catalog_get(live.shapes, el.shape)
		if def != nil {
			res, lst := make_list(dg.Adj_Entry, 0, s.ra)
			if lst != .Ok {return sg, lst}
			if gst := dg.drag_adjust_handle(def, el, d.handle_idx, wx, wy, &s.es, &res, s.ra); gst != .Ok {return sg, map_dg(gst)}
			d.adj = res[:]
		}
	case .Connect:
		snap, sst := dg.snap_port(geo, live.shapes, zoom, wx, wy, &s.es)
		if sst != .Ok {return sg, map_dg(sst)}
		d.target = Port_Own{}
		if snap.found {d.target = Port_Own{has = true, el = snap.el, port = snap.port}}
		d.cur = snap.pt if snap.found else [2]f64{wx, wy}
	}
	return sg, .Ok
}

// Publishes a staged sample into the controller. Allocates (owned clones) before the first
// mutation, so failure changes nothing; the swaps after that are infallible.
publish_staged :: proc(c: ^Controller, sg: ^Staged, out: ^Outcome) -> Status {
	d := &c.drag
	switch d.kind {
	case .None:
		return .Ok
	case .Pan:
		set_camera_outcome(c, out, sg.cam)
		d.start = sg.d.start
	case .Insert, .Marquee, .Move:
		d.cur = sg.d.cur
	case .Resize:
		d.rect = sg.d.rect
	case .Rotate:
		d.rot = sg.d.rot
	case .Adjust:
		na, ast := adj_clone(c.allocator, sg.d.adj)
		if ast != .Ok {return ast}
		adj_free(c.allocator, d.adj)
		d.adj = na
	case .Connect:
		np: Port_Own
		if sg.d.target.has {
			p, pst := port_own(c.allocator, sg.d.target.el, sg.d.target.port)
			if pst != .Ok {return pst}
			np = p
		}
		port_free(c.allocator, &d.target)
		d.target = np
		d.cur = sg.d.cur
	}
	c.last_sample = sg.pos
	c.has_sample = true
	c.dirty = true
	return .Ok
}

apply_move :: proc(c: ^Controller, live: Live, pos: [2]f64, shift: bool, out: ^Outcome) -> Status {
	if c.drag.kind == .None {return .Ok}
	s: Scope
	scope_init(&s, c.allocator)
	defer scope_destroy(&s)
	sg, st := stage_move(c, live, &s, pos, shift)
	if st != .Ok {return st}
	return publish_staged(c, &sg, out)
}

// ---------------------------------------------------------------------------------------
// Release
// ---------------------------------------------------------------------------------------

// A release is one transition: an optional final sample is staged privately, the edit is built
// from the staged drag and submitted, and only an accepted edit (or a successful no-op finish)
// changes the controller. A rejected release leaves the drag, the last sample and the overlay
// revision exactly as before, so the host can retry or cancel.
apply_up :: proc(c: ^Controller, live: Live, ev: Pointer_Up, out: ^Outcome, ra: mem.Allocator) -> Status {
	if c.drag.kind == .None {
		if ev.token != 0 {return .Stale}
		return .Ok
	}
	if ev.token != 0 && ev.token != c.drag.serial {return .Stale}
	if ev.button != c.drag.button {return .Ok}
	if c.drag.key != current_key(c, live) || c.drag.serial != c.serial {
		finish_drag(c)
		return .Stale
	}
	s: Scope
	scope_init(&s, c.allocator)
	defer scope_destroy(&s)
	sg := Staged {
		d = c.drag,
	}
	if p, has := ev.pos.?; has && ev.button == .Left {
		st: Status
		sg, st = stage_move(c, live, &s, p, ev.shift)
		if st != .Ok {return st}
	}
	d := &sg.d
	doc := live.snap.doc
	ops: []edit.Reducer_Op
	ost := Status.Ok
	switch d.kind {
	case .None:
		finish_drag(c)
		return .Ok
	case .Pan:
		if _, has := ev.pos.?; has && ev.button == .Left {set_camera_outcome(c, out, sg.cam)}
		finish_drag(c)
		return .Ok
	case .Marquee:
		return finish_marquee(c, live, &s, d)
	case .Resize:
		if !c.editable {break}
		i := find_doc_element(doc, d.id)
		if i < 0 {return stale_release(c)}
		if d.rect != ([4]f64{d.orig[0], d.orig[1], d.orig[2], d.orig[3]}) {
			el := &doc.elements[i]
			ops, ost = one_op(s.ra, update_element(el, d.rect[0], d.rect[1], d.rect[2], d.rect[3], el.rot, el.flip_x, el.flip_y, el.adj, el.labels))
		}
	case .Rotate:
		if !c.editable {break}
		i := find_doc_element(doc, d.id)
		if i < 0 {return stale_release(c)}
		if d.rot != d.orig[4] {
			el := &doc.elements[i]
			ops, ost = one_op(s.ra, update_element(el, el.x, el.y, el.w, el.h, d.rot, el.flip_x, el.flip_y, el.adj, el.labels))
		}
	case .Adjust:
		if !c.editable {break}
		i := find_doc_element(doc, d.id)
		if i < 0 {return stale_release(c)}
		el := &doc.elements[i]
		if !adj_equal(el.adj, d.adj) {
			ops, ost = one_op(s.ra, update_element(el, el.x, el.y, el.w, el.h, el.rot, el.flip_x, el.flip_y, d.adj, el.labels))
		}
	case .Insert:
		if !c.editable {break}
		def := dg.catalog_get(live.shapes, d.shape)
		if def == nil {break}
		x, y, w, h, fin := insert_rect(d, def)
		if !fin {return .Invalid_Input}
		ops, ost = one_op(s.ra, edit.Add_Element{shape = d.shape, x = x, y = y, w = w, h = h})
	case .Connect:
		if !c.editable {break}
		ops, ost = one_op(
			s.ra,
			edit.Add_Connector{from = endpoint_of(d.source, d.from), to = endpoint_of(d.target, d.cur), routing = d.routing},
		)
	case .Move:
		if !c.editable {break}
		if d.cur.x != 0 || d.cur.y != 0 {
			ops, ost = one_op(s.ra, edit.Move_Elements{ids = d.ids[:], dx = d.cur.x, dy = d.cur.y})
		}
	}
	if ost != .Ok {return ost}
	if len(ops) == 0 {
		// Read-only or unchanged: the release ends the gesture without history. This is a
		// successful transition, not a rejection.
		finish_drag(c)
		return .Ok
	}
	return commit_edit(c, live, ops, d.key.generation, out, ra)
}

// The gesture's element vanished although the key matches: discard the gesture.
stale_release :: proc(c: ^Controller) -> Status {
	finish_drag(c)
	return .Stale
}

// Returns false when the extent is not finite.
insert_rect :: proc(d: ^Drag, def: ^dg.Shape_Def) -> (x, y, w, h: f64, ok: bool) {
	w = abs(d.cur.x - d.start.x)
	h = abs(d.cur.y - d.start.y)
	if !dg.is_finite(w) || !dg.is_finite(h) {return 0, 0, 0, 0, false}
	if w < 1.0 {w = def.default_size[0]}
	if h < 1.0 {h = def.default_size[1]}
	return min(d.start.x, d.cur.x), min(d.start.y, d.cur.y), w, h, true
}

endpoint_of :: proc(p: Port_Own, pt: [2]f64) -> edit.Endpoint {
	if p.has {return edit.Attached_Ep{el = p.el, port = p.port}}
	return edit.Free_Ep{pt = pt}
}

// Adds the marquee hits to the selection. `d` is the staged drag; the controller's drag is
// released only after the new selection has been built.
finish_marquee :: proc(c: ^Controller, live: Live, s: ^Scope, d: ^Drag) -> Status {
	w, h := abs(d.cur.x - d.start.x), abs(d.cur.y - d.start.y)
	if !dg.is_finite(w) || !dg.is_finite(h) {return .Invalid_Input}
	rect := dg.rect_from_xywh(min(d.start.x, d.cur.x), min(d.start.y, d.cur.y), w, h)
	if st := scope_scene(s, live); st != .Ok {return st}
	n, mst := dg.scene_marquee(&s.scene, &s.qs, rect, nil)
	if mst != .Ok && mst != .Insufficient_Space {return map_dg(mst)}
	ids: []string
	if n > 0 {
		arr, ast := make_slice(string, n, s.ra)
		if ast != .Ok {return ast}
		cnt, mst2 := dg.scene_marquee(&s.scene, &s.qs, rect, arr)
		if mst2 != .Ok {return map_dg(mst2)}
		ids = arr[:cnt]
	}
	sel, cst := sel_clone(c.allocator, c.selected[:])
	if cst != .Ok {return cst}
	for id in ids {
		if ist := sel_insert(c.allocator, &sel, id); ist != .Ok {
			list_free(c.allocator, &sel)
			return ist
		}
	}
	list_free(c.allocator, &c.selected)
	c.selected = sel
	finish_drag(c)
	return .Ok
}

// ---------------------------------------------------------------------------------------
// Label draft
// ---------------------------------------------------------------------------------------

begin_label :: proc(c: ^Controller, live: Live, ev: Double_Click) -> Status {
	if !c.editable {return .Read_Only}
	if !finite2(ev.pos) {return .Invalid_Input}
	if c.serial == max(u64) {return .Capacity}
	wx, wy := dg.camera_screen_to_world_f64(c.camera, ev.pos.x, ev.pos.y)
	if !dg.is_finite(wx) || !dg.is_finite(wy) {return .Invalid_Input}
	s: Scope
	scope_init(&s, c.allocator)
	defer scope_destroy(&s)
	if st := scope_scene(&s, live); st != .Ok {return st}
	hit, hst := dg.scene_hit_point(&s.scene, &s.qs, wx, wy, dg.camera_zoom_f64(c.camera))
	if hst != .Ok {return map_dg(hst)}
	doc := live.snap.doc
	text := ""
	slot := ""
	is_connector := false
	switch hit.kind {
	case .None:
		return .Ok
	case .Element:
		i := find_doc_element(doc, hit.id)
		if i < 0 {return .Ok}
		el := &doc.elements[i]
		if el.locked {return .Ok}
		slot = "main"
		if def := dg.catalog_get(live.shapes, el.shape); def != nil && len(def.label_slots) > 0 {
			slot = def.label_slots[0].id
		}
		for l in el.labels {
			if l.key == slot {
				text = l.value
				break
			}
		}
	case .Connector:
		j := find_doc_connector(doc, hit.id)
		if j < 0 {return .Ok}
		is_connector = true
		if l, has := doc.connectors[j].label.?; has {text = l}
	}
	draft: Draft
	defer draft_destroy(c.allocator, &draft)
	id, ok1 := own_str(c.allocator, hit.id)
	draft.id = id
	sl, ok2 := own_str(c.allocator, slot)
	draft.slot = sl
	if !ok1 || !ok2 {return .Allocation}
	want, want_ok := add_count(len(text), 8)
	if !want_ok {return .Capacity}
	bytes, lst := make_list(u8, want, c.allocator)
	if lst != .Ok {return lst}
	draft.text = bytes
	append(&draft.text, ..transmute([]u8)text)
	draft.active = true
	draft.is_connector = is_connector
	draft.key = current_key(c, live)
	draft.serial = c.serial + 1
	// Publish: infallible from here.
	serial := draft.serial
	drag_destroy(c.allocator, &c.drag)
	draft_destroy(c.allocator, &c.draft)
	c.draft = draft
	draft = Draft{}
	c.serial = serial
	c.has_sample = false
	c.dirty = true
	return .Ok
}

draft_text_input :: proc(c: ^Controller, text: string) -> Status {
	if !c.draft.active {return .Ok}
	// The checked size comes first: an oversized count is Capacity before any byte is read.
	n, nok := add_count(len(c.draft.text), len(text))
	if !nok || !count_fits(n, 1) {return .Capacity}
	if !utf8.valid_string(text) {return .Invalid_Input}
	if len(text) == 0 {return .Ok}
	if err := reserve(&c.draft.text, n); err != nil {return .Allocation}
	append(&c.draft.text, ..transmute([]u8)text)
	c.draft.edits += 1
	c.dirty = true
	return .Ok
}

// Removes one Unicode scalar.
draft_backspace :: proc(c: ^Controller) {
	if len(c.draft.text) == 0 {return}
	_, size := utf8.decode_last_rune_in_bytes(c.draft.text[:])
	for _ in 0 ..< max(size, 1) {
		_ = pop(&c.draft.text)
	}
	c.draft.edits += 1
	c.dirty = true
}
