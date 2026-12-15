// alloc_test.odin: ownership and allocator checks with a tracking allocator and a
// fail-the-Nth-allocation wrapper. Every owner has one destroy; failed builds leave no live
// allocation and no observable change; repeated hits, snaps and transforms allocate nothing.
#+test
package diagram

import "core:mem"
import "core:testing"

Fail_Alloc :: struct {
	inner:     mem.Allocator,
	countdown: int, // allocations left before failing; negative never fails
	failures:  int,
}

fail_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	s := (^Fail_Alloc)(allocator_data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if s.countdown == 0 {
			s.failures += 1
			return nil, .Out_Of_Memory
		}
		if s.countdown > 0 {s.countdown -= 1}
	}
	return s.inner.procedure(s.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_allocator :: proc(s: ^Fail_Alloc) -> mem.Allocator {
	return mem.Allocator{procedure = fail_alloc_proc, data = s}
}

// A small document that exercises ports, spans, paths, hidden items, missing shapes and every
// connector kind. All slices point into the fixture, which must outlive the document.
Fixture :: struct {
	ports_s: [2]Port_Def,
	ports_r: [1]Port_Def,
	paths:   [2]Path_Def,
	cmds:    [5]Path_Cmd,
	shapes:  [2]Shape_Def,
	els:     [5]Element,
	conns:   [4]Connector,
	wps:     [1][2]f64,
	doc:     Diagram_Doc,
	cat:     Shape_Catalog,
}

fixture_init :: proc(f: ^Fixture) {
	f.ports_s = {
		{id = "p", x = coord_var("w"), y = coord_var("vc"), dir = coord_lit(0), span = Port_Span{coord_var("w"), coord_lit(0), coord_var("w"), coord_var("h")}},
		{id = "q", x = coord_lit(0), y = coord_var("vc"), dir = coord_var("cd2")},
	}
	f.ports_r = {{id = "n", x = coord_var("hc"), y = coord_lit(0), dir = coord_var("3cd4")}}
	f.cmds = {pc(.Move_To, 0, 0), pc(.Ln_To, 100, 0), pc(.Ln_To, 100, 100), pc(.Ln_To, 0, 100), Path_Cmd{kind = .Close}}
	f.paths[0] = Path_Def {
		w    = 100,
		h    = 100,
		cmds = f.cmds[:],
	}
	f.paths[1] = Path_Def {
		w    = 100,
		h    = 100,
		fill = .None,
		cmds = f.cmds[:2],
	}
	f.shapes[0] = Shape_Def {
		id      = "s",
		ports   = f.ports_s[:],
		path_lst = f.paths[:1],
		text_rect = Text_Rect_Def{coord_lit(0), coord_lit(0), coord_var("w"), coord_var("h")},
	}
	f.shapes[1] = Shape_Def {
		id       = "r",
		ports    = f.ports_r[:],
		path_lst = f.paths[:2],
	}
	f.els = {
		mk_el("e0", "s", "1", 0, 0, 100, 100, 30),
		mk_el("e1", "r", "2", 300, 20, 80, 60, 0),
		mk_el("e2", "missing", "3", 100, 200, 50, 50, 10),
		mk_el("e3", "s", "4", 500, 0, 100, 100, 0),
		mk_el("e4", "r", "5", 0, 400, 100, 100, 90),
	}
	f.els[3].hidden = true
	f.els[4].flip_x = true
	f.wps[0] = {0.5, 10}
	f.conns = {
		{id = "c0", from = Attached_Endpoint{el = "e0", port = "p", pos = 0.25}, to = Attached_Endpoint{el = "e1", port = "n"}, routing = .Orthogonal, avoid = true, z = "6"},
		{id = "c1", from = Free_Endpoint{{0, 0}}, to = Free_Endpoint{{200, 300}}, routing = .Straight, z = "7"},
		{id = "c2", from = Attached_Endpoint{el = "e2", port = "none"}, to = Free_Endpoint{{150, 50}}, routing = .Manual, waypoints = f.wps[:], z = "8"},
		{id = "c3", from = Attached_Endpoint{el = "ghost", port = "p"}, to = Attached_Endpoint{el = "e4", port = "n"}, routing = .Orthogonal, z = "9"},
	}
	f.doc = Diagram_Doc {
		elements   = f.els[:],
		connectors = f.conns[:],
	}
	f.cat = Shape_Catalog {
		shapes = f.shapes[:],
	}
}

@(test)
alloc_scene_build_destroy_leak_free :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	a := mem.tracking_allocator(&track)
	f: Fixture
	fixture_init(&f)
	ps: Prepared_Scene
	testing.expect_value(t, scene_build(&ps, &f.doc, &f.cat, "main", a), Status.Ok)
	testing.expect(t, len(track.allocation_map) > 0, "owns allocations")
	testing.expect_value(t, len(ps.warnings), 2) // c2 missing port, c3 missing element
	text: [64]u8
	n, _ := warning_format(ps.warnings[0], text[:])
	testing.expect_value(t, string(text[:n]), "missing shape or port e2.none")
	scene_destroy(&ps)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
alloc_scene_build_failure_injection :: proc(t: ^testing.T) {
	f: Fixture
	fixture_init(&f)
	failures_seen := 0
	built := false
	for k in 0 ..< 4000 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fa := Fail_Alloc {
			inner     = mem.tracking_allocator(&track),
			countdown = k,
		}
		ps: Prepared_Scene
		st := scene_build(&ps, &f.doc, &f.cat, "main", fail_allocator(&fa))
		if st == .Ok {
			scene_destroy(&ps)
			built = true
		} else {
			failures_seen += 1
			testing.expect_value(t, st, Status.Out_Of_Memory)
		}
		testing.expectf(t, len(track.allocation_map) == 0, "leak after k=%d (status %v)", k, st)
		testing.expectf(t, len(track.bad_free_array) == 0, "bad free after k=%d", k)
		mem.tracking_allocator_destroy(&track)
		if built {break}
	}
	testing.expect(t, built, "build eventually succeeds")
	testing.expect(t, failures_seen > 20, "many distinct allocation points were exercised")
}

