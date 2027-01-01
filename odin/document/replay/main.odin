package main

// Real Odin replay of odin/document/history.qnt ITF traces.
//
// Each trace runs against a fresh document.History. The only inputs are the
// decoded action fields (op, budget, key); nothing in the expected state is
// ever copied into the implementation. The comparison reads the History through
// its public queries and read-only stack views, and maps each retained entry to
// a catalog key only after checking its full contents (strings, directed
// selections and charge) against the catalog.
//
// Memory: values decoded for a step live in the driver's per-step arena. All
// persistent state (the History, the returned entry, the witness lists) uses
// context.allocator, which `run_cli` wraps in a tracking allocator. Cleanup
// releases the returned entry and the History on every exit path.

import "core:mem"
import "core:os"
import document ".."
import q "../../../vendor/raven/quint-odin"

// ---------------------------------------------------------------------------
// Catalog (must mirror the table at the top of history.qnt; charges are NOT
// copied here: edit_entry_init computes 128 + len(removed) + len(inserted) itself).

CATALOG_SIZE :: 6
LONG_LEN :: 138

Catalog_Entry :: struct {
	before: string,
	after:  string, // empty for key 4, see catalog_after
	bsel:   document.Selection,
	asel:   document.Selection,
}

CATALOG := [CATALOG_SIZE]Catalog_Entry {
	{"a", "b", {1, 0}, {0, 1}},
	{"a", "ab", {1, 1}, {2, 1}},
	{"ab", "abc", {0, 2}, {3, 3}},
	{"漢", "😀", {3, 0}, {0, 4}},
	{"", "", {0, 0}, {138, 0}},
	{"b", "c", {0, 1}, {1, 1}},
}

LONG_TEXT: [LONG_LEN]u8

@(init)
init_long_text :: proc "contextless" () {
	for i in 0 ..< LONG_LEN {
		LONG_TEXT[i] = 'x'
	}
}

catalog_after :: proc(key: int) -> string {
	if key == 4 {
		return string(LONG_TEXT[:])
	}
	return CATALOG[key].after
}

// Full-content match: strings, both selections and the computed charge.
catalog_matches :: proc(e: document.Edit_View, key: int) -> bool {
	c := CATALOG[key]
	after := catalog_after(key)
	from := uint(key) if key == 1 || key == 2 else 0
	removed, inserted := c.before[int(from):], after[int(from):]
	same_docs := e.from == from && e.removed == removed && e.inserted == inserted && len(e.bridge) == 0
	same_sels := e.before_sel == c.bsel && e.after_sel == c.asel
	charge := document.ENTRY_OVERHEAD + uint(len(removed)) + uint(len(inserted))
	return same_docs && same_sels && e.bytes == charge
}

// Catalog key of an entry, or -1 if it matches none.
catalog_key :: proc(e: document.Edit_View) -> int {
	for key in 0 ..< CATALOG_SIZE {
		if catalog_matches(e, key) {
			return key
		}
	}
	return -1
}

BUDGETS := [4]int{0, 130, 260, 265}

budget_allowed :: proc(b: int) -> bool {
	for x in BUDGETS {
		if x == b {
			return true
		}
	}
	return false
}

// ---------------------------------------------------------------------------
// Typed action and expected state, decoded by hand (reviewed adapters).

Action :: struct {
	op:     string,
	budget: int,
	key:    int,
}

Expected :: struct {
	op:          string,
	budget:      int,
	key:         int,
	done:        []int,
	undone:      []int,
	reduced:     bool,
	has_ret:     bool,
	ret:         int,
	total:       int,
	pre_done:    []int,
	pre_undone:  []int,
	pre_reduced: bool,
}

VARS := []string {
	"op",
	"budget",
	"key",
	"done",
	"undone",
	"reduced",
	"has_ret",
	"ret",
	"total",
	"pre_done",
	"pre_undone",
	"pre_reduced",
}

decode_int_list :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.budget = q.expect_int(q.field_value(row, "budget"), int) or_return
	r.key = q.expect_int(q.field_value(row, "key"), int) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.budget = q.expect_int(q.field_value(row, "budget"), int) or_return
	r.key = q.expect_int(q.field_value(row, "key"), int) or_return
	r.done = decode_int_list(q.field_value(row, "done"), a) or_return
	r.undone = decode_int_list(q.field_value(row, "undone"), a) or_return
	r.reduced = q.expect_bool(q.field_value(row, "reduced")) or_return
	r.has_ret = q.expect_bool(q.field_value(row, "has_ret")) or_return
	r.ret = q.expect_int(q.field_value(row, "ret"), int) or_return
	r.total = q.expect_int(q.field_value(row, "total"), int) or_return
	r.pre_done = decode_int_list(q.field_value(row, "pre_done"), a) or_return
	r.pre_undone = decode_int_list(q.field_value(row, "pre_undone"), a) or_return
	r.pre_reduced = q.expect_bool(q.field_value(row, "pre_reduced")) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state

Op :: enum u8 {
	Init,
	Push,
	Undo,
	Redo,
	Trim,
	Reset,
}

op_name :: proc(o: Op) -> string {
	switch o {
	case .Init:
		return "init"
	case .Push:
		return "push"
	case .Undo:
		return "undo"
	case .Redo:
		return "redo"
	case .Trim:
		return "trim"
	case .Reset:
		return "reset"
	}
	return "?"
}

