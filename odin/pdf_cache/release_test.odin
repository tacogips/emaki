#+test
#+build darwin
package pdf_cache

// Round 2 wrapper tests: release isolation between two real, distinct sources, draining only
// the released source's finished results, and ownership of worker temporary allocations. All
// ordering is forced with semaphores or by waiting for an observable state, never by sleeping
// for an expected duration.

import "base:intrinsics"
import "core:mem"
import "core:sync"
import "core:testing"
import "core:time"
import page "../page"

// Wait (bounded) until the done list holds `want` unpolled results.
wait_done :: proc(c: ^Page_Bitmap_Cache, want: int) -> bool {
	for _ in 0 ..< 10000 {
		sync.mutex_lock(&c.mu)
		n := len(c.done)
		sync.mutex_unlock(&c.mu)
		if n >= want {
			return true
		}
		time.sleep(time.Millisecond)
	}
	return false
}

done_count :: proc(c: ^Page_Bitmap_Cache) -> (n: int) {
	sync.mutex_lock(&c.mu)
	n = len(c.done)
	sync.mutex_unlock(&c.mu)
	return
}

done_from :: proc(c: ^Page_Bitmap_Cache, source_id: u64) -> (n: int) {
	sync.mutex_lock(&c.mu)
	for s in c.done {
		if s.key.source_id == source_id {
			n += 1
		}
	}
	sync.mutex_unlock(&c.mu)
	return
}

@(test)
test_release_of_one_source_leaves_the_other_sources_running_job_alone :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	src_a := new_fake(1, 8, 8)
	src_b := new_fake(2, 8, 8)
	src_b.block = true
	c: Page_Bitmap_Cache
	cache_init(&c, small_config(), nil, a)
	defer cache_shutdown(&c)
	ida, _ := cache_register(&c, fake_source(&src_a))
	idb, _ := cache_register(&c, fake_source(&src_b))
	kb := Cache_Key{source_id = 2, page = 3, lod = .Page, width_px = 8}
	ka := Cache_Key{source_id = 1, page = 4, lod = .Page, width_px = 8}

	// Source B is inside the backend; source A's job is queued behind it.
	cache_request(&c, idb, []Cache_Key{kb})
	sync.sema_wait(&src_b.entered)
	cache_request(&c, ida, []Cache_Key{ka})

	// Releasing A's last consumer must not touch B's running job.
	cache_release_consumer(&c, ida)
	// The owner may close A at once, while B is still inside the backend.
	intrinsics.atomic_store(&src_a.closed, true)
	sync.mutex_lock(&c.mu)
	testing.expect(t, c.running && c.running_rec != nil && c.running_rec.id == 2, "B is still the running record")
	testing.expect(t, !page.cancel_token_is_cancelled(c.running_token), "B's token was cancelled by A's release")
	sync.mutex_unlock(&c.mu)
	testing.expect_value(t, intrinsics.atomic_load(&src_a.render_calls), 0) // A's queued job was removed

	sync.sema_post(&src_b.release)
	testing.expect_value(t, settle(t, &c), page.Resource_Error.None)
	testing.expect(t, !intrinsics.atomic_load(&src_b.cancel_seen), "B's render observed a cancelled token")
	look, lease, _ := cache_get(&c, kb)
	testing.expect_value(t, look, Lookup.Ready)
	image_release(&lease)
	// B was not deferred by a spurious cancellation: nothing is pending retry.
	testing.expect_value(t, len(c.core.deferred), 0)
	testing.expect_value(t, intrinsics.atomic_load(&src_b.render_calls), 1)
	testing.expect_value(t, intrinsics.atomic_load(&src_a.render_calls), 0)
	testing.expect_value(t, intrinsics.atomic_load(&src_a.late_calls), 0)
}

@(test)
test_release_while_own_source_renders_still_cancels_and_waits :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	src_a := new_fake(1, 8, 8)
	src_b := new_fake(2, 8, 8)
	src_a.block = true
	src_a.keep_token = true
	c: Page_Bitmap_Cache
	cache_init(&c, small_config(), nil, a)
	defer cache_shutdown(&c)
	ida, _ := cache_register(&c, fake_source(&src_a))
	idb, _ := cache_register(&c, fake_source(&src_b))
	ka := Cache_Key{source_id = 1, page = 1, lod = .Page, width_px = 8}
	kb := Cache_Key{source_id = 2, page = 2, lod = .Page, width_px = 8}
	cache_request(&c, ida, []Cache_Key{ka})
	sync.sema_wait(&src_a.entered)
	cache_request(&c, idb, []Cache_Key{kb})
	defer page.cancel_token_release(&src_a.held)
	unblock := Unblock{source = &src_a, entries = &c.drain_waits}
	helper := start_unblock(t, &unblock)
	cache_release_consumer(&c, ida) // returns only after A's blocked call finished
	intrinsics.atomic_store(&src_a.closed, true) // the owner may now close the source
	testing.expect_value(t, intrinsics.atomic_load(&src_a.returned), 1)
	finish_unblock(t, &unblock, helper)
	testing.expect(t, intrinsics.atomic_load(&src_a.cancel_seen), "A's own running job was cancelled")
	// B was queued behind A and is unaffected.
	testing.expect_value(t, settle(t, &c), page.Resource_Error.None)
	look, lease, _ := cache_get(&c, kb)
	testing.expect_value(t, look, Lookup.Ready)
	image_release(&lease)
	look, _, _ = cache_get(&c, ka)
	testing.expect(t, look != .Ready, "released source's page must not be resident")
	// Neither B's job nor the lookups reached the closed source.
	testing.expect_value(t, intrinsics.atomic_load(&src_a.render_calls), 1)
	testing.expect_value(t, intrinsics.atomic_load(&src_a.late_calls), 0)
}

