#+build darwin
package main

// Real Odin replay of odin/diagram_command/shared.qnt ITF traces.
//
// Every trace runs against a fresh stand-alone edit session (one 100x100 flowchart/rect
// "element-one" at x = 0, bundled catalog), an external camera and a bound diagram_input
// controller. The two writers alternate exactly as in the model:
//   j_move k   JSON apply_ops move_elements element-one by k, through execute_json_borrowed
//   j_fail     JSON batch moving the missing id "missing" (Command_Error, nothing changes)
//   j_badcat   JSON call bound to a second, separately loaded catalog (Invalid_Input)
//   j_oom      JSON j_move whose result allocator fails (Out_Of_Memory after preparation)
//   j_undo, j_redo, j_cam p (set_camera panX=p), j_read (get_element element-one)
//   c_down     real Pointer_Down on the element, at its actual x + 50
//   c_move d   real Pointer_Move by d to the right of the press
//   c_up       real Pointer_Up at the last move
//   c_undo, c_redo   real Key_Event
// The only inputs taken from the trace are (op, input). Everything compared is read back from
// the real session, camera, history chains and JSON replies; the pre-state is captured from the
// actual session before each step. `changed` is whether the real generation advanced. The
// gesture variables (gs, cap, dx and their pre copies) are model-internal; their effect is
// compared through the document, the history and the generation. The status of controller
// events is not compared (a stale release may report a status), only their effect.

import dc ".."
import cat "../../diagram_catalog"
import dg "../../diagram"
import edit "../../diagram_edit"
import inp "../../diagram_input"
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
	"cam",
	"gs",
	"cap",
	"dx",
	"ok",
	"changed",
	"can_undo",
	"can_redo",
	"reply",
	"pre_cur",
	"pre_undo",
	"pre_redo",
	"pre_gen",
	"pre_cam",
	"pre_gs",
	"pre_cap",
	"pre_dx",
}

NA :: -1 // the model's "no observation"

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
	cam:      int,
	ok:       bool,
	changed:  bool,
	can_undo: bool,
	can_redo: bool,
	reply:    int,
	pre_cur:  int,
	pre_undo: []int,
	pre_redo: []int,
	pre_gen:  int,
	pre_cam:  int,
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
	r.cam = q.expect_int(q.field_value(row, "cam"), int) or_return
	r.ok = q.expect_bool(q.field_value(row, "ok")) or_return
	r.changed = q.expect_bool(q.field_value(row, "changed")) or_return
	r.can_undo = q.expect_bool(q.field_value(row, "can_undo")) or_return
	r.can_redo = q.expect_bool(q.field_value(row, "can_redo")) or_return
	r.reply = q.expect_int(q.field_value(row, "reply"), int) or_return
	r.pre_cur = q.expect_int(q.field_value(row, "pre_cur"), int) or_return
	r.pre_undo = decode_int_list(q.field_value(row, "pre_undo"), a) or_return
	r.pre_redo = decode_int_list(q.field_value(row, "pre_redo"), a) or_return
	r.pre_gen = q.expect_int(q.field_value(row, "pre_gen"), int) or_return
	r.pre_cam = q.expect_int(q.field_value(row, "pre_cam"), int) or_return
	return r, nil
}

// ---------------------------------------------------------------------------------------

State :: struct {
	// stable addresses: the edit session, controller and camera are borrowed by address
	lr:       cat.Load_Result,
	other:    cat.Load_Result, // an identical catalog at another address (j_badcat)
	ed:       edit.Session,
	cam:      dg.Diagram_Camera,
	ctl:      inp.Controller,
	catalogs: bool,
	ready:    bool,
	ctl_up:   bool,
	op:       string,
	input:    [dynamic]int,
	ok:       bool,
	changed:  bool,
	pre_cur:  int,
	pre_undo: [dynamic]int,
	pre_redo: [dynamic]int,
	pre_gen:  int,
	pre_cam:  int,
	reply:    int,
	// replies read back from the JSON calls
	has_flags:   bool,
	reply_undo:  bool,
	reply_redo:  bool,
	// the current gesture, derived from the real session at the press
	down_x:  int,
	drag_dx: int,
}

// An allocator that fails every allocation (the reply bytes of j_oom).
fail_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		return nil, .Out_Of_Memory
	}
	return nil, nil
}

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

stack_xs :: proc(top: ^edit.Revision, allocator: mem.Allocator) -> [dynamic]int {
	out := make([dynamic]int, 0, 4, allocator)
	for r := top; r != nil; r = r.link {
		append(&out, x_of(&r.doc))
	}
	return out
}

cam_of :: proc(st: ^State) -> int {
	return int(st.cam.pan_x / 100)
}

