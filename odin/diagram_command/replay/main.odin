package main

// Real Odin replay of odin/diagram_command/command.qnt ITF traces.
//
// Every trace runs against a fresh production Session built from JSONL: one element "e"
// (100x100, x = 0) and a connector "c" from its port "p" to the point (500, 0), under catalog 1
// (shape "rect" with port "p" at its right middle). The only inputs are the decoded action
// fields (op, input):
//   batch   a positive k becomes {"op":"move_elements","ids":["e"],"dx":k,"dy":0}; any other
//           entry becomes a move of the missing id "missing", rejected at that index
//   undo/redo   JSON undo / redo requests
//   camera  {"cmd":"set_camera","panX":p,"panY":0,"zoom":1}
//   reload  replace_catalog with catalog 1 or 2 (catalog 2 has no port "p")
// Nothing in the expected state is copied into the implementation. The pre-state is captured
// from the actual session before each step. The index observables are read from the real
// prepared scene: ix_cur is the minimum x of the spatial index content bounds, ix_cat is the
// catalog under which connector "c" resolves its start (right middle of "e" with port p,
// element centre without).

import dc ".."
import cat "../../diagram_catalog"
import edit "../../diagram_edit"
import dg "../../diagram"
import io "../../diagram_io"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import q "../../../vendor/raven/quint-odin"

VARS := []string {
	"op",
	"input",
	"cur",
	"undo",
	"redo",
	"gen",
	"cat",
	"cam",
	"ix_cur",
	"ix_cat",
	"ok",
	"fail_at",
	"changed",
	"can_undo",
	"can_redo",
	"pre_cur",
	"pre_undo",
	"pre_redo",
	"pre_gen",
	"pre_cat",
	"pre_cam",
	"warnings",
}

NA :: min(int) // an observable that the step does not produce

CATALOG_1 :: `{"k":"shape","v":1,"id":"rect","name":"Rectangle","category":"basic","defaultSize":[100,100],"ports":[{"id":"p","x":10000,"y":5000}],"pathLst":[{"w":100,"h":100,"cmds":[{"op":"moveTo","x":0,"y":0},{"op":"close"}]}]}`
CATALOG_2 :: `{"k":"shape","v":1,"id":"rect","name":"Rectangle","category":"basic","defaultSize":[100,100],"ports":[],"pathLst":[{"w":100,"h":100,"cmds":[{"op":"moveTo","x":0,"y":0},{"op":"close"}]}]}`
SEED :: "{\"k\":\"doc\",\"v\":1,\"id\":\"d\",\"title\":\"T\"}\n" +
	"{\"k\":\"el\",\"id\":\"e\",\"shape\":\"rect\",\"x\":0,\"y\":0,\"w\":100,\"h\":100,\"z\":\"a\"}\n" +
	"{\"k\":\"conn\",\"id\":\"c\",\"from\":{\"el\":\"e\",\"port\":\"p\"},\"to\":{\"pt\":[500,0]},\"z\":\"b\"}\n"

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
	cat:      int,
	cam:      int,
	ix_cur:   int,
	ix_cat:   int,
	ok:       bool,
	fail_at:  int,
	changed:  bool,
	can_undo: bool,
	can_redo: bool,
	pre_cur:  int,
	pre_undo: []int,
	pre_redo: []int,
	pre_gen:  int,
	pre_cat:  int,
	pre_cam:  int,
	warnings: int,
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
	r.cat = q.expect_int(q.field_value(row, "cat"), int) or_return
	r.cam = q.expect_int(q.field_value(row, "cam"), int) or_return
	r.ix_cur = q.expect_int(q.field_value(row, "ix_cur"), int) or_return
	r.ix_cat = q.expect_int(q.field_value(row, "ix_cat"), int) or_return
	r.ok = q.expect_bool(q.field_value(row, "ok")) or_return
	r.fail_at = q.expect_int(q.field_value(row, "fail_at"), int) or_return
	r.changed = q.expect_bool(q.field_value(row, "changed")) or_return
	r.can_undo = q.expect_bool(q.field_value(row, "can_undo")) or_return
	r.can_redo = q.expect_bool(q.field_value(row, "can_redo")) or_return
	r.pre_cur = q.expect_int(q.field_value(row, "pre_cur"), int) or_return
	r.pre_undo = decode_int_list(q.field_value(row, "pre_undo"), a) or_return
	r.pre_redo = decode_int_list(q.field_value(row, "pre_redo"), a) or_return
	r.pre_gen = q.expect_int(q.field_value(row, "pre_gen"), int) or_return
	r.pre_cat = q.expect_int(q.field_value(row, "pre_cat"), int) or_return
	r.pre_cam = q.expect_int(q.field_value(row, "pre_cam"), int) or_return
	r.warnings = q.expect_int(q.field_value(row, "warnings"), int) or_return
	return r, nil
}

