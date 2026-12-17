#+test
package document_host

import "core:testing"
import dv "../document_view"
import "../heightmap"
import "../lasso"
import "../rich"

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

// settle_measure drives one changed pass plus its stable confirmation.
@(private)
settle_measure :: proc(t: ^testing.T, h: ^Host, ticket: Ticket, updates: []heightmap.Text_Update) -> Ticket {
	again, err := measure(h, ticket, updates, true)
	testing.expect_value(t, err, Error.None)
	current := ticket
	if again {
		sample_err: Error
		current, sample_err = sample(h)
		testing.expect_value(t, sample_err, Error.None)
		again, err = measure(h, current, updates, true)
		testing.expect_value(t, err, Error.None)
	}
	testing.expect(t, !again)
	return current
}

@(test)
below_line_media_stack_two_on_one_wrapped_line :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	// Line 0 wraps in two rows and carries two markers (bytes 1..4 and 5..8);
	// line 1 follows the reserved media. Items are supplied in reverse
	// document order; the stack must still be in document order.
	body := "a￼b￼c\nde"
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	items := []rich.Rich_Element{
		{id = 7, pos = 5, display = .Block, media = rich.Image{src = "wide"}, metrics = {width = 200, height = 50}},
		{id = 3, pos = 1, display = .Inline, media = rich.Image{src = "small"}, metrics = {width = 40.5, height = 10.2}},
	}
	testing.expect_value(t, rich.store_restore(&store, body, nil, nil, items), rich.Error.None)
	testing.expect_value(t, bind(&h, dv.Rich_Source{text = body, store = &store}).err, Error.None)
	rich.store_destroy(&store) // the Host clone must survive the producer
	testing.expect_value(t, configure(&h, {width = 100, height = 100, scale = 1, fit = true}), Error.None)
	stops0 := []Stop{{byte = 0, x = 0}, {byte = 5, x = 50}}
	stops1 := []Stop{{byte = 5, x = 0}, {byte = 9, x = 30}}
	stops2 := []Stop{{byte = 10, x = 0}, {byte = 12, x = 20}}
	rows := []Row{
		{y = 0, h = 20, start = 0, end = 5, stops = stops0},
		{y = 20, h = 20, start = 5, end = 9, stops = stops1},
		{y = 75, h = 20, start = 10, end = 12, stops = stops2},
	}
	ticket, err := sample(&h)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, stage_rows(&h, ticket, rows), Error.None)
	// Fitted once: 40x10 stays, 200x50 shrinks to 100x25, stacked below the
	// last wrap (y=40) in document order with x=0.
	slots := h.s.staged_layout.media
	testing.expect_value(t, len(slots), 2)
	if len(slots) == 2 {
		testing.expect(t, slots[0].id == 3 && slots[0].line == 0 && slots[0].marker_from == 1 && slots[0].marker_to == 4 &&
			slots[0].y == 40 && slots[0].w == 40 && slots[0].h == 10)
		testing.expect(t, slots[1].id == 7 && slots[1].line == 0 && slots[1].marker_from == 5 && slots[1].marker_to == 8 &&
			slots[1].y == 50 && slots[1].w == 100 && slots[1].h == 25)
	}
	// Text-only heights and a later line at the text bottom both roll back:
	// no model change, ticket and staged slots intact.
	before, _ := snapshot(&h)
	_, err = measure(&h, ticket, []heightmap.Text_Update{{line = 0, height = 40}, {line = 1, height = 20}}, true)
	testing.expect_value(t, err, Error.Invalid_Data)
	after, _ := snapshot(&h)
	testing.expect(t, before.generation == after.generation && ticket_current(&h, ticket) && len(h.s.staged_layout.media) == 2)
	_, err = measure(&h, ticket, []heightmap.Text_Update{{line = 0, height = 75}, {line = 1, height = 21}}, true)
	testing.expect_value(t, err, Error.Invalid_Data)
	testing.expect(t, ticket_current(&h, ticket))
	ticket = settle_measure(t, &h, ticket, []heightmap.Text_Update{{line = 0, height = 75}, {line = 1, height = 20}})
	// Publication requires exactly the visible slots in order, clipped.
	run0 := []dv.Run{{from = 0, to = 5, box = {0, 0, 50, 20}}}
	run1 := []dv.Run{{from = 5, to = 9, box = {0, 20, 30, 40}}}
	run2 := []dv.Run{{from = 10, to = 12, box = {0, 75, 20, 80}}}
	visible := []dv.Layout_Row{
		{line = 0, wrap_index = 0, from = 0, to = 5, box = {0, 0, 50, 20}, runs = run0},
		{line = 0, wrap_index = 1, from = 5, to = 9, box = {0, 20, 30, 40}, runs = run1},
		{line = 1, wrap_index = 0, from = 10, to = 12, box = {0, 75, 20, 80}, runs = run2},
	}
	good_media := []dv.Media{{id = 3, box = {0, 40, 40, 50}}, {id = 7, box = {0, 50, 100, 75}}}
	viewport := lasso.Box{0, 0, 100, 80}
	_, err = publish(&h, ticket, Geometry{viewport = viewport, rows = visible})
	testing.expect_value(t, err, Error.Invalid_Data) // visible media omitted
	ticket, _ = sample(&h)
	swapped := []dv.Media{good_media[1], good_media[0]}
	_, err = publish(&h, ticket, Geometry{viewport = viewport, rows = visible, media = swapped})
	testing.expect_value(t, err, Error.Invalid_Data)
	ticket, _ = sample(&h)
	bad_box := []dv.Media{{id = 3, box = {0, 40, 40, 50}}, {id = 7, box = {0, 50, 100, 76}}}
	_, err = publish(&h, ticket, Geometry{viewport = viewport, rows = visible, media = bad_box})
	testing.expect_value(t, err, Error.Invalid_Data)
	ticket, _ = sample(&h)
	stamp, perr := publish(&h, ticket, Geometry{viewport = viewport, rows = visible, media = good_media})
	testing.expect_value(t, perr, Error.None)
	f, fok := frame(&h, stamp)
	testing.expect(t, fok && len(f.targets) == 5)
	if fok && len(f.targets) == 5 {
		testing.expect(t, f.targets[3].kind == .Media && f.targets[3].id == 3 && f.targets[3].box == lasso.Box{0, 40, 40, 50})
		testing.expect(t, f.targets[4].kind == .Media && f.targets[4].id == 7 && f.targets[4].box == lasso.Box{0, 50, 100, 75})
	}
	// A later line staged at the text bottom (ignoring reserved media) is
	// rejected at measure without disturbing the ticket or generation.
	testing.expect_value(t, invalidate(&h), Error.None)
	bad_rows := []Row{rows[0], rows[1], {y = 40, h = 20, start = 10, end = 12, stops = stops2}}
	ticket, err = sample(&h)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, stage_rows(&h, ticket, bad_rows), Error.None)
	gen_before, _ := snapshot(&h)
	_, err = measure(&h, ticket, []heightmap.Text_Update{{line = 0, height = 75}, {line = 1, height = 20}}, true)
	testing.expect_value(t, err, Error.Invalid_Data)
	gen_after, _ := snapshot(&h)
	testing.expect(t, gen_before.generation == gen_after.generation && ticket_current(&h, ticket))
	// An invalid rich replacement (sub-point natural height) rolls back:
	// text, generation and cloned elements are unchanged.
	bad_store: rich.Rich_Store
	rich.store_init(&bad_store)
	defer rich.store_destroy(&bad_store)
	bad_items := []rich.Rich_Element{{id = 9, pos = 1, display = .Block, media = rich.Image{src = "x"}, metrics = {width = 10, height = 0.5}}}
	testing.expect_value(t, rich.store_restore(&bad_store, body, nil, nil, bad_items), rich.Error.None)
	testing.expect_value(t, bind(&h, dv.Rich_Source{text = body, store = &bad_store}).err, Error.Invalid_Data)
	body_now, body_ok := text(&h)
	testing.expect(t, body_ok && body_now == body)
	els, els_ok := rich_elements(&h)
	testing.expect(t, els_ok && len(els) == 2 && els[0].id == 7 && els[1].id == 3)
	// Without fit, natural sizes are reserved: 200x50 stays 200x50 and the
	// next line moves to y=100.
	testing.expect_value(t, configure(&h, {width = 100, height = 100, scale = 1, fit = false}), Error.None)
	rows_unfit := []Row{rows[0], rows[1], {y = 100, h = 20, start = 10, end = 12, stops = stops2}}
	ticket, err = sample(&h)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, stage_rows(&h, ticket, rows_unfit), Error.None)
	ticket = settle_measure(t, &h, ticket, []heightmap.Text_Update{{line = 0, height = 100}, {line = 1, height = 20}})
	active, active_ok := media_slots(&h)
	testing.expect(t, active_ok && len(active) == 2)
	if active_ok && len(active) == 2 {
		testing.expect(t, active[1].id == 7 && active[1].y == 50 && active[1].w == 200 && active[1].h == 50)
	}
	// The view was pinned to the end when the content fit. After the
	// stack grows to 120px, the first wrap is completely above the pane.
	top, _ := dv.scroll_top(&h.s.view)
	testing.expect_value(t, top, f32(20))
	bottom_run := []dv.Run{{from = 5, to = 9, box = {0, 0, 30, 20}}}
	last_run := []dv.Run{{from = 10, to = 12, box = {0, 80, 20, 100}}}
	unfit_rows := []dv.Layout_Row{
		{line = 0, wrap_index = 1, from = 5, to = 9, box = {0, 0, 30, 20}, runs = bottom_run},
		{line = 1, wrap_index = 0, from = 10, to = 12, box = {0, 80, 20, 100}, runs = last_run},
	}
	unfit_media := []dv.Media{{id = 3, box = {0, 20, 40, 30}}, {id = 7, box = {0, 30, 100, 80}}}
	stamp, perr = publish(&h, ticket, Geometry{viewport = {0, 0, 100, 100}, rows = unfit_rows, media = unfit_media})
	testing.expect_value(t, perr, Error.None)
	f, fok = frame(&h, stamp)
	testing.expect(t, fok && len(f.targets) == 4 && f.targets[3].id == 7 && f.targets[3].box == unfit_media[1].box)
	// Plain replacement clears the stack and publishes text-only again.
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "xy"}).err, Error.None)
	_, els_ok = rich_elements(&h)
	testing.expect(t, !els_ok)
	testing.expect_value(t, configure(&h, {width = 100, height = 50, scale = 1}), Error.None)
	plain_stops := []Stop{{byte = 0, x = 0}, {byte = 2, x = 20}}
	plain_rows := []Row{{y = 0, h = 20, start = 0, end = 2, stops = plain_stops}}
	ticket, err = sample(&h)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, stage_rows(&h, ticket, plain_rows), Error.None)
	testing.expect(t, len(h.s.staged_layout.media) == 0)
	ticket = settle_measure(t, &h, ticket, []heightmap.Text_Update{{line = 0, height = 20}})
	plain_run := []dv.Run{{from = 0, to = 2, box = {0, 0, 20, 20}}}
	plain_visible := []dv.Layout_Row{{line = 0, from = 0, to = 2, box = {0, 0, 20, 20}, runs = plain_run}}
	stamp, perr = publish(&h, ticket, Geometry{viewport = {0, 0, 100, 50}, rows = plain_visible})
	testing.expect_value(t, perr, Error.None)
	f, fok = frame(&h, stamp)
	testing.expect(t, fok && len(f.targets) == 1 && f.targets[0].kind == .Text)
	// Rebinding rich with media only on a later line derives its stack below
	// that line, after the text-only first line.
	body2 := "ab\nc￼d"
	store2: rich.Rich_Store
	rich.store_init(&store2)
	defer rich.store_destroy(&store2)
	items2 := []rich.Rich_Element{{id = 11, pos = 4, display = .Block, media = rich.Image{src = "late"}, metrics = {width = 10, height = 5}}}
	testing.expect_value(t, rich.store_restore(&store2, body2, nil, nil, items2), rich.Error.None)
	testing.expect_value(t, bind(&h, dv.Rich_Source{text = body2, store = &store2}).err, Error.None)
	testing.expect_value(t, configure(&h, {width = 100, height = 50, scale = 1, fit = true}), Error.None)
	late_stops0 := []Stop{{byte = 0, x = 0}, {byte = 2, x = 20}}
	late_stops1 := []Stop{{byte = 3, x = 0}, {byte = 8, x = 30}}
	late_rows := []Row{
		{y = 0, h = 20, start = 0, end = 2, stops = late_stops0},
		{y = 20, h = 20, start = 3, end = 8, stops = late_stops1},
	}
	ticket, err = sample(&h)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, stage_rows(&h, ticket, late_rows), Error.None)
	late_slots := h.s.staged_layout.media
	testing.expect(t, len(late_slots) == 1 && late_slots[0].id == 11 && late_slots[0].line == 1 && late_slots[0].y == 40 && late_slots[0].h == 5)
	ticket = settle_measure(t, &h, ticket, []heightmap.Text_Update{{line = 0, height = 20}, {line = 1, height = 25}})
	testing.expect(t, ticket_current(&h, ticket))
}

