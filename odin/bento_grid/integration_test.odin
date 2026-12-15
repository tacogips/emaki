#+test
package emaki_bento_grid

// Independent differential, boundary, allocation and integration tests that
// complement grid_test.odin. The geometry model below is written from the
// design text and never calls production geometry helpers.

import "core:mem"
import "core:testing"

Geo_Mode :: struct {
	width:  f32,
	single: bool,
}

Geo_Cell :: struct {
	id:   u64,
	rect: Rect,
}

// check_geometry loads one arrangement/hidden-set/mode combination, computes
// the expected cells with a straightforward model and compares them. It then
// begins a pointer drag at every cell center and checks the hit and the ghost.
check_geometry :: proc(t: ^testing.T, shape: [4]int, ids: [4]u64, mask: int, mode: Geo_Mode) {
	g := new_grid(4)
	defer grid_destroy(&g)

	cat := ids
	rows: [4][]u64
	nr, p := 0, 0
	for k in 0 ..< 4 {
		l := shape[k]
		if l == 0 {
			break
		}
		rows[nr] = cat[p:p + l]
		nr += 1
		p += l
	}
	hid: [4]u64
	nh := 0
	for i in 0 ..< 4 {
		if ((mask >> uint(i)) & 1) == 1 {
			hid[nh] = cat[i]
			nh += 1
		}
	}
	testing.expect_value(t, load_rows(&g, cat[:], rows[:nr], hid[:nh]).status, Status.Ok)
	m := Metrics {
		x                = 3,
		y                = 5,
		width            = mode.width,
		min_column_width = 100,
		column_gap       = 8,
		row_gap          = 6,
		force_single     = mode.single,
	}
	testing.expect_value(t, grid_set_metrics(&g, grid_revision(&g), m).status, Status.Ok)

	// Independent model.
	narrow := mode.single || mode.width < 208
	exp: [4]Geo_Cell
	ncell := 0
	first := true
	y := f32(5)
	last_bottom := f32(5)
	pos := 0
	for r in 0 ..< nr {
		l := shape[r]
		vis: [2]int
		nv := 0
		for k in 0 ..< l {
			idx := pos + k
			if ((mask >> uint(idx)) & 1) == 0 {
				vis[nv] = idx
				nv += 1
			}
		}
		pos += l
		if nv == 0 {
			continue
		}
		wide := !narrow && nv == 2
		groups := nv
		if wide {
			groups = 1
		}
		for gi in 0 ..< groups {
			if !first {
				y = last_bottom + 6
			}
			first = false
			h := item_height(vis[gi])
			if wide {
				h = max(h, item_height(vis[1]))
				cw := (mode.width - 8) / 2
				exp[ncell] = Geo_Cell{cat[vis[0]], Rect{3, y, cw, h}}
				exp[ncell + 1] = Geo_Cell{cat[vis[1]], Rect{3 + cw + 8, y, cw, h}}
				ncell += 2
			} else {
				exp[ncell] = Geo_Cell{cat[vis[gi]], Rect{3, y, mode.width, h}}
				ncell += 1
			}
			last_bottom = y + h
		}
	}
	height := f32(0)
	if ncell > 0 {
		height = last_bottom - 5
	}

	v := grid_view(&g)
	testing.expect_value(t, v.narrow, narrow)
	testing.expect_value(t, v.height, height)
	if !testing.expect_value(t, len(v.cells), ncell) {
		return
	}
	for i in 0 ..< ncell {
		testing.expect_value(t, v.cells[i].id, exp[i].id)
		testing.expect_value(t, v.cells[i].rect, exp[i].rect)
		testing.expect(t, !v.cells[i].placeholder)
	}

	// Every cell center hits exactly its card, and the ghost starts on its rect.
	rev := grid_revision(&g)
	for i in 0 ..< ncell {
		e := exp[i]
		tok, st := grid_begin_pointer(&g, rev, e.rect.x + e.rect.w / 2, e.rect.y + e.rect.h / 2)
		if !testing.expect_value(t, st, Status.Ok) {
			continue
		}
		vv := grid_view(&g)
		testing.expect_value(t, vv.dragged, e.id)
		testing.expect_value(t, vv.ghost, e.rect)
		testing.expect_value(t, grid_cancel(&g, rev, tok), Status.Ok)
	}
}

@(test)
test_frame_matches_independent_geometry_model :: proc(t: ^testing.T) {
	// Every composition of four ids into rows of one or two (zero terminated).
	shapes := [5][4]int{{1, 1, 1, 1}, {2, 1, 1, 0}, {1, 2, 1, 0}, {1, 1, 2, 0}, {2, 2, 0, 0}}
	ids := [4]u64{11, 22, 33, 44}
	modes := [3]Geo_Mode{{208, false}, {207, false}, {208, true}}
	for shape in 0 ..< 5 {
		for mask in 0 ..< 16 {
			for mode in modes {
				check_geometry(t, shapes[shape], ids, mask, mode)
			}
		}
	}
}

