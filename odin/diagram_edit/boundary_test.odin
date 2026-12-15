// boundary_test.odin: independent differential, boundary, allocation and integration checks.
// They use only the public surface and expectations derived from design.md and reducer.rs,
// not values copied from the implementation. NOT YET COMPILED OR RUN (see tests.md).
#+test
package emaki_diagram_edit

import "core:math"
import "core:mem"
import "core:testing"

@(test)
move_counts_duplicate_ids_and_applies_each_occurrence :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	setup := run(&s, []Reducer_Op{Add_Element{id = "a", shape = "rect", x = 1.5, y = 2}})
	defer batch_result_destroy(&setup)
	testing.expect(t, setup.ok, "setup")

	res := run(&s, []Reducer_Op{Move_Elements{ids = []string{"a", "a", "a"}, dx = 0.25, dy = -1}})
	defer batch_result_destroy(&res)
	testing.expect(t, res.ok, "move")
	testing.expect_value(t, res.touched, 3)
	// Independent expectation: three occurrences add three offsets (all exactly representable).
	testing.expect_value(t, s.current.doc.elements[0].x, 2.25)
	testing.expect_value(t, s.current.doc.elements[0].y, -1.0)
	testing.expect_value(t, res.undo_depth, 2)
}

@(test)
invalid_size_rejected_atomically_with_op_index :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	bad := [?]f64{0, -1, math.nan_f64(), math.inf_f64(1), math.inf_f64(-1)}
	for w in bad {
		before := capture(&s)
		gen := generation(&s)
		res := run(
			&s,
			[]Reducer_Op{Add_Element{id = "ok", shape = "rect", x = 0, y = 0}, Add_Element{id = "bad", shape = "rect", x = 0, y = 0, w = w}},
		)
		testing.expect(t, !res.ok && res.failure == .Reducer, "reducer failure")
		testing.expect_value(t, res.error.code, Error_Code.Invalid_Geometry)
		idx, has := res.error.op_index.?
		testing.expect(t, has && idx == 1, "failing index is the second op")
		testing.expect(t, doc_equal(&s.current.doc, &before.doc), "prefix did not leak")
		testing.expect_value(t, generation(&s), gen)
		testing.expect_value(t, s.undo_len, 0)
		batch_result_destroy(&res)
		doc_destroy(&before)
	}
}

@(test)
ids_are_unique_across_kinds_and_generation_reuses_gaps :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	setup := run(
		&s,
		[]Reducer_Op {
			Add_Element{id = "shared", shape = "rect", x = 0, y = 0},
			Add_Element{id = "diagram-00000001", shape = "rect", x = 0, y = 0},
		},
	)
	defer batch_result_destroy(&setup)
	testing.expect(t, setup.ok, "setup")

	// A connector may not reuse an element's ID.
	dup := run(&s, []Reducer_Op{Add_Connector{id = "shared", from = Free_Ep{pt = {0, 0}}, to = Free_Ep{pt = {1, 1}}}})
	defer batch_result_destroy(&dup)
	testing.expect_value(t, dup.error.code, Error_Code.Duplicate_Id)

	// The generated ID skips the taken diagram-00000001 and takes the first gap.
	gen := run(&s, []Reducer_Op{Add_Element{shape = "rect", x = 0, y = 0}, Add_Element{shape = "rect", x = 0, y = 0}})
	defer batch_result_destroy(&gen)
	testing.expect(t, gen.ok && len(gen.created) == 2, "generated")
	testing.expect_value(t, gen.created[0].id, "diagram-00000002")
	testing.expect_value(t, gen.created[1].id, "diagram-00000003")
}

@(test)
empty_batch_preserves_redo_and_failure_preserves_redo :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	r1 := run(&s, []Reducer_Op{Add_Element{id = "a", shape = "rect", x = 0, y = 0}})
	defer batch_result_destroy(&r1)
	undo(&s)
	gen := generation(&s)

	empty := run(&s, nil)
	defer batch_result_destroy(&empty)
	testing.expect(t, empty.ok && empty.can_redo, "empty batch keeps redo")
	testing.expect_value(t, generation(&s), gen)

	fail := run(&s, []Reducer_Op{Delete_Style{id = "nope"}})
	defer batch_result_destroy(&fail)
	testing.expect(t, !fail.ok, "failure")
	testing.expect_value(t, s.redo_len, 1)
	testing.expect_value(t, generation(&s), gen)

	// A successful new branch discards redo.
	ok := run(&s, []Reducer_Op{Add_Element{id = "b", shape = "rect", x = 0, y = 0}})
	defer batch_result_destroy(&ok)
	testing.expect(t, ok.ok && !ok.can_redo, "branch clears redo")
}

// History transfers are pointer moves: no allocation may occur during undo, redo or clear.
@(test)
history_transfers_do_not_allocate :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	a := mem.tracking_allocator(&track)

	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	o: Owned_Doc
	testing.expect(t, doc_new(&o, "doc", "T", context.allocator), "doc")
	testing.expect_value(t, session_init(&s, &o.doc, &fx.catalog, a), Status.Ok)
	doc_destroy(&o)
	res: Batch_Result
	apply_batch(&s, []Reducer_Op{Add_Element{id = "a", shape = "rect", x = 0, y = 0}}, &res, context.allocator)
	batch_result_destroy(&res)

	before := track.total_allocation_count
	undo(&s)
	redo(&s)
	undo(&s)
	redo(&s)
	testing.expect_value(t, track.total_allocation_count, before)
	clear_history(&s)
	testing.expect_value(t, track.total_allocation_count, before)

	session_destroy(&s)
	testing.expect_value(t, len(track.allocation_map), 0)
}

// Integration: a detach after a move must land on the moved port's world point.
@(test)
detach_after_move_in_same_batch_uses_moved_geometry :: proc(t: ^testing.T) {
	fx: Fixture
	fixture_init(&fx, true)
	s: Session
	testing.expect(t, make_session(&s, &fx, context.allocator), "session")
	defer session_destroy(&s)
	res := run(
		&s,
		[]Reducer_Op {
			Add_Element{id = "a", shape = "rect", x = 0, y = 0},
			Add_Connector{id = "c", from = Attached_Ep{el = "a", port = "r"}, to = Free_Ep{pt = {500, 500}}},
			Move_Elements{ids = []string{"a"}, dx = 10, dy = 20},
			Delete_Elements{ids = []string{"a"}, mode = .Detach},
		},
	)
	defer batch_result_destroy(&res)
	testing.expect(t, res.ok, "batch")
	testing.expect_value(t, len(s.current.doc.elements), 0)
	testing.expect_value(t, len(s.current.doc.connectors), 1)
	// Port "r" of a 100x50 rect at (10,20) is (110,45).
	free, is_free := s.current.doc.connectors[0].from.(Free_Ep)
	testing.expect(t, is_free, "detached to a free endpoint")
	testing.expect_value(t, free.pt[0], 110.0)
	testing.expect_value(t, free.pt[1], 45.0)
	after, still := s.current.doc.connectors[0].to.(Free_Ep)
	testing.expect(t, still && after.pt[0] == 500, "other end untouched")
}
