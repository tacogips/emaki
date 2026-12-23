#+test
// command_test.odin: native tests of the headless command layer. The first five tests port
// tests/command_api.rs; the rest cover the wire codec, error precedence, camera arithmetic,
// transaction contracts, query fidelity, result lifetimes and allocator faults.
package emaki_diagram_command

import dg "../diagram"
import cat "../diagram_catalog"
import edit "../diagram_edit"
import io "../diagram_io"
import "core:mem"
import "core:math"
import "core:strings"
import "core:testing"

// ---------------------------------------------------------------------------------------
// Fixtures and helpers
// ---------------------------------------------------------------------------------------

CATALOG_WITH_PORT :: `{"k":"shape","v":1,"id":"rect","name":"Rectangle","category":"basic","defaultSize":[100,100],"textRect":{"l":0,"t":0,"r":"r","b":"b"},"ports":[{"id":"p","x":1000,"y":2000}],"pathLst":[{"w":100,"h":100,"cmds":[{"op":"moveTo","x":0,"y":0},{"op":"close"}]}]}`
CATALOG_NO_PORT :: `{"k":"shape","v":1,"id":"rect","name":"Box","category":"reloaded","styleDefaults":{"fill":"#00ff00"},"defaultSize":[100,100],"ports":[],"pathLst":[{"w":100,"h":100,"cmds":[{"op":"moveTo","x":0,"y":0},{"op":"close"}]}]}`

load_catalog :: proc(lr: ^cat.Load_Result, with_port: bool, a: mem.Allocator) -> bool {
	text := CATALOG_WITH_PORT if with_port else CATALOG_NO_PORT
	return cat.load_jsonl(nil, text, lr, a)
}

make_session :: proc(s: ^Session, lr: ^cat.Load_Result, a: mem.Allocator) -> bool {
	o: edit.Owned_Doc
	if !edit.doc_new(&o, "doc", "Example", context.allocator) {return false}
	defer edit.doc_destroy(&o)
	return session_init(s, &o.doc, &lr.catalog, a) == .Ok
}

// Copy of an error with every string in the temp allocator (op_index -1 when absent).
Err_Copy :: struct {
	status:     Status,
	code:       Error_Code,
	op_index:   int,
	has_field:  bool,
	field:      string,
	message:    string,
	candidates: []string,
}

// Runs a request expecting success; returns the reply text (temp allocator).
run_ok :: proc(t: ^testing.T, s: ^Session, req: string, loc := #caller_location) -> string {
	jr: Json_Result
	execute_json(s, req, &jr, context.allocator)
	defer json_result_destroy(&jr)
	testing.expect_value(t, jr.status, Status.Ok, loc)
	if jr.status != .Ok {return ""}
	return strings.clone(string(jr.bytes), context.temp_allocator)
}

run_err :: proc(t: ^testing.T, s: ^Session, req: string, loc := #caller_location) -> Err_Copy {
	jr: Json_Result
	execute_json(s, req, &jr, context.allocator)
	defer json_result_destroy(&jr)
	out := Err_Copy {
		status   = jr.status,
		op_index = -1,
	}
	testing.expect_value(t, jr.status, Status.Command_Error, loc)
	if jr.status != .Command_Error {return out}
	out.code = jr.error.code
	if i, has := jr.error.op_index.?; has {out.op_index = i}
	if f, has := jr.error.field.?; has {
		out.has_field = true
		out.field = strings.clone(f, context.temp_allocator)
	}
	out.message = strings.clone(jr.error.message, context.temp_allocator)
	if n := len(jr.error.candidates); n > 0 {
		out.candidates = make([]string, n, context.temp_allocator)
		for i in 0 ..< n {
			out.candidates[i] = strings.clone(jr.error.candidates[i], context.temp_allocator)
		}
	}
	return out
}

parse_json :: proc(text: string) -> (io.Value, bool) {
	p := io.parser_make(text, context.temp_allocator)
	return io.parse_document(&p)
}

member :: proc(v: io.Value, key: string) -> (io.Value, bool) {
	i := io.find_member(v.members, key)
	if i < 0 {return io.Value{}, false}
	return v.members[i].val, true
}

// One element a, one element b and a connector between their ports.
SEED_OPS :: `{"cmd":"apply_ops","ops":[
	{"op":"add_element","id":"abcdef-one","ref":"a","shape":"rect","x":0,"y":0},
	{"op":"add_element","id":"abcdef-two","ref":"b","shape":"rect","x":300,"y":0},
	{"op":"add_connector","id":"connector-1","from":{"el":"a","port":"p"},"to":{"el":"b","port":"p"}}
]}`

// The scene index must always describe (document, catalog): compare with a fresh build.
index_matches :: proc(t: ^testing.T, s: ^Session, loc := #caller_location) {
	fresh: dg.Prepared_Scene
	st := build_scene(&fresh, s.ed.current, cat.view(s.catalog), context.allocator)
	testing.expect_value(t, st, Status.Ok, loc)
	if st != .Ok {return}
	defer dg.scene_destroy(&fresh)
	a, ha := dg.index_content_bounds(&fresh.index)
	b, hb := dg.index_content_bounds(&s.scene.index)
	testing.expect_value(t, ha, hb, loc)
	testing.expect(t, a == b, "index bounds match a fresh build", loc = loc)
	testing.expect_value(t, dg.index_len(&fresh.index), dg.index_len(&s.scene.index), loc)
	testing.expect_value(t, dg.index_len(&s.scene.index), len(s.ed.current.doc.elements) + len(s.ed.current.doc.connectors), loc)
}

State_Snap :: struct {
	doc:         edit.Owned_Doc,
	gen:         u64,
	undo_len:    int,
	redo_len:    int,
	cam:         dg.Diagram_Camera,
	idx_len:     int,
	bounds:      dg.World_Rect,
	has_bounds:  bool,
	current:     ^edit.Revision,
	undo_top:    ^edit.Revision,
	redo_top:    ^edit.Revision,
	doc_ptr:     ^edit.Doc,
	spatial_ptr: ^dg.Spatial_Index,
	catalog:     ^cat.Catalog,
}

snap_take :: proc(s: ^Session) -> State_Snap {
	sn: State_Snap
	ok := edit.doc_clone(&sn.doc, session_doc(s), context.allocator)
	assert(ok)
	sn.gen = s.ed.generation
	sn.undo_len = s.ed.undo_len
	sn.redo_len = s.ed.redo_len
	sn.cam = s.camera
	sn.idx_len = dg.index_len(&s.scene.index)
	sn.bounds, sn.has_bounds = dg.index_content_bounds(&s.scene.index)
	sn.current = s.ed.current
	sn.undo_top = s.ed.undo_top
	sn.redo_top = s.ed.redo_top
	sn.doc_ptr = session_doc(s)
	sn.spatial_ptr = session_spatial(s)
	sn.catalog = s.catalog
	return sn
}

snap_free :: proc(sn: ^State_Snap) {
	edit.doc_destroy(&sn.doc)
}

snap_same :: proc(t: ^testing.T, s: ^Session, sn: ^State_Snap, loc := #caller_location) {
	testing.expect(t, edit.doc_equal(session_doc(s), &sn.doc.doc), "document unchanged", loc = loc)
	testing.expect_value(t, s.ed.generation, sn.gen, loc)
	testing.expect_value(t, s.ed.undo_len, sn.undo_len, loc)
	testing.expect_value(t, s.ed.redo_len, sn.redo_len, loc)
	testing.expect(t, s.camera == sn.cam, "camera unchanged", loc = loc)
	testing.expect_value(t, dg.index_len(&s.scene.index), sn.idx_len, loc)
	b, has := dg.index_content_bounds(&s.scene.index)
	testing.expect(t, has == sn.has_bounds && b == sn.bounds, "index bounds unchanged", loc = loc)
	testing.expect(t, s.ed.current == sn.current, "same current revision", loc = loc)
	testing.expect(t, s.ed.undo_top == sn.undo_top, "same undo chain", loc = loc)
	testing.expect(t, s.ed.redo_top == sn.redo_top, "same redo chain", loc = loc)
	testing.expect(t, session_doc(s) == sn.doc_ptr && session_spatial(s) == sn.spatial_ptr, "borrows keep their addresses", loc = loc)
	testing.expect(t, s.catalog == sn.catalog, "catalog unchanged", loc = loc)
}

// ---------------------------------------------------------------------------------------
// Ports of tests/command_api.rs
// ---------------------------------------------------------------------------------------

ELEVEN_OPS :: `[
	{"op":"add_element","id":"element-one","ref":"a","shape":"rect","x":1,"y":2,"flipX":true,"flipY":false},
	{"op":"add_element","id":"element-two","ref":"b","shape":"rect","x":30,"y":40},
	{"op":"update_element","id":"a","flipY":true},
	{"op":"move_elements","ids":["a"],"dx":1,"dy":2},
	{"op":"add_connector","id":"connector-one","ref":"c","from":{"el":"a","port":"p"},"to":{"el":"b","port":"p"},"labelPos":0.5,"labelOffset":[1,2]},
	{"op":"update_connector","id":"c","to":{"pt":[5,6]},"labelPos":0.25,"labelOffset":[3,4]},
	{"op":"delete_connectors","ids":["c"]},
	{"op":"upsert_style","id":"style","style":{"fill":"red"}},
	{"op":"delete_style","id":"style"},
	{"op":"set_scene_meta","scene":"main","name":"Changed"},
	{"op":"delete_elements","ids":["b"],"mode":"detach"}
]`