@(test)
alloc_index_failure_leaves_state_unchanged :: proc(t: ^testing.T) {
	// Fail the k-th allocation of one replacing upsert and of one inserting upsert; after any failure
	// the observable state (length, entries, query results) is exactly the old one.
	for variant in 0 ..< 2 {
		done := false
		for k in 0 ..< 400 {
			track: mem.Tracking_Allocator
			mem.tracking_allocator_init(&track, context.allocator)
			fa := Fail_Alloc {
				inner     = mem.tracking_allocator(&track),
				countdown = -1,
			}
			idx: Spatial_Index
			index_init(&idx, fail_allocator(&fa))
			for i in 0 ..< 6 {
				ids := [6]string{"a", "b", "c", "d", "e", "f"}
				_, st := index_upsert(&idx, ids[i], "z", rect_from_xywh(f64(i) * 300, 0, 700, 300))
				testing.expect_value(t, st, Status.Ok)
			}
			qs: Query_Scratch
			scratch_init(&qs, mem.tracking_allocator(&track))
			scratch_ensure(&qs, &idx)
			out: [8]string
			before, _ := index_query_rect(&idx, rect_from_xywh(0, 0, 3000, 300), &qs, out[:])
			before_a, _ := index_get(&idx, "a")

			fa.countdown = k
			stored: bool
			st: Status
			if variant == 0 {
				stored, st = index_upsert(&idx, "a", "y", rect_from_xywh(2000, 2000, 1500, 1500))
			} else {
				stored, st = index_upsert(&idx, "new", "y", rect_from_xywh(2000, 2000, 1500, 1500))
			}
			fa.countdown = -1
			if st == .Ok {
				testing.expect(t, stored, "stored")
				done = true
			} else {
				testing.expect_value(t, st, Status.Out_Of_Memory)
				testing.expect(t, !stored, "not stored")
				testing.expect_value(t, index_len(&idx), 6)
				_, has_new := index_get(&idx, "new")
				testing.expect(t, !has_new, "no partial insert")
				ea, _ := index_get(&idx, "a")
				testing.expect(t, ea.z == "z" && ea.rect == before_a.rect, "old entry intact")
				scratch_ensure(&qs, &idx)
				after, _ := index_query_rect(&idx, rect_from_xywh(0, 0, 3000, 300), &qs, out[:])
				testing.expect_value(t, after, before)
				// The index still works and can be destroyed without leaks.
				_, st2 := index_upsert(&idx, "again", "y", rect_from_xywh(1, 1, 1, 1))
				testing.expect_value(t, st2, Status.Ok)
			}
			scratch_destroy(&qs)
			index_destroy(&idx)
			testing.expectf(t, len(track.allocation_map) == 0, "leak variant %d k=%d", variant, k)
			testing.expectf(t, len(track.bad_free_array) == 0, "bad free variant %d k=%d", variant, k)
			mem.tracking_allocator_destroy(&track)
			if done {break}
		}
		testing.expect(t, done, "upsert eventually succeeds")
	}
}

