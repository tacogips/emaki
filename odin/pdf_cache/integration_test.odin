#+test
#+build darwin
package pdf_cache

// Integration tests of the asynchronous wrapper against the real worker and the real
// Page_Source table, with an independent recomputation of sizes, bytes and pixels.

import "base:intrinsics"
import "core:mem"
import "core:testing"
import page "../page"

@(test)
test_wrapper_residency_matches_union_with_exact_pixels_and_bytes :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	src := new_fake(1, 100, 50) // 2:1 pages
	c: Page_Bitmap_Cache
	testing.expect_value(t, cache_init(&c, Cache_Config{max_entries = 64, max_bytes = 1 << 26}, nil, a), page.Resource_Error.None)
	defer cache_shutdown(&c)
	ca, _ := cache_register(&c, fake_source(&src))
	cb, _ := cache_register(&c, fake_source(&src))

	// Widths chosen so that the expected height is exact: width / 2.
	k1 := Cache_Key{source_id = 1, page = 1, lod = .Thumbnail, width_px = 8}
	k2 := Cache_Key{source_id = 1, page = 2, lod = .Page, width_px = 20}
	k3 := Cache_Key{source_id = 1, page = 3, lod = .Page, width_px = 40}
	testing.expect_value(t, cache_request(&c, ca, []Cache_Key{k1, k2}), page.Resource_Error.None)
	testing.expect_value(t, cache_request(&c, cb, []Cache_Key{k2, k3}), page.Resource_Error.None)
	testing.expect_value(t, settle(t, &c), page.Resource_Error.None)

	rendered := 0
	want_bytes: u64 = 0
	keys := [3]Cache_Key{k1, k2, k3}
	for k in keys {
		look, lease, res := cache_get(&c, k)
		testing.expect_value(t, res, page.Resource_Error.None)
		testing.expect_value(t, look, Lookup.Ready)
		w, h := image_size(lease)
		testing.expect_value(t, w, k.width_px)
		testing.expect_value(t, h, k.width_px / 2)
		px := image_pixels(lease)
		testing.expect_value(t, len(px), int(w) * int(h) * 4)
		testing.expect_value(t, px[0], u8(k.page % 251))
		testing.expect_value(t, px[len(px) - 1], u8((len(px) - 1 + int(k.page)) % 251))
		testing.expect_value(t, image_bytes(lease), u64(len(px)))
		want_bytes += u64(len(px))
		rendered += 1
		image_release(&lease)
	}
	testing.expect_value(t, rendered, 3)
	testing.expect_value(t, live_bytes(&c.core), want_bytes)
	testing.expect_value(t, live_entries(&c.core), 3)

	// A repeated request starts nothing and renders nothing more.
	calls := intrinsics.atomic_load(&src.render_calls)
	testing.expect_value(t, cache_request(&c, ca, []Cache_Key{k1, k2}), page.Resource_Error.None)
	testing.expect_value(t, settle(t, &c), page.Resource_Error.None)
	testing.expect_value(t, intrinsics.atomic_load(&src.render_calls), calls)
	testing.expect_value(t, calls, 3)

	// Withdrawing every demand keeps the residents until the last consumer leaves.
	cache_request(&c, ca, nil)
	cache_request(&c, cb, nil)
	testing.expect_value(t, live_entries(&c.core), 3)
	for k in keys {
		cache_mark_painted(&c, k)
	}
	cache_release_consumer(&c, ca)
	testing.expect_value(t, live_entries(&c.core), 3)
	cache_release_consumer(&c, cb)
	testing.expect_value(t, live_entries(&c.core), 0)
	testing.expect_value(t, live_bytes(&c.core), u64(0))
	rec: Recorder
	defer delete(rec.events)
	flush_into(&c, &rec)
	testing.expect_value(t, len(rec.events), 3)
	for ev in rec.events {
		testing.expect_value(t, ev.reason, Evict_Reason.Source_Released)
	}
	testing.expect_value(t, cache_payloads(&c), 0)
}

@(test)
test_wrapper_eviction_under_entry_pressure_keeps_pinned_lease_pixels :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	src := new_fake(1, 4, 4)
	c: Page_Bitmap_Cache
	testing.expect_value(t, cache_init(&c, Cache_Config{max_entries = 2, max_bytes = 1 << 20}, nil, a), page.Resource_Error.None)
	defer cache_shutdown(&c)
	id, _ := cache_register(&c, fake_source(&src))
	k0 := page_key(10, 4)
	k1 := page_key(11, 4)
	k2 := page_key(12, 4)
	cache_request(&c, id, []Cache_Key{k0})
	settle(t, &c)
	look, pinned, _ := cache_get(&c, k0)
	testing.expect_value(t, look, Lookup.Ready)
	cache_mark_painted(&c, k0)
	// Move demand on: k0 becomes undemanded and is the Lru victim once the cache is full.
	cache_request(&c, id, []Cache_Key{k1})
	settle(t, &c)
	cache_request(&c, id, []Cache_Key{k2})
	settle(t, &c)
	testing.expect_value(t, live_entries(&c.core), 2)
	testing.expect_value(t, inspect(&c.core, k0).lookup, Lookup.Missing)
	rec: Recorder
	defer delete(rec.events)
	flush_into(&c, &rec)
	testing.expect_value(t, len(rec.events), 1)
	testing.expect_value(t, rec.events[0].reason, Evict_Reason.Lru)
	testing.expect_value(t, rec.events[0].generation, image_generation(pinned))
	// The evicted image stays readable and unmodified through the lease.
	px := image_pixels(pinned)
	testing.expect_value(t, len(px), 4 * 4 * 4)
	testing.expect_value(t, px[0], u8(10))
	testing.expect_value(t, px[63], u8((63 + 10) % 251))
	image_release(&pinned)
	testing.expect(t, pinned.image == nil)
}