@(test)
wire_ops_round_trip_and_execute :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)

	request := strings.concatenate([]string{`{"cmd":"apply_ops","ops":`, ELEVEN_OPS, `}`}, context.temp_allocator)
	dc: Decoded_Command
	decode_command(request, &dc, context.allocator)
	defer decoded_destroy(&dc)
	testing.expect_value(t, dc.status, Status.Ok)
	apply, is_apply := dc.command.(Cmd_Apply_Ops)
	testing.expect(t, is_apply && len(apply.ops) == 11, "eleven ops decoded")

	// typed decode -> encode -> decode -> encode is stable
	w1: Wire
	encode_command(dc.command, &w1, context.allocator)
	defer wire_destroy(&w1)
	testing.expect_value(t, w1.status, Status.Ok)
	dc2: Decoded_Command
	decode_command(string(w1.bytes), &dc2, context.allocator)
	defer decoded_destroy(&dc2)
	testing.expect_value(t, dc2.status, Status.Ok)
	w2: Wire
	encode_command(dc2.command, &w2, context.allocator)
	defer wire_destroy(&w2)
	testing.expect_value(t, string(w2.bytes), string(w1.bytes))
	// every absent option (update_element has no x here) is explicit null in the encoding
	testing.expect(t, strings.contains(string(w1.bytes), `"x":null`), "absent options are null")

	s: Session
	testing.expect(t, make_session(&s, &lr, context.allocator), "session")
	defer session_destroy(&s)
	res: Result
	execute(&s, dc2.command, &res, context.allocator)
	defer result_destroy(&res)
	testing.expect_value(t, res.status, Status.Ok)
	applied, is_applied := res.response.(Applied)
	testing.expect(t, is_applied, "applied response")
	testing.expect_value(t, len(applied.created), 3)
	testing.expect_value(t, applied.touched, 11)
	testing.expect(t, applied.can_undo && !applied.can_redo, "post-apply flags")
	if len(applied.created) == 3 {
		ref0, has0 := applied.created[0].ref_name.?
		testing.expect(t, has0 && ref0 == "a" && applied.created[0].id == "element-one", "first creation")
		ref2, has2 := applied.created[2].ref_name.?
		testing.expect(t, has2 && ref2 == "c" && applied.created[2].id == "connector-one", "third creation")
	}
	testing.expect_value(t, len(session_doc(&s).elements), 1)
	testing.expect_value(t, session_doc(&s).scenes[0].name, "Changed")
	index_matches(t, &s)

	run_ok(t, &s, `{"cmd":"undo"}`)
	testing.expect_value(t, len(session_doc(&s).elements), 0)
	testing.expect_value(t, session_doc(&s).scenes[0].name, "Main")
	testing.expect(t, !can_undo(&s) && can_redo(&s), "after undo")
}

@(test)
batch_ref_history_and_atomic_error :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	s: Session
	testing.expect(t, make_session(&s, &lr, context.allocator), "session")
	defer session_destroy(&s)

	run_ok(t, &s, SEED_OPS)
	testing.expect_value(t, len(session_doc(&s).elements), 2)
	testing.expect_value(t, len(session_doc(&s).connectors), 1)
	run_ok(t, &s, `{"cmd":"undo"}`)
	testing.expect_value(t, len(session_doc(&s).elements), 0)
	testing.expect_value(t, len(session_doc(&s).connectors), 0)
	run_ok(t, &s, `{"cmd":"redo"}`)

	bad := `{"cmd":"apply_ops","ops":[
		{"op":"move_elements","ids":["abcdef-one"],"dx":10,"dy":20},
		{"op":"add_connector","from":{"pt":[0,0]},"to":{"el":"abcdef-one","port":"missing"}}
	]}`
	for round in 0 ..< 2 {
		if round == 1 {
			// repeat with a redo chain pending: a second revision exists, undo only that one
			// so abcdef-one is still present while a redo step is waiting
			run_ok(t, &s, `{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["abcdef-one"],"dx":1,"dy":1}]}`)
			run_ok(t, &s, `{"cmd":"undo"}`)
			testing.expect(t, can_redo(&s), "redo pending")
			testing.expect_value(t, len(session_doc(&s).elements), 2)
		}
		before := snap_take(&s)
		defer snap_free(&before)
		e := run_err(t, &s, bad)
		testing.expect_value(t, e.code, Error_Code.Invalid_Port)
		testing.expect_value(t, e.op_index, 1)
		testing.expect(t, e.has_field && e.field == "to.port", "field to.port")
		snap_same(t, &s, &before)
		index_matches(t, &s)
	}
	// the redo chain survived the rejected batch and the next undo step is intact
	testing.expect(t, can_redo(&s), "redo survived")
	run_ok(t, &s, `{"cmd":"redo"}`)
	run_ok(t, &s, `{"cmd":"undo"}`)
	run_ok(t, &s, `{"cmd":"undo"}`)
	testing.expect_value(t, len(session_doc(&s).elements), 0)
}

@(test)
structured_errors_prefixes_and_queries :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	s: Session
	testing.expect(t, make_session(&s, &lr, context.allocator), "session")
	defer session_destroy(&s)
	run_ok(
		t,
		&s,
		`{"cmd":"apply_ops","ops":[
		{"op":"add_element","id":"abcdef-one","shape":"rect","x":0,"y":0},
		{"op":"add_element","id":"abcdef-two","shape":"rect","x":100,"y":0}
	]}`,
	)

	e := run_err(t, &s, `{"cmd":"undo","bad":1}`)
	testing.expect_value(t, e.code, Error_Code.Unknown_Field)
	testing.expect(t, e.has_field && e.field == "bad", "bad field")
	e = run_err(t, &s, `{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":[],"dx":0,"dy":0,"bad":1}]}`)
	testing.expect_value(t, e.code, Error_Code.Unknown_Field)
	testing.expect_value(t, e.op_index, 0)
	testing.expect(t, e.has_field && e.field == "bad", "bad op field")
	e = run_err(t, &s, `{"cmd":"apply_ops","ops":[{"op":"nonsense"}]}`)
	testing.expect_value(t, e.code, Error_Code.Unknown_Op)
	testing.expect_value(t, e.op_index, 0)
	testing.expect_value(t, e.message, "unknown op nonsense")

	before := snap_take(&s)
	defer snap_free(&before)
	e = run_err(t, &s, `{"cmd":"apply_ops","ops":[{"op":"delete_connectors","ids":[]},{"op":"move_elements","ids":[],"dx":0}]}`)
	testing.expect_value(t, e.code, Error_Code.Missing_Field)
	testing.expect_value(t, e.op_index, 1)
	testing.expect(t, e.has_field && e.field == "dy", "missing dy")
	snap_same(t, &s, &before)

	e = run_err(t, &s, `{"cmd":"get_element","id":"abcdef"}`)
	testing.expect_value(t, e.code, Error_Code.Ambiguous_Id)
	testing.expect_value(t, len(e.candidates), 2)
	if len(e.candidates) == 2 {
		testing.expect_value(t, e.candidates[0], "abcdef-one")
		testing.expect_value(t, e.candidates[1], "abcdef-two")
	}
	testing.expect_value(t, e.message, "could not resolve ID: abcdef")
	testing.expect(t, e.has_field && e.field == "id" && e.op_index == -1, "field id, no index")

	detail := run_ok(t, &s, `{"cmd":"get_element","id":"abcdef-o"}`)
	testing.expect(t, strings.contains(detail, "abcdef-one"), "detail names the element")
	run_ok(t, &s, `{"cmd":"apply_ops","ops":[{"op":"update_element","id":"abcdef-o","x":12}]}`)
	testing.expect_value(t, session_doc(&s).elements[0].x, 12.0)
	testing.expect(t, strings.contains(run_ok(t, &s, `{"cmd":"list_shapes"}`), "rect"), "list_shapes")
	testing.expect(t, strings.contains(run_ok(t, &s, `{"cmd":"scene_outline"}`), "abcdef"), "outline")
	testing.expect(t, strings.contains(run_ok(t, &s, `{"cmd":"export_svg"}`), "<svg"), "svg")
	testing.expect(t, strings.contains(run_ok(t, &s, `{"cmd":"export_jsonl"}`), "abcdef-one"), "jsonl")
	run_ok(t, &s, `{"cmd":"apply_ops","ops":[{"op":"delete_elements","ids":["abcdef-o"]}]}`)
	testing.expect_value(t, len(session_doc(&s).elements), 1)
	index_matches(t, &s)
}

@(test)
catalog_reload_keeps_history_and_reports_stale_port :: proc(t: ^testing.T) {
	lr1, lr2: cat.Load_Result
	testing.expect(t, load_catalog(&lr1, true, context.allocator), "catalog 1")
	defer cat.load_result_destroy(&lr1)
	testing.expect(t, load_catalog(&lr2, false, context.allocator), "catalog 2")
	defer cat.load_result_destroy(&lr2)
	s: Session
	testing.expect(t, make_session(&s, &lr1, context.allocator), "session")
	defer session_destroy(&s)
	run_ok(
		t,
		&s,
		`{"cmd":"apply_ops","ops":[
		{"op":"add_element","id":"element","shape":"rect","x":0,"y":0},
		{"op":"add_connector","id":"connector","from":{"el":"element","port":"p"},"to":{"pt":[1,2]}}
	]}`,
	)
	before := snap_take(&s)
	defer snap_free(&before)
	gen := session_generation(&s)
	// resolved endpoint and metadata before the reload
	pre_conn, pre_ok := parse_json(run_ok(t, &s, `{"cmd":"get_element","id":"connector"}`))
	testing.expect(t, pre_ok, "pre-reload detail parses")
	pre_from, _ := member(pre_conn, "resolvedFrom")
	testing.expect_value(t, len(pre_from.items), 2)
	if len(pre_from.items) == 2 {
		fx, _ := io.as_f64(pre_from.items[0])
		fy, _ := io.as_f64(pre_from.items[1])
		testing.expect(t, fx == 10 && fy == 20, "port p resolves at (10, 20) before the reload")
	}
	testing.expect(t, strings.contains(run_ok(t, &s, `{"cmd":"list_shapes"}`), `"name":"Rectangle"`), "old shape name")
	testing.expect(t, !strings.contains(run_ok(t, &s, `{"cmd":"export_svg"}`), "#00ff00"), "old catalog has no green fill")

	rr: Reload_Result
	replace_catalog(&s, &lr2.catalog, &rr, context.allocator)
	defer reload_result_destroy(&rr)
	testing.expect_value(t, rr.status, Status.Ok)
	testing.expect_value(t, len(rr.warnings), 1)
	if len(rr.warnings) == 1 {
		testing.expect_value(t, rr.warnings[0].el, "element")
		testing.expect_value(t, rr.warnings[0].port, "p")
		testing.expect(t, len(rr.warnings[0].message) > 0, "warning text")
	}
	testing.expect_value(t, session_generation(&s), gen + 1)
	testing.expect(t, edit.doc_equal(session_doc(&s), &before.doc.doc), "document kept")
	testing.expect(t, s.catalog == &lr2.catalog, "catalog replaced")
	testing.expect_value(t, s.ed.undo_len, before.undo_len)
	index_matches(t, &s)
	// the stale endpoint falls back to the element centre (50, 50): the resolved end is observable
	post_conn, post_ok := parse_json(run_ok(t, &s, `{"cmd":"get_element","id":"connector"}`))
	testing.expect(t, post_ok, "post-reload detail parses")
	post_from, _ := member(post_conn, "resolvedFrom")
	testing.expect_value(t, len(post_from.items), 2)
	if len(post_from.items) == 2 {
		fx, _ := io.as_f64(post_from.items[0])
		fy, _ := io.as_f64(post_from.items[1])
		testing.expect(t, fx == 50 && fy == 50, "stale port falls back to the centre")
	}
	// metadata of the new catalog shows in summaries, detail and SVG
	shapes_text := run_ok(t, &s, `{"cmd":"list_shapes"}`)
	testing.expect(t, strings.contains(shapes_text, `"name":"Box"`) && strings.contains(shapes_text, `"category":"reloaded"`), "new shape metadata")
	el_detail, el_ok := parse_json(run_ok(t, &s, `{"cmd":"get_element","id":"element"}`))
	testing.expect(t, el_ok, "element detail parses")
	eff, _ := member(el_detail, "effectiveStyle")
	fill, _ := member(eff, "fill")
	testing.expect_value(t, fill.s, "#00ff00")
	testing.expect(t, strings.contains(run_ok(t, &s, `{"cmd":"export_svg"}`), "#00ff00"), "svg uses the new default fill")

	run_ok(t, &s, `{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["element"],"dx":5,"dy":0}]}`)
	run_ok(t, &s, `{"cmd":"undo"}`)
	testing.expect(t, edit.doc_equal(session_doc(&s), &before.doc.doc), "undo restores the document")
	testing.expect(t, s.catalog == &lr2.catalog, "undo keeps the new catalog")
	run_ok(t, &s, `{"cmd":"redo"}`)
	testing.expect_value(t, session_doc(&s).elements[0].x, 5.0)
	index_matches(t, &s)

	// reload with redo pending keeps both stacks
	run_ok(t, &s, `{"cmd":"undo"}`)
	rr2: Reload_Result
	replace_catalog(&s, &lr1.catalog, &rr2, context.allocator)
	defer reload_result_destroy(&rr2)
	testing.expect_value(t, rr2.status, Status.Ok)
	testing.expect_value(t, len(rr2.warnings), 0)
	testing.expect(t, can_redo(&s) && can_undo(&s), "both stacks survive reload")
	index_matches(t, &s)
}

