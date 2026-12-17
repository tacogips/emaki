#+test
package document_host

import "core:testing"
import dv "../document_view"
import "../heightmap"
import "../lasso"

@(test)
publication_interval_lookup_respects_row_boundaries :: proc(t: ^testing.T) {
	rows := []Stored_Row {
		{start = 0, end = 2},
		{start = 2, end = 4},
		{start = 5, end = 5},
		{start = 6, end = 9},
	}
	testing.expect(t, !indexed_interval(nil, 0, 0))
	testing.expect(t, indexed_interval(rows, 0, 2))
	testing.expect(t, indexed_interval(rows, 2, 4))
	testing.expect(t, indexed_interval(rows, 5, 5))
	testing.expect(t, indexed_interval(rows, 6, 9))
	testing.expect(t, !indexed_interval(rows, 1, 2))
	testing.expect(t, !indexed_interval(rows, 2, 5))
	testing.expect(t, !indexed_interval(rows, 9, 9))
}

@(test)
publication_ticket_supersession_and_configuration_failure :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "abc"}).err, Error.None)
	m := Metrics{width = 100, height = 50, scale = 1}
	testing.expect_value(t, configure(&h, m), Error.None)
	first, e1 := sample(&h)
	testing.expect_value(t, e1, Error.None)
	testing.expect(t, ticket_current(&h, first))
	testing.expect_value(t, configure(&h, Metrics{width = -1, height = 50, scale = 1}), Error.Invalid_Config)
	testing.expect(t, ticket_current(&h, first))
	testing.expect_value(t, configure(&h, Metrics{width = 0.5, height = 50, scale = 1}), Error.Invalid_Config)
	testing.expect_value(t, configure(&h, Metrics{width = 100, height = 0.5, scale = 1}), Error.Invalid_Config)
	testing.expect(t, ticket_current(&h, first))
	second, e2 := sample(&h)
	testing.expect_value(t, e2, Error.None)
	testing.expect(t, !ticket_current(&h, first) && ticket_current(&h, second))
	testing.expect_value(t, configure(&h, m), Error.None)
	testing.expect(t, ticket_current(&h, second))
	testing.expect_value(t, invalidate(&h), Error.None)
	testing.expect(t, !ticket_current(&h, second))
	third, e3 := sample(&h)
	testing.expect_value(t, e3, Error.None)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "replacement"}).err, Error.None)
	testing.expect(t, !ticket_current(&h, third))
}

@(test)
measurement_rejects_heights_that_disagree_with_staged_rows :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "ab\nc"}).err, Error.None)
	testing.expect_value(t, configure(&h, {width = 100, height = 50, scale = 1}), Error.None)
	ticket, _ := sample(&h)
	stops := []Stop{{byte = 0, x = 0}, {byte = 2, x = 20}, {byte = 3, x = 0}, {byte = 4, x = 10}}
	rows := []Row{{y = 0, h = 20, start = 0, end = 2, stops = stops[:2]}, {y = 20, h = 30, start = 3, end = 4, stops = stops[2:]}}
	testing.expect_value(t, stage_rows(&h, ticket, rows), Error.None)
	before, _ := snapshot(&h)
	bad := []heightmap.Text_Update{{line = 0, height = 21}, {line = 1, height = 29}}
	_, err := measure(&h, ticket, bad, true)
	testing.expect_value(t, err, Error.Invalid_Data)
	after, _ := snapshot(&h)
	testing.expect(t, before.generation == after.generation && ticket_current(&h, ticket) && h.s.staged_layout.ok)
	missing := []heightmap.Text_Update{{line = 0, height = 20}}
	_, err = measure(&h, ticket, missing, true)
	testing.expect_value(t, err, Error.Invalid_Data)
	good := []heightmap.Text_Update{{line = 0, height = 20}, {line = 1, height = 30}}
	again: bool
	again, err = measure(&h, ticket, good, true)
	testing.expect_value(t, err, Error.None)
	if again {
		ticket, _ = sample(&h)
		again, err = measure(&h, ticket, good, true)
		testing.expect_value(t, err, Error.None)
	}
	testing.expect(t, !again && h.s.layout_measured)
}

