#+build darwin
#+test
package pdf_embed

// real_pdf_test.odin: native regressions over a real PDF opened through
// pdf_source.open_bytes and viewed through pdf_source.page_source. Pixels, dimensions, text
// and identities are compared with the constants in fixture_test.odin. Nothing here uses a
// stub page source, and the page bytes never touch the disk.

import "core:strings"
import "core:testing"
import page "../page"
import ps "../pdf_source"

// Open the bytes or stop the test: a zero source must never be dispatched through.
real_open :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> ps.Source {
	s, err, res := ps.open_bytes(data)
	if err != .None || res != .None {
		testing.expectf(t, false, "open_bytes failed: %v %v", err, res, loc = loc)
		testing.fail_now(t, "cannot continue without a source", loc)
	}
	return s
}

// Copy a pixel rectangle out of a bitmap. The caller destroys the copy.
real_crop_copy :: proc(t: ^testing.T, bm: page.Rgba_Bitmap, r: page.Px_Rect, loc := #caller_location) -> page.Rgba_Bitmap {
	w, h := r.x1 - r.x0, r.y1 - r.y0
	out, res := page.bitmap_init(w, h)
	if res != .None {
		testing.expectf(t, false, "bitmap_init failed: %v", res, loc = loc)
		testing.fail_now(t, "cannot continue without a crop bitmap", loc)
	}
	for y in 0 ..< int(h) {
		for x in 0 ..< int(w) {
			src := ((y + int(r.y0)) * int(bm.width) + x + int(r.x0)) * 4
			dst := (y * int(w) + x) * 4
			copy(out.pixels[dst:dst + 4], bm.pixels[src:src + 4])
		}
	}
	return out
}

real_rect_poly :: proc(r: page.Norm_Rect) -> [4]page.Norm_Pt {
	return {{r.x0, r.y0}, {r.x1, r.y0}, {r.x1, r.y1}, {r.x0, r.y1}}
}

// Select through the production page API against absolute page index, releasing both
// leases on every path. The caller runs page.selection_destroy.
real_lasso :: proc(t: ^testing.T, s: ps.Source, index: u32, poly: []page.Norm_Pt, loc := #caller_location) -> (sel: page.Selection_Extracted, ok: bool) {
	view := ps.page_source(s)
	text, has_text, tres := page.page_source_text_layer(view, index)
	defer page.text_layer_lease_release(&text)
	testing.expect_value(t, tres, page.Resource_Error.None, loc)
	regions, rres := page.page_source_image_regions(view, index)
	defer page.image_region_lease_release(&regions)
	testing.expect_value(t, rres, page.Resource_Error.None, loc)

	layer: Maybe(page.Text_Layer)
	if has_text {
		layer = text.layer
	}
	ctx := page.Lasso_Ctx {
		source_rev = page.page_source_id(view),
		abs_page   = index,
		embed_id   = RP_EMBED_ID,
	}
	res: page.Resource_Error
	sel, ok, res = page.select_lasso(layer, regions.regions, poly, ctx)
	testing.expect_value(t, res, page.Resource_Error.None, loc)
	return sel, ok
}

// ---------------------------------------------------------------------------------------

@(test)
real_pdf_open_exposes_pages_and_distinct_identity :: proc(t: ^testing.T) {
	data := real_pdf_build(rp_primary[:])
	defer delete(data)
	other := real_pdf_build(rp_second[:])
	defer delete(other)
	s := real_open(t, data)
	defer ps.close(&s)
	again := real_open(t, data)
	defer ps.close(&again)
	second := real_open(t, other)
	defer ps.close(&second)

	view := ps.page_source(s)
	testing.expect_value(t, page.page_source_page_count(view), u32(RP_PRIMARY_COUNT))
	for p, i in rp_primary {
		meta, present := page.page_source_page_meta(view, u32(i))
		testing.expect(t, present, "page meta is present")
		bw, bh := rp_box_size(p)
		testing.expect_value(t, meta.width, f32(bw))
		testing.expect_value(t, meta.height, f32(bh))
		testing.expect_value(t, meta.kind, page.source_kind_pdf())
	}
	_, past_end := page.page_source_page_meta(view, RP_PRIMARY_COUNT)
	testing.expect(t, !past_end, "an index past the last page has no meta")

	// The identity follows the bytes: equal for a reopen, different for another document.
	id := page.page_source_id(view)
	testing.expect(t, id != 0)
	testing.expect_value(t, page.page_source_id(ps.page_source(again)), id)
	second_view := ps.page_source(second)
	testing.expect(t, page.page_source_id(second_view) != id, "a second document has its own source identity")
	testing.expect_value(t, page.page_source_page_count(second_view), u32(RP_SECOND_COUNT))
}

