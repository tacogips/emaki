#+build darwin
#+test
package document_host_native

import "core:testing"
import "core:math"
import host ".."
import dv "../../document_view"

// Scrolling invalidates window-coordinate queries until a plan is rebuilt at
// the model's new offset. The rebuilt view must carry that exact offset.
@(test)
layout_tracks_host_scroll :: proc(t: ^testing.T) {
	h: host.Host
	if !testing.expect_value(t, host.host_init(&h), host.Error.None) {
		return
	}
	defer host.host_destroy(&h)
	testing.expect_value(t, host.bind(&h, dv.Text_Source{text = "one\ntwo\nthree"}).err, host.Error.None)
	testing.expect_value(t, host.set_viewport(&h, 1), host.Error.None)
	testing.expect_value(t, host.scroll_to(&h, 0), host.Error.None)
	l: Layout
	if !testing.expect_value(t, layout_init(&l), Error.None) {
		return
	}
	defer layout_destroy(&l)
	view, err := layout_host(&l, &h, 200, 100)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	testing.expect_value(t, view.inputs.scroll_y, f32(0))
	_, ok := index_at_point(&l, &h, 0, 0)
	testing.expect(t, ok)
	testing.expect_value(t, host.scroll_by(&h, 2), host.Error.None)
	top, has_top := host.scroll_top(&h)
	testing.expect(t, has_top && top > 0)
	_, ok = index_at_point(&l, &h, 0, 0)
	testing.expect(t, !ok)
	view, err = layout_host(&l, &h, 200, 100)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, view.inputs.scroll_y, top)
	_, ok = index_at_point(&l, &h, 0, 0)
	testing.expect(t, ok)
}

// A second initialization must not replace a live workspace. Destruction is
// safe for an absent or already-destroyed layout, and permits later reuse.
@(test)
layout_lifecycle_rejects_reinitialization :: proc(t: ^testing.T) {
	testing.expect_value(t, layout_init(nil), Error.Layout)
	layout_destroy(nil)
	l: Layout
	testing.expect_value(t, layout_init(&l), Error.None)
	testing.expect_value(t, layout_init(&l), Error.Layout)
	layout_destroy(&l)
	layout_destroy(&l)
	testing.expect_value(t, layout_init(&l), Error.None)
	layout_destroy(&l)
}

// A deferred row result for the old viewport cannot be installed after a
// resize, even if it arrives after the new native plan is built.
@(test)
layout_resize_retires_old_row_ticket :: proc(t: ^testing.T) {
	h: host.Host
	if !testing.expect_value(t, host.host_init(&h), host.Error.None) {
		return
	}
	defer host.host_destroy(&h)
	testing.expect_value(t, host.bind(&h, dv.Text_Source{text = "hello"}).err, host.Error.None)
	l: Layout
	if !testing.expect_value(t, layout_init(&l), Error.None) {
		return
	}
	defer layout_destroy(&l)
	_, built := layout_host(&l, &h, 200, 100)
	if !testing.expect_value(t, built, Error.None) {
		return
	}
	old, err := host.row_ticket(&h)
	testing.expect_value(t, err, host.Error.None)
	_, resized := layout_host(&l, &h, 100, 100)
	testing.expect_value(t, resized, Error.None)
	testing.expect_value(t, host.install_rows_ticketed(&h, old, nil), host.Error.Obsolete)
}

// A scale change is a metrics change even when logical dimensions are equal.
// Invalid scale inputs do not retire the last valid plan or its ticket.
@(test)
layout_scale_change_retires_old_row_ticket :: proc(t: ^testing.T) {
	h: host.Host
	if !testing.expect_value(t, host.host_init(&h), host.Error.None) {
		return
	}
	defer host.host_destroy(&h)
	testing.expect_value(t, host.bind(&h, dv.Text_Source{text = "hello"}).err, host.Error.None)
	l: Layout
	if !testing.expect_value(t, layout_init(&l), Error.None) {
		return
	}
	defer layout_destroy(&l)
	_, built := layout_host(&l, &h, 200, 100)
	if !testing.expect_value(t, built, Error.None) {
		return
	}
	old, err := host.row_ticket(&h)
	testing.expect_value(t, err, host.Error.None)
	_, invalid := layout_host(&l, &h, 200, 100, scale = math.inf_f32(1))
	testing.expect_value(t, invalid, Error.Layout)
	_, negative_width := layout_host(&l, &h, -1, 100)
	testing.expect_value(t, negative_width, Error.Layout)
	_, negative_height := layout_host(&l, &h, 200, -1)
	testing.expect_value(t, negative_height, Error.Layout)
	current, _ := host.row_ticket(&h)
	testing.expect_value(t, current, old)
	_, hit_ok := index_at_point(&l, &h, 0, 0)
	testing.expect(t, hit_ok)
	_, changed := layout_host(&l, &h, 200, 100, scale = 2)
	testing.expect_value(t, changed, Error.None)
	testing.expect_value(t, host.install_rows_ticketed(&h, old, nil), host.Error.Obsolete)
}

