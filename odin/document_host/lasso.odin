package document_host

import dv "../document_view"
import "../lasso"

// Stroke events with an Emitted selection transfer its ownership to the caller,
// who must call lasso.selection_destroy even if the Host is destroyed first.
// Coordinates are already checked, integral surface coordinates.
lasso_start :: proc(h: ^Host, point: lasso.Point) -> Result {
	s, err := enter(h)
	if err != .None { return Result{err = err} }
	defer leave(s)
	ev, e := dv.start(&s.view, point, s.publication_live)
	if e == .None {
		hop_clear(s)
		s.dragging = false
		s.pref_ok = false
	}
	return Result{err = from_dv(e), event = ev, redraw = e == .None}
}

lasso_move :: proc(h: ^Host, point: lasso.Point) -> Result {
	s, err := enter(h)
	if err != .None { return Result{err = err} }
	defer leave(s)
	e := dv.move(&s.view, point)
	return Result{err = from_dv(e), redraw = e == .None}
}

lasso_release :: proc(h: ^Host, point: lasso.Point) -> Result {
	s, err := enter(h)
	if err != .None { return Result{err = err} }
	defer leave(s)
	ev, e := dv.release(&s.view, point, s.publication_live)
	return Result{err = from_dv(e), event = ev, redraw = true}
}

// Delayed notifications carry both lifetime and stroke token. A retired Host
// or stroke cannot spend a tick on a newer stroke, even if tokens are reused.
lasso_retry :: proc(h: ^Host, lifetime_id, token: u64, tick: bool) -> Result {
	s, err := enter(h)
	if err != .None { return Result{err = err} }
	defer leave(s)
	st := dv.stroke(&s.view)
	if lifetime_id != s.lifetime || token == 0 || st.phase != .Pending || token != st.token {
		return {}
	}
	ev: lasso.Event
	e: dv.Error
	if tick {
		ev, e = dv.tick(&s.view, token, s.publication_live)
	} else {
		ev, e = dv.retry(&s.view, token, s.publication_live)
	}
	return Result{err = from_dv(e), event = ev, redraw = ev.kind != .None}
}

overlay_hit :: proc(h: ^Host, box: lasso.Box) -> bool {
	return h != nil && h.s != nil && !h.s.busy && dv.stroke_overlaps(&h.s.view, box)
}
