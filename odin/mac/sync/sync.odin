package emaki_sync

// Input transactions between the editor engine and one single-line text-client session.
//
// The engine owns the only authoritative document and directed byte selection. The
// session describes the head line (or the admissible segment around the head) and is
// rebuilt from the engine after every transaction that is not a composition. A native
// text mutation produces at most one engine replacement, computed from the exact byte
// target captured before dispatch and the borrowed old/new views published by the
// session. A rejected native call changes neither side. Any divergence latches a fault,
// refuses input and is repaired from the engine (or ends the host).
//
// Main thread only. Both callers (the AppKit wrappers and the replay) drive the same
// procedures: begin_native, the changed hook, end_native.
//
// Ownership: `rb.orig` and `stage.orig` are owned by `allocator`. Session snapshots and
// index tables belong to the session. The projected text is borrowed from the engine only
// for the duration of one session call.

import "base:runtime"
import "../../document"
import "../../editor"
import ime "../../../vendor/gekko/ime"

Op :: enum u8 {
	None,
	Mark,
	Commit,
	Unmark,
	Cancel,
	Command,
}

Fault :: enum u8 {
	None,
	Reentry, // a hook arrived while another transaction was running
	No_Capture, // a text change arrived without a pre-dispatch target
	Prefix_Mismatch, // old/new views do not differ only in the captured target
	Geometry, // base, target or selection out of bounds
	Engine, // the engine refused or failed after publication
	Stage_Missing, // first mark without the staged original span
	Rollback_Missing, // cancel without rollback storage
	Projection, // session and engine disagree about composition
	Session, // a session repair or reprojection failed
}

Native_Error :: enum u8 {
	None,
	Dead, // repair failed earlier; input is refused until a failed close
	Busy, // nested transaction
	Allocation,
	Rejected, // the temporary joined projection was refused
}

Event :: enum u8 {
	Edited, // the engine text changed
	Composition, // marked metadata changed without a text change
}

Notify :: #type proc(owner: rawptr, ev: Event)

// Original affected span retained for cancellation while a composition is active.
Rollback :: struct {
	active: bool,
	base:   int, // document byte where the span starts (fixed while composing)
	end:    int, // current document end of the span
	orig:   []u8, // owned original bytes of the span
	anchor: uint, // original directed engine selection
	head:   uint,
}

// Original span staged before the first mark is dispatched.
Stage :: struct {
	valid:  bool,
	base:   int,
	end:    int,
	orig:   []u8,
	anchor: uint,
	head:   uint,
}

// Resolved local byte target of the next native text mutation.
Capture :: struct {
	valid:   bool,
	op:      Op,
	lo, hi:  int,
	old_len: int,
}

Projection :: struct {
	valid:    bool,
	rev:      u64, // engine revision the projection was read at
	base:     int, // document byte of the first byte of the session text
	length:   int, // session text length in bytes
	span_end: int, // document end of the span the text stands for
	sel_lo:   int, // local ordered selection
	sel_hi:   int,
	joined:   bool, // text is prefix ++ suffix of a cross-row selection (temporary)
}

Stats :: struct {
	native_calls: int,
	hooks:        int,
	edits:        int,
	selects:      int,
	resets:       int,
	faults:       int,
	repairs:      int,
	busy:         int,
}

Sync :: struct {
	allocator: runtime.Allocator,
	isolate_preview: bool,
	base_engine: editor.Engine, // committed engine owned until the composition ends
	eng:       ^editor.Engine,
	sess:      ^ime.Session,
	owner:     rawptr, // opaque host pointer (hooks recover the host through it)
	notify:    Notify,
	proj:      Projection,
	rb:        Rollback,
	stage:     Stage,
	cap:       Capture,
	fault:     Fault,
	dead:      bool,
	in_native: bool,
	in_hook:   bool,
	edited:    bool,
	meta:      bool,
	suppress:  int,
	hooks_at:  int,
	stats:     Stats,
	ready:     bool,
}

// ---------------------------------------------------------------------------
// Projection

line_bounds :: proc(eng: ^editor.Engine, off: uint) -> (from, to: int) {
	line := document.document_line_at_offset(editor.engine_doc(eng), off)
	r := document.document_line_range(editor.engine_doc(eng), line)
	return int(r.from), int(r.to)
}