@(test)
empty_fit_resets_camera_without_history :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	s: Session
	testing.expect(t, make_session(&s, &lr, context.allocator), "session")
	defer session_destroy(&s)
	gen := session_generation(&s)
	testing.expect_value(t, run_ok(t, &s, `{"cmd":"set_camera","panX":20,"panY":30,"zoom":2}`), `{"panX":20.0,"panY":30.0,"zoom":2.0}`)
	testing.expect_value(t, run_ok(t, &s, `{"cmd":"fit_to_content","viewportW":800,"viewportH":600}`), `{"panX":0.0,"panY":0.0,"zoom":1.0}`)
	testing.expect(t, !can_undo(&s), "no history entry")
	testing.expect_value(t, session_generation(&s), gen)
	testing.expect(t, session_camera(&s) == dg.camera_default(), "camera reset")
}

// ---------------------------------------------------------------------------------------
// Camera arithmetic
// ---------------------------------------------------------------------------------------

@(test)
camera_rounding_clamping_and_validation :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	s: Session
	testing.expect(t, make_session(&s, &lr, context.allocator), "session")
	defer session_destroy(&s)

	// half-way values round away from zero
	testing.expect_value(t, run_ok(t, &s, `{"cmd":"set_camera","panX":0.125,"panY":-0.125,"zoom":1}`), `{"panX":0.13,"panY":-0.13,"zoom":1.0}`)
	// zoom clamps to [0.05, 16]
	testing.expect_value(t, run_ok(t, &s, `{"cmd":"set_camera","panX":0,"panY":0,"zoom":100000}`), `{"panX":0.0,"panY":0.0,"zoom":16.0}`)
	testing.expect_value(t, run_ok(t, &s, `{"cmd":"set_camera","panX":0,"panY":0,"zoom":0.00001}`), `{"panX":0.0,"panY":0.0,"zoom":0.05}`)
	// extreme values saturate and stay finite
	huge := run_ok(t, &s, `{"cmd":"set_camera","panX":1e300,"panY":-1e300,"zoom":1}`)
	testing.expect(t, !strings.contains(huge, "inf") && !strings.contains(huge, "NaN"), "finite reply")

	// zoom_at keeps the world point under the anchor
	run_ok(t, &s, `{"cmd":"set_camera","panX":10,"panY":-20,"zoom":1.5}`)
	anchor := dg.Fp_Pt{4000, 2500}
	before := dg.camera_screen_to_world(session_camera(&s), anchor)
	run_ok(t, &s, `{"cmd":"zoom_at","screenX":40,"screenY":25,"zoom":3}`)
	after := dg.camera_screen_to_world(session_camera(&s), anchor)
	testing.expect(t, abs(before.x - after.x) <= 1 && abs(before.y - after.y) <= 1, "anchor preserved")

	// invalid arguments
	e := run_err(t, &s, `{"cmd":"set_camera","panX":0,"panY":0,"zoom":0}`)
	testing.expect_value(t, e.code, Error_Code.Invalid_Value)
	testing.expect(t, e.has_field && e.field == "zoom", "zoom field")
	e = run_err(t, &s, `{"cmd":"zoom_at","screenX":0,"screenY":0,"zoom":-1}`)
	testing.expect(t, e.has_field && e.field == "zoom", "zoom field")
	e = run_err(t, &s, `{"cmd":"fit_to_content","viewportW":0,"viewportH":10}`)
	testing.expect_value(t, e.code, Error_Code.Invalid_Value)
	testing.expect(t, !e.has_field && e.message == "invalid viewport or margin", "viewport")
	e = run_err(t, &s, `{"cmd":"fit_to_content","viewportW":10,"viewportH":10,"margin":-1}`)
	testing.expect(t, !e.has_field, "margin has no field")

	// non-finite typed inputs never reach the camera
	nan := math.nan_f64()
	snap := snap_take(&s)
	defer snap_free(&snap)
	for cmd in ([]Command{Cmd_Set_Camera{pan_x = nan, zoom = 1}, Cmd_Zoom_At{zoom = 1, screen_x = math.inf_f64(1)}, Cmd_Fit_To_Content{viewport_w = 1, viewport_h = nan}}) {
		res: Result
		execute(&s, cmd, &res, context.allocator)
		testing.expect_value(t, res.status, Status.Command_Error)
		testing.expect_value(t, res.error.message, "values must be finite")
		result_destroy(&res)
	}
	snap_same(t, &s, &snap)
}

@(test)
fit_covers_hidden_items_scenes_and_connectors :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	s: Session
	testing.expect(t, make_session(&s, &lr, context.allocator), "session")
	defer session_destroy(&s)
	run_ok(
		t,
		&s,
		`{"cmd":"apply_ops","ops":[
		{"op":"add_element","id":"el-one","shape":"rect","x":0,"y":0,"w":100,"h":100},
		{"op":"add_element","id":"el-two","shape":"rect","x":1000,"y":500,"w":100,"h":100,"scene":"other"},
		{"op":"update_element","id":"el-two","hidden":true},
		{"op":"add_connector","id":"far-conn","from":{"pt":[0,0]},"to":{"pt":[5000,3000]}}
	]}`,
	)
	b, has := dg.index_content_bounds(&s.scene.index)
	testing.expect(t, has, "bounds exist")
	testing.expect(t, b.max_x >= 5000 && b.max_y >= 3000, "connector extent outside every element counted")
	run_ok(t, &s, `{"cmd":"fit_to_content","viewportW":800,"viewportH":600,"margin":0}`)
	cam := session_camera(&s)
	// the content centre maps to the viewport centre
	mid := dg.Fp_Pt{(dg.fp100(b.min_x) + dg.fp100(b.max_x)) / 2, (dg.fp100(b.min_y) + dg.fp100(b.max_y)) / 2}
	scr := dg.camera_world_to_screen(cam, mid)
	testing.expect(t, abs(scr.x - 40000) <= 2 && abs(scr.y - 30000) <= 2, "content centred")
	testing.expect_value(t, s.ed.undo_len, 1)
}

// ---------------------------------------------------------------------------------------
// Wire codec and error precedence
// ---------------------------------------------------------------------------------------

Wire_Case :: struct {
	input:     string,
	code:      Error_Code,
	op_index:  int,
	field:     string, // "" and has_field false when none
	has_field: bool,
}

