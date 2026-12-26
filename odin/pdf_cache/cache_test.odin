#+test
#+build darwin
package pdf_cache

// Tests of the asynchronous wrapper in headless mode (nil device): real worker thread, real
// page tokens and the real Page_Source table. Test doubles sit at the source, allocator and
// event sink boundaries only. Metal tests live in metal_test.odin.

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:mem"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import page "../page"

Fake_Mode :: enum u8 {
	Ok,
	No_Meta,
	Bad_Meta,
	Backend_Error,
	Render_Cancelled,
	Out_Of_Range,
	Resource_Failure,
	Short_Pixels,
	Zero_Size,
	Huge_Dims,
	Alt_Size,
}

Fake_Source :: struct {
	id:           u64,
	meta:         page.Page_Meta,
	mode:         Fake_Mode,
	alt_w, alt_h: u32,
	block:        bool,
	closed:       bool, // set by the test after the release barrier returned
	use_temp:     bool, // allocate scratch from context.temp_allocator per render
	cancel_seen:  bool, // the token was cancelled when a blocked render resumed
	ctx_mismatch: int, // renders whose context.allocator differed from the cache allocator
	temp_ptrs:    [8]rawptr,
	temp_n:       int,
	entered:      sync.Sema,
	release:      sync.Sema,
	keep_token:   bool, // retain the running job's token in the first blocked render
	held:         page.Cancel_Token, // released by the test that set keep_token
	// instrumentation, atomic
	meta_calls:   int,
	render_calls: int,
	returned:     int,
	late_calls:   int,
	last_page:    u32,
	last_w:       u32,
	last_h:       u32,
}

fake_id :: proc(state: rawptr) -> u64 {
	return (^Fake_Source)(state).id
}

fake_count :: proc(state: rawptr) -> u32 {
	return 1000
}

fake_meta :: proc(state: rawptr, pg: u32) -> (page.Page_Meta, bool) {
	f := (^Fake_Source)(state)
	if intrinsics.atomic_load(&f.closed) {
		intrinsics.atomic_add(&f.late_calls, 1)
	}
	intrinsics.atomic_add(&f.meta_calls, 1)
	switch f.mode {
	case .No_Meta:
		return {}, false
	case .Bad_Meta:
		return page.Page_Meta{width = 0, height = 10, kind = page.source_kind_pdf()}, true
	case .Ok, .Backend_Error, .Render_Cancelled, .Out_Of_Range, .Resource_Failure, .Short_Pixels, .Zero_Size, .Huge_Dims, .Alt_Size:
	}
	return f.meta, true
}

fake_text :: proc(state: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	return {}, false, .None
}

fake_regions :: proc(state: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error) {
	return {}, .None
}