@(test)
staged_measurement_resamples_without_losing_rows :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "abc"}).err, Error.None)
	testing.expect_value(t, configure(&h, {width = 100, height = 50, scale = 1}), Error.None)
	ticket, _ := sample(&h)
	stops := []Stop{{byte = 0, x = 0}, {byte = 3, x = 30}}
	rows := []Row{{y = 0, h = 37, start = 0, end = 3, stops = stops}}
	testing.expect_value(t, stage_rows(&h, ticket, rows), Error.None)
	bad := []heightmap.Text_Update{{line = 1, height = 37}}
	_, err := measure(&h, ticket, bad, true)
	testing.expect_value(t, err, Error.Invalid_Data)
	testing.expect(t, ticket_current(&h, ticket) && h.s.staged_layout.ok)
	updates := []heightmap.Text_Update{{line = 0, height = 37}}
	again, e := measure(&h, ticket, updates, true)
	testing.expect_value(t, e, Error.None)
	testing.expect(t, again && !ticket_current(&h, ticket))
	_, stale := measure(&h, ticket, updates, true)
	testing.expect_value(t, stale, Error.Obsolete)
	next, ne := sample(&h)
	testing.expect_value(t, ne, Error.None)
	testing.expect(t, h.s.staged_layout.ok)
	again, e = measure(&h, next, updates, true)
	testing.expect_value(t, e, Error.None)
	testing.expect(t, !again && ticket_current(&h, next))
	at, hit_err := hit(&h, 30, 5)
	testing.expect_value(t, hit_err, Error.None)
	testing.expect_value(t, at, uint(3))
	// A late measurement from the preceding pass cannot retire the new index.
	_, stale = measure(&h, ticket, updates, true)
	testing.expect_value(t, stale, Error.Obsolete)
	at, hit_err = hit(&h, 30, 5)
	testing.expect_value(t, hit_err, Error.None)
	testing.expect_value(t, at, uint(3))
}

@(test)
superseding_samples_preserve_compatible_staging :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "abc"}).err, Error.None)
	testing.expect_value(t, configure(&h, {width = 100, height = 50, scale = 1}), Error.None)
	first, e := sample(&h)
	testing.expect_value(t, e, Error.None)
	stops := []Stop{{byte = 0, x = 0}, {byte = 3, x = 30}}
	rows := []Row{{y = 0, h = 20, start = 0, end = 3, stops = stops}}
	testing.expect_value(t, stage_rows(&h, first, rows), Error.None)
	second: Ticket
	second, e = sample(&h)
	testing.expect_value(t, e, Error.None)
	third: Ticket
	third, e = sample(&h)
	testing.expect_value(t, e, Error.None)
	updates := []heightmap.Text_Update{{line = 0, height = 20}}
	_, e = measure(&h, first, updates, true)
	testing.expect_value(t, e, Error.Obsolete)
	_, e = measure(&h, second, updates, true)
	testing.expect_value(t, e, Error.Obsolete)
	testing.expect(t, h.s.staged_layout.ok && ticket_current(&h, third))
	again: bool
	again, e = measure(&h, third, updates, true)
	testing.expect_value(t, e, Error.None)
	if again {
		third, e = sample(&h)
		testing.expect_value(t, e, Error.None)
		again, e = measure(&h, third, updates, true)
		testing.expect_value(t, e, Error.None)
	}
	testing.expect(t, !again && h.s.layout_measured)
}

@(test)
sampled_rows_are_staged_atomically :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "abc"}).err, Error.None)
	testing.expect_value(t, configure(&h, {width = 100, height = 50, scale = 1}), Error.None)
	stops := []Stop{{byte = 0, x = 0}, {byte = 3, x = 30}}
	rows := []Row{{y = 0, h = 10, start = 0, end = 3, stops = stops}}
	testing.expect_value(t, install_rows(&h, rows), Error.None)
	old, _ := sample(&h)
	current, _ := sample(&h)
	testing.expect_value(t, stage_rows(&h, old, rows), Error.Obsolete)
	testing.expect_value(t, stage_rows(&h, current, nil), Error.Invalid_Data)
	testing.expect(t, ticket_current(&h, current))
	testing.expect_value(t, stage_rows(&h, current, rows), Error.None)
	testing.expect(t, ticket_current(&h, current) && h.s.staged_layout.ok)
	testing.expect_value(t, stage_rows(&h, current, rows), Error.Invalid_Data)
	at, e := hit(&h, 30, 5)
	testing.expect_value(t, e, Error.None)
	testing.expect_value(t, at, uint(3))
	testing.expect_value(t, invalidate(&h), Error.None)
	testing.expect(t, !h.s.staged_layout.ok)
}

