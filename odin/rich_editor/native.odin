#+build darwin
package rich_editor

// Native text-client bridge: one Gekko ime.Session bound to the panel through a checked
// single-line projection of the document around the head.
//
// The session owns the NSTextInputClient state machine (marked range, rollback, validation of
// native ranges). This bridge translates each accepted session change into one Panel event,
// using the replacement request captured BEFORE delivery (never inferred from common prefixes
// of repeated text), then verifies that the session and the panel agree. Disagreement is
// repaired after the delivery from the authoritative panel state; a failed repair disables
// input and reports Native. Selector edits (arrow keys, deletes) are queued while a delivery
// is open and applied when the outer delivery ends.
//
// The route in window.odin and the offscreen tests call the bridge_* procedures, which perform
// the bracket around the ime.Session functions.

import "../key_rules"
import "base:runtime"
import cf "../caret_follow"
import "core:strings"
import "core:unicode/utf8"
import ime "../../vendor/gekko/ime"
import window "../../vendor/gekko/window"
import rc "../rich_commands"
import rl "../rich_layout"
import document "../document"

Screen :: struct {
	user:        rawptr,
	to_screen:   proc(user: rawptr, r: rl.Rect) -> (ime.Rect, bool),
	from_screen: proc(user: rawptr, p: ime.Point) -> (rl.Point, bool),
}

@(private)
Op :: enum u8 {
	Mark,
	Commit,
	Unmark,
	Cancel,
	Command,
}

Bridge :: struct {
	panel:       ^Panel,
	allocator:   runtime.Allocator,
	session:     ime.Session,
	inited:      bool,
	screen:      Screen,
	clipboard:   Clipboard,
	notify:      proc(user: rawptr, r: Result),
	invalidate:  proc(user: rawptr),
	user:        rawptr,
	proj:        Projection,
	target:      rc.Optional_Range, // the captured replacement in document units
	in_delivery: bool,
	quiet:       bool, // hooks are ignored while repairing
	op:          Op,
	repl, rel:   ime.Range,
	payload:     string,
	acc:         Result,
	queue:       [dynamic]Event,
	diverged:    bool,
	reproject:   bool, // the delivery went straight through the panel: skip the agreement check
	dead:        bool,
	repairs:     int,
	cross:       bool, // implicit replacement of a selection outside the projected line
	cross_comp:  bool, // the active composition replaced a multiline selection (session was reseeded)
	cross_serial: u64, // panel serial of the composition that cross_comp describes
}

bridge_init :: proc(b: ^Bridge, panel: ^Panel, screen: Screen, allocator := context.allocator) -> Error {
	if b == nil || panel == nil || !panel.ready || b.inited {
		return .Invalid
	}
	b^ = {}
	b.panel = panel
	b.allocator = allocator
	b.screen = screen
	b.queue = make([dynamic]Event, 0, 4, allocator)
	text, lo, hi := projection_of(b)
	hooks := ime.Hooks {
		changed = bridge_changed,
		command = bridge_command,
		caret   = bridge_caret,
		hit     = bridge_hit,
	}
	if e := ime.session_init(&b.session, text, lo, hi, hooks, b, allocator); e != .None {
		delete(b.queue)
		b^ = {}
		return .Native
	}
	b.inited = true
	return .None
}

// bridge_destroy refuses an open delivery. The view must be detached first.
bridge_destroy :: proc(b: ^Bridge) -> Error {
	if b == nil || !b.inited {
		return .None
	}
	if b.in_delivery {
		return .Busy
	}
	if e := ime.session_destroy(&b.session); e != .None {
		return .Busy
	}
	delete(b.queue)
	b^ = {}
	return .None
}

// The projected line, and the selection inside it. A selection not fully inside the line
// projects as a collapsed head.
@(private)
projection_of :: proc(b: ^Bridge) -> (text: string, lo, hi: int) {
	o := owner(b.panel)
	full := rc.text(o)
	sel := rc.selection(o)
	b.proj = project(full, sel.head)
	a, e := document.selection_from(sel), document.selection_to(sel)
	if a >= b.proj.from && e <= b.proj.to {
		return full[b.proj.from:b.proj.to], int(a - b.proj.base), int(e - b.proj.base)
	}
	h := int(sel.head - b.proj.base)
	return full[b.proj.from:b.proj.to], h, h
}