@(test)
malformed_wire_table :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	s: Session
	testing.expect(t, make_session(&s, &lr, context.allocator), "session")
	defer session_destroy(&s)

	deep := strings.concatenate({strings.repeat("[", 130, context.temp_allocator), strings.repeat("]", 130, context.temp_allocator)}, context.temp_allocator)
	cases := []Wire_Case {
		{`{`, .Invalid_Json, -1, "", false},
		{``, .Invalid_Json, -1, "", false},
		{`[]`, .Invalid_Json, -1, "", false},
		{`"cmd"`, .Invalid_Json, -1, "", false},
		{`{"cmd":"undo"} x`, .Invalid_Json, -1, "", false},
		{`{"cmd":"undo"}{}`, .Invalid_Json, -1, "", false},
		{`{"cmd":"undo",}`, .Invalid_Json, -1, "", false},
		{`{"cmd":"undo","x":"\ud800"}`, .Invalid_Json, -1, "", false},
		{`{"cmd":"undo","x":"\q"}`, .Invalid_Json, -1, "", false},
		{deep, .Invalid_Json, -1, "", false},
		{`{}`, .Missing_Field, -1, "cmd", true},
		{`{"cmd":1}`, .Missing_Field, -1, "cmd", true},
		{`{"cmd":null}`, .Missing_Field, -1, "cmd", true},
		{`{"cmd":"nope"}`, .Unknown_Command, -1, "cmd", true},
		{`{"cmd":"nope","zzz":1}`, .Unknown_Command, -1, "cmd", true},
		{`{"cmd":"undo","zz":1,"aa":2}`, .Unknown_Field, -1, "aa", true},
		{`{"cmd":"undo","cmd":"redo","q":1}`, .Unknown_Field, -1, "q", true},
		{`{"cmd":"apply_ops"}`, .Missing_Field, -1, "ops", true},
		{`{"cmd":"apply_ops","ops":1}`, .Invalid_Value, -1, "", false},
		{`{"cmd":"apply_ops","ops":null}`, .Invalid_Value, -1, "", false},
		{`{"cmd":"apply_ops","ops":[1]}`, .Invalid_Value, 0, "", false},
		{`{"cmd":"apply_ops","ops":[{}]}`, .Missing_Field, 0, "op", true},
		{`{"cmd":"apply_ops","ops":[{"op":5}]}`, .Missing_Field, 0, "op", true},
		{`{"cmd":"apply_ops","ops":[{"op":"zzz"}]}`, .Unknown_Op, 0, "op", true},
		{`{"cmd":"apply_ops","ops":[{"op":"undo"}]}`, .Unknown_Op, 0, "op", true},
		{`{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":[],"dx":0,"dy":0},{"op":"nonsense"}]}`, .Unknown_Op, 1, "op", true},
		{`{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["nothing"],"dx":0,"dy":0},{"op":"move_elements","ids":[]}]}`, .Missing_Field, 1, "dx", true},
		{`{"cmd":"apply_ops","ops":[{"op":"delete_elements","ids":[],"mode":null}]}`, .Invalid_Value, 0, "", false},
		{`{"cmd":"apply_ops","ops":[{"op":"delete_elements","ids":[],"mode":"purge"}]}`, .Invalid_Value, 0, "", false},
		{`{"cmd":"apply_ops","ops":[{"op":"add_element","shape":"rect","x":"1","y":2}]}`, .Invalid_Value, 0, "", false},
		{`{"cmd":"apply_ops","ops":[{"op":"add_element","shape":"rect","x":1}]}`, .Missing_Field, 0, "y", true},
		{`{"cmd":"apply_ops","ops":[{"op":"add_element","x":1,"y":1}]}`, .Missing_Field, 0, "shape", true},
		{`{"cmd":"apply_ops","ops":[{"op":"add_element","shape":"r","x":1,"y":2,"adj":{"a":1.5}}]}`, .Invalid_Value, 0, "", false},
		{`{"cmd":"apply_ops","ops":[{"op":"add_element","shape":"r","x":1,"y":2,"adj":{"a":9223372036854775808}}]}`, .Invalid_Value, 0, "", false},
		{`{"cmd":"apply_ops","ops":[{"op":"add_element","shape":"r","x":1,"y":2,"labels":{"a":1}}]}`, .Invalid_Value, 0, "", false},
		{`{"cmd":"apply_ops","ops":[{"op":"add_connector","from":{"pt":[0,0]}}]}`, .Missing_Field, 0, "to", true},
		{`{"cmd":"apply_ops","ops":[{"op":"add_connector","from":{"pt":[0]},"to":{"pt":[0,0]}}]}`, .Invalid_Value, 0, "", false},
		{`{"cmd":"apply_ops","ops":[{"op":"add_connector","from":{"pt":[0,0],"el":"a"},"to":{"pt":[0,0]}}]}`, .Invalid_Value, 0, "", false},
		{`{"cmd":"apply_ops","ops":[{"op":"add_connector","from":{"el":"a"},"to":{"pt":[0,0]}}]}`, .Missing_Field, 0, "port", true},
		{`{"cmd":"apply_ops","ops":[{"op":"add_connector","from":null,"to":{"pt":[0,0]}}]}`, .Invalid_Value, 0, "", false},
		{`{"cmd":"apply_ops","ops":[{"op":"add_connector","from":{"pt":[0,0]},"to":{"pt":[0,0]},"routing":"curvy"}]}`, .Invalid_Value, 0, "", false},
		{`{"cmd":"apply_ops","ops":[{"op":"add_connector","from":{"pt":[0,0]},"to":{"pt":[0,0]},"heads":{"start":"spike"}}]}`, .Invalid_Value, 0, "", false},
		{`{"cmd":"apply_ops","ops":[{"op":"add_connector","from":{"pt":[0,0]},"to":{"pt":[0,0]},"labelOffset":[1]}]}`, .Invalid_Value, 0, "", false},
		{`{"cmd":"apply_ops","ops":[{"op":"update_connector","from":{"pt":[0,0]}}]}`, .Missing_Field, 0, "id", true},
		{`{"cmd":"apply_ops","ops":[{"op":"upsert_style","id":"s"}]}`, .Missing_Field, 0, "style", true},
		{`{"cmd":"apply_ops","ops":[{"op":"upsert_style","id":"s","style":null}]}`, .Invalid_Value, 0, "", false},
		{`{"cmd":"apply_ops","ops":[{"op":"upsert_style","id":"s","style":{"strokeWidth":"x"}}]}`, .Invalid_Value, 0, "", false},
		{`{"cmd":"apply_ops","ops":[{"op":"set_scene_meta","routing":{"avoid":true}}]}`, .Missing_Field, 0, "routing", true},
		{`{"cmd":"apply_ops","ops":[{"op":"set_scene_meta","name":7}]}`, .Invalid_Value, 0, "", false},
		{`{"cmd":"set_camera","panX":1,"panY":2}`, .Missing_Field, -1, "zoom", true},
		{`{"cmd":"set_camera","panX":"1","panY":2,"zoom":1}`, .Invalid_Value, -1, "", false},
		{`{"cmd":"set_camera","panY":2}`, .Missing_Field, -1, "panX", true},
		{`{"cmd":"zoom_at","screenX":1}`, .Missing_Field, -1, "screenY", true},
		{`{"cmd":"fit_to_content","viewportW":1}`, .Missing_Field, -1, "viewportH", true},
		{`{"cmd":"fit_to_content","viewportW":1,"viewportH":1,"margin":"x"}`, .Invalid_Value, -1, "", false},
		{`{"cmd":"list_shapes","namespace":1}`, .Invalid_Value, -1, "", false},
		{`{"cmd":"scene_outline","ids":"medium"}`, .Invalid_Value, -1, "", false},
		{`{"cmd":"scene_outline","ids":3}`, .Invalid_Value, -1, "", false},
		{`{"cmd":"get_element"}`, .Missing_Field, -1, "id", true},
		{`{"cmd":"get_element","id":4}`, .Invalid_Value, -1, "", false},
		{`{"cmd":"export_svg","padding":"x"}`, .Invalid_Value, -1, "", false},
		{`{"cmd":"get_element","id":"nothing-here"}`, .Not_Found, -1, "id", true},
		{`{"cmd":"get_element","id":""}`, .Not_Found, -1, "id", true},
	}
	before := snap_take(&s)
	defer snap_free(&before)
	for c, i in cases {
		e := run_err(t, &s, c.input)
		testing.expect_value(t, e.code, c.code)
		testing.expect_value(t, e.op_index, c.op_index)
		testing.expect(t, e.has_field == c.has_field && e.field == c.field, "field")
		if e.code != c.code || e.op_index != c.op_index || e.has_field != c.has_field || e.field != c.field {
			testing.expectf(t, false, "case %d (%s) failed", i, c.input)
		}
	}
	snap_same(t, &s, &before)
}

@(test)
semantic_failures_cover_every_reducer_code :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	s: Session
	testing.expect(t, make_session(&s, &lr, context.allocator), "session")
	defer session_destroy(&s)
	run_ok(t, &s, SEED_OPS)
	before := snap_take(&s)
	defer snap_free(&before)

	Case :: struct {
		ops:  string,
		code: Error_Code,
	}
	cases := []Case {
		{`{"op":"update_element","id":"zzzzzzzz","x":1}`, .Not_Found},
		{`{"op":"add_element","id":"abcdef-one","shape":"rect","x":1,"y":1}`, .Duplicate_Id},
		{`{"op":"add_element","shape":"missing-shape","x":1,"y":1}`, .Invalid_Shape},
		{`{"op":"add_connector","from":{"el":"abcdef-one","port":"nope"},"to":{"pt":[0,0]}}`, .Invalid_Port},
		{`{"op":"add_element","shape":"rect","x":1,"y":1,"w":-5}`, .Invalid_Geometry},
		{`{"op":"upsert_style","id":"s1","extends":"s2","style":{}},{"op":"upsert_style","id":"s2","extends":"s1","style":{}}`, .Cycle_Detected},
		{`{"op":"move_elements","ids":["abcdef"],"dx":1,"dy":1}`, .Ambiguous_Id},
	}
	for c in cases {
		req := strings.concatenate({`{"cmd":"apply_ops","ops":[`, c.ops, `]}`}, context.temp_allocator)
		e := run_err(t, &s, req)
		testing.expect_value(t, e.code, c.code)
		testing.expect(t, e.op_index >= 0, "reducer errors carry an op index")
		snap_same(t, &s, &before)
	}
}

@(test)
syntax_error_locations_follow_serde :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	s: Session
	testing.expect(t, make_session(&s, &lr, context.allocator), "session")
	defer session_destroy(&s)
	e := run_err(t, &s, "{\n\"cmd\":\n}")
	testing.expect_value(t, e.code, Error_Code.Invalid_Json)
	testing.expect_value(t, e.message, "expected value at line 3 column 1")
	e = run_err(t, &s, `{"cmd":"undo"} x`)
	testing.expect_value(t, e.message, "trailing characters at line 1 column 16")
	e = run_err(t, &s, ``)
	testing.expect_value(t, e.message, "EOF while parsing a value at line 1 column 0")
	e = run_err(t, &s, "\xff")
	testing.expect_value(t, e.code, Error_Code.Invalid_Json)
}

