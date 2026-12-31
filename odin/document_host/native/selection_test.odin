#+build darwin
#+test
package document_host_native

import "core:testing"
import "core:math"
import host ".."
import dv "../../document_view"
import rl "../../rich_layout"

@(test)
competing_row_install_retires_native_hit_plan :: proc(t: ^testing.T) {
	h: host.Host
	testing.expect_value(t, host.host_init(&h), host.Error.None)
	defer host.host_destroy(&h)
	testing.expect_value(t, host.bind(&h, dv.Text_Source{text = "ab"}).err, host.Error.None)
	layout: Layout
	testing.expect_value(t, layout_init(&layout), Error.None)
	defer layout_destroy(&layout)
	_, err := layout_host(&layout, &h, 200, 100)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	_, initial := index_at_point(&layout, &h, 0, 0)
	testing.expect(t, initial)
	stops := []host.Stop{{byte = 0, x = 0}, {byte = 1, x = 10}, {byte = 2, x = 20}}
	bad := []host.Row{{y = 0, h = 0, start = 0, end = 2, stops = stops}}
	testing.expect_value(t, host.install_rows(&h, bad), host.Error.Invalid_Data)
	_, after_rejection := index_at_point(&layout, &h, 0, 0)
	testing.expect(t, after_rejection)
	rows := []host.Row{{y = 0, h = 10, start = 0, end = 2, stops = stops}}
	testing.expect_value(t, host.install_rows(&h, rows), host.Error.None)
	_, stale := index_at_point(&layout, &h, 0, 0)
	testing.expect(t, !stale)
	_, err = layout_host(&layout, &h, 200, 100)
	testing.expect_value(t, err, Error.None)
	_, fresh := index_at_point(&layout, &h, 0, 0)
	testing.expect(t, fresh)
}