@(test)
real_pdf_caller_buffer_is_copied_on_open :: proc(t: ^testing.T) {
	data := real_pdf_build(rp_primary[:])
	defer delete(data)
	s := real_open(t, data)
	defer ps.close(&s)
	for &b in data {
		b = 0
	}
	view := ps.page_source(s)
	bm := real_render(t, view, 0, 320, 240)
	defer page.bitmap_destroy(&bm)
	checked := real_expect_patches(t, bm, rp_primary[0], 1)
	testing.expect(t, checked > 0, "samples were checked after the caller buffer was overwritten")
}

@(test)
real_pdf_page_pixels_match_fixture_at_1x_and_2x :: proc(t: ^testing.T) {
	data := real_pdf_build(rp_primary[:])
	defer delete(data)
	s := real_open(t, data)
	defer ps.close(&s)
	view := ps.page_source(s)

	for p, i in rp_primary {
		// Five samples per visible patch plus the blank point. The bleed patch is not visible.
		want := 1
		for k in 0 ..< p.patch_count {
			if _, visible := rp_visible(p, p.patches[k]); visible {
				want += 5
			}
		}
		bw, bh := rp_box_size(p)
		for scale in 1 ..= 2 {
			bm := real_render(t, view, u32(i), u32(bw * scale), u32(bh * scale))
			testing.expect_value(t, len(bm.pixels), bw * bh * scale * scale * 4)
			testing.expect_value(t, real_expect_patches(t, bm, p, scale), want)
			page.bitmap_destroy(&bm)
		}
	}
}

@(test)
real_pdf_crop_box_clips_bleed_and_sets_dimensions :: proc(t: ^testing.T) {
	data := real_pdf_build(rp_primary[:])
	defer delete(data)
	s := real_open(t, data)
	defer ps.close(&s)
	view := ps.page_source(s)

	// Page 0 has a 400 x 300 MediaBox and a 320 x 240 CropBox: the page shows the crop.
	meta, present := page.page_source_page_meta(view, 0)
	testing.expect(t, present)
	testing.expect_value(t, meta.width, f32(320))
	testing.expect_value(t, meta.height, f32(240))

	bm := real_render(t, view, 0, 640, 480)
	defer page.bitmap_destroy(&bm)
	// The yellow strip is outside the CropBox; the blue patch is cut at its right edge.
	testing.expect_value(t, rp_count_near(bm, RP_YELLOW), 0)
	// Blue visible area is 60 x 60 points, 120 x 120 pixels at 2x. Allow edge blending.
	blue := rp_count_near(bm, RP_BLUE)
	testing.expect(t, blue > 110 * 110 && blue <= 120 * 120, "blue is clipped to the crop edge")
	// Its right edge touches the last column. The uncropped patch would continue past it.
	x, y := rp_px(rp_primary[0], {357, 230}, 640, 480)
	testing.expect(t, rp_near(rp_pixel(bm, x, y), RP_BLUE), "blue reaches the crop edge")
}