// The document bytes that queries and explicit native ranges address: the session's line, or
// every line of an idle selection that crosses a line end.
@(private)
answer_projection :: proc(b: ^Bridge) -> Projection {
	if b.dead || b.in_delivery || b.quiet || b.panel.comp.active || ime.has_marked_text(&b.session) || selection_inside(b) {
		return b.proj
	}
	o := owner(b.panel)
	full, sel := rc.text(o), rc.selection(o)
	first := project(full, document.selection_from(sel))
	last := project(full, document.selection_to(sel))
	if last.to - first.from > 2 * PROJECTION_WINDOW {
		return b.proj
	}
	return Projection{base = first.base, from = first.from, to = last.to}
}

// The document of native queries. lifetime: borrowed until the next edit of the panel or session.
bridge_view :: proc(b: ^Bridge) -> ime.View {
	p := answer_projection(b)
	if p == b.proj {
		return ime.session_read(&b.session)
	}
	o := owner(b.panel)
	sel := rc.selection(o)
	return ime.View {
		text = rc.text(o)[p.from:p.to],
		sel_lo = int(document.selection_from(sel) - p.base),
		sel_hi = int(document.selection_to(sel) - p.base),
	}
}

// ime.Route.snapshot of a session whose user is a Bridge.
bridge_snapshot :: proc(user: rawptr) -> (ime.View, bool) {
	b := (^Bridge)(user)
	if b == nil || !b.inited {return {}, false}
	return bridge_view(b), true
}

@(private)
Native_Target :: struct {
	line:   ime.Range, // what the session is given
	target: rc.Optional_Range, // what the panel is given, in document units
	cross:  bool, // the replaced text is not inside the session's line
}

// Resolves a native replacement range once, before the delivery changes anything.
@(private)
native_target :: proc(b: ^Bridge, repl: ime.Range) -> (t: Native_Target, ok: bool) {
	if ime.is_missing(repl) {
		return {line = repl, cross = !b.panel.comp.active && !selection_inside(b)}, true
	}
	p := answer_projection(b)
	r, err := checked_native_range(bridge_view(b).text, repl.location, repl.length)
	if err != .None {return {}, false}
	full := rc.text(owner(b.panel))
	base := rc.byte_to_utf16(full, p.base)
	if base > max(uint) - r.to {return {}, false}
	t.target = {true, {base + r.from, base + r.to}}
	if p == b.proj {
		t.line = repl
		return t, true
	}
	bytes := rc.utf16_range_to_bytes(full, t.target.value)
	if bytes.from >= b.proj.from && bytes.to <= b.proj.to {
		t.line = {t.target.value.from - rc.byte_to_utf16(full, b.proj.base), repl.length}
		return t, true
	}
	t.line, t.cross = ime.MISSING, true
	return t, true
}

@(private)
selection_inside :: proc(b: ^Bridge) -> bool {
	o := owner(b.panel)
	sel := rc.selection(o)
	return document.selection_from(sel) >= b.proj.from && document.selection_to(sel) <= b.proj.to
}

// refresh_cross drops the reseeded-composition flag once the composition it describes is gone
// or has been replaced by another one (a new composition start advances the panel serial).
@(private)
refresh_cross :: proc(b: ^Bridge) {
	if b.cross_comp && (!b.panel.comp.active || b.panel.serial != b.cross_serial) {
		b.cross_comp = false
	}
}

