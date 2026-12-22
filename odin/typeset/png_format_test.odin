#+test
package typeset

// PNG color formats through the public decode_image. The scanlines are written
// by hand and every expected pixel is derived from the PNG specification.

import "core:testing"

// A PNG with stored deflate blocks. An empty plte or trns omits the chunk.
format_png :: proc(w, h: u32, depth, ctype: u8, raw: []u8, plte: []u8 = nil, trns: []u8 = nil) -> [dynamic]u8 {
	out: [dynamic]u8
	append(&out, 0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
	hdr: [dynamic]u8
	defer delete(hdr)
	put_be32(&hdr, w)
	put_be32(&hdr, h)
	append(&hdr, depth, ctype, 0, 0, 0)
	put_chunk(&out, "IHDR", hdr[:])
	if len(plte) > 0 {
		put_chunk(&out, "PLTE", plte)
	}
	if len(trns) > 0 {
		put_chunk(&out, "tRNS", trns)
	}
	z := zlib_stored(raw, {})
	defer delete(z)
	put_chunk(&out, "IDAT", z[:])
	put_chunk(&out, "IEND", nil)
	return out
}

// Takes ownership of png.
expect_pixels :: proc(t: ^testing.T, png: [dynamic]u8, w, h: int, want: []u8, loc := #caller_location) {
	defer delete(png)
	img, ok := decode_image(png[:], context.allocator)
	testing.expect(t, ok, "decodes", loc = loc)
	if !ok {
		return
	}
	defer image_destroy(&img, context.allocator)
	testing.expect_value(t, img.width, w, loc)
	testing.expect_value(t, img.height, h, loc)
	testing.expectf(t, string(img.rgba) == string(want), "got %v want %v", img.rgba, want, loc = loc)
}

// Takes ownership of png.
expect_refused :: proc(t: ^testing.T, png: [dynamic]u8, want: Png_Error, loc := #caller_location) {
	defer delete(png)
	_, ok := decode_image(png[:], context.allocator)
	testing.expect(t, !ok, "public decode refuses", loc = loc)
	_, err := png_validate(png[:], context.allocator)
	testing.expect_value(t, err, want, loc)
}

@(test)
indexed_png_applies_the_palette_and_its_alpha :: proc(t: ^testing.T) {
	plte := []u8{10, 20, 30, 40, 50, 60, 70, 80, 90}
	// 8 bit indices, the third entry has no tRNS byte and stays opaque
	expect_pixels(
		t,
		format_png(3, 1, 8, 3, []u8{0, 2, 0, 1}, plte, []u8{0, 128}),
		3,
		1,
		[]u8{70, 80, 90, 255, 10, 20, 30, 0, 40, 50, 60, 128},
	)
	// 4 bit indices 1, 2, 0 packed high nibble first, then an Up filtered row
	// that adds zero to repeat them
	expect_pixels(
		t,
		format_png(3, 2, 4, 3, []u8{0, 0x12, 0x00, 2, 0x00, 0x00}, plte),
		3,
		2,
		[]u8 {
			40, 50, 60, 255, 70, 80, 90, 255, 10, 20, 30, 255,
			40, 50, 60, 255, 70, 80, 90, 255, 10, 20, 30, 255,
		},
	)
	// 1 bit indices 1, 0, 1
	expect_pixels(
		t,
		format_png(3, 1, 1, 3, []u8{0, 0xA0}, plte[:6]),
		3,
		1,
		[]u8{40, 50, 60, 255, 10, 20, 30, 255, 40, 50, 60, 255},
	)
}

@(test)
gray_alpha_and_color_keys_reach_the_alpha_channel :: proc(t: ^testing.T) {
	expect_pixels(t, format_png(2, 1, 8, 4, []u8{0, 9, 0, 200, 77}), 2, 1, []u8{9, 9, 9, 0, 200, 200, 200, 77})
	expect_pixels(t, format_png(2, 1, 8, 0, []u8{0, 5, 6}, trns = []u8{0, 6}), 2, 1, []u8{5, 5, 5, 255, 6, 6, 6, 0})
	expect_pixels(
		t,
		format_png(2, 1, 8, 2, []u8{0, 1, 2, 3, 1, 2, 4}, trns = []u8{0, 1, 0, 2, 0, 3}),
		2,
		1,
		[]u8{1, 2, 3, 0, 1, 2, 4, 255},
	)
}

@(test)
sixteen_bit_samples_keep_the_high_byte :: proc(t: ^testing.T) {
	// gray with a key that matches all 16 bits of the second pixel only
	expect_pixels(
		t,
		format_png(2, 1, 16, 0, []u8{0, 0x12, 0x34, 0x12, 0x35}, trns = []u8{0x12, 0x35}),
		2,
		1,
		[]u8{0x12, 0x12, 0x12, 255, 0x12, 0x12, 0x12, 0},
	)
	// gray and alpha, Sub filtered with a 4 byte step
	expect_pixels(
		t,
		format_png(2, 1, 16, 4, []u8{1, 0x10, 0x00, 0x80, 0x00, 0x01, 0x00, 0x02, 0x00}),
		2,
		1,
		[]u8{0x10, 0x10, 0x10, 0x80, 0x11, 0x11, 0x11, 0x82},
	)
	expect_pixels(t, format_png(1, 1, 16, 2, []u8{0, 0xAB, 1, 0xCD, 2, 0xEF, 3}), 1, 1, []u8{0xAB, 0xCD, 0xEF, 255})
	expect_pixels(t, format_png(1, 1, 16, 6, []u8{0, 1, 9, 2, 9, 3, 9, 4, 9}), 1, 1, []u8{1, 2, 3, 4})
}

@(test)
malformed_palette_and_transparency_are_refused :: proc(t: ^testing.T) {
	plte := []u8{1, 2, 3, 4, 5, 6}
	row := []u8{0, 1}
	expect_refused(t, format_png(1, 1, 8, 3, []u8{0, 2}, plte), .Bad_Palette)
	expect_refused(t, format_png(1, 1, 8, 3, row), .Bad_Chunk)
	expect_refused(t, format_png(1, 1, 8, 3, row, plte[:4]), .Bad_Chunk)
	expect_refused(t, format_png(1, 1, 1, 3, []u8{0, 0}, []u8{1, 2, 3, 4, 5, 6, 7, 8, 9}), .Bad_Chunk)
	expect_refused(t, format_png(1, 1, 8, 3, row, plte, []u8{1, 2, 3}), .Bad_Chunk)
	expect_refused(t, format_png(1, 1, 8, 0, row, plte), .Bad_Chunk)
	expect_refused(t, format_png(1, 1, 8, 6, []u8{0, 1, 2, 3, 4}, trns = []u8{0, 1}), .Bad_Chunk)
	expect_refused(t, format_png(1, 1, 8, 0, row, trns = []u8{1}), .Bad_Chunk)
	expect_refused(t, format_png(1, 1, 16, 0, row), .Bad_Stream)
}