@(test)
test_release_discards_a_completed_but_unpolled_slot_of_only_that_source :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	src_a := new_fake(1, 8, 8)
	src_b := new_fake(2, 8, 8)
	c: Page_Bitmap_Cache
	cache_init(&c, small_config(), nil, a)
	defer cache_shutdown(&c)
	ida, _ := cache_register(&c, fake_source(&src_a))
	idb, _ := cache_register(&c, fake_source(&src_b))
	ka := Cache_Key{source_id = 1, page = 1, lod = .Page, width_px = 8}
	kb := Cache_Key{source_id = 2, page = 2, lod = .Page, width_px = 8}
	cache_request(&c, ida, []Cache_Key{ka})
	testing.expect(t, wait_done(&c, 1), "A's result never completed")
	cache_request(&c, idb, []Cache_Key{kb})
	testing.expect(t, wait_done(&c, 2), "B's result never completed")
	before := tr_live_allocations(&tr)

	cache_release_consumer(&c, ida)
	// A's slot (and its bitmap) is gone at once; B's finished slot is untouched.
	testing.expect_value(t, done_from(&c, 1), 0)
	testing.expect_value(t, done_from(&c, 2), 1)
	testing.expect(t, tr_live_allocations(&tr) < before, "A's slot and bitmap were not freed by the release")

	n, res := cache_poll(&c)
	testing.expect_value(t, n, 1)
	testing.expect_value(t, res, page.Resource_Error.None)
	look, lease, _ := cache_get(&c, kb)
	testing.expect_value(t, look, Lookup.Ready)
	image_release(&lease)
	testing.expect_value(t, cache_payloads(&c), 1)
	check_invariants(t, &c.core)
}

@(test)
test_release_with_a_full_done_list_unblocks_the_other_source :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	src_a := new_fake(1, 8, 8)
	src_b := new_fake(2, 8, 8)
	c: Page_Bitmap_Cache
	cache_init(&c, small_config(), nil, a)
	defer cache_shutdown(&c)
	ida, _ := cache_register(&c, fake_source(&src_a))
	idb, _ := cache_register(&c, fake_source(&src_b))
	keys := make([]Cache_Key, 8, context.temp_allocator)
	for i in 0 ..< 8 {
		keys[i] = Cache_Key{source_id = 1, page = u32(i), lod = .Page, width_px = 8}
	}
	cache_request(&c, ida, keys)
	testing.expect(t, wait_done(&c, MAX_OUTSTANDING), "done list never filled")
	kb := Cache_Key{source_id = 2, page = 9, lod = .Page, width_px = 8}
	cache_request(&c, idb, []Cache_Key{kb})
	testing.expect_value(t, intrinsics.atomic_load(&src_b.render_calls), 0) // stalled behind the full list

	cache_release_consumer(&c, ida)
	testing.expect_value(t, done_from(&c, 1), 0)
	// The freed capacity lets the worker start B without any poll.
	testing.expect(t, wait_done(&c, 1), "B never ran after the release freed the done list")
	testing.expect_value(t, settle(t, &c), page.Resource_Error.None)
	look, lease, _ := cache_get(&c, kb)
	testing.expect_value(t, look, Lookup.Ready)
	image_release(&lease)
}

@(test)
test_worker_temp_allocations_and_context_are_owned_by_the_worker :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	src := new_fake(1, 8, 8)
	src.use_temp = true
	c: Page_Bitmap_Cache
	cache_init(&c, small_config(), nil, a)
	defer cache_shutdown(&c)
	id, _ := cache_register(&c, fake_source(&src))
	keys := make([]Cache_Key, 6, context.temp_allocator)
	for i in 0 ..< 6 {
		keys[i] = page_key(u32(i), 8)
	}
	cache_request(&c, id, keys)
	testing.expect_value(t, settle(t, &c), page.Resource_Error.None)
	testing.expect_value(t, intrinsics.atomic_load(&src.render_calls), 6)
	// The worker's context.allocator is the cache allocator, not the creator's.
	testing.expect_value(t, intrinsics.atomic_load(&src.ctx_mismatch), 0)
	// free_all between renders means every render reuses the same temp arena start.
	testing.expect_value(t, intrinsics.atomic_load(&src.temp_n), 6)
	for i in 1 ..< 6 {
		testing.expectf(t, src.temp_ptrs[i] == src.temp_ptrs[0], "temp scratch grew across renders at %d", i)
	}
}

@(test)
test_thread_record_is_allocated_from_the_cache_allocator :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	base := begin_track(&tr)
	defer end_track(t, &tr)
	fa: Fail_Alloc
	alloc := fail_alloc_make(&fa, base)
	// Fail every allocation after the core's own setup so thread creation is the failure
	// point only if it draws from the cache allocator.
	for n in 1 ..= 40 {
		arm(&fa, n)
		c: Page_Bitmap_Cache
		res := cache_init(&c, small_config(), nil, alloc)
		if res != .None {
			testing.expect_value(t, res, page.Resource_Error.Out_Of_Memory)
			testing.expect(t, c.life == .Off, "failed init leaves the cache off")
		}
		cache_shutdown(&c)
		if !did_fail(&fa) {
			return // every allocating call of cache_init has been swept
		}
	}
	testing.expect(t, false, "init sweep did not converge")
}

// Live allocation count of a tracking allocator.
tr_live_allocations :: proc(tr: ^mem.Tracking_Allocator) -> int {
	return len(tr.allocation_map)
}
