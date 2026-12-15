// client_test.odin: the catalog as the borrowed dg.Shape_Catalog of diagram_edit sessions (and,
// through the same dg types, of diagram_view). Only CPU data is used: no window, GPU or view
// import. The sidecar projection is checked on the catalog side (full style defaults keyed by
// shape ID) together with the dg stroke width that the geometry reads.
#+test
package emaki_diagram_catalog

import dg "../diagram"
import edit "../diagram_edit"
import "core:mem"
import "core:testing"

@(test)
editor_session_and_catalog_replacement :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	a := mem.tracking_allocator(&track)

	base: Load_Result
	testing.expect(t, load_builtin(&base, a), "builtin")
	owned: edit.Owned_Doc
	testing.expect(t, edit.doc_new(&owned, "doc", "Title", a), "document")
	s: edit.Session
	testing.expect_value(t, edit.session_init(&s, &owned.doc, view(&base.catalog), a), edit.Status.Ok)

	// Two elements with catalog default dimensions and an attached connector.
	ops := []edit.Reducer_Op {
		edit.Add_Element{ref_name = "a", shape = "flowchart/rect", x = 10, y = 20},
		edit.Add_Element{ref_name = "b", shape = "flowchart/rect", x = 400, y = 20},
		edit.Add_Connector {
			ref_name = "c",
			from = edit.Attached_Ep{el = "a", port = "e"},
			to = edit.Attached_Ep{el = "b", port = "w"},
		},
	}
	br: edit.Batch_Result
	edit.apply_batch(&s, ops, &br, a)
	testing.expect(t, br.ok, "batch applied")
	testing.expect_value(t, br.generation, u64(2))
	edit.batch_result_destroy(&br)

	snap := edit.snapshot(&s)
	testing.expect(t, snap.catalog == view(&base.catalog), "session borrows the embedded dg catalog")
	testing.expect_value(t, len(snap.doc.elements), 2)
	testing.expect_value(t, snap.doc.elements[0].w, 160.0)
	testing.expect_value(t, snap.doc.elements[0].h, 100.0)
	def := dg.catalog_get(snap.catalog, "flowchart/rect")
	testing.expect(t, def == get(&base.catalog, "flowchart/rect"), "same definition")
	testing.expect_value(t, dg.resolved_stroke_width(snap.geo, def.style_defaults, nil, nil), 1.5)
	meta := get_meta(&base.catalog, "flowchart/rect")
	style, has_style := meta.style_defaults.?
	testing.expect(t, has_style, "sidecar defaults available by shape ID")
	fill, _ := style.fill.?
	stroke, _ := style.stroke.?
	testing.expect_value(t, fill, "#ffffff")
	testing.expect_value(t, stroke, "#333333")

	// A candidate built beside the live owner: rect loses its style and ports "e" and "w".
	cand_text := `{"k":"shape","v":1,"id":"flowchart/rect","name":"R2","defaultSize":[50,60],"ports":[{"id":"only","x":1,"y":2}],"pathLst":[{"cmds":[{"op":"moveTo","x":0,"y":0}]}]}`
	cand: Load_Result
	testing.expect(t, expect_ok(t, &base.catalog, cand_text, &cand, 1), "candidate")

	// A failed load never touches the session.
	bad: Load_Result
	testing.expect(t, !load_jsonl(&base.catalog, `{"k":"nope"}`, &bad, a), "bad candidate")
	load_result_destroy(&bad)
	testing.expect_value(t, edit.generation(&s), u64(2))
	testing.expect(t, edit.snapshot(&s).catalog == view(&base.catalog), "old owner still borrowed")

	cr: edit.Catalog_Result
	edit.replace_catalog(&s, view(&cand.catalog), &cr, a)
	testing.expect_value(t, cr.status, edit.Status.Ok)
	testing.expect_value(t, cr.generation, u64(3))
	testing.expect_value(t, len(cr.warnings), 1) // the connector's endpoint ports are stale
	edit.catalog_result_destroy(&cr)
	snap2 := edit.snapshot(&s)
	testing.expect(t, snap2.catalog == view(&cand.catalog), "session borrows the new owner")
	// Old readers are done; the old owner may now be retired.
	load_result_destroy(&base)
	def2 := dg.catalog_get(snap2.catalog, "flowchart/rect")
	testing.expect_value(t, def2.default_size, [2]f64{50, 60})
	testing.expect_value(t, dg.resolved_stroke_width(snap2.geo, def2.style_defaults, nil, nil), 1.0)
	_, still_styled := get_meta(&cand.catalog, "flowchart/rect").style_defaults.?
	testing.expect(t, !still_styled, "sidecar style gone with the replacement")
	// The element keeps its stored size; evaluation uses the new geometry.
	testing.expect_value(t, snap2.doc.elements[0].w, 160.0)
	check_evaluation(t, def2, &snap2.geo.elements[0], a)

	// History survives replacement.
	info := edit.undo(&s)
	testing.expect_value(t, info.status, edit.Status.Ok)
	testing.expect(t, info.changed, "undo applies")
	testing.expect_value(t, len(edit.snapshot(&s).doc.elements), 0)
	testing.expect(t, edit.snapshot(&s).catalog == view(&cand.catalog), "undo keeps the borrowed catalog")
	info = edit.redo(&s)
	testing.expect(t, info.changed, "redo applies")
	testing.expect_value(t, len(edit.snapshot(&s).doc.elements), 2)

	edit.session_destroy(&s)
	edit.doc_destroy(&owned)
	load_result_destroy(&cand)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
empty_catalog_is_a_valid_borrow :: proc(t: ^testing.T) {
	res: Load_Result
	testing.expect(t, expect_ok(t, nil, "", &res, 0), "empty")
	defer load_result_destroy(&res)
	owned: edit.Owned_Doc
	testing.expect(t, edit.doc_new(&owned, "doc", "Title", context.allocator), "document")
	defer edit.doc_destroy(&owned)
	s: edit.Session
	testing.expect_value(t, edit.session_init(&s, &owned.doc, view(&res.catalog), context.allocator), edit.Status.Ok)
	defer edit.session_destroy(&s)
	testing.expect(t, edit.snapshot(&s).catalog != nil, "non-nil even when empty")
	testing.expect(t, dg.catalog_get(edit.snapshot(&s).catalog, "x") == nil, "no shapes")
}
