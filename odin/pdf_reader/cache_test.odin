#+test
#+build darwin
package pdf_reader

// Reader and the real (headless) page bitmap cache with the deterministic fixture source:
// demand keys, prefetch, visibility, replacement, deduplication, pressure, deferral,
// subscription fan-out and the last-source release barrier.

import "base:intrinsics"
import "core:testing"
import "core:time"
import pc "../pdf_cache"

@(private = "file")
key_has :: proc(keys: []pc.Cache_Key, pg: u32, lod: pc.Lod, width: u32) -> bool {
	for k in keys {
		if k.page == pg && k.lod == lod && k.width_px == width && k.source_id == FIXTURE_ID {
			return true
		}
	}
	return false
}

@(private = "file")
wait_until :: proc(t: ^testing.T, what: string, cond: proc(data: rawptr) -> bool, data: rawptr) -> bool {
	start := time.tick_now()
	for !cond(data) {
		if time.duration_seconds(time.tick_since(start)) > 10 {
			testing.expectf(t, false, "timed out waiting for %s", what)
			return false
		}
		time.sleep(500 * time.Microsecond)
	}
	return true
}

@(private = "file")
renders_started :: proc(data: rawptr) -> bool {
	return intrinsics.atomic_load(&(^Fixture)(data).renders) >= 1
}

@(test)
test_demand_keys_visible_and_prefetch :: proc(t: ^testing.T) {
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
	tk, err := reader_prepare(&r, nil, std_params(), e.alloc)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	// Visible page 0, then its missing immediate neighbor 1, both LODs each.
	d := reader_snapshot(&r).demand
	testing.expect_value(t, len(d), 4)
	testing.expect(t, key_has(d, 0, .Thumbnail, 120) && key_has(d, 0, .Page, 600))
	testing.expect(t, key_has(d, 1, .Thumbnail, 120) && key_has(d, 1, .Page, 600))
	testing.expect_value(t, d[0].page, u32(0))
	testing.expect_value(t, d[2].page, u32(1))
	core := pc.cache_core(&e.cache)
	testing.expect(t, pc.demanded(core, d[0]) && pc.demanded(core, d[3]))
	testing.expect(t, reader_take_dirty(&r) == false, "prepare consumed the dirty flag")
	ticket_abort(tk)

	// Prefetch off: visible pairs only.
	reader_set_prefetch(&r, false)
	tk, err = reader_prepare(&r, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(reader_snapshot(&r).demand), 2)
	testing.expect(t, !pc.demanded(core, d[2]), "the neighbor left the demand")
	ticket_abort(tk)

	// Single applies prefetch too and clips to the range.
	reader_set_prefetch(&r, true)
	reader_set_layout(&r, .Single)
	reader_go_to_page(&r, 2)
	tk, err = reader_prepare(&r, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	d = reader_snapshot(&r).demand
	testing.expect_value(t, len(d), 6)
	testing.expect_value(t, d[0].page, u32(2))
	testing.expect_value(t, d[2].page, u32(1))
	testing.expect_value(t, d[4].page, u32(3))
	ticket_abort(tk)
	reader_set_range(&r, 2, 4)
	tk, err = reader_prepare(&r, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	d = reader_snapshot(&r).demand
	testing.expect_value(t, len(d), 4)
	testing.expect(t, !key_has(d, 1, .Page, 600), "neighbors are clipped to [lo, hi)")
	ticket_abort(tk)
}

@(test)
test_portrait_cap_and_scale :: proc(t: ^testing.T) {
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
	reader_set_prefetch(&r, false)
	reader_set_zoom(&r, 400)
	// 2400 x 3200 at scale 2: ceil(4800) clamps to 4096, the portrait cap 4096 * w / h is 3072.
	tk, err := reader_prepare(&r, nil, std_params(2), e.alloc)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, key_has(reader_snapshot(&r).demand, 0, .Page, 3072))
	ticket_abort(tk)
	reader_set_zoom(&r, 100)
	tk, err = reader_prepare(&r, nil, std_params(2), e.alloc)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, key_has(reader_snapshot(&r).demand, 0, .Page, 1200), "600 * 2")
	ticket_abort(tk)
	// An invalid target scale is rejected before anything is requested.
	bad := std_params()
	bad.pixels = {0, 10}
	tk, err = reader_prepare(&r, nil, bad, e.alloc)
	testing.expect_value(t, err, Error.Bad_Input)
	testing.expect(t, tk == nil)
}