@(test)
test_pointer_hit_edges_second_anchor_and_grab_offset :: proc(t: ^testing.T) {
	// frame_grid(208): row one [1,2] at y 20..70 (cells x 10..110, 118..218),
	// row two [3] at y 76..106.
	g := frame_grid(208)
	defer grid_destroy(&g)
	rev := grid_revision(&g)

	// Half-open edges: left and top inclusive, right and bottom exclusive.
	tok, st := grid_begin_pointer(&g, rev, 10, 20)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, grid_view(&g).dragged, u64(1))
	testing.expect_value(t, grid_cancel(&g, rev, tok), Status.Ok)
	tok, st = grid_begin_pointer(&g, rev, 118, 20)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, grid_view(&g).dragged, u64(2))
	testing.expect_value(t, grid_cancel(&g, rev, tok), Status.Ok)
	misses := [6][2]f32{{110, 30}, {218, 30}, {20, 70}, {9, 30}, {20, 19}, {20, 106}}
	for pt in misses {
		_, st = grid_begin_pointer(&g, rev, pt.x, pt.y)
		testing.expect_value(t, st, Status.Not_Hit)
	}
	testing.expect(t, !grid_view(&g).dragging)

	// Dragging the only card of its row: that row has no candidates, so a
	// finite point there is a miss that keeps the drag.
	tok, st = grid_begin_pointer(&g, rev, 20, 80)
	testing.expect_value(t, st, Status.Ok)
	targeted, ms := grid_move_pointer(&g, rev, tok, 20, 80)
	testing.expect_value(t, ms, Status.Ok)
	testing.expect(t, !targeted)
	testing.expect(t, !grid_view(&g).has_target)
	// Over a pair row the first displayed candidate is the anchor, wherever
	// in the row the pointer is.
	Probe :: struct {
		x, y: f32,
		want: Placement,
	}
	probes := [5]Probe {
		{20, 25, Placement{.Before_Row_Of, 1}},
		{20, 40, Placement{.Before_Row_Of, 1}},
		{20, 45, Placement{.After_Row_Of, 1}},
		{200, 45, Placement{.After_Row_Of, 1}},
		{20, 66, Placement{.After_Row_Of, 1}},
	}
	for pr in probes {
		targeted, ms = grid_move_pointer(&g, rev, tok, pr.x, pr.y)
		testing.expect_value(t, ms, Status.Ok)
		testing.expect(t, targeted)
		testing.expect_value(t, grid_view(&g).target, pr.want)
	}
	testing.expect_value(t, grid_cancel(&g, rev, tok), Status.Ok)

	// Dragging card 1 leaves card 2 as the single candidate: the second
	// displayed card becomes the anchor and the x half picks left or right.
	tok, st = grid_begin_pointer(&g, rev, 20, 30)
	testing.expect_value(t, st, Status.Ok)
	targeted, ms = grid_move_pointer(&g, rev, tok, 200, 45)
	testing.expect(t, targeted && ms == .Ok)
	testing.expect_value(t, grid_view(&g).target, Placement{.Right_Of, 2})
	targeted, ms = grid_move_pointer(&g, rev, tok, 15, 45)
	testing.expect(t, targeted && ms == .Ok)
	testing.expect_value(t, grid_view(&g).target, Placement{.Left_Of, 2})
	// Left of 2 reproduces [1,2],[3]: an unchanged commit that clears the
	// session without a new revision.
	testing.expect_value(t, grid_commit_pointer(&g, rev, tok, 15, 45), Outcome{.Ok, false})
	testing.expect_value(t, grid_revision(&g), rev)
	testing.expect(t, !grid_view(&g).dragging)
	// Right of 2 changes the grouping to [2,1],[3].
	tok, st = grid_begin_pointer(&g, rev, 20, 30)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, grid_commit_pointer(&g, rev, tok, 200, 45), Outcome{.Ok, true})
	exp: Orows
	orows_push(&exp, 2, 1)
	orows_push(&exp, 3)
	testing.expect(t, oracle_equal(rows_of(&g), exp))

	// Grab offset: the ghost keeps the pointer-to-corner offset, also far
	// outside the grid and at negative coordinates.
	g2 := frame_grid(208)
	defer grid_destroy(&g2)
	rev2 := grid_revision(&g2)
	tok, st = grid_begin_pointer(&g2, rev2, 60, 45)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, grid_view(&g2).ghost, Rect{10, 20, 100, 50})
	targeted, ms = grid_move_pointer(&g2, rev2, tok, 500, 300)
	testing.expect(t, !targeted && ms == .Ok)
	testing.expect_value(t, grid_view(&g2).ghost, Rect{450, 275, 100, 50})
	targeted, ms = grid_move_pointer(&g2, rev2, tok, -30, -40)
	testing.expect(t, !targeted && ms == .Ok)
	testing.expect_value(t, grid_view(&g2).ghost, Rect{-80, -65, 100, 50})
	testing.expect_value(t, grid_cancel(&g2, rev2, tok), Status.Ok)
}