// bridge_sync makes the idle session mirror the panel. A composing session tracks the panel
// through its own transitions and is left alone; a session still marked after the panel ended
// the composition (focus loss, undo, pointer) is unmarked quietly first.
bridge_sync :: proc(b: ^Bridge) -> Error {
	if b == nil || !b.inited || b.dead {
		return .Native if b != nil && b.dead else .None
	}
	if b.in_delivery {
		return .Busy
	}
	refresh_cross(b)
	if b.panel.comp.active {
		// The active session keeps its original base but marked replacements
		// change the length of the projected line used by hit and caret queries.
		if !consistent(b) {return .Native}
		b.proj.to = b.proj.from + uint(len(ime.session_read(&b.session).text))
		return .None
	}
	b.cross_comp = false
	if ime.has_marked_text(&b.session) {
		b.quiet = true
		_ = ime.unmark(&b.session)
		b.quiet = false
	}
	text, lo, hi := projection_of(b)
	if e := ime.session_reset(&b.session, text, lo, hi); e != .None {
		b.dead = true
		b.panel.input_dead = true
		return .Native
	}
	return .None
}

// ---------------------------------------------------------------------------
// Delivery bracket

// delivery_gate is the readiness check shared by begin_native and the route, which runs
// it before converting the transient NSString so a refused delivery never pays for (or fails on)
// the conversion.
@(private)
delivery_gate :: proc(b: ^Bridge) -> ime.Error {
	if b == nil || !b.inited || b.dead {
		return .Not_Ready
	}
	if b.in_delivery || b.panel.busy != 0 {
		return .Busy
	}
	if !input_open(b.panel) || b.panel.input_dead {
		return .Not_Ready // unfocused and late deliveries have no effect
	}
	return .None
}

@(private)
begin_native :: proc(b: ^Bridge, op: Op, repl, rel: ime.Range, payload: string) -> ime.Error {
	if e := delivery_gate(b); e != .None {
		return e
	}
	at, valid := native_target(b, repl)
	if !valid {
		return .Invalid_Range // wrap, overflow, outside the answered text or a scalar cut
	}
	// Copy the transient payload first: a failed copy must never become an empty payload that
	// the panel would apply as a deletion.
	refresh_cross(b)
	owned, aerr := strings.clone(payload, b.allocator)
	if aerr != nil {
		return .Allocation
	}
	b.in_delivery = true
	b.op = op
	b.repl = at.line
	b.target = at.target
	b.rel = rel
	b.diverged = false
	b.payload = owned
	// A cross-line implicit replacement is routed to the whole document selection by the panel
	// while the session only sees the collapsed head: the projection is rebuilt afterwards.
	b.cross = (op == .Mark || op == .Commit) && at.cross
	return .None
}

@(private)
merge_result :: proc(a: ^Result, b: Result) {
	a.handled |= b.handled
	a.changed |= b.changed
	a.selection_changed |= b.selection_changed
	a.input_changed |= b.input_changed
	a.request_focus |= b.request_focus
	a.redraw |= b.redraw
	a.submitted |= b.submitted
	if a.err == .None {
		a.err = b.err
	}
}

// consistent: the session text, mark and selection equal the panel's projection.
@(private)
consistent :: proc(b: ^Bridge) -> bool {
	o := owner(b.panel)
	full := rc.text(o)
	v := ime.session_read(&b.session)
	n := uint(len(v.text))
	if b.proj.from + n > uint(len(full)) || full[b.proj.from:b.proj.from + n] != v.text {
		return false
	}
	if v.has_mark != b.panel.comp.active {
		return false
	}
	if v.has_mark {
		// The session mark is the preview's own mark, which may be a sub-range of the
		// composition interval after an explicit replacement inside it.
		m := rc.marked_text_range(o)
		if !m.present {
			return false
		}
		mb := rc.utf16_range_to_bytes(full, m.value)
		if mb.from < b.proj.base || uint(v.mark_lo) != mb.from - b.proj.base || uint(v.mark_hi) != mb.to - b.proj.base {
			return false
		}
	}
	sel := rc.selection(o)
	lo, hi := document.selection_from(sel), document.selection_to(sel)
	if lo >= b.proj.base && hi <= b.proj.base + n {
		return uint(v.sel_lo) == lo - b.proj.base && uint(v.sel_hi) == hi - b.proj.base
	}
	return true
}

