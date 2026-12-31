// Code pane IME ownership, range checks, staging and settlement. The contract is
// ../code-ime.md. The workspace host and the replay runner call these same
// transitions. Native views, pins and geometry stay with the caller.
//
// One Binding serves one stable committed engine. A real Gekko session holds the
// marked document. While it is marked the committed engine is the unchanged undo
// base and an owned clone holds the visible projection.
package emaki_code_ime

import "../../key_rules"
import "base:runtime"
import "../../document"
import ed "../../editor"
import ime "../../../vendor/gekko/ime"

Stage :: enum u8 {None, Preview, Settle, Restore}

Refusal :: enum u8 {
	None,
	Stale, // the captured publication no longer owns the session
	Read_Only,
	Invalid_Range,
	Invalid_Text,
	Busy,
	Allocation,
	Native,
	Overflow,
	Rejected,
}

// The identity captured before any call that can reenter.
Scope :: struct {publication: u64}

Binding :: struct {
	session: ime.Session,
	engine: ^ed.Engine, // committed document, borrowed and address stable
	preview: ed.Engine, // visible projection, ready only while marked
	candidate: ed.Engine, // staged by accept, moved by changed
	stage: Stage,
	publication: u64,
	base_revision: u64,
	projection: u64, // counts published changes, including equal revisions
	attached, revoked, settling: bool,
	inited: bool,
	fault: ed.Error, // why the last staging was refused
	owner: rawptr,
	allocator, map_allocator: runtime.Allocator,
}

// hooks supplies the caller's command, caret and hit procedures. Their user
// pointer is the Binding. The change hook belongs to this package.
init :: proc(b: ^Binding, engine: ^ed.Engine, owner: rawptr, hooks: ime.Hooks, allocator: runtime.Allocator, map_allocator: runtime.Allocator = {}) -> ime.Error {
	if b.inited {return .Bound}
	b^ = {engine=engine, owner=owner, allocator=allocator, map_allocator=map_allocator}
	wired := hooks
	wired.changed = changed
	lo, hi := ordered_selection(engine)
	err := ime.session_init_with_options(&b.session, ed.engine_text(engine), lo, hi, wired, b, {multiline=true, accept=accept}, allocator)
	if err != .None {
		b^ = {}
		return err
	}
	b.inited = true
	return .None
}

// Refuses while the session is bound, busy or pinned. Harmless on zero storage.
destroy :: proc(b: ^Binding) -> bool {
	if !b.inited {return true}
	if ime.session_destroy(&b.session) != .None {return false}
	discard(&b.preview)
	discard(&b.candidate)
	b^ = {}
	return true
}

visible :: proc(b: ^Binding, committed: ^ed.Engine) -> ^ed.Engine {
	return &b.preview if b.preview.ready else committed
}

composing :: proc(b: ^Binding) -> bool {
	return b.inited && ime.has_marked_text(&b.session)
}

pinned :: proc(b: ^Binding) -> bool {
	return b.inited && (b.session.pins != 0 || b.session.busy != 0)
}

// Call only after the session is attached to its consumer.
publish :: proc(b: ^Binding) {
	b.publication += 1
	b.attached, b.revoked = true, false
}

// Admission ends at once. Settlement and detach wait for pins to drain.
revoke :: proc(b: ^Binding) {
	if b.attached {b.revoked = true}
}

// Call only after the exact detach has been verified.
released :: proc(b: ^Binding) {
	b.attached = false
}

capture :: proc(b: ^Binding) -> Scope {
	return {b.publication}
}

current :: proc(b: ^Binding, s: Scope) -> bool {
	return b.attached && !b.revoked && s.publication == b.publication
}

ordered_selection :: proc(e: ^ed.Engine) -> (lo, hi: int) {
	sel := ed.engine_selection(e)
	return int(min(sel.anchor, sel.head)), int(max(sel.anchor, sel.head))
}

// Refresh the idle session from the committed engine. A mark is never reset.
sync :: proc(b: ^Binding) -> (updated: bool, err: ime.Error) {
	if !b.inited {return false, .Not_Ready}
	if ime.has_marked_text(&b.session) {return false, .None}
	text := ed.engine_text(b.engine)
	lo, hi := ordered_selection(b.engine)
	view := ime.session_read(&b.session)
	if view.text != text {return true, ime.session_reset(&b.session, text, lo, hi)}
	if view.sel_lo != lo || view.sel_hi != hi {return true, ime.session_select(&b.session, lo, hi)}
	return false, .None
}

