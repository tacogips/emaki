#+build darwin
#+test
// shared_test.odin: native tests of the borrowed-session bridge (execute_json_borrowed). A
// standalone edit.Session, camera and catalog are edited both by JSON commands and by the real
// diagram_input controller, alternating between calls as the Metal window will do. Darwin only
// because diagram_input is a window-side package.
package emaki_diagram_command

import dg "../diagram"
import cat "../diagram_catalog"
import edit "../diagram_edit"
import inp "../diagram_input"
import "core:mem"
import "core:strings"
import "core:testing"

// ---------------------------------------------------------------------------------------
// Fixture: bundled catalog, one 100x100 flowchart/rect "element-one" at (0,0) at g = 1, an
// external camera and (optionally) a bound controller. Everything stays at one address.
// ---------------------------------------------------------------------------------------

Sh_Rig :: struct {
	lr:       cat.Load_Result,
	ed:       edit.Session,
	cam:      dg.Diagram_Camera,
	ctl:      inp.Controller,
	a:        mem.Allocator,
	with_ctl: bool,
}

sh_rig :: proc(t: ^testing.T, r: ^Sh_Rig, a: mem.Allocator, with_ctl := true) -> bool {
	r.a = a
	r.with_ctl = with_ctl
	if !testing.expect(t, cat.load_builtin(&r.lr, a), "builtin catalog") {return false}
	o: edit.Owned_Doc
	if !testing.expect(t, edit.doc_new(&o, "doc", "Document", context.allocator)) {
		cat.load_result_destroy(&r.lr)
		return false
	}
	defer edit.doc_destroy(&o)
	els := [1]edit.Element{{id = "element-one", shape = "flowchart/rect", x = 0, y = 0, w = 100, h = 100, z = "a"}}
	o.doc.elements = els[:]
	st := edit.session_init(&r.ed, &o.doc, cat.view(&r.lr.catalog), a)
	o.doc.elements = nil // the owned region never owned the stack-resident seed
	if !testing.expect_value(t, st, edit.Status.Ok) {
		cat.load_result_destroy(&r.lr)
		return false
	}
	r.cam = dg.camera_default()
	if with_ctl {
		ok := testing.expect_value(t, inp.controller_init(&r.ctl, context.allocator), inp.Status.Ok)
		r.ctl.editable = true
		ok = ok && testing.expect_value(t, inp.controller_bind(&r.ctl, inp.Binding{session = &r.ed, catalog = &r.lr.catalog, session_epoch = 1, catalog_epoch = 1}), inp.Status.Ok)
		if !ok {
			edit.session_destroy(&r.ed)
			cat.load_result_destroy(&r.lr)
			return false
		}
	}
	return true
}

sh_rig_destroy :: proc(r: ^Sh_Rig) {
	if r.with_ctl {
		inp.controller_detach(&r.ctl)
		inp.controller_destroy(&r.ctl)
	}
	edit.session_destroy(&r.ed)
	cat.load_result_destroy(&r.lr)
}

sh_event :: proc(r: ^Sh_Rig, ev: inp.Event) -> inp.Status {
	out: inp.Outcome
	defer inp.outcome_destroy(&out)
	return inp.handle_event(&r.ctl, ev, &out, context.allocator)
}

sh_down :: proc(x, y: f64) -> inp.Event {
	return inp.Pointer_Down{pos = {x, y}, button = .Left}
}

sh_move :: proc(x, y: f64) -> inp.Event {
	return inp.Pointer_Move{pos = {x, y}}
}

sh_up :: proc(x, y: f64) -> inp.Event {
	return inp.Pointer_Up{button = .Left, pos = [2]f64{x, y}}
}

sh_key :: proc(c: inp.Command) -> inp.Event {
	return inp.Key_Event{cmd = c}
}

sh_pos :: proc(r: ^Sh_Rig, id: string) -> (x, y: f64, ok: bool) {
	d := &r.ed.current.doc
	for i in 0 ..< len(d.elements) {
		if d.elements[i].id == id {return d.elements[i].x, d.elements[i].y, true}
	}
	return 0, 0, false
}

sh_expect_pos :: proc(t: ^testing.T, r: ^Sh_Rig, x, y: f64, loc := #caller_location) {
	gx, gy, ok := sh_pos(r, "element-one")
	testing.expect(t, ok, "element-one exists", loc = loc)
	testing.expect_value(t, gx, x, loc)
	testing.expect_value(t, gy, y, loc)
}