// repair discards the preview and resets the session from the authoritative panel state.
@(private)
repair :: proc(b: ^Bridge) {
	b.repairs += 1
	b.cross_comp = false
	b.quiet = true
	r := dispatch(b.panel, Event{kind = .Cancel})
	merge_result(&b.acc, r)
	if ime.has_marked_text(&b.session) {
		_ = ime.cancel(&b.session)
	}
	b.quiet = false
	text, lo, hi := projection_of(b)
	if e := ime.session_reset(&b.session, text, lo, hi); e != .None {
		b.dead = true
		b.panel.input_dead = true
		b.acc.err = .Native
	}
	b.acc.input_changed = true
	b.acc.selection_changed = true
	b.acc.redraw = true
}

@(private)
end_native :: proc(b: ^Bridge) -> Result {
	b.in_delivery = false
	delete(b.payload, b.allocator)
	b.payload = ""
	cross, op := b.cross, b.op
	b.cross = false
	switch {
	case b.dead || b.reproject:
	case cross && (op == .Commit || (op == .Mark && !b.panel.comp.active)) && !b.diverged:
	// The panel replaced the whole selection; the idle resync below reprojects the session.
	case cross && op == .Mark && !b.diverged && b.panel.comp.active:
		if reseed(b) {
			b.cross_comp = true
			b.cross_serial = b.panel.serial
		} else {
			repair(b)
		}
	case b.cross_comp && op == .Cancel && !b.diverged && !b.panel.comp.active:
	// The panel restored the multiline document while the session rolled back to the reseeded
	// line: the idle resync below reprojects the session instead of treating this as divergence.
	case b.diverged || !consistent(b):
		repair(b)
	}
	refresh_cross(b)
	b.reproject = false
	// Selector edits queued during the delivery run now, in order.
	for i := 0; i < len(b.queue); i += 1 {
		r := dispatch(b.panel, b.queue[i], b.clipboard)
		merge_result(&b.acc, r)
	}
	clear(&b.queue)
	if !b.dead {
		if bridge_sync(b) != .None {
			b.acc.err = .Native
		}
	}
	r := b.acc
	b.acc = {}
	if (r.changed || r.selection_changed || r.input_changed) && b.invalidate != nil {
		b.invalidate(b.user)
	}
	if b.notify != nil {
		b.notify(b.user, r)
	}
	return r
}

// reseed rebuilds the session around the preview after a cross-line implicit mark: the panel
// replaced the whole document selection by the marked text, so the session (which only saw the
// collapsed head) is reset to the new line without the payload and marked again.
@(private)
reseed :: proc(b: ^Bridge) -> bool {
	o := owner(b.panel)
	full := rc.text(o)
	m := rc.marked_text_range(o)
	if !m.present {
		return false
	}
	mb := rc.utf16_range_to_bytes(full, m.value)
	proj := project(full, mb.from)
	if mb.to > proj.to || mb.to < mb.from {
		return false
	}
	line := full[proj.from:proj.to]
	lo, hi := int(mb.from - proj.base), int(mb.to - proj.base)
	rest, cerr := strings.concatenate({line[:lo], line[hi:]}, context.temp_allocator)
	if cerr != nil {
		return false
	}
	b.quiet = true
	defer b.quiet = false
	if ime.has_marked_text(&b.session) {
		_ = ime.cancel(&b.session)
	}
	if ime.session_reset(&b.session, rest, lo, lo) != .None {
		return false
	}
	b.proj = proj
	if ime.mark_text(&b.session, line[lo:hi], b.rel, ime.MISSING) != .None {
		return false
	}
	return consistent(b)
}