fake_render :: proc(state: rawptr, pg, width_px, height_px: u32, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	f := (^Fake_Source)(state)
	if intrinsics.atomic_load(&f.closed) {
		intrinsics.atomic_add(&f.late_calls, 1)
	}
	previous := intrinsics.atomic_add(&f.render_calls, 1)
	intrinsics.atomic_store(&f.last_page, pg)
	intrinsics.atomic_store(&f.last_w, width_px)
	intrinsics.atomic_store(&f.last_h, height_px)
	defer intrinsics.atomic_add(&f.returned, 1)
	if context.allocator != allocator {
		intrinsics.atomic_add(&f.ctx_mismatch, 1)
	}
	if f.use_temp {
		scratch := make([]u8, 4096, context.temp_allocator)
		n := intrinsics.atomic_add(&f.temp_n, 1)
		if n < len(f.temp_ptrs) {
			f.temp_ptrs[n] = raw_data(scratch)
		}
	}
	// A keep_token source blocks its first render only. The owner's helper posts one permit, which
	// can be spent before the owner cancels, so a later render must not wait for another. Such an
	// extra call is counted in render_calls and fails the test.
	if f.block && (!f.keep_token || previous == 0) {
		if f.keep_token && cancel != nil {
			f.held = page.cancel_token_retain(cancel^)
		}
		sync.sema_post(&f.entered)
		sync.sema_wait(&f.release) // deliberately ignores cancellation
		if cancel != nil && page.cancel_token_is_cancelled(cancel^) {
			intrinsics.atomic_store(&f.cancel_seen, true)
		}
	}
	switch f.mode {
	case .Backend_Error:
		e, ok, res := page.render_error_backend("boom", allocator)
		if !ok || res != .None {
			return {}, {}, res
		}
		return {}, e, .None
	case .Render_Cancelled:
		return {}, page.Render_Error{kind = .Cancelled}, .None
	case .Out_Of_Range:
		return {}, page.Render_Error{kind = .Page_Out_Of_Range}, .None
	case .Resource_Failure:
		return {}, {}, .Out_Of_Memory
	case .Short_Pixels:
		bm, res := page.bitmap_init(width_px, height_px, allocator)
		if res != .None {
			return {}, {}, res
		}
		// One byte short of the packed length: the cache must reject it and still free it
		// (frees are by pointer, so the shortened view is released correctly).
		bm.pixels = bm.pixels[:len(bm.pixels) - 1]
		return bm, {}, .None
	case .Zero_Size:
		return page.Rgba_Bitmap{allocator = allocator}, {}, .None
	case .Huge_Dims:
		return page.Rgba_Bitmap{allocator = allocator, width = max(u32), height = max(u32)}, {}, .None
	case .Alt_Size:
		bm, res := page.bitmap_init(f.alt_w, f.alt_h, allocator)
		if res == .None {
			pattern(bm.pixels, pg)
		}
		return bm, {}, res
	case .Ok, .No_Meta, .Bad_Meta:
	}
	bm, res := page.bitmap_init(width_px, height_px, allocator)
	if res == .None {
		pattern(bm.pixels, pg)
	}
	return bm, {}, res
}

// Cheap deterministic content; large images only mark their ends.
pattern :: proc(px: []u8, pg: u32) {
	if len(px) <= 1 << 20 {
		for i in 0 ..< len(px) {
			px[i] = u8((i + int(pg)) % 251)
		}
		return
	}
	for i in 0 ..< 64 {
		px[i] = u8((i + int(pg)) % 251)
		px[len(px) - 1 - i] = u8((i + int(pg) + 1) % 251)
	}
}

fake_table := page.Page_Source_Table {
	source_id     = fake_id,
	page_count    = fake_count,
	page_meta     = fake_meta,
	text_layer    = fake_text,
	image_regions = fake_regions,
	render        = fake_render,
}

fake_source :: proc(f: ^Fake_Source) -> page.Page_Source {
	return page.Page_Source{state = f, table = &fake_table}
}

new_fake :: proc(id: u64 = 1, w: f32 = 612, h: f32 = 792, mode := Fake_Mode.Ok) -> Fake_Source {
	return Fake_Source{id = id, meta = page.Page_Meta{width = w, height = h, kind = page.source_kind_pdf()}, mode = mode}
}

// Poll until the worker has no job left for the owner.
settle :: proc(t: ^testing.T, c: ^Page_Bitmap_Cache) -> (res: page.Resource_Error) {
	for _ in 0 ..< 10000 {
		_, r := cache_poll(c)
		if res == .None {
			res = r
		}
		if job_count(&c.core) == 0 {
			return
		}
		time.sleep(time.Millisecond)
	}
	testing.expect(t, false, "settle timed out")
	return
}

poll_until :: proc(c: ^Page_Bitmap_Cache, want: int) -> int {
	total := 0
	for _ in 0 ..< 10000 {
		n, _ := cache_poll(c)
		total += n
		if total >= want {
			break
		}
		time.sleep(time.Millisecond)
	}
	return total
}

Recorder :: struct {
	events: [dynamic]Drop,
}

record_drop :: proc(state: rawptr, event: Drop) {
	r := (^Recorder)(state)
	append(&r.events, event)
}

flush_into :: proc(c: ^Page_Bitmap_Cache, r: ^Recorder) {
	cache_flush(c, r, record_drop)
}

small_config :: proc() -> Cache_Config {
	return Cache_Config{max_entries = 16, max_bytes = 64 * 1024 * 1024}
}

