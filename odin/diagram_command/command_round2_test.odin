#+test
// command_round2_test.odin: round-2 regressions. Wire parity of nested optional fields, exact
// reply bytes, split result/scratch allocator faults and the ITF replay correspondence helpers.
package emaki_diagram_command

import cat "../diagram_catalog"
import edit "../diagram_edit"
import "core:mem"
import "core:strings"
import "core:testing"

// set_scene_meta routing follows the nested model skip rule: an absent avoid is omitted, a
// present one is written, and decode(encode(x)) is stable in both cases.
@(test)
scene_routing_avoid_is_skipped_when_absent :: proc(t: ^testing.T) {
	absent := `{"cmd":"apply_ops","ops":[{"op":"set_scene_meta","scene":"main","routing":{"routing":"orthogonal"}}]}`
	present := `{"cmd":"apply_ops","ops":[{"op":"set_scene_meta","scene":"main","routing":{"routing":"orthogonal","avoid":false}}]}`
	for text, i in ([]string{absent, present}) {
		dc: Decoded_Command
		decode_command(text, &dc, context.allocator)
		defer decoded_destroy(&dc)
		testing.expect_value(t, dc.status, Status.Ok)
		w: Wire
		encode_command(dc.command, &w, context.allocator)
		defer wire_destroy(&w)
		testing.expect_value(t, w.status, Status.Ok)
		out := string(w.bytes)
		testing.expect(t, strings.contains(out, `"routing":"orthogonal"`), "routing written")
		if i == 0 {
			testing.expect(t, !strings.contains(out, `"avoid"`), "absent avoid is not serialized")
		} else {
			testing.expect(t, strings.contains(out, `"avoid":false`), "present avoid is serialized")
		}
		dc2: Decoded_Command
		decode_command(out, &dc2, context.allocator)
		defer decoded_destroy(&dc2)
		testing.expect_value(t, dc2.status, Status.Ok)
		w2: Wire
		encode_command(dc2.command, &w2, context.allocator)
		defer wire_destroy(&w2)
		testing.expect_value(t, string(w2.bytes), out)
	}
	// an absent ref is explicit null in add_element
	dc: Decoded_Command
	decode_command(`{"cmd":"apply_ops","ops":[{"op":"add_element","id":"x","shape":"rect","x":0,"y":0}]}`, &dc, context.allocator)
	defer decoded_destroy(&dc)
	w: Wire
	encode_command(dc.command, &w, context.allocator)
	defer wire_destroy(&w)
	testing.expect(t, strings.contains(string(w.bytes), `"ref":null`), "absent ref is null")
}

// Exact reply bytes of every mutating reply kind, in canonical (sorted) key order.
@(test)
exact_wire_replies :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	s: Session
	testing.expect(t, make_session(&s, &lr, context.allocator), "session")
	defer session_destroy(&s)

	testing.expect_value(
		t,
		run_ok(t, &s, SEED_OPS),
		`{"canRedo":false,"canUndo":true,"created":[["a","abcdef-one"],["b","abcdef-two"],[null,"connector-1"]],"touched":3}`,
	)
	testing.expect_value(t, run_ok(t, &s, `{"cmd":"undo"}`), `{"canRedo":true,"canUndo":false,"changed":true}`)
	testing.expect_value(t, run_ok(t, &s, `{"cmd":"undo"}`), `{"canRedo":true,"canUndo":false,"changed":false}`)
	testing.expect_value(t, run_ok(t, &s, `{"cmd":"redo"}`), `{"canRedo":false,"canUndo":true,"changed":true}`)
	testing.expect_value(t, run_ok(t, &s, `{"cmd":"redo"}`), `{"canRedo":false,"canUndo":true,"changed":false}`)
	testing.expect_value(t, run_ok(t, &s, `{"cmd":"apply_ops","ops":[]}`), `{"canRedo":false,"canUndo":true,"created":[],"touched":0}`)
	testing.expect_value(t, run_ok(t, &s, `{"cmd":"set_camera","panX":3,"panY":4,"zoom":2}`), `{"panX":3.0,"panY":4.0,"zoom":2.0}`)
	testing.expect_value(t, run_ok(t, &s, `{"cmd":"list_shapes","namespace":"nowhere"}`), `{"shapes":[]}`)

	// the structured error of a rejected batch, serialized through encode_error
	bad := `{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["abcdef-one"],"dx":1,"dy":1},{"op":"add_connector","from":{"pt":[0,0]},"to":{"el":"abcdef-one","port":"missing"}}]}`
	jr: Json_Result
	execute_json(&s, bad, &jr, context.allocator)
	defer json_result_destroy(&jr)
	testing.expect_value(t, jr.status, Status.Command_Error)
	testing.expect_value(t, len(jr.bytes), 0)
	w: Wire
	encode_error(jr.error, &w, context.allocator)
	defer wire_destroy(&w)
	testing.expect_value(t, w.status, Status.Ok)
	testing.expect(t, strings.has_prefix(string(w.bytes), `{"candidates":[],"code":"invalid_port","field":"to.port","message":`), "error reply prefix")
	testing.expect(t, strings.has_suffix(string(w.bytes), `,"op_index":1}`), "op index")
}

Encode_Which :: enum {
	Response_Applied,
	Response_Outline,
	Response_Shapes,
	Error,
	Wire_Command,
}

