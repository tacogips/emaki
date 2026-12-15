// standalone_test.odin: hit_test_point / marquee_select against a caller-owned Spatial_Index
// (hit_test.rs::hit_test_scene_order_and_marquee) and index_rebuild.
#+test
package diagram

import "core:testing"

@(test)
hit_standalone_index_is_authoritative :: proc(t: ^testing.T) {
	els := []Element {
		mk_el("a", "missing", "1", 0, 0, 100, 100, 0),
		mk_el("b", "missing", "2", 0, 0, 100, 100, 0),
		mk_el("c", "missing", "3", 0, 0, 100, 100, 0),
	}
	els[2].hidden = true
	conns := []Connector{{id = "k", from = Free_Endpoint{{-50, 50}}, to = Free_Endpoint{{150, 50}}, z = "9"}}
	doc := Diagram_Doc {
		elements   = els,
		connectors = conns,
	}
	cat := Shape_Catalog{}
	idx: Spatial_Index
	index_init(&idx, context.allocator)
	defer index_destroy(&idx)
	for el in els {
		_, st := index_upsert(&idx, el.id, el.z, rect_from_xywh(0, 0, 100, 100))
		testing.expect_value(t, st, Status.Ok)
	}
	qs: Query_Scratch
	scratch_init(&qs, context.allocator)
	defer scratch_destroy(&qs)
	hs: Hit_Scratch
	hit_scratch_init(&hs, context.allocator)
	defer hit_scratch_destroy(&hs)
	testing.expect_value(t, scratch_ensure(&qs, &idx), Status.Ok)

	hit, st := hit_test_point(&doc, &cat, &idx, "main", 0, 50, 1.0, &qs, &hs)
	testing.expect(t, st == .Ok && hit.kind == .Element && hit.id == "b", "topmost visible element; hidden c skipped")
	out: [4]string
	n, mst := marquee_select(&doc, &idx, "main", rect_from_xywh(0, 0, 10, 10), &qs, out[:])
	testing.expect(t, mst == .Ok && n == 2 && out[0] == "a" && out[1] == "b", "marquee ascending, hidden excluded")
	n, mst = marquee_select(&doc, &idx, "other", rect_from_xywh(0, 0, 10, 10), &qs, out[:])
	testing.expect(t, mst == .Ok && n == 0, "other scene is empty")
	n, mst = marquee_select(&doc, &idx, "main", rect_from_xywh(0, 0, 10, 10), &qs, out[:1])
	testing.expect(t, n == 2 && mst == .Insufficient_Space, "marquee capacity")

	// The supplied index is authoritative: move b's indexed bounds away from its element box.
	_, ust := index_upsert(&idx, "b", "2", rect_from_xywh(500, 500, 10, 10))
	testing.expect_value(t, ust, Status.Ok)
	scratch_ensure(&qs, &idx)
	hit, _ = hit_test_point(&doc, &cat, &idx, "main", 0, 50, 1.0, &qs, &hs)
	testing.expect(t, hit.kind == .Element && hit.id == "a", "b no longer a candidate here")
	n, _ = marquee_select(&doc, &idx, "main", rect_from_xywh(0, 0, 10, 10), &qs, out[:])
	testing.expect(t, n == 1 && out[0] == "a", "marquee follows the index bounds")
	n, _ = marquee_select(&doc, &idx, "main", rect_from_xywh(500, 500, 1, 1), &qs, out[:])
	testing.expect(t, n == 1 && out[0] == "b", "custom bounds reachable")

	// Connector candidates are routed on demand against the visible scene elements.
	_, ust = index_upsert(&idx, "k", "9", rect_from_xywh(-50, 40, 200, 20))
	testing.expect_value(t, ust, Status.Ok)
	scratch_ensure(&qs, &idx)
	hit, st = hit_test_point(&doc, &cat, &idx, "main", 120, 52, 1.0, &qs, &hs)
	testing.expect(t, st == .Ok && hit.kind == .Connector && hit.id == "k", "connector hit")
	hit, _ = hit_test_point(&doc, &cat, &idx, "main", 120, 60, 1.0, &qs, &hs)
	testing.expect_value(t, hit.kind, Hit_Kind.None)
	hit, _ = hit_test_point(&doc, &cat, &idx, "other", 120, 52, 1.0, &qs, &hs)
	testing.expect_value(t, hit.kind, Hit_Kind.None)
}

@(test)
spatial_rebuild_and_reversed_cells :: proc(t: ^testing.T) {
	idx: Spatial_Index
	index_init(&idx, context.allocator)
	defer index_destroy(&idx)
	index_upsert(&idx, "old", "1", rect_from_xywh(0, 0, 10, 10))
	items := []Spatial_Item {
		{"a", "2", rect_from_xywh(0, 0, 10, 10)},
		{"b", "1", rect_from_xywh(0, 0, 10, 10)},
		{"a", "3", rect_from_xywh(300, 0, 10, 10)},
	}
	testing.expect_value(t, index_rebuild(&idx, items), Status.Ok)
	testing.expect_value(t, index_len(&idx), 2)
	_, ok := index_get(&idx, "old")
	testing.expect(t, !ok, "old contents replaced")
	v, ok2 := index_get(&idx, "a")
	testing.expect(t, ok2 && v.z == "3" && v.rect.min_x == 300, "later item replaces earlier")
	qs: Query_Scratch
	scratch_init(&qs, context.allocator)
	defer scratch_destroy(&qs)
	scratch_ensure(&qs, &idx)
	out: [4]string
	n, _ := index_query_rect(&idx, rect_from_xywh(0, 0, 5, 5), &qs, out[:])
	testing.expect(t, n == 1 && out[0] == "b", "rebuilt cells queried")
	// A reversed rectangle is never an ordinary cell range.
	_, ordinary := cells_for(World_Rect{min_x = 256, min_y = 0, max_x = 255, max_y = 10})
	testing.expect(t, !ordinary, "reversed rectangle rejected")
}
