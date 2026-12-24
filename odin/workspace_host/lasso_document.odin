#+build darwin
package emaki_workspace_host

// The Lasso toggle of the read-only Document pane. The stroke, its retry
// budget and the extraction belong to document_host. This file only routes
// pane events to it, keeps the emitted pick in the Surface for Command-C and
// paints the overlay. b.lasso.up stays false, so no editable path is armed.

import "base:runtime"
import "../lasso"
import sw "../strip_window"
import doc_host "../document_host"
import dec "./decision"

document_stroke_phase :: proc(b: ^Pane_Box) -> lasso.Phase {
	if !b.doc_ready {return .Idle}
	snap, ok := doc_host.snapshot(&b.doc_host)
	return snap.stroke.phase if ok else .Idle
}

// Ends a live stroke. The retained pick is left alone.
document_lasso_cancel :: proc(b: ^Pane_Box) {
	if document_stroke_phase(b) == .Idle {return}
	context.allocator = b.allocator
	_ = doc_host.dispatch(&b.doc_host, doc_host.Key_Input{special = .Escape})
}

document_pick_release :: proc(b: ^Pane_Box) {
	if b.doc_ready {
		context.allocator = b.allocator
		lasso.selection_destroy(&b.doc_surface.picked)
	}
	b.doc_lasso_done = false
}

// Takes ownership of an emitted selection and frees what is left.
document_lasso_event :: proc(b: ^Pane_Box, event: lasso.Event) {
	ev := event
	if ev.kind == .Emitted {
		lasso.selection_take(&b.doc_surface.picked, &ev.selection)
		b.doc_lasso_done = true
	}
	lasso.selection_destroy(&ev.selection)
}

document_stroke_point :: proc(b: ^Pane_Box, window: [2]f64) -> (lasso.Point, bool) {
	return lasso.local_point_from_window(window.x, window.y, b.body.x + DOC_PAD, b.body.y)
}

document_outside_window :: proc(ws: ^Workspace, p: [2]f64) -> bool {
	m := ws.metrics
	return m.width > 0 && m.height > 0 && !(p.x >= 0 && p.y >= 0 && p.x < f64(m.width) && p.y < f64(m.height))
}

document_lasso_pointer :: proc(b: ^Pane_Box, phase: sw.Pointer_Phase, window: [2]f64) -> sw.Reply {
	context.allocator = b.allocator
	point, valid := document_stroke_point(b, window)
	if phase == .Down {
		document_lasso_cancel(b)
		if !valid || !document_prepare(b) {return {handled = true}}
		if doc_host.dispatch(&b.doc_host, doc_host.Focus(true)).err != .None {return {handled = true}}
		if doc_host.set_selection16(&b.doc_host, {}, false).err != .None {return {handled = true}}
		document_pick_release(b)
		if doc_host.lasso_start(&b.doc_host, point).err != .None {return {handled = true, damage = true}}
		b.doc_drag = true
		return {handled = true, damage = true, capture = .Acquire}
	}
	// Samples beyond the pane belong to the stroke, but a release beyond the
	// window abandons it.
	if !valid || phase == .Up && document_outside_window(b.ws, window) {
		document_lasso_cancel(b)
		b.doc_drag = false
		return {handled = true, damage = true, capture = .Release}
	}
	if phase == .Move {
		r := doc_host.lasso_move(&b.doc_host, point)
		return {handled = true, damage = r.redraw}
	}
	r := doc_host.lasso_release(&b.doc_host, point)
	b.doc_drag = false
	document_lasso_event(b, r.event)
	if r.err != .None {document_lasso_cancel(b)}
	return {handled = true, damage = true, capture = .Release}
}

// Only a successfully prepared frame may spend a tick. The retry without a
// tick can already settle the stroke, and then no tick is spent.
document_lasso_settle :: proc(b: ^Pane_Box) {
	snap, ok := doc_host.snapshot(&b.doc_host)
	if !ok || snap.stroke.phase != .Pending {return}
	context.allocator = b.allocator
	id := doc_host.lifetime(&b.doc_host)
	for tick in ([2]bool{false, true}) {
		r := doc_host.lasso_retry(&b.doc_host, id, snap.stroke.token, tick)
		if r.event.kind != .None {
			document_lasso_event(b, r.event)
			break
		}
		if r.err != .None {
			document_lasso_cancel(b)
			break
		}
	}
	// Either another frame spends the remaining tick or the chrome shows the result.
	if b.ws.app != nil {sw.host_damage(&b.ws.app.host)}
}

// While a polygon is open it shades what it overlaps. Afterwards it shades
// the retained pick.
document_lasso_paint :: proc(b: ^Pane_Box, c: ^sw.Canvas) {
	if !b.lasso.on {return}
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	s := &b.doc_surface
	_, _, polygon := doc_host.overlay_segment(&b.doc_host, 1)
	if !polygon && !b.doc_lasso_done && document_stroke_phase(b) == .Idle {return}
	inner := dec.Rect{b.body.x + DOC_PAD, b.body.y, f64(s.width), f64(s.height)}
	clip := dec.rect_intersect(dec.rect_intersect(inner, b.body), b.body_clip)
	if dec.rect_empty(clip) {return}
	saved := c.clip
	defer c.clip = saved
	c.clip = to_sw_rect(clip)
	if polygon || b.doc_lasso_done {
		if frame, ok := doc_host.frame(&b.doc_host, s.stamp); ok {
			for t in frame.targets {
				if polygon {
					if !doc_host.overlay_hit(&b.doc_host, t.box) {continue}
				} else if !lasso.selection_marks(&s.picked, t) {continue}
				r := sw.Rect{inner.x + f64(t.box.x0), inner.y + f64(t.box.y0), f64(i64(t.box.x1) - i64(t.box.x0)), f64(i64(t.box.y1) - i64(t.box.y0))}
				_ = sw.canvas_fill(c, r, LASSO_HIT)
			}
		}
	}
	dots := 0
	for i := 0; ; i += 1 {
		a, z, found := doc_host.overlay_segment(&b.doc_host, i)
		if !found || !lasso_segment_paint(c, inner.x, inner.y, a, z, &dots) {break}
	}
}
