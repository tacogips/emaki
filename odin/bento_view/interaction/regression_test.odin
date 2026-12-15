#+test
package bento_interaction

// Regression tests for review findings: empty icon bounds, in-panel chip owners, focus
// repair across view_update, pointer leave visuals, drag cancel layout and clip rectangles.

import "core:testing"

@(test)
test_every_icon_and_spinner_emit_nothing_for_empty_bounds :: proc(t: ^testing.T) {
	buf: [MAX_ICON_PRIMS]Prim
	for i in 1 ..= ICON_ALL_COUNT {
		icon := Icon(i)
		for b in ([3]Rect{{0, 0, 0, 16}, {0, 0, 16, 0}, {0, 0, -4, -4}}) {
			n, ok := collect(icon, b, buf[:])
			testing.expectf(t, ok && n == 0, "icon %v emitted %d for %v", icon, n, b)
		}
	}
	for b in ([3]Rect{{0, 0, 0, 22}, {0, 0, 22, 0}, {0, 0, -3, -3}}) {
		s := Prim_Sink{out = buf[:]}
		testing.expect(t, spinner_prims(b, 1.0, &s))
		testing.expect_value(t, s.n, 0)
	}
}

@(test)
test_in_panel_chip_effect_carries_local_id_not_panel :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	items := [1]Item{{kind = .Chip, id = 77, label = "x", removable = true}}
	fx_view(t, &v, 150, FX_METRICS, items[:])
	k1 := Key{scope = .Panel, has_panel = true, panel = 1, role = .Chip_Remove, local = 77}
	k2 := Key{scope = .Panel, has_panel = true, panel = 2, role = .Chip_Remove, local = 77}
	testing.expect(t, k1 != k2)
	rect, ok := view_slot_rect(&v, k1)
	testing.expect(t, ok)
	_, ok2 := view_slot_rect(&v, k2)
	testing.expect(t, ok2)
	x, y := rect_center(rect)
	ptr(&v, .Move, x, y)
	ptr(&v, .Down, x, y)
	r := ptr(&v, .Up, x, y)
	found := false
	for e in r.effects {
		if e.kind == .Chip_Remove {
			found = true
			testing.expect_value(t, e.id, u64(77))
			testing.expect(t, e.key == k1)
		}
	}
	testing.expect(t, found)
}

pill_key :: proc(id: u64) -> Key {
	return Key{scope = .Toolbar, role = .Pill, local = id}
}

@(test)
test_view_update_repairs_focus_to_next_surviving_key :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	testing.expect(t, view_init(&v, Config{max_panels = 4}, context.allocator) == .Ok)
	view_set_measurer(&v, fx_measurer())
	panels := [1]Panel{{id = 1, height = 100, title = "A"}}
	three := [3]Item{{kind = .Pill, id = 1, label = "a"}, {kind = .Pill, id = 2, label = "b"}, {kind = .Pill, id = 3, label = "c"}}
	view_load(&v, Content{panels = panels[:], toolbar = three[:]})
	view_resize(&v, FX_METRICS)
	key_ev(&v, .Tab)
	key_ev(&v, .Tab)
	f, has := view_focus(&v)
	testing.expect(t, has && f == pill_key(2))
	// The middle control disappears: the next surviving key in the old order takes focus,
	// not the first control.
	two := [2]Item{three[0], three[2]}
	r := view_update(&v, Content{panels = panels[:], toolbar = two[:]})
	testing.expect_value(t, r.status, Status.Ok)
	f, has = view_focus(&v)
	testing.expect(t, has && f == pill_key(3))
	// The last toolbar item is followed by the panel's grip in reading order.
	one := [1]Item{three[0]}
	view_update(&v, Content{panels = panels[:], toolbar = one[:]})
	f, has = view_focus(&v)
	testing.expect(t, has && f == grip_key(1))
}

@(test)
test_focus_repair_across_shrinking_toolbar :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	testing.expect(t, view_init(&v, Config{max_panels = 4}, context.allocator) == .Ok)
	view_set_measurer(&v, fx_measurer())
	items: [10]Item
	for &item, i in items {
		item = Item{kind = .Pill, id = u64(i+1), label = "x"}
	}
	testing.expect_value(t, view_load(&v, Content{toolbar = items[:]}).status, Status.Ok)
	view_resize(&v, FX_METRICS)
	for _ in 0 ..< 9 {key_ev(&v, .Tab)}
	f, has := view_focus(&v)
	testing.expect(t, has && f == pill_key(9))
	// Both the focused item and its successor lie past the new storage capacity.
	keep := [?]Item{items[0], items[2], items[9]}
	testing.expect_value(t, view_update(&v, Content{toolbar = keep[:]}).status, Status.Ok)
	f, has = view_focus(&v)
	testing.expect(t, has && f == pill_key(10))
	// With no successor, previous wins over the first enabled key.
	testing.expect_value(t, view_update(&v, Content{toolbar = keep[:2]}).status, Status.Ok)
	f, has = view_focus(&v)
	testing.expect(t, has && f == pill_key(3))
}

