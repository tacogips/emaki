#+test
#+build darwin
package page_images

// What this package promises on top of Gekko's image_codec: damaged files are refused,
// error mapping, limits, the thumbnail budget and consistent orientation when scaling.

import "core:testing"
import "../page"
import fx "fixtures"

@(private = "file")
pattern :: proc(w, h: int) -> []u8 {
	rgb := make([]u8, w * h * 3, context.temp_allocator)
	for y in 0 ..< h {
		for x in 0 ..< w {
			at := (y * w + x) * 3
			rgb[at] = u8(x * 255 / (w - 1))
			rgb[at + 1] = u8(y * 255 / (h - 1))
			rgb[at + 2] = u8((x / 8 + y / 8) % 2 * 200)
		}
	}
	return rgb
}

@(private = "file")
open_status :: proc(s: ^Scratch, data: []u8) -> Error {
	deck, err := deck_open([]string{scratch_write(s, "f.bin", data)})
	deck_destroy(&deck)
	return err
}

@(test)
test_truncated_files_are_damaged :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "damaged")
	defer scratch_destroy(&s)
	names := [?]string{"png", "jpeg", "webp", "tiff"}
	files := [?][]u8{fx.png_solid(32, 24, 12, 34, 56, 255), fx.jpeg_solid(32, 24, 12, 34, 56), fx.webp_solid(32, 24, 12, 34, 56), fx.tiff_rgb(32, 24, pattern(32, 24), 1)}
	defer for f in files {delete(f)}
	for f, i in files {
		testing.expectf(t, error_is_ok(open_status(&s, f)), "%s: the whole file must open", names[i])
		inline := names[i] != "tiff"
		bm, ok := thumbnail(f, 16, 1 << 20)
		testing.expectf(t, ok == inline, "%s: whole thumbnail ok=%v", names[i], ok)
		page.bitmap_destroy(&bm)
		n := len(f)
		for cut in ([?]int{n / 4, n / 2, n * 3 / 4, n * 9 / 10, n - 1}) {
			err := open_status(&s, f[:cut])
			testing.expectf(t, err == error_status(.Invalid_Image, 0), "damaged %s cut at %d of %d: %v", names[i], cut, n, err)
			bad, shown := thumbnail(f[:cut], 16, 1 << 20)
			testing.expectf(t, !shown && bad.pixels == nil, "damaged %s cut at %d: thumbnail shown", names[i], cut)
			page.bitmap_destroy(&bad)
		}
	}
}

@(test)
test_open_error_mapping :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "mapping")
	defer scratch_destroy(&s)
	gif := []u8{0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x01, 0x00, 0x01, 0x00, 0x80, 0x00, 0x00, 0x0a, 0x14, 0x1e, 0xff, 0xff, 0xff, 0x2c, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x02, 0x02, 0x44, 0x01, 0x00, 0x3b}
	testing.expect_value(t, open_status(&s, gif), error_status(.Unsupported_Type, 0))
	testing.expect_value(t, open_status(&s, transmute([]u8)string("BM plain data of no accepted type")), error_status(.Invalid_Image, 0))
	// inline images take GIF, whose only pixel is colour 0 of its table, and refuse TIFF
	bm, ok := thumbnail(gif, 8, 4)
	testing.expect(t, ok && bm.width == 1 && bm.height == 1 && len(bm.pixels) == 4)
	if ok {
		testing.expect_value(t, [4]u8{bm.pixels[0], bm.pixels[1], bm.pixels[2], bm.pixels[3]}, [4]u8{10, 20, 30, 255})
	}
	page.bitmap_destroy(&bm)
	// stored axis 32768 and 64 Mi pixels are the last accepted values
	// (ImageIO may still refuse a header that promises far more pixels than the file holds,
	// so only the resource status is compared).
	Limit :: struct {
		w, h: u32,
		over: bool,
	}
	for c in ([?]Limit{{32768, 1, false}, {32769, 1, true}, {8192, 8192, false}, {8193, 8192, true}}) {
		data := fx.png_header(c.w, c.h)
		defer delete(data)
		got := open_status(&s, data)
		testing.expectf(t, (got == error_res(.Overflow, 0)) == c.over, "source limit %dx%d: %v", c.w, c.h, got)
	}
}

