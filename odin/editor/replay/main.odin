package main

// Independent real-engine replay of odin/editor/editor.qnt ITF traces.
//
// Each trace gets a fresh editor.Engine built from constants (empty text, the
// default config). The only inputs are the decoded action fields; nothing from
// the expected state ever initializes or repairs the engine. Before every step
// the actual pre-state is captured from the engine, the action is dispatched
// through the public operations, and the full post-state is derived from engine
// queries (bytes -> scalar IDs, history views, heightmap and scroll geometry).
//
// Memory: values decoded for a step live in the driver's per-step arena. The
// engine, the retained pre-snapshot and the cached strings use context.allocator,
// which run_cli wraps in a tracking allocator. cleanup releases everything on
// every exit path.

import "core:fmt"
import "core:mem"
import "core:os"
import editor ".."
import document "../../document"
import heightmap "../../heightmap"
import q "../../../vendor/raven/quint-odin"

// ---------------------------------------------------------------------------
// Scalar IDs: 0 = "a", 1 = LF, 2 = "é" (UTF-8 C3 A9). Anything else is -1.

ids_from_text :: proc(s: string, allocator: mem.Allocator) -> [dynamic]int {
	out := make([dynamic]int, 0, len(s), allocator)
	i := 0
	for i < len(s) {
		switch {
		case s[i] == 'a':
			append(&out, 0)
			i += 1
		case s[i] == '\n':
			append(&out, 1)
			i += 1
		case s[i] == 0xC3 && i + 1 < len(s) && s[i + 1] == 0xA9:
			append(&out, 2)
			i += 2
		case:
			append(&out, -1)
			i += 1
		}
	}
	return out
}

// Builds the UTF-8 text of `ids`; ok is false for an ID outside 0..2.
text_from_ids :: proc(ids: []int, allocator: mem.Allocator) -> (text: string, ok: bool) {
	buf := make([dynamic]u8, 0, len(ids) * 2, allocator)
	for id in ids {
		switch id {
		case 0:
			append(&buf, 'a')
		case 1:
			append(&buf, '\n')
		case 2:
			append(&buf, 0xC3, 0xA9)
		case:
			delete(buf)
			return "", false
		}
	}
	if len(buf) == 0 {
		delete(buf)
		return "", true
	}
	return string(buf[:]), true
}

// ---------------------------------------------------------------------------
// Snapshots: the engine state in the model's terms.

Snap :: struct {
	text:   [dynamic]int,
	base:   [dynamic]int,
	sa:     int,
	sh:     int,
	ch:     bool,
	cf:     int,
	ct:     int,
	ro:     bool,
	rev:    int,
	lines:  int,
	vh:     f32,
	scroll: f32,
	dirty:  bool,
	vf:     int,
	vt:     int,
	done:   [dynamic]string, // one canonical key per entry, oldest first
	undone: [dynamic]string,
}

entry_key :: proc(before, after: []int, bsa, bsh, asa, ash: int, allocator: mem.Allocator) -> string {
	return fmt.aprintf("%v|%v|%d|%d|%d|%d", before, after, bsa, bsh, asa, ash, allocator = allocator)
}

stack_keys :: proc(h: ^document.History, done: bool, allocator: mem.Allocator) -> [dynamic]string {
	out := make([dynamic]string, 0, 4, allocator)
	depth := document.history_undo_depth(h) if done else document.history_redo_depth(h)
	for i in 0 ..< depth {
		view: document.History_Entry_View
		ok: bool
		if done {
			view, ok = document.history_undo_at(h, i)
		} else {
			view, ok = document.history_redo_at(h, i)
		}
		if !ok {
			append(&out, fmt.aprintf("<missing>", allocator = allocator))
			continue
		}
		b := ids_from_text(view.before_doc, context.temp_allocator)
		a := ids_from_text(view.after_doc, context.temp_allocator)
		append(
			&out,
			entry_key(
				b[:],
				a[:],
				int(view.before_sel.anchor),
				int(view.before_sel.head),
				int(view.after_sel.anchor),
				int(view.after_sel.head),
				allocator,
			),
		)
	}
	return out
}

