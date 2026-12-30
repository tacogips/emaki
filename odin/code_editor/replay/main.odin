// Replays code_editor.qnt traces through the production editor, keymap, IME
// binding and Hop label placement. Only the input record drives the editor.
package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import ce ".."
import ci "../../code_input"
import dc "../../document"
import ed "../../editor"
import hp "../../hop/session"
import code_ime "../../workspace_host/code_ime"
import ime "../../../vendor/gekko/ime"
import q "../../../vendor/raven/quint-odin"

Run :: struct {
	editor:                      ce.Editor,
	focused:                     bool,
	handled, changed, submitted: bool,
}

number :: proc(row: q.Row, name: string) -> int {
	n, ok := q.integer(row[name])
	return int(n) if ok else min(int)
}

argument :: proc(row: q.Row, name: string) -> int {
	return number(row["input"].(q.Row), name)
}

quiet :: proc(s: ^Run) {
	s.handled, s.changed, s.submitted = false, false, false
}

record :: proc(s: ^Run, out: ce.Key_Outcome) -> bool {
	s.handled, s.changed, s.submitted = out.handled, out.changed, out.submitted
	return out.err == .None
}

open :: proc(s: ^Run, kind: int) -> bool {
	quiet(s)
	if !ce.destroy(&s.editor) {return false}
	cfg := ce.config_default()
	seed := "ab cd ef"
	if kind != 1 {
		cfg.language = .Json
		seed = "[1]" if kind == 2 else "[1,]"
	}
	if ce.init(&s.editor, seed, cfg) != .None {return false}
	if kind != 1 {ed.engine_set_selection(&s.editor.engine, {uint(len(seed)), uint(len(seed))})}
	if ce.attach_ime(&s.editor, {}) != .None {return false}
	code_ime.publish(&s.editor.ime)
	s.focused = true
	return true
}

load :: proc(s: ^Run, row: q.Row) -> bool {return open(s, argument(row, "kind"))}

press :: proc(s: ^Run, row: q.Row) -> bool {
	key: string
	mods: ci.Key_Mods
	switch argument(row, "key") {
	case 1: key = "x"
	case 2: key = "backspace"
	case 3: key = "enter"
	case 4: key = "escape"
	case 5: key, mods = "z", {cmd = true}
	case 6: key, mods = "z", {cmd = true, shift = true}
	case 7: key, mods = "j", {cmd = true}
	case 8: key, mods = "enter", {cmd = true}
	case 9: key, mods = "f", {cmd = true, shift = true}
	case 10: key = "right"
	case: return false
	}
	return record(s, ce.handle_key(&s.editor, key, mods, {}))
}

commit :: proc(s: ^Run, row: q.Row) -> bool {
	return record(s, ce.handle_text(&s.editor, "x"))
}

pick_label :: proc(s: ^Run, row: q.Row) -> bool {
	return record(s, ce.handle_text(&s.editor, "a" if argument(row, "label") == 0 else "s"))
}

external_edit :: proc(s: ^Run, row: q.Row) -> bool {
	quiet(s)
	_, err := ed.engine_insert_text(&s.editor.engine, "x")
	return err == .None
}

toggle_read_only :: proc(s: ^Run, row: q.Row) -> bool {
	quiet(s)
	ed.engine_set_read_only(&s.editor.engine, !ed.engine_is_read_only(&s.editor.engine))
	return true
}

blur :: proc(s: ^Run, row: q.Row) -> bool {
	quiet(s)
	s.focused = false
	ce.blur(&s.editor)
	return true
}

focus :: proc(s: ^Run, row: q.Row) -> bool {
	quiet(s)
	s.focused = true
	code_ime.publish(&s.editor.ime)
	return true
}

compose :: proc(s: ^Run, row: q.Row) -> bool {
	quiet(s)
	scope := code_ime.capture(&s.editor.ime)
	return code_ime.mark(&s.editor.ime, scope, "か", ime.MISSING, ime.MISSING) == .None
}

cancel_compose :: proc(s: ^Run, row: q.Row) -> bool {
	quiet(s)
	return code_ime.cancel(&s.editor.ime, code_ime.capture(&s.editor.ime)) == .None
}