@(test)
test_thumbnail_limits :: proc(t: ^testing.T) {
	data := fx.png_solid(30, 10, 9, 99, 199, 255)
	defer delete(data)
	Case :: struct {
		edge:   u32,
		budget: u64,
		w, h:   u32, // zero: refused
	}
	cases := [?]Case {
		{4096, 1200, 30, 10},
		{4096, 1199, 0, 0},
		{7, 56, 7, 2},
		{7, 55, 0, 0},
		{2, 8, 2, 1}, // the short axis never rounds to zero
		{30, 0, 0, 0}, // an empty budget is not "no limit"
		{30, max(u64), 30, 10},
		{0, 1200, 0, 0},
		{4097, 1200, 0, 0},
	}
	for c in cases {
		bm, ok := thumbnail(data, c.edge, c.budget)
		testing.expectf(t, ok == (c.w != 0) && bm.width == c.w && bm.height == c.h && len(bm.pixels) == int(4 * c.w * c.h), "budget case %v gave ok=%v %dx%d", c, ok, bm.width, bm.height)
		page.bitmap_destroy(&bm)
	}
	// 16 MiB of encoded bytes is accepted, one more is not; the padding follows the image
	big := make([]u8, 16 << 20 + 1)
	defer delete(big)
	copy(big, data)
	bm, ok := thumbnail(big[:16 << 20], 30, 1200)
	testing.expect(t, ok)
	page.bitmap_destroy(&bm)
	_, over := thumbnail(big, 30, 1200)
	testing.expect(t, !over)
}

// Rotating or mirroring never changes the reduced picture: every orientation equals the
// upright render with its pixels moved. The third size value is the allowed difference per
// channel; CoreGraphics rounds a mirrored enlargement differently by one.
@(test)
test_scaled_orientations_match_upright :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "oriented")
	defer scratch_destroy(&s)
	SW, SH :: 160, 120
	rgb := pattern(SW, SH)
	for size in ([][3]int{{53, 40, 0}, {57, 31, 0}, {7, 5, 0}, {200, 90, 1}}) {
		w, h := size.x, size.y
		upright: page.Rgba_Bitmap
		defer page.bitmap_destroy(&upright)
		for o in 1 ..= 8 {
			data := fx.tiff_rgb(SW, SH, rgb, u16(o))
			defer delete(data)
			deck, err := deck_open([]string{scratch_write(&s, "o.tiff", data)})
			defer deck_destroy(&deck)
			dw, dh := w, h
			if o >= 5 {
				dw, dh = h, w
			}
			bm, rerr, res := page.page_source_render(deck_source(deck), 0, u32(dw), u32(dh), nil)
			if !testing.expectf(t, error_is_ok(err) && rerr.kind == .None && res == .None, "orientation %d failed", o) {
				return
			}
			if o == 1 {
				upright = bm
				continue
			}
			defer page.bitmap_destroy(&bm)
			wrong, worst := 0, 0
			for y in 0 ..< dh {
				for x in 0 ..< dw {
					u, v := x, y
					switch o {
					case 2: u, v = w - 1 - x, y
					case 3: u, v = w - 1 - x, h - 1 - y
					case 4: u, v = x, h - 1 - y
					case 5: u, v = y, x
					case 6: u, v = y, h - 1 - x
					case 7: u, v = w - 1 - y, h - 1 - x
					case 8: u, v = w - 1 - y, x
					}
					for c in 0 ..< 4 {
						d := abs(int(bm.pixels[(y * dw + x) * 4 + c]) - int(upright.pixels[(v * w + u) * 4 + c]))
						wrong += int(d != 0)
						worst = max(worst, d)
					}
				}
			}
			testing.expectf(t, worst <= size.z, "scaled orientation %d at %dx%d: %d bytes differ from upright by up to %d", o, w, h, wrong, worst)
		}
	}
}

@(private = "file", thread_local)
refusing: ^Fail_Alloc
@(private = "file", thread_local)
refused_token: page.Cancel_Token

// A cancel that arrives while the refused pixel allocation is being reported wins, as it
// does over every other failure.
@(test)
test_cancellation_beats_allocation_failure :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "cancel-oom")
	defer scratch_destroy(&s)
	png := fx.png_solid(3, 3, 1, 2, 3, 255)
	defer delete(png)
	deck, _ := deck_open([]string{scratch_write(&s, "p.png", png)})
	defer deck_destroy(&deck)
	f: Fail_Alloc
	a := fail_alloc_make(&f, context.allocator)
	token, _ := page.cancel_token_create()
	defer page.cancel_token_release(&token)
	arm(&f, 1)
	_, plain, res := page.page_source_render(deck_source(deck), 0, 3, 3, &token, a)
	testing.expect(t, f.failed && plain.kind == .None && res == .Out_Of_Memory)
	refusing, refused_token = &f, token
	defer refusing = nil
	poll_hook = proc() {
		if refusing.failed {
			page.cancel_token_cancel(refused_token)
		}
	}
	defer poll_hook = nil
	arm(&f, 1)
	bm, rerr, cres := page.page_source_render(deck_source(deck), 0, 3, 3, &token, a)
	testing.expect(t, f.failed && rerr.kind == .Cancelled && cres == .None && bm.pixels == nil)
}