State :: struct {
	h:           document.History,
	ready:       bool,
	op:          Op,
	key:         int, // the push key that was applied, else 0
	has_ret:     bool,
	ret:         document.History_Entry, // owned; valid while has_ret
	pre_done:    [dynamic]int, // catalog keys of the pre-state, from actual contents
	pre_undone:  [dynamic]int,
	pre_reduced: bool,
}

// Keys of one stack, oldest first, from the actual contents (-1 = no match).
stack_keys :: proc(h: ^document.History, done: bool, allocator: mem.Allocator) -> [dynamic]int {
	out := make([dynamic]int, 0, 4, allocator)
	depth := document.history_undo_depth(h) if done else document.history_redo_depth(h)
	for i in 0 ..< depth {
		view: document.Edit_View
		ok: bool
		if done {
			view, ok = document.edit_history_undo_at(h, i)
		} else {
			view, ok = document.edit_history_redo_at(h, i)
		}
		append(&out, catalog_key(view) if ok else -2)
	}
	return out
}

release_ret :: proc(s: ^State) {
	if s.ret.ready {
		document.entry_destroy(&s.ret)
	}
	s.has_ret = false
}

capture_pre :: proc(s: ^State) {
	delete(s.pre_done)
	delete(s.pre_undone)
	s.pre_done = stack_keys(&s.h, true, context.allocator)
	s.pre_undone = stack_keys(&s.h, false, context.allocator)
	s.pre_reduced = document.history_reduced(&s.h)
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || !budget_allowed(a.budget) || a.key != 0 {
		return false
	}
	document.history_init(&s.h, uint(a.budget), context.allocator)
	s.ready = true
	s.op = .Init
	s.key = 0
	s.pre_done = make([dynamic]int, 0, 4, context.allocator)
	s.pre_undone = make([dynamic]int, 0, 4, context.allocator)
	s.pre_reduced = false
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready {
		return false
	}
	release_ret(s)
	switch a.op {
	case "push":
		if a.key < 0 || a.key >= CATALOG_SIZE {
			return false
		}
		capture_pre(s)
		c := CATALOG[a.key]
		e: document.History_Entry
		from := uint(a.key) if a.key == 1 || a.key == 2 else 0
		if document.edit_entry_init(&e, from, c.before[int(from):], catalog_after(a.key)[int(from):], c.bsel, c.asel, context.allocator) != .None {
			return false
		}
		if document.history_push(&s.h, &e) != .None {
			document.entry_destroy(&e)
			return false
		}
		s.op = .Push
		s.key = a.key
	case "undo", "redo":
		if a.key != 0 {
			return false
		}
		capture_pre(s)
		found: bool
		err: document.Error
		if a.op == "undo" {
			found, err = document.history_undo(&s.h, &s.ret)
			s.op = .Undo
		} else {
			found, err = document.history_redo(&s.h, &s.ret)
			s.op = .Redo
		}
		if err != .None {
			return false
		}
		s.has_ret = found
		s.key = 0
	case "trim":
		if a.key != 0 {
			return false
		}
		capture_pre(s)
		document.history_trim(&s.h)
		s.op = .Trim
		s.key = 0
	case "reset":
		if a.key != 0 {
			return false
		}
		capture_pre(s)
		document.history_reset(&s.h)
		s.op = .Reset
		s.key = 0
	case:
		return false // unknown input
	}
	return true
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	h := &s.h
	ok := true
	ok = q.check_field(diffs, "op", e.op, op_name(s.op)) && ok
	ok = q.check_field(diffs, "budget", e.budget, int(document.history_budget(h))) && ok
	ok = q.check_field(diffs, "key", e.key, s.key) && ok

	done := stack_keys(h, true, context.temp_allocator)
	undone := stack_keys(h, false, context.temp_allocator)
	ok = q.check_list(diffs, "done", e.done, done[:]) && ok
	ok = q.check_list(diffs, "undone", e.undone, undone[:]) && ok
	ok = q.check_field(diffs, "undo_depth", len(e.done), int(document.history_undo_depth(h))) && ok
	ok = q.check_field(diffs, "redo_depth", len(e.undone), int(document.history_redo_depth(h))) && ok
	ok = q.check_field(diffs, "reduced", e.reduced, document.history_reduced(h)) && ok
	ok = q.check_field(diffs, "total", e.total, int(document.history_total_bytes(h))) && ok

	ret_key := 0
	if s.has_ret {
		ret_key = catalog_key(document.edit_entry_view(&s.ret))
	}
	ok = q.check_field(diffs, "has_ret", e.has_ret, s.has_ret) && ok
	ok = q.check_field(diffs, "ret", e.ret, ret_key) && ok

	ok = q.check_list(diffs, "pre_done", e.pre_done, s.pre_done[:]) && ok
	ok = q.check_list(diffs, "pre_undone", e.pre_undone, s.pre_undone[:]) && ok
	ok = q.check_field(diffs, "pre_reduced", e.pre_reduced, s.pre_reduced) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	release_ret(s)
	delete(s.pre_done)
	delete(s.pre_undone)
	if s.ready {
		document.history_destroy(&s.h)
	}
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "document_history",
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