// Labels placed by the production gate on the displayed rows.
badges :: proc(s: ^Run) -> (int, bool) {
	e := ce.visible_engine(&s.editor)
	rows: [dynamic]ed.Visible_Row
	defer delete(rows)
	ed.engine_visible_rows(e, &rows)
	out: [dynamic]ce.Badge
	defer delete(out)
	measure := proc(_: rawptr, text: string, _: f64) -> (f64, bool) {return f64(len(text)) * 8, true}
	ok := ce.hop_place_badges(&s.editor.hop, e, rows[:], {0, 0, 400, 200}, 30, {0, 0, 400, 200},
		s.focused, ce.composing(&s.editor), ce.hop_style_default(), measure, nil, &out)
	return len(out), ok
}

encode :: proc(value: json.Value) -> string {
	list, ok := value.(json.Array)
	if !ok {return "<not a list>"}
	b := strings.builder_make(context.temp_allocator)
	for item in list {
		n, _ := q.integer(item)
		strings.write_rune(&b, rune(n))
	}
	return strings.to_string(b)
}

// One live stack, oldest first and back = next, against the model's list: both texts and
// both endpoints of both cursors of every entry.
same_stack :: proc(h: ^dc.History, undo: bool, value: json.Value) -> bool {
	want, ok := value.(json.Array)
	depth := dc.history_undo_depth(h) if undo else dc.history_redo_depth(h)
	if !ok || uint(len(want)) != depth {return false}
	for item, i in want {
		entry := item.(q.Row) or_return
		at := dc.history_undo_at if undo else dc.history_redo_at
		got := at(h, uint(i)) or_return
		if got.before_doc != encode(entry["before"]) || got.after_doc != encode(entry["after"]) {return false}
		before, after := number(entry, "beforeHead"), number(entry, "afterHead")
		if int(got.before_sel.anchor) != before || int(got.before_sel.head) != before {return false}
		if int(got.after_sel.anchor) != after || int(got.after_sel.head) != after {return false}
	}
	return true
}

// Name the first field that diverges so mutation controls can require it.
difference :: proc(s: ^Run, row: q.Row) -> string {
	want := row["st"].(q.Row)
	placed, placed_ok := badges(s)
	e := &s.editor.engine
	if ed.engine_text(e) != encode(want["doc"]) {return "doc"}
	language := ed.engine_language(e)
	if number(want, "lang") != (0 if language == .PlainText else 1 if language == .Json else -1) {return "lang"}
	if !same_stack(ed.engine_history(e), true, want["undoStack"]) {return "undo"}
	if !same_stack(ed.engine_history(e), false, want["redoStack"]) {return "redo"}
	sel := ed.engine_selection(e)
	head := number(want, "head")
	if int(sel.anchor) != head || int(sel.head) != head {return "selection"}
	if want["hop"].(bool) != hp.session_active(&s.editor.hop) {return "hop"}
	if !placed_ok || number(want, "badges") != placed {return "badges"}
	if want["note"].(bool) != (ce.diagnostic_text(ce.refs(&s.editor)) != "") {return "note"}
	if want["readOnly"].(bool) != ed.engine_is_read_only(e) {return "readOnly"}
	if want["composing"].(bool) != ce.composing(&s.editor) || want["focused"].(bool) != s.focused {return "session"}
	if want["handled"].(bool) != s.handled {return "handled"}
	if want["changed"].(bool) != s.changed {return "changed"}
	if want["submitted"].(bool) != s.submitted {return "submitted"}
	return ""
}

matches :: proc(s: ^Run, row: q.Row) -> bool {
	field := difference(s, row)
	if field != "" {fmt.eprintln("mismatch", field)}
	return field == ""
}

main :: proc() {
	if len(os.args) < 2 {os.exit(2)}
	m := q.Model(Run){selector = "actionName", matches = matches}
	m.actions = make(type_of(m.actions))
	defer delete(m.actions)
	m.actions["init"], m.actions["load"], m.actions["press"] = load, load, press
	m.actions["commit"], m.actions["pickLabel"], m.actions["externalEdit"] = commit, pick_label, external_edit
	m.actions["toggleReadOnly"], m.actions["blur"], m.actions["focus"] = toggle_read_only, blur, focus
	m.actions["compose"], m.actions["cancelCompose"] = compose, cancel_compose
	for file in os.args[1:] {
		s: Run
		ok := q.replay(m, &s, file)
		if !ce.destroy(&s.editor) || !ok {os.exit(1)}
		free_all(context.temp_allocator)
	}
	fmt.println("Replayed", len(os.args) - 1, "code editor traces")
}