// One borrowed call; the reply text is cloned to the temp allocator.
sh_call_with :: proc(r: ^Sh_Rig, req: string, res_a, scr_a: mem.Allocator) -> (st: Status, text: string, code: Error_Code) {
	jr: Json_Result
	execute_json_borrowed(&r.ed, &r.cam, &r.lr.catalog, req, &jr, res_a, scr_a)
	defer json_result_destroy(&jr)
	st = jr.status
	#partial switch st {
	case .Ok:
		text = strings.clone(string(jr.bytes), context.temp_allocator)
	case .Command_Error:
		code = jr.error.code
	}
	return
}

sh_call :: proc(r: ^Sh_Rig, req: string) -> (Status, string, Error_Code) {
	return sh_call_with(r, req, context.allocator, context.allocator)
}

sh_ok :: proc(t: ^testing.T, r: ^Sh_Rig, req: string, loc := #caller_location) -> string {
	st, text, _ := sh_call(r, req)
	testing.expect_value(t, st, Status.Ok, loc)
	return text
}

SH_MOVE_5 :: `{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["element-one"],"dx":5,"dy":0}]}`

Sh_Snap :: struct {
	doc:      edit.Owned_Doc,
	gen:      u64,
	undo_len: int,
	redo_len: int,
	cam:      dg.Diagram_Camera,
	current:  ^edit.Revision,
	undo_top: ^edit.Revision,
	redo_top: ^edit.Revision,
}

sh_snap_take :: proc(r: ^Sh_Rig) -> Sh_Snap {
	sn: Sh_Snap
	ok := edit.doc_clone(&sn.doc, &r.ed.current.doc, context.allocator)
	assert(ok)
	sn.gen = r.ed.generation
	sn.undo_len = r.ed.undo_len
	sn.redo_len = r.ed.redo_len
	sn.cam = r.cam
	sn.current = r.ed.current
	sn.undo_top = r.ed.undo_top
	sn.redo_top = r.ed.redo_top
	return sn
}

sh_snap_free :: proc(sn: ^Sh_Snap) {
	edit.doc_destroy(&sn.doc)
}

sh_snap_same :: proc(t: ^testing.T, r: ^Sh_Rig, sn: ^Sh_Snap, loc := #caller_location) {
	testing.expect(t, edit.doc_equal(&r.ed.current.doc, &sn.doc.doc), "document unchanged", loc = loc)
	testing.expect_value(t, r.ed.generation, sn.gen, loc)
	testing.expect_value(t, r.ed.undo_len, sn.undo_len, loc)
	testing.expect_value(t, r.ed.redo_len, sn.redo_len, loc)
	testing.expect(t, r.cam == sn.cam, "camera unchanged", loc = loc)
	testing.expect(t, r.ed.current == sn.current, "same current revision", loc = loc)
	testing.expect(t, r.ed.undo_top == sn.undo_top, "same undo chain", loc = loc)
	testing.expect(t, r.ed.redo_top == sn.redo_top, "same redo chain", loc = loc)
}

// ---------------------------------------------------------------------------------------
// Alternating writers: controller gestures and JSON commands on one session
// ---------------------------------------------------------------------------------------

