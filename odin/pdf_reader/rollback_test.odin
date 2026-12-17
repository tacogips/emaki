#+test
#+build darwin
package pdf_reader

// Failure rollback with a thread-safe allocation injector: for every allocating call n of an
// operation, the n-th call fails and the operation must report the error and leave the reader,
// the registry and the cache as they were (no ticket, no lease, no consumer, no leak). The
// tracking allocator of the Env reports any leak or bad free at teardown. The zoom path covers
// the temporary heights, the sparse entries and their prefix array.

import "core:testing"
import page "../page"
import pc "../pdf_cache"

@(private = "file")
pt :: proc(nx, ny: f32) -> [2]f32 {
	return {200 + 600 * nx, 800 * ny}
}

@(test)
test_init_rollback_registry :: proc(t: ^testing.T) {
	// A failed reserve can leave earlier buffers allocated. Start each
	// position cold so binding, subscription and snapshot all get exercised.
	failures := 0
	succeeded := false
	for n in 1 ..= 8 {
		e: Env
		ok := env_init(t, &e, 5)
		defer env_destroy(t, &e)
		if !ok {return}
		r: Reader
		arm(&e.reg_fa, n)
		err := reader_init(&r, &e.cache, &e.reg, fixture_source(&e.fx), e.rd_alloc)
		failed := did_fail(&e.reg_fa)
		disarm(&e.reg_fa)
		if failed {
			failures += 1
			testing.expect_value(t, err, Error.Allocation)
		} else {
			if !testing.expect_value(t, err, Error.None) {return}
			testing.expect_value(t, e.reg.consumer_releases, 0)
			testing.expect(t, reader_release(&r))
			succeeded = true
		}
		testing.expect_value(t, pc.consumer_count(pc.cache_core(&e.cache)), 0)
		testing.expect_value(t, e.reg.consumer_releases, 1)
		testing.expect_value(t, len(e.reg.bindings), 0)
		testing.expect(t, e.reg.readers == nil)
		subs, _, _ := registry_pending(&e.reg)
		testing.expect_value(t, subs, 0)
		if succeeded {break}
	}
	testing.expect(t, failures >= 3, "binding, subscription and snapshot reserves")
	testing.expect(t, succeeded, "sweep must reach a successful registration")
}

@(test)
test_init_rollback_cache :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	failures := 0
	for n in 1 ..= 8 {
		r: Reader
		arm(&e.cache_fa, n)
		err := reader_init(&r, &e.cache, &e.reg, fixture_source(&e.fx), e.rd_alloc)
		failed := did_fail(&e.cache_fa)
		disarm(&e.cache_fa)
		if failed && err != .None {
			failures += 1
			testing.expect_value(t, pc.consumer_count(pc.cache_core(&e.cache)), 0)
			subs, _, _ := registry_pending(&e.reg)
			testing.expect_value(t, subs, 0)
		} else {
			testing.expect_value(t, err, Error.None)
			testing.expect(t, reader_release(&r))
			if !failed {
				break
			}
		}
	}
	testing.expect(t, failures > 0, "the injector reached the cache")
}

@(test)
test_prepare_allocation_rollback :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !new_reader(t, &e, &r, 500) {
		return
	}
	defer reader_release(&r)
	warm, werr := reader_prepare(&r, nil, std_params(), e.alloc)
	testing.expect_value(t, werr, Error.None)
	ticket_abort(warm)
	if !settle(t, &e) {
		return
	}
	failures := 0
	for n in 1 ..= 64 {
		arm(&e.rd_fa, n)
		tk, err := reader_prepare(&r, nil, std_params(), e.rd_alloc)
		failed := did_fail(&e.rd_fa)
		disarm(&e.rd_fa)
		if failed {
			failures += 1
			testing.expectf(t, err != .None && tk == nil, "n=%d: prepare reports the failure", n)
			testing.expect_value(t, e.reg.live_tickets, 0)
			testing.expect_value(t, e.reg.live_leases, 0)
		} else {
			testing.expect_value(t, err, Error.None)
			testing.expect(t, ticket_abort(tk))
			break
		}
	}
	testing.expect(t, failures > 0, "the injector reached prepare")
	testing.expect_value(t, e.reg.live_tickets, 0)
	testing.expect_value(t, e.reg.live_leases, 0)
}