snapshot :: proc(e: ^editor.Engine, allocator: mem.Allocator) -> Snap {
	s: Snap
	s.text = ids_from_text(editor.engine_text(e), allocator)
	s.base = ids_from_text(editor.engine_clean_baseline(e), allocator)
	sel := editor.engine_selection(e)
	s.sa = int(sel.anchor)
	s.sh = int(sel.head)
	comp, present := editor.engine_composition(e)
	s.ch = present
	s.cf = int(comp.from)
	s.ct = int(comp.to)
	s.ro = editor.engine_is_read_only(e)
	s.rev = int(editor.engine_revision(e))
	s.lines = int(heightmap.line_count(editor.engine_heightmap(e)))
	s.vh = editor.engine_viewport_height(e)
	s.scroll = editor.engine_scroll_top(e)
	s.dirty = editor.engine_is_dirty(e)
	from, to := editor.engine_visible_lines(e)
	s.vf = int(from)
	s.vt = int(to)
	s.done = stack_keys(editor.engine_history(e), true, allocator)
	s.undone = stack_keys(editor.engine_history(e), false, allocator)
	return s
}

snap_destroy :: proc(s: ^Snap) {
	delete(s.text)
	delete(s.base)
	for k in s.done {
		delete(k)
	}
	for k in s.undone {
		delete(k)
	}
	delete(s.done)
	delete(s.undone)
	s^ = {}
}

// ---------------------------------------------------------------------------
// Typed action and expected state, decoded by hand (reviewed adapters).

Action :: struct {
	op:  string,
	ev:  int,
	rec: bool,
	f:   int,
	t:   int,
	ins: []int,
	na:  int,
	nh:  int,
	num: int,
}

Exp_S :: struct {
	text:   []int,
	sa:     int,
	sh:     int,
	ch:     bool,
	cf:     int,
	ct:     int,
	ro:     bool,
	base:   []int,
	done:   []string,
	undone: []string,
	rev:    int,
	lines:  int,
	vh:     int,
	scroll: int,
	dirty:  bool,
	vf:     int,
	vt:     int,
}

Expected :: struct {
	action: Action,
	st:     Exp_S,
	pre:    Exp_S,
	ok:     bool,
}

VARS := []string{"op", "ev", "rec", "f", "t", "ins", "na", "nh", "num", "st", "pre", "ok"}
S_FIELDS := []string {
	"text",
	"sa",
	"sh",
	"ch",
	"cf",
	"ct",
	"ro",
	"base",
	"done",
	"undone",
	"rev",
	"lines",
	"vh",
	"scroll",
	"dirty",
	"vf",
	"vt",
}
ENTRY_FIELDS := []string{"bt", "at", "bsa", "bsh", "asa", "ash"}

decode_int_list :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

decode_entries :: proc(v: q.Value, a: mem.Allocator) -> (out: []string, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(string, len(list), a) or_return
	for item, i in list {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, ENTRY_FIELDS) or_return
		bt := decode_int_list(q.field_value(rec, "bt"), a) or_return
		at := decode_int_list(q.field_value(rec, "at"), a) or_return
		bsa := q.expect_int(q.field_value(rec, "bsa"), int) or_return
		bsh := q.expect_int(q.field_value(rec, "bsh"), int) or_return
		asa := q.expect_int(q.field_value(rec, "asa"), int) or_return
		ash := q.expect_int(q.field_value(rec, "ash"), int) or_return
		out[i] = entry_key(bt, at, bsa, bsh, asa, ash, a)
	}
	return out, nil
}