@(test)
shared_alternating_writers :: proc(t: ^testing.T) {
	r: Sh_Rig
	if !sh_rig(t, &r, context.allocator) {return}
	defer sh_rig_destroy(&r)
	testing.expect_value(t, r.ed.generation, u64(1))

	// preview: no document change, a borrowed read in the middle leaves the gesture usable
	testing.expect_value(t, sh_event(&r, sh_down(50, 50)), inp.Status.Ok)
	testing.expect_value(t, sh_event(&r, sh_move(70, 60)), inp.Status.Ok)
	testing.expect_value(t, r.ed.generation, u64(1))
	sh_ok(t, &r, `{"cmd":"list_shapes"}`)
	sh_expect_pos(t, &r, 0, 0)
	testing.expect_value(t, sh_event(&r, sh_up(70, 60)), inp.Status.Ok)
	sh_expect_pos(t, &r, 20, 10)
	testing.expect_value(t, r.ed.generation, u64(2))
	testing.expect_value(t, r.ed.undo_len, 1)

	sh_ok(t, &r, SH_MOVE_5)
	sh_expect_pos(t, &r, 25, 10)
	testing.expect_value(t, r.ed.generation, u64(3))
	testing.expect_value(t, r.ed.undo_len, 2)

	testing.expect_value(t, sh_event(&r, sh_key(.Undo)), inp.Status.Ok)
	sh_expect_pos(t, &r, 20, 10)
	testing.expect_value(t, r.ed.generation, u64(4))

	reply := sh_ok(t, &r, `{"cmd":"undo"}`)
	testing.expect_value(t, reply, `{"canRedo":true,"canUndo":false,"changed":true}`)
	sh_expect_pos(t, &r, 0, 0)
	testing.expect_value(t, r.ed.generation, u64(5))
	testing.expect_value(t, r.ed.redo_len, 2)

	testing.expect_value(t, sh_event(&r, sh_key(.Redo)), inp.Status.Ok)
	sh_expect_pos(t, &r, 20, 10)
	testing.expect_value(t, r.ed.generation, u64(6))

	reply = sh_ok(t, &r, `{"cmd":"redo"}`)
	testing.expect_value(t, reply, `{"canRedo":false,"canUndo":true,"changed":true}`)
	sh_expect_pos(t, &r, 25, 10)
	testing.expect_value(t, r.ed.generation, u64(7))
	testing.expect_value(t, r.ed.undo_len, 2)
	testing.expect_value(t, r.ed.redo_len, 0)
}

@(test)
shared_branching_discards_redo_only_on_success :: proc(t: ^testing.T) {
	r: Sh_Rig
	if !sh_rig(t, &r, context.allocator) {return}
	defer sh_rig_destroy(&r)

	testing.expect_value(t, sh_event(&r, sh_down(50, 50)), inp.Status.Ok)
	testing.expect_value(t, sh_event(&r, sh_move(70, 60)), inp.Status.Ok)
	testing.expect_value(t, sh_event(&r, sh_up(70, 60)), inp.Status.Ok)
	sh_ok(t, &r, SH_MOVE_5)
	sh_ok(t, &r, `{"cmd":"undo"}`) // x = 20, redo holds x = 25
	testing.expect_value(t, r.ed.redo_len, 1)

	// failures keep redo, the revision chain and the camera
	before := sh_snap_take(&r)
	defer sh_snap_free(&before)
	bad := `{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["element-one"],"dx":1,"dy":0},{"op":"move_elements","ids":["missing"],"dx":1,"dy":0}]}`
	st, _, code := sh_call(&r, bad)
	testing.expect_value(t, st, Status.Command_Error)
	testing.expect_value(t, code, Error_Code.Not_Found)
	sh_snap_same(t, &r, &before)
	st, _, code = sh_call(&r, `{"cmd":"apply_ops","ops":[`)
	testing.expect_value(t, code, Error_Code.Invalid_Json)
	sh_snap_same(t, &r, &before)
	// empty ops are a no-op that reports the real flags
	reply := sh_ok(t, &r, `{"cmd":"apply_ops","ops":[]}`)
	testing.expect_value(t, reply, `{"canRedo":true,"canUndo":true,"created":[],"touched":0}`)
	sh_snap_same(t, &r, &before)

	// a JSON branch discards redo exactly once
	sh_ok(t, &r, `{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["element-one"],"dx":1,"dy":0}]}`)
	testing.expect_value(t, r.ed.redo_len, 0)
	testing.expect_value(t, r.ed.generation, before.gen + 1)
	sh_expect_pos(t, &r, 21, 10)

	// a controller branch after a JSON undo discards redo as well
	sh_ok(t, &r, `{"cmd":"undo"}`)
	testing.expect_value(t, r.ed.redo_len, 1)
	testing.expect_value(t, sh_event(&r, sh_down(70, 60)), inp.Status.Ok)
	testing.expect_value(t, sh_event(&r, sh_move(80, 60)), inp.Status.Ok)
	testing.expect_value(t, sh_event(&r, sh_up(80, 60)), inp.Status.Ok)
	sh_expect_pos(t, &r, 30, 10)
	testing.expect_value(t, r.ed.redo_len, 0)
	reply = sh_ok(t, &r, `{"cmd":"redo"}`)
	testing.expect_value(t, reply, `{"canRedo":false,"canUndo":true,"changed":false}`)
}

