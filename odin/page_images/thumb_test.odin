#+test
#+build darwin
package page_images

// Native thumbnail-request tests. Each case renders a real ImageIO image and reads the
// recorded kCGImageSourceThumbnailMaxPixelSize and the returned thumbnail size from the
// thumb_obs seam, so "no full-resolution decode when a thumbnail suffices" is observed on
// the actual codec rather than only on the pure thumbnail_edge function.

import "core:fmt"
import "core:testing"
import "../../vendor/gekko/image_codec/container"
import "../page"
import fx "fixtures"

Thumb_Case :: struct {
	sw, sh: int, // stored (and displayed) source size
	tw, th: u32, // render target
	edge:   u32, // required kCGImageSourceThumbnailMaxPixelSize
}

// Proportional minor axis for a major-axis edge, as the floor and ceiling ImageIO may use.
@(private = "file")
minor_bounds :: proc(major_src, minor_src: int, edge: u64) -> (lo, hi: u64) {
	num := u64(minor_src) * edge
	lo = num / u64(major_src)
	hi = (num + u64(major_src) - 1) / u64(major_src)
	return max(lo, 1), max(hi, 1)
}

@(private = "file")
thumb_cases := [?]Thumb_Case {
	{4000, 3000, 32, 24, 32}, // large source, tiny target: a 32x24 thumbnail
	{3000, 4000, 24, 32, 32}, // swapped axes
	{400, 100, 100, 100, 400}, // target wider than proportional: the major axis is needed
	{100, 400, 100, 100, 400}, // swapped
	{2000, 40, 40, 40, 2000}, // extreme aspect
	{40, 2000, 40, 40, 2000}, // swapped
	{12, 16, 120, 160, 16}, // upscale is capped at the source size
	{16, 12, 160, 120, 16}, // swapped
	{7, 3, 2, 2, 5}, // fractional ceiling
	{3, 7, 2, 2, 5}, // swapped (edge 5 on a 3x7 source requests 2.14 x 5)
}

@(private = "file")
render_and_observe :: proc(t: ^testing.T, path: string, c: Thumb_Case, label: string) {
	deck, err := deck_open([]string{path})
	if !error_is_ok(err) {
		testing.expectf(t, false, "%s: open failed: %v", label, err)
		return
	}
	defer deck_destroy(&deck)
	meta, _ := page.page_source_page_meta(deck_source(deck), 0)
	testing.expectf(t, int(meta.width) == c.sw && int(meta.height) == c.sh, "%s: displayed %vx%v", label, meta.width, meta.height)
	// the independently computed expectation, not the production function
	native_reset()
	bm, rerr, res := page.page_source_render(deck_source(deck), 0, c.tw, c.th, nil)
	defer page.bitmap_destroy(&bm)
	testing.expectf(t, rerr.kind == .None && res == .None, "%s: render failed %v/%v", label, rerr.kind, res)
	testing.expectf(t, native_obs().reached[.Frame] == 1, "%s: %d thumbnail requests, want exactly 1", label, native_obs().reached[.Frame])
	testing.expectf(t, native_obs().edge == c.edge, "%s: requested MaxPixelSize %d, want %d", label, native_obs().edge, c.edge)
	testing.expectf(t, container.thumbnail_edge(u32(c.sw), u32(c.sh), c.tw, c.th) == c.edge, "%s: pure edge disagrees with the table", label)
	major := max(c.sw, c.sh)
	if c.edge == u32(major) {
		testing.expectf(t, u64(native_obs().frame.x) == u64(c.sw) && u64(native_obs().frame.y) == u64(c.sh), "%s: full-size request returned %dx%d", label, u64(native_obs().frame.x), u64(native_obs().frame.y))
	} else if c.sw >= c.sh {
		lo, hi := minor_bounds(c.sw, c.sh, u64(c.edge))
		testing.expectf(t, u64(native_obs().frame.x) == u64(c.edge) && u64(native_obs().frame.y) >= lo && u64(native_obs().frame.y) <= hi, "%s: returned %dx%d, want %dx[%d..%d]", label, u64(native_obs().frame.x), u64(native_obs().frame.y), c.edge, lo, hi)
	} else {
		lo, hi := minor_bounds(c.sh, c.sw, u64(c.edge))
		testing.expectf(t, u64(native_obs().frame.y) == u64(c.edge) && u64(native_obs().frame.x) >= lo && u64(native_obs().frame.x) <= hi, "%s: returned %dx%d, want [%d..%d]x%d", label, u64(native_obs().frame.x), u64(native_obs().frame.y), lo, hi, c.edge)
	}
	// the thumbnail never exceeds the source in either axis, and never the whole image when
	// a smaller edge was sufficient
	testing.expectf(t, u64(native_obs().frame.x) <= u64(c.sw) && u64(native_obs().frame.y) <= u64(c.sh), "%s: thumbnail %dx%d larger than source", label, u64(native_obs().frame.x), u64(native_obs().frame.y))
	if c.edge < u32(major) {
		testing.expectf(t, u64(native_obs().frame.x) * u64(native_obs().frame.y) < u64(c.sw) * u64(c.sh), "%s: decoded the full image", label)
	}
	// the output is exactly the target size, every pixel the source color, fully opaque
	testing.expectf(t, int(bm.width) == int(c.tw) && int(bm.height) == int(c.th) && len(bm.pixels) == int(c.tw * c.th * 4), "%s: bitmap %dx%d with %d bytes", label, bm.width, bm.height, len(bm.pixels))
	for y in 0 ..< int(c.th) {
		for x in 0 ..< int(c.tw) {
			got := [4]u8{bm.pixels[(y * int(c.tw) + x) * 4], bm.pixels[(y * int(c.tw) + x) * 4 + 1], bm.pixels[(y * int(c.tw) + x) * 4 + 2], bm.pixels[(y * int(c.tw) + x) * 4 + 3]}
			want := [4]u8{0x80, 0x80, 0x80, 255}
			if got != want {
				testing.expectf(t, false, "%s: pixel (%d,%d) = %v", label, x, y, got)
				return
			}
		}
	}
}