// Returning to the original scale must not revive either earlier ticket.
// Logical dimensions stay fixed throughout, isolating the scale ABA case.
@(test)
layout_scale_round_trip_does_not_revive_tickets :: proc(t: ^testing.T) {
	h: host.Host
	if !testing.expect_value(t, host.host_init(&h), host.Error.None) {
		return
	}
	defer host.host_destroy(&h)
	testing.expect_value(t, host.bind(&h, dv.Text_Source{text = "hello"}).err, host.Error.None)
	l: Layout
	if !testing.expect_value(t, layout_init(&l), Error.None) {
		return
	}
	defer layout_destroy(&l)
	_, first := layout_host(&l, &h, 200, 100, scale = 1)
	if !testing.expect_value(t, first, Error.None) {
		return
	}
	one, err_one := host.row_ticket(&h)
	testing.expect_value(t, err_one, host.Error.None)
	_, second := layout_host(&l, &h, 200, 100, scale = 2)
	if !testing.expect_value(t, second, Error.None) {
		return
	}
	two, err_two := host.row_ticket(&h)
	testing.expect_value(t, err_two, host.Error.None)
	_, third := layout_host(&l, &h, 200, 100, scale = 1)
	if !testing.expect_value(t, third, Error.None) {
		return
	}
	testing.expect_value(t, host.install_rows_ticketed(&h, one, nil), host.Error.Obsolete)
	testing.expect_value(t, host.install_rows_ticketed(&h, two, nil), host.Error.Obsolete)
	_, hit_ok := index_at_point(&l, &h, 0, 0)
	testing.expect(t, hit_ok)
}

// Rejecting reinitialization must preserve the already-built plan; destroying
// and reinitializing must instead discard it until a fresh build succeeds.
@(test)
layout_reinitialization_preserves_live_plan_and_destroy_discards_it :: proc(t: ^testing.T) {
	h: host.Host
	if !testing.expect_value(t, host.host_init(&h), host.Error.None) {
		return
	}
	defer host.host_destroy(&h)
	testing.expect_value(t, host.bind(&h, dv.Text_Source{text = "hello"}).err, host.Error.None)
	l: Layout
	if !testing.expect_value(t, layout_init(&l), Error.None) {
		return
	}
	defer layout_destroy(&l)
	_, built := layout_host(&l, &h, 200, 100)
	if !testing.expect_value(t, built, Error.None) {
		return
	}
	before, hit_before := index_at_point(&l, &h, 0, 0)
	testing.expect(t, hit_before)
	testing.expect_value(t, layout_init(&l), Error.Layout)
	after, hit_after := index_at_point(&l, &h, 0, 0)
	testing.expect(t, hit_after)
	testing.expect_value(t, after, before)
	layout_destroy(&l)
	_, hit_destroyed := index_at_point(&l, &h, 0, 0)
	testing.expect(t, !hit_destroyed)
	if !testing.expect_value(t, layout_init(&l), Error.None) {
		return
	}
	_, hit_unbuilt := index_at_point(&l, &h, 0, 0)
	testing.expect(t, !hit_unbuilt)
	_, rebuilt := layout_host(&l, &h, 200, 100)
	testing.expect_value(t, rebuilt, Error.None)
	recovered, hit_rebuilt := index_at_point(&l, &h, 0, 0)
	testing.expect(t, hit_rebuilt)
	testing.expect_value(t, recovered, before)
}

// A newly attached layout has no knowledge of prior shaping metrics. It must
// retire a ticket captured before attachment even when its first build succeeds.
@(test)
layout_first_attachment_retires_old_row_ticket :: proc(t: ^testing.T) {
	h: host.Host
	if !testing.expect_value(t, host.host_init(&h), host.Error.None) {
		return
	}
	defer host.host_destroy(&h)
	testing.expect_value(t, host.bind(&h, dv.Text_Source{text = "hello"}).err, host.Error.None)
	old, err := host.row_ticket(&h)
	testing.expect_value(t, err, host.Error.None)
	l: Layout
	if !testing.expect_value(t, layout_init(&l), Error.None) {
		return
	}
	defer layout_destroy(&l)
	_, built := layout_host(&l, &h, 200, 100)
	testing.expect_value(t, built, Error.None)
	testing.expect_value(t, host.install_rows_ticketed(&h, old, nil), host.Error.Obsolete)
}

// Reusing a layout for a different Host is a fresh attachment, even at the
// same dimensions; a deferred result for that Host must not survive it.
@(test)
layout_host_switch_retires_new_host_ticket :: proc(t: ^testing.T) {
	a, b: host.Host
	if !testing.expect_value(t, host.host_init(&a), host.Error.None) {
		return
	}
	defer host.host_destroy(&a)
	if !testing.expect_value(t, host.host_init(&b), host.Error.None) {
		return
	}
	defer host.host_destroy(&b)
	testing.expect_value(t, host.bind(&a, dv.Text_Source{text = "first"}).err, host.Error.None)
	testing.expect_value(t, host.bind(&b, dv.Text_Source{text = "second"}).err, host.Error.None)
	l: Layout
	if !testing.expect_value(t, layout_init(&l), Error.None) {
		return
	}
	defer layout_destroy(&l)
	_, first := layout_host(&l, &a, 200, 100)
	if !testing.expect_value(t, first, Error.None) {
		return
	}
	old, err := host.row_ticket(&b)
	testing.expect_value(t, err, host.Error.None)
	_, second := layout_host(&l, &b, 200, 100)
	testing.expect_value(t, second, Error.None)
	testing.expect_value(t, host.install_rows_ticketed(&b, old, nil), host.Error.Obsolete)
}
