#+test
#+build darwin
package pdf_cache

// Offscreen macOS Metal gate for the RGBA8 upload path. A missing Metal device leaves the
// gate UNVERIFIED (the test fails and returns); it never silently passes as verified.

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import gt "../../vendor/gekko/gputest"
import gfx "../../vendor/gekko/gpu"
import images "../../vendor/gekko/images"
import page "../page"

FIX_W :: 5
FIX_H :: 3

// Asymmetric: odd width, several rows, red unequal to blue, alpha neither 0 nor 255 nor equal.
fixture_pixel :: proc(x, y: int) -> [4]u8 {
	return {u8(20 + x * 37 + y * 3), u8(100 + x * 5 + y * 40), u8(240 - x * 31 - y * 11), u8(255 - (x + y * FIX_W) * 14)}
}

Fixture :: struct {
	renders: int,
}

fixture_id :: proc(state: rawptr) -> u64 {
	return 9
}

fixture_count :: proc(state: rawptr) -> u32 {
	return 4
}

fixture_meta :: proc(state: rawptr, pg: u32) -> (page.Page_Meta, bool) {
	if pg == 2 {
		// Very wide and one row tall: a texture beyond the device limit that stays small.
		return page.Page_Meta{width = 20000, height = 1, kind = page.source_kind_pdf()}, true
	}
	return page.Page_Meta{width = FIX_W, height = FIX_H, kind = page.source_kind_pdf()}, true
}

fixture_render :: proc(state: rawptr, pg, width_px, height_px: u32, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	f := (^Fixture)(state)
	intrinsics.atomic_add(&f.renders, 1)
	bm, res := page.bitmap_init(width_px, height_px, allocator)
	if res != .None {
		return {}, {}, res
	}
	for y in 0 ..< int(height_px) {
		for x in 0 ..< int(width_px) {
			px: [4]u8
			if pg == 0 {
				px = fixture_pixel(x, y)
			} else {
				px = {0xAA, 0x55, 0x11, 0xFF}
			}
			o := (y * int(width_px) + x) * 4
			copy(bm.pixels[o:o + 4], px[:])
		}
	}
	return bm, {}, .None
}

fixture_table := page.Page_Source_Table {
	source_id     = fixture_id,
	page_count    = fixture_count,
	page_meta     = fixture_meta,
	text_layer    = fake_text,
	image_regions = fake_regions,
	render        = fixture_render,
}

@(private = "file")
encode_frame :: proc(t: ^testing.T, fixture: ^gt.Fixture, painter: ^images.Painter,
                     source: ^gfx.Texture, color: ^gt.Color, cmd: ^gt.Command) -> bool {
	size := [2]int{FIX_W, FIX_H}
	if !testing.expect_value(t, gt.begin(fixture, cmd, color, size), gt.Status.Ok) {return false}
	ok := false
	defer if !ok {assert(gt.discard(cmd) == .Ok)}
	enc, st := gt.open(cmd, .Clear, {})
	if !testing.expect_value(t, st, gt.Status.Ok) {return false}
	// Sample one texel per pixel. A source factor of one over transparent
	// black preserves all four bytes, even for RGB values above alpha.
	rect := gfx.Rect{0, 0, FIX_W, FIX_H}
	draws := []images.Draw{{texture = source, bounds = rect, clip = rect, alpha = .Premultiplied}}
	err := images.emit_draws(painter, enc, gt.target(color), {FIX_W, FIX_H}, draws)
	assert(gt.end(cmd) == .Ok)
	if !testing.expect_value(t, err, images.Error.None) {return false}
	ok = testing.expect_value(t, gt.stage_bgra(cmd, size), gt.Status.Ok)
	return ok
}

@(private = "file")
check_readback :: proc(t: ^testing.T, bytes: []u8, which: string, bgra: bool) {
	if !testing.expect_value(t, len(bytes), 4 * FIX_W * FIX_H) {return}
	for y in 0 ..< FIX_H {
		for x in 0 ..< FIX_W {
			want := fixture_pixel(x, y)
			for ch in 0 ..< 4 {
				channel := 2 - ch if bgra && (ch == 0 || ch == 2) else ch
				got := bytes[4 * (y * FIX_W + x) + channel]
				if got != want[ch] {
					testing.expectf(t, false, "%s: texel (%d,%d) channel %d: got %d want %d", which, x, y, ch, got, want[ch])
					return
				}
			}
		}
	}
}

