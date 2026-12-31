// Replays code_ime.qnt traces through the production transitions with real
// Gekko sessions, editor engines and workspace decision pins. It decodes only
// the input record to drive them. The state record is used for comparison.
package main

import "../../key_rules"
import "../../document/edit_texts"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import ed "../../editor"
import ime "../../../vendor/gekko/ime"
import code_ime "../code_ime"
import dec "../decision"
import q "../../../vendor/raven/quint-odin"

CODE_KEY :: u64(1)
RICH_KEY :: u64(2)
ACTIVE_TIER :: 2
SEED :: "A\U0001F600e\u0301Z"

Run :: struct {
	engine: ed.Engine,
	binding: code_ime.Binding,
	panes: [2]dec.Pane,
	state: dec.State,
	scope: code_ime.Scope,
	refused, key: bool,
	row_from, row_to: uint, // the observed row in document bytes
}

number :: proc(row: q.Row, name: string) -> int {
	n, ok := q.integer(row[name])
	return int(n) if ok else min(int)
}

payload_text :: proc(id: int) -> string {
	switch id {
	case 1: return "かな"
	case 2: return "かんじ"
	case 3: return "漢字"
	case 5: return "\U0001F600e\u0301"
	}
	return ""
}

request_range :: proc(loc, len: int) -> ime.Range {
	return {ime.NOT_FOUND if loc < 0 else uint(loc), uint(len)}
}

request :: proc(row: q.Row) -> (text: string, rel, repl: ime.Range) {
	input := row["input"].(q.Row)
	return payload_text(number(input, "payload")),
	       request_range(number(input, "relLoc"), number(input, "relLen")),
	       request_range(number(input, "loc"), number(input, "len"))
}

pinned :: proc(s: ^Run) -> bool {return s.panes[0].ime_pinned}

drain :: proc(s: ^Run) -> bool {
	if code_ime.settle(&s.binding) != .None {
		s.refused = true
		if dec.live(&s.state, CODE_KEY) {
			_ = dec.apply(&s.state, .select, CODE_KEY, 0, 0, 0)
			s.binding.revoked = false
			return true
		}
		if code_ime.rollback(&s.binding) != .None {return false}
	}
	code_ime.released(&s.binding)
	return true
}

revoke :: proc(s: ^Run) -> bool {
	if !s.binding.attached {return true}
	code_ime.revoke(&s.binding)
	return pinned(s) || drain(s)
}

observed_row :: proc(s: ^Run, row: q.Row) {
	input := row["input"].(q.Row)
	s.row_from, s.row_to = uint(number(input, "rowFrom")), uint(number(input, "rowTo"))
}

show_row :: proc(s: ^Run, row: q.Row) -> bool {
	s.refused = false
	observed_row(s, row)
	return true
}

start :: proc(s: ^Run, row: q.Row) -> bool {
	observed_row(s, row)
	s.key = true
	if ed.engine_init(&s.engine, SEED, ed.config_default()) != .None {return false}
	ed.engine_set_selection(&s.engine, {8, 5})
	if code_ime.init(&s.binding, &s.engine, nil, {}, context.allocator) != .None {return false}
	code_ime.publish(&s.binding)
	keys := [2]u64{CODE_KEY, RICH_KEY}
	s.state = dec.init(s.panes[:], keys[:], CODE_KEY)
	for key in keys {_ = dec.apply(&s.state, .tier, key, ACTIVE_TIER, 0, 0)}
	return true
}

begin_scope :: proc(s: ^Run, row: q.Row) -> bool {
	s.refused = false
	_ = dec.apply(&s.state, .imeBegin, CODE_KEY, 1, 0, 0)
	s.scope = code_ime.capture(&s.binding)
	return pinned(s)
}

end_scope :: proc(s: ^Run, row: q.Row) -> bool {
	s.refused = false
	_ = dec.apply(&s.state, .imeEnd, CODE_KEY, 0, 0, 0)
	if s.binding.attached && s.binding.revoked {return drain(s)}
	return !pinned(s)
}

mark_text :: proc(s: ^Run, row: q.Row) -> bool {
	text, rel, repl := request(row)
	s.refused = code_ime.mark(&s.binding, s.scope, text, rel, repl) != .None
	return true
}

insert_text :: proc(s: ^Run, row: q.Row) -> bool {
	text, _, repl := request(row)
	s.refused = code_ime.insert(&s.binding, s.scope, text, repl) != .None
	return true
}

unmark_text :: proc(s: ^Run, row: q.Row) -> bool {
	s.refused = code_ime.unmark(&s.binding, s.scope) != .None
	return true
}

cancel_text :: proc(s: ^Run, row: q.Row) -> bool {
	s.refused = code_ime.cancel(&s.binding, s.scope) != .None
	return true
}

