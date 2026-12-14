#+build darwin
// edit_ops.odin: typed reducer batches, guarded consumption and history.
//
// Authority. A batch is consumed only when the controller is editable, the overlay counter can
// advance, the binding is current and the captured generation equals the live generation. The
// token is never refreshed at release. Consumption is one synchronous call to
// edit.apply_batch_if_current: no deferred dispatch, optimistic edits or compensating undo.
// A rejected batch leaves the session untouched and the input state ready for retry or cancel.
package emaki_diagram_input

import dg "../diagram"
import edit "../diagram_edit"
import "core:mem"
import "core:slice"

one_op :: proc(ra: mem.Allocator, op: edit.Reducer_Op) -> ([]edit.Reducer_Op, Status) {
	ops, st := make_slice(edit.Reducer_Op, 1, ra)
	if st != .Ok {return nil, st}
	ops[0] = op
	return ops, .Ok
}

// Rust update_element: x, y, w, h, rot, both flips, complete adjustments and labels; every
// other field is preserved by omission.
update_element :: proc(
	el: ^edit.Element,
	x, y, w, h, rot: f64,
	fx, fy: bool,
	adj: []dg.Adj_Entry,
	labels: []edit.Label_Entry,
) -> edit.Update_Element {
	return edit.Update_Element{id = el.id, x = x, y = y, w = w, h = h, rot = rot, flip_x = fx, flip_y = fy, adj = adj, labels = labels}
}

// Labels with `slot` set to `text`, keeping siblings and the ascending key order.
with_label :: proc(ra: mem.Allocator, src: []edit.Label_Entry, slot, text: string) -> ([]edit.Label_Entry, Status) {
	found := -1
	for l, i in src {
		if l.key == slot {
			found = i
			break
		}
	}
	n := len(src)
	if found < 0 {
		m, ok := add_count(len(src), 1)
		if !ok {return nil, .Capacity}
		n = m
	}
	out, mst := make_slice(edit.Label_Entry, n, ra)
	if mst != .Ok {return nil, mst}
	if found >= 0 {
		copy(out, src)
		out[found].value = text
		return out, .Ok
	}
	pos := 0
	for pos < len(src) && src[pos].key < slot {
		pos += 1
	}
	copy(out[:pos], src[:pos])
	out[pos] = edit.Label_Entry {
		key   = slot,
		value = text,
	}
	copy(out[pos + 1:], src[pos:])
	return out, .Ok
}

map_failure :: proc(f: edit.Failure) -> Status {
	switch f {
	case .None:
		return .Invalid_Input
	case .Reducer:
		return .Reducer
	case .Out_Of_Memory:
		return .Allocation
	case .Generation_Exhausted:
		return .Generation_Exhausted
	case .Geometry:
		return .Geometry
	case .Invalid_Input:
		return .Invalid_Input
	case .Stale_Generation:
		return .Stale
	}
	return .Invalid_Input
}

// Applies a nonempty typed batch under the captured generation. On success: gestures and
// drafts are consumed, the selection is filtered in place against the new snapshot (cascade
// removals included) and the overlay changes. On failure the caller's input state is intact
// and `out.batch` carries the owned diagnostics.
commit_edit :: proc(c: ^Controller, live: Live, ops: []edit.Reducer_Op, token_gen: u64, out: ^Outcome, ra: mem.Allocator) -> Status {
	if !c.editable {return .Read_Only}
	if c.overlay_rev == max(u64) {return .Revision_Exhausted}
	if token_gen == 0 || token_gen != live.snap.generation || token_gen != c.gen_seen {return .Stale}
	sess := c.binding.session
	edit.apply_batch_if_current(sess, token_gen, ops, &out.batch, ra)
	out.has_batch = true
	if !out.batch.ok {return map_failure(out.batch.failure)}
	snap := edit.snapshot(sess)
	drag_destroy(c.allocator, &c.drag)
	draft_destroy(c.allocator, &c.draft)
	filter_selection(c, snap.doc)
	c.gen_seen = snap.generation
	c.has_sample = false
	c.dirty = true
	out.kind = .Batch
	out.doc_changed = true
	return .Ok
}

// Writes the draft: the element's first declared slot (or main) with siblings preserved, or a
// label-only connector update. Empty text is written.
commit_label :: proc(c: ^Controller, live: Live, out: ^Outcome, ra: mem.Allocator) -> Status {
	d := &c.draft
	if !d.active {return .Ok}
	if d.key != current_key(c, live) || d.serial != c.serial {
		draft_destroy(c.allocator, &c.draft)
		c.dirty = true
		return .Stale
	}
	s: Scope
	scope_init(&s, c.allocator)
	defer scope_destroy(&s)
	doc := live.snap.doc
	tb, tst := make_slice(u8, len(d.text), s.ra)
	if tst != .Ok {return tst}
	copy(tb, d.text[:])
	text := string(tb)
	ops: []edit.Reducer_Op
	ost := Status.Ok
	if !d.is_connector {
		i := find_doc_element(doc, d.id)
		if i < 0 || doc.elements[i].locked {
			draft_destroy(c.allocator, &c.draft)
			c.dirty = true
			return .Ok
		}
		el := &doc.elements[i]
		labels, lst := with_label(s.ra, el.labels, d.slot, text)
		if lst != .Ok {return lst}
		ops, ost = one_op(s.ra, update_element(el, el.x, el.y, el.w, el.h, el.rot, el.flip_x, el.flip_y, el.adj, labels))
	} else {
		if find_doc_connector(doc, d.id) < 0 {
			draft_destroy(c.allocator, &c.draft)
			c.dirty = true
			return .Ok
		}
		ops, ost = one_op(s.ra, edit.Update_Connector{id = d.id, label = text})
	}
	if ost != .Ok {return ost}
	return commit_edit(c, live, ops, d.key.generation, out, ra)
}