@(test)
real_pdf_embed_crop_pixels_are_off_center :: proc(t: ^testing.T) {
	data := real_pdf_build(rp_primary[:])
	defer delete(data)
	s := real_open(t, data)
	defer ps.close(&s)
	view := ps.page_source(s)
	p0 := rp_primary[0]

	// The production projection must agree with the hand computed pixel rectangles.
	testing.expect_value(t, page.norm_rect_to_px(RP_EMBED_CROP, 320, 240), RP_EMBED_PX_1X)
	testing.expect_value(t, page.norm_rect_to_px(RP_EMBED_CROP, 640, 480), RP_EMBED_PX_2X)

	Case :: struct {
		scale: int,
		px:    page.Px_Rect,
		w, h:  u32, // crop size, written out
	}
	cases := [2]Case{{1, RP_EMBED_PX_1X, 224, 120}, {2, RP_EMBED_PX_2X, 448, 240}}
	for c in cases {
		full := real_render(t, view, 0, u32(320 * c.scale), u32(240 * c.scale))
		crop := real_crop_copy(t, full, c.px)
		testing.expect_value(t, crop.width, c.w)
		testing.expect_value(t, crop.height, c.h)

		// Green and blue are inside the crop, the red patch lies entirely left of and below it.
		testing.expect(t, real_expect_patches(t, crop, p0, c.scale, {int(c.px.x0), int(c.px.y0)}) > 1)
		testing.expect_value(t, rp_count_near(crop, RP_RED), 0)
		testing.expect_value(t, rp_count_near(crop, RP_YELLOW), 0)
		testing.expect(t, rp_count_near(crop, RP_GREEN) > 0)
		testing.expect(t, rp_count_near(crop, RP_BLUE) > 0)
		page.bitmap_destroy(&crop)
		page.bitmap_destroy(&full)
	}

	// Named samples at 2x, written out by hand from the page points.
	// green centre (205, 135) -> raster (330, 270) -> crop (170, 222)
	// blue centre (330, 230) -> raster (580, 80) -> crop (420, 32)
	full := real_render(t, view, 0, 640, 480)
	defer page.bitmap_destroy(&full)
	crop := real_crop_copy(t, full, RP_EMBED_PX_2X)
	defer page.bitmap_destroy(&crop)
	testing.expect(t, rp_near(rp_pixel(crop, 170, 222), RP_GREEN), "green centre in the crop")
	testing.expect(t, rp_near(rp_pixel(crop, 420, 32), RP_BLUE), "blue centre in the crop")
	testing.expect(t, rp_near(rp_pixel(crop, 5, 5), RP_WHITE), "crop corner is page background")
}

@(test)
real_pdf_embed_crop_maps_slot_points_to_page_points :: proc(t: ^testing.T) {
	data := real_pdf_build(rp_primary[:])
	defer delete(data)
	s := real_open(t, data)
	defer ps.close(&s)
	view := ps.page_source(s)

	// A 224 x 120 content rectangle at (10, 20) shows RP_EMBED_CROP of page 0 at 1x.
	content := Rect{10, 20, 224, 120}
	Case :: struct {
		x, y:  f32,
		clamp: bool,
		ok:    bool,
		want:  page.Norm_Pt,
	}
	cases := [?]Case {
		{10, 20, false, true, {2500, 1000}}, // top-left corner of the crop
		{122, 80, false, true, {6000, 3500}}, // q = 5000: 2500 + 5000 * 7000 / 10000
		{234, 140, false, true, {9500, 6000}}, // bottom-right corner
		{240, 150, false, false, {}}, // outside without clamp is rejected
		{240, 150, true, true, {9500, 6000}}, // outside with clamp lands on the crop edge
		{0, 0, true, true, {2500, 1000}},
	}
	for c in cases {
		got, ok := sample_to_page(content, RP_EMBED_CROP, c.x, c.y, c.clamp)
		testing.expect_value(t, ok, c.ok)
		if c.ok {
			testing.expect_value(t, got, c.want)
		}
	}

	// The center of the slot reads the same pixel as page point (6000, 3500) of the full
	// raster, which is (192, 84) at 1x, i.e. the crop copy pixel (112, 60).
	full := real_render(t, view, 0, 320, 240)
	defer page.bitmap_destroy(&full)
	crop := real_crop_copy(t, full, RP_EMBED_PX_1X)
	defer page.bitmap_destroy(&crop)
	testing.expect_value(t, rp_pixel(crop, 112, 60), rp_pixel(full, 192, 84))
	testing.expect(t, rp_near(rp_pixel(full, 192, 84), RP_WHITE))
}