// change_matches verifies that the session changed exactly the requested interval: the
// prefix before it and the suffix after it are unchanged.
@(private)
change_matches :: proc(b: ^Bridge, kind: ime.Change_Kind, old, new: ime.View) -> bool {
	switch kind {
	case .Unmark:
		return old.text == new.text
	case .Cancel:
		return true
	case .Mark, .Commit:
		a, e: int
		if ime.is_missing(b.repl) {
			if old.has_mark {
				a, e = old.mark_lo, old.mark_hi
			} else {
				a, e = old.sel_lo, old.sel_hi
			}
		} else {
			r, err := checked_native_range(old.text, b.repl.location, b.repl.length)
			if err != .None {
				return false
			}
			bytes := rc.utf16_range_to_bytes(old.text, r)
			a, e = int(bytes.from), int(bytes.to)
		}
		if a < 0 || e < a || e > len(old.text) {
			return false
		}
		suffix := len(old.text) - e
		if len(new.text) < a + suffix {
			return false
		}
		return new.text[:a] == old.text[:a] && new.text[len(new.text) - suffix:] == old.text[e:]
	}
	return false
}

// The session accepted a change: forward the captured request to the panel.
@(private)
bridge_changed :: proc(user: rawptr, kind: ime.Change_Kind, old, new: ime.View) {
	b := (^Bridge)(user)
	if b.quiet || !b.in_delivery {
		return
	}
	if !change_matches(b, kind, old, new) {
		b.diverged = true // never forward a change that is not the captured request
		return
	}
	ev: Event
	switch kind {
	case .Mark:
		ev = Event{kind = .Mark, text = b.payload, target = b.target}
		if b.rel.location != ime.NOT_FOUND {
			if b.rel.length > max(uint) - b.rel.location {
				b.diverged = true
				return
			}
			ev.relative = rc.Optional_Range{true, rc.UTF16_Range{b.rel.location, b.rel.location + b.rel.length}}
		}
	case .Commit:
		ev = Event{kind = .Commit, text = b.payload, target = b.target}
	case .Unmark:
		ev = Event{kind = .Unmark}
	case .Cancel:
		ev = Event{kind = .Cancel}
	}
	r := dispatch(b.panel, ev, b.clipboard)
	merge_result(&b.acc, r)
	if r.err != .None {
		b.diverged = true
	}
	if !b.cross {
		// Callbacks inside the delivery must see the new line, not the one from before.
		b.proj.to = b.proj.from + uint(len(new.text))
	}
}

// Queues the panel event for a selector; applied when the outer delivery ends.
@(private)
bridge_command :: proc(user: rawptr, sel: rawptr) -> bool {
	b := (^Bridge)(user)
	ev, ok := selector_event(ime.selector_name(sel))
	if !ok {
		return false
	}
	if _, aerr := append(&b.queue, ev); aerr != nil {
		// The edit is not silently dropped: the delivery reports the allocation failure and the
		// selector is claimed so the default AppKit handling does not act on stale state.
		if b.acc.err == .None {
			b.acc.err = .Allocation
		}
		return true
	}
	return true
}

// The panel's key for an editing selector. Word moves, deleteWordForward: and document moves
// stay unmapped.
@(private)
selector_event :: proc(name: string) -> (Event, bool) {
	command, ok := ime.edit_command(name)
	if !ok {
		return {}, false
	}
	key: string
	mods: window.Modifiers
	#partial switch command.op {
	case .Left:
		key = "left"
	case .Right:
		key = "right"
	case .Up:
		key = "up"
	case .Down:
		key = "down"
	case .Line_Start, .Paragraph_Start:
		key = "home"
	case .Line_End, .Paragraph_End:
		key = "end"
	case .Delete_Backward:
		key = "backspace"
	case .Delete_Forward:
		key = "delete"
	case .Delete_To_Line_End, .Delete_To_Paragraph_End:
		key, mods = "k", {.Control}
	case .Delete_To_Line_Start, .Delete_To_Paragraph_Start:
		key, mods = "u", {.Control}
	case .Delete_Word_Backward:
		key, mods = "w", {.Control}
	case .Newline:
		key = "enter"
	case .Tab:
		key = "tab"
	case .Select_All:
		key, mods = "a", {.Command}
	case:
		return {}, false
	}
	if command.extend {
		mods += {.Shift}
	}
	return Event{kind = .Key, key = key, mods = mods}, true
}