page_key :: proc(pg: u32, width: u32 = 120, lod := Lod.Page) -> Cache_Key {
	return Cache_Key{source_id = 1, page = pg, lod = lod, width_px = width}
}

// ---------------------------------------------------------------------------

@(test)
test_height_derivation :: proc(t: ^testing.T) {
	h, ok := derive_height(120, 612, 792)
	testing.expect(t, ok)
	testing.expect_value(t, h, u32(155)) // 155.29
	h, _ = derive_height(5, 2, 1)
	testing.expect_value(t, h, u32(3)) // 2.5 rounds half up
	h, _ = derive_height(7, 2, 1)
	testing.expect_value(t, h, u32(4)) // 3.5
	h, _ = derive_height(1, 100, 1)
	testing.expect_value(t, h, u32(1)) // minimum one
	h, _ = derive_height(0, 100, 1)
	testing.expect_value(t, h, u32(1))
	h, ok = derive_height(max(u32), 1, 1e30)
	testing.expect(t, ok)
	testing.expect_value(t, h, max(u32)) // saturates
	nan := transmute(f32)u32(0x7fc00000)
	inf := transmute(f32)u32(0x7f800000)
	_, ok = derive_height(10, 0, 5)
	testing.expect(t, !ok)
	_, ok = derive_height(10, 5, 0)
	testing.expect(t, !ok)
	_, ok = derive_height(10, -1, 5)
	testing.expect(t, !ok)
	_, ok = derive_height(10, nan, 5)
	testing.expect(t, !ok)
	_, ok = derive_height(10, 5, inf)
	testing.expect(t, !ok)
	testing.expect(t, math.is_nan(nan))
}

@(test)
test_headless_pipeline_lease_outlives_eviction :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	src := new_fake()
	c: Page_Bitmap_Cache
	testing.expect_value(t, cache_init(&c, small_config(), nil, a), page.Resource_Error.None)
	defer cache_shutdown(&c)
	id, res := cache_register(&c, fake_source(&src))
	testing.expect_value(t, res, page.Resource_Error.None)
	k := page_key(3)
	testing.expect_value(t, cache_request(&c, id, []Cache_Key{k}), page.Resource_Error.None)
	lease: Image_Lease
	second: Image_Lease
	look: Lookup
	look, lease, res = cache_get(&c, k)
	testing.expect_value(t, look, Lookup.Pending)
	testing.expect(t, lease.image == nil)
	testing.expect_value(t, settle(t, &c), page.Resource_Error.None)
	testing.expect_value(t, intrinsics.atomic_load(&src.last_page), u32(3))
	testing.expect_value(t, intrinsics.atomic_load(&src.last_w), u32(120))
	testing.expect_value(t, intrinsics.atomic_load(&src.last_h), u32(155))

	look, lease, res = cache_get(&c, k)
	testing.expect_value(t, look, Lookup.Ready)
	testing.expect_value(t, res, page.Resource_Error.None)
	w, h := image_size(lease)
	testing.expect_value(t, w, u32(120))
	testing.expect_value(t, h, u32(155))
	px := image_pixels(lease)
	testing.expect_value(t, len(px), 120 * 155 * 4)
	testing.expect_value(t, px[0], u8(3))
	testing.expect_value(t, px[5], u8(8))
	testing.expect(t, image_texture(lease) == nil)
	look, second, res = cache_get(&c, k)
	testing.expect_value(t, look, Lookup.Ready)
	testing.expect(t, image_same(lease, second))
	image_release(&second)
	testing.expect(t, second.image == nil)
	testing.expect_value(t, inspect(&c.core, k).bytes, u64(120 * 155 * 4))

	cache_mark_painted(&c, k)
	cache_mark_painted(&c, k)
	rec: Recorder
	defer delete(rec.events)
	cache_release_consumer(&c, id)
	testing.expect_value(t, len(rec.events), 0) // queued until the next flush
	flush_into(&c, &rec)
	testing.expect_value(t, len(rec.events), 1)
	testing.expect_value(t, rec.events[0].reason, Evict_Reason.Source_Released)
	testing.expect_value(t, rec.events[0].generation, image_generation(lease))
	testing.expect_value(t, cache_payloads(&c), 0)
	// The lease is independent of the cache: still readable after eviction and delivery.
	testing.expect_value(t, image_pixels(lease)[0], u8(3))
	image_release(&lease)
	flush_into(&c, &rec)
	testing.expect_value(t, len(rec.events), 1)
}

