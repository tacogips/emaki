#+build darwin
#+test
// shared_diff_test.odin: independent tests of execute_json_borrowed. They do not reuse the
// shared_test.odin rig: the borrowed side is compared against the owned execute_json path
// (differential), generation/pan boundaries are driven directly, and allocator balance is checked
// across replacement of the catalog by the host.
package emaki_diagram_command

import dg "../diagram"
import cat "../diagram_catalog"
import edit "../diagram_edit"
import "core:mem"
import "core:strings"
import "core:testing"

// Same request script on an owned Session and on a borrowed edit session built from the same
// (empty) document and catalog: every status, reply byte, error field, generation, history depth,
// document and camera must be identical after each step.
DIFF_SCRIPT :: [?]string {
	`{"cmd":"list_shapes"}`,
	`{"cmd":"scene_outline"}`,
	`{"cmd":"undo"}`, // unavailable history
	`{"cmd":"apply_ops","ops":[
		{"op":"add_element","id":"abcdef-one","ref":"a","shape":"rect","x":0,"y":0},
		{"op":"add_element","id":"abcdef-two","ref":"b","shape":"rect","x":300,"y":0},
		{"op":"add_connector","id":"connector-1","from":{"el":"a","port":"p"},"to":{"el":"b","port":"p"}}
	]}`,
	`{"cmd":"get_element","id":"connector-1"}`,
	`{"cmd":"fit_to_content","viewportW":800,"viewportH":600}`,
	`{"cmd":"zoom_at","screenX":30,"screenY":40,"zoom":1.5}`,
	`{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["abcdef-one"],"dx":7,"dy":9}]}`,
	`{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["abcdef-one"],"dx":1,"dy":1},{"op":"move_elements","ids":["nope"],"dx":1,"dy":1}]}`,
	`{"cmd":"undo"}`,
	`{"cmd":"fit_to_content","viewportW":640,"viewportH":480}`,
	`{"cmd":"redo"}`,
	`{"cmd":"redo"}`,
	`{"cmd":"set_camera","panX":12,"panY":-5,"zoom":2}`,
	`{"cmd":"export_jsonl"}`,
	`{"cmd":"export_svg"}`,
	`{"cmd":"apply_ops","ops":[{"op":"delete_elements","ids":["abcdef-two"]}]}`,
	`{"cmd":"fit_to_content","viewportW":800,"viewportH":600}`,
	`{"cmd":"scene_outline"}`,
	`{"cmd":"{not json"}`,
}

Diff_Outcome :: struct {
	status:   Status,
	text:     string, // reply bytes, temp allocator
	code:     Error_Code,
	op_index: int,
	message:  string,
}

diff_take :: proc(jr: ^Json_Result) -> Diff_Outcome {
	o := Diff_Outcome {
		status   = jr.status,
		op_index = -1,
	}
	#partial switch jr.status {
	case .Ok:
		o.text = strings.clone(string(jr.bytes), context.temp_allocator)
	case .Command_Error:
		o.code = jr.error.code
		if i, has := jr.error.op_index.?; has {o.op_index = i}
		o.message = strings.clone(jr.error.message, context.temp_allocator)
	}
	return o
}

@(test)
shared_differential_against_owned_path :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	if !testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog") {return}
	defer cat.load_result_destroy(&lr)

	owned: Session
	if !testing.expect(t, make_session(&owned, &lr, context.allocator), "owned session") {return}
	defer session_destroy(&owned)

	o: edit.Owned_Doc
	if !testing.expect(t, edit.doc_new(&o, "doc", "Example", context.allocator), "doc") {return}
	defer edit.doc_destroy(&o)
	ed: edit.Session
	if !testing.expect_value(t, edit.session_init(&ed, &o.doc, cat.view(&lr.catalog), context.allocator), edit.Status.Ok) {return}
	defer edit.session_destroy(&ed)
	cam := dg.camera_default()

	script := DIFF_SCRIPT
	for req, i in script {
		jo: Json_Result
		execute_json(&owned, req, &jo, context.allocator)
		a := diff_take(&jo)
		json_result_destroy(&jo)

		jb: Json_Result
		execute_json_borrowed(&ed, &cam, &lr.catalog, req, &jb, context.allocator)
		b := diff_take(&jb)
		json_result_destroy(&jb)

		testing.expectf(t, a.status == b.status, "step %d: status %v vs %v", i, a.status, b.status)
		testing.expectf(t, a.text == b.text, "step %d: reply differs\n owned:    %s\n borrowed: %s", i, a.text, b.text)
		testing.expectf(t, a.code == b.code && a.op_index == b.op_index && a.message == b.message, "step %d: error differs", i)
		testing.expectf(t, ed.generation == owned.ed.generation, "step %d: generation %d vs %d", i, ed.generation, owned.ed.generation)
		testing.expectf(t, ed.undo_len == owned.ed.undo_len && ed.redo_len == owned.ed.redo_len, "step %d: history depths", i)
		testing.expectf(t, edit.doc_equal(&ed.current.doc, &owned.ed.current.doc), "step %d: documents differ", i)
		testing.expectf(t, cam == owned.camera, "step %d: camera differs", i)
	}
}