// Delete the selected connectors first, then unlocked elements in Cascade mode.
delete_selected :: proc(c: ^Controller, live: Live, out: ^Outcome, ra: mem.Allocator) -> Status {
	if !c.editable {return .Read_Only}
	doc := live.snap.doc
	nc := 0
	ne := 0
	for k in 0 ..< len(doc.connectors) {
		if _, in_sel := sel_find(c.selected[:], doc.connectors[k].id); in_sel {nc += 1}
	}
	for k in 0 ..< len(doc.elements) {
		if _, in_sel := sel_find(c.selected[:], doc.elements[k].id); in_sel && !doc.elements[k].locked {ne += 1}
	}
	if nc == 0 && ne == 0 {return .Ok}
	s: Scope
	scope_init(&s, c.allocator)
	defer scope_destroy(&s)
	ops, ost := make_list(edit.Reducer_Op, 2, s.ra)
	if ost != .Ok {return ost}
	if nc > 0 {
		ids, ist := make_slice(string, nc, s.ra)
		if ist != .Ok {return ist}
		n := 0
		for k in 0 ..< len(doc.connectors) {
			if _, in_sel := sel_find(c.selected[:], doc.connectors[k].id); in_sel {
				ids[n] = doc.connectors[k].id
				n += 1
			}
		}
		append(&ops, edit.Delete_Connectors{ids = ids})
	}
	if ne > 0 {
		ids, ist := make_slice(string, ne, s.ra)
		if ist != .Ok {return ist}
		n := 0
		for k in 0 ..< len(doc.elements) {
			if _, in_sel := sel_find(c.selected[:], doc.elements[k].id); in_sel && !doc.elements[k].locked {
				ids[n] = doc.elements[k].id
				n += 1
			}
		}
		append(&ops, edit.Delete_Elements{ids = ids, mode = .Cascade})
	}
	return commit_edit(c, live, ops[:], live.snap.generation, out, ra)
}

// Flip each unlocked selected element along one axis, in document order.
flip_selected :: proc(c: ^Controller, live: Live, horizontal: bool, out: ^Outcome, ra: mem.Allocator) -> Status {
	if !c.editable {return .Read_Only}
	doc := live.snap.doc
	n := 0
	for k in 0 ..< len(doc.elements) {
		if _, in_sel := sel_find(c.selected[:], doc.elements[k].id); in_sel && !doc.elements[k].locked {n += 1}
	}
	if n == 0 {return .Ok}
	s: Scope
	scope_init(&s, c.allocator)
	defer scope_destroy(&s)
	ops, ost := make_slice(edit.Reducer_Op, n, s.ra)
	if ost != .Ok {return ost}
	i := 0
	for k in 0 ..< len(doc.elements) {
		el := &doc.elements[k]
		if _, in_sel := sel_find(c.selected[:], el.id); in_sel && !el.locked {
			fx := !el.flip_x if horizontal else el.flip_x
			fy := el.flip_y if horizontal else !el.flip_y
			ops[i] = update_element(el, el.x, el.y, el.w, el.h, el.rot, fx, fy, el.adj, el.labels)
			i += 1
		}
	}
	return commit_edit(c, live, ops, live.snap.generation, out, ra)
}

// One undo or redo step through the session. Unavailable history changes nothing.
history_step :: proc(c: ^Controller, live: Live, redo: bool, out: ^Outcome) -> Status {
	if !c.editable {return .Read_Only}
	if c.overlay_rev == max(u64) {return .Revision_Exhausted}
	sess := c.binding.session
	info: edit.History_Info
	if redo {
		info = edit.redo(sess)
	} else {
		info = edit.undo(sess)
	}
	out.history = info
	switch info.status {
	case .Ok:
	case .Generation_Exhausted:
		return .Generation_Exhausted
	case .Out_Of_Memory:
		return .Allocation
	case .Invalid_Input:
		return .Invalid_Input
	case .Geometry:
		return .Geometry
	}
	out.kind = .Redo if redo else .Undo
	if info.changed {
		snap := edit.snapshot(sess)
		invalidate(c, snap.doc)
		c.gen_seen = snap.generation
		out.doc_changed = true
	}
	return .Ok
}

// Select every nonhidden element, locked elements and other scenes included.
select_all :: proc(c: ^Controller, live: Live) -> Status {
	doc := live.snap.doc
	s: Scope
	scope_init(&s, c.allocator)
	defer scope_destroy(&s)
	n := 0
	for k in 0 ..< len(doc.elements) {
		if !doc.elements[k].hidden {n += 1}
	}
	ids, mst := make_slice(string, n, s.ra)
	if mst != .Ok {return mst}
	i := 0
	for k in 0 ..< len(doc.elements) {
		if !doc.elements[k].hidden {
			ids[i] = doc.elements[k].id
			i += 1
		}
	}
	slice.sort(ids)
	sel, cst := sel_clone(c.allocator, nil)
	if cst != .Ok {return cst}
	for id in ids {
		if ist := sel_insert(c.allocator, &sel, id); ist != .Ok {
			list_free(c.allocator, &sel)
			return ist
		}
	}
	list_free(c.allocator, &c.selected)
	c.selected = sel
	c.dirty = true
	return .Ok
}
