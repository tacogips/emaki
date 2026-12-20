#+build darwin
#+test
package pdf_source

import "core:testing"
import page "../page"
import fx "fixture"

// Pixel of the ideal display of a page-space point (bottom-left origin, 300 x 200 media).
ideal_pixel :: proc(rotation: i32, x, y: f64) -> (px, py: int) {
	dx, dy, _, _ := ideal_top_left(rotation, x, y, 300, 200)
	return int(dx), int(dy)
}

@(test)
orientation_follows_each_quarter_turn :: proc(t: ^testing.T) {
	for rotation in ([4]i32{0, 90, 180, 270}) {
		data := fx.shapes(int(rotation), FULL_CROP, false)
		s := open_ok(t, data)
		w, h := u32(300), u32(200)
		if rotation == 90 || rotation == 270 {
			w, h = 200, 300
		}
		bm := render_view(t, s, 0, w, h)
		testing.expect_value(t, bm.width, w)
		testing.expect_value(t, bm.height, h)
		testing.expect_value(t, len(bm.pixels), int(w) * int(h) * 4)
		rx, ry := ideal_pixel(rotation, 30, 20)
		bx, by := ideal_pixel(rotation, 270, 180)
		gx, gy := ideal_pixel(rotation, 150, 100)
		wx, wy := ideal_pixel(rotation, 90, 100)
		testing.expect(t, is_red(pixel(bm, rx, ry)), "red patch is at the ideal bottom-left image")
		testing.expect(t, is_blue(pixel(bm, bx, by)), "blue patch is at the ideal top-right image")
		testing.expect(t, is_green(pixel(bm, gx, gy)))
		testing.expect(t, is_white(pixel(bm, wx, wy)))
		// Row zero shows the page top: for the unrotated page the first row is white and the
		// last row carries the bottom-left red patch.
		if rotation == 0 {
			testing.expect(t, is_white(pixel(bm, 5, 0)))
			testing.expect(t, is_red(pixel(bm, 5, 199)))
			testing.expect(t, is_blue(pixel(bm, 295, 0)))
		}
		page.bitmap_destroy(&bm)
		close(&s)
		delete(data)
	}
}

@(test)
padding_enlargement_and_downscale :: proc(t: ^testing.T) {
	data := fx.shapes(0, FULL_CROP, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)

	// Enlargement into a square target: scale 2, centered, 100 rows of padding top and bottom.
	big := render_view(t, s, 0, 600, 600)
	testing.expect_value(t, len(big.pixels), 600 * 600 * 4)
	testing.expect(t, is_white(pixel(big, 300, 20)))
	testing.expect(t, is_white(pixel(big, 300, 580)))
	testing.expect(t, is_red(pixel(big, 60, 460)))
	testing.expect(t, is_blue(pixel(big, 540, 140)))
	testing.expect(t, is_green(pixel(big, 300, 300)))
	page.bitmap_destroy(&big)

	// Downscale to half size.
	small := render_view(t, s, 0, 150, 100)
	testing.expect(t, is_red(pixel(small, 15, 90)))
	testing.expect(t, is_blue(pixel(small, 135, 10)))
	testing.expect(t, is_white(pixel(small, 75, 10)))
	page.bitmap_destroy(&small)

	// Nonsquare target: width limits the scale, so padding is above and below.
	wide := render_view(t, s, 0, 300, 400)
	testing.expect(t, is_white(pixel(wide, 150, 10)))
	// Scale 1, 100 rows of padding above: page row 180 lands on row 280.
	testing.expect(t, is_red(pixel(wide, 30, 280)))
	page.bitmap_destroy(&wide)

	// Every pixel is opaque (white fill, premultiplied last).
	small2 := render_view(t, s, 0, 40, 30)
	defer page.bitmap_destroy(&small2)
	for i := 3; i < len(small2.pixels); i += 4 {
		if small2.pixels[i] != 255 {
			testing.fail_now(t, "found a non-opaque pixel")
		}
	}
}

@(test)
crop_clips_off_crop_bleed :: proc(t: ^testing.T) {
	data := fx.shapes(0, [4]int{0, 0, 150, 100}, true)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	bm := render_view(t, s, 0, 150, 100)
	defer page.bitmap_destroy(&bm)
	testing.expect(t, is_red(pixel(bm, 30, 80)))
	testing.expect(t, is_green(pixel(bm, 135, 10)))
	for y in 0 ..< 100 {
		for x in 0 ..< 150 {
			if is_blue(pixel(bm, x, y)) {
				testing.fail_now(t, "the blue patch is outside the crop box and must not bleed in")
			}
		}
	}
}