// The admissible segment around the head. Selection endpoints outside it collapse the
// local selection to a caret at the head (the full selection stays in the engine).
project :: proc(eng: ^editor.Engine) -> Projection {
	doc := editor.engine_text(eng)
	sel := eng.selection
	h := int(sel.head)
	rf, rt := line_bounds(eng, sel.head)
	sb, se := segment_around(doc, h, rf, rt)
	p := Projection {
		valid    = true,
		rev      = eng.revision,
		base     = sb,
		length   = se - sb,
		span_end = se,
	}
	a := int(sel.anchor)
	if a >= sb && a <= se {
		p.sel_lo = min(a, h) - sb
		p.sel_hi = max(a, h) - sb
	} else {
		p.sel_lo = h - sb
		p.sel_hi = h - sb
	}
	return p
}

// True when an endpoint of the engine selection lies outside the cached projection.
selection_outside :: proc(s: ^Sync) -> bool {
	sel := s.eng.selection
	if sel.anchor == sel.head {
		return false
	}
	lo := uint(max(s.proj.base, 0))
	hi := uint(max(s.proj.base + s.proj.length, 0))
	return sel.anchor < lo || sel.anchor > hi || sel.head < lo || sel.head > hi
}

// ---------------------------------------------------------------------------
// Lifetime

init :: proc(
	s: ^Sync,
	eng: ^editor.Engine,
	sess: ^ime.Session,
	owner: rawptr = nil,
	notify: Notify = nil,
	allocator := context.allocator,
	isolate_preview := false,
) {
	s^ = {}
	s.allocator = allocator
	s.isolate_preview = isolate_preview
	s.eng = eng
	s.sess = sess
	s.owner = owner
	s.notify = notify
	s.ready = true
}

// Initializes the session from the engine's current head projection. `hooks` supplies
// command, caret and hit; `changed` is always this package's hook and the session user is
// the Sync itself (hooks recover their host through `owner`).
start :: proc(s: ^Sync, hooks: ime.Hooks) -> ime.Error {
	if s == nil || !s.ready {
		return .Not_Ready
	}
	p := project(s.eng)
	doc := editor.engine_text(s.eng)
	h := hooks
	h.changed = changed
	options: ime.Options
	if s.isolate_preview {options.accept = accept_settlement}
	err := ime.session_init_with_options(s.sess, doc[p.base:p.base + p.length], p.sel_lo, p.sel_hi, h, s, options, s.allocator)
	if err == .None {
		s.proj = p
	}
	return err
}

drop_rollback :: proc(s: ^Sync) {
	if s.rb.orig != nil {
		delete(s.rb.orig, s.allocator)
	}
	s.rb = {}
}

drop_stage :: proc(s: ^Sync) {
	if s.stage.orig != nil {
		delete(s.stage.orig, s.allocator)
	}
	s.stage = {}
}

// Frees owned rollback storage. The session and engine belong to the caller.
destroy :: proc(s: ^Sync) {
	if s == nil {
		return
	}
	drop_rollback(s)
	drop_stage(s)
	editor.engine_destroy(&s.base_engine)
	s^ = {}
}

composing :: proc(s: ^Sync) -> bool {
	return ime.has_marked_text(s.sess)
}

latch :: proc(s: ^Sync, f: Fault) {
	if s.fault == .None {
		s.fault = f
	}
	s.stats.faults += 1
}

// ---------------------------------------------------------------------------
// Reprojection (idle only)

// Rebuilds the session's view of the head line from the engine. On unchanged bytes and
// base only the selection moves; otherwise the idle session is reset. Cached by revision
// and bounds, so repeated selection-only calls cost one comparison.
reproject :: proc(s: ^Sync) -> bool {
	if composing(s) {
		return false
	}
	eng := s.eng
	p := project(eng)
	doc := editor.engine_text(eng)
	slice := doc[p.base:p.base + p.length]
	live := ime.session_read(s.sess)
	cached := s.proj.valid && !s.proj.joined && s.proj.rev == eng.revision && s.proj.base == p.base && s.proj.length == p.length
	if cached || live.text == slice {
		if live.sel_lo != p.sel_lo || live.sel_hi != p.sel_hi {
			if ime.session_select(s.sess, p.sel_lo, p.sel_hi) != .None {
				return false
			}
			s.stats.selects += 1
		}
	} else {
		if ime.session_reset(s.sess, slice, p.sel_lo, p.sel_hi) != .None {
			return false
		}
		s.stats.resets += 1
	}
	s.proj = p
	return true
}