@(test)
test_cache_request_failure_rollback :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	fixture_close_gates(&e.fx, 0, 1, 2, 3, 4)
	r: Reader
	if !new_reader(t, &e, &r, 500) {
		return
	}
	defer reader_release(&r)
	for n in 1 ..= 32 {
		arm(&e.cache_fa, n)
		tk, err := reader_prepare(&r, nil, std_params(), e.alloc)
		failed := did_fail(&e.cache_fa)
		disarm(&e.cache_fa)
		if err == .None {
			testing.expect(t, tk != nil)
			ticket_abort(tk)
		} else {
			testing.expectf(t, tk == nil, "n=%d: no ticket on failure", n)
			testing.expect_value(t, e.reg.live_tickets, 0)
			testing.expect_value(t, e.reg.live_leases, 0)
		}
		if !failed {
			break
		}
	}
	fixture_open_gates(&e.fx)
	settle(t, &e)
	testing.expect_value(t, e.reg.live_tickets, 0)
}

@(test)
test_set_zoom_and_highlights_rollback :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !new_reader(t, &e, &r, 500) {
		return
	}
	defer reader_release(&r)
	before := reader_snapshot(&r)
	failures := 0
	for n in 1 ..= 16 {
		arm(&e.rd_fa, n)
		err := reader_set_zoom(&r, 200)
		failed := did_fail(&e.rd_fa)
		disarm(&e.rd_fa)
		if failed {
			failures += 1
			testing.expect(t, err != .None)
			after := reader_snapshot(&r)
			testing.expect_value(t, after.zoom, before.zoom)
			testing.expect_value(t, after.scroll_y, before.scroll_y)
			testing.expect_value(t, after.total_height, before.total_height)
		} else {
			testing.expect_value(t, err, Error.None)
			testing.expect_value(t, reader_snapshot(&r).zoom, u32(200))
			break
		}
	}
	testing.expect_value(t, failures, 3)

	rects := [2]page.Norm_Rect{{100, 100, 200, 200}, {300, 300, 400, 400}}
	hs := [2]page.Page_Highlight {
		{id = 1, page = 0, rects = rects[:], rgba = {1, 0.5, 0, 0.4}},
		{id = 2, page = 1, rects = rects[:], rgba = {0, 0.5, 1, 0.4}},
	}
	failures = 0
	for n in 1 ..= 16 {
		arm(&e.rd_fa, n)
		err := reader_set_highlights(&r, hs[:])
		failed := did_fail(&e.rd_fa)
		disarm(&e.rd_fa)
		if failed {
			failures += 1
			testing.expect(t, err != .None)
			testing.expect_value(t, len(r.highlights), 0)
		} else {
			testing.expect_value(t, err, Error.None)
			testing.expect_value(t, len(r.highlights), 2)
			break
		}
	}
	testing.expect(t, failures > 0, "the injector reached set_highlights")
}

@(test)
test_drag_growth_rollback :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !new_reader(t, &e, &r, 1000) {
		return
	}
	defer reader_release(&r)
	reader_set_tool(&r, .Lasso)
	testing.expect(t, reader_mouse_down(&r, pt(0.125, 0.125)).consumed)
	failures := 0
	for i in 0 ..< 12 {
		before := len(reader_snapshot(&r).drag_points)
		arm(&e.rd_fa, 1)
		res := reader_mouse_move(&r, pt(0.25 + f32(i % 3) * 0.125, 0.25 + f32(i % 4) * 0.125))
		failed := did_fail(&e.rd_fa)
		disarm(&e.rd_fa)
		snap := reader_snapshot(&r)
		if failed {
			failures += 1
			testing.expect_value(t, res.err, Error.Allocation)
			testing.expect(t, !res.consumed)
			testing.expect_value(t, len(snap.drag_points), before)
			testing.expect(t, snap.drag_active, "a failed growth keeps the drag")
			// Without the injector the same move succeeds.
			res = reader_mouse_move(&r, pt(0.25, 0.25))
			testing.expect_value(t, res.err, Error.None)
		} else {
			testing.expect_value(t, res.err, Error.None)
		}
	}
	testing.expect(t, failures > 0, "the injector reached the drag growth")
	testing.expect(t, reader_mouse_up(&r).consumed)
}

@(test)
test_selection_rollback_balances_leases :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !new_reader(t, &e, &r, 1000) {
		return
	}
	defer reader_release(&r)
	reader_set_tool(&r, .Text_Drag)
	failures := 0
	for n in 1 ..= 48 {
		testing.expect(t, reader_mouse_down(&r, pt(0.125, 0.125)).consumed)
		reader_mouse_move(&r, pt(0.25, 0.25))
		arm(&e.rd_fa, n)
		res := reader_mouse_up(&r)
		failed := did_fail(&e.rd_fa)
		disarm(&e.rd_fa)
		testing.expect(t, res.consumed, "up always consumes an active drag")
		testing.expect(t, !reader_snapshot(&r).drag_active)
		if failed {
			failures += 1
			testing.expectf(t, res.err != .None && res.event.kind == .None, "n=%d: failure emits no event", n)
		} else {
			testing.expect_value(t, res.err, Error.None)
			testing.expect_value(t, res.event.kind, Event_Kind.Selection_Extracted)
			event_destroy(&res.event)
		}
		// Both source leases are released on every path.
		testing.expect_value(t, e.fx.text_acq, e.fx.text_rel)
		testing.expect_value(t, e.fx.reg_acq, e.fx.reg_rel)
		if !failed {
			break
		}
	}
	testing.expect(t, failures > 0, "the injector reached the selection")
}