@(test)
real_pdf_text_extraction_matches_fixture_per_page :: proc(t: ^testing.T) {
	data := real_pdf_build(rp_primary[:])
	defer delete(data)
	s := real_open(t, data)
	defer ps.close(&s)

	for p, i in rp_primary {
		text, present, res := ps.extract_page_text(s, u32(i))
		testing.expect_value(t, res, page.Resource_Error.None)
		testing.expect(t, present, "page text is present")
		testing.expect_value(t, strings.trim_space(text), p.text)
		delete(text)

		// A box around the text finds it, and a box over only the patches finds nothing.
		around := rp_norm_rect(p, {p.text_at[0] - 4, p.text_at[1] - 6, p.text_at[0] + 200, p.text_at[1] + 26})
		region, has_region, rres := ps.extract_region_text(s, u32(i), around)
		testing.expect_value(t, rres, page.Resource_Error.None)
		testing.expect(t, has_region, "the box around the text selects it")
		first := strings.split(p.text, " ", context.temp_allocator)
		for word in first {
			testing.expect(t, strings.contains(region, word), word)
		}
		delete(region)
		for k in 0 ..< len(rp_primary) {
			if k != i {
				other := strings.split(rp_primary[k].text, " ", context.temp_allocator)
				testing.expect(t, !strings.contains(p.text, other[0]), "page texts are distinct")
			}
		}
	}

	over_patch := rp_norm_rect(rp_primary[0], {50, 40, 110, 80})
	nothing, has_nothing, nres := ps.extract_region_text(s, 0, over_patch)
	testing.expect_value(t, nres, page.Resource_Error.None)
	testing.expect(t, !has_nothing, "a box over only a colored patch has no text")
	delete(nothing)
}

@(test)
real_pdf_lasso_reports_absolute_page_and_identity :: proc(t: ^testing.T) {
	data := real_pdf_build(rp_primary[:])
	defer delete(data)
	s := real_open(t, data)
	defer ps.close(&s)
	id := page.page_source_id(ps.page_source(s))

	// A lasso over the start of each page's text selects its own sentence at that absolute
	// page and carries the source identity and element id into the result.
	for p, i in rp_primary {
		at := p.text_at
		box := rp_norm_rect(p, {at[0] + 2, at[1] + 2, at[0] + 40, at[1] + 16})
		poly := real_rect_poly(box)
		sel, ok := real_lasso(t, s, u32(i), poly[:])
		testing.expect(t, ok, "lasso is accepted")
		testing.expect_value(t, sel.abs_page, u32(i))
		testing.expect_value(t, sel.source_rev, id)
		embed, has_embed := sel.embed_id.?
		testing.expect(t, has_embed)
		testing.expect_value(t, embed, RP_EMBED_ID)
		for word in strings.split(p.text, " ", context.temp_allocator) {
			testing.expect(t, strings.contains(sel.text, word), word)
		}
		testing.expect(t, len(sel.rects) > 0, "selected words have rectangles")
		for r in sel.rects {
			testing.expect(t, page.norm_rect_has_area(r))
		}
		testing.expect_value(t, len(sel.image_regions), 0)
		// Without an image hit the selection keeps the polygon bounding box as its fallback.
		crop, has_crop := sel.crop_rect.?
		if testing.expect(t, has_crop, "no image hit keeps the polygon bounding box") {
			testing.expect_value(t, crop, box)
		}
		for k in 0 ..< len(rp_primary) {
			if k != i {
				other := strings.split(rp_primary[k].text, " ", context.temp_allocator)
				testing.expect(t, !strings.contains(sel.text, other[0]), "no text of another page")
			}
		}
		page.selection_destroy(&sel)
	}
}