press_text :: proc(s: ^Run, row: q.Row) -> bool {
	s.refused = code_ime.settle(&s.binding) != .None
	return true
}

control_text :: proc(s: ^Run, row: q.Row) -> bool {
	value := "\r" if number(row["input"].(q.Row), "payload") == 6 else "\x01"
	s.refused = code_ime.control(&s.binding, s.scope, key_rules.control_text(value)) != .None
	return true
}

digit_focus :: proc(s: ^Run, row: q.Row) -> bool {
	s.refused = code_ime.settle(&s.binding) != .None
	if s.refused {return true}
	return handoff(s, row)
}

undo_marked :: proc(s: ^Run, row: q.Row) -> bool {
	s.refused = code_ime.undo_mark(&s.binding) != .None
	return true
}

window_lost :: proc(s: ^Run, row: q.Row) -> bool {s.key = false; return true}
window_back :: proc(s: ^Run, row: q.Row) -> bool {s.key = true; return true}

history_edit :: proc(s: ^Run, undo: bool) -> bool {
	s.refused = false
	applied: bool
	err: ed.Error
	if undo {
		applied, err = ed.engine_undo(&s.engine)
	} else {
		applied, err = ed.engine_redo(&s.engine)
	}
	_, sync_err := code_ime.sync(&s.binding)
	return applied && err == .None && sync_err == .None
}
undo_edit :: proc(s: ^Run, row: q.Row) -> bool {return history_edit(s, true)}
redo_edit :: proc(s: ^Run, row: q.Row) -> bool {return history_edit(s, false)}

handoff :: proc(s: ^Run, row: q.Row) -> bool {
	s.refused = false
	_ = dec.apply(&s.state, .select, RICH_KEY, 0, 0, 0)
	return revoke(s)
}

return_focus :: proc(s: ^Run, row: q.Row) -> bool {
	s.refused = false
	_ = dec.apply(&s.state, .select, CODE_KEY, 0, 0, 0)
	return true
}

rebind :: proc(s: ^Run, row: q.Row) -> bool {
	s.refused = false
	_, err := code_ime.sync(&s.binding)
	code_ime.publish(&s.binding)
	return err == .None
}

close_code :: proc(s: ^Run, row: q.Row) -> bool {
	s.refused = false
	if !pinned(s) && code_ime.settle(&s.binding) != .None {
		s.refused = true
		return true
	}
	_ = dec.apply(&s.state, .close, CODE_KEY, 0, 0, 0)
	return revoke(s)
}

set_budget :: proc(s: ^Run, row: q.Row) -> bool {
	s.refused = false
	budget := number(row["input"].(q.Row), "budget")
	if budget < 0 {return false}
	ed.engine_history(&s.engine).budget = uint(budget)
	return true
}

toggle_lock :: proc(s: ^Run, row: q.Row) -> bool {
	s.refused = false
	ed.engine_set_read_only(&s.engine, !ed.engine_is_read_only(&s.engine))
	return true
}

scalars :: proc(value: json.Value) -> []rune {
	list, ok := value.(json.Array)
	if !ok {return nil}
	out := make([]rune, len(list), context.temp_allocator)
	for item, i in list {
		n, _ := q.integer(item)
		out[i] = rune(n)
	}
	return out
}

encode :: proc(s: []rune) -> string {
	b := strings.builder_make(context.temp_allocator)
	for r in s {strings.write_rune(&b, r)}
	return strings.to_string(b)
}

// Byte offset of a scalar index.
byte_at :: proc(s: []rune, k: int) -> int {
	if k < 0 || k > len(s) {return -1}
	return len(encode(s[:k]))
}

same_history :: proc(e: ^ed.Engine, row: q.Row, preview: bool) -> bool {
	for undo in ([2]bool{true, false}) {
		key := "undoStack" if undo else "redoStack"
		if preview {key = "previewUndo" if undo else "previewRedo"}
		want, ok := row[key].(json.Array)
		entries, valid := edit_texts.stack(ed.engine_history(e), ed.engine_text(e), undo)
		defer edit_texts.destroy(entries)
		if !ok || !valid || len(entries) != len(want) {return false}
		for item, i in want {
			entry := item.(q.Row)
			view := entries[i]
			before, after := scalars(entry["before"]), scalars(entry["after"])
			if view.before_doc != encode(before) || view.after_doc != encode(after) ||
			   int(view.before_sel.anchor) != byte_at(before, number(entry, "beforeAnchor")) ||
			   int(view.before_sel.head) != byte_at(before, number(entry, "beforeHead")) ||
			   int(view.after_sel.anchor) != byte_at(after, number(entry, "afterAnchor")) ||
			   int(view.after_sel.head) != byte_at(after, number(entry, "afterHead")) {return false}
		}
	}
	return true
}