@(test)
test_hide_show_demand_and_visibility :: proc(t: ^testing.T) {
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
	core := pc.cache_core(&e.cache)
	tk, err := reader_prepare(&r, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	ticket_abort(tk)
	testing.expect(t, len(reader_snapshot(&r).demand) > 0 && pc.job_count(core) > 0)
	first := reader_snapshot(&r).demand[0]
	// Hide: the consumer is invisible and the demand is empty at once; the jobs are cancelled.
	testing.expect_value(t, reader_set_visible(&r, false), Error.None)
	testing.expect_value(t, len(reader_snapshot(&r).demand), 0)
	testing.expect(t, !pc.demanded(core, first))
	testing.expect_value(t, pc.job_count(core), 0)
	testing.expect(t, reader_snapshot(&r).subscribed, "hiding keeps the subscription")
	tk, err = reader_prepare(&r, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ticket_leases(tk), 0)
	testing.expect_value(t, len(reader_snapshot(&r).demand), 0)
	ticket_abort(tk)
	// Show: visibility alone starts no job.
	testing.expect_value(t, reader_set_visible(&r, true), Error.None)
	testing.expect_value(t, pc.job_count(core), 0)
	testing.expect(t, reader_take_dirty(&r), "show schedules a fresh preparation")
	tk, err = reader_prepare(&r, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, pc.job_count(core) > 0 && pc.demanded(core, first))
	ticket_abort(tk)
}

@(test)
test_ready_leases_thumbnail_fallback_and_pixels :: proc(t: ^testing.T) {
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
	tk, err := reader_prepare(&r, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ticket_leases(tk), 0) // Nothing is ready before the worker runs.
	ticket_abort(tk)
	if !settle(t, &e) {
		return
	}
	// Four renders: both LODs of the visible page and of its neighbor.
	testing.expect_value(t, intrinsics.atomic_load(&e.fx.renders), 4)
	testing.expect(t, fixture_logged(&e.fx, 0, 120) && fixture_logged(&e.fx, 0, 600))
	testing.expect(t, fixture_logged(&e.fx, 1, 120) && fixture_logged(&e.fx, 1, 600))

	tk, err = reader_prepare(&r, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ticket_leases(tk), 1)
	testing.expect_value(t, e.reg.live_leases, 1)
	lease, key := ticket_lease_image(tk, 0)
	testing.expect_value(t, key.lod, pc.Lod.Page)
	testing.expect_value(t, key.width_px, u32(600))
	w, h := pc.image_size(lease)
	testing.expect_value(t, [2]u32{w, h}, [2]u32{600, 800})
	px := pc.image_pixels(lease)
	at_px := proc(px: []u8, w, x, y: int) -> [4]u8 {
		o := (y * w + x) * 4
		return {px[o], px[o + 1], px[o + 2], px[o + 3]}
	}
	testing.expect_value(t, at_px(px, 600, 10, 10), [4]u8{230, 30, 30, 255})
	testing.expect_value(t, at_px(px, 600, 590, 10), [4]u8{30, 230, 30, 255})
	testing.expect_value(t, at_px(px, 600, 10, 790), [4]u8{30, 30, 230, 255})
	testing.expect_value(t, at_px(px, 600, 590, 790), [4]u8{230, 230, 30, 255})
	testing.expect_value(t, at_px(px, 600, 300, 400), [4]u8{30, 128, 128, 255}) // 30 + 600 % 200
	testing.expect(t, ticket_abort(tk))
	testing.expect_value(t, e.reg.live_leases, 0)

	// After a zoom change the new full image is not ready: the thumbnail is shown.
	fixture_close_gates(&e.fx, 0)
	reader_set_zoom(&r, 200)
	tk, err = reader_prepare(&r, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ticket_leases(tk), 1)
	_, key = ticket_lease_image(tk, 0)
	testing.expect_value(t, key.lod, pc.Lod.Thumbnail)
	testing.expect_value(t, key.width_px, u32(120))
	ticket_abort(tk)
	fixture_open_gates(&e.fx)
	if !settle(t, &e) {
		return
	}
	tk, err = reader_prepare(&r, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	_, key = ticket_lease_image(tk, 0)
	testing.expect_value(t, key.lod, pc.Lod.Page)
	testing.expect_value(t, key.width_px, u32(1200))
	ticket_abort(tk)
}

@(test)
test_replacement_and_deferred_lookup :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	intrinsics.atomic_store(&e.fx.fail[1], true)
	r: Reader
	if !new_reader(t, &e, &r, 500) {
		return
	}
	defer reader_release(&r)
	core := pc.cache_core(&e.cache)
	tk, err := reader_prepare(&r, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	ticket_abort(tk)
	first_demand := reader_snapshot(&r).demand[0]
	if !settle(t, &e) {
		return
	}
	// The failing page is Deferred and never retried by further preparations.
	testing.expect(t, pc.deferred_count(core) >= 2)
	started := intrinsics.atomic_load(&e.fx.renders)
	for _ in 0 ..< 3 {
		tk, err = reader_prepare(&r, nil, std_params(), e.alloc)
		testing.expect_value(t, err, Error.None)
		ticket_abort(tk)
		settle(t, &e)
	}
	testing.expect_value(t, intrinsics.atomic_load(&e.fx.renders), started)
	// Demand replacement: scrolling away drops the old keys and requests the new ones.
	reader_go_to_page(&r, 3)
	tk, err = reader_prepare(&r, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	ticket_abort(tk)
	testing.expect(t, !pc.demanded(core, first_demand))
	d := reader_snapshot(&r).demand
	testing.expect(t, key_has(d, 3, .Page, 600) && pc.demanded(core, d[0]))
}

@(test)
test_pressure_does_not_loop :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5, nil, pc.Cache_Config{max_entries = 2, max_bytes = 512 * 1024 * 1024})
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !new_reader(t, &e, &r, 500) {
		return
	}
	defer reader_release(&r)
	core := pc.cache_core(&e.cache)
	tk, err := reader_prepare(&r, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	ticket_abort(tk)
	settle(t, &e)
	testing.expect(t, pc.live_entries(core) <= 2)
	started := intrinsics.atomic_load(&e.fx.renders)
	for _ in 0 ..< 3 {
		tk, err = reader_prepare(&r, nil, std_params(), e.alloc)
		testing.expect_value(t, err, Error.None)
		ticket_abort(tk)
		settle(t, &e)
	}
	testing.expect_value(t, intrinsics.atomic_load(&e.fx.renders), started)
	testing.expect(t, pc.live_entries(core) <= 2)
}

@(test)
test_two_consumers_share_one_source :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	a, b: Reader
	if !new_reader(t, &e, &a, 500) {
		return
	}
	defer reader_release(&a)
	if !new_reader(t, &e, &b, 500) {
		return
	}
	defer reader_release(&b)
	core := pc.cache_core(&e.cache)
	testing.expect_value(t, pc.consumer_count(core), 2)
	for rd in ([2]^Reader{&a, &b}) {
		tk, err := reader_prepare(rd, nil, std_params(), e.alloc)
		testing.expect_value(t, err, Error.None)
		ticket_abort(tk)
	}
	reader_take_dirty(&a)
	reader_take_dirty(&b)
	if !settle(t, &e) {
		return
	}
	// One physical render per key, both readers notified by the same polls.
	testing.expect_value(t, intrinsics.atomic_load(&e.fx.renders), 4)
	testing.expect(t, a.notifications > 0 && b.notifications > 0)
	testing.expect(t, reader_take_dirty(&a) && reader_take_dirty(&b))
	testing.expect(t, e.reg.processed_total >= 4)

	// Releasing one consumer keeps the shared images for the other.
	reader_release(&a)
	testing.expect_value(t, pc.consumer_count(core), 1)
	testing.expect(t, pc.live_entries(core) == 4)
	tk, err := reader_prepare(&b, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ticket_leases(tk), 1)
	ticket_abort(tk)
	// The last consumer removes the source's residents.
	reader_release(&b)
	testing.expect_value(t, pc.live_entries(core), 0)
	testing.expect_value(t, e.reg.consumer_releases, 2)
}

@(test)
test_unsubscribe_and_stale_delivery :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	a, b: Reader
	if !new_reader(t, &e, &a, 500) || !new_reader(t, &e, &b, 500) {
		return
	}
	defer reader_release(&a)
	defer reader_release(&b)
	core := pc.cache_core(&e.cache)
	old := b.token
	testing.expect(t, reader_unsubscribe(&b))
	testing.expect(t, !reader_unsubscribe(&b), "unsubscribe is idempotent")
	testing.expect(t, !registry_subscribed(&e.reg, old))
	testing.expect_value(t, pc.consumer_count(core), 2) // the consumer stays
	tk, err := reader_prepare(&a, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	ticket_abort(tk)
	tk, err = reader_prepare(&b, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	ticket_abort(tk)
	before := b.notifications
	if !settle(t, &e) {
		return
	}
	testing.expect(t, a.notifications > 0)
	testing.expect_value(t, b.notifications, before)
	// A delayed delivery to the removed token finds nothing.
	stale := e.reg.stale_deliveries
	testing.expect(t, !registry_deliver(&e.reg, old))
	testing.expect_value(t, e.reg.stale_deliveries, stale + 1)
	testing.expect_value(t, b.notifications, before)
	// A released reader is also unreachable through its old token.
	old_a := a.token
	reader_release(&a)
	testing.expect(t, !registry_deliver(&e.reg, old_a))
	testing.expect_value(t, a.notifications, 0)
}

@(test)
test_release_during_blocked_render :: proc(t: ^testing.T) {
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
	tk, err := reader_prepare(&r, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	ticket_abort(tk)
	if !wait_until(t, "the first render", renders_started, &e.fx) {
		return
	}
	// Release cancels the running render and returns only after the source is no longer used.
	testing.expect(t, reader_release(&r))
	testing.expect_value(t, intrinsics.atomic_load(&e.fx.finished), intrinsics.atomic_load(&e.fx.renders))
	testing.expect(t, intrinsics.atomic_load(&e.fx.cancelled) >= 1)
	testing.expect_value(t, pc.consumer_count(pc.cache_core(&e.cache)), 0)
	testing.expect_value(t, pc.job_count(pc.cache_core(&e.cache)), 0)
}