capture_pre :: proc(st: ^State) {
	delete(st.pre_undo)
	delete(st.pre_redo)
	st.pre_cur = x_of(&st.ed.current.doc)
	st.pre_undo = stack_xs(st.ed.undo_top, context.allocator)
	st.pre_redo = stack_xs(st.ed.redo_top, context.allocator)
	st.pre_gen = int(st.ed.generation)
	st.pre_cam = cam_of(st)
}

apply_init :: proc(st: ^State, a: Action) -> bool {
	if a.op != "init" || len(a.input) != 0 {return false}
	if !cat.load_builtin(&st.lr, context.allocator) {return false}
	if !cat.load_builtin(&st.other, context.allocator) {
		cat.load_result_destroy(&st.lr)
		return false
	}
	st.catalogs = true
	o: edit.Owned_Doc
	if !edit.doc_new(&o, "doc", "Document", context.allocator) {return false}
	defer edit.doc_destroy(&o)
	els := [1]edit.Element{{id = "element-one", shape = "flowchart/rect", x = 0, y = 0, w = 100, h = 100, z = "a"}}
	o.doc.elements = els[:]
	status := edit.session_init(&st.ed, &o.doc, cat.view(&st.lr.catalog), context.allocator)
	o.doc.elements = nil // the owned region never owned the stack-resident seed
	if status != .Ok {return false}
	st.ready = true
	st.cam = dg.camera_default()
	if inp.controller_init(&st.ctl, context.allocator) != .Ok {return false}
	st.ctl_up = true
	st.ctl.editable = true
	b := inp.Binding {
		session       = &st.ed,
		catalog       = &st.lr.catalog,
		session_epoch = 1,
		catalog_epoch = 1,
	}
	if inp.controller_bind(&st.ctl, b) != .Ok {return false}
	st.op = "init"
	st.ok = true
	st.changed = false
	st.input = make([dynamic]int, 0, 4, context.allocator)
	st.pre_undo = make([dynamic]int, 0, 4, context.allocator)
	st.pre_redo = make([dynamic]int, 0, 4, context.allocator)
	st.pre_cur = 0
	st.pre_gen = 1
	st.pre_cam = 0
	st.reply = NA
	return true
}

// One borrowed JSON call; reads flags and the observed x out of the actual reply.
json_call :: proc(st: ^State, req: string, res_a: mem.Allocator, catalog: ^cat.Catalog) -> dc.Status {
	jr: dc.Json_Result
	dc.execute_json_borrowed(&st.ed, &st.cam, catalog, req, &jr, res_a, context.temp_allocator)
	defer dc.json_result_destroy(&jr)
	if jr.status != .Ok {return jr.status}
	v, pok := parse_reply(&jr)
	if !pok {return .Invalid_Input}
	cu, ok1 := bool_member(v, "canUndo")
	cr, ok2 := bool_member(v, "canRedo")
	if ok1 && ok2 {
		st.has_flags = true
		st.reply_undo = cu
		st.reply_redo = cr
	}
	if x, has := int_member(v, "x"); has && st.op == "j_read" {st.reply = x}
	return .Ok
}

move_request :: proc(id: string, k: int) -> string {
	return fmt.tprintf(`{{"cmd":"apply_ops","ops":[{{"op":"move_elements","ids":["%s"],"dx":%d,"dy":0}}]}}`, id, k)
}

send :: proc(st: ^State, ev: inp.Event) {
	out: inp.Outcome
	defer inp.outcome_destroy(&out)
	_ = inp.handle_event(&st.ctl, ev, &out, context.allocator)
}