@(test)
shapes_only_page_has_no_text_or_images :: proc(t: ^testing.T) {
	data := fx.shapes(0, FULL_CROP, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	view := page_source(s)
	layer, present, res := page.page_source_text_layer(view, 0)
	testing.expect(t, !present && res == .None)
	page.text_layer_lease_release(&layer)
	regions, ires := page.page_source_image_regions(view, 0)
	testing.expect(t, len(regions.regions) == 0 && ires == .None)
	page.image_region_lease_release(&regions)
}

@(test)
render_precedence_and_limits :: proc(t: ^testing.T) {
	data := fx.shapes(0, FULL_CROP, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	view := page_source(s)

	token, tres := page.cancel_token_create()
	testing.expect_value(t, tres, page.Resource_Error.None)
	defer page.cancel_token_release(&token)

	// A nil token is not cancelled; a bad page without a token is out of range.
	_, rerr, res := page.page_source_render(view, 5, 10, 10, nil)
	testing.expect_value(t, rerr.kind, page.Render_Error_Kind.Page_Out_Of_Range)
	testing.expect_value(t, res, page.Resource_Error.None)

	// Cancellation precedes a bad index, which precedes bad dimensions.
	page.cancel_token_cancel(token)
	_, rerr, res = page.page_source_render(view, 5, 0, 0, &token)
	testing.expect_value(t, rerr.kind, page.Render_Error_Kind.Cancelled)
	testing.expect_value(t, res, page.Resource_Error.None)
	fresh, fres := page.cancel_token_create()
	testing.expect_value(t, fres, page.Resource_Error.None)
	defer page.cancel_token_release(&fresh)
	_, rerr, res = page.page_source_render(view, 5, 0, 0, &fresh)
	testing.expect_value(t, rerr.kind, page.Render_Error_Kind.Page_Out_Of_Range)
	testing.expect_value(t, res, page.Resource_Error.None)

	// Zero dimensions are a Backend error with an owned diagnostic.
	for dims in ([][2]u32{{0, 10}, {10, 0}, {0, 0}}) {
		bm, err, rres := page.page_source_render(view, 0, dims[0], dims[1], nil)
		testing.expect_value(t, err.kind, page.Render_Error_Kind.Backend)
		testing.expect(t, len(err.message) > 0)
		testing.expect_value(t, rres, page.Resource_Error.None)
		testing.expect_value(t, len(bm.pixels), 0)
		page.render_error_destroy(&err)
	}

	// Policy limits: one over either published cap is Backend, never an allocation.
	over := [][2]u32{{MAX_RASTER_SIDE + 1, 1}, {1, MAX_RASTER_SIDE + 1}, {8193, 8192}, {8192, 8193}}
	for dims in over {
		bm, err, rres := page.page_source_render(view, 0, dims[0], dims[1], nil)
		testing.expect_value(t, err.kind, page.Render_Error_Kind.Backend)
		testing.expect(t, len(err.message) > 0)
		testing.expect_value(t, rres, page.Resource_Error.None)
		testing.expect_value(t, len(bm.pixels), 0)
		page.render_error_destroy(&err)
	}

	// Products near the maximum overflow before any allocation: a resource error that
	// clears every other result.
	for dims in ([][2]u32{{max(u32), max(u32)}, {max(u32), 2}, {2, max(u32)}}) {
		counting: Counting
		allocator := counting_make(&counting, 0)
		bm, err, rres := page.page_source_render(view, 0, dims[0], dims[1], nil, allocator)
		if dims[0] == max(u32) && dims[1] == max(u32) {
			testing.expect_value(t, rres, page.Resource_Error.Overflow)
			testing.expect_value(t, err.kind, page.Render_Error_Kind.None)
		}
		testing.expect_value(t, len(bm.pixels), 0)
		if rres == .Overflow {
			testing.expect_value(t, counting.count, 0) // refused before any allocation
		} else {
			// A representable size over the policy limit owns its diagnostic.
			testing.expect_value(t, rres, page.Resource_Error.None)
			testing.expect_value(t, err.kind, page.Render_Error_Kind.Backend)
			testing.expect(t, len(err.message) > 0)
		}
		page.render_error_destroy(&err)
		testing.expect_value(t, counting.live, 0)
	}
}

@(test)
rendered_size_is_exact_for_many_dimensions :: proc(t: ^testing.T) {
	data := fx.shapes(90, FULL_CROP, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	dims := [][2]u32{{1, 1}, {2, 3}, {7, 5}, {64, 33}, {33, 64}}
	for d in dims {
		bm := render_view(t, s, 0, d[0], d[1])
		testing.expect_value(t, bm.width, d[0])
		testing.expect_value(t, bm.height, d[1])
		testing.expect_value(t, len(bm.pixels), int(d[0]) * int(d[1]) * 4)
		page.bitmap_destroy(&bm)
	}
}