@(test)
test_half_tie_and_minimum_height_reach_the_source :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	src := new_fake(1, 2, 1)
	c: Page_Bitmap_Cache
	cache_init(&c, small_config(), nil, a)
	defer cache_shutdown(&c)
	id, _ := cache_register(&c, fake_source(&src))
	cache_request(&c, id, []Cache_Key{page_key(0, 5)})
	settle(t, &c)
	testing.expect_value(t, intrinsics.atomic_load(&src.last_h), u32(3))
	src2 := new_fake(2, 100, 1)
	id2, _ := cache_register(&c, fake_source(&src2))
	k2 := Cache_Key{source_id = 2, page = 0, lod = .Page, width_px = 1}
	cache_request(&c, id2, []Cache_Key{k2})
	settle(t, &c)
	testing.expect_value(t, intrinsics.atomic_load(&src2.last_h), u32(1))
}

@(test)
test_source_failures_defer_without_retry_or_leak :: proc(t: ^testing.T) {
	modes := [?]Fake_Mode{.No_Meta, .Bad_Meta, .Backend_Error, .Render_Cancelled, .Out_Of_Range, .Resource_Failure, .Short_Pixels, .Zero_Size, .Huge_Dims}
	for mode in modes {
		tr: mem.Tracking_Allocator
		a := begin_track(&tr)
		src := new_fake(1, 612, 792, mode)
		c: Page_Bitmap_Cache
		cache_init(&c, small_config(), nil, a)
		id, _ := cache_register(&c, fake_source(&src))
		k := page_key(1)
		testing.expect_value(t, cache_request(&c, id, []Cache_Key{k}), page.Resource_Error.None)
		res := settle(t, &c)
		if mode == .Resource_Failure {
			testing.expect_value(t, res, page.Resource_Error.Out_Of_Memory)
		} else {
			testing.expect_value(t, res, page.Resource_Error.None)
		}
		look, lease, _ := cache_get(&c, k)
		testing.expectf(t, look == .Deferred, "mode %v: lookup %v", mode, look)
		testing.expect(t, lease.image == nil)
		testing.expect_value(t, live_entries(&c.core), 0)
		calls := intrinsics.atomic_load(&src.render_calls) + intrinsics.atomic_load(&src.meta_calls)
		// Repeating the unchanged demand never retries.
		for _ in 0 ..< 5 {
			cache_request(&c, id, []Cache_Key{k})
		}
		cache_poll(&c)
		time.sleep(5 * time.Millisecond)
		testing.expect_value(t, intrinsics.atomic_load(&src.render_calls) + intrinsics.atomic_load(&src.meta_calls), calls)
		cache_shutdown(&c)
		end_track(t, &tr)
	}
}

@(test)
test_alternate_output_size_is_charged_by_actual_bytes :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	src := new_fake(1, 612, 792, .Alt_Size)
	src.alt_w = 3
	src.alt_h = 2
	c: Page_Bitmap_Cache
	cache_init(&c, small_config(), nil, a)
	defer cache_shutdown(&c)
	id, _ := cache_register(&c, fake_source(&src))
	k := page_key(0)
	cache_request(&c, id, []Cache_Key{k})
	testing.expect_value(t, settle(t, &c), page.Resource_Error.None)
	look, lease, _ := cache_get(&c, k)
	testing.expect_value(t, look, Lookup.Ready)
	w, h := image_size(lease)
	testing.expect_value(t, w, u32(3))
	testing.expect_value(t, h, u32(2))
	testing.expect_value(t, len(image_pixels(lease)), 24)
	testing.expect_value(t, live_bytes(&c.core), u64(24))
	image_release(&lease)
}