@(test)
error_and_reply_bytes :: proc(t: ^testing.T) {
	a := Command_Error {
		code       = .Ambiguous_Id,
		field      = "id",
		message    = "could not resolve ID: abcdef",
		candidates = []string{"abcdef-one", "abcdef-two"},
	}
	w: Wire
	encode_error(a, &w, context.allocator)
	defer wire_destroy(&w)
	testing.expect_value(t, w.status, Status.Ok)
	testing.expect_value(
		t,
		string(w.bytes),
		`{"candidates":["abcdef-one","abcdef-two"],"code":"ambiguous_id","field":"id","message":"could not resolve ID: abcdef","op_index":null}`,
	)
	b := Command_Error {
		code     = .Unknown_Field,
		op_index = 3,
		field    = "",
		message  = "m",
	}
	w2: Wire
	encode_error(b, &w2, context.allocator)
	defer wire_destroy(&w2)
	testing.expect_value(t, string(w2.bytes), `{"candidates":[],"code":"unknown_field","field":"","message":"m","op_index":3}`)

	// all 13 codes have distinct snake_case names
	seen := make(map[string]bool, 16, context.temp_allocator)
	for c in Error_Code {
		name := error_code_name(c)
		testing.expect(t, name != "?" && !seen[name], "unique name")
		seen[name] = true
	}
	testing.expect_value(t, len(seen), 13)

	// typed responses encode independently of the call that produced them
	resp := Response(History{changed = true, can_undo = true})
	w3: Wire
	encode_response(&resp, &w3, context.allocator)
	defer wire_destroy(&w3)
	testing.expect_value(t, string(w3.bytes), `{"canRedo":false,"canUndo":true,"changed":true}`)
}

@(test)
every_op_field_round_trips :: proc(t: ^testing.T) {
	ops := `[
	{"op":"add_element","id":"i","ref":"r","scene":"main","shape":"rect","x":1.5,"y":-2,"w":3,"h":4,"rot":5,"flipX":false,"flipY":true,"adj":{"a":-9007199254740993,"b":0},"class":"c","style":{"fill":"red","strokeDashArray":[1,2],"extra-key":{"k":[1,null]}},"labels":{"a":"x","b":""},"z":"zz"},
	{"op":"update_element","id":"i","shape":"s","x":0,"y":0,"w":0,"h":0,"rot":0,"flipX":false,"flipY":false,"adj":{},"class":"c","style":{},"labels":{},"z":"","hidden":false,"locked":true,"name":""},
	{"op":"move_elements","ids":["a","b"],"dx":-1,"dy":0.25},
	{"op":"delete_elements","ids":[],"mode":"cascade"},
	{"op":"delete_elements","ids":["q"],"mode":"detach"},
	{"op":"add_connector","id":"i","ref":"r","scene":"s","from":{"el":"a","port":"p","pos":0.5,"x-extra":1},"to":{"pt":[1,2]},"routing":"manual","axis":"vertical","bend":0.1,"lane":2,"avoid":false,"waypoints":[[1,2],[3,4]],"heads":{},"label":"l","labelPos":0.5,"labelOffset":[1,2],"class":"c","style":{"stroke":"b"},"z":"z"},
	{"op":"add_connector","from":{"pt":[0,0]},"to":{"pt":[0,0]},"heads":{"start":"none","end":"crow-foot"},"waypoints":[]},
	{"op":"update_connector","id":"i","from":{"pt":[7,8]},"to":{"el":"b","port":"q"},"routing":"orthogonal","axis":"horizontal","bend":0,"lane":0,"avoid":true,"waypoints":[],"heads":{"end":"arrow"},"label":"","labelPos":0,"labelOffset":[0,0],"class":"","style":{},"z":"y"},
	{"op":"delete_connectors","ids":["a"]},
	{"op":"upsert_style","id":"s","extends":"t","style":{"opacity":0.5,"dash":[1,2],"fontWeight":700}},
	{"op":"delete_style","id":"s"},
	{"op":"set_scene_meta","scene":"main","name":"N","routing":{"routing":"orthogonal","avoid":true}},
	{"op":"set_scene_meta"}
]`
	request := strings.concatenate([]string{`{"cmd":"apply_ops","ops":`, ops, `}`}, context.temp_allocator)
	dc: Decoded_Command
	decode_command(request, &dc, context.allocator)
	defer decoded_destroy(&dc)
	testing.expect_value(t, dc.status, Status.Ok)
	w1: Wire
	encode_command(dc.command, &w1, context.allocator)
	defer wire_destroy(&w1)
	testing.expect_value(t, w1.status, Status.Ok)
	dc2: Decoded_Command
	decode_command(string(w1.bytes), &dc2, context.allocator)
	defer decoded_destroy(&dc2)
	testing.expect_value(t, dc2.status, Status.Ok)
	w2: Wire
	encode_command(dc2.command, &w2, context.allocator)
	defer wire_destroy(&w2)
	testing.expect_value(t, string(w2.bytes), string(w1.bytes))

	// the encoding keeps the values the input carried
	enc, ok := parse_json(string(w1.bytes))
	testing.expect(t, ok, "reparse")
	opsv, _ := member(enc, "ops")
	testing.expect_value(t, len(opsv.items), 13)
	first := opsv.items[0]
	adj, _ := member(first, "adj")
	a, _ := member(adj, "a")
	testing.expect(t, a.kind == .NegInt && i64(a.bits) == -9007199254740993, "signed i64 adjustment kept exactly")
	heads_val, _ := member(opsv.items[6], "heads")
	testing.expect_value(t, len(heads_val.members), 2)
	empty_heads, _ := member(opsv.items[5], "heads")
	testing.expect(t, empty_heads.kind == .Object && len(empty_heads.members) == 0, "explicit empty heads kept")
	mode, _ := member(opsv.items[3], "mode")
	testing.expect_value(t, mode.s, "cascade")
	last := opsv.items[12]
	routing, _ := member(last, "routing")
	testing.expect(t, routing.kind == .Null, "absent option is null")

	// every other command round-trips
	cmds := []string {
		`{"cmd":"undo"}`,
		`{"cmd":"redo"}`,
		`{"cmd":"set_camera","panX":1.5,"panY":-2,"zoom":3}`,
		`{"cmd":"zoom_at","screenX":1,"screenY":2,"zoom":3}`,
		`{"cmd":"fit_to_content","viewportW":10,"viewportH":20,"margin":0}`,
		`{"cmd":"fit_to_content","viewportW":10,"viewportH":20}`,
		`{"cmd":"list_shapes","namespace":"ns","category":""}`,
		`{"cmd":"scene_outline","scene":"s","ids":"full"}`,
		`{"cmd":"scene_outline"}`,
		`{"cmd":"get_element","id":"x"}`,
		`{"cmd":"export_svg","scene":"s","padding":-2,"background":"#fff"}`,
		`{"cmd":"export_jsonl"}`,
	}
	for c in cmds {
		d1: Decoded_Command
		decode_command(c, &d1, context.allocator)
		testing.expect_value(t, d1.status, Status.Ok)
		x1: Wire
		encode_command(d1.command, &x1, context.allocator)
		d2: Decoded_Command
		decode_command(string(x1.bytes), &d2, context.allocator)
		testing.expect_value(t, d2.status, Status.Ok)
		x2: Wire
		encode_command(d2.command, &x2, context.allocator)
		testing.expect_value(t, string(x2.bytes), string(x1.bytes))
		wire_destroy(&x1)
		wire_destroy(&x2)
		decoded_destroy(&d1)
		decoded_destroy(&d2)
	}
}

@(test)
duplicate_keys_take_the_last_value :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	s: Session
	testing.expect(t, make_session(&s, &lr, context.allocator), "session")
	defer session_destroy(&s)
	testing.expect_value(t, run_ok(t, &s, `{"cmd":"set_camera","panX":1,"panX":2,"panY":0,"zoom":1}`), `{"panX":2.0,"panY":0.0,"zoom":1.0}`)
	// multiline requests are fine
	testing.expect_value(t, run_ok(t, &s, "{\n  \"cmd\" : \"set_camera\",\n  \"panX\":0, \"panY\":0, \"zoom\":1\n}\n"), `{"panX":0.0,"panY":0.0,"zoom":1.0}`)
}

// ---------------------------------------------------------------------------------------
// Transactions
// ---------------------------------------------------------------------------------------

@(test)
generation_history_and_zero_ops :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	s: Session
	testing.expect(t, make_session(&s, &lr, context.allocator), "session")
	defer session_destroy(&s)
	testing.expect_value(t, session_generation(&s), u64(1))

	// unavailable history
	testing.expect_value(t, run_ok(t, &s, `{"cmd":"undo"}`), `{"canRedo":false,"canUndo":false,"changed":false}`)
	testing.expect_value(t, run_ok(t, &s, `{"cmd":"redo"}`), `{"canRedo":false,"canUndo":false,"changed":false}`)
	testing.expect_value(t, session_generation(&s), u64(1))

	run_ok(t, &s, SEED_OPS)
	testing.expect_value(t, session_generation(&s), u64(2))
	index_matches(t, &s)
	testing.expect_value(t, run_ok(t, &s, `{"cmd":"undo"}`), `{"canRedo":true,"canUndo":false,"changed":true}`)
	testing.expect_value(t, session_generation(&s), u64(3))
	index_matches(t, &s)

	// zero ops and empty ID lists
	zero := run_ok(t, &s, `{"cmd":"apply_ops","ops":[]}`)
	testing.expect_value(t, zero, `{"canRedo":true,"canUndo":false,"created":[],"touched":0}`)
	testing.expect_value(t, session_generation(&s), u64(3))
	testing.expect(t, can_redo(&s), "zero ops keep redo")
	empty_ids := run_ok(t, &s, `{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":[],"dx":1,"dy":1}]}`)
	testing.expect_value(t, empty_ids, `{"canRedo":false,"canUndo":true,"created":[],"touched":0}`)
	testing.expect_value(t, session_generation(&s), u64(4))
	testing.expect(t, !can_redo(&s), "a nonempty batch of nothing is one step and drops redo")

	// branch: undo, redo, undo, new edit
	run_ok(t, &s, `{"cmd":"undo"}`)
	run_ok(t, &s, `{"cmd":"redo"}`)
	run_ok(t, &s, `{"cmd":"undo"}`)
	run_ok(t, &s, `{"cmd":"apply_ops","ops":[{"op":"add_element","id":"branch-1","shape":"rect","x":0,"y":0}]}`)
	testing.expect(t, !can_redo(&s), "branch discards redo")
	testing.expect_value(t, session_generation(&s), u64(8))
	index_matches(t, &s)

	// camera calls neither touch history nor generation nor borrows
	d := session_doc(&s)
	sp := session_spatial(&s)
	run_ok(t, &s, `{"cmd":"set_camera","panX":1,"panY":1,"zoom":1}`)
	testing.expect(t, d == session_doc(&s) && sp == session_spatial(&s), "borrows stay valid")
	testing.expect_value(t, session_generation(&s), u64(8))
}