@(test)
test_thumbnail_requests_on_real_images :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "thumb")
	defer scratch_destroy(&s)
	for c, i in thumb_cases {
		label := fmt.tprintf("%dx%d->%dx%d", c.sw, c.sh, c.tw, c.th)
		// Small sources are RGB8: ImageIO's gray-to-sRGB conversion is not exact on tiny
		// resamples (3x7 yielded 133 for 128). Only the 12 MB case stays 8-bit gray, where
		// the stored size matters and the result is exact. Both carry an sRGB chunk.
		rgb := c.sw * c.sh <= 100_000
		ch := rgb ? 3 : 1
		pixels := make([]u8, c.sw * c.sh * ch)
		for k in 0 ..< len(pixels) {
			pixels[k] = 0x80
		}
		data := fx.png(c.sw, c.sh, rgb ? 2 : 0, pixels, true)
		delete(pixels)
		path := scratch_write(&s, fmt.tprintf("t%d.png", i), data)
		delete(data)
		render_and_observe(t, path, c, label)
		fx.remove_file(path)
	}
	testing.expect_value(t, native_balance(), 0)
}

// A target that needs nothing finer still asks for a bounded request on every format.
@(test)
test_thumbnail_request_per_format :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "thumb-fmt")
	defer scratch_destroy(&s)
	png := fx.png_solid(64, 48, 12, 34, 56, 255)
	jpg := fx.jpeg_solid(64, 48, 12, 34, 56)
	webp := fx.webp_solid(64, 48, 12, 34, 56)
	defer delete(png)
	defer delete(jpg)
	defer delete(webp)
	paths := [3]string{scratch_write(&s, "a.png", png), scratch_write(&s, "a.jpg", jpg), scratch_write(&s, "a.webp", webp)}
	for p, i in paths {
		deck, err := deck_open([]string{p})
		testing.expect(t, error_is_ok(err))
		native_reset()
		bm, rerr, res := page.page_source_render(deck_source(deck), 0, 8, 6, nil)
		testing.expectf(t, rerr.kind == .None && res == .None, "format %d render failed", i)
		testing.expectf(t, native_obs().reached[.Frame] == 1 && native_obs().edge == 8, "format %d: %d requests, MaxPixelSize %d, want 1 and 8", i, native_obs().reached[.Frame], native_obs().edge)
		testing.expectf(t, u64(native_obs().frame.x) == 8 && u64(native_obs().frame.y) == 6, "format %d returned %dx%d, want 8x6", i, u64(native_obs().frame.x), u64(native_obs().frame.y))
		page.bitmap_destroy(&bm)
		deck_destroy(&deck)
	}
	// a rejected render never reaches ImageIO at all
	deck, _ := deck_open([]string{paths[0]})
	native_reset()
	_, rerr, _ := page.page_source_render(deck_source(deck), 5, 8, 6, nil)
	testing.expect_value(t, rerr.kind, page.Render_Error_Kind.Page_Out_Of_Range)
	testing.expect_value(t, native_obs().reached[.Frame], 0)
	_, rerr2, res2 := page.page_source_render(deck_source(deck), 0, 16385, 1, nil)
	testing.expect(t, rerr2.kind == .None && res2 == .Overflow)
	testing.expect_value(t, native_obs().reached[.Frame], 0)
	deck_destroy(&deck)
	testing.expect_value(t, native_balance(), 0)
}

// A copy blend never depends on what the destination held. Draw over a nonzero buffer
// through the same CoreGraphics calls the renderer uses and require an exact replacement.
@(test)
test_copy_blend_replaces_nonzero_destination :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "blend")
	defer scratch_destroy(&s)
	rgba := []u8{255, 0, 0, 128, 0, 0, 255, 255}
	data := fx.png(2, 1, 6, rgba)
	defer delete(data)
	p := scratch_write(&s, "a.png", data)
	deck, err := deck_open([]string{p})
	testing.expect(t, error_is_ok(err))
	defer deck_destroy(&deck)
	native_prefill(0xAA)
	defer native_reset()
	bm, rerr, res := page.page_source_render(deck_source(deck), 0, 2, 1, nil)
	testing.expect(t, rerr.kind == .None && res == .None)
	defer page.bitmap_destroy(&bm)
	testing.expect_value(t, len(bm.pixels), 8)
	testing.expect_value(t, [4]u8{bm.pixels[0], bm.pixels[1], bm.pixels[2], bm.pixels[3]}, [4]u8{255, 0, 0, 128})
	testing.expect_value(t, [4]u8{bm.pixels[4], bm.pixels[5], bm.pixels[6], bm.pixels[7]}, [4]u8{0, 0, 255, 255})
}