@(test)
test_withdrawn_result_is_rejected_before_upload :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	src := new_fake()
	src.block = true
	c: Page_Bitmap_Cache
	cache_init(&c, small_config(), nil, a)
	defer cache_shutdown(&c)
	id, _ := cache_register(&c, fake_source(&src))
	k := page_key(2)
	cache_request(&c, id, []Cache_Key{k})
	sync.sema_wait(&src.entered)
	cache_request(&c, id, nil) // withdraw while rendering
	sync.sema_post(&src.release)
	testing.expect_value(t, poll_until(&c, 1), 1)
	testing.expect_value(t, c.upload_attempts, 0)
	testing.expect_value(t, live_entries(&c.core), 0)
	testing.expect_value(t, cache_payloads(&c), 0)
	look, _, _ := cache_get(&c, k)
	testing.expect_value(t, look, Lookup.Missing)
}

// Unblocks a render only after the owner is seen to cancel its job and to wait for it.
Unblock :: struct {
	source:   ^Fake_Source,
	entries:  ^int, // the cache's counter of the wait the owner must be in
	returned: int, // atomic: the owner's call came back
	observed: bool, // read after the join
}

// lifetime: the job lives in the test's frame, which joins the helper before it returns.
unblock_after_wait :: proc(u: ^Unblock) {
	// The deadline only bounds a hang and is never a success.
	start := time.tick_now()
	seen := false
	for !seen && intrinsics.atomic_load(&u.returned) == 0 && time.tick_since(start) < 10 * time.Second {
		seen = page.cancel_token_is_cancelled(u.source.held) && intrinsics.atomic_load(u.entries) > 0
		thread.yield()
	}
	u.observed = seen
	sync.sema_post(&u.source.release)
}

start_unblock :: proc(t: ^testing.T, u: ^Unblock) -> ^thread.Thread {
	helper := thread.create_and_start_with_poly_data(u, unblock_after_wait, context)
	if !testing.expect(t, helper != nil, "helper thread") {
		sync.sema_post(&u.source.release) // the owner's call must still end
	}
	time.sleep(100 * time.Millisecond) // a late owner must still be waited for
	return helper
}

finish_unblock :: proc(t: ^testing.T, u: ^Unblock, helper: ^thread.Thread) {
	intrinsics.atomic_store(&u.returned, 1)
	if helper != nil {
		thread.destroy(helper) // joins
		testing.expect(t, u.observed, "the owner did not cancel and wait before the render was unblocked")
	}
}

@(test)
test_release_barrier_waits_for_a_cancellation_ignoring_backend :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	src := new_fake()
	src.block = true
	src.keep_token = true
	c: Page_Bitmap_Cache
	cache_init(&c, small_config(), nil, a)
	defer cache_shutdown(&c)
	id, _ := cache_register(&c, fake_source(&src))
	cache_request(&c, id, []Cache_Key{page_key(1), page_key(2)})
	sync.sema_wait(&src.entered) // page 1 is inside the backend, page 2 is queued
	defer page.cancel_token_release(&src.held)
	unblock := Unblock{source = &src, entries = &c.drain_waits}
	helper := start_unblock(t, &unblock)
	cache_release_consumer(&c, id)
	// The barrier returned only after the blocked call finished.
	testing.expect_value(t, intrinsics.atomic_load(&src.returned), 1)
	intrinsics.atomic_store(&src.closed, true) // the owner may now close the source
	finish_unblock(t, &unblock, helper)
	cache_poll(&c)
	time.sleep(20 * time.Millisecond)
	testing.expect_value(t, intrinsics.atomic_load(&src.render_calls), 1) // the queued borrow was removed
	testing.expect_value(t, intrinsics.atomic_load(&src.late_calls), 0)
	testing.expect_value(t, cache_payloads(&c), 0)
	// The id is free again: a source may be reopened under the same id.
	src2 := new_fake()
	id2, res := cache_register(&c, fake_source(&src2))
	testing.expect_value(t, res, page.Resource_Error.None)
	cache_request(&c, id2, []Cache_Key{page_key(1)})
	testing.expect_value(t, settle(t, &c), page.Resource_Error.None)
	look, lease, _ := cache_get(&c, page_key(1))
	testing.expect_value(t, look, Lookup.Ready)
	image_release(&lease)
}