@(test)
test_metal_rgba_texture_survives_eviction_and_shutdown_before_commit :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), gt.Status.Ok) {return}
	defer assert(gt.destroy(&fixture) == .Ok)
	device := gfx.borrow_device(gt.renderer(&fixture))
	painter, err := images.painter_create(device)
	if !testing.expect_value(t, err, images.Error.None) {return}
	defer images.painter_destroy(&painter)
	target1, target2: gt.Color
	if !testing.expect_value(t, gt.make_color(&fixture, &target1, {FIX_W, FIX_H}, .Private), gt.Status.Ok) {return}
	defer assert(gt.release_color(&target1) == .Ok)
	if !testing.expect_value(t, gt.make_color(&fixture, &target2, {FIX_W, FIX_H}, .Private), gt.Status.Ok) {return}
	defer assert(gt.release_color(&target2) == .Ok)

	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	fix: Fixture
	source := page.Page_Source {
		state = &fix,
		table = &fixture_table,
	}
	c: Page_Bitmap_Cache
	testing.expect_value(t, cache_init(&c, small_config(), device, a), page.Resource_Error.None)
	defer cache_shutdown(&c)
	id, _ := cache_register(&c, source)
	key := Cache_Key {
		source_id = 9,
		page      = 0,
		lod       = .Page,
		width_px  = FIX_W,
	}
	cache_request(&c, id, []Cache_Key{key})
	testing.expect_value(t, settle(t, &c), page.Resource_Error.None)
	look: Lookup
	lease1, lease2, lease3: Image_Lease
	look, lease1, _ = cache_get(&c, key)
	testing.expect_value(t, look, Lookup.Ready)
	tex := image_texture(lease1)
	if !testing.expect(t, tex != nil, "metal lease carries a texture") {
		return
	}
	testing.expect(t, image_pixels(lease1) == nil, "no second CPU copy")
	upload: [FIX_W * FIX_H * 4]u8
	// The fixture checks format, usage and exact dimensions before copying.
	testing.expect_value(t, gt.read_upload_rgba8(&fixture, tex, {FIX_W, FIX_H}, upload[:]), gt.Status.Ok)
	check_readback(t, upload[:], "upload", false)
	cache_mark_painted(&c, key)

	cmd1, cmd2: gt.Command
	first := encode_frame(t, &fixture, &painter, tex, &target1, &cmd1)
	look, lease2, _ = cache_get(&c, key)
	testing.expect_value(t, look, Lookup.Ready)
	testing.expect(t, image_texture(lease2) == tex, "a hit reuses the texture")
	testing.expect_value(t, cache_uploads(&c), 1)
	testing.expect_value(t, intrinsics.atomic_load(&fix.renders), 1)
	second := encode_frame(t, &fixture, &painter, image_texture(lease2), &target2, &cmd2)
	if !first || !second {
		if first {assert(gt.discard(&cmd1) == .Ok)}
		if second {assert(gt.discard(&cmd2) == .Ok)}
		image_release(&lease1)
		image_release(&lease2)
		return
	}

	// Release every owner before either frame is committed.
	image_release(&lease1)
	image_release(&lease2)
	cache_release_consumer(&c, id)
	rec: Recorder
	defer delete(rec.events)
	flush_into(&c, &rec)
	testing.expect_value(t, len(rec.events), 1)
	testing.expect_value(t, rec.events[0].reason, Evict_Reason.Source_Released)
	testing.expect_value(t, cache_payloads(&c), 0)

	// Replace the evicted image: the new texture must not alias the one still being encoded.
	id2, _ := cache_register(&c, source)
	other := Cache_Key {
		source_id = 9,
		page      = 1,
		lod       = .Page,
		width_px  = FIX_W,
	}
	cache_request(&c, id2, []Cache_Key{other})
	testing.expect_value(t, settle(t, &c), page.Resource_Error.None)
	look, lease3, _ = cache_get(&c, other)
	testing.expect_value(t, look, Lookup.Ready)
	testing.expect(t, image_texture(lease3) != tex, "evicted texture is not recycled")
	image_release(&lease3)
	cache_shutdown(&c) // before commit; the command buffers keep the first texture alive

	assert(gt.commit(&cmd1) == .Ok)
	assert(gt.commit(&cmd2) == .Ok)
	commands := [2]^gt.Command{&cmd1, &cmd2}
	for cmd, i in commands {
		defer assert(gt.close(cmd) == .Ok)
		if !testing.expect_value(t, gt.wait(cmd), gt.Status.Ok) {continue}
		data, st := gt.take_bgra(cmd)
		if !testing.expect_value(t, st, gt.Status.Ok) {continue}
		defer delete(data)
		check_readback(t, data, "frame 1" if i == 0 else "frame 2", true)
	}
}

@(test)
test_metal_upload_failure_is_deferred_without_leaks :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), gt.Status.Ok) {return}
	defer assert(gt.destroy(&fixture) == .Ok)
	device := gfx.borrow_device(gt.renderer(&fixture))
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	fix: Fixture
	source := page.Page_Source {
		state = &fix,
		table = &fixture_table,
	}
	c: Page_Bitmap_Cache
	testing.expect_value(t, cache_init(&c, small_config(), device, a), page.Resource_Error.None)
	defer cache_shutdown(&c)
	id, _ := cache_register(&c, source)

	// Injected device allocation failure.
	c.fail_upload_at = 1
	k1 := Cache_Key {
		source_id = 9,
		page      = 0,
		lod       = .Page,
		width_px  = FIX_W,
	}
	cache_request(&c, id, []Cache_Key{k1})
	testing.expect_value(t, settle(t, &c), page.Resource_Error.Out_Of_Memory)
	testing.expect_value(t, inspect(&c.core, k1).lookup, Lookup.Deferred)
	testing.expect_value(t, cache_uploads(&c), 0)

	// A texture beyond the device limit fails the real allocation path.
	k2 := Cache_Key {
		source_id = 9,
		page      = 2,
		lod       = .Thumbnail,
		width_px  = MAX_TEXTURE_DIM + 1,
	}
	cache_request(&c, id, []Cache_Key{k2})
	settle(t, &c)
	testing.expect_value(t, inspect(&c.core, k2).lookup, Lookup.Deferred)
	testing.expect_value(t, cache_payloads(&c), 0)
	testing.expect_value(t, live_bytes(&c.core), u64(0))
}