@(test)
sampled_rows_require_both_boundary_stops :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "abc"}).err, Error.None)
	testing.expect_value(t, configure(&h, {width = 100, height = 50, scale = 1}), Error.None)
	ticket, _ := sample(&h)
	stops := []Stop{{byte = 3, x = 0}, {byte = 1, x = 10}, {byte = 0, x = 20}}
	rows := []Row{{y = 0, h = 20, start = 0, end = 3, stops = stops[:2]}}
	testing.expect_value(t, stage_rows(&h, ticket, rows), Error.Invalid_Data)
	rows[0].stops = stops[1:]
	testing.expect_value(t, stage_rows(&h, ticket, rows), Error.Invalid_Data)
	testing.expect(t, ticket_current(&h, ticket) && !h.s.staged_layout.ok)
	// Reversed visual order is valid, as in a right-to-left row.
	rows[0].stops = stops
	testing.expect_value(t, stage_rows(&h, ticket, rows), Error.None)
}

@(test)
published_frame_is_ticketed_and_failure_retires_it :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "abc"}).err, Error.None)
	testing.expect_value(t, configure(&h, {width = 100, height = 50, scale = 1}), Error.None)
	ticket, _ := sample(&h)
	stops := []Stop{{byte = 0, x = 0}, {byte = 3, x = 30}}
	rows := []Row{{y = 0, h = 20, start = 0, end = 3, stops = stops}}
	testing.expect_value(t, stage_rows(&h, ticket, rows), Error.None)
	updates := []heightmap.Text_Update{{line = 0, height = 20}}
	again, e := measure(&h, ticket, updates, true)
	testing.expect_value(t, e, Error.None)
	if again {
		ticket, _ = sample(&h)
		again, e = measure(&h, ticket, updates, true)
		testing.expect_value(t, e, Error.None)
	}
	testing.expect(t, !again)
	runs := []dv.Run{{from = 0, to = 3, box = lasso.Box{0, 0, 30, 20}}}
	visible := []dv.Layout_Row{{line = 0, from = 0, to = 3, box = lasso.Box{0, 0, 30, 20}, runs = runs}}
	geometry := Geometry{viewport = {0, 0, 100, 50}, rows = visible}
	// A clip may narrow the panel but must not expand it. Rejection consumes
	// the current attempt, and a fresh sample can still publish valid geometry.
	_, outside := publish(&h, ticket, Geometry{viewport = {-1, 0, 100, 50}, rows = visible})
	testing.expect_value(t, outside, Error.Invalid_Data)
	testing.expect(t, !ticket_current(&h, ticket))
	ticket, _ = sample(&h)
	_, outside = publish(&h, ticket, Geometry{viewport = {0, 0, 101, 50}, rows = visible})
	testing.expect_value(t, outside, Error.Invalid_Data)
	testing.expect(t, !ticket_current(&h, ticket))
	ticket, _ = sample(&h)
	stamp, pe := publish(&h, ticket, geometry)
	testing.expect_value(t, pe, Error.None)
	f, ok := frame(&h, stamp)
	testing.expect(t, ok && len(f.targets) == 1)
	block, block_ok := block_text(&h, stamp, 0)
	testing.expect(t, block_ok && block == "abc")
	_, block_ok = block_text(&h, stamp, 1)
	testing.expect(t, !block_ok)
	wrong := stamp
	wrong.combined += 1
	_, block_ok = block_text(&h, wrong, 0)
	testing.expect(t, !block_ok)
	_, stale := publish(&h, ticket, geometry)
	testing.expect_value(t, stale, Error.Obsolete)
	_, ok = frame(&h, stamp)
	testing.expect(t, ok)
	next, _ := sample(&h)
	_, ok = frame(&h, stamp)
	testing.expect(t, !ok)
	_, block_ok = block_text(&h, stamp, 0)
	testing.expect(t, !block_ok)
	visible[0].to = 2
	_, bad := publish(&h, next, geometry)
	testing.expect_value(t, bad, Error.Invalid_Data)
	testing.expect(t, !ticket_current(&h, next))
	// A valid indexed interval cannot be relabelled as another logical line.
	visible[0].to = 3
	visible[0].line = 1
	next, _ = sample(&h)
	_, bad = publish(&h, next, geometry)
	testing.expect_value(t, bad, Error.Invalid_Data)
	testing.expect(t, !ticket_current(&h, next))
	// An otherwise valid row cannot be published twice as two targets.
	visible[0].line = 0
	duplicate := []dv.Layout_Row{visible[0], visible[0]}
	next, _ = sample(&h)
	_, bad = publish(&h, next, Geometry{viewport = geometry.viewport, rows = duplicate})
	testing.expect_value(t, bad, Error.Invalid_Data)
	testing.expect(t, !ticket_current(&h, next))
	// The model clips each run independently, so a run outside its row must
	// be rejected before it can become a lasso target elsewhere in the pane.
	runs[0].box = lasso.Box{0, 0, 31, 20}
	next, _ = sample(&h)
	_, bad = publish(&h, next, geometry)
	testing.expect_value(t, bad, Error.Invalid_Data)
	testing.expect(t, !ticket_current(&h, next))
	runs[0].box = lasso.Box{10, 0, 5, 20}
	next, _ = sample(&h)
	_, bad = publish(&h, next, geometry)
	testing.expect_value(t, bad, Error.Invalid_Data)
	testing.expect(t, !ticket_current(&h, next))
	// Matching bytes cannot certify a target displaced from its measured band.
	runs[0].box = lasso.Box{0, 10, 30, 30}
	visible[0].box = lasso.Box{0, 10, 30, 30}
	next, _ = sample(&h)
	_, bad = publish(&h, next, geometry)
	testing.expect_value(t, bad, Error.Invalid_Data)
	testing.expect(t, !ticket_current(&h, next))
	visible[0].box = lasso.Box{0, 0, 30, 20}
	runs[0].box = visible[0].box
	// Read-only presentation has no marked text. The model would otherwise
	// silently omit a composing run from its published selection targets.
	runs[0].composing = true
	next, _ = sample(&h)
	_, bad = publish(&h, next, geometry)
	testing.expect_value(t, bad, Error.Invalid_Data)
	testing.expect(t, !ticket_current(&h, next))
	runs[0].composing = false
	next, _ = sample(&h)
	stamp, pe = publish(&h, next, geometry)
	testing.expect_value(t, pe, Error.None)
	f, ok = frame(&h, stamp)
	testing.expect(t, ok && len(f.targets) == 1)
}