// Host entry after an engine-side transition (movement, pointer, delete, paste, undo,
// redo, load). The session must be idle.
resync :: proc(s: ^Sync) -> bool {
	if s.dead {
		return false
	}
	if s.in_native || s.in_hook || composing(s) {
		return false
	}
	if reproject(s) {
		return true
	}
	latch(s, .Session)
	repair(s)
	return !s.dead
}

// Rebuilds both sides from the unchanged engine after a divergence. The session mark
// is discarded through a guarded cancel with notifications suppressed.
repair :: proc(s: ^Sync) {
	s.suppress += 1
	cerr := ime.cancel(s.sess)
	s.suppress -= 1
	if s.base_engine.ready {publish_base(s)}
	drop_rollback(s)
	drop_stage(s)
	editor.engine_set_composition(s.eng, {}, false)
	s.proj.valid = false
	if cerr == .None && reproject(s) {
		s.fault = .None
		s.stats.repairs += 1
		s.meta = true
		return
	}
	s.dead = true
}

// ---------------------------------------------------------------------------
// Native transaction boundary

stage_original :: proc(s: ^Sync) -> Native_Error {
	drop_stage(s)
	doc := editor.engine_text(s.eng)
	p := s.proj
	if !p.valid || p.base < 0 || p.span_end < p.base || p.span_end > len(doc) {
		return .Rejected
	}
	n := p.span_end - p.base
	buf, aerr := make([]u8, n, s.allocator)
	if aerr != nil {
		return .Allocation
	}
	if s.isolate_preview {
		if err := editor.engine_clone(&s.base_engine, s.eng, s.eng.allocator); err != .None {
			delete(buf, s.allocator)
			return .Allocation
		}
	}
	copy(buf, doc[p.base:p.span_end])
	sel := s.eng.selection
	s.stage = Stage{valid = true, base = p.base, end = p.span_end, orig = buf, anchor = sel.anchor, head = sel.head}
	return .None
}

// Temporary projection for a missing-replacement edit over a selection that extends
// outside the admissible segment: the prefix before the ordered low endpoint joined to
// the suffix after the high endpoint, caret at the join.
enter_joined :: proc(s: ^Sync) -> Native_Error {
	eng := s.eng
	doc := editor.engine_text(eng)
	sel := eng.selection
	lo := document.selection_from(sel)
	hi := document.selection_to(sel)
	rf1, rt1 := line_bounds(eng, lo)
	sb1, _ := segment_around(doc, int(lo), rf1, rt1)
	rf2, rt2 := line_bounds(eng, hi)
	_, se2 := segment_around(doc, int(hi), rf2, rt2)
	prefix := doc[sb1:int(lo)]
	suffix := doc[int(hi):se2]
	n := len(prefix) + len(suffix)
	buf, aerr := make([]u8, n, s.allocator)
	if aerr != nil {
		return .Allocation
	}
	defer delete(buf, s.allocator)
	copy(buf[:len(prefix)], prefix)
	copy(buf[len(prefix):], suffix)
	if ime.session_reset(s.sess, string(buf), len(prefix), len(prefix)) != .None {
		s.proj.valid = false
		return .Rejected
	}
	s.stats.resets += 1
	s.proj = Projection {
		valid    = true,
		rev      = eng.revision,
		base     = sb1,
		length   = n,
		span_end = se2,
		sel_lo   = len(prefix),
		sel_hi   = len(prefix),
		joined   = true,
	}
	return .None
}