@(test)
work_counters_count_publication_operations_deterministically :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "abc"}).err, Error.None)
	testing.expect_value(t, configure(&h, {width = 100, height = 50, scale = 1}), Error.None)
	base, base_ok := stats(&h)
	testing.expect(t, base_ok && base == Stats{})
	// A rejected measure (heights disagree) never reaches the model.
	ticket, _ := sample(&h)
	stops := []Stop{{byte = 0, x = 0}, {byte = 3, x = 30}}
	rows := []Row{{y = 0, h = 20, start = 0, end = 3, stops = stops}}
	testing.expect_value(t, stage_rows(&h, ticket, rows), Error.None)
	_, err := measure(&h, ticket, []heightmap.Text_Update{{line = 0, height = 21}}, true)
	testing.expect_value(t, err, Error.Invalid_Data)
	mid, _ := stats(&h)
	testing.expect_value(t, mid.measures, u64(0))
	testing.expect_value(t, mid.stages, u64(1))
	testing.expect_value(t, mid.installs, u64(1))
	testing.expect_value(t, mid.samples, u64(1))
	ticket = settle_measure(t, &h, ticket, []heightmap.Text_Update{{line = 0, height = 20}})
	after_measure, _ := stats(&h)
	testing.expect(t, after_measure.measures >= 1 && after_measure.publications == 0)
	runs := []dv.Run{{from = 0, to = 3, box = lasso.Box{0, 0, 30, 20}}}
	visible := []dv.Layout_Row{{line = 0, from = 0, to = 3, box = lasso.Box{0, 0, 30, 20}, runs = runs}}
	_, perr := publish(&h, ticket, Geometry{viewport = {0, 0, 100, 50}, rows = visible})
	testing.expect_value(t, perr, Error.None)
	done, _ := stats(&h)
	testing.expect_value(t, done.publications, u64(1))
	// A clean republish needs a sample but no measure and no new install.
	ticket, _ = sample(&h)
	_, perr = publish(&h, ticket, Geometry{viewport = {0, 0, 100, 50}, rows = visible})
	testing.expect_value(t, perr, Error.None)
	again, _ := stats(&h)
	testing.expect_value(t, again.samples, done.samples + 1)
	testing.expect_value(t, again.measures, done.measures)
	testing.expect_value(t, again.installs, done.installs)
	testing.expect_value(t, again.stages, done.stages)
	testing.expect_value(t, again.publications, done.publications + 1)
	// Legacy installs count too, and stats are unavailable on a dead host.
	testing.expect_value(t, install_rows(&h, rows), Error.None)
	final_stats, _ := stats(&h)
	testing.expect_value(t, final_stats.installs, again.installs + 1)
	dead: Host
	_, dead_ok := stats(&dead)
	testing.expect(t, !dead_ok)
}