@(test)
generation_and_depth_exhaustion :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	s: Session
	testing.expect(t, make_session(&s, &lr, context.allocator), "session")
	defer session_destroy(&s)
	run_ok(t, &s, SEED_OPS)
	run_ok(t, &s, `{"cmd":"undo"}`)

	s.ed.generation = max(u64)
	snap := snap_take(&s)
	defer snap_free(&snap)
	for req in ([]string{SEED_OPS, `{"cmd":"redo"}`}) {
		jr: Json_Result
		execute_json(&s, req, &jr, context.allocator)
		testing.expect_value(t, jr.status, Status.Generation_Exhausted)
		testing.expect_value(t, len(jr.bytes), 0)
		json_result_destroy(&jr)
		snap_same(t, &s, &snap)
	}
	// unavailable steps and queries still work at the maximum
	run_ok(t, &s, `{"cmd":"list_shapes"}`)
	rr: Reload_Result
	replace_catalog(&s, &lr.catalog, &rr, context.allocator)
	testing.expect_value(t, rr.status, Status.Generation_Exhausted)
	reload_result_destroy(&rr)
	snap_same(t, &s, &snap)

	// the last available generation is usable exactly once
	s.ed.generation = max(u64) - 1
	run_ok(t, &s, `{"cmd":"redo"}`)
	testing.expect_value(t, s.ed.generation, max(u64))

	// depth arithmetic
	s.ed.generation = 5
	saved := s.ed.undo_len
	s.ed.undo_len = max(int)
	jr: Json_Result
	execute_json(&s, `{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":[],"dx":0,"dy":0}]}`, &jr, context.allocator)
	testing.expect_value(t, jr.status, Status.Capacity)
	json_result_destroy(&jr)
	s.ed.undo_len = saved
}

@(test)
nil_and_typed_commands :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	s: Session
	testing.expect(t, make_session(&s, &lr, context.allocator), "session")
	defer session_destroy(&s)
	res: Result
	execute(&s, nil, &res, context.allocator)
	testing.expect_value(t, res.status, Status.Command_Error)
	testing.expect_value(t, res.error.code, Error_Code.Invalid_Value)
	result_destroy(&res)

	// a nil operation is rejected before anything is published
	ops := []edit.Reducer_Op{edit.Add_Element{shape = "rect"}, nil}
	execute(&s, Cmd_Apply_Ops{ops = ops}, &res, context.allocator)
	testing.expect_value(t, res.status, Status.Command_Error)
	testing.expect_value(t, res.error.code, Error_Code.Invalid_Value)
	testing.expect_value(t, session_generation(&s), u64(1))
	result_destroy(&res)
	w: Wire
	encode_command(Cmd_Apply_Ops{ops = ops}, &w, context.allocator)
	testing.expect_value(t, w.status, Status.Invalid_Input)
	wire_destroy(&w)
}

// ---------------------------------------------------------------------------------------
// Query fidelity
// ---------------------------------------------------------------------------------------

@(test)
outline_text_is_exact :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	s: Session
	testing.expect(t, make_session(&s, &lr, context.allocator), "session")
	defer session_destroy(&s)
	run_ok(
		t,
		&s,
		`{"cmd":"apply_ops","ops":[
		{"op":"add_element","id":"abcdef-one","ref":"a","shape":"rect","x":1,"y":2,"rot":90,"flipX":true,"flipY":true,"labels":{"z":"later","a":"say \"hi\"\n"}},
		{"op":"add_element","id":"abcdef-two","ref":"b","shape":"rect","x":1,"y":2},
		{"op":"add_element","id":"nnnnnn-pos","shape":"rect","x":0.0,"y":2,"w":10,"h":20.5},
		{"op":"add_element","id":"mmmmmm-neg","shape":"rect","x":-0.0,"y":2},
		{"op":"add_connector","id":"connector-1","from":{"el":"a","port":"p"},"to":{"pt":[3,-4.5]},"label":"lbl"}
	]}`,
	)
	text := run_ok(t, &s, `{"cmd":"scene_outline"}`)
	parsed, ok := parse_json(text)
	testing.expect(t, ok, "outline reply parses")
	out_text, _ := member(parsed, "text")
	ec, _ := member(parsed, "elementCount")
	cc, _ := member(parsed, "connectorCount")
	testing.expect_value(t, ec.bits, u64(4))
	testing.expect_value(t, cc.bits, u64(1))
	// all four rows share y = 2; ties on x fall back to the Rust f64::total_cmp order, so
	// -0 sorts before +0, which sorts before 1, and equal (y, x) pairs fall back to ID bytes
	lines := strings.split(out_text.s, "\n", context.temp_allocator)
	testing.expect_value(t, lines[0], `document doc "Example"`)
	testing.expect_value(t, lines[1], "  scene main")
	testing.expect_value(t, lines[2], `    rect mmmmmm "" @-0,2 100x100`)
	testing.expect_value(t, lines[3], `    rect nnnnnn "" @0,2 10x20.5`)
	testing.expect_value(t, lines[4], `    rect abcdef-o "say \"hi\"\n" @1,2 100x100 rot=90 flip=xy`)
	testing.expect_value(t, lines[5], `    rect abcdef-t "" @1,2 100x100`)
	testing.expect_value(t, lines[6], `    conn connec abcdef-o.p -> 3,-4.5 "lbl"`)
	testing.expect_value(t, lines[7], ``)
	testing.expect_value(t, len(lines), 8)

	full := run_ok(t, &s, `{"cmd":"scene_outline","ids":"full"}`)
	testing.expect(t, strings.contains(full, "conn connector-1 abcdef-one.p"), "full IDs")
	other := run_ok(t, &s, `{"cmd":"scene_outline","scene":"elsewhere"}`)
	testing.expect(t, strings.contains(other, "scene elsewhere"), "absent scene has no rows")
	testing.expect(t, strings.contains(other, `"elementCount":0`), "no elements")
}

@(test)
element_and_connector_detail :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	s: Session
	testing.expect(t, make_session(&s, &lr, context.allocator), "session")
	defer session_destroy(&s)
	run_ok(t, &s, SEED_OPS)

	d, ok := parse_json(run_ok(t, &s, `{"cmd":"get_element","id":"abcdef-one"}`))
	testing.expect(t, ok, "detail parses")
	id, _ := member(d, "id")
	testing.expect_value(t, id.s, "abcdef-one")
	ports, _ := member(d, "ports")
	testing.expect_value(t, len(ports.items), 1)
	if len(ports.items) == 1 {
		px, _ := member(ports.items[0], "x")
		py, _ := member(ports.items[0], "y")
		dir, _ := member(ports.items[0], "dir")
		span, _ := member(ports.items[0], "hasSpan")
		pf, _ := io.as_f64(px)
		qf, _ := io.as_f64(py)
		df, _ := io.as_f64(dir)
		testing.expect(t, pf == 10 && qf == 20 && df == 0 && span.bits == 0, "port world position")
	}
	_, has_style := member(d, "effectiveStyle")
	testing.expect(t, has_style, "effective style")
	_, has_resolved := member(d, "resolvedFrom")
	testing.expect(t, !has_resolved, "elements carry no resolved ends")

	c, cok := parse_json(run_ok(t, &s, `{"cmd":"get_element","id":"connector-1"}`))
	testing.expect(t, cok, "connector detail parses")
	from, _ := member(c, "resolvedFrom")
	to, _ := member(c, "resolvedTo")
	testing.expect(t, len(from.items) == 2 && len(to.items) == 2, "resolved pairs")
	if len(from.items) == 2 && len(to.items) == 2 {
		fx, _ := io.as_f64(from.items[0])
		fy, _ := io.as_f64(from.items[1])
		tx, _ := io.as_f64(to.items[0])
		testing.expect(t, fx == 10 && fy == 20 && tx == 310, "resolved endpoints")
	}
	_, has_ports := member(c, "ports")
	testing.expect(t, !has_ports, "connectors carry no ports")

	// computed members win over colliding extras
	run_ok(t, &s, `{"cmd":"apply_ops","ops":[{"op":"upsert_style","id":"st","style":{"fill":"blue"}},{"op":"update_element","id":"abcdef-two","class":"st"}]}`)
	d2, ok2 := parse_json(run_ok(t, &s, `{"cmd":"get_element","id":"abcdef-t"}`))
	testing.expect(t, ok2, "detail parses")
	es, _ := member(d2, "effectiveStyle")
	fill, _ := member(es, "fill")
	testing.expect_value(t, fill.s, "blue")

	// stale ends keep resolving through the centre fallback
	lr2: cat.Load_Result
	testing.expect(t, load_catalog(&lr2, false, context.allocator), "catalog 2")
	defer cat.load_result_destroy(&lr2)
	rr: Reload_Result
	replace_catalog(&s, &lr2.catalog, &rr, context.allocator)
	defer reload_result_destroy(&rr)
	c2, c2ok := parse_json(run_ok(t, &s, `{"cmd":"get_element","id":"connector-1"}`))
	testing.expect(t, c2ok, "stale detail parses")
	from2, _ := member(c2, "resolvedFrom")
	if len(from2.items) == 2 {
		fx, _ := io.as_f64(from2.items[0])
		testing.expect_value(t, fx, 50.0)
	}
}