// Called before every wrapped native entry. Returns an error when the original must not
// be invoked at all. For Mark and Commit the local byte target is resolved against the
// pre-edit session text (explicit range, else mark, else selection).
begin_native :: proc(s: ^Sync, op: Op, repl: ime.Range = ime.MISSING) -> Native_Error {
	if s == nil || !s.ready || s.dead {
		return .Dead
	}
	if s.in_native || s.in_hook {
		s.stats.busy += 1
		return .Busy
	}
	if s.fault != .None {
		repair(s) // a fault latched outside a transaction: rebuild before any input
		if s.dead {
			return .Dead
		}
	}
	s.in_native = true
	s.stats.native_calls += 1
	s.cap = {}
	s.edited = false
	s.meta = false
	s.hooks_at = s.stats.hooks
	is_marked := composing(s)
	if is_marked != s.rb.active {
		latch(s, .Projection)
		repair(s)
		s.in_native = false
		return .Dead if s.dead else .Rejected
	}
	if op == .Mark || op == .Commit {
		if !is_marked {
			// The engine selection may have moved since the last transaction.
			if !reproject(s) {
				latch(s, .Session)
				repair(s)
				s.in_native = false
				return .Dead if s.dead else .Rejected
			}
			if ime.is_missing(repl) && selection_outside(s) {
				if e := enter_joined(s); e != .None {
					s.in_native = false
					return e
				}
			}
			if op == .Mark {
				if e := stage_original(s); e != .None {
					if s.proj.joined {
						reproject(s)
					}
					s.in_native = false
					return e
				}
			}
		}
		a, b, terr := ime.resolve_target(s.sess, repl)
		if terr == .None {
			s.cap = Capture{valid = true, op = op, lo = a, hi = b, old_len = len(ime.session_read(s.sess).text)}
		}
	}
	return .None
}

// Called after the original returns. Repairs after a fault, otherwise rebuilds the idle
// projection when the call changed or temporarily replaced the session. Returns whether
// the transaction left both sides synchronized.
end_native :: proc(s: ^Sync) -> bool {
	if s == nil || !s.in_native {
		return false
	}
	ok := true
	s.cap = {}
	drop_stage(s)
	if s.fault != .None {
		repair(s)
		ok = false
	} else if !composing(s) {
		if s.proj.joined || s.stats.hooks != s.hooks_at || !s.proj.valid {
			if !reproject(s) {
				latch(s, .Session)
				repair(s)
				ok = false
			}
		}
	}
	if s.dead {
		ok = false
	}
	if !composing(s) {editor.engine_destroy(&s.base_engine)}
	s.in_native = false
	if s.notify != nil && (s.edited || s.meta) {
		s.notify(s.owner, .Edited if s.edited else .Composition)
	}
	return ok
}

// ---------------------------------------------------------------------------
// The session's changed hook

// The unmark/insert is still vetoable here. All fallible work is done before
// Gekko ends the mark and reports it to the input context.
@(private)
accept_settlement :: proc(user: rawptr, kind: ime.Change_Kind, old, next: ime.View) -> bool {
	s := (^Sync)(user)
	if !s.rb.active || !s.base_engine.ready || (kind != .Unmark && kind != .Commit && !(kind == .Mark && !next.has_mark)) {
		return true
	}
	if !editor.engine_allows_text_input(s.eng) {return false}
	base := &s.base_engine
	original := editor.engine_text(base)
	start := s.rb.base
	finish := start + len(s.rb.orig)
	from, to, text := document.text_replacement(original[start:finish], next.text)
	caret := document.Selection{uint(start + next.sel_lo), uint(start + next.sel_hi)}
	base.revision = s.eng.revision
	base.scroll_top = s.eng.scroll_top
	base.history.budget = s.eng.history.budget
	if from == to && len(text) == 0 {
		if kind == .Unmark {
			caret = document.selection_cursor(uint(start + old.mark_hi))
		}
		editor.engine_set_selection(base, caret)
		return true
	}
	removed, inserted := to - from, uint(len(text))
	budget := base.history.budget
	if budget < document.ENTRY_OVERHEAD || removed > budget - document.ENTRY_OVERHEAD ||
	   inserted > budget - document.ENTRY_OVERHEAD - removed {return false}
	ok, err := editor.engine_apply_edit(base, {uint(start) + from, uint(start) + to, text}, caret, .Input_Type, true)
	return ok && err == .None
}

@(private)
publish_base :: proc(s: ^Sync) {
	preview := s.eng^
	// The renderer saw the preview's revision and row mapping. Publish a full
	// invalidation when returning to the committed engine's storage.
	rev := preview.revision
	if rev < max(u64) {rev += 1}
	s.base_engine.transition = {kind=.Reset, old_revision=preview.revision, new_revision=rev}
	s.base_engine.revision = rev
	s.eng^ = s.base_engine
	s.base_engine = {}
	editor.engine_destroy(&preview)
	s.meta = true
	s.proj.valid = false
}