@(test)
publication_rejects_unmeasured_staging_over_active_rows :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "abc"}).err, Error.None)
	testing.expect_value(t, configure(&h, {width = 100, height = 50, scale = 1}), Error.None)
	stops := []Stop{{byte = 0, x = 0}, {byte = 3, x = 30}}
	rows := []Row{{y = 0, h = 20, start = 0, end = 3, stops = stops}}
	ticket, _ := sample(&h)
	testing.expect_value(t, stage_rows(&h, ticket, rows), Error.None)
	updates := []heightmap.Text_Update{{line = 0, height = 20}}
	again, e := measure(&h, ticket, updates, true)
	testing.expect_value(t, e, Error.None)
	if again {
		ticket, _ = sample(&h)
		again, e = measure(&h, ticket, updates, true)
		testing.expect_value(t, e, Error.None)
	}
	testing.expect(t, !again)
	runs := []dv.Run{{from = 0, to = 3, box = lasso.Box{0, 0, 30, 20}}}
	visible := []dv.Layout_Row{{line = 0, from = 0, to = 3, box = lasso.Box{0, 0, 30, 20}, runs = runs}}
	geometry := Geometry{viewport = {0, 0, 100, 50}, rows = visible}
	_, e = publish(&h, ticket, geometry)
	testing.expect_value(t, e, Error.None)

	next, _ := sample(&h)
	testing.expect_value(t, stage_rows(&h, next, rows), Error.None)
	_, e = publish(&h, next, geometry)
	testing.expect_value(t, e, Error.Needs_Layout)
	testing.expect(t, !ticket_current(&h, next))
}

@(test)
publication_rejects_legacy_unmeasured_rows :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "abc"}).err, Error.None)
	testing.expect_value(t, configure(&h, {width = 100, height = 50, scale = 1}), Error.None)
	stops := []Stop{{byte = 0, x = 0}, {byte = 3, x = 30}}
	rows := []Row{{y = 0, h = 20, start = 0, end = 3, stops = stops}}
	testing.expect_value(t, install_rows(&h, rows), Error.None)
	ticket, e := sample(&h)
	testing.expect_value(t, e, Error.None)
	visible := []dv.Layout_Row{{line = 0, from = 0, to = 3, box = lasso.Box{0, 0, 30, 20}}}
	_, e = publish(&h, ticket, Geometry{viewport = {0, 0, 100, 50}, rows = visible})
	testing.expect_value(t, e, Error.Needs_Layout)
	testing.expect(t, !ticket_current(&h, ticket))
}

