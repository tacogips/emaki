// compat_more_test.odin: adjustment, element, history label slot, pre-session and allocation
// failure checks for catalog_validate / catalog_validate_doc, and region_reset.
#+test
package emaki_diagram_edit

import dg "../diagram"
import "core:mem"
import "core:testing"

@(private = "file")
linked :: proc(s: ^Session, f: ^Fixture, a := context.allocator) -> bool {
	if !make_session(s, f, a) {return false}
	res := run(
		s,
		[]Reducer_Op {
			Add_Element{id = "a", shape = "rect", x = 0, y = 0},
			Add_Element{id = "b", shape = "box", x = 300, y = 0},
			Add_Connector{id = "c", from = Attached_Ep{el = "a", port = "r"}, to = Attached_Ep{el = "b", port = "l"}},
		},
	)
	ok := res.ok
	batch_result_destroy(&res)
	return ok
}

@(test)
stored_adjustments_must_be_declared_by_the_shape :: proc(t: ^testing.T) {
	f, g: Fixture
	fixture_init(&f, true)
	fixture_init(&g, true)
	s: Session
	testing.expect(t, make_session(&s, &f, context.allocator), "session")
	defer session_destroy(&s)
	res := run(&s, []Reducer_Op{Add_Element{id = "a", shape = "rect", x = 0, y = 0, adj = []dg.Adj_Entry{{name = "adj", value = 5}}}})
	testing.expect(t, res.ok, "element with an adjustment")
	batch_result_destroy(&res)
	rep: Compat_Report

	testing.expect(t, !catalog_validate(&s, &g.catalog, &rep), "the candidate declares no adjustments")
	testing.expect_value(t, rep.code, Compat_Code.Missing_Adjustment)
	testing.expect_value(t, rep.id, "a")
	testing.expect(t, compat_is_semantic(rep.code))

	avs := [1]dg.Adjust_Value{{name = "adj"}}
	g.shapes[0].av_lst = avs[:]
	testing.expect(t, catalog_validate(&s, &g.catalog, &rep), "declared again")
}

@(test)
dangling_attached_endpoint_is_a_missing_element :: proc(t: ^testing.T) {
	f, g: Fixture
	fixture_init(&f, true)
	fixture_init(&g, true)
	s: Session
	testing.expect(t, linked(&s, &f), "session")
	defer session_destroy(&s)
	rep: Compat_Report
	// The editor never produces a dangling attachment; corrupt the projection to reach the guard.
	conn := &s.current.geo.connectors[0]
	saved := conn.to
	conn.to = dg.Attached_Endpoint {
		el   = "ghost",
		port = "l",
	}
	testing.expect(t, !catalog_validate(&s, &g.catalog, &rep))
	testing.expect_value(t, rep.code, Compat_Code.Missing_Element)
	testing.expect_value(t, rep.id, "c")
	testing.expect(t, compat_is_semantic(rep.code))
	conn.to = saved
	testing.expect(t, catalog_validate(&s, &g.catalog, &rep))
	// Stale_Port is the routing fallback behind the checks above (resolve_endpoint warns only for
	// what the lookups already refuse), so it is a defensive branch; it stays semantic.
	testing.expect(t, compat_is_semantic(.Stale_Port))
	testing.expect(t, !compat_is_semantic(.Allocation))
	testing.expect(t, !compat_is_semantic(.Geometry))
}