@(test)
alloc_index_slot_recycling :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	idx: Spatial_Index
	index_init(&idx, mem.tracking_allocator(&track))
	qs: Query_Scratch
	scratch_init(&qs, mem.tracking_allocator(&track))
	out: [8]string
	index_upsert(&idx, "a", "0", rect_from_xywh(0, 0, 10, 10))
	index_upsert(&idx, "b", "0", rect_from_xywh(0, 0, 10, 10))
	ha, _ := index_handle(&idx, "a")
	testing.expect(t, index_remove(&idx, "a"), "removed")
	// The freed slot is recycled by the next insertion; no stale membership survives.
	index_upsert(&idx, "c", "0", rect_from_xywh(1000, 1000, 10, 10))
	hc, _ := index_handle(&idx, "c")
	testing.expect_value(t, hc, ha)
	scratch_ensure(&qs, &idx)
	n, _ := index_query_rect(&idx, rect_from_xywh(0, 0, 10, 10), &qs, out[:])
	testing.expect(t, n == 1 && out[0] == "b", "recycled slot has no old cells")
	n, _ = index_query_rect(&idx, rect_from_xywh(1000, 1000, 10, 10), &qs, out[:])
	testing.expect(t, n == 1 && out[0] == "c", "new cells")
	// Reinsert a removed ID and replace a huge entry by a small one and back.
	index_upsert(&idx, "a", "0", rect_from_xywh(-1e18, -1e18, 2e18, 2e18))
	scratch_ensure(&qs, &idx)
	n, _ = index_query_rect(&idx, rect_from_xywh(5, 5, 1, 1), &qs, out[:])
	testing.expect_value(t, n, 2) // a (oversized) and b
	index_upsert(&idx, "a", "0", rect_from_xywh(5000, 5000, 1, 1))
	n, _ = index_query_rect(&idx, rect_from_xywh(5, 5, 1, 1), &qs, out[:])
	testing.expect_value(t, n, 1)
	index_clear(&idx)
	testing.expect(t, index_is_empty(&idx), "cleared")
	// Only the query scratch (marks and candidates) is still allocated.
	testing.expect_value(t, len(track.allocation_map), 2)
	index_upsert(&idx, "z", "0", rect_from_xywh(0, 0, 1, 1))
	index_destroy(&idx)
	scratch_destroy(&qs)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
alloc_hits_snaps_and_transforms_allocate_nothing :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	a := mem.tracking_allocator(&track)
	f: Fixture
	fixture_init(&f)
	ps: Prepared_Scene
	testing.expect_value(t, scene_build(&ps, &f.doc, &f.cat, "main", a), Status.Ok)
	defer scene_destroy(&ps)
	qs: Query_Scratch
	scratch_init(&qs, a)
	defer scratch_destroy(&qs)
	testing.expect_value(t, scene_scratch_ensure(&ps, &qs), Status.Ok)
	es: Eval_Scratch
	eval_scratch_init(&es, a)
	defer eval_scratch_destroy(&es)
	out: [16]string
	// Warm-up: the first snap sizes the guide environment.
	snap_port(&f.doc, &f.cat, 1.0, 100, 50, &es)

	allocations := track.total_allocation_count
	frees := track.total_free_count
	hits := 0
	for i in 0 ..< 2000 {
		x := f64(i % 700) - 50
		y := f64((i * 7) % 600) - 50
		zoom := 0.5 + f64(i % 5)
		h, st := scene_hit_point(&ps, &qs, x, y, zoom)
		testing.expect_value(t, st, Status.Ok)
		if h.kind != .None {hits += 1}
		_, st2 := scene_marquee(&ps, &qs, rect_from_xywh(x, y, 80, 80), out[:])
		testing.expect(t, st2 == .Ok || st2 == .Insufficient_Space, "marquee status")
		snap_port(&f.doc, &f.cat, zoom, x, y, &es)
		c := camera_make(i64(i), -i64(i), u32(500 + i * 70))
		p := camera_world_to_screen(c, Fp_Pt{i64(x * 100), i64(y * 100)})
		_ = camera_screen_to_world(c, p)
		_ = camera_zoom_at(c, p, u32(1000 + i))
		_, _ = camera_screen_to_world_f64(c, x, y)
		_ = transform_port(0, 0, 10000, 6000, i64(i) * 60000, i % 2 == 0, i % 3 == 0, 1234, 567)
		_ = selection_handles_world(&f.els[0], zoom)
	}
	testing.expect(t, hits > 0, "some hits landed")
	testing.expect_value(t, track.total_allocation_count, allocations)
	testing.expect_value(t, track.total_free_count, frees)
}

@(test)
alloc_hits_match_known_geometry :: proc(t: ^testing.T) {
	f: Fixture
	fixture_init(&f)
	ps: Prepared_Scene
	testing.expect_value(t, scene_build(&ps, &f.doc, &f.cat, "main", context.allocator), Status.Ok)
	defer scene_destroy(&ps)
	qs: Query_Scratch
	scratch_init(&qs, context.allocator)
	defer scratch_destroy(&qs)
	scene_scratch_ensure(&ps, &qs)
	// e1 is an unrotated 80 x 60 box at (300, 20) with a filled square path: center is a hit.
	h, _ := scene_hit_point(&ps, &qs, 340, 50, 1.0)
	testing.expect(t, h.kind == .Element && h.id == "e1", "filled element")
	// The hidden element at x = 500 is never hit.
	h, _ = scene_hit_point(&ps, &qs, 550, 50, 1.0)
	testing.expect(t, h.kind != .Element || h.id != "e3", "hidden skipped")
	// The straight connector c1 passes through (100, 150).
	h, _ = scene_hit_point(&ps, &qs, 100, 150, 1.0)
	testing.expect(t, h.kind == .Connector && h.id == "c1", "straight connector")
	// A different scene id sees no elements or connectors.
	other: Prepared_Scene
	testing.expect_value(t, scene_build(&other, &f.doc, &f.cat, "nowhere", context.allocator), Status.Ok)
	defer scene_destroy(&other)
	scene_scratch_ensure(&other, &qs)
	h, _ = scene_hit_point(&other, &qs, 340, 50, 1.0)
	testing.expect_value(t, h.kind, Hit_Kind.None)
}