// Fail after the first consumer has stored demand but before any job starts.
// This leaves a real Missing key that makes an empty publication on the
// second reader fallible too. Visibility must not bypass reconciliation.
@(test)
test_reconcile_before_show :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok { return }
	a, b: Reader
	if !new_reader(t, &e, &a, 500) { return }
	defer reader_release(&a)
	if !new_reader(t, &e, &b, 500) { return }
	defer reader_release(&b)
	defer disarm(&e.cache_fa)
	k := pc.Cache_Key{source_id = FIXTURE_ID, page = 0, lod = .Thumbnail, width_px = 120}
	box: Mailbox
	token, err := registry_subscribe_mailbox(&e.reg, &box)
	if !testing.expect_value(t, err, Error.None) { return }
	defer registry_unsubscribe(&e.reg, token)
	arm(&e.cache_fa, 2)
	testing.expect(t, publish_demand(&a, []pc.Cache_Key{k}) != .None)
	testing.expect(t, did_fail(&e.cache_fa))
	testing.expect_value(t, pc.job_count(pc.cache_core(&e.cache)), 0)
	arm(&e.cache_fa, 1)
	testing.expect(t, reader_set_visible(&b, false) != .None)
	testing.expect(t, did_fail(&e.cache_fa))
	arm(&e.cache_fa, 1)
	testing.expect(t, reader_set_visible(&b, true) != .None, "show must retry the failed withdrawal")
	testing.expect(t, !b.visible, "failed reconciliation keeps the consumer hidden")
	disarm(&e.cache_fa)
	testing.expect(t, !registry_demands_known(&e.reg))
	box.waiting_for_readers = true
	testing.expect(t, reader_release(&a))
	testing.expect(t, !box.dirty && box.waiting_for_readers)
	testing.expect(t, !registry_demands_known(&e.reg))
	testing.expect_value(t, reader_set_visible(&b, true), Error.None)
	testing.expect(t, b.visible && len(b.demand) == 0)
	testing.expect(t, registry_demands_known(&e.reg))
	testing.expect(t, box.dirty && !box.waiting_for_readers)
	testing.expect_value(t, box.notifications, 0)
}

// The inflight reservation is ticket_submit's only allocation and happens
// before any state changes, so a failure must leave the frame Prepared and
// abortable, with nothing appended to reg.inflight. Driven through the public
// frame_submit on a prepare_pages frame, the same entry the catalog uses.
@(test)
test_frame_submit_inflight_rollback :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {return}
	r: Reader
	if !new_reader(t, &e, &r, 500) {return}
	defer reader_release(&r)
	key := pc.Cache_Key{source_id = FIXTURE_ID, page = 0, lod = .Thumbnail, width_px = 120}
	descs := [1]Page_Desc{{page = 0, key = key, has_key = true, bounds = {0, 0, 100, 100}, clip = {0, 0, 100, 100}}}
	failures := 0
	succeeded := false
	for n in 1 ..= 8 {
		id, perr := prepare_pages(&e.reg, nil, std_params(), descs[:], e.rd_alloc)
		if !testing.expect_value(t, perr, Error.None) {return}
		arm(&e.reg_fa, n)
		err := frame_submit(id, nil)
		failed := did_fail(&e.reg_fa)
		disarm(&e.reg_fa)
		if failed {
			failures += 1
			testing.expectf(t, err == .Allocation, "n=%d: inflight failure reports Allocation, got %v", n, err)
			state, live := frame_status(id)
			testing.expect(t, live && state == .Prepared, "failed submit leaves the frame prepared")
			testing.expect_value(t, len(e.reg.inflight), 0)
			testing.expect(t, frame_abort(id), "failed submit stays abortable")
			testing.expect_value(t, registry_frames(&e.reg), 0)
		} else {
			testing.expect_value(t, err, Error.None)
			state, live := frame_status(id)
			testing.expect(t, live && state == .Submitted)
			testing.expect_value(t, len(e.reg.inflight), 1)
			testing.expect(t, frame_complete_manual(id, true))
			testing.expect_value(t, registry_retire_done(&e.reg), 1)
			_, live = frame_status(id)
			testing.expect(t, !live, "retired frame id is stale")
			succeeded = true
			break
		}
	}
	testing.expect(t, failures >= 1, "injector reached the inflight reserve")
	testing.expect(t, succeeded, "sweep reaches a successful submit")
}