@(test)
test_extreme_ids_through_keyboard_and_pointer :: proc(t: ^testing.T) {
	big := u64(1) << 63
	g := new_grid(3)
	defer grid_destroy(&g)
	testing.expect_value(t, load_rows(&g, []u64{max(u64), 0, big}, nil, nil).status, Status.Ok)
	rev := grid_revision(&g)
	tok, st := grid_begin_keyboard(&g, rev, big)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, grid_move_keyboard(&g, rev, tok, max(u64), .Left), Status.Ok)
	testing.expect_value(t, grid_commit_keyboard(&g, rev, tok), Outcome{.Ok, true})
	exp: Orows
	orows_push(&exp, big, max(u64))
	orows_push(&exp, 0)
	testing.expect(t, oracle_equal(rows_of(&g), exp))

	// Id zero is an ordinary identity: it can be dragged by pointer.
	m := Metrics {
		width            = 208,
		min_column_width = 100,
		column_gap       = 8,
		row_gap          = 6,
	}
	rev = grid_revision(&g)
	testing.expect_value(t, grid_set_metrics(&g, rev, m).status, Status.Ok)
	rev = grid_revision(&g)
	v := grid_view(&g)
	testing.expect_value(t, len(v.cells), 3)
	last := v.cells[2]
	testing.expect_value(t, last.id, u64(0))
	tok, st = grid_begin_pointer(&g, rev, last.rect.x + 1, last.rect.y + 1)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, grid_view(&g).dragged, u64(0))
	testing.expect_value(t, grid_cancel(&g, rev, tok), Status.Ok)
}

@(test)
test_dirty_import_hide_drag_show_end_to_end :: proc(t: ^testing.T) {
	g := new_grid(5)
	defer grid_destroy(&g)
	cat := []u64{1, 2, 3, 4, 5}
	rows := [][]u64{{1, 9, 2, 2, 3}, []u64{}, {5, 1}}
	testing.expect_value(t, load_rows(&g, cat, rows, []u64{3, 77}), Outcome{.Ok, true})
	// Normalized to [1,2],[3],[5],[4]; 3 hidden, the unknown 77 dropped.
	exp: Orows
	orows_push(&exp, 1, 2)
	orows_push(&exp, 3)
	orows_push(&exp, 5)
	orows_push(&exp, 4)
	testing.expect(t, oracle_equal(rows_of(&g), exp))
	vis, known := grid_visibility(&g, 3)
	testing.expect(t, !vis && known)
	vis, known = grid_visibility(&g, 9)
	testing.expect(t, !vis && !known)

	m := Metrics {
		width            = 208,
		min_column_width = 100,
		column_gap       = 8,
		row_gap          = 6,
	}
	testing.expect_value(t, grid_set_metrics(&g, grid_revision(&g), m), Outcome{.Ok, true})
	// Displayed: [1,2] at y 0..20, [5] at 26..76, [4] at 82..122.
	rev := grid_revision(&g)
	tok, st := grid_begin_pointer(&g, rev, 50, 100)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, grid_view(&g).dragged, u64(4))
	targeted, ms := grid_move_pointer(&g, rev, tok, 10, 2)
	testing.expect(t, targeted && ms == .Ok)
	v := grid_view(&g)
	testing.expect_value(t, v.target, Placement{.Before_Row_Of, 1})
	// Projected visible frame: [4],[1,2],[5] with one placeholder for 4.
	testing.expect_value(t, len(v.cells), 4)
	ph := 0
	for c in v.cells {
		if c.placeholder {
			ph += 1
			testing.expect_value(t, c.id, u64(4))
			testing.expect_value(t, c.rect, Rect{0, 0, 208, 40})
		}
	}
	testing.expect_value(t, ph, 1)
	// The logical rows do not move during a preview.
	testing.expect(t, oracle_equal(rows_of(&g), exp))
	testing.expect_value(t, grid_revision(&g), rev)

	testing.expect_value(t, grid_commit_pointer(&g, rev, tok, 10, 2), Outcome{.Ok, true})
	testing.expect_value(t, grid_revision(&g), rev + 1)
	all: [5]u64
	n, ast := grid_all_items(&g, all[:])
	testing.expect_value(t, ast, Status.Ok)
	testing.expect_value(t, n, 5)
	testing.expect_value(t, all, [5]u64{4, 1, 2, 3, 5})
	// Hidden 3 keeps its place between 2 and 5 and stays hidden.
	vo, ok := to_orows(&g, true)
	testing.expect(t, ok)
	want: Orows
	orows_push(&want, 4)
	orows_push(&want, 1, 2)
	orows_push(&want, 5)
	testing.expect(t, oracle_equal(vo, want))

	// Showing it restores the retained position.
	testing.expect_value(t, grid_toggle_visible(&g, grid_revision(&g), 3), Outcome{.Ok, true})
	vo, ok = to_orows(&g, true)
	testing.expect(t, ok)
	want = {}
	orows_push(&want, 4)
	orows_push(&want, 1, 2)
	orows_push(&want, 3)
	orows_push(&want, 5)
	testing.expect(t, oracle_equal(vo, want))
	n, ast = grid_all_items(&g, all[:])
	testing.expect_value(t, ast, Status.Ok)
	testing.expect_value(t, all, [5]u64{4, 1, 2, 3, 5})
}

