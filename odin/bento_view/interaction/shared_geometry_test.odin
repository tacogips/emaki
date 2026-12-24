#+test
package bento_interaction

// Where the tooltip goes when it does not fit below its control, and which rectangle owns a
// shared edge. Expected values are written out here from the rules, not read from the code.

import "core:testing"

@(test)
test_tooltip_flips_above_and_fits_a_short_window :: proc(t: ^testing.T) {
	v: View
	defer view_destroy(&v)
	items := [1]Item{{kind = .Icon_Button, id = 7, icon = .Search, description = "Search"}}
	panels := [1]Panel{{id = 1, height = 200, title = "A", items = items[:]}}
	testing.expect_value(t, view_init(&v, Config{max_panels = 8}, context.allocator), Status.Ok)
	view_set_measurer(&v, fx_measurer())
	testing.expect_value(t, view_load(&v, Content{panels = panels[:]}).status, Status.Ok)
	at :: proc(t: ^testing.T, v: ^View, height: f32) -> (button, tip: Rect) {
		m := FX_METRICS
		m.height = height
		testing.expect_value(t, view_resize(v, m).status, Status.Ok)
		ok: bool
		button, ok = view_slot_rect(v, Key{scope = .Panel, has_panel = true, panel = 1, role = .Icon_Button, local = 7})
		testing.expect(t, ok)
		ptr(v, .Leave, 0, 0)
		x, y := rect_center(button)
		ptr(v, .Move, x, y)
		snap, _ := view_snapshot(v)
		testing.expect(t, snap.tooltip.active)
		return button, snap.tooltip.rect
	}
	// The box is 26 points high and 4 points from the button.
	b, tip := at(t, &v, 600)
	below, above := b.y + b.h + 4, b.y - 4 - 26
	testing.expect(t, above >= 0, "the button leaves room above")
	testing.expect_value(t, tip.y, below)
	_, tip = at(t, &v, below + 26) // the last height with room below
	testing.expect_value(t, tip.y, below)
	_, tip = at(t, &v, below + 25)
	testing.expect_value(t, tip.y, above)
	testing.expect_value(t, tip.h, 26)
}

@(test)
test_shared_edge_belongs_to_one_rectangle :: proc(t: ^testing.T) {
	left, right := Rect{10, 20, 30, 40}, Rect{40, 20, 30, 40}
	testing.expect(t, rect_contains(left, 10, 20) && rect_contains(left, 39, 59))
	testing.expect(t, !rect_contains(left, 40, 30) && rect_contains(right, 40, 30))
	testing.expect(t, !rect_contains(left, 15, 60) && !rect_contains(right, 70, 30))
	testing.expect_value(t, rect_intersect(left, right), Rect{})
	testing.expect_value(t, rect_intersect(left, Rect{35, 0, 30, 25}), Rect{35, 20, 5, 5})
}