// Caret rectangle for a local byte span, in screen points. Native hooks lay out
// synchronously first and fail closed.
@(private)
bridge_caret :: proc(user: rawptr, v: ime.View, lo, hi: int) -> (rect: ime.Rect, actual_hi: int, ok: bool) {
	b := (^Bridge)(user)
	p := b.panel
	if b.dead || p.input_dead || lo < 0 || hi < lo || b.screen.to_screen == nil {
		return {}, 0, false
	}
	if p.busy == 0 {
		if layout(p) != .None {
			return {}, 0, false
		}
	}
	text := rc.text(owner(p))
	at := answer_projection(b)
	dlo, ok1 := local_to_document(at, uint(lo))
	dhi, ok2 := local_to_document(at, uint(hi))
	if !ok1 || !ok2 || dhi > uint(len(text)) {
		return {}, 0, false
	}
	units := rc.UTF16_Range{rc.byte_to_utf16(text, dlo), rc.byte_to_utf16(text, dhi)}
	r, covered, found := bounds_for_range_ex(p, units)
	if !found && cf.inside_mark(v, lo, hi) {
		r, found = edge_caret(p, dlo)
		covered = units.to
	}
	if !found {
		return {}, 0, false
	}
	screen, sok := b.screen.to_screen(b.screen.user, r)
	if !sok {
		return {}, 0, false
	}
	// Report the endpoint the fragment really covers (a wrapped request ends at its first row).
	actual := hi
	if covered < units.to {
		cb := rc.utf16_to_byte(text, covered)
		if local, lok := document_to_local(at, cb); lok && int(local) >= lo {
			actual = int(local)
		}
	}
	return screen, actual, true
}

// Local byte offset for a screen point, only when representable in the projection.
@(private)
bridge_hit :: proc(user: rawptr, v: ime.View, pt: ime.Point) -> (offset: int, ok: bool) {
	b := (^Bridge)(user)
	p := b.panel
	if b.dead || p.input_dead || b.screen.from_screen == nil {
		return 0, false
	}
	wp, wok := b.screen.from_screen(b.screen.user, pt)
	if !wok {
		return 0, false
	}
	if p.busy == 0 && layout(p) != .None {
		return 0, false
	}
	units, found := character_index(p, wp)
	if !found {
		return 0, false
	}
	byte := rc.utf16_to_byte(rc.text(owner(p)), units)
	local, lok := document_to_local(answer_projection(b), byte)
	if !lok {
		return 0, false
	}
	return int(local), true
}

// ---------------------------------------------------------------------------
// Transactions (the bodies of the native deliveries)

// bridge_mark is setMarkedText:selectedRange:replacementRange:.
bridge_mark :: proc(b: ^Bridge, payload: string, selected, repl: ime.Range) -> (ime.Error, Result) {
	if e := begin_native(b, .Mark, repl, selected, payload); e != .None {
		return e, {}
	}
	err := ime.mark_text(&b.session, payload, selected, b.repl)
	return err, end_native(b)
}

// bridge_insert is insertText:replacementRange:. A multiline payload cannot enter the
// single-line session: it goes straight through the panel and the session is reprojected.
bridge_insert :: proc(b: ^Bridge, payload: string, repl: ime.Range) -> (ime.Error, Result) {
	if b != nil && b.inited && b.panel.comp.active {
		if c := key_rules.control_text(payload); c != .Text {return bridge_control(b, c)}
	}
	if strings.contains_rune(payload, '\n') {
		if b == nil || !b.inited || b.dead || !input_open(b.panel) || b.panel.input_dead {
			return .Not_Ready, {}
		}
		if b.in_delivery || b.panel.busy != 0 {
			return .Busy, {}
		}
		if !utf8.valid_string(payload) {
			return .Invalid_UTF8, {}
		}
		// The explicit range is validated against the session line exactly like the
		// single-line path, before any arithmetic with the projection base.
		at, valid := native_target(b, repl)
		if !valid {
			return .Invalid_Range, {}
		}
		b.in_delivery = true
		b.op = .Commit
		ev := Event{kind = .Commit, text = payload, target = at.target}
		r := dispatch(b.panel, ev, b.clipboard)
		merge_result(&b.acc, r)
		b.reproject = true
		b.payload = ""
		err := ime.Error.None
		#partial switch r.err {
		case .None:
		case .Allocation:
			err = .Allocation
		case:
			err = .Invalid_Range
		}
		return err, end_native(b)
	}
	if e := begin_native(b, .Commit, repl, ime.MISSING, payload); e != .None {
		return e, {}
	}
	err := ime.insert_text(&b.session, payload, b.repl)
	return err, end_native(b)
}

