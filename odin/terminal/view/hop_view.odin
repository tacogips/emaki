#+build darwin
package terminal_view

import "../../hop"
import text "../../../vendor/gekko/text"
import term ".."

// Hop capture. The scanner sees one synchronous read-only borrow of the session's own
// document through `session_document` (never a second editor) and the one measured
// visible row range that painting also uses. The chosen byte and the revision the labels
// were computed from go to term.session_jump, which rejects a stale revision.

@(private)
hop_begin_row :: proc(user: rawptr, row: uint, line_from: uint, line: string, has_lf: bool) -> bool {
	v := (^View)(user)
	if row >= v.first && row < v.end {
		v.hop_row = row
		return true
	}
	return false
}

@(private)
hop_anchor :: proc(user: rawptr, local: int) -> (x: f32, visible: bool) {
	v := (^View)(user)
	e := view_row_entry(v, v.hop_row)
	if e == nil || !e.line_ok {
		return 0, false
	}
	c, ok := view_content(v)
	if !ok {
		return 0, false
	}
	caret, err := text.caret_at(&e.line, src_to_disp(&e.layout, local))
	if err != .None {
		return 0, false
	}
	sx := caret.x - v.scroll_x
	return f32(caret.x), sx >= 0 && sx <= c.w
}

@(private)
hop_end_row :: proc(user: rawptr) {}

// view_hop_start begins a capture after the host has already granted the Normal-mode
// transitions. The core grants the Hop owner (focus, Normal, no prompt or prefix).
view_hop_start :: proc(v: ^View, req: term.Hop_Request) -> Hop_Outcome {
	s := v.s
	if req == .None {
		return .Refused
	}
	if v.hop_active {
		view_hop_cancel(v)
	}
	if !term.session_begin_owner(s, .Hop) {
		return .Refused
	}
	_, cok := view_content(v)
	if !cok || !v.font_ok {
		term.session_end_owner(s) // zero-sized targets are suspended
		return .Empty
	}
	view_sync(v)
	view_clamp(v)
	if v.end <= v.first {
		term.session_end_owner(s)
		return .Empty
	}
	v.hop_rev = term.session_revision(s)
	v.hop_head = term.session_selection(s).head
	v.hop_scroll = {v.scroll_x, v.scroll_y}
	v.hop_size = {v.m.width, v.m.height}
	scan := hop.Scan {
		head     = v.hop_head,
		row_from = v.first,
		row_to   = v.end,
		filter   = hop.Filter{user = v, begin_row = hop_begin_row, anchor = hop_anchor, end_row = hop_end_row},
	}
	kind := hop.Kind.Word if req == .Word else hop.Kind.Line
	res, err := hop.session_start(&v.hop, term.session_document(s), kind, scan, v.hop_rev)
	if err != .None {
		hop.session_cancel(&v.hop)
		term.session_end_owner(s)
		return .Error
	}
	return hop_apply(v, res, true)
}

@(private)
hop_apply :: proc(v: ^View, res: hop.Result, starting: bool) -> Hop_Outcome {
	s := v.s
	switch res.kind {
	case .Jump:
		st := term.session_jump(s, res.byte, v.hop_rev)
		hop.session_cancel(&v.hop)
		v.hop_active = false
		view_sync(v) // reveals the new head
		return .Jumped if st == .Applied else .Cancelled
	case .Cancel:
		hop.session_cancel(&v.hop)
		v.hop_active = false
		if term.session_owner(s) == .Hop {
			term.session_end_owner(s)
		}
		return .Empty if res.reason == .Empty else .Cancelled
	case .Pending:
		if hop.session_phase(&v.hop) == .Choosing {
			v.hop_active = true
			return .Started if starting else .Narrowed
		}
		hop.session_cancel(&v.hop)
		v.hop_active = false
		term.session_end_owner(s)
		return .Cancelled
	}
	return .Cancelled
}

// view_hop_check cancels the capture when anything the labels described has changed:
// revision, selection, viewport, size, focus or owner. Returns whether it is still live.
view_hop_check :: proc(v: ^View) -> bool {
	if !v.hop_active {
		return false
	}
	s := v.s
	live :=
		term.session_owner(s) == .Hop &&
		term.session_focused(s) &&
		term.session_revision(s) == v.hop_rev &&
		term.session_selection(s).head == v.hop_head &&
		v.hop_scroll == [2]f64{v.scroll_x, v.scroll_y} &&
		v.hop_size == [2]f64{v.m.width, v.m.height}
	if !live {
		view_hop_cancel(v)
	}
	return live
}

// view_hop_feed gives Hop one scalar. Escape, a miss or any stale input cancels.
view_hop_feed :: proc(v: ^View, r: rune) -> Hop_Outcome {
	if !v.hop_active {
		return .Refused
	}
	if !view_hop_check(v) {
		return .Cancelled
	}
	res, err := hop.session_feed(&v.hop, term.session_document(v.s), r, v.hop_rev)
	if err != .None {
		view_hop_cancel(v)
		return .Error
	}
	return hop_apply(v, res, false)
}

// view_hop_cancel ends the capture on the view side and in the core (idempotent).
view_hop_cancel :: proc(v: ^View) {
	hop.session_cancel(&v.hop)
	v.hop_active = false
	if term.session_owner(v.s) == .Hop {
		term.session_end_owner(v.s)
	}
}

// Number of live targets while labels are showing.
view_hop_count :: proc(v: ^View) -> uint {
	return hop.session_count(&v.hop) if v.hop_active else 0
}