// ---------------------------------------------------------------------------------------

State :: struct {
	s:        dc.Session,
	lr1:      cat.Load_Result, // stable addresses: the session borrows these catalogs
	lr2:      cat.Load_Result,
	catalogs: bool,
	ready:    bool,
	op:       string,
	input:    [dynamic]int,
	ok:       bool,
	fail_at:  int,
	changed:  bool,
	pre_cur:  int,
	pre_undo: [dynamic]int,
	pre_redo: [dynamic]int,
	pre_gen:  int,
	pre_cat:  int,
	pre_cam:  int,
	// facts read back from the actual wire replies and results of the step
	has_flags:     bool, // the reply carried canUndo / canRedo
	reply_undo:    bool,
	reply_redo:    bool,
	touched:       int, // reply "touched" (batch), else NA
	pan:           int, // reply "panX" (camera), else NA
	reply_changed: int, // reply "changed" (undo/redo) as 0/1, else NA
	error_code:    dc.Error_Code,
	warnings:      int, // len(Reload_Result.warnings)
}

// Parsed compact reply (temp allocator); the object member lookups used below.
parse_reply :: proc(jr: ^dc.Json_Result) -> (io.Value, bool) {
	p := io.parser_make(string(jr.bytes), context.temp_allocator)
	v, ok := io.parse_document(&p)
	return v, ok && v.kind == .Object
}

bool_member :: proc(v: io.Value, key: string) -> (b: bool, ok: bool) {
	i := io.find_member(v.members, key)
	if i < 0 {return false, false}
	m := v.members[i].val
	return m.bits != 0, m.kind == .Bool
}

int_member :: proc(v: io.Value, key: string) -> (n: int, ok: bool) {
	i := io.find_member(v.members, key)
	if i < 0 {return 0, false}
	f, fok := io.as_f64(v.members[i].val)
	return int(f), fok
}

x_of :: proc(d: ^edit.Doc) -> int {
	if len(d.elements) != 1 {return min(int)}
	return int(d.elements[0].x)
}

// Documents of one stack, top first, read from the real revision chain.
stack_xs :: proc(top: ^edit.Revision, allocator: mem.Allocator) -> [dynamic]int {
	out := make([dynamic]int, 0, 4, allocator)
	for r := top; r != nil; r = r.link {
		append(&out, x_of(&r.doc))
	}
	return out
}

cat_of :: proc(st: ^State) -> int {
	c := dc.session_catalog(&st.s)
	if c == &st.lr1.catalog {return 1}
	if c == &st.lr2.catalog {return 2}
	return -1
}

cam_of :: proc(st: ^State) -> int {
	return int(dc.session_camera(&st.s).pan_x / 100)
}

// The prepared index's own account of the document it was built for.
ix_cur_of :: proc(st: ^State) -> int {
	b, has := dg.index_content_bounds(&st.s.scene.index)
	if !has {return min(int)}
	return int(b.min_x)
}

// The catalog under which the real scene resolves connector "c".
ix_cat_of :: proc(st: ^State) -> int {
	res: dc.Result
	dc.execute(&st.s, dc.Cmd_Get_Element{id = "c"}, &res, context.allocator, context.temp_allocator)
	defer dc.result_destroy(&res)
	if res.status != .Ok {return -2}
	d, is_detail := res.response.(dc.Detail)
	if !is_detail {return -3}
	i := io.find_member(d.value.members, "resolvedFrom")
	if i < 0 {return -4}
	pair := d.value.members[i].val
	if len(pair.items) != 2 {return -5}
	x, ok := io.as_f64(pair.items[0])
	if !ok {return -6}
	cur := x_of(dc.session_doc(&st.s))
	switch int(x) - cur {
	case 100:
		return 1
	case 50:
		return 2
	}
	return -7
}

capture_pre :: proc(st: ^State) {
	delete(st.pre_undo)
	delete(st.pre_redo)
	st.pre_cur = x_of(&st.s.ed.current.doc)
	st.pre_undo = stack_xs(st.s.ed.undo_top, context.allocator)
	st.pre_redo = stack_xs(st.s.ed.redo_top, context.allocator)
	st.pre_gen = int(dc.session_generation(&st.s))
	st.pre_cat = cat_of(st)
	st.pre_cam = cam_of(st)
}