@(test)
test_shutdown_waits_for_backend_and_is_idempotent :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	src := new_fake()
	src.block = true
	src.keep_token = true
	c: Page_Bitmap_Cache
	cache_init(&c, small_config(), nil, a)
	id, _ := cache_register(&c, fake_source(&src))
	cache_request(&c, id, []Cache_Key{page_key(1), page_key(2), page_key(3)})
	sync.sema_wait(&src.entered)
	defer page.cancel_token_release(&src.held)
	unblock := Unblock{source = &src, entries = &c.join_waits}
	helper := start_unblock(t, &unblock)
	cache_shutdown(&c)
	testing.expect_value(t, intrinsics.atomic_load(&src.returned), 1)
	intrinsics.atomic_store(&src.closed, true)
	finish_unblock(t, &unblock, helper)
	cache_shutdown(&c) // repeated
	time.sleep(10 * time.Millisecond)
	testing.expect_value(t, intrinsics.atomic_load(&src.late_calls), 0)
	testing.expect_value(t, intrinsics.atomic_load(&src.render_calls), 1)
}

@(test)
test_zero_and_partial_initialization_shutdown :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	zero: Page_Bitmap_Cache
	cache_shutdown(&zero)
	cache_shutdown(&zero)
	c: Page_Bitmap_Cache
	res := cache_init(&c, Cache_Config{max_entries = 0}, nil, a)
	testing.expect_value(t, res, page.Resource_Error.Overflow)
	cache_shutdown(&c)
	// Reinitialize and reuse the same storage.
	for _ in 0 ..< 3 {
		src := new_fake()
		testing.expect_value(t, cache_init(&c, small_config(), nil, a), page.Resource_Error.None)
		id, _ := cache_register(&c, fake_source(&src))
		cache_request(&c, id, []Cache_Key{page_key(0)})
		testing.expect_value(t, settle(t, &c), page.Resource_Error.None)
		cache_shutdown(&c)
		cache_shutdown(&c)
	}
}

@(test)
test_full_result_slot_never_blocks_shutdown_or_release :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	src := new_fake(1, 8, 8)
	c: Page_Bitmap_Cache
	cache_init(&c, small_config(), nil, a)
	id, _ := cache_register(&c, fake_source(&src))
	keys := make([]Cache_Key, 12, context.temp_allocator)
	for i in 0 ..< 12 {
		keys[i] = page_key(u32(i), 8)
	}
	cache_request(&c, id, keys)
	testing.expect(t, wait_done(&c, MAX_OUTSTANDING), "done list never filled")
	// The worker stops starting renders while the results are unconsumed.
	rendered := intrinsics.atomic_load(&src.render_calls)
	testing.expect(t, rendered == MAX_OUTSTANDING, "worker must stop exactly at the outstanding bound")
	// Releasing while the done list is full still completes: queued work is removed.
	cache_release_consumer(&c, id)
	cache_shutdown(&c)

	// Polling frees space and every job completes.
	cache_init(&c, small_config(), nil, a)
	id, _ = cache_register(&c, fake_source(&src))
	cache_request(&c, id, keys)
	testing.expect_value(t, settle(t, &c), page.Resource_Error.None)
	testing.expect_value(t, live_entries(&c.core), 12)
	cache_shutdown(&c)
}

@(test)
test_shared_source_release_barrier_only_for_the_last_consumer :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	src := new_fake(1, 8, 8)
	c: Page_Bitmap_Cache
	cache_init(&c, small_config(), nil, a)
	defer cache_shutdown(&c)
	ca, _ := cache_register(&c, fake_source(&src))
	cb, _ := cache_register(&c, fake_source(&src))
	testing.expect_value(t, len(c.sources), 1)
	k := page_key(1, 8)
	cache_request(&c, ca, []Cache_Key{k})
	cache_request(&c, cb, []Cache_Key{k})
	testing.expect_value(t, settle(t, &c), page.Resource_Error.None)
	cache_mark_painted(&c, k)
	cache_release_consumer(&c, ca)
	testing.expect_value(t, len(c.sources), 1)
	look, lease, _ := cache_get(&c, k)
	testing.expect_value(t, look, Lookup.Ready)
	image_release(&lease)
	rec: Recorder
	defer delete(rec.events)
	cache_release_consumer(&c, cb)
	testing.expect_value(t, len(c.sources), 0)
	flush_into(&c, &rec)
	testing.expect_value(t, len(rec.events), 1)
	cache_release_consumer(&c, cb) // repeated: no-op
	cache_release_consumer(&c, Consumer_Id(77))
}