decode_snap :: proc(v: q.Value, a: mem.Allocator) -> (s: Exp_S, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, S_FIELDS) or_return
	s.text = decode_int_list(q.field_value(rec, "text"), a) or_return
	s.sa = q.expect_int(q.field_value(rec, "sa"), int) or_return
	s.sh = q.expect_int(q.field_value(rec, "sh"), int) or_return
	s.ch = q.expect_bool(q.field_value(rec, "ch")) or_return
	s.cf = q.expect_int(q.field_value(rec, "cf"), int) or_return
	s.ct = q.expect_int(q.field_value(rec, "ct"), int) or_return
	s.ro = q.expect_bool(q.field_value(rec, "ro")) or_return
	s.base = decode_int_list(q.field_value(rec, "base"), a) or_return
	s.done = decode_entries(q.field_value(rec, "done"), a) or_return
	s.undone = decode_entries(q.field_value(rec, "undone"), a) or_return
	s.rev = q.expect_int(q.field_value(rec, "rev"), int) or_return
	s.lines = q.expect_int(q.field_value(rec, "lines"), int) or_return
	s.vh = q.expect_int(q.field_value(rec, "vh"), int) or_return
	s.scroll = q.expect_int(q.field_value(rec, "scroll"), int) or_return
	s.dirty = q.expect_bool(q.field_value(rec, "dirty")) or_return
	s.vf = q.expect_int(q.field_value(rec, "vf"), int) or_return
	s.vt = q.expect_int(q.field_value(rec, "vt"), int) or_return
	return s, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.ev = q.expect_int(q.field_value(row, "ev"), int) or_return
	r.rec = q.expect_bool(q.field_value(row, "rec")) or_return
	r.f = q.expect_int(q.field_value(row, "f"), int) or_return
	r.t = q.expect_int(q.field_value(row, "t"), int) or_return
	r.ins = decode_int_list(q.field_value(row, "ins"), a) or_return
	r.na = q.expect_int(q.field_value(row, "na"), int) or_return
	r.nh = q.expect_int(q.field_value(row, "nh"), int) or_return
	r.num = q.expect_int(q.field_value(row, "num"), int) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	r.st = decode_snap(q.field_value(row, "st"), a) or_return
	r.pre = decode_snap(q.field_value(row, "pre"), a) or_return
	r.ok = q.expect_bool(q.field_value(row, "ok")) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state

State :: struct {
	e:     editor.Engine,
	ready: bool,
	op:    string, // the op the engine just executed (a literal from the dispatch table)
	ok:    bool, // status derived from the engine's own return value
	pre:   Snap, // captured from the engine before dispatch
}

valid_ints :: proc(a: Action) -> bool {
	if a.ev < 0 || a.ev > 5 || a.f < 0 || a.f > 13 || a.t < 0 || a.t > 13 {
		return false
	}
	if a.na < 0 || a.na > 13 || a.nh < 0 || a.nh > 13 || len(a.ins) > 6 {
		return false
	}
	return a.num >= -1000 && a.num <= 1000
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	zero := a.ev == 0 && !a.rec && a.f == 0 && a.t == 0 && len(a.ins) == 0 && a.na == 0 && a.nh == 0 && a.num == 0
	if a.op != "init" || !zero {
		return false
	}
	if editor.engine_init(&s.e, "", editor.config_default(), context.allocator) != .None {
		return false
	}
	s.ready = true
	s.op = "init"
	s.ok = true
	s.pre = snapshot(&s.e, context.allocator)
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready || !valid_ints(a) {
		return false
	}
	text, text_ok := text_from_ids(a.ins, context.allocator)
	if !text_ok {
		return false
	}
	defer if len(text) > 0 {
		delete(text)
	}

	snap_destroy(&s.pre)
	s.pre = snapshot(&s.e, context.allocator) // actual pre-state witness

	e := &s.e
	applied: bool
	err: editor.Error
	status := true
	switch a.op {
	case "replace":
		edit := document.Edit{uint(a.f), uint(a.t), text}
		sel := document.Selection{uint(a.na), uint(a.nh)}
		applied, err = editor.engine_apply_edit(e, edit, sel, document.User_Event(a.ev), a.rec)
		status = applied
	case "insert":
		applied, err = editor.engine_insert_text(e, text)
		status = applied
	case "delete_backward":
		applied, err = editor.engine_delete_backward(e)
		status = applied
	case "delete_forward":
		applied, err = editor.engine_delete_forward(e)
		status = applied
	case "undo":
		applied, err = editor.engine_undo(e)
		status = applied
	case "redo":
		applied, err = editor.engine_redo(e)
		status = applied
	case "set_doc":
		err = editor.engine_set_doc(e, text)
	case "mark_clean":
		err = editor.engine_mark_clean(e)
	case "set_selection":
		editor.engine_set_selection(e, document.Selection{uint(a.na), uint(a.nh)})
	case "select_all":
		editor.engine_select_all(e)
	case "set_composition":
		editor.engine_set_composition(e, document.Range{uint(a.f), uint(a.t)}, a.rec)
	case "set_read_only":
		editor.engine_set_read_only(e, a.rec)
	case "set_viewport":
		editor.engine_set_viewport_height(e, f32(a.num))
		status = editor.engine_viewport_height(e) == f32(a.num) // accepted only when the engine took it
	case "scroll_to":
		editor.engine_scroll_to(e, f32(a.num))
	case "scroll_by":
		editor.engine_scroll_by(e, f32(a.num))
	case "scroll_to_caret":
		editor.engine_scroll_to_caret(e)
	case:
		return false // unknown operation
	}
	if err != .None {
		return false // the model has no resource errors
	}
	s.op = a.op
	s.ok = status
	return true
}