@(test)
shared_reads_and_interrupted_gesture :: proc(t: ^testing.T) {
	r: Sh_Rig
	if !sh_rig(t, &r, context.allocator) {return}
	defer sh_rig_destroy(&r)

	testing.expect_value(t, sh_event(&r, sh_down(50, 50)), inp.Status.Ok)
	testing.expect_value(t, sh_event(&r, sh_move(70, 60)), inp.Status.Ok)
	before := sh_snap_take(&r)
	defer sh_snap_free(&before)
	detail := sh_ok(t, &r, `{"cmd":"get_element","id":"element-one"}`)
	testing.expect(t, strings.contains(detail, `"id":"element-one"`), "detail names the element")
	outline := sh_ok(t, &r, `{"cmd":"scene_outline"}`)
	testing.expect(t, strings.contains(outline, "@0,0"), "outline shows committed geometry only")
	jsonl := sh_ok(t, &r, `{"cmd":"export_jsonl"}`)
	testing.expect(t, strings.contains(jsonl, "element-one"), "jsonl names the element")
	sh_ok(t, &r, `{"cmd":"export_svg"}`)
	sh_snap_same(t, &r, &before)
	testing.expect_value(t, sh_event(&r, sh_up(70, 60)), inp.Status.Ok)
	sh_expect_pos(t, &r, 20, 10)

	outline = sh_ok(t, &r, `{"cmd":"scene_outline"}`)
	testing.expect(t, strings.contains(outline, "@20,10"), "outline follows the released gesture")

	// a JSON mutation in the middle of a drag invalidates the old release
	testing.expect_value(t, sh_event(&r, sh_down(70, 60)), inp.Status.Ok)
	testing.expect_value(t, sh_event(&r, sh_move(90, 60)), inp.Status.Ok)
	sh_ok(t, &r, SH_MOVE_5)
	g := r.ed.generation
	_ = sh_event(&r, sh_up(90, 60))
	testing.expect_value(t, r.ed.generation, g)
	sh_expect_pos(t, &r, 25, 10)
}

// ---------------------------------------------------------------------------------------
// Camera, scene freshness
// ---------------------------------------------------------------------------------------

@(test)
shared_camera_and_fresh_scene :: proc(t: ^testing.T) {
	r: Sh_Rig
	if !sh_rig(t, &r, context.allocator) {return}
	defer sh_rig_destroy(&r)

	// a drag released at transformed coordinates (zoom 2: screen = 2 * world)
	sh_ok(t, &r, `{"cmd":"set_camera","panX":0,"panY":0,"zoom":2}`)
	inp.controller_set_camera(&r.ctl, r.cam)
	testing.expect_value(t, sh_event(&r, sh_down(100, 100)), inp.Status.Ok)
	testing.expect_value(t, sh_event(&r, sh_move(140, 120)), inp.Status.Ok)
	testing.expect_value(t, sh_event(&r, sh_up(140, 120)), inp.Status.Ok)
	sh_expect_pos(t, &r, 20, 10)

	// zoom_at uses the latest camera; compare with the fixed-point helper
	want := dg.camera_zoom_at(r.cam, dg.Fp_Pt{dg.fp100(30), dg.fp100(40)}, 15000)
	sh_ok(t, &r, `{"cmd":"zoom_at","screenX":30,"screenY":40,"zoom":1.5}`)
	testing.expect(t, r.cam == want, "zoom_at result")

	// fit sees the controller's move (bounds 20,10 .. 120,110), undo and deletion
	fit := `{"cmd":"fit_to_content","viewportW":800,"viewportH":600}`
	rect := dg.Fp_Rect{dg.fp100(20), dg.fp100(10), dg.fp100(120), dg.fp100(110)}
	sh_ok(t, &r, fit)
	testing.expect(t, r.cam == dg.camera_fit_to_bounds(rect, dg.fp100(800), dg.fp100(600), dg.fp100(16)), "fit after controller move")
	g := r.ed.generation
	testing.expect_value(t, sh_event(&r, sh_key(.Undo)), inp.Status.Ok)
	sh_ok(t, &r, fit)
	rect = dg.Fp_Rect{dg.fp100(0), dg.fp100(0), dg.fp100(100), dg.fp100(100)}
	testing.expect(t, r.cam == dg.camera_fit_to_bounds(rect, dg.fp100(800), dg.fp100(600), dg.fp100(16)), "fit after undo")
	testing.expect_value(t, r.ed.generation, g + 1) // only the controller undo advanced g

	// camera calls keep a pending redo
	testing.expect_value(t, r.ed.redo_len, 1)
	sh_ok(t, &r, `{"cmd":"apply_ops","ops":[{"op":"delete_elements","ids":["element-one"]}]}`)
	testing.expect_value(t, r.ed.redo_len, 0)
	sh_ok(t, &r, fit)
	testing.expect(t, r.cam == dg.camera_default(), "empty fit resets the camera")
	sh_ok(t, &r, `{"cmd":"undo"}`)
	sh_ok(t, &r, fit)
	testing.expect(t, r.cam == dg.camera_fit_to_bounds(rect, dg.fp100(800), dg.fp100(600), dg.fp100(16)), "fit after restoring")
}