@(test)
test_delay_pressure_and_retry_through_the_worker :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	src := new_fake(1, 1, 1) // width 1 renders 1 x 1 images of four bytes
	c: Page_Bitmap_Cache
	cache_init(&c, Cache_Config{max_entries = 1, max_bytes = 4}, nil, a)
	defer cache_shutdown(&c)
	ca, _ := cache_register(&c, fake_source(&src))
	cb, _ := cache_register(&c, fake_source(&src))
	ka := page_key(1, 1)
	kb := page_key(2, 1)
	cache_request(&c, ca, []Cache_Key{ka})
	settle(t, &c)
	cache_mark_painted(&c, ka)
	cache_request(&c, cb, []Cache_Key{kb})
	// A request after B started is newer than B: A is protected and B is refused.
	look, lease, _ := cache_get(&c, ka)
	testing.expect_value(t, look, Lookup.Ready)
	image_release(&lease)
	settle(t, &c)
	testing.expect_value(t, inspect(&c.core, kb).lookup, Lookup.Deferred)
	testing.expect_value(t, live_entries(&c.core), 1)
	cache_set_visible(&c, ca, false)
	cache_request(&c, cb, []Cache_Key{kb}) // meaningful change cleared the deferral: retry
	settle(t, &c)
	look, lease, _ = cache_get(&c, kb)
	testing.expect_value(t, look, Lookup.Ready)
	image_release(&lease)
	rec: Recorder
	defer delete(rec.events)
	flush_into(&c, &rec)
	testing.expect_value(t, len(rec.events), 1)
	testing.expect_value(t, rec.events[0].key, ka)
	testing.expect_value(t, rec.events[0].reason, Evict_Reason.Lru)
	testing.expect_value(t, cache_payloads(&c), 1)
}

@(test)
test_upload_failure_is_deferred_without_leaks :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	src := new_fake(1, 8, 8)
	c: Page_Bitmap_Cache
	cache_init(&c, small_config(), nil, a)
	defer cache_shutdown(&c)
	c.fail_upload_at = 1
	id, _ := cache_register(&c, fake_source(&src))
	k := page_key(1, 8)
	cache_request(&c, id, []Cache_Key{k})
	testing.expect_value(t, settle(t, &c), page.Resource_Error.Out_Of_Memory)
	testing.expect_value(t, inspect(&c.core, k).lookup, Lookup.Deferred)
	testing.expect_value(t, cache_payloads(&c), 0)
	testing.expect_value(t, live_bytes(&c.core), u64(0))
}

// ---------------------------------------------------------------------------
// Memory failure sweep through the whole wrapper

@(private = "file")
sweep_scenario :: proc(t: ^testing.T, c: ^Page_Bitmap_Cache, src: ^Fake_Source, alloc: mem.Allocator) {
	if cache_init(c, Cache_Config{max_entries = 3, max_bytes = 4096}, nil, alloc) != .None {
		return
	}
	id, rres := cache_register(c, fake_source(src))
	if rres != .None {
		return
	}
	keys := []Cache_Key{page_key(1, 8), page_key(2, 8), page_key(3, 8)}
	_ = cache_request(c, id, keys)
	settle(t, c)
	for k in keys {
		look, lease, _ := cache_get(c, k)
		if look == .Ready {
			cache_mark_painted(c, k)
		}
		image_release(&lease)
	}
	rec: Recorder
	defer delete(rec.events)
	flush_into(c, &rec)
	cache_release_consumer(c, id)
	flush_into(c, &rec)
	// No phantom Pending key remains.
	for k in keys {
		look, _, _ := cache_get(c, k)
		testing.expect(t, look != .Pending)
	}
	check_invariants(t, &c.core)
}