@(test)
label_slots_are_checked_in_undo_and_redo_revisions :: proc(t: ^testing.T) {
	f: Fixture
	fixture_init(&f, true)
	s: Session
	testing.expect(t, make_session(&s, &f, context.allocator), "session")
	defer session_destroy(&s)
	res := run(&s, []Reducer_Op{Add_Element{id = "a", shape = "rect", x = 0, y = 0, labels = []Label_Entry{{key = "main", value = "hi"}}}})
	testing.expect(t, res.ok, "labelled element")
	batch_result_destroy(&res)
	res = run(&s, []Reducer_Op{Update_Element{id = "a", labels = []Label_Entry{}}})
	testing.expect(t, res.ok, "labels cleared")
	batch_result_destroy(&res)

	rect := dg.Text_Rect_Def {
		l = dg.coord_lit(0),
		t = dg.coord_lit(0),
		r = dg.coord_var("r"),
		b = dg.coord_var("b"),
	}
	rep: Compat_Report
	g: Fixture
	fixture_init(&g, true) // no slots, no text rectangle: only the undo revision has a label
	testing.expect(t, !catalog_validate(&s, &g.catalog, &rep))
	testing.expect_value(t, rep.code, Compat_Code.Bad_Label)
	testing.expect_value(t, rep.stack, Compat_Stack.Undo)
	testing.expect_value(t, rep.depth, 0)

	g.shapes[0].text_rect = rect
	testing.expect(t, catalog_validate(&s, &g.catalog, &rep))

	_ = undo(&s) // the labelled revision is current
	fixture_init(&g, true)
	testing.expect(t, !catalog_validate(&s, &g.catalog, &rep))
	testing.expect_value(t, rep.stack, Compat_Stack.Current)
	_ = undo(&s) // the labelled revision now sits in redo behind the empty-label one
	testing.expect(t, !catalog_validate(&s, &g.catalog, &rep))
	testing.expect_value(t, rep.stack, Compat_Stack.Redo)
}

@(test)
document_validation_before_a_session_exists :: proc(t: ^testing.T) {
	f, g: Fixture
	fixture_init(&f, true)
	fixture_init(&g, true)
	s: Session
	testing.expect(t, linked(&s, &f), "session")
	defer session_destroy(&s)
	rep: Compat_Report
	doc := &s.current.doc
	testing.expect(t, catalog_validate_doc(doc, &g.catalog, context.allocator, &rep))
	testing.expect(t, !catalog_validate_doc(doc, nil, context.allocator, &rep))
	g.shapes[0].ports = g.ports[1:3]
	testing.expect(t, !catalog_validate_doc(doc, &g.catalog, context.allocator, &rep))
	testing.expect_value(t, rep.code, Compat_Code.Missing_Port)
	testing.expect_value(t, rep.stack, Compat_Stack.Current)
	testing.expect_value(t, rep.id, "") // the projection it would borrow from is already freed
	rep2: Compat_Report
	testing.expect(t, !catalog_validate(&s, &g.catalog, &rep2))
	testing.expect_value(t, rep2.code, rep.code)
	fixture_init(&g, true)
	g.catalog.shapes = g.shapes[:1]
	testing.expect(t, !catalog_validate_doc(doc, &g.catalog, context.allocator, &rep))
	testing.expect_value(t, rep.code, Compat_Code.Missing_Shape)
}

@(test)
validation_allocation_failures_report_allocation_and_leak_nothing :: proc(t: ^testing.T) {
	f: Fixture
	fixture_init(&f, true)
	completed := false
	failures := 0
	for n in 1 ..< 4000 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fault := Fault {
			backing = mem.tracking_allocator(&track),
		}
		fa := fault_allocator(&fault)
		s: Session
		testing.expect(t, linked(&s, &f, fa), "session")
		fault.count = 0
		fault.hit = false
		fault.fail_at = n
		rep: Compat_Report
		ok := catalog_validate(&s, &f.catalog, &rep)
		fault.fail_at = 0
		if ok {
			testing.expect(t, !fault.hit)
			completed = true
		} else {
			failures += 1
			testing.expect_value(t, rep.code, Compat_Code.Allocation)
			testing.expect(t, catalog_validate(&s, &f.catalog, &rep), "the retry succeeds")
		}
		session_destroy(&s)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
		if completed {break}
	}
	testing.expect(t, completed && failures > 0, "swept from the first failure to a clean pass")
}

@(test)
region_reset_keeps_one_zeroed_chunk :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	reg: Region
	region_init(&reg, mem.tracking_allocator(&track), 128)
	for _ in 0 ..< 3 {
		for _ in 0 ..< 40 {
			p, ok := region_take(&reg, 24, 8)
			testing.expect(t, ok)
			bytes := mem.byte_slice(p, 24)
			for b in bytes {
				testing.expect(t, b == 0, "zeroed after reset")
			}
			for k in 0 ..< len(bytes) {
				bytes[k] = 0xAB
			}
		}
		testing.expect(t, reg.chunks > 1)
		region_reset(&reg)
		testing.expect_value(t, reg.chunks, 1)
		testing.expect_value(t, len(track.allocation_map), 1)
	}
	empty: Region
	region_reset(&empty)
	region_free(&reg)
	testing.expect_value(t, len(track.allocation_map), 0)
}