// ---------------------------------------------------------------------------------------
// Binding guards and lifetime
// ---------------------------------------------------------------------------------------

@(test)
shared_invalid_bindings_reject_before_work :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	plain := mem.tracking_allocator(&track)

	r: Sh_Rig
	if !sh_rig(t, &r, plain, false) {return}
	defer sh_rig_destroy(&r)
	other: cat.Load_Result
	testing.expect(t, cat.load_builtin(&other, context.allocator), "second catalog")
	defer cat.load_result_destroy(&other)
	empty_ed: edit.Session
	sn := sh_snap_take(&r)
	defer sh_snap_free(&sn)

	res := mem.tracking_allocator(&track)
	req := `{"cmd":"list_shapes"}`
	count0 := track.total_allocation_count
	bad_zoom_lo := dg.Diagram_Camera{0, 0, dg.MIN_ZOOM - 1}
	bad_zoom_hi := dg.Diagram_Camera{0, 0, dg.MAX_ZOOM + 1}
	zero_zoom := dg.Diagram_Camera{}
	nil_alloc := mem.Allocator{}
	Guard :: struct {
		ed:   ^edit.Session,
		cam:  ^dg.Diagram_Camera,
		ctl:  ^cat.Catalog,
		res:  mem.Allocator,
		scr:  mem.Allocator,
		name: string,
	}
	guards := [?]Guard {
		{nil, &r.cam, &r.lr.catalog, res, res, "nil session"},
		{&r.ed, nil, &r.lr.catalog, res, res, "nil camera"},
		{&r.ed, &r.cam, nil, res, res, "nil catalog"},
		{&empty_ed, &r.cam, &r.lr.catalog, res, res, "zero session"},
		{&r.ed, &r.cam, &other.catalog, res, res, "separate identical catalog"},
		{&r.ed, &bad_zoom_lo, &r.lr.catalog, res, res, "zoom below range"},
		{&r.ed, &bad_zoom_hi, &r.lr.catalog, res, res, "zoom above range"},
		{&r.ed, &zero_zoom, &r.lr.catalog, res, res, "zero zoom"},
		{&r.ed, &r.cam, &r.lr.catalog, nil_alloc, res, "nil result allocator"},
		{&r.ed, &r.cam, &r.lr.catalog, res, nil_alloc, "nil scratch allocator"},
	}
	for g in guards {
		jr: Json_Result
		jr.status = .Ok // stale content must be zeroed
		jr.bytes = []byte{1}
		execute_json_borrowed(g.ed, g.cam, g.ctl, req, &jr, g.res, g.scr)
		testing.expect_value(t, jr.status, Status.Invalid_Input)
		testing.expect(t, len(jr.bytes) == 0, g.name)
		json_result_destroy(&jr)
		json_result_destroy(&jr)
	}
	testing.expect_value(t, track.total_allocation_count, count0)
	sh_snap_same(t, &r, &sn)

	// a nil output is ignored; a zero generation is rejected
	execute_json_borrowed(&r.ed, &r.cam, &r.lr.catalog, req, nil, res, res)
	r.ed.generation = 0
	jr: Json_Result
	execute_json_borrowed(&r.ed, &r.cam, &r.lr.catalog, req, &jr, res, res)
	testing.expect_value(t, jr.status, Status.Invalid_Input)
	json_result_destroy(&jr)
	r.ed.generation = 1

	// the extreme valid zooms and a matching empty-looking pan are accepted
	for z in ([2]u32{dg.MIN_ZOOM, dg.MAX_ZOOM}) {
		r.cam = dg.Diagram_Camera{min(i64), max(i64), z}
		testing.expect_value(t, sh_call_status(&r, req), Status.Ok)
	}
	r.cam = dg.camera_default()

	// a destroyed external session is rejected like a zero one
	edit.session_destroy(&r.ed)
	jr2: Json_Result
	execute_json_borrowed(&r.ed, &r.cam, &r.lr.catalog, req, &jr2, res, res)
	testing.expect_value(t, jr2.status, Status.Invalid_Input)
	json_result_destroy(&jr2)
}