@(test)
real_pdf_lasso_outside_text_falls_back_to_crop_rect :: proc(t: ^testing.T) {
	data := real_pdf_build(rp_primary[:])
	defer delete(data)
	s := real_open(t, data)
	defer ps.close(&s)

	// The red patch has no text and the page has no images, so the box itself is reported.
	box := rp_norm_rect(rp_primary[0], {50, 40, 110, 80})
	poly := real_rect_poly(box)
	sel, ok := real_lasso(t, s, 0, poly[:])
	defer page.selection_destroy(&sel)
	testing.expect(t, ok)
	testing.expect_value(t, sel.text, "")
	testing.expect_value(t, len(sel.rects), 0)
	testing.expect_value(t, len(sel.image_regions), 0)
	crop, has_crop := sel.crop_rect.?
	testing.expect(t, has_crop, "fallback box is reported")
	testing.expect_value(t, crop, box)
	testing.expect_value(t, sel.abs_page, u32(0))

	// A degenerate polygon is not accepted and emits nothing.
	line := [3]page.Norm_Pt{{100, 100}, {200, 200}, {300, 300}}
	bad, bad_ok := real_lasso(t, s, 0, line[:])
	testing.expect(t, !bad_ok, "a collinear polygon is rejected")
	page.selection_destroy(&bad)
}

@(test)
real_pdf_second_source_has_own_identity_and_content :: proc(t: ^testing.T) {
	data := real_pdf_build(rp_primary[:])
	defer delete(data)
	other := real_pdf_build(rp_second[:])
	defer delete(other)
	first := real_open(t, data)
	defer ps.close(&first)
	second := real_open(t, other)
	defer ps.close(&second)
	first_id := page.page_source_id(ps.page_source(first))
	second_id := page.page_source_id(ps.page_source(second))
	testing.expect(t, first_id != second_id)

	// Same absolute page index and same geometry, different bytes: the pixels differ.
	view := ps.page_source(second)
	for p, i in rp_second {
		bw, bh := rp_box_size(p)
		bm := real_render(t, view, u32(i), u32(bw), u32(bh))
		want := 1
		for k in 0 ..< p.patch_count {
			if _, visible := rp_visible(p, p.patches[k]); visible {
				want += 5
			}
		}
		testing.expect_value(t, real_expect_patches(t, bm, p, 1), want)
		testing.expect_value(t, rp_count_near(bm, RP_RED) > 0, i == 1)
		page.bitmap_destroy(&bm)
	}
	primary0 := real_render(t, ps.page_source(first), 0, 320, 240)
	defer page.bitmap_destroy(&primary0)
	testing.expect(t, rp_count_near(primary0, RP_RED) > 0)
	testing.expect_value(t, rp_count_near(primary0, RP_CYAN), 0)

	// Text and selection identity follow the source.
	text, present, res := ps.extract_page_text(second, 0)
	defer delete(text)
	testing.expect(t, present && res == .None)
	testing.expect_value(t, strings.trim_space(text), rp_second[0].text)
	missing, missing_present, missing_res := ps.extract_page_text(second, RP_SECOND_COUNT)
	testing.expect_value(t, missing_res, page.Resource_Error.None)
	testing.expect(t, !missing_present, "a page past the end has no text")
	delete(missing)

	at := rp_second[0].text_at
	box := rp_norm_rect(rp_second[0], {at[0] + 2, at[1] + 2, at[0] + 40, at[1] + 16})
	poly := real_rect_poly(box)
	sel, ok := real_lasso(t, second, 0, poly[:])
	defer page.selection_destroy(&sel)
	testing.expect(t, ok)
	testing.expect_value(t, sel.source_rev, second_id)
	testing.expect(t, sel.source_rev != first_id)
	testing.expect(t, strings.contains(sel.text, "Onyx"))
	testing.expect(t, !strings.contains(sel.text, "Quartz"))
}