@(test)
list_shapes_filters_and_summaries :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, cat.load_builtin(&lr, context.allocator), "builtin catalog")
	defer cat.load_result_destroy(&lr)
	s: Session
	o: edit.Owned_Doc
	testing.expect(t, edit.doc_new(&o, "d", "T", context.allocator), "doc")
	defer edit.doc_destroy(&o)
	testing.expect_value(t, session_init(&s, &o.doc, &lr.catalog, context.allocator), Status.Ok)
	defer session_destroy(&s)

	res: Result
	execute(&s, Cmd_List_Shapes{}, &res, context.allocator)
	defer result_destroy(&res)
	shapes, is_shapes := res.response.(Shapes)
	testing.expect(t, is_shapes, "shapes response")
	testing.expect_value(t, len(shapes.shapes), cat.catalog_len(&lr.catalog))
	for i in 1 ..< len(shapes.shapes) {
		testing.expect(t, shapes.shapes[i - 1].id < shapes.shapes[i].id, "catalog order")
	}
	for sh in shapes.shapes {
		def := cat.get(&lr.catalog, sh.id)
		testing.expect(t, def != nil && len(sh.ports) == len(def.ports), "ports aligned")
		testing.expect(t, sh.default_size == def.default_size, "default size")
	}

	filtered: Result
	execute(&s, Cmd_List_Shapes{namespace = "flowchart", category = "no-such-category"}, &filtered, context.allocator)
	defer result_destroy(&filtered)
	testing.expect_value(t, filtered.status, Status.Ok)
	empty, _ := filtered.response.(Shapes)
	testing.expect_value(t, len(empty.shapes), 0)
	testing.expect_value(t, run_ok(t, &s, `{"cmd":"list_shapes","namespace":"nowhere"}`), `{"shapes":[]}`)

	ns := run_ok(t, &s, `{"cmd":"list_shapes","namespace":"flowchart"}`)
	parsed, ok := parse_json(ns)
	testing.expect(t, ok, "reply parses")
	arr, _ := member(parsed, "shapes")
	testing.expect_value(t, len(arr.items), len(shapes.shapes))
	if len(arr.items) > 0 {
		first := arr.items[0]
		for key in ([]string{"id", "name", "category", "defaultSize", "avLst", "ahLst", "ports", "labelSlots"}) {
			_, has := member(first, key)
			testing.expect(t, has, key)
		}
	}
}

@(test)
exports_follow_the_current_snapshot :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	s: Session
	testing.expect(t, make_session(&s, &lr, context.allocator), "session")
	defer session_destroy(&s)
	run_ok(t, &s, SEED_OPS)

	svg_reply, ok := parse_json(run_ok(t, &s, `{"cmd":"export_svg","padding":-4,"background":"#112233"}`))
	testing.expect(t, ok, "svg reply parses")
	svg_text, _ := member(svg_reply, "svg")
	testing.expect(t, strings.has_prefix(svg_text.s, "<svg"), "svg document")
	testing.expect(t, strings.contains(svg_text.s, "#112233"), "background")

	// JSONL export reloads into an equivalent session
	jl, jok := parse_json(run_ok(t, &s, `{"cmd":"export_jsonl"}`))
	testing.expect(t, jok, "jsonl reply parses")
	jtext, _ := member(jl, "jsonl")
	s2: Session
	diag: io.Jsonl_Error
	st := from_jsonl(&s2, jtext.s, &lr.catalog, context.allocator, &diag)
	testing.expect_value(t, st, Status.Ok)
	if st == .Ok {
		defer session_destroy(&s2)
		testing.expect_value(t, len(session_doc(&s2).elements), 2)
		testing.expect_value(t, len(session_doc(&s2).connectors), 1)
		index_matches(t, &s2)
	}

	// XML-forbidden text in a label is an invalid_value for the svg export only
	run_ok(t, &s, `{"cmd":"apply_ops","ops":[{"op":"update_element","id":"abcdef-one","labels":{"main":"bad \u0001 char"}}]}`)
	e := run_err(t, &s, `{"cmd":"export_svg"}`)
	testing.expect_value(t, e.code, Error_Code.Invalid_Value)
	run_ok(t, &s, `{"cmd":"export_jsonl"}`)
	// the same rejection through a connector label
	run_ok(t, &s, `{"cmd":"apply_ops","ops":[{"op":"update_element","id":"abcdef-one","labels":{"main":"fine"}},{"op":"update_connector","id":"connector-1","label":"bad \u0001 char"}]}`)
	e = run_err(t, &s, `{"cmd":"export_svg"}`)
	testing.expect_value(t, e.code, Error_Code.Invalid_Value)
	e = run_err(t, &s, `{"cmd":"export_svg","padding":1e999}`)
	testing.expect_value(t, e.code, Error_Code.Invalid_Json)
}

@(test)
from_jsonl_reports_import_errors_apart :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	s: Session
	diag: io.Jsonl_Error
	st := from_jsonl(&s, "{\"k\":\"doc\",\"v\":1,\"id\":\"d\",\"title\":\"T\"}\n{\"k\":\"el\"}\n", &lr.catalog, context.allocator, &diag)
	testing.expect_value(t, st, Status.Invalid_Input)
	testing.expect_value(t, diag.line, 2)
	testing.expect(t, len(diag.message) > 0, "diagnostic text")
	io.err_destroy(&diag)
	session_destroy(&s) // zero value is destroyable

	dup := "{\"k\":\"doc\",\"v\":1,\"id\":\"d\",\"title\":\"T\"}\n" +
		"{\"k\":\"el\",\"id\":\"e1\",\"shape\":\"rect\",\"x\":0,\"y\":0,\"w\":1,\"h\":1,\"z\":\"a\"}\n" +
		"{\"k\":\"el\",\"id\":\"e1\",\"shape\":\"rect\",\"x\":0,\"y\":0,\"w\":1,\"h\":1,\"z\":\"a\"}\n"
	st = from_jsonl(&s, dup, &lr.catalog, context.allocator, &diag)
	testing.expect_value(t, st, Status.Invalid_Input)
	testing.expect_value(t, diag.line, 0)
	session_destroy(&s)

	ok_text := "{\"k\":\"doc\",\"v\":1,\"id\":\"d\",\"title\":\"T\"}\n" +
		"{\"k\":\"el\",\"id\":\"e1\",\"shape\":\"rect\",\"x\":0,\"y\":0,\"w\":1,\"h\":1,\"z\":\"a\"}\n"
	st = from_jsonl(&s, ok_text, &lr.catalog, context.allocator, &diag)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(session_doc(&s).elements), 1)
	session_destroy(&s)
}

// ---------------------------------------------------------------------------------------
// Result lifetimes and input reuse
// ---------------------------------------------------------------------------------------

@(test)
results_survive_edits_reload_and_destruction :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta := mem.tracking_allocator(&track)

	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, ta), "catalog")
	s: Session
	testing.expect(t, make_session(&s, &lr, ta), "session")
	jr: Json_Result
	request := make([]byte, 256)
	defer delete(request)
	copy(request, `{"cmd":"apply_ops","ops":[{"op":"add_element","id":"abcdef-one","ref":"a","shape":"rect","x":0,"y":0}]}`)
	req_len := len(`{"cmd":"apply_ops","ops":[{"op":"add_element","id":"abcdef-one","ref":"a","shape":"rect","x":0,"y":0}]}`)
	execute_json(&s, string(request[:req_len]), &jr, ta, ta)
	testing.expect_value(t, jr.status, Status.Ok)
	for i in 0 ..< req_len {request[i] = 'X'} // poison the caller's buffer
	reply_before := strings.clone(string(jr.bytes), context.temp_allocator)

	detail: Result
	execute(&s, Cmd_Get_Element{id = "abcdef-one"}, &detail, ta, ta)
	svg_res: Result
	execute(&s, Cmd_Export_Svg{}, &svg_res, ta, ta)
	outline: Result
	execute(&s, Cmd_Scene_Outline{}, &outline, ta, ta)
	bad: Result
	execute(&s, Cmd_Get_Element{id = "missing-id"}, &bad, ta, ta)
	testing.expect_value(t, bad.status, Status.Command_Error)

	// edit, reload and destroy everything the results could have borrowed
	run_ok(t, &s, `{"cmd":"apply_ops","ops":[{"op":"delete_elements","ids":["abcdef-one"]}]}`)
	lr2: cat.Load_Result
	testing.expect(t, load_catalog(&lr2, false, ta), "catalog 2")
	rr: Reload_Result
	replace_catalog(&s, &lr2.catalog, &rr, ta)
	reload_result_destroy(&rr)
	session_destroy(&s)
	cat.load_result_destroy(&lr)
	cat.load_result_destroy(&lr2)

	testing.expect_value(t, string(jr.bytes), reply_before)
	d, is_detail := detail.response.(Detail)
	testing.expect(t, is_detail, "detail kept")
	id, _ := member(d.value, "id")
	testing.expect_value(t, id.s, "abcdef-one")
	sv, is_svg := svg_res.response.(Svg_Text)
	testing.expect(t, is_svg && strings.has_prefix(sv.svg, "<svg"), "svg kept")
	ol, is_ol := outline.response.(Outline)
	testing.expect(t, is_ol && strings.contains(ol.text, "abcdef"), "outline kept")
	testing.expect_value(t, bad.error.message, "could not resolve ID: missing-id")

	json_result_destroy(&jr)
	result_destroy(&detail)
	result_destroy(&svg_res)
	result_destroy(&outline)
	result_destroy(&bad)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

// ---------------------------------------------------------------------------------------
// Allocation faults
// ---------------------------------------------------------------------------------------

Fault :: struct {
	backing: mem.Allocator,
	count:   int,
	fail_at: int, // > 0: the fail_at-th and every later allocation fails
	hit:     bool,
}