@(test)
publication_checks_wrap_identity_across_clipped_rows :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "abcd"}).err, Error.None)
	testing.expect_value(t, configure(&h, {width = 100, height = 40, scale = 1}), Error.None)
	ticket, err := sample(&h)
	testing.expect_value(t, err, Error.None)
	stops := []Stop{{byte = 0, x = 0}, {byte = 2, x = 20}, {byte = 2, x = 0}, {byte = 4, x = 20}}
	rows := []Row{{y = 0, h = 20, start = 0, end = 2, stops = stops[:2]}, {y = 20, h = 20, start = 2, end = 4, stops = stops[2:]}}
	testing.expect_value(t, stage_rows(&h, ticket, rows), Error.None)
	updates := []heightmap.Text_Update{{line = 0, height = 40}}
	again: bool
	again, err = measure(&h, ticket, updates, true)
	testing.expect_value(t, err, Error.None)
	if again {
		ticket, err = sample(&h)
		testing.expect_value(t, err, Error.None)
		again, err = measure(&h, ticket, updates, true)
		testing.expect_value(t, err, Error.None)
	}
	testing.expect(t, !again)
	visible := []dv.Layout_Row{{line = 0, wrap_index = 0, from = 2, to = 4, box = {0, 20, 20, 40}}}
	geometry := Geometry{viewport = {0, 20, 100, 40}, rows = visible}
	_, err = publish(&h, ticket, geometry)
	testing.expect_value(t, err, Error.Invalid_Data)
	testing.expect(t, !ticket_current(&h, ticket))
	ticket, err = sample(&h)
	testing.expect_value(t, err, Error.None)
	visible[0].wrap_index = 1
	_, err = publish(&h, ticket, geometry)
	testing.expect_value(t, err, Error.None)
}

@(test)
publication_rejects_missing_visible_rows :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "ab\ncd"}).err, Error.None)
	testing.expect_value(t, configure(&h, {width = 100, height = 50, scale = 1}), Error.None)
	ticket, _ := sample(&h)
	stops := []Stop{{byte = 0, x = 0}, {byte = 2, x = 20}, {byte = 3, x = 0}, {byte = 5, x = 20}}
	rows := []Row{{y = 0, h = 20, start = 0, end = 2, stops = stops[:2]}, {y = 20, h = 20, start = 3, end = 5, stops = stops[2:]}}
	testing.expect_value(t, stage_rows(&h, ticket, rows), Error.None)
	updates := []heightmap.Text_Update{{line = 0, height = 20}, {line = 1, height = 20}}
	again, e := measure(&h, ticket, updates, true)
	testing.expect_value(t, e, Error.None)
	if again {
		ticket, _ = sample(&h)
		again, e = measure(&h, ticket, updates, true)
		testing.expect_value(t, e, Error.None)
	}
	testing.expect(t, !again)
	visible := []dv.Layout_Row{{line = 0, from = 0, to = 2, box = {0, 0, 20, 20}}, {line = 1, from = 3, to = 5, box = {0, 20, 20, 40}}}
	_, e = publish(&h, ticket, Geometry{viewport = {0, 0, 100, 50}, rows = visible[:1]})
	testing.expect_value(t, e, Error.Invalid_Data)
	testing.expect(t, !ticket_current(&h, ticket))
	ticket, e = sample(&h)
	testing.expect_value(t, e, Error.None)
	_, e = publish(&h, ticket, Geometry{viewport = {0, 0, 100, 50}, rows = visible})
	testing.expect_value(t, e, Error.None)
}

@(test)
legacy_viewport_setter_retires_sample_and_updates_metrics :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "abc"}).err, Error.None)
	testing.expect_value(t, configure(&h, {width = 100, height = 50, scale = 1}), Error.None)
	ticket, err := sample(&h)
	testing.expect_value(t, err, Error.None)
	stops := []Stop{{byte = 0, x = 0}, {byte = 3, x = 30}}
	rows := []Row{{y = 0, h = 20, start = 0, end = 3, stops = stops}}
	testing.expect_value(t, stage_rows(&h, ticket, rows), Error.None)
	testing.expect_value(t, set_viewport(&h, -1), Error.Invalid_Data)
	testing.expect(t, ticket_current(&h, ticket) && h.s.staged_layout.ok)
	// The compatibility setter must enforce the same minimum panel height as
	// configure, without retiring an in-flight sample on rejection.
	testing.expect_value(t, set_viewport(&h, 0.5), Error.Invalid_Data)
	testing.expect(t, ticket_current(&h, ticket) && h.s.staged_layout.ok)
	testing.expect_value(t, h.s.metrics.height, f32(50))
	testing.expect_value(t, set_viewport(&h, 60), Error.None)
	testing.expect(t, !ticket_current(&h, ticket) && !h.s.staged_layout.ok)
	testing.expect_value(t, h.s.metrics.height, f32(60))
	fresh, fresh_err := sample(&h)
	testing.expect_value(t, fresh_err, Error.None)
	testing.expect_value(t, stage_rows(&h, ticket, rows), Error.Obsolete)
	testing.expect_value(t, configure(&h, {width = 100, height = 60, scale = 1}), Error.None)
	testing.expect(t, ticket_current(&h, fresh))
}
