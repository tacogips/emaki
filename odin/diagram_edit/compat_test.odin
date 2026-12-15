// compat_test.odin: catalog_validate over current, undo and redo revisions, the label slot rules
// and the stage / restore / commit token. Uses the Fixture of reducer_test.odin.
#+test
package emaki_diagram_edit

import dg "../diagram"
import "core:testing"

@(private = "file")
linked_session :: proc(s: ^Session, f: ^Fixture) -> bool {
	if !make_session(s, f, context.allocator) {return false}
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
equal_catalog_validates :: proc(t: ^testing.T) {
	f, g: Fixture
	fixture_init(&f, true)
	fixture_init(&g, true)
	s: Session
	testing.expect(t, linked_session(&s, &f), "session")
	defer session_destroy(&s)
	rep: Compat_Report
	testing.expect(t, catalog_validate(&s, &g.catalog, &rep))
	testing.expect_value(t, rep.code, Compat_Code.Ok)
	testing.expect(t, !catalog_validate(&s, nil, &rep))
}

@(test)
removed_port_and_removed_shape_are_semantic_conflicts :: proc(t: ^testing.T) {
	f, g: Fixture
	fixture_init(&f, true)
	fixture_init(&g, true)
	s: Session
	testing.expect(t, linked_session(&s, &f), "session")
	defer session_destroy(&s)
	rep: Compat_Report

	g.shapes[0].ports = g.ports[1:3] // "r" is gone from "rect"
	testing.expect(t, !catalog_validate(&s, &g.catalog, &rep))
	testing.expect_value(t, rep.code, Compat_Code.Missing_Port)
	testing.expect_value(t, rep.stack, Compat_Stack.Current)
	testing.expect_value(t, rep.id, "c")
	testing.expect(t, compat_is_semantic(rep.code))

	fixture_init(&g, true)
	g.catalog.shapes = g.shapes[:1] // "box" is gone
	testing.expect(t, !catalog_validate(&s, &g.catalog, &rep))
	testing.expect_value(t, rep.code, Compat_Code.Missing_Shape)
	testing.expect_value(t, rep.id, "b")

	// Unused shapes may disappear: a catalog with only the two shapes in use still validates.
	fixture_init(&g, true)
	testing.expect(t, catalog_validate(&s, &g.catalog, &rep))
}

@(test)
undo_and_redo_revisions_are_checked_too :: proc(t: ^testing.T) {
	f, g: Fixture
	fixture_init(&f, true)
	fixture_init(&g, true)
	s: Session
	testing.expect(t, linked_session(&s, &f), "session")
	defer session_destroy(&s)
	info := undo(&s)
	testing.expect(t, info.changed && info.can_redo)
	g.catalog.shapes = g.shapes[:1] // no "box"
	rep: Compat_Report
	// The current (empty) revision is fine; the redo revision uses "box".
	testing.expect(t, !catalog_validate(&s, &g.catalog, &rep))
	testing.expect_value(t, rep.code, Compat_Code.Missing_Shape)
	testing.expect_value(t, rep.stack, Compat_Stack.Redo)
	testing.expect_value(t, rep.depth, 0)
	// Redo, then undo stack holds the empty revision and the current one uses "box".
	_ = redo(&s)
	testing.expect(t, !catalog_validate(&s, &g.catalog, &rep))
	testing.expect_value(t, rep.stack, Compat_Stack.Current)
	// A failing check never mutates the session.
	testing.expect_value(t, s.undo_len, 1)
	testing.expect_value(t, s.redo_len, 0)
}

@(test)
label_keys_follow_slots_text_rectangle_or_nothing :: proc(t: ^testing.T) {
	f: Fixture
	fixture_init(&f, true)
	s: Session
	testing.expect(t, make_session(&s, &f, context.allocator), "session")
	defer session_destroy(&s)
	res := run(&s, []Reducer_Op{Add_Element{id = "a", shape = "rect", x = 0, y = 0, labels = []Label_Entry{{key = "main", value = "hi"}}}})
	testing.expect(t, res.ok, "labelled element")
	batch_result_destroy(&res)

	rect := dg.Text_Rect_Def {
		l = dg.coord_lit(0),
		t = dg.coord_lit(0),
		r = dg.coord_var("r"),
		b = dg.coord_var("b"),
	}
	slots_main := [1]dg.Label_Slot_Def{{id = "main", rect = rect}}
	slots_title := [1]dg.Label_Slot_Def{{id = "title", rect = rect}}
	rep: Compat_Report

	g: Fixture
	fixture_init(&g, true) // neither slots nor a text rectangle: any key is refused
	testing.expect(t, !catalog_validate(&s, &g.catalog, &rep))
	testing.expect_value(t, rep.code, Compat_Code.Bad_Label)
	testing.expect_value(t, rep.id, "a")

	fixture_init(&g, true) // a text rectangle alone accepts only "main"
	g.shapes[0].text_rect = rect
	testing.expect(t, catalog_validate(&s, &g.catalog, &rep))

	fixture_init(&g, true) // declared slots replace "main", even with a text rectangle
	g.shapes[0].text_rect = rect
	g.shapes[0].label_slots = slots_title[:]
	testing.expect(t, !catalog_validate(&s, &g.catalog, &rep))
	testing.expect_value(t, rep.code, Compat_Code.Bad_Label)

	fixture_init(&g, true) // "main" accepted only when declared
	g.shapes[0].label_slots = slots_main[:]
	testing.expect(t, catalog_validate(&s, &g.catalog, &rep))
}

@(test)
stage_restore_and_commit_keep_exact_state :: proc(t: ^testing.T) {
	f, g: Fixture
	fixture_init(&f, true)
	fixture_init(&g, true)
	s: Session
	testing.expect(t, linked_session(&s, &f), "session")
	defer session_destroy(&s)
	gen := s.generation
	old := s.catalog
	undo_len := s.undo_len
	tok: Catalog_Token

	testing.expect(t, !catalog_stage(&s, nil, &tok))
	testing.expect(t, catalog_stage(&s, &g.catalog, &tok))
	testing.expect(t, s.catalog == &g.catalog)
	testing.expect_value(t, s.generation, gen + 1)
	testing.expect(t, !catalog_stage(&s, &f.catalog, &tok), "one token at a time")
	testing.expect(t, !catalog_stage_commit(&s, &Catalog_Token{}), "no token, no commit")
	testing.expect(t, catalog_stage_restore(&s, &tok))
	testing.expect(t, s.catalog == old)
	testing.expect_value(t, s.generation, gen)
	testing.expect(t, !catalog_stage_restore(&s, &tok), "a token is consumed once")

	testing.expect(t, catalog_stage(&s, &g.catalog, &tok))
	testing.expect(t, catalog_stage_commit(&s, &tok))
	testing.expect(t, s.catalog == &g.catalog)
	testing.expect_value(t, s.generation, gen + 1)
	testing.expect(t, !catalog_stage_commit(&s, &tok))
	testing.expect_value(t, s.undo_len, undo_len) // history untouched

	// The generation counter never wraps.
	s.generation = max(u64)
	testing.expect(t, !catalog_stage(&s, &f.catalog, &tok))
	testing.expect(t, !tok.active)
	s.generation = gen + 1
}