compare_snap :: proc(diffs: ^[dynamic]q.Field_Diff, prefix: string, e: Exp_S, a: Snap) -> bool {
	ok := true
	name :: proc(prefix, field: string) -> string {
		return fmt.tprintf("%s.%s", prefix, field)
	}
	ok = q.check_list(diffs, name(prefix, "text"), e.text, a.text[:]) && ok
	ok = q.check_field(diffs, name(prefix, "sa"), e.sa, a.sa) && ok
	ok = q.check_field(diffs, name(prefix, "sh"), e.sh, a.sh) && ok
	ok = q.check_field(diffs, name(prefix, "ch"), e.ch, a.ch) && ok
	ok = q.check_field(diffs, name(prefix, "cf"), e.cf, a.cf) && ok
	ok = q.check_field(diffs, name(prefix, "ct"), e.ct, a.ct) && ok
	ok = q.check_field(diffs, name(prefix, "ro"), e.ro, a.ro) && ok
	ok = q.check_list(diffs, name(prefix, "base"), e.base, a.base[:]) && ok
	ok = q.check_list(diffs, name(prefix, "done"), e.done, a.done[:]) && ok
	ok = q.check_list(diffs, name(prefix, "undone"), e.undone, a.undone[:]) && ok
	ok = q.check_field(diffs, name(prefix, "rev"), e.rev, a.rev) && ok
	ok = q.check_field(diffs, name(prefix, "lines"), e.lines, a.lines) && ok
	ok = q.check_field(diffs, name(prefix, "vh"), f32(e.vh), a.vh) && ok
	ok = q.check_field(diffs, name(prefix, "scroll"), f32(e.scroll), a.scroll) && ok
	ok = q.check_field(diffs, name(prefix, "dirty"), e.dirty, a.dirty) && ok
	ok = q.check_field(diffs, name(prefix, "vf"), e.vf, a.vf) && ok
	ok = q.check_field(diffs, name(prefix, "vt"), e.vt, a.vt) && ok
	return ok
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.action.op, s.op) && ok
	ok = q.check_field(diffs, "ok", e.ok, s.ok) && ok
	actual := snapshot(&s.e, context.temp_allocator)
	ok = compare_snap(diffs, "st", e.st, actual) && ok
	ok = compare_snap(diffs, "pre", e.pre, s.pre) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	snap_destroy(&s.pre)
	if s.ready {
		editor.engine_destroy(&s.e)
	}
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "editor",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	os.exit(q.run_cli(driver))
}