apply_init :: proc(st: ^State, a: Action) -> bool {
	if a.op != "init" || len(a.input) != 0 {return false}
	if !cat.load_jsonl(nil, CATALOG_1, &st.lr1, context.allocator) {return false}
	if !cat.load_jsonl(nil, CATALOG_2, &st.lr2, context.allocator) {
		cat.load_result_destroy(&st.lr1)
		return false
	}
	st.catalogs = true
	diag: io.Jsonl_Error
	status := dc.from_jsonl(&st.s, SEED, &st.lr1.catalog, context.allocator, &diag)
	io.err_destroy(&diag)
	if status != .Ok {return false}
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
	st.pre_cat = 1
	st.pre_cam = 0
	st.has_flags = false
	st.touched = NA
	st.pan = NA
	st.reply_changed = NA
	st.error_code = .Invalid_Json
	st.warnings = 0
	return true
}

apply_step :: proc(st: ^State, a: Action) -> bool {
	if !st.ready {return false}
	capture_pre(st)
	clear(&st.input)
	st.fail_at = -1
	st.has_flags = false
	st.touched = NA
	st.pan = NA
	st.reply_changed = NA
	st.error_code = .Invalid_Json
	st.warnings = 0
	switch a.op {
	case "batch":
		sb := strings.builder_make(context.temp_allocator)
		strings.write_string(&sb, `{"cmd":"apply_ops","ops":[`)
		for k, i in a.input {
			append(&st.input, k)
			if i > 0 {strings.write_string(&sb, ",")}
			if k > 0 {
				fmt.sbprintf(&sb, `{{"op":"move_elements","ids":["e"],"dx":%d,"dy":0}}`, k)
			} else {
				strings.write_string(&sb, `{"op":"move_elements","ids":["missing"],"dx":1,"dy":0}`)
			}
		}
		strings.write_string(&sb, `]}`)
		jr: dc.Json_Result
		dc.execute_json(&st.s, strings.to_string(sb), &jr, context.allocator, context.temp_allocator)
		defer dc.json_result_destroy(&jr)
		st.op = "batch"
		#partial switch jr.status {
		case .Ok:
			v, pok := parse_reply(&jr)
			if !pok {return false}
			cu, ok1 := bool_member(v, "canUndo")
			cr, ok2 := bool_member(v, "canRedo")
			tc, ok3 := int_member(v, "touched")
			ci := io.find_member(v.members, "created")
			if !ok1 || !ok2 || !ok3 || ci < 0 || len(v.members[ci].val.items) != 0 {return false}
			st.ok = true
			st.has_flags = true
			st.reply_undo = cu
			st.reply_redo = cr
			st.touched = tc
			st.changed = tc > 0
		case .Command_Error:
			st.ok = false
			st.changed = false
			idx, has := jr.error.op_index.?
			if !has {return false}
			st.fail_at = idx
			st.error_code = jr.error.code
		case:
			return false
		}
	case "undo", "redo":
		if len(a.input) != 0 {return false}
		req := `{"cmd":"undo"}` if a.op == "undo" else `{"cmd":"redo"}`
		jr: dc.Json_Result
		dc.execute_json(&st.s, req, &jr, context.allocator, context.temp_allocator)
		defer dc.json_result_destroy(&jr)
		if jr.status != .Ok {return false}
		v, pok := parse_reply(&jr)
		if !pok {return false}
		cu, ok1 := bool_member(v, "canUndo")
		cr, ok2 := bool_member(v, "canRedo")
		ch, ok3 := bool_member(v, "changed")
		if !ok1 || !ok2 || !ok3 {return false}
		st.op = a.op
		st.ok = true
		st.has_flags = true
		st.reply_undo = cu
		st.reply_redo = cr
		st.changed = ch
		st.reply_changed = 1 if ch else 0
	case "camera":
		if len(a.input) != 1 {return false}
		append(&st.input, a.input[0])
		req := fmt.tprintf(`{{"cmd":"set_camera","panX":%d,"panY":0,"zoom":1}}`, a.input[0])
		jr: dc.Json_Result
		dc.execute_json(&st.s, req, &jr, context.allocator, context.temp_allocator)
		defer dc.json_result_destroy(&jr)
		if jr.status != .Ok {return false}
		v, pok := parse_reply(&jr)
		if !pok {return false}
		px, ok1 := int_member(v, "panX")
		zm, ok2 := int_member(v, "zoom")
		if !ok1 || !ok2 || zm != 1 {return false}
		st.pan = px
		st.op = "camera"
		st.ok = true
		st.changed = false
	case "reload":
		if len(a.input) != 1 {return false}
		append(&st.input, a.input[0])
		target: ^cat.Catalog
		switch a.input[0] {
		case 1:
			target = &st.lr1.catalog
		case 2:
			target = &st.lr2.catalog
		case:
			return false
		}
		rr: dc.Reload_Result
		dc.replace_catalog(&st.s, target, &rr, context.allocator)
		defer dc.reload_result_destroy(&rr)
		if rr.status != .Ok {return false}
		st.warnings = len(rr.warnings)
		st.op = "reload"
		st.ok = true
		st.changed = true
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
	ok = q.check_field(diffs, "cur", e.cur, x_of(&s.ed.current.doc)) && ok

	undo := stack_xs(s.ed.undo_top, context.temp_allocator)
	redo := stack_xs(s.ed.redo_top, context.temp_allocator)
	ok = q.check_list(diffs, "undo", e.undo, undo[:]) && ok
	ok = q.check_list(diffs, "redo", e.redo, redo[:]) && ok
	ok = q.check_field(diffs, "undo_len", len(e.undo), s.ed.undo_len) && ok
	ok = q.check_field(diffs, "redo_len", len(e.redo), s.ed.redo_len) && ok
	ok = q.check_field(diffs, "gen", e.gen, int(dc.session_generation(s))) && ok
	ok = q.check_field(diffs, "cat", e.cat, cat_of(st)) && ok
	ok = q.check_field(diffs, "cam", e.cam, cam_of(st)) && ok
	ok = q.check_field(diffs, "ix_cur", e.ix_cur, ix_cur_of(st)) && ok
	ok = q.check_field(diffs, "ix_cat", e.ix_cat, ix_cat_of(st)) && ok
	ok = q.check_field(diffs, "ok", e.ok, st.ok) && ok
	ok = q.check_field(diffs, "fail_at", e.fail_at, st.fail_at) && ok
	ok = q.check_field(diffs, "changed", e.changed, st.changed) && ok
	ok = q.check_field(diffs, "can_undo", e.can_undo, dc.can_undo(s)) && ok
	ok = q.check_field(diffs, "can_redo", e.can_redo, dc.can_redo(s)) && ok

	ok = q.check_field(diffs, "pre_cur", e.pre_cur, st.pre_cur) && ok
	ok = q.check_list(diffs, "pre_undo", e.pre_undo, st.pre_undo[:]) && ok
	ok = q.check_list(diffs, "pre_redo", e.pre_redo, st.pre_redo[:]) && ok
	ok = q.check_field(diffs, "pre_gen", e.pre_gen, st.pre_gen) && ok
	ok = q.check_field(diffs, "pre_cat", e.pre_cat, st.pre_cat) && ok
	ok = q.check_field(diffs, "pre_cam", e.pre_cam, st.pre_cam) && ok

	// facts read from the actual replies
	ok = q.check_field(diffs, "warnings", e.warnings, st.warnings) && ok
	if st.has_flags {
		ok = q.check_field(diffs, "reply_can_undo", e.can_undo, st.reply_undo) && ok
		ok = q.check_field(diffs, "reply_can_redo", e.can_redo, st.reply_redo) && ok
	} else {
		ok = q.check_field(diffs, "reply_flags_absent", e.op == "batch" && !e.ok || e.op == "camera" || e.op == "reload" || e.op == "init", true) && ok
	}
	want_touched := len(e.input) if e.op == "batch" && e.ok else NA
	ok = q.check_field(diffs, "reply_touched", want_touched, st.touched) && ok
	want_pan := e.cam if e.op == "camera" else NA
	ok = q.check_field(diffs, "reply_pan", want_pan, st.pan) && ok
	want_changed := NA
	if e.op == "undo" || e.op == "redo" {want_changed = 1 if e.changed else 0}
	ok = q.check_field(diffs, "reply_changed", want_changed, st.reply_changed) && ok
	if e.op == "batch" && !e.ok {
		ok = q.check_field(diffs, "error_code", dc.Error_Code.Not_Found, st.error_code) && ok
	}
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
		dc.session_destroy(&st.s)
	}
	if st.catalogs {
		cat.load_result_destroy(&st.lr1)
		cat.load_result_destroy(&st.lr2)
	}
	st^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "diagram_command_session",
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