@(test)
test_memory_failure_sweep_through_the_wrapper :: proc(t: ^testing.T) {
	for n in 1 ..= 400 {
		tr: mem.Tracking_Allocator
		base := begin_track(&tr)
		fa: Fail_Alloc
		alloc := fail_alloc_make(&fa, base)
		arm(&fa, n)
		src := new_fake(1, 8, 8)
		c: Page_Bitmap_Cache
		sweep_scenario(t, &c, &src, alloc)
		cache_shutdown(&c)
		end_track(t, &tr)
		if !did_fail(&fa) {
			testing.expectf(t, n > 10, "sweep ended too early at %d", n)
			return
		}
	}
	testing.expect(t, false, "sweep did not converge")
}

// ---------------------------------------------------------------------------
// Realistic pressure

@(test)
test_realistic_pressure_with_pinned_images_and_delayed_polling :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	// One page-shaped source: thumbnails at 160 px wide, pages at 1536 and 2048 px wide.
	src := new_fake(1, 1536, 2048)
	c: Page_Bitmap_Cache
	cache_init(&c, Cache_Config{max_entries = 8, max_bytes = 32 * 1024 * 1024}, nil, a)
	defer cache_shutdown(&c)
	id, _ := cache_register(&c, fake_source(&src))

	// Independent size model: height = round(width * 2048 / 1536), four bytes per pixel.
	size_of_key :: proc(k: Cache_Key) -> u64 {
		h := u64(f64(k.width_px) * 2048.0 / 1536.0 + 0.5)
		return u64(k.width_px) * h * 4
	}

	pinned: [dynamic]Image_Lease
	defer delete(pinned)
	leased := 0
	released := 0
	known: [dynamic]Cache_Key
	defer delete(known)
	rec: Recorder
	defer delete(rec.events)
	seed: u64 = 0x9E3779B97F4A7C15
	for step in 0 ..< 48 {
		pg := u32(step / 2)
		width := u32(1536) if step % 3 != 0 else u32(2048)
		keys := [4]Cache_Key{page_key(pg, width), page_key(pg + 1, 160, .Thumbnail), page_key(pg + 2, 160, .Thumbnail), page_key(pg + 3, 160, .Thumbnail)}
		for k in keys {
			found := false
			for old in known {
				found = found || old == k
			}
			if !found {
				append(&known, k)
			}
		}
		cache_request(&c, id, keys[:])
		if step % 3 == 2 { 	// delayed polling
			settle(t, &c)
		} else {
			cache_poll(&c)
		}
		for k in keys {
			look, lease, _ := cache_get(&c, k)
			if look == .Ready {
				leased += 1
				cache_mark_painted(&c, k)
				seed ~= seed << 13
				seed ~= seed >> 7
				seed ~= seed << 17
				if seed % 3 == 0 && len(pinned) < 4 {
					append(&pinned, lease) // pinned across evictions
				} else {
					image_release(&lease)
					released += 1
				}
			}
		}
		if step % 5 == 4 {
			flush_into(&c, &rec)
		}
		// Recompute the live bytes independently of the cache.
		sum: u64 = 0
		count := 0
		for k in known {
			if inspect(&c.core, k).lookup == .Ready {
				sum += size_of_key(k)
				count += 1
			}
		}
		testing.expect_value(t, sum, live_bytes(&c.core))
		testing.expect(t, count <= 8)
		testing.expect(t, live_bytes(&c.core) <= 32 * 1024 * 1024)
		check_invariants(t, &c.core)
	}
	settle(t, &c)
	for &p in pinned {
		w, h := image_size(p)
		testing.expect(t, w > 0 && h > 0)
		image_release(&p)
		released += 1
	}
	testing.expect_value(t, released, leased)
	cache_release_consumer(&c, id)
	flush_into(&c, &rec)
	testing.expect_value(t, cache_payloads(&c), 0)
	testing.expect_value(t, job_count(&c.core), 0)
	testing.expect_value(t, len(c.queue), 0)
	testing.expect_value(t, len(c.done), 0)
}