// Publishes one engine transition for one accepted session mutation. Cannot veto, never
// resets, selects, cancels or detaches the session (repairs wait for end_native).
changed :: proc(user: rawptr, kind: ime.Change_Kind, old, new: ime.View) {
	s := (^Sync)(user)
	if s == nil || s.suppress > 0 {
		return
	}
	s.stats.hooks += 1
	if s.in_hook || !s.in_native || s.fault != .None {
		latch(s, .Reentry)
		return
	}
	s.in_hook = true
	defer s.in_hook = false
	if s.rb.active && s.base_engine.ready && !new.has_mark {
		if kind == .Cancel {
			s.base_engine.revision = s.eng.revision
			s.base_engine.read_only = s.eng.read_only
		}
		publish_base(s)
		s.edited = true
		drop_rollback(s)
		return
	}
	switch kind {
	case .Mark, .Commit:
		apply_text(s, kind, old, new)
	case .Unmark:
		apply_unmark(s)
	case .Cancel:
		apply_cancel(s)
	}
}

apply_text :: proc(s: ^Sync, kind: ime.Change_Kind, old, new: ime.View) {
	eng := s.eng
	c := s.cap
	p := s.proj
	if !c.valid || !p.valid {
		latch(s, .No_Capture)
		return
	}
	suffix_len := len(old.text) - c.hi
	if c.old_len != len(old.text) || c.lo < 0 || c.hi < c.lo || suffix_len < 0 || len(new.text) < c.lo + suffix_len {
		latch(s, .Prefix_Mismatch)
		return
	}
	new_tail := len(new.text) - suffix_len
	if old.text[:c.lo] != new.text[:c.lo] || old.text[c.hi:] != new.text[new_tail:] {
		latch(s, .Prefix_Mismatch)
		return
	}
	doc_len := len(editor.engine_text(eng))
	from, to: uint
	ins: string
	if p.joined {
		if p.base < 0 || p.span_end < p.base || p.span_end > doc_len {
			latch(s, .Geometry)
			return
		}
		from, to = uint(p.base), uint(p.span_end)
		ins = new.text
	} else {
		if p.length != len(old.text) {
			latch(s, .Geometry)
			return
		}
		rerr: Range_Error
		from, to, rerr = local_to_doc(c.lo, c.hi, p.base, p.length, doc_len)
		if rerr != .None {
			latch(s, .Geometry)
			return
		}
		ins = new.text[c.lo:new_tail]
	}
	if new.sel_lo < 0 || new.sel_hi < new.sel_lo || new.sel_hi > len(new.text) || p.base > max(int) - len(new.text) {
		latch(s, .Geometry)
		return
	}
	starts_mark := kind == .Mark && new.has_mark && !s.rb.active
	if starts_mark && !s.stage.valid {
		latch(s, .Stage_Missing)
		return
	}
	next := document.Selection{uint(p.base + new.sel_lo), uint(p.base + new.sel_hi)}
	applied, err := editor.engine_apply_edit(eng, document.Edit{from, to, ins}, next, .Input_Type, true)
	if err != .None || !applied {
		latch(s, .Engine)
		return
	}
	s.stats.edits += 1
	s.edited = true
	if new.has_mark && kind == .Mark {
		editor.engine_set_composition(eng, document.Range{uint(p.base + new.mark_lo), uint(p.base + new.mark_hi)}, true)
		if starts_mark {
			s.rb = Rollback {
				active = true,
				base   = s.stage.base,
				end    = p.base + len(new.text),
				orig   = s.stage.orig,
				anchor = s.stage.anchor,
				head   = s.stage.head,
			}
			s.stage = {} // ownership moved
		} else {
			s.rb.end = p.base + len(new.text)
		}
	} else {
		editor.engine_set_composition(eng, {}, false)
		drop_rollback(s)
		drop_stage(s)
	}
	s.proj = Projection {
		valid    = true,
		rev      = eng.revision,
		base     = p.base,
		length   = len(new.text),
		span_end = p.base + len(new.text),
		sel_lo   = new.sel_lo,
		sel_hi   = new.sel_hi,
	}
}

apply_unmark :: proc(s: ^Sync) {
	editor.engine_set_composition(s.eng, {}, false)
	drop_rollback(s)
	drop_stage(s)
	s.meta = true
	s.proj.valid = false // forces the cheap idle comparison at end_native
}