@(test)
test_geometry_overflow_load_is_atomic :: proc(t: ^testing.T) {
	g := new_grid(4)
	defer grid_destroy(&g)
	testing.expect_value(t, load_rows(&g, []u64{1, 2}, nil, nil).status, Status.Ok)
	before := snap(&g)
	// Two cards that individually fit but stack past the f32 range.
	huge := f32(3.0e38)
	items := []Item{{1, huge}, {2, huge}}
	testing.expect_value(t, grid_load(&g, items, {}, nil), Outcome{.Invalid_Geometry, false})
	testing.expect(t, snap_equal(before, snap(&g)))
	// A first load that fails leaves an empty grid.
	h := new_grid(2)
	defer grid_destroy(&h)
	testing.expect_value(t, grid_load(&h, items, {}, nil), Outcome{.Invalid_Geometry, false})
	testing.expect_value(t, grid_len(&h), 0)
	testing.expect_value(t, grid_revision(&h), u64(0))
	// Non-positive and nonfinite heights are invalid input.
	zero := f32(0)
	bad := []Item{{1, zero / zero}}
	testing.expect_value(t, grid_load(&h, bad, {}, nil), Outcome{.Invalid_Input, false})
	bad[0].height = 0
	testing.expect_value(t, grid_load(&h, bad, {}, nil), Outcome{.Invalid_Input, false})
	testing.expect_value(t, grid_len(&h), 0)
}

@(test)
test_every_edit_and_query_path_is_allocation_free :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	N :: 32
	g: Grid
	testing.expect_value(t, grid_init(&g, Config{ids = N}, alloc), Status.Ok)
	items: [N]Item
	for i in 0 ..< N {
		items[i] = Item{u64(i + 1), f32(10 + i % 4)}
	}
	ids_out: [N]u64
	lens_out: [N]u8
	base := Metrics {
		width            = 300,
		min_column_width = 100,
		column_gap       = 8,
		row_gap          = 2,
	}

	temp_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&temp_track, context.allocator)
	defer mem.tracking_allocator_destroy(&temp_track)
	previous_temp := context.temp_allocator
	context.temp_allocator = mem.tracking_allocator(&temp_track)

	allocs := track.total_allocation_count
	frees := track.total_free_count
	changed := 0
	for round in 0 ..< 200 {
		if grid_load(&g, items[:], {}, nil).changed {
			changed += 1
		}
		m := base
		if round % 2 == 1 {
			m.width = 150
		}
		_ = grid_set_metrics(&g, grid_revision(&g), m)
		_ = grid_drop(&g, grid_revision(&g), 2, Placement{.Right_Of, 1})
		_ = grid_set_visible(&g, grid_revision(&g), 5, false)
		_, _, _ = grid_preview_rows(&g, 3, Placement{.After_Row_Of, 4}, ids_out[:], lens_out[:])
		tok, st := grid_begin_keyboard(&g, grid_revision(&g), 3)
		if st == .Ok {
			_ = grid_move_keyboard(&g, grid_revision(&g), tok, 4, .Left)
			_ = grid_commit_keyboard(&g, grid_revision(&g), tok)
		}
		_ = grid_toggle_visible(&g, grid_revision(&g), 5)
		_, _, _ = grid_rows(&g, ids_out[:], lens_out[:])
		_, _, _ = grid_visible_rows(&g, ids_out[:], lens_out[:])
		_, _ = grid_all_items(&g, ids_out[:])
		_, _ = grid_catalog(&g, ids_out[:])
		_ = grid_view(&g)
	}
	context.temp_allocator = previous_temp
	testing.expect(t, changed > 100)
	testing.expect_value(t, track.total_allocation_count, allocs)
	testing.expect_value(t, track.total_free_count, frees)
	testing.expect_value(t, temp_track.total_allocation_count, 0)
	testing.expect_value(t, temp_track.total_free_count, 0)
	grid_destroy(&g, alloc)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