selection_is :: proc(e: ^ed.Engine, text: []rune, anchor, head: int) -> bool {
	sel := ed.engine_selection(e)
	return int(sel.anchor) == byte_at(text, anchor) && int(sel.head) == byte_at(text, head)
}

// Name the first field that diverges so mutation controls can require it.
difference :: proc(s: ^Run, row: q.Row) -> string {
	want := row["st"].(q.Row)
	shown, committed := scalars(want["shown"]), scalars(want["committed"])
	visible := code_ime.visible(&s.binding, &s.engine)
	// The captured publication, the Code pane's life and the engine's own lock.
	if u64(number(want, "captured")) != s.scope.publication {return "capture"}
	if want["closed"].(bool) == dec.live(&s.state, CODE_KEY) {return "liveness"}
	if want["locked"].(bool) != ed.engine_is_read_only(&s.engine) {return "lock"}
	// The committed engine's undo budget; a missing or negative expectation never matches.
	budget := number(want, "budget")
	if budget < 0 || uint(budget) != ed.engine_history(&s.engine).budget {return "budget"}
	if want["key"].(bool) != s.key {return "key"}
	if row["lost"].(bool) {return "lost"}
	if want["refused"].(bool) != s.refused {return "refused"}
	if u64(number(want, "focusKey")) != dec.focus(&s.state) || want["bound"].(bool) != s.binding.attached ||
	   u64(number(want, "publication")) != s.binding.publication || want["pinned"].(bool) != pinned(s) ||
	   want["revoked"].(bool) != s.binding.revoked {return "ownership"}
	if ed.engine_text(visible) != encode(shown) {return "shown"}
	if ed.engine_text(&s.engine) != encode(committed) {return "committed"}
	if !selection_is(visible, shown, number(want, "anchor"), number(want, "head")) ||
	   !selection_is(&s.engine, committed, number(want, "baseAnchor"), number(want, "baseHead")) {return "selection"}
	lo, hi := number(want, "markLo"), number(want, "markHi")
	range, present := ed.engine_composition(visible)
	if present != (lo >= 0) || code_ime.composing(&s.binding) != (lo >= 0) ||
	   (present && (int(range.from) != byte_at(shown, lo) || int(range.to) != byte_at(shown, hi))) {return "mark"}
	if !same_history(visible, want, present) || !same_history(&s.engine, want, false) {return "history"}
	if u64(number(want, "effects")) != s.binding.projection {return "effects"}
	// The production row decision on the displayed mark.
	span := row["shownSpan"].(q.Row)
	from, to, overlaps := code_ime.mark_span(present, range.from, range.to, s.row_from, s.row_to)
	if span["ok"].(bool) != overlaps || int(from) != number(span, "lo") || int(to) != number(span, "hi") {return "span"}
	return ""
}

matches :: proc(s: ^Run, row: q.Row) -> bool {
	field := difference(s, row)
	if field != "" {fmt.eprintln("mismatch", field)}
	return field == ""
}

stop :: proc(s: ^Run) -> bool {
	if !s.engine.ready {return false}
	ok := code_ime.rollback(&s.binding) == .None
	code_ime.released(&s.binding)
	ok = code_ime.destroy(&s.binding) && ok
	ed.engine_destroy(&s.engine)
	return ok
}

main :: proc() {
	if len(os.args) < 2 {os.exit(2)}
	if os.args[1] == "--vectors" {
		if len(os.args) != 3 {os.exit(2)}
		os.exit(0 if run_vectors(os.args[2]) else 1)
	}
	m := q.Model(Run){selector="actionName", matches=matches}
	m.actions = make(type_of(m.actions))
	defer delete(m.actions)
	m.actions["init"], m.actions["beginScope"], m.actions["endScope"] = start, begin_scope, end_scope
	m.actions["markText"], m.actions["insertText"] = mark_text, insert_text
	m.actions["unmarkText"], m.actions["cancelText"] = unmark_text, cancel_text
	m.actions["undoEdit"], m.actions["redoEdit"] = undo_edit, redo_edit
	m.actions["handoff"], m.actions["returnFocus"], m.actions["rebind"] = handoff, return_focus, rebind
	m.actions["closeCode"], m.actions["toggleLock"] = close_code, toggle_lock
	m.actions["showRow"] = show_row
	m.actions["controlText"], m.actions["digitFocus"] = control_text, digit_focus
	m.actions["pressText"], m.actions["undoMarked"] = press_text, undo_marked
	m.actions["windowLost"], m.actions["windowBack"] = window_lost, window_back
	m.actions["setBudget"] = set_budget
	for file in os.args[1:] {
		s: Run
		ok := q.replay(m, &s, file)
		if !stop(&s) || !ok {os.exit(1)}
		free_all(context.temp_allocator)
	}
	fmt.println("Replayed", len(os.args)-1, "code IME traces")
}