apply_cancel :: proc(s: ^Sync) {
	eng := s.eng
	if !s.rb.active {
		latch(s, .Rollback_Missing)
		return
	}
	doc := editor.engine_text(eng)
	rb := s.rb
	if rb.base < 0 || rb.end < rb.base || rb.end > len(doc) {
		latch(s, .Geometry)
		return
	}
	restore := document.Selection{rb.anchor, rb.head}
	if doc[rb.base:rb.end] == string(rb.orig) {
		editor.engine_set_selection(eng, restore)
	} else {
		// A changing cancellation is a compensating edit, so redo cannot point into a
		// discarded branch. The insertion borrows rollback storage, not the document.
		applied, err := editor.engine_apply_edit(
			eng,
			document.Edit{uint(rb.base), uint(rb.end), string(rb.orig)},
			restore,
			.Input_Type,
			true,
		)
		if err != .None || !applied {
			latch(s, .Engine)
			return
		}
		s.stats.edits += 1
		s.edited = true
	}
	editor.engine_set_composition(eng, {}, false)
	drop_rollback(s)
	s.meta = true
	s.proj.valid = false
}

// ---------------------------------------------------------------------------
// Drivers shared by the replay and the tests (the AppKit wrappers use begin/end around
// the original IMPs instead of these).

native_mark :: proc(s: ^Sync, payload: string, rel, repl: ime.Range) -> (err: ime.Error, ok: bool) {
	if berr := begin_native(s, .Mark, repl); berr != .None {
		return .Busy, false
	}
	err = ime.mark_text(s.sess, payload, rel, repl)
	ok = end_native(s) && err == .None
	return
}

native_insert :: proc(s: ^Sync, payload: string, repl: ime.Range) -> (err: ime.Error, ok: bool) {
	if berr := begin_native(s, .Commit, repl); berr != .None {
		return .Busy, false
	}
	err = ime.insert_text(s.sess, payload, repl)
	ok = end_native(s) && err == .None
	return
}

native_unmark :: proc(s: ^Sync) -> (err: ime.Error, ok: bool) {
	if berr := begin_native(s, .Unmark); berr != .None {
		return .Busy, false
	}
	err = ime.unmark(s.sess)
	ok = end_native(s) && err == .None
	return
}

native_cancel :: proc(s: ^Sync) -> (err: ime.Error, ok: bool) {
	if berr := begin_native(s, .Cancel); berr != .None {
		return .Busy, false
	}
	err = ime.cancel(s.sess)
	ok = end_native(s) && err == .None
	return
}

// Escape or a text-system selector. Returns whether the session handled it.
native_command :: proc(s: ^Sync, sel: rawptr, is_cancel: bool) -> (handled: bool, ok: bool) {
	op := Op.Cancel if is_cancel else Op.Command
	if berr := begin_native(s, op); berr != .None {
		return false, false
	}
	handled = ime.command(s.sess, sel, is_cancel)
	ok = end_native(s)
	return
}

// ---------------------------------------------------------------------------
// Engine-side replacements

Replace_Error :: enum u8 {
	None,
	Composing,
	Dead,
	Overflow,
	Rejected,
	Engine,
	Sync,
}

// One recorded replacement over the ordered document selection (paste). The payload may
// contain LF and any other valid UTF-8; it must not alias the engine document.
replace_selection :: proc(s: ^Sync, payload: string, event: document.User_Event) -> Replace_Error {
	if s.dead {
		return .Dead
	}
	if composing(s) || s.in_native || s.in_hook {
		return .Composing
	}
	eng := s.eng
	from := document.selection_from(eng.selection)
	to := document.selection_to(eng.selection)
	n := uint(len(payload))
	if n > max(uint) - from {
		return .Overflow
	}
	applied, err := editor.engine_apply_edit(
		eng,
		document.Edit{from, to, payload},
		document.selection_cursor(from + n),
		event,
		true,
	)
	if err != .None {
		return .Engine
	}
	if !applied {
		return .Rejected
	}
	s.stats.edits += 1
	editor.engine_set_composition(eng, {}, false)
	if !resync(s) {
		return .Sync
	}
	return .None
}

// Clears composition metadata and rollback after a history restore, then resynchronizes
// from the restored head. The session must already be idle.
after_restore :: proc(s: ^Sync) -> bool {
	if s.dead || composing(s) {
		return false
	}
	editor.engine_set_composition(s.eng, {}, false)
	drop_rollback(s)
	drop_stage(s)
	s.proj.valid = false
	return resync(s)
}