fault_proc :: proc(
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
	f := (^Fault)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.count += 1
		if f.fail_at > 0 && f.count >= f.fail_at {
			f.hit = true
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fault_allocator :: proc(f: ^Fault) -> mem.Allocator {
	return mem.Allocator{procedure = fault_proc, data = f}
}

Sweep_Mode :: enum u8 {
	Call, // result and scratch allocators fail
	Session, // the session allocator fails
	Result, // only the result allocator fails; session and scratch stay healthy
	Scratch, // only the scratch allocator fails; session and result stay healthy
}

// A session with one undo step and one redo step.
seed_history :: proc(t: ^testing.T, s: ^Session, lr: ^cat.Load_Result, a: mem.Allocator) -> bool {
	if !make_session(s, lr, a) {return false}
	run_ok(t, s, SEED_OPS)
	run_ok(t, s, `{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["abcdef-one"],"dx":3,"dy":4}]}`)
	run_ok(t, s, `{"cmd":"undo"}`)
	return can_undo(s) && can_redo(s)
}

// Fails the n-th allocation (and all later ones) for n = 1, 2, ... until the call runs clean.
// Every failed run must report a non-Ok status and leave the session exactly as it was; the
// clean run must have the natural status. No allocation may leak.
sweep :: proc(
	t: ^testing.T,
	lr: ^cat.Load_Result,
	mode: Sweep_Mode,
	request: string,
	typed: bool,
	cmd: Command,
	want: Status,
	expect_faults := true,
	loc := #caller_location,
) {
	failures := 0
	for n in 1 ..< 2000 {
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

		s: Session
		if !seed_history(t, &s, lr, session_a) {
			testing.expect(t, false, "seed state", loc = loc)
			mem.tracking_allocator_destroy(&track)
			return
		}
		before := snap_take(&s)
		fault.count = 0
		fault.hit = false
		fault.fail_at = n

		status: Status
		if typed {
			res: Result
			execute(&s, cmd, &res, result_a, scratch_a)
			status = res.status
			result_destroy(&res)
		} else {
			jr: Json_Result
			execute_json(&s, request, &jr, result_a, scratch_a)
			status = jr.status
			testing.expect(t, status == .Ok || len(jr.bytes) == 0, "no partial bytes", loc = loc)
			json_result_destroy(&jr)
		}
		fault.fail_at = 0
		natural := !fault.hit
		if natural {
			testing.expect_value(t, status, want, loc)
		} else {
			failures += 1
			testing.expect(t, status != .Ok, "a clean result implies no injected fault", loc = loc)
			snap_same(t, &s, &before, loc)
			index_matches(t, &s, loc)
			// the seeded redo chain is still usable after the rejected call
			testing.expect(t, can_redo(&s) && can_undo(&s), "both stacks survive a failed call", loc = loc)
			// the same request now succeeds against the untouched session
			retry: Status
			if typed {
				res: Result
				execute(&s, cmd, &res, plain, plain)
				retry = res.status
				result_destroy(&res)
			} else {
				jr: Json_Result
				execute_json(&s, request, &jr, plain, plain)
				retry = jr.status
				json_result_destroy(&jr)
			}
			testing.expect_value(t, retry, want, loc)
		}
		if natural && want == .Ok {index_matches(t, &s, loc)}
		session_destroy(&s)
		snap_free(&before)
		testing.expect_value(t, len(track.allocation_map), 0, loc)
		testing.expect_value(t, len(track.bad_free_array), 0, loc)
		mem.tracking_allocator_destroy(&track)
		if natural {break}
	}
	if expect_faults {
		testing.expect(t, failures > 0, "at least one allocation was failed", loc = loc)
	} else {
		testing.expect_value(t, failures, 0, loc)
	}
}

@(test)
fault_sweep_mutations :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	apply := `{"cmd":"apply_ops","ops":[
		{"op":"add_element","id":"new-element","ref":"n","shape":"rect","x":5,"y":5,"labels":{"a":"b"}},
		{"op":"add_connector","id":"new-conn","from":{"el":"n","port":"p"},"to":{"el":"abcdef-two","port":"p"}},
		{"op":"move_elements","ids":["abcdef-one"],"dx":1,"dy":1}
	]}`
	reducer_error := `{"cmd":"apply_ops","ops":[
		{"op":"move_elements","ids":["abcdef-one"],"dx":10,"dy":20},
		{"op":"add_connector","from":{"pt":[0,0]},"to":{"el":"abcdef-one","port":"missing"}}
	]}`
	for mode in Sweep_Mode {
		sweep(t, &lr, mode, apply, false, nil, .Ok)
		sweep(t, &lr, mode, reducer_error, false, nil, .Command_Error)
		sweep(t, &lr, mode, `{"cmd":"undo"}`, false, nil, .Ok)
		sweep(t, &lr, mode, `{"cmd":"redo"}`, false, nil, .Ok)
		// camera commands never allocate from the session allocator: no fault can be injected
		camera_faults := mode != .Session
		sweep(t, &lr, mode, `{"cmd":"set_camera","panX":1,"panY":2,"zoom":3}`, false, nil, .Ok, camera_faults)
		sweep(t, &lr, mode, `{"cmd":"zoom_at","screenX":1,"screenY":2,"zoom":3}`, false, nil, .Ok, camera_faults)
		sweep(t, &lr, mode, `{"cmd":"fit_to_content","viewportW":800,"viewportH":600}`, false, nil, .Ok, camera_faults)
	}
}

@(test)
fault_sweep_queries_and_decoding :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	requests := []string {
		`{"cmd":"list_shapes"}`,
		`{"cmd":"scene_outline"}`,
		`{"cmd":"scene_outline","ids":"full"}`,
		`{"cmd":"get_element","id":"abcdef-one"}`,
		`{"cmd":"get_element","id":"connector-1"}`,
		`{"cmd":"export_svg"}`,
		`{"cmd":"export_jsonl"}`,
	}
	for r in requests {
		sweep(t, &lr, .Call, r, false, nil, .Ok)
	}
	sweep(t, &lr, .Call, `{"cmd":"get_element","id":"abcdef"}`, false, nil, .Command_Error)
	sweep(t, &lr, .Call, `{"cmd":"apply_ops","ops":[{"op":"add_element","shape":"rect","x":1}]}`, false, nil, .Command_Error)
	sweep(t, &lr, .Call, `{"cmd":"nonsense"}`, false, nil, .Command_Error)
	sweep(t, &lr, .Call, "{\n\"cmd\":\n}", false, nil, .Command_Error)
	typed := []Command{Cmd_List_Shapes{}, Cmd_Scene_Outline{}, Cmd_Get_Element{id = "abcdef-one"}, Cmd_Export_Svg{}, Cmd_Export_Jsonl{}, Cmd_Get_Element{id = "abcdef"}}
	for c in typed {
		_, is_bad := c.(Cmd_Get_Element)
		want := Status.Ok
		if g, ok := c.(Cmd_Get_Element); is_bad && ok && g.id == "abcdef" {want = .Command_Error}
		sweep(t, &lr, .Call, "", true, c, want)
	}
}

@(test)
fault_sweep_wire_encoding_and_reload :: proc(t: ^testing.T) {
	// encode/decode of the eleven ops under allocation failure
	request := strings.concatenate([]string{`{"cmd":"apply_ops","ops":`, ELEVEN_OPS, `}`}, context.temp_allocator)
	clean_count := 0
	for n in 1 ..< 4000 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fault := Fault {
			backing = mem.tracking_allocator(&track),
			fail_at = n,
		}
		fa := fault_allocator(&fault)
		dc: Decoded_Command
		decode_command(request, &dc, fa)
		ok := dc.status == .Ok
		if ok {
			w: Wire
			encode_command(dc.command, &w, fa, fa)
			ok = w.status == .Ok
			testing.expect(t, ok || len(w.bytes) == 0, "no partial wire bytes")
			wire_destroy(&w)
		}
		testing.expect_value(t, ok, !fault.hit)
		decoded_destroy(&dc)
		fault.fail_at = 0
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
		if !fault.hit {
			clean_count += 1
			break
		}
	}
	testing.expect_value(t, clean_count, 1)

	// catalog replacement under failure: the old catalog and every stack stay
	lr1, lr2: cat.Load_Result
	testing.expect(t, load_catalog(&lr1, true, context.allocator), "catalog 1")
	defer cat.load_result_destroy(&lr1)
	testing.expect(t, load_catalog(&lr2, false, context.allocator), "catalog 2")
	defer cat.load_result_destroy(&lr2)
	for mode in ([]Sweep_Mode{.Call, .Session}) {
		reload_clean := false
		for n in 1 ..< 2000 {
			track: mem.Tracking_Allocator
			mem.tracking_allocator_init(&track, context.allocator)
			fault := Fault {
				backing = mem.tracking_allocator(&track),
			}
			fa := fault_allocator(&fault)
			plain := mem.tracking_allocator(&track)
			s: Session
			testing.expect(t, seed_history(t, &s, &lr1, plain if mode == .Call else fa), "seed")
			before := snap_take(&s)
			fault.count = 0
			fault.hit = false
			fault.fail_at = n
			rr: Reload_Result
			replace_catalog(&s, &lr2.catalog, &rr, fa if mode == .Call else plain)
			fault.fail_at = 0
			if fault.hit {
				testing.expect(t, rr.status != .Ok, "reload fails when an allocation fails")
				snap_same(t, &s, &before)
				testing.expect(t, len(rr.warnings) == 0, "no partial warnings")
			} else {
				testing.expect_value(t, rr.status, Status.Ok)
				testing.expect(t, s.catalog == &lr2.catalog, "catalog replaced")
				testing.expect(t, can_undo(&s) && can_redo(&s), "stacks kept")
				index_matches(t, &s)
				reload_clean = true
			}
			reload_result_destroy(&rr)
			session_destroy(&s)
			snap_free(&before)
			testing.expect_value(t, len(track.allocation_map), 0)
			testing.expect_value(t, len(track.bad_free_array), 0)
			mem.tracking_allocator_destroy(&track)
			if reload_clean {break}
		}
		testing.expect(t, reload_clean, "reload eventually runs clean")
	}
}

@(test)
session_construction_faults :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	text := "{\"k\":\"doc\",\"v\":1,\"id\":\"d\",\"title\":\"T\"}\n" +
		"{\"k\":\"el\",\"id\":\"e1\",\"shape\":\"rect\",\"x\":0,\"y\":0,\"w\":10,\"h\":10,\"z\":\"a\"}\n" +
		"{\"k\":\"conn\",\"id\":\"c1\",\"from\":{\"el\":\"e1\",\"port\":\"p\"},\"to\":{\"pt\":[5,5]},\"z\":\"b\"}\n"
	for n in 1 ..< 3000 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fault := Fault {
			backing = mem.tracking_allocator(&track),
			fail_at = n,
		}
		fa := fault_allocator(&fault)
		s: Session
		diag: io.Jsonl_Error
		st := from_jsonl(&s, text, &lr.catalog, fa, &diag)
		io.err_destroy(&diag)
		fault.fail_at = 0
		if fault.hit {
			testing.expect(t, st != .Ok, "construction fails when an allocation fails")
			testing.expect(t, !s.live, "failed construction leaves a zero session")
		} else {
			testing.expect_value(t, st, Status.Ok)
			index_matches(t, &s)
		}
		session_destroy(&s)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
		if !fault.hit {return}
	}
	testing.expect(t, false, "construction never ran clean")
}