sh_call_status :: proc(r: ^Sh_Rig, req: string) -> Status {
	st, _, _ := sh_call(r, req)
	return st
}

@(test)
shared_results_outlive_inputs_session_and_catalog :: proc(t: ^testing.T) {
	r: Sh_Rig
	if !sh_rig(t, &r, context.allocator, false) {return}
	destroyed := false
	defer if !destroyed {sh_rig_destroy(&r)}

	req := strings.clone(`{"cmd":"export_jsonl"}`, context.allocator)
	defer delete(req)
	ok_res: Json_Result
	execute_json_borrowed(&r.ed, &r.cam, &r.lr.catalog, req, &ok_res, context.allocator)
	testing.expect_value(t, ok_res.status, Status.Ok)
	err_req := strings.clone(`{"cmd":"get_element","id":"zzz"}`, context.allocator)
	defer delete(err_req)
	err_res: Json_Result
	execute_json_borrowed(&r.ed, &r.cam, &r.lr.catalog, err_req, &err_res, context.allocator)
	testing.expect_value(t, err_res.status, Status.Command_Error)
	testing.expect_value(t, err_res.error.code, Error_Code.Not_Found)

	// poison the request, tear down the session and release the catalog
	for i in 0 ..< len(req) {
		(transmute([]byte)req)[i] = 'X'
	}
	for i in 0 ..< len(err_req) {
		(transmute([]byte)err_req)[i] = 'X'
	}
	sh_rig_destroy(&r)
	destroyed = true
	testing.expect(t, strings.contains(string(ok_res.bytes), "element-one"), "bytes survive teardown")
	testing.expect(t, strings.contains(err_res.error.message, "zzz"), "error text survives teardown")
	json_result_destroy(&ok_res)
	json_result_destroy(&ok_res)
	json_result_destroy(&err_res)
	json_result_destroy(&err_res)
}

@(test)
shared_exhausted_generation_changes_nothing :: proc(t: ^testing.T) {
	r: Sh_Rig
	if !sh_rig(t, &r, context.allocator, false) {return}
	defer sh_rig_destroy(&r)
	sh_ok(t, &r, SH_MOVE_5)
	sh_ok(t, &r, `{"cmd":"undo"}`)
	r.ed.generation = max(u64)
	sn := sh_snap_take(&r)
	defer sh_snap_free(&sn)
	for req in ([]string{SH_MOVE_5, `{"cmd":"redo"}`}) {
		st, _, _ := sh_call(&r, req)
		testing.expect(t, st != .Ok, "exhausted counter is refused")
		sh_snap_same(t, &r, &sn)
	}
	// reads, camera and unavailable history need no successor
	testing.expect_value(t, sh_call_status(&r, `{"cmd":"scene_outline"}`), Status.Ok)
	testing.expect_value(t, sh_call_status(&r, `{"cmd":"set_camera","panX":1,"panY":2,"zoom":1}`), Status.Ok)
	testing.expect_value(t, r.ed.generation, max(u64))
}

// ---------------------------------------------------------------------------------------
// Allocation faults
// ---------------------------------------------------------------------------------------

SH_APPLY :: `{"cmd":"apply_ops","ops":[{"op":"add_element","id":"element-three","shape":"flowchart/rect","x":5,"y":5,"labels":{"a":"b"}},{"op":"move_elements","ids":["element-one"],"dx":1,"dy":1}]}`
SH_REDUCER_ERROR :: `{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["element-one"],"dx":10,"dy":20},{"op":"move_elements","ids":["missing"],"dx":1,"dy":1}]}`

