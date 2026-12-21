// lean_oracle_test.odin: the two non-oracle tests of crates/emaki-diagram-core/tests/lean_oracle.rs
// (reducer_atomic_error_index_and_prefix and reducer_stale_port_detach_and_history), including
// the cases that the earlier ports left out. The 260-scenario Lean oracle family is
// oracle_scenarios in reducer_test.odin.
#+test
package emaki_diagram_edit

import dg "../diagram"
import "core:testing"

@(test)
atomic_error_after_two_adds_keeps_history_and_resolves_prefixes :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	ops := []Reducer_Op {
		Add_Element{id = "abcdef-one", shape = "rect", x = 0, y = 0},
		Add_Element{id = "abcdef-two", shape = "rect", x = 0, y = 0},
		Add_Connector{id = "c", from = Free_Ep{pt = {0, 0}}, to = Attached_Ep{el = "abcdef-one", port = "missing"}},
	}
	before := capture(&s)
	defer doc_destroy(&before)
	gen := generation(&s)
	res := run(&s, ops)
	testing.expect(t, !res.ok && res.failure == .Reducer, "reducer failure")
	testing.expect_value(t, res.error.code, Error_Code.Invalid_Port)
	idx, has_idx := res.error.op_index.?
	testing.expect(t, has_idx && idx == 2, "the third operation fails")
	field, has_field := res.error.field.?
	testing.expect(t, has_field && field == "to.port", "field names the port")
	batch_result_destroy(&res)
	testing.expect(t, doc_equal(&s.current.doc, &before.doc), "both adds rolled back")
	testing.expect_value(t, s.undo_len, 0)
	testing.expect_value(t, s.redo_len, 0)
	testing.expect_value(t, generation(&s), gen)

	ok := run(&s, ops[:2])
	testing.expect(t, ok.ok, "the first two operations alone apply")
	batch_result_destroy(&ok)
	check :: proc(t: ^testing.T, s: ^Session, q: string, status: Resolve_Status, want: string, loc := #caller_location) {
		r: Lookup_Result
		resolve_id(s, q, &r, context.allocator)
		defer lookup_destroy(&r)
		testing.expect_value(t, r.status, status, loc)
		if status == .Found {testing.expect_value(t, r.id, want, loc)}
	}
	check(t, &s, "abcdef-o", .Found, "abcdef-one")
	check(t, &s, "abcde", .Not_Found, "") // five bytes is below the six byte prefix floor
	r: Lookup_Result
	resolve_id(&s, "abcdef", &r, context.allocator)
	defer lookup_destroy(&r)
	testing.expect_value(t, r.status, Resolve_Status.Ambiguous)
	testing.expect_value(t, len(r.candidates), 2)
	if len(r.candidates) == 2 {
		testing.expect_value(t, r.candidates[0], "abcdef-one")
		testing.expect_value(t, r.candidates[1], "abcdef-two")
	}
}

@(test)
stale_port_survives_missing_shape_and_detaches_to_the_centre :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	setup := run(
		&s,
		[]Reducer_Op {
			Add_Element{id = "1", shape = "box", x = 10, y = 20},
			Add_Connector{id = "2", from = Attached_Ep{el = "1", port = "r"}, to = Free_Ep{pt = {0, 0}}},
		},
	)
	defer batch_result_destroy(&setup)
	testing.expect(t, setup.ok, "setup")

	bare: Fixture
	fixture_init(&bare, false)
	empty := dg.Shape_Catalog{}
	same_shape := []Reducer_Op{Update_Element{id = "1", shape = "box"}}

	rep: Catalog_Result
	replace_catalog(&s, &bare.catalog, &rep, context.allocator)
	catalog_result_destroy(&rep)
	r1 := run(&s, same_shape)
	testing.expect(t, r1.ok, "same shape update with ports gone")
	batch_result_destroy(&r1)

	// A catalog without the shape at all. Re-stating the current shape needs no lookup.
	replace_catalog(&s, &empty, &rep, context.allocator)
	testing.expect_value(t, rep.status, Status.Ok)
	catalog_result_destroy(&rep)
	r2 := run(&s, same_shape)
	testing.expect(t, r2.ok, "same shape update with the shape gone")
	batch_result_destroy(&r2)
	// Naming a different shape that the catalog lacks fails with the invalid shape code at the index.
	r3 := run(&s, []Reducer_Op{Update_Element{id = "1", shape = "rect"}})
	testing.expect(t, !r3.ok, "unknown new shape is rejected")
	testing.expect_value(t, r3.error.code, Error_Code.Invalid_Shape)
	i3, has3 := r3.error.op_index.?
	testing.expect(t, has3 && i3 == 0, "index zero")
	batch_result_destroy(&r3)

	replace_catalog(&s, &bare.catalog, &rep, context.allocator)
	catalog_result_destroy(&rep)
	undo_before := s.undo_len
	det := run(&s, []Reducer_Op{Delete_Elements{ids = []string{"1"}, mode = .Detach}})
	testing.expect(t, det.ok, "detach with a stale port")
	batch_result_destroy(&det)
	testing.expect_value(t, s.undo_len, undo_before + 1)
	free_ep, is_free := s.current.doc.connectors[0].from.(Free_Ep)
	testing.expect(t, is_free && free_ep.pt == [2]f64{60, 70}, "free endpoint at the element centre")
	testing.expect(t, undo(&s).changed, "undo")
	_, attached := s.current.doc.connectors[0].from.(Attached_Ep)
	testing.expect(t, attached, "undo restores the attachment")
	testing.expect(t, redo(&s).changed, "redo")
	redone, is_free2 := s.current.doc.connectors[0].from.(Free_Ep)
	testing.expect(t, is_free2 && redone.pt == [2]f64{60, 70}, "redo keeps the detached point")
}
