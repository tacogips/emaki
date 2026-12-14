package main

// Real Odin replay of odin/diagram_edit/reducer.qnt ITF traces.
//
// Every trace runs against a fresh production Session holding one element "e" at x = 0
// (generation 1). The only inputs are the decoded action fields (op, input): a positive k
// becomes Move_Elements{ids = ["e"], dx = k}, a negative entry becomes a move of the missing
// id "missing", which the reducer rejects at that index. Nothing in the expected state is
// copied into the implementation. The pre-state is captured from the actual session before
// each step; the comparison reads documents by walking the real undo/redo revision chains.

import de ".."
import "core:mem"
import "core:os"
import q "../../../vendor/raven/quint-odin"

VARS := []string {
	"op",
	"input",
	"cur",
	"undo",
	"redo",
	"gen",
	"ok",
	"fail_at",
	"changed",
	"can_undo",
	"can_redo",
	"pre_cur",
	"pre_undo",
	"pre_redo",
	"pre_gen",
}

Action :: struct {
	op:    string,
	input: []int,
}

Expected :: struct {
	op:       string,
	input:    []int,
	cur:      int,
	undo:     []int,
	redo:     []int,
	gen:      int,
	ok:       bool,
	fail_at:  int,
	changed:  bool,
	can_undo: bool,
	can_redo: bool,
	pre_cur:  int,
	pre_undo: []int,
	pre_redo: []int,
	pre_gen:  int,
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
	r.input = decode_int_list(q.field_value(row, "input"), a) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.input = decode_int_list(q.field_value(row, "input"), a) or_return
	r.cur = q.expect_int(q.field_value(row, "cur"), int) or_return
	r.undo = decode_int_list(q.field_value(row, "undo"), a) or_return
	r.redo = decode_int_list(q.field_value(row, "redo"), a) or_return
	r.gen = q.expect_int(q.field_value(row, "gen"), int) or_return
	r.ok = q.expect_bool(q.field_value(row, "ok")) or_return
	r.fail_at = q.expect_int(q.field_value(row, "fail_at"), int) or_return
	r.changed = q.expect_bool(q.field_value(row, "changed")) or_return
	r.can_undo = q.expect_bool(q.field_value(row, "can_undo")) or_return
	r.can_redo = q.expect_bool(q.field_value(row, "can_redo")) or_return
	r.pre_cur = q.expect_int(q.field_value(row, "pre_cur"), int) or_return
	r.pre_undo = decode_int_list(q.field_value(row, "pre_undo"), a) or_return
	r.pre_redo = decode_int_list(q.field_value(row, "pre_redo"), a) or_return
	r.pre_gen = q.expect_int(q.field_value(row, "pre_gen"), int) or_return
	return r, nil
}

// ---------------------------------------------------------------------------------------

State :: struct {
	s:          de.Session,
	ready:      bool,
	op:         string,
	input:      [dynamic]int,
	ok:         bool,
	fail_at:    int,
	changed:    bool,
	pre_cur:    int,
	pre_undo:   [dynamic]int,
	pre_redo:   [dynamic]int,
	pre_gen:    int,
	elements:   [1]de.Element, // backing for the seed document (copied by session_init)
}

x_of :: proc(d: ^de.Doc) -> int {
	if len(d.elements) != 1 {return min(int)}
	return int(d.elements[0].x)
}

// Documents of one stack, top first, read from the real revision chain.
stack_xs :: proc(top: ^de.Revision, allocator: mem.Allocator) -> [dynamic]int {
	out := make([dynamic]int, 0, 4, allocator)
	for r := top; r != nil; r = r.link {
		append(&out, x_of(&r.doc))
	}
	return out
}

capture_pre :: proc(st: ^State) {
	delete(st.pre_undo)
	delete(st.pre_redo)
	st.pre_cur = x_of(&st.s.current.doc)
	st.pre_undo = stack_xs(st.s.undo_top, context.allocator)
	st.pre_redo = stack_xs(st.s.redo_top, context.allocator)
	st.pre_gen = int(de.generation(&st.s))
}

