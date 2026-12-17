#+test
package document_host

import "core:testing"
import dv "../document_view"
import "../heightmap"
import "../lasso"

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
	stamp, pe := publish(&h, ticket, geometry)
	testing.expect_value(t, pe, Error.None)
	f, ok := frame(&h, stamp)
	testing.expect(t, ok && len(f.targets) == 1)
	_, stale := publish(&h, ticket, geometry)
	testing.expect_value(t, stale, Error.Obsolete)
	_, ok = frame(&h, stamp)
	testing.expect(t, ok)
	next, _ := sample(&h)
	_, ok = frame(&h, stamp)
	testing.expect(t, !ok)
	visible[0].to = 2
	_, bad := publish(&h, next, geometry)
	testing.expect_value(t, bad, Error.Invalid_Data)
	testing.expect(t, !ticket_current(&h, next))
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