@(test)
hit_queries_require_latest_successful_layout :: proc(t: ^testing.T) {
	layout: Layout
	testing.expect_value(t, layout_init(&layout), Error.None)
	defer layout_destroy(&layout)
	_, hit_before := index_at_point(&layout, nil, 0, 0)
	testing.expect(t, !hit_before)

	h: host.Host
	testing.expect_value(t, host.host_init(&h), host.Error.None)
	defer host.host_destroy(&h)
	testing.expect_value(t, host.bind(&h, dv.Text_Source{text = "hello"}).err, host.Error.None)
	_, err := layout_host(&layout, &h, 200, 100)
	testing.expect_value(t, err, Error.None)
	_, hit_built := index_at_point(&layout, &h, 0, 0)
	testing.expect(t, hit_built)
	// Invalid coordinates are rejected before the f64-to-f32 conversion.
	bound := host.LATTICE_LIMIT / host.LATTICE
	for point in ([8][2]f64{
		{math.inf_f64(-1), 0}, {math.inf_f64(1), 0},
		{0, math.inf_f64(-1)}, {0, math.inf_f64(1)},
		{-bound, 0}, {bound, 0}, {0, -bound}, {0, bound},
	}) {
		_, hit_invalid := index_at_point(&layout, &h, point.x, point.y)
		testing.expect(t, !hit_invalid)
	}
	_, hit_after_invalid := index_at_point(&layout, &h, 0, 0)
	testing.expect(t, hit_after_invalid)

	// A second live host can have the same source epoch but must not borrow
	// this plan. Keep both hosts alive to isolate lifetime from epoch checks.
	other: host.Host
	testing.expect_value(t, host.host_init(&other), host.Error.None)
	defer host.host_destroy(&other)
	testing.expect_value(t, host.bind(&other, dv.Text_Source{text = "other"}).err, host.Error.None)
	first_stamp, first_ok := host.snapshot(&h)
	other_stamp, other_ok := host.snapshot(&other)
	testing.expect(t, first_ok && other_ok)
	testing.expect_value(t, other_stamp.source_epoch, first_stamp.source_epoch)
	testing.expect(t, host.lifetime(&other) != host.lifetime(&h))
	_, wrong_host := index_at_point(&layout, &other, 0, 0)
	testing.expect(t, !wrong_host)
	_, still_owned := index_at_point(&layout, &h, 0, 0)
	testing.expect(t, still_owned)

	// Identical content is still a new source generation. A cache keyed only
	// by text equality must not allow queries against the old plan.
	testing.expect_value(t, host.bind(&h, dv.Text_Source{text = "hello"}).err, host.Error.None)
	same_text_stamp, same_text_ok := host.snapshot(&h)
	testing.expect(t, same_text_ok)
	testing.expect(t, same_text_stamp.source_epoch != first_stamp.source_epoch)
	_, same_text_stale := index_at_point(&layout, &h, 0, 0)
	testing.expect(t, !same_text_stale)
	_, rebuilt := layout_host(&layout, &h, 200, 100)
	testing.expect_value(t, rebuilt, Error.None)
	_, same_text_fresh := index_at_point(&layout, &h, 0, 0)
	testing.expect(t, same_text_fresh)

	// A metrics change invalidates geometry even when the text and Host are unchanged.
	testing.expect_value(t, host.invalidate_rows(&h), host.Error.None)
	_, invalidated := index_at_point(&layout, &h, 0, 0)
	testing.expect(t, !invalidated)
	_, after_reflow := layout_host(&layout, &h, 120, 100)
	testing.expect_value(t, after_reflow, Error.None)
	_, reflow_hit := index_at_point(&layout, &h, 0, 0)
	testing.expect(t, reflow_hit)

	// Replacing the source invalidates hit queries even before a rebuild.
	testing.expect_value(t, host.bind(&h, dv.Text_Source{text = "🙂\n日本語"}).err, host.Error.None)
	_, stale := index_at_point(&layout, &h, 0, 0)
	testing.expect(t, !stale)

	// A failed attempt against a different host must not expose the old plan.
	empty: host.Host
	_, failed := layout_host(&layout, &empty, 200, 100)
	testing.expect_value(t, failed, Error.Host)
	_, hit_after := index_at_point(&layout, &h, 0, 0)
	testing.expect(t, !hit_after)

	// Recovery must expose the replacement plan, not merely re-enable the
	// original one. Its second line begins after a surrogate pair and LF.
	_, recovered := layout_host(&layout, &h, 200, 100)
	if !testing.expect_value(t, recovered, Error.None) {
		return
	}
	index, hit_recovered := index_at_point(&layout, &h, 0, 30)
	testing.expect(t, hit_recovered)
	testing.expect_value(t, index, 3)
}

@(test)
second_row_uses_utf16_and_reversed_byte_selection :: proc(t: ^testing.T) {
	h: host.Host
	testing.expect_value(t, host.host_init(&h), host.Error.None)
	defer host.host_destroy(&h)
	// The second row starts at UTF-16 offset 3 and UTF-8 byte 5.
	testing.expect_value(t, host.bind(&h, dv.Text_Source{text = "🙂\n日本語"}).err, host.Error.None)
	testing.expect_value(t, host.set_selection16(&h, {3, 2}, true).err, host.Error.None)
	layout: Layout
	testing.expect_value(t, layout_init(&layout), Error.None)
	defer layout_destroy(&layout)
	view, err := layout_host(&layout, &h, 200, 100)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	testing.expect_value(t, view.inputs.selection.anchor, uint(11))
	testing.expect_value(t, view.inputs.selection.head, uint(5))
	testing.expect(t, rl.background_count(view) > 0)
	for i in 0 ..< rl.background_count(view) {
		testing.expect(t, rl.background(view, i).rect.y >= LINE_HEIGHT)
	}
	index, hit := index_at_point(&layout, &h, 0, 30)
	testing.expect(t, hit)
	testing.expect_value(t, index, 3)
	testing.expect_value(t, host.set_selection16(&h, {3, 0}, false).err, host.Error.None)
	fresh, next := layout_host(&layout, &h, 200, 100)
	testing.expect_value(t, next, Error.None)
	testing.expect_value(t, rl.background_count(fresh), 0)
}