// undo 1, redo 1 on top of the seed: add element-two, move element-one, undo.
sh_seed_history :: proc(t: ^testing.T, r: ^Sh_Rig) -> bool {
	st, _, _ := sh_call(r, `{"cmd":"apply_ops","ops":[{"op":"add_element","id":"element-two","shape":"flowchart/rect","x":200,"y":0}]}`)
	if !testing.expect_value(t, st, Status.Ok) {return false}
	st, _, _ = sh_call(r, `{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["element-one"],"dx":3,"dy":4}]}`)
	if !testing.expect_value(t, st, Status.Ok) {return false}
	st, _, _ = sh_call(r, `{"cmd":"undo"}`)
	return testing.expect_value(t, st, Status.Ok) && r.ed.undo_len == 1 && r.ed.redo_len == 1
}

sh_sweep :: proc(t: ^testing.T, mode: Sweep_Mode, req: string, want: Status, decoded := false, loc := #caller_location) {
	failures := 0
	for n in 1 ..< 4000 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fault := Fault {
			backing = mem.tracking_allocator(&track),
		}
		fa := fault_allocator(&fault)
		plain := mem.tracking_allocator(&track)
		session_a := fa if mode == .Session else plain
		result_a := fa if mode == .Call || mode == .Result else plain
		scratch_a := fa if mode == .Call || mode == .Scratch else plain

		r: Sh_Rig
		if !sh_rig(t, &r, session_a, false) || !sh_seed_history(t, &r) {
			testing.expect(t, false, "seed state", loc = loc)
			mem.tracking_allocator_destroy(&track)
			return
		}
		before := sh_snap_take(&r)
		// The decoded entry takes a command decoded before the fault is armed.
		command: Decoded_Command
		if decoded {
			decode_command(req, &command, plain)
		}
		fault.count = 0
		fault.hit = false
		fault.fail_at = n
		jr: Json_Result
		if decoded {
			execute_decoded_borrowed(&r.ed, &r.cam, &r.lr.catalog, &command, &jr, result_a, scratch_a)
		} else {
			execute_json_borrowed(&r.ed, &r.cam, &r.lr.catalog, req, &jr, result_a, scratch_a)
		}
		status := jr.status
		testing.expect(t, status == .Ok || len(jr.bytes) == 0, "no partial bytes", loc = loc)
		json_result_destroy(&jr)
		decoded_destroy(&command)
		fault.fail_at = 0
		natural := !fault.hit
		if natural {
			testing.expect_value(t, status, want, loc)
		} else {
			failures += 1
			testing.expect_value(t, status, Status.Out_Of_Memory, loc)
			sh_snap_same(t, &r, &before, loc)
			testing.expect(t, r.ed.undo_len == 1 && r.ed.redo_len == 1, "both stacks survive a failed call", loc = loc)
			retry, _, _ := sh_call_with(&r, req, plain, plain)
			testing.expect_value(t, retry, want, loc)
		}
		sh_rig_destroy(&r)
		sh_snap_free(&before)
		testing.expect_value(t, len(track.allocation_map), 0, loc)
		testing.expect_value(t, len(track.bad_free_array), 0, loc)
		mem.tracking_allocator_destroy(&track)
		if natural {break}
	}
	testing.expect(t, failures > 0, "at least one allocation was failed", loc = loc)
}

@(test)
shared_fault_sweep_mutations :: proc(t: ^testing.T) {
	for mode in Sweep_Mode {
		sh_sweep(t, mode, SH_APPLY, .Ok)
		sh_sweep(t, mode, SH_REDUCER_ERROR, .Command_Error)
		sh_sweep(t, mode, `{"cmd":"undo"}`, .Ok)
		sh_sweep(t, mode, `{"cmd":"redo"}`, .Ok)
		sh_sweep(t, mode, `{"cmd":"set_camera","panX":1,"panY":2,"zoom":3}`, .Ok)
		sh_sweep(t, mode, `{"cmd":"zoom_at","screenX":1,"screenY":2,"zoom":3}`, .Ok)
		sh_sweep(t, mode, `{"cmd":"fit_to_content","viewportW":800,"viewportH":600}`, .Ok)
	}
}