@(test)
test_focus_repair_finds_distinct_id_restore_chip_for_the_same_panel :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	testing.expect(t, view_init(&v, Config{max_panels = 4}, context.allocator) == .Ok)
	view_set_measurer(&v, fx_measurer())
	panels := [2]Panel{{id = 1, height = 100, title = "A"}, {id = 2, height = 100, title = "B"}}
	both := [2]Item {
		{kind = .Chip, id = 10, label = "A", removable = true, has_target = true, target = 1},
		{kind = .Chip, id = 11, label = "B", removable = true, has_target = true, target = 2},
	}
	view_load(&v, Content{panels = panels[:], toolbar = both[:]})
	view_resize(&v, FX_METRICS)
	key_ev(&v, .Tab)
	rm1 := Key{scope = .Toolbar, has_panel = true, panel = 1, role = .Chip_Remove, local = 10}
	f, has := view_focus(&v)
	testing.expect(t, has && f == rm1)
	// The restore chip has a different local id than the removed chip.
	swapped := [2]Item{{kind = .Add_Chip, id = 20, label = "+ A", has_target = true, target = 1}, both[1]}
	view_update(&v, Content{panels = panels[:], toolbar = swapped[:]})
	f, has = view_focus(&v)
	testing.expect(t, has && f == Key{scope = .Toolbar, has_panel = true, panel = 1, role = .Chip_Add, local = 20})
}

@(test)
test_hiding_a_panel_moves_focus_to_its_restore_chip :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	testing.expect(t, view_init(&v, Config{max_panels = 4}, context.allocator) == .Ok)
	view_set_measurer(&v, fx_measurer())
	panels := [2]Panel{{id = 1, height = 100, title = "A"}, {id = 2, height = 100, title = "B"}}
	chips := [1]Item{{kind = .Add_Chip, id = 20, label = "+ A", has_target = true, target = 1}}
	view_load(&v, Content{panels = panels[:], toolbar = chips[:]})
	view_resize(&v, FX_METRICS)
	rect, _ := view_slot_rect(&v, hide_key(1))
	x, y := rect_center(rect)
	ptr(&v, .Move, x, y)
	ptr(&v, .Down, x, y)
	ptr(&v, .Up, x, y)
	f, has := view_focus(&v)
	testing.expect(t, has && f == hide_key(1))
	view_set_visible(&v, 1, false)
	f, has = view_focus(&v)
	testing.expect(t, has && f == Key{scope = .Toolbar, has_panel = true, panel = 1, role = .Chip_Add, local = 20})
}

@(test)
test_leave_from_a_hovered_control_marks_the_frame_dirty :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	fx_view(t, &v, 100, FX_METRICS)
	rect, _ := view_slot_rect(&v, hide_key(1))
	x, y := rect_center(rect)
	ptr(&v, .Move, x, y)
	_, has := view_hover(&v)
	testing.expect(t, has)
	before, _ := view_snapshot(&v)
	testing.expect(t, before.pointer_cursor)
	r := ptr(&v, .Leave, 0, 0)
	testing.expect(t, r.redraw)
	after, _ := view_snapshot(&v)
	testing.expect(t, after.stamp != before.stamp)
	testing.expect(t, !after.has_hover && !after.pointer_cursor)
}

@(test)
test_clip_rect_is_empty_for_a_scrolled_out_control :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	m := FX_METRICS
	m.width = 16 + 16 + 120 // one column
	fx_view(t, &v, 300, m)
	rect, ok := view_clip_rect(&v, hide_key(1))
	testing.expect(t, ok && rect.w > 0 && rect.h > 0)
	view_scroll_to(&v, 1e6)
	off, max_off := view_scroll(&v)
	testing.expect(t, max_off > 0 && off == max_off)
	rect, ok = view_clip_rect(&v, hide_key(1))
	testing.expect(t, ok)
	testing.expect(t, rect.w == 0 || rect.h == 0)
}

@(test)
test_pointer_drag_cancel_publishes_layout_in_the_same_dispatch :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	fx_view(t, &v, 100, FX_METRICS)
	g, _ := view_slot_rect(&v, grip_key(1))
	gx, gy := rect_center(g)
	ptr(&v, .Move, gx, gy)
	ptr(&v, .Down, gx, gy)
	ptr(&v, .Drag, gx + 30, gy + 4)
	// Release outside the viewport cancels. A later snapshot must not change hover or add
	// effects: the layout was already refreshed by the dispatch.
	r := ptr(&v, .Up, -50, -50)
	testing.expect_value(t, v.capture.kind, Capture_Kind.Idle)
	_ = r
	before := v.n_effects
	hv_before, hv_has_before := view_hover(&v)
	_, ok := view_snapshot(&v)
	testing.expect(t, ok)
	hv_after, hv_has_after := view_hover(&v)
	testing.expect_value(t, v.n_effects, before)
	testing.expect(t, hv_has_before == hv_has_after && hv_before == hv_after)
}