bridge_unmark :: proc(b: ^Bridge) -> (ime.Error, Result) {
	if e := begin_native(b, .Unmark, ime.MISSING, ime.MISSING, ""); e != .None {
		return e, {}
	}
	// Settle the owner before the session publishes its end. A refusal keeps both marks.
	if ime.has_marked_text(&b.session) {
		if b.session.busy != 0 {return .Busy, end_native(b)}
		r := dispatch(b.panel, Event{kind = .Unmark}, b.clipboard)
		merge_result(&b.acc, r)
		if r.err != .None {
			err: ime.Error = .Rejected
			if r.err == .Allocation {err = .Allocation}
			return err, end_native(b)
		}
		// Equal-text settlement can collapse the selection that unmark keeps.
		b.reproject = r.selection_changed
	}
	b.quiet = true
	err := ime.unmark(&b.session)
	b.quiet = false
	return err, end_native(b)
}

// Settle the mark and move behind it before executing the separate edit.
bridge_control :: proc(b: ^Bridge, c: key_rules.Control) -> (ime.Error, Result) {
	if b == nil || !b.inited {return .Not_Ready, {}}
	r: Result
	if b.panel.comp.active {
		end := rc.byte_to_utf16(rc.text(owner(b.panel)), b.panel.comp.ins.to)
		err, unmarked := bridge_unmark(b)
		if err != .None {return err, unmarked}
		r = unmarked
		merge_result(&r, dispatch(b.panel, {kind = .Select, target = {true, {end, end}}}, b.clipboard))
	}
	name := "enter" if c == .Newline else "tab" if c == .Tab else ""
	if name != "" {
		merge_result(&r, dispatch(b.panel, {kind = .Key, key = name}, b.clipboard))
	}
	err := bridge_sync(b)
	if err != .None {return .Rejected, r}
	if r.err == .Allocation {return .Allocation, r}
	if r.err != .None {return .Rejected, r}
	return .None, r
}

bridge_cancel :: proc(b: ^Bridge) -> (ime.Error, Result) {
	if e := begin_native(b, .Cancel, ime.MISSING, ime.MISSING, ""); e != .None {
		return e, {}
	}
	err := ime.cancel(&b.session)
	return err, end_native(b)
}

// bridge_do_command is doCommandBySelector: (and cancelOperation: when is_cancel).
bridge_do_command :: proc(b: ^Bridge, sel: rawptr, is_cancel: bool) -> (handled: bool, r: Result) {
	if !is_cancel && b != nil && b.inited && b.panel.comp.active {
		name := ime.selector_name(sel)
		if name == "noop:" {return true, {}}
		c := key_rules.Control.Other
		if command, ok := ime.edit_command(name); ok {
			#partial switch command.op {
			case .Newline: c = .Newline
			case .Tab: c = .Tab
			case .Select_All: return true, {}
			}
		}
		err, settled := bridge_control(b, c)
		b.session.last = err
		if err != .None || c != .Other {return true, settled}
		taken, result := bridge_do_command(b, sel, false)
		merge_result(&settled, result)
		return taken, settled
	}
	op := Op.Cancel if is_cancel else Op.Command
	if begin_native(b, op, ime.MISSING, ime.MISSING, "") != .None {
		return false, {}
	}
	handled = ime.command(&b.session, sel, is_cancel)
	return handled, end_native(b)
}