@(test)
shared_fault_sweep_queries :: proc(t: ^testing.T) {
	for mode in Sweep_Mode {
		sh_sweep(t, mode, `{"cmd":"list_shapes"}`, .Ok)
		sh_sweep(t, mode, `{"cmd":"scene_outline"}`, .Ok)
		sh_sweep(t, mode, `{"cmd":"get_element","id":"element-one"}`, .Ok)
		sh_sweep(t, mode, `{"cmd":"get_element","id":"nope"}`, .Command_Error)
		sh_sweep(t, mode, `{"cmd":"export_svg"}`, .Ok)
		sh_sweep(t, mode, `{"cmd":"export_jsonl"}`, .Ok)
		sh_sweep(t, mode, `{"cmd":"bogus"}`, .Command_Error)
	}
}

// ---------------------------------------------------------------------------------------
// Owned regression: the owned path is unchanged
// ---------------------------------------------------------------------------------------

@(test)
shared_owned_path_keeps_its_cached_scene :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	s: Session
	testing.expect(t, make_session(&s, &lr, mem.tracking_allocator(&track)), "session")
	defer session_destroy(&s)
	run_ok(t, &s, SEED_OPS)

	cached := raw_data(s.scene.elements)
	index_ptr := session_spatial(&s)
	count := track.total_allocation_count
	live := len(track.allocation_map)
	for req in ([]string{`{"cmd":"list_shapes"}`, `{"cmd":"scene_outline"}`, `{"cmd":"set_camera","panX":3,"panY":4,"zoom":2}`, `{"cmd":"fit_to_content","viewportW":800,"viewportH":600}`, `{"cmd":"export_jsonl"}`}) {
		run_ok(t, &s, req)
	}
	testing.expect_value(t, track.total_allocation_count, count) // no scene build, no document copy
	testing.expect_value(t, len(track.allocation_map), live)
	testing.expect(t, raw_data(s.scene.elements) == cached && session_spatial(&s) == index_ptr, "cached scene identity")
	index_matches(t, &s)
}

// The decoded entry publishes and replies exactly as the text entry, refuses anything that
// was not decoded and survives every allocation failure, including while it renders.
@(test)
shared_decoded_entry_matches_text_entry :: proc(t: ^testing.T) {
	text_rig, decoded_rig: Sh_Rig
	if !sh_rig(t, &text_rig, context.allocator, false) {return}
	defer sh_rig_destroy(&text_rig)
	if !sh_rig(t, &decoded_rig, context.allocator, false) {return}
	defer sh_rig_destroy(&decoded_rig)

	for req in ([]string{SH_APPLY, SH_REDUCER_ERROR, `{"cmd":"undo"}`, `{"cmd":"redo"}`, `{"cmd":"export_jsonl"}`, `{"cmd":"set_camera","panX":1,"panY":2,"zoom":3}`}) {
		a, b: Json_Result
		command: Decoded_Command
		defer json_result_destroy(&a)
		defer json_result_destroy(&b)
		defer decoded_destroy(&command)
		execute_json_borrowed(&text_rig.ed, &text_rig.cam, &text_rig.lr.catalog, req, &a, context.allocator)
		decode_command(req, &command, context.allocator)
		execute_decoded_borrowed(&decoded_rig.ed, &decoded_rig.cam, &decoded_rig.lr.catalog, &command, &b, context.allocator)
		testing.expect_value(t, b.status, a.status)
		testing.expect_value(t, string(b.bytes), string(a.bytes))
		if a.status == .Command_Error {
			testing.expect_value(t, b.error.code, a.error.code)
			testing.expect_value(t, b.error.message, a.error.message)
		}
		testing.expect(t, decoded_rig.cam == text_rig.cam)
		testing.expect_value(t, decoded_rig.ed.generation, text_rig.ed.generation)
	}

	empty: Decoded_Command
	for command in ([]^Decoded_Command{nil, &empty}) {
		jr: Json_Result
		execute_decoded_borrowed(&decoded_rig.ed, &decoded_rig.cam, &decoded_rig.lr.catalog, command, &jr, context.allocator)
		testing.expect_value(t, jr.status, Status.Invalid_Input)
		json_result_destroy(&jr)
	}
}

@(test)
shared_fault_sweep_decoded_entry :: proc(t: ^testing.T) {
	for mode in Sweep_Mode {
		sh_sweep(t, mode, SH_APPLY, .Ok, true)
		sh_sweep(t, mode, SH_REDUCER_ERROR, .Command_Error, true)
		sh_sweep(t, mode, `{"cmd":"undo"}`, .Ok, true)
		sh_sweep(t, mode, `{"cmd":"set_camera","panX":1,"panY":2,"zoom":3}`, .Ok, true)
	}
}
