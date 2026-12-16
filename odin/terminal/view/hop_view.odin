#+build darwin
package terminal_view

import "core:math"
import "../../hop"
import text "../../../vendor/gekko/text"
import term ".."

// Hop capture. The scanner sees one synchronous read-only borrow of the session's own
// document through `session_document` (never a second editor) and the one measured
// visible row range that painting also uses. The chosen byte and the revision the labels
// were computed from go to term.session_jump, which rejects a stale revision.

// Word and Line scans finish synchronously. Borrow a shaped row only until
// end_row, so each additional word needs just a caret lookup.
@(private)
Hop_Scan :: struct {
	view:   ^View,
	row:    uint,
	entry:  ^Row_Entry,
	content: Content,
	digits: int,
	buckets: [][2]int,
	failed: bool,
}

@(private)
hop_begin_row :: proc(user: rawptr, row: uint, line_from: uint, line: string, has_lf: bool) -> bool {
	sc := (^Hop_Scan)(user)
	if sc.failed || row < sc.view.first || row >= sc.view.end {
		return false
	}
	sc.row = row
	return true
}

@(private)
hop_anchor :: proc(user: rawptr, local: int) -> (x: f32, visible: bool) {
	sc := (^Hop_Scan)(user)
	if sc.failed {
		return 0, false
	}
	if sc.entry == nil {
		sc.entry = view_row_entry(sc.view, sc.row)
	}
	e := sc.entry
	if e == nil || !e.line_ok {
		sc.failed = true
		return 0, false
	}
	caret, err := text.caret_at(&e.line, src_to_disp(&e.layout, local))
	if err != .None {
		sc.failed = true
		return 0, false
	}
	x = f32(caret.x)
	p, ok := hop_place(sc.view, sc.content, sc.row, x, sc.digits)
	cell := &sc.view.hop_cells
	return x, ok && hop_claim(sc.buckets, p, sc.digits * cell.w, cell.h)
}

@(private)
hop_end_row :: proc(user: rawptr) {
	sc := (^Hop_Scan)(user)
	sc.entry = nil
}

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
	content, cok := view_content(v)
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
	v.hop_selection = term.session_selection(s)
	v.hop_rows = {v.first, v.end}
	v.hop_scale = v.scale
	v.hop_scroll = {v.scroll_x, v.scroll_y}
	v.hop_size = {v.m.width, v.m.height}
	pw, ph := v.m.pixel_w, v.m.pixel_h
	if pw == 0 && ph == 0 {
		x, y := math.round(v.m.width * v.scale.x), math.round(v.m.height * v.scale.y)
		if finite(x) && finite(y) && x > 0 && y > 0 && x <= f64(MAX_PIXELS) && y <= f64(MAX_PIXELS) {
			pw, ph = int(x), int(y)
		}
	}
	v.hop_pixels = {pw, ph}
	if !pixels_ok(pw, ph) || !hop_measure(v) {
		term.session_end_owner(s)
		return .Error
	}
	buckets, berr := make([][2]int, 1 + int(pw) / v.hop_cells.w, v.allocator)
	if berr != nil {
		term.session_end_owner(s)
		return .Error
	}
	defer delete(buckets, v.allocator)
	sc := Hop_Scan{view = v, content = content, digits = 1, buckets = buckets}
	scan := hop.Scan {
		head     = v.hop_selection.head,
		row_from = v.first,
		row_to   = v.end,
		filter   = hop.Filter{user = &sc, begin_row = hop_begin_row, anchor = hop_anchor, end_row = hop_end_row},
	}
	kind := hop.Kind.Word if req == .Word else hop.Kind.Line
	// Determine the conservative label width before assigning ranks.
	targets, terr := make([dynamic]hop.Target, 0, 32, v.allocator)
	if terr != nil {
		term.session_end_owner(s)
		return .Error
	}
	defer delete(targets)
	if hop.scan_targets(&targets, term.session_document(s), scan, kind, 0) != .None || sc.failed {
		term.session_end_owner(s)
		return .Error
	}
	sc.digits = max(1, int(hop.label_depth(uint(len(targets)), len(hop.DEFAULT_KEYS))))
	for &bucket in buckets {
		bucket = {}
	}
	res, err := hop.session_start(&v.hop, term.session_document(s), kind, scan, v.hop_rev)
	if err != .None || sc.failed {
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
			c, ok := view_content(v)
			digits: Hop_Digits
			if !ok || !view_hop_check(v) || !hop_prepare(v, c, &digits) {
				view_hop_cancel(v)
				return .Error
			}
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
	live := hop_snapshot_live(v)
	if !live {
		view_hop_cancel(v)
	}
	return live
}

@(private)
hop_snapshot_live :: proc(v: ^View) -> bool {
	s := v.s
	return term.session_owner(s) == .Hop &&
		term.session_focused(s) &&
		term.session_revision(s) == v.hop_rev &&
		term.session_selection(s) == v.hop_selection &&
		v.hop_scale == v.scale &&
		v.hop_rows == [2]uint{v.first, v.end} &&
		v.hop_scroll == [2]f64{v.scroll_x, v.scroll_y} &&
		v.hop_size == [2]f64{v.m.width, v.m.height}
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