// Only the exact missing pair means an omitted range. The session checks every
// other location and length against the live or payload table.
range_well_formed :: proc(r: ime.Range) -> bool {
	return r.location != ime.NOT_FOUND || r == ime.MISSING
}

mark :: proc(b: ^Binding, s: Scope, text: string, rel, repl: ime.Range) -> Refusal {
	if r := admit(b, s); r != .None {return r}
	if !range_well_formed(rel) || !range_well_formed(repl) {return .Invalid_Range}
	err := ime.mark_text(&b.session, text, rel, repl)
	return refusal_of(b, err)
}

insert :: proc(b: ^Binding, s: Scope, text: string, repl: ime.Range) -> Refusal {
	if r := admit(b, s); r != .None {return r}
	if !range_well_formed(repl) {return .Invalid_Range}
	err := ime.insert_text(&b.session, text, repl)
	return refusal_of(b, err)
}

// Commit the whole mark, then apply the control at its end as a separate edit.
control :: proc(b: ^Binding, s: Scope, c: key_rules.Control) -> Refusal {
	if r := admit(b, s); r != .None {return r}
	if composing(b) {
		end := ime.session_read(&b.session).mark_hi
		if r := commit_preview(b); r != .None {return r}
		ed.engine_set_selection(b.engine, document.selection_cursor(uint(end)))
		if _, err := sync(b); err != .None {return refusal_of(b, err)}
	}
	if text := key_rules.control_value(c); text != "" {
		return insert(b, s, text, ime.MISSING)
	}
	return .None
}

// An idle unmark is quiet, even on a read-only document.
unmark :: proc(b: ^Binding, s: Scope) -> Refusal {
	if !current(b, s) {return .Stale}
	if !composing(b) {return .None}
	if r := admit(b, s); r != .None {return r}
	return commit_preview(b)
}

cancel :: proc(b: ^Binding, s: Scope) -> Refusal {
	if !current(b, s) {return .Stale}
	return refusal_of(b, rollback(b))
}

// Settle even after admission was revoked, once the owner has drained its pins.
settle :: proc(b: ^Binding) -> Refusal {
	if !composing(b) {return .None}
	if !ed.engine_allows_text_input(b.engine) {return .Read_Only}
	if pinned(b) || b.settling {return .Busy}
	b.fault = .None
	b.settling = true
	defer b.settling = false
	return commit_preview(b)
}

undo_mark :: proc(b: ^Binding) -> Refusal {
	_, from, _, marked := unsettled(b)
	if !marked {return .None}
	if err := rollback(b); err != .None {return refusal_of(b, err)}
	ed.engine_set_selection(b.engine, document.selection_cursor(uint(from)))
	_, err := sync(b)
	return refusal_of(b, err)
}

// Gekko's unmark keeps the preview selection. Align the idle session with
// the engine if an equal-text commit collapsed that selection.
@(private)
commit_preview :: proc(b: ^Binding) -> Refusal {
	if err := ime.unmark(&b.session); err != .None {return refusal_of(b, err)}
	_, err := sync(b)
	return refusal_of(b, err)
}

// Permission loss and explicit host cancellation need no scope.
rollback :: proc(b: ^Binding) -> ime.Error {
	if !composing(b) {return .None}
	return ime.cancel(&b.session)
}

@(private)
admit :: proc(b: ^Binding, s: Scope) -> Refusal {
	if !current(b, s) {return .Stale}
	if b.session.busy != 0 {return .Busy}
	b.fault = .None
	if !ed.engine_allows_text_input(b.engine) {
		if rollback(b) != .None {return .Busy}
		return .Read_Only
	}
	_, err := sync(b)
	return refusal_of(b, err)
}

@(private)
refusal_of :: proc(b: ^Binding, err: ime.Error) -> Refusal {
	switch err {
	case .None: return .None
	case .Invalid_Range: return .Invalid_Range
	case .Bad_Input, .Invalid_UTF8, .Hard_Break, .Too_Large: return .Invalid_Text
	case .Busy: return .Busy
	case .Allocation: return .Allocation
	case .Native: return .Native
	case .Rejected:
		if b.fault == .Out_Of_Memory {return .Allocation}
		if b.fault == .Overflow {return .Overflow}
		return .Rejected
	case .Not_Ready, .Bound, .Composing: return .Rejected
	}
	return .Rejected
}