@(test)
shared_generation_boundary :: proc(t: ^testing.T) {
	r: Sh_Rig
	if !sh_rig(t, &r, context.allocator, false) {return}
	defer sh_rig_destroy(&r)

	// max-1 still has a successor: the call lands exactly on max, once
	r.ed.generation = max(u64) - 1
	sh_ok(t, &r, SH_MOVE_5)
	testing.expect_value(t, r.ed.generation, max(u64))
	sh_expect_pos(t, &r, 5, 0)

	// at max every history-changing call is refused with the state untouched
	sn := sh_snap_take(&r)
	defer sh_snap_free(&sn)
	for req in ([]string{SH_MOVE_5, `{"cmd":"undo"}`}) {
		st, _, _ := sh_call(&r, req)
		testing.expect(t, st != .Ok, "refused at max generation")
		sh_snap_same(t, &r, &sn)
	}
	// an empty batch and a read still succeed and keep g
	sh_ok(t, &r, `{"cmd":"apply_ops","ops":[]}`)
	sh_ok(t, &r, `{"cmd":"list_shapes"}`)
	testing.expect_value(t, r.ed.generation, max(u64))
}

@(test)
shared_extreme_pan_fit_and_zoom_are_stable :: proc(t: ^testing.T) {
	r: Sh_Rig
	if !sh_rig(t, &r, context.allocator, false) {return}
	defer sh_rig_destroy(&r)

	// extreme valid pan with a navigation call keeps the zoom in range and never touches history
	r.cam = dg.Diagram_Camera{max(i64), min(i64), dg.MAX_ZOOM}
	sn := sh_snap_take(&r)
	defer sh_snap_free(&sn)
	st, _, _ := sh_call(&r, `{"cmd":"zoom_at","screenX":0,"screenY":0,"zoom":1}`)
	testing.expect(t, st != .Invalid_Input, "extreme pan with a valid zoom is a valid binding")
	testing.expect(t, r.cam.zoom >= dg.MIN_ZOOM && r.cam.zoom <= dg.MAX_ZOOM, "zoom stays in range")
	testing.expect_value(t, r.ed.generation, sn.gen)
	testing.expect(t, r.ed.current == sn.current && r.ed.undo_top == sn.undo_top && r.ed.redo_top == sn.redo_top, "history untouched")

	// Positive zoom clamps, while an invalid zoom must leave the binding unchanged.
	r.cam = dg.camera_default()
	st, _, _ = sh_call(&r, `{"cmd":"set_camera","panX":0,"panY":0,"zoom":1e12}`)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, r.cam.zoom, dg.MAX_ZOOM)
	before := r.cam
	st, _, _ = sh_call(&r, `{"cmd":"set_camera","panX":12,"panY":34,"zoom":0}`)
	testing.expect_value(t, st, Status.Command_Error)
	testing.expect(t, r.cam == before, "failed camera call keeps the camera")
}

@(test)
shared_allocator_balance_and_catalog_replacement :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	plain := mem.tracking_allocator(&track)

	r: Sh_Rig
	if !sh_rig(t, &r, plain, false) {return}
	destroyed := false
	defer if !destroyed {sh_rig_destroy(&r)}

	// every call that does not publish a revision returns the session allocator to its entry level
	live := len(track.allocation_map)
	for req in ([]string{`{"cmd":"list_shapes"}`, `{"cmd":"scene_outline"}`, `{"cmd":"get_element","id":"element-one"}`, `{"cmd":"get_element","id":"nope"}`, `{"cmd":"set_camera","panX":1,"panY":1,"zoom":1}`, `{"cmd":"fit_to_content","viewportW":800,"viewportH":600}`, `{"cmd":"undo"}`, `{"cmd":"export_jsonl"}`}) {
		sh_call_with(&r, req, plain, plain)
		testing.expect_value(t, len(track.allocation_map), live)
	}
	testing.expect_value(t, len(track.bad_free_array), 0)

	// repeated publishing calls grow the allocator by retained revisions only: after undoing
	// everything and redoing, no entry scene or temporary session may remain
	for _ in 0 ..< 3 {
		sh_ok(t, &r, SH_MOVE_5)
	}
	after_apply := len(track.allocation_map)
	for _ in 0 ..< 3 {
		sh_ok(t, &r, `{"cmd":"undo"}`)
	}
	for _ in 0 ..< 3 {
		sh_ok(t, &r, `{"cmd":"redo"}`)
	}
	testing.expect_value(t, len(track.allocation_map), after_apply)

	// the host swaps the catalog: the old binding is refused, the new one is accepted
	other: cat.Load_Result
	testing.expect(t, cat.load_builtin(&other, context.allocator), "second catalog")
	defer cat.load_result_destroy(&other)
	rr: edit.Catalog_Result
	edit.replace_catalog(&r.ed, cat.view(&other.catalog), &rr, context.allocator)
	testing.expect_value(t, rr.status, edit.Status.Ok)
	edit.catalog_result_destroy(&rr)
	jr: Json_Result
	execute_json_borrowed(&r.ed, &r.cam, &r.lr.catalog, `{"cmd":"list_shapes"}`, &jr, plain, plain)
	testing.expect_value(t, jr.status, Status.Invalid_Input)
	json_result_destroy(&jr)
	jr = Json_Result{}
	execute_json_borrowed(&r.ed, &r.cam, &other.catalog, `{"cmd":"list_shapes"}`, &jr, plain, plain)
	testing.expect_value(t, jr.status, Status.Ok)
	json_result_destroy(&jr)
	// hand the session back to the rig's own catalog before either is released
	edit.replace_catalog(&r.ed, cat.view(&r.lr.catalog), &rr, context.allocator)
	testing.expect_value(t, rr.status, edit.Status.Ok)
	edit.catalog_result_destroy(&rr)
	jr = Json_Result{}
	execute_json_borrowed(&r.ed, &r.cam, &r.lr.catalog, `{"cmd":"list_shapes"}`, &jr, plain, plain)
	testing.expect_value(t, jr.status, Status.Ok)
	json_result_destroy(&jr)

	sh_rig_destroy(&r)
	destroyed = true
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