// encode_response, encode_error, encode_command and session_init under split result/scratch
// faults: every failure reports non-Ok with no partial bytes, and nothing leaks.
@(test)
fault_sweep_encoders_and_session_init :: proc(t: ^testing.T) {
	resp_applied := Response(Applied{created = []edit.Created{{ref_name = "a", id = "abcdef-one"}, {id = "c"}}, touched = 2, can_undo = true})
	resp_outline := Response(Outline{text = "document d \"T\"\n", element_count = 1, connector_count = 2})
	resp_shapes := Response(
		Shapes{shapes = []Shape_Summary{{id = "rect", name = "Rectangle", category = "basic", default_size = {100, 100}, ports = []Port_Summary{{id = "p"}}}}},
	)
	err := Command_Error {
		code       = .Ambiguous_Id,
		op_index   = 2,
		field      = "id",
		message    = "could not resolve ID: abcdef",
		candidates = []string{"abcdef-one", "abcdef-two"},
	}
	wire_cmd := Command(
		Cmd_Apply_Ops{ops = []edit.Reducer_Op{edit.Add_Element{id = "x", shape = "rect"}, edit.Set_Scene_Meta{scene = "main", routing = edit.Scene_Routing{routing = .Orthogonal}}}},
	)

	for which in Encode_Which {
		for split in 0 ..< 3 { // 0: both fail, 1: result only, 2: scratch only
			clean := false
			for n in 1 ..< 400 {
				track: mem.Tracking_Allocator
				mem.tracking_allocator_init(&track, context.allocator)
				fault := Fault {
					backing = mem.tracking_allocator(&track),
					fail_at = n,
				}
				fa := fault_allocator(&fault)
				plain := mem.tracking_allocator(&track)
				result_a := fa if split != 2 else plain
				scratch_a := fa if split != 1 else plain
				w: Wire
				switch which {
				case .Response_Applied:
					encode_response(&resp_applied, &w, result_a, scratch_a)
				case .Response_Outline:
					encode_response(&resp_outline, &w, result_a, scratch_a)
				case .Response_Shapes:
					encode_response(&resp_shapes, &w, result_a, scratch_a)
				case .Error:
					encode_error(err, &w, result_a, scratch_a)
				case .Wire_Command:
					encode_command(wire_cmd, &w, result_a, scratch_a)
				}
				fault.fail_at = 0
				if fault.hit {
					testing.expect(t, w.status != .Ok && len(w.bytes) == 0, "a failed encode returns no bytes")
				} else {
					testing.expect_value(t, w.status, Status.Ok)
					testing.expect(t, len(w.bytes) > 0, "bytes on success")
					clean = true
				}
				wire_destroy(&w)
				testing.expect_value(t, len(track.allocation_map), 0)
				testing.expect_value(t, len(track.bad_free_array), 0)
				mem.tracking_allocator_destroy(&track)
				if clean {break}
			}
			testing.expect(t, clean, "encode eventually runs clean")
		}
	}

	// session_init: the deep copy and the initial scene fail without leaving a live session
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	o: edit.Owned_Doc
	testing.expect(t, edit.doc_new(&o, "doc", "Example", context.allocator), "doc")
	defer edit.doc_destroy(&o)
	init_clean := false
	for n in 1 ..< 400 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fault := Fault {
			backing = mem.tracking_allocator(&track),
			fail_at = n,
		}
		s: Session
		st := session_init(&s, &o.doc, &lr.catalog, fault_allocator(&fault))
		fault.fail_at = 0
		if fault.hit {
			testing.expect(t, st != .Ok && !s.live, "failed init leaves a zero session")
		} else {
			testing.expect_value(t, st, Status.Ok)
			index_matches(t, &s)
			init_clean = true
		}
		session_destroy(&s)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
		if init_clean {break}
	}
	testing.expect(t, init_clean, "session_init eventually runs clean")
}

// Result-only and scratch-only faults on the final byte copy with a redo chain pending: the
// published state must not change, and the pending redo must still apply afterwards.
@(test)
split_allocator_faults_keep_redo_usable :: proc(t: ^testing.T) {
	lr: cat.Load_Result
	testing.expect(t, load_catalog(&lr, true, context.allocator), "catalog")
	defer cat.load_result_destroy(&lr)
	apply := `{"cmd":"apply_ops","ops":[{"op":"add_element","id":"late-element","shape":"rect","x":9,"y":9}]}`
	for mode in ([]Sweep_Mode{.Result, .Scratch}) {
		ops := []edit.Reducer_Op{edit.Add_Element{id = "late-element", shape = "rect", x = 9, y = 9}}
		sweep(t, &lr, mode, "", true, Cmd_Apply_Ops{ops = ops}, .Ok)
		sweep(t, &lr, mode, apply, false, nil, .Ok)
		sweep(t, &lr, mode, `{"cmd":"undo"}`, false, nil, .Ok)
		sweep(t, &lr, mode, `{"cmd":"redo"}`, false, nil, .Ok)
		sweep(t, &lr, mode, `{"cmd":"export_svg"}`, false, nil, .Ok)
		sweep(t, &lr, mode, `{"cmd":"get_element","id":"abcdef"}`, false, nil, .Command_Error)
	}
	// Reject the final JSON result allocation, then consume the original redo step.
	s: Session
	testing.expect(t, seed_history(t, &s, &lr, context.allocator), "seed")
	defer session_destroy(&s)
	fault := Fault{backing = context.allocator, fail_at = 1}
	jr: Json_Result
	execute_json(&s, apply, &jr, fault_allocator(&fault), context.allocator)
	testing.expect(t, fault.hit && jr.status != .Ok && len(jr.bytes) == 0, "failed result copy")
	json_result_destroy(&jr)
	run_ok(t, &s, `{"cmd":"redo"}`)
	testing.expect_value(t, session_doc(&s).elements[0].x, 3.0)
}