apply_init :: proc(st: ^State, a: Action) -> bool {
	if a.op != "init" || len(a.input) != 0 {return false}
	o: de.Owned_Doc
	if !de.doc_new(&o, "doc", "Title", context.allocator) {return false}
	defer de.doc_destroy(&o)
	st.elements[0] = de.Element {
		id    = "e",
		shape = "rect",
		w     = 10,
		h     = 10,
		z     = "a",
	}
	o.doc.elements = st.elements[:]
	if de.session_init(&st.s, &o.doc, nil, context.allocator) != .Ok {return false}
	o.doc.elements = nil // the owned region never owned the stack-resident seed
	st.ready = true
	st.op = "init"
	st.ok = true
	st.fail_at = -1
	st.changed = false
	st.input = make([dynamic]int, 0, 4, context.allocator)
	st.pre_undo = make([dynamic]int, 0, 4, context.allocator)
	st.pre_redo = make([dynamic]int, 0, 4, context.allocator)
	st.pre_cur = 0
	st.pre_gen = 1
	return true
}

apply_step :: proc(st: ^State, a: Action) -> bool {
	if !st.ready {return false}
	capture_pre(st)
	clear(&st.input)
	st.fail_at = -1
	switch a.op {
	case "batch":
		ids_ok := [1]string{"e"}
		ids_missing := [1]string{"missing"}
		ops := make([]de.Reducer_Op, len(a.input), context.temp_allocator)
		for k, i in a.input {
			append(&st.input, k)
			if k > 0 {
				ops[i] = de.Move_Elements{ids = ids_ok[:], dx = f64(k)}
			} else {
				ops[i] = de.Move_Elements{ids = ids_missing[:], dx = 1}
			}
		}
		res: de.Batch_Result
		de.apply_batch(&st.s, ops, &res, context.allocator)
		defer de.batch_result_destroy(&res)
		st.op = "batch"
		st.ok = res.ok
		st.changed = res.ok && len(ops) > 0
		if !res.ok {
			if res.failure != .Reducer {return false}
			idx, has := res.error.op_index.?
			if !has {return false}
			st.fail_at = idx
		}
	case "undo", "redo", "clear":
		if len(a.input) != 0 {return false}
		info: de.History_Info
		switch a.op {
		case "undo":
			info = de.undo(&st.s)
		case "redo":
			info = de.redo(&st.s)
		case:
			info = de.clear_history(&st.s)
		}
		if info.status != .Ok {return false}
		st.op = a.op
		st.ok = true
		st.changed = info.changed
	case:
		return false
	}
	return true
}

compare :: proc(st: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	s := &st.s
	ok := true
	ok = q.check_field(diffs, "op", e.op, st.op) && ok
	ok = q.check_list(diffs, "input", e.input, st.input[:]) && ok
	ok = q.check_field(diffs, "cur", e.cur, x_of(&s.current.doc)) && ok

	undo := stack_xs(s.undo_top, context.temp_allocator)
	redo := stack_xs(s.redo_top, context.temp_allocator)
	ok = q.check_list(diffs, "undo", e.undo, undo[:]) && ok
	ok = q.check_list(diffs, "redo", e.redo, redo[:]) && ok
	ok = q.check_field(diffs, "undo_len", len(e.undo), s.undo_len) && ok
	ok = q.check_field(diffs, "redo_len", len(e.redo), s.redo_len) && ok
	ok = q.check_field(diffs, "gen", e.gen, int(de.generation(s))) && ok
	ok = q.check_field(diffs, "ok", e.ok, st.ok) && ok
	ok = q.check_field(diffs, "fail_at", e.fail_at, st.fail_at) && ok
	ok = q.check_field(diffs, "changed", e.changed, st.changed) && ok
	ok = q.check_field(diffs, "can_undo", e.can_undo, s.undo_len > 0) && ok
	ok = q.check_field(diffs, "can_redo", e.can_redo, s.redo_len > 0) && ok

	ok = q.check_field(diffs, "pre_cur", e.pre_cur, st.pre_cur) && ok
	ok = q.check_list(diffs, "pre_undo", e.pre_undo, st.pre_undo[:]) && ok
	ok = q.check_list(diffs, "pre_redo", e.pre_redo, st.pre_redo[:]) && ok
	ok = q.check_field(diffs, "pre_gen", e.pre_gen, st.pre_gen) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(st: ^State) {
	delete(st.input)
	delete(st.pre_undo)
	delete(st.pre_redo)
	if st.ready {
		de.session_destroy(&st.s)
	}
	st^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "diagram_edit_history",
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