apply_step :: proc(st: ^State, a: Action) -> bool {
	if !st.ready {return false}
	capture_pre(st)
	clear(&st.input)
	st.has_flags = false
	st.reply = NA
	st.op = a.op
	st.ok = true
	plain := context.allocator
	switch a.op {
	case "j_move", "j_oom":
		if len(a.input) != 1 || a.input[0] <= 0 {return false}
		append(&st.input, a.input[0])
		res_a := plain
		if a.op == "j_oom" {res_a = mem.Allocator{procedure = fail_proc}}
		status := json_call(st, move_request("element-one", a.input[0]), res_a, &st.lr.catalog)
		if a.op == "j_oom" {
			if status != .Out_Of_Memory {return false}
		} else if status != .Ok {
			return false
		}
		st.ok = status == .Ok
	case "j_fail":
		append(&st.input, 0)
		status := json_call(st, move_request("missing", 1), plain, &st.lr.catalog)
		if status != .Command_Error {return false}
		st.ok = false
	case "j_badcat":
		status := json_call(st, `{"cmd":"list_shapes"}`, plain, &st.other.catalog)
		if status != .Invalid_Input {return false}
		st.ok = false
	case "j_undo", "j_redo":
		req := `{"cmd":"undo"}` if a.op == "j_undo" else `{"cmd":"redo"}`
		if json_call(st, req, plain, &st.lr.catalog) != .Ok {return false}
	case "j_cam":
		if len(a.input) != 1 {return false}
		append(&st.input, a.input[0])
		req := fmt.tprintf(`{{"cmd":"set_camera","panX":%d,"panY":0,"zoom":1}}`, a.input[0])
		if json_call(st, req, plain, &st.lr.catalog) != .Ok {return false}
	case "j_read":
		if json_call(st, `{"cmd":"get_element","id":"element-one"}`, plain, &st.lr.catalog) != .Ok {return false}
		if st.reply == NA {return false}
	case "c_down":
		st.down_x = x_of(&st.ed.current.doc)
		st.drag_dx = 0
		send(st, inp.Pointer_Down{pos = {f64(st.down_x + 50), 50}, button = .Left})
	case "c_move":
		if len(a.input) != 1 {return false}
		append(&st.input, a.input[0])
		st.drag_dx = a.input[0]
		send(st, inp.Pointer_Move{pos = {f64(st.down_x + 50 + st.drag_dx), 50}})
	case "c_up":
		send(st, inp.Pointer_Up{button = .Left, pos = [2]f64{f64(st.down_x + 50 + st.drag_dx), 50}})
	case "c_undo":
		send(st, inp.Key_Event{cmd = .Undo})
	case "c_redo":
		send(st, inp.Key_Event{cmd = .Redo})
	case:
		return false
	}
	st.changed = int(st.ed.generation) != st.pre_gen
	return true
}

compare :: proc(st: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.op, st.op) && ok
	ok = q.check_list(diffs, "input", e.input, st.input[:]) && ok
	ok = q.check_field(diffs, "cur", e.cur, x_of(&st.ed.current.doc)) && ok

	undo := stack_xs(st.ed.undo_top, context.temp_allocator)
	redo := stack_xs(st.ed.redo_top, context.temp_allocator)
	ok = q.check_list(diffs, "undo", e.undo, undo[:]) && ok
	ok = q.check_list(diffs, "redo", e.redo, redo[:]) && ok
	ok = q.check_field(diffs, "undo_len", len(e.undo), st.ed.undo_len) && ok
	ok = q.check_field(diffs, "redo_len", len(e.redo), st.ed.redo_len) && ok
	ok = q.check_field(diffs, "gen", e.gen, int(st.ed.generation)) && ok
	ok = q.check_field(diffs, "cam", e.cam, cam_of(st)) && ok
	// controller events report a status that is not modelled (a stale release); only the JSON
	// calls have a modelled success
	if !strings.has_prefix(e.op, "c_") {
		ok = q.check_field(diffs, "ok", e.ok, st.ok) && ok
	}
	ok = q.check_field(diffs, "changed", e.changed, st.changed) && ok
	info := edit.history_info(&st.ed, false)
	ok = q.check_field(diffs, "can_undo", e.can_undo, info.can_undo) && ok
	ok = q.check_field(diffs, "can_redo", e.can_redo, info.can_redo) && ok
	ok = q.check_field(diffs, "reply", e.reply, st.reply) && ok
	// the borrowed catalog identity never changes
	ok = q.check_field(diffs, "catalog_identity", true, st.ed.catalog == cat.view(&st.lr.catalog)) && ok

	ok = q.check_field(diffs, "pre_cur", e.pre_cur, st.pre_cur) && ok
	ok = q.check_list(diffs, "pre_undo", e.pre_undo, st.pre_undo[:]) && ok
	ok = q.check_list(diffs, "pre_redo", e.pre_redo, st.pre_redo[:]) && ok
	ok = q.check_field(diffs, "pre_gen", e.pre_gen, st.pre_gen) && ok
	ok = q.check_field(diffs, "pre_cam", e.pre_cam, st.pre_cam) && ok

	// flags carried by the actual JSON reply agree with the real chains
	if st.has_flags {
		ok = q.check_field(diffs, "reply_can_undo", info.can_undo, st.reply_undo) && ok
		ok = q.check_field(diffs, "reply_can_redo", info.can_redo, st.reply_redo) && ok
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
	if st.ctl_up {
		inp.controller_detach(&st.ctl)
		inp.controller_destroy(&st.ctl)
	}
	if st.ready {
		edit.session_destroy(&st.ed)
	}
	if st.catalogs {
		cat.load_result_destroy(&st.lr)
		cat.load_result_destroy(&st.other)
	}
	st^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "diagram_command_shared",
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