// All fallible work happens here, before the session publishes.
@(private)
accept :: proc(user: rawptr, kind: ime.Change_Kind, old, proposed: ime.View) -> bool {
	b := (^Binding)(user)
	discard(&b.candidate)
	if kind == .Cancel {
		b.stage = .Restore
		return true
	}
	if (b.revoked && !(b.settling && kind == .Unmark)) || !ed.engine_allows_text_input(b.engine) {return false}
	if b.preview.ready && ed.engine_revision(b.engine) != b.base_revision {return false}
	preview := kind == .Mark && proposed.has_mark
	if err := ed.engine_clone_projection(&b.candidate, b.engine, b.allocator, b.map_allocator); err != .None {
		b.fault = err
		return false
	}
	base := ed.engine_text(b.engine)
	settled := proposed
	if kind == .Unmark && proposed.text == base {
		settled.sel_lo, settled.sel_hi = old.mark_hi, old.mark_hi
	}
	ok, err := project(&b.candidate, base, settled, !preview)
	if !ok {
		b.fault = err
		discard(&b.candidate)
		return false
	}
	if !b.preview.ready {b.base_revision = ed.engine_revision(b.engine)}
	b.stage = .Preview if preview else .Settle
	return true
}

// Moves staged ownership and retires displaced storage. Nothing can fail.
@(private)
changed :: proc(user: rawptr, kind: ime.Change_Kind, old, new: ime.View) {
	b := (^Binding)(user)
	switch b.stage {
	case .None:
		return
	case .Preview:
		retired := b.preview
		b.preview = b.candidate
		b.candidate = {}
		discard(&retired)
	case .Settle:
		retired := b.engine^
		b.engine^ = b.candidate
		b.candidate = {}
		ed.engine_destroy(&retired)
		discard(&b.preview)
	case .Restore:
		discard(&b.preview)
	}
	b.stage = .None
	b.projection += 1
}

// Project the proposed document onto a clone of the base. A settlement records
// one net edit with the base's directed selection. A preview records nothing.
@(private)
project :: proc(c: ^ed.Engine, base: string, proposed: ime.View, settle: bool) -> (bool, ed.Error) {
	from, to, text := replacement(base, proposed.text)
	sel := document.Selection{uint(proposed.sel_lo), uint(proposed.sel_hi)}
	if from != to || len(text) != 0 {
		applied, err := ed.engine_apply_edit(c, {from, to, text}, sel, .Input_Type, settle)
		if !applied || err != .None {return false, err}
		if settle && !recorded(c, from, base[int(from):int(to)], text) {return false, .None}
	} else {
		lo, hi := ordered_selection(c)
		if lo != proposed.sel_lo || hi != proposed.sel_hi {ed.engine_set_selection(c, sel)}
	}
	range := document.Range{uint(proposed.mark_lo), uint(proposed.mark_hi)}
	ed.engine_set_composition(c, range, proposed.has_mark)
	ed.engine_scroll_to_caret(c)
	return true, .None
}

// History may evict an oversized entry. Such an edit cannot be undone exactly.
@(private)
recorded :: proc(c: ^ed.Engine, from: uint, removed, inserted: string) -> bool {
	history := ed.engine_history(c)
	depth := document.history_undo_depth(history)
	if depth == 0 {return false}
	entry, ok := document.edit_history_undo_at(history, depth - 1)
	return ok && entry.from == from && entry.removed == removed && entry.inserted == inserted
}

// The part of the marked bytes on one row, relative to the row start. Both
// ranges are half open document bytes, so touching ends, an empty row and a
// newline alone give no span. Proved in ../proofs/CodeIme.lean.
mark_span :: proc "contextless" (present: bool, mark_from, mark_to, row_from, row_to: uint) -> (lo, hi: uint, ok: bool) {
	if !present {return}
	lo, hi = max(mark_from, row_from), min(mark_to, row_to)
	if lo >= hi {return 0, 0, false}
	return lo - row_from, hi - row_from, true
}

replacement :: document.text_replacement

@(private)
discard :: proc(e: ^ed.Engine) {
	if e.ready {ed.engine_destroy(e)}
}

// Borrowed unfinished preview replacement in the committed engine's byte coordinates.
unsettled :: proc(b: ^Binding) -> (mark: string, from, to: int, ok: bool) {
 if !composing(b) || b.engine == nil {return "", 0, 0, false}
 view := ime.session_read(&b.session)
 base, live := ed.engine_text(b.engine), view.text
 lo, hi := view.mark_lo, view.mark_hi
 if lo >= 0 && hi >= lo && hi <= len(live) {
  end := len(base) - (len(live) - hi)
  if lo <= end && end <= len(base) && base[:lo] == live[:lo] && base[end:] == live[hi:] {
   return live[lo:hi], lo, end, true
  }
 }
 a, z, text := replacement(base, live)
 return text, int(a), int(z), true
}
