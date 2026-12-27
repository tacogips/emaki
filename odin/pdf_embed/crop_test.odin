#+test
#+build darwin
package pdf_embed

// Tests of the shared crop adapter of cropped "pdf-book" slots. They reuse the Env and the
// deterministic page source of embed_test.odin. Pixel (x, y) of page p of a full raster
// w x h is fx_pixel(p, w, h, x, y), so the content of a cropped raster is checked against
// constants computed from the crop and the full raster, never from the adapter.

import "core:mem"
import "core:testing"
import eh "../element_host"
import page "../page"
import pc "../pdf_cache"
import rd "../pdf_reader"

CROP :: page.Norm_Rect{2500, 2500, 7500, 7500}
CROP_SPEC :: "&crop=0.25,0.25,0.75,0.75"
CROP_VIEW :: Rect{0, 0, 300, 200}

// Only ranges 1-2 and 3-4 of the four page source.
CROP_FIRST_BOOK :: "doc.pdf#pages=1-2" + CROP_SPEC
CROP_SECOND_BOOK :: "doc.pdf#pages=3-4" + CROP_SPEC
CROP_FIRST_CATALOG :: "doc.pdf#pages=1-2&view=catalog" + CROP_SPEC
CROP_SECOND_CATALOG :: "doc.pdf#pages=3-4&view=catalog" + CROP_SPEC

// crop_derive is a stable and collision free ID per original ID and crop.
crop_derive :: proc(user: rawptr, source_id: u64, crop: page.Norm_Rect) -> (u64, bool) {
	packed := u64(crop.x0) | u64(crop.y0) << 16 | u64(crop.x1) << 32 | u64(crop.y1) << 48
	return source_id ~ packed ~ 0x9E3779B97F4A7C15, true
}

crop_derive_same :: proc(user: rawptr, source_id: u64, crop: page.Norm_Rect) -> (u64, bool) {
	return source_id, true
}

crop_derive_refuse :: proc(user: rawptr, source_id: u64, crop: page.Norm_Rect) -> (u64, bool) {
	return 0, false
}

// crop_derive_constant maps every crop to one ID, which conflicts for different crops.
crop_derive_constant :: proc(user: rawptr, source_id: u64, crop: page.Norm_Rect) -> (u64, bool) {
	return source_id ~ 0xABCD, true
}

crop_env_init :: proc(t: ^testing.T, env: ^Env, derive: Derive_Id = crop_derive) -> bool {
	env^ = {}
	mem.tracking_allocator_init(&env.tr, context.allocator)
	env.alloc = mem.tracking_allocator(&env.tr)
	fx_init(&env.fx)
	if res := pc.cache_init(&env.cache, pc.Cache_Config{max_entries = 64, max_bytes = 64 * 1024 * 1024}, nil, env.alloc); !testing.expectf(t, res == .None, "cache_init %v", res) {
		return false
	}
	if err := rd.registry_init(&env.reg, &env.cache, rd.Drop_Sink{state = env, drop = env_sink}, env.alloc); !testing.expectf(t, err == .None, "registry_init %v", err) {
		return false
	}
	err := init(&env.e, env.alloc, eh.Provider{user = env, acquire = env_acquire, drop = env_drop}, &env.cache, &env.reg, Derive{id = derive})
	return testing.expectf(t, err == .None, "init %v", err)
}

// crop_expect_render checks the content of the crop of an absolute page that a child source
// renders at 100 x 75. The full raster is 200 x 150: the crop covers x in [50, 150) and, with
// outward rounding, y in [37, 113) fitted to 75 rows.
crop_expect_render :: proc(t: ^testing.T, env: ^Env, src: page.Page_Source, abs: u32) {
	meta, mok := page.page_source_page_meta(src, abs)
	testing.expect(t, mok)
	testing.expect_value(t, meta.width, f32(200))
	testing.expect_value(t, meta.height, f32(150))
	bm, rerr, res := page.page_source_render(src, abs, 100, 75, nil, env.alloc)
	defer page.bitmap_destroy(&bm)
	defer page.render_error_destroy(&rerr)
	if !testing.expect(t, res == .None && rerr.kind == .None, "crop render") {
		return
	}
	if !testing.expect(t, bm.width == 100 && bm.height == 75 && len(bm.pixels) == 100 * 75 * 4) {
		return
	}
	px :: proc(bm: page.Rgba_Bitmap, x, y: int) -> [4]u8 {
		i := (y * int(bm.width) + x) * 4
		return {bm.pixels[i], bm.pixels[i + 1], bm.pixels[i + 2], bm.pixels[i + 3]}
	}
	testing.expect_value(t, px(bm, 0, 0), fx_pixel(abs, 200, 150, 50, 37))
	testing.expect_value(t, px(bm, 99, 74), fx_pixel(abs, 200, 150, 149, 111))
	testing.expect_value(t, px(bm, 40, 30), fx_pixel(abs, 200, 150, 90, 37 + 30 * 76 / 75))
}

crop_pair :: proc(t: ^testing.T, env: ^Env, first, second: string) -> (ha, hb: eh.Host, a, b: Resolved, ok: bool) {
	ka := eh.Key{41, "pdf-book", first}
	kb := eh.Key{42, "pdf-book", second}
	ha = host_with(t, env, 1, []eh.Key{ka})
	hb = host_with(t, env, 1, []eh.Key{kb})
	a, ok = resolve_ok(t, env, ha, 1, ka)
	if !ok {
		return
	}
	b, ok = resolve_ok(t, env, hb, 1, kb)
	return
}

// Two cropped books with equal crop and ranges 1-2 and 3-4 share one adapter. Retiring either
// first leaves the other drawing its own absolute pages.
crop_retire_in_order :: proc(t: ^testing.T, first, second: string, first_retires_first, reader: bool) {
	env: Env
	if !crop_env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	ha, hb, a, b, ok := crop_pair(t, &env, first, second)
	if !ok {
		return
	}
	adapters, refs := crop_adapters(&env.e)
	testing.expect_value(t, adapters, 1)
	testing.expect_value(t, refs, 2)
	// Two slot leases and one shared adapter lease.
	testing.expect_value(t, env.acquired, 3)
	sa, sb := slot_of(&env.e, a.token), slot_of(&env.e, b.token)
	if !testing.expect(t, sa != nil && sb != nil && sa.crop_adapter != nil) {
		return
	}
	testing.expect(t, sa.crop_adapter == sb.crop_adapter, "equal derived IDs share one adapter")
	testing.expect(t, sa.child_source.state == sb.child_source.state)
	derived := page.page_source_id(sa.child_source)
	testing.expect(t, derived != FX_ID && derived != 0, "children read a derived source")
	// The original identity is what the host sees.
	testing.expect_value(t, a.source_id, FX_ID)
	testing.expect_value(t, b.source_id, FX_ID)
	testing.expect_value(t, sa.source_id, FX_ID)
	testing.expect_value(t, a.lo, u32(0))
	testing.expect_value(t, a.hi, u32(2))
	testing.expect_value(t, b.lo, u32(2))
	testing.expect_value(t, b.hi, u32(4))
	testing.expect_value(t, layout(&env.e, a.token, CROP_VIEW, CROP_VIEW), Error.None)
	testing.expect_value(t, layout(&env.e, b.token, CROP_VIEW, CROP_VIEW), Error.None)
	// The shared state renders pages of both ranges.
	crop_expect_render(t, &env, sa.child_source, 0)
	crop_expect_render(t, &env, sa.child_source, 3)

	gone, kept := ha, hb
	left := b
	left_abs := [2]u32{2, 3}
	if !first_retires_first {
		gone, kept = hb, ha
		left = a
		left_abs = {0, 1}
	}
	testing.expect_value(t, release(&env.e, gone), Error.None)
	adapters, refs = crop_adapters(&env.e)
	testing.expect_value(t, adapters, 1)
	testing.expect_value(t, refs, 1)
	remaining := slot_of(&env.e, left.token)
	if !testing.expect(t, remaining != nil && remaining.crop_adapter != nil) {
		return
	}
	for abs in left_abs {
		crop_expect_render(t, &env, remaining.child_source, abs)
	}
	// The remaining slot still takes input after the other one retired.
	if reader {
		testing.expect_value(t, set_tool(&env.e, left.token, .Text_Drag), Error.None)
		d := down(&env.e, left.token, 20, 20)
		testing.expect(t, d.consumed && d.capture.serial != 0)
		u := up(&env.e, left.token, d.capture, 200, 150)
		if sel, has := u.selection.?; testing.expect(t, has, "one selection per capture") {
			id, _ := sel.embed_id.?
			testing.expect_value(t, id, left.element_id)
			testing.expect_value(t, sel.source_rev, FX_ID)
			page.selection_destroy(&sel)
		}
	}
	testing.expect(t, env.acquired - env.dropped == 2, "one slot and the adapter stay leased")
	testing.expect_value(t, release(&env.e, kept), Error.None)
	adapters, refs = crop_adapters(&env.e)
	testing.expect_value(t, adapters, 0)
	testing.expect_value(t, refs, 0)
	testing.expect_value(t, env.acquired, env.dropped)
}

@(test)
cropped_reader_books_retire_first_range_first :: proc(t: ^testing.T) {
	crop_retire_in_order(t, CROP_FIRST_BOOK, CROP_SECOND_BOOK, true, true)
}

@(test)
cropped_reader_books_retire_second_range_first :: proc(t: ^testing.T) {
	crop_retire_in_order(t, CROP_FIRST_BOOK, CROP_SECOND_BOOK, false, true)
}

@(test)
cropped_catalog_books_retire_first_range_first :: proc(t: ^testing.T) {
	crop_retire_in_order(t, CROP_FIRST_CATALOG, CROP_SECOND_CATALOG, true, false)
}

@(test)
cropped_catalog_books_retire_second_range_first :: proc(t: ^testing.T) {
	crop_retire_in_order(t, CROP_FIRST_CATALOG, CROP_SECOND_CATALOG, false, false)
}

@(test)
full_and_cropped_books_run_simultaneously_without_aliasing :: proc(t: ^testing.T) {
	env: Env
	if !crop_env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	kf := eh.Key{51, "pdf-book", "doc.pdf#pages=1-2"}
	kc := eh.Key{52, "pdf-book", CROP_FIRST_BOOK}
	h := host_with(t, &env, 1, []eh.Key{kf, kc})
	full, ok1 := resolve_ok(t, &env, h, 1, kf)
	cropped, ok2 := resolve_ok(t, &env, h, 1, kc)
	if !ok1 || !ok2 {
		return
	}
	sf, sc := slot_of(&env.e, full.token), slot_of(&env.e, cropped.token)
	if !testing.expect(t, sf != nil && sc != nil) {
		return
	}
	testing.expect(t, sf.crop_adapter == nil && sc.crop_adapter != nil)
	testing.expect_value(t, page.page_source_id(sf.child_source), FX_ID)
	testing.expect(t, page.page_source_id(sc.child_source) != FX_ID)
	testing.expect(t, rd.registry_source_live(&env.reg, FX_ID), "the full book is bound as the original")
	testing.expect(t, rd.registry_source_live(&env.reg, page.page_source_id(sc.child_source)), "the cropped book is bound as a derived source")
	testing.expect_value(t, full.source_id, FX_ID)
	testing.expect_value(t, cropped.source_id, FX_ID)
	// Full pages keep their extent, cropped ones show the crop only.
	fm, _ := page.page_source_page_meta(sf.child_source, 0)
	cm, _ := page.page_source_page_meta(sc.child_source, 0)
	testing.expect_value(t, fm.width, f32(400))
	testing.expect_value(t, cm.width, f32(200))
	testing.expect_value(t, cm.height, f32(150))
	crop_expect_render(t, &env, sc.child_source, 1)
	bm, rerr, res := page.page_source_render(sf.child_source, 1, 200, 150, nil, env.alloc)
	if testing.expect(t, res == .None && rerr.kind == .None) {
		i := (37 * 200 + 50) * 4
		px := [4]u8{bm.pixels[i], bm.pixels[i + 1], bm.pixels[i + 2], bm.pixels[i + 3]}
		testing.expect_value(t, px, fx_pixel(1, 200, 150, 50, 37))
	}
	page.bitmap_destroy(&bm)
	page.render_error_destroy(&rerr)
	// Both can be laid out and driven at the same time.
	testing.expect_value(t, layout(&env.e, full.token, CROP_VIEW, CROP_VIEW), Error.None)
	testing.expect_value(t, layout(&env.e, cropped.token, CROP_VIEW, CROP_VIEW), Error.None)
	testing.expect_value(t, release(&env.e, h), Error.None)
	adapters, _ := crop_adapters(&env.e)
	testing.expect_value(t, adapters, 0)
}

@(test)
cropped_reader_gesture_extracts_from_the_original_in_full_page_space :: proc(t: ^testing.T) {
	env: Env
	if !crop_env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	k := eh.Key{12, "pdf-book", CROP_SECOND_BOOK}
	h := host_with(t, &env, 1, []eh.Key{k})
	r, ok := resolve_ok(t, &env, h, 1, k)
	if !ok {
		return
	}
	testing.expect_value(t, layout(&env.e, r.token, CROP_VIEW, CROP_VIEW), Error.None)
	testing.expect_value(t, set_tool(&env.e, r.token, .Lasso), Error.None)
	// The first word of the page covers crop space x 1000..4000 and y 1000..2000. The child
	// reader draws its crop space page at 600 points wide, centered in the view, so the
	// gesture is placed from the page rectangle the reader itself reports: crop space 26%..39%
	// by 12%..18% lies inside the word and inside the view. Without the map back to full
	// page space it would hit no word at all.
	s := slot_of(&env.e, r.token)
	if !testing.expect(t, s != nil && s.state == .Reader, "the cropped book mounts a child reader") {
		return
	}
	pr := rd.page_rect(&s.reader.hmap, s.reader.zoom, s.reader.scroll_y, 2, s.reader.bounds)
	x0, x1 := pr.x + pr.width * 26 / 100, pr.x + pr.width * 39 / 100
	y0, y1 := pr.y + pr.height * 12 / 100, pr.y + pr.height * 18 / 100
	testing.expect(t, x0 >= 0 && x1 <= CROP_VIEW.w && y0 >= 0 && y1 <= CROP_VIEW.h, "the gesture lies inside the view")
	d := down(&env.e, r.token, x0, y0)
	testing.expect(t, d.consumed && d.capture.serial != 0)
	testing.expect(t, move(&env.e, r.token, d.capture, x1, y0).consumed)
	testing.expect(t, move(&env.e, r.token, d.capture, x1, y1).consumed)
	u := up(&env.e, r.token, d.capture, x0, y1)
	testing.expect_value(t, u.err, Error.None)
	sel, has := u.selection.?
	if !testing.expect(t, has, "one selection per capture") {
		return
	}
	defer page.selection_destroy(&sel)
	id, _ := sel.embed_id.?
	testing.expect_value(t, id, u64(12))
	testing.expect_value(t, sel.source_rev, FX_ID)
	testing.expect_value(t, sel.abs_page, u32(2))
	testing.expect(t, strings_has(sel.text, "Page 3"), "the original text layer of the absolute page")
	testing.expect(t, has_rect(sel.rects[:], FX_WORD0), "the first word keeps its full page rectangle")
	testing.expect_value(t, len(sel.image_regions), 1)
	// A duplicate up emits nothing.
	testing.expect(t, up(&env.e, r.token, d.capture, x0, y1).selection == nil)
	testing.expect_value(t, release(&env.e, h), Error.None)
}

@(test)
cropped_catalog_gesture_extracts_from_the_original_in_full_page_space :: proc(t: ^testing.T) {
	env: Env
	if !crop_env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	k := eh.Key{61, "pdf-book", "doc.pdf#pages=2-4&view=catalog" + CROP_SPEC}
	h := host_with(t, &env, 1, []eh.Key{k})
	r, ok := resolve_ok(t, &env, h, 1, k)
	if !ok {
		return
	}
	testing.expect_value(t, layout(&env.e, r.token, CATALOG_VIEW, CATALOG_VIEW), Error.None)
	testing.expect_value(t, set_tool(&env.e, r.token, .Lasso), Error.None)
	cell, found := catalog_cell(t, &env, r.token, CATALOG_FIRST)
	if !found {
		return
	}
	w, ht := cell.right - cell.left, cell.bottom - cell.top
	// Crop space 15%..35% by 12%..18% lies inside the first word, 10%..40% by 10%..20%.
	x0, x1 := f32(cell.left + w * 15 / 100), f32(cell.left + w * 35 / 100)
	y0, y1 := f32(cell.top + ht * 12 / 100), f32(cell.top + ht * 18 / 100)
	d := down(&env.e, r.token, x0, y0)
	testing.expect(t, d.consumed && d.capture.serial != 0)
	testing.expect(t, move(&env.e, r.token, d.capture, x1, y0).dirty)
	testing.expect(t, move(&env.e, r.token, d.capture, x1, y1).dirty)
	u := up(&env.e, r.token, d.capture, x0, y1)
	testing.expect_value(t, u.err, Error.None)
	sel, has := u.selection.?
	if !testing.expect(t, has, "one selection per capture") {
		return
	}
	defer page.selection_destroy(&sel)
	id, _ := sel.embed_id.?
	testing.expect_value(t, id, u64(61))
	testing.expect_value(t, sel.source_rev, FX_ID)
	testing.expect_value(t, sel.abs_page, CATALOG_FIRST)
	testing.expect(t, strings_has(sel.text, "Page 2"), "the original text layer of the absolute page")
	testing.expect(t, has_rect(sel.rects[:], FX_WORD0), "the first word keeps its full page rectangle")
	testing.expect(t, up(&env.e, r.token, d.capture, x0, y1).selection == nil)
	testing.expect_value(t, release(&env.e, h), Error.None)
}

strings_has :: proc(s, sub: string) -> bool {
	for i in 0 ..= len(s) - len(sub) {
		if s[i:i + len(sub)] == sub {
			return true
		}
	}
	return false
}

// The first word of every fixture page, in full page coordinates.
FX_WORD0 :: page.Norm_Rect{3000, 3000, 4500, 3500}

has_rect :: proc(rs: []page.Norm_Rect, want: page.Norm_Rect) -> bool {
	for r in rs {
		if r == want {
			return true
		}
	}
	return false
}

@(test)
crop_conflicts_and_refusals_fail_visibly_without_leaks :: proc(t: ^testing.T) {
	book := eh.Key{71, "pdf-book", CROP_FIRST_BOOK}
	other := eh.Key{72, "pdf-book", "doc.pdf#pages=1-2&crop=0.1,0.1,0.9,0.9"}
	cases := []struct {
		derive: Derive_Id,
		key:    eh.Key,
		want:   eh.Error,
	}{
		{crop_derive_same, book, .Invalid_Source},
		{crop_derive_refuse, book, .Unavailable},
	}
	for c in cases {
		env: Env
		if !crop_env_init(t, &env, c.derive) {
			return
		}
		h := host_with(t, &env, 1, []eh.Key{c.key})
		res := resolve(&env.e, eh.Context{h, 1, c.key}, 0)
		testing.expect(t, !res.ok)
		testing.expect_value(t, res.fallback.err, c.want)
		adapters, _ := crop_adapters(&env.e)
		testing.expect_value(t, adapters, 0)
		testing.expect_value(t, release(&env.e, h), Error.None)
		env_destroy(t, &env)
	}
	// Different crops that map to one ID conflict. The first binding stays usable.
	env: Env
	if !crop_env_init(t, &env, crop_derive_constant) {
		return
	}
	defer env_destroy(t, &env)
	h := host_with(t, &env, 1, []eh.Key{book, other})
	first, ok := resolve_ok(t, &env, h, 1, book)
	if !ok {
		return
	}
	res := resolve(&env.e, eh.Context{h, 1, other}, 0)
	testing.expect(t, !res.ok)
	testing.expect_value(t, res.fallback.err, eh.Error.Invalid_Source)
	adapters, refs := crop_adapters(&env.e)
	testing.expect_value(t, adapters, 1)
	testing.expect_value(t, refs, 1)
	testing.expect_value(t, layout(&env.e, first.token, CROP_VIEW, CROP_VIEW), Error.None)
	testing.expect_value(t, release(&env.e, h), Error.None)
}

@(test)
cropped_book_without_a_derive_callback_is_an_explicit_fallback :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	k := eh.Key{73, "pdf-book", CROP_FIRST_BOOK}
	h := host_with(t, &env, 1, []eh.Key{k})
	res := resolve(&env.e, eh.Context{h, 1, k}, 0)
	testing.expect(t, !res.ok)
	testing.expect_value(t, res.fallback.err, eh.Error.Invalid_Spec)
	testing.expect_value(t, release(&env.e, h), Error.None)
}

@(test)
crop_render_honors_cancellation :: proc(t: ^testing.T) {
	env: Env
	if !crop_env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	k := eh.Key{74, "pdf-book", CROP_FIRST_BOOK}
	h := host_with(t, &env, 1, []eh.Key{k})
	r, ok := resolve_ok(t, &env, h, 1, k)
	if !ok {
		return
	}
	s := slot_of(&env.e, r.token)
	tok, res := page.cancel_token_create(env.alloc)
	if !testing.expect_value(t, res, page.Resource_Error.None) {
		return
	}
	defer page.cancel_token_release(&tok)
	page.cancel_token_cancel(tok)
	renders := env.fx.renders
	bm, rerr, rres := page.page_source_render(s.child_source, 0, 100, 75, &tok, env.alloc)
	testing.expect_value(t, rres, page.Resource_Error.None)
	testing.expect_value(t, rerr.kind, page.Render_Error_Kind.Cancelled)
	testing.expect(t, bm.pixels == nil)
	testing.expect_value(t, env.fx.renders, renders)
	page.render_error_destroy(&rerr)
	testing.expect_value(t, release(&env.e, h), Error.None)
}

@(test)
crop_highlights_and_polygons_map_between_page_and_crop_space :: proc(t: ^testing.T) {
	pts, pok := crop_polygon([]page.Norm_Pt{{0, 0}, {10000, 10000}, {5000, 5000}}, CROP, context.allocator)
	if !testing.expect(t, pok) {
		return
	}
	defer delete(pts)
	testing.expect_value(t, pts[0], page.Norm_Pt{2500, 2500})
	testing.expect_value(t, pts[1], page.Norm_Pt{7500, 7500})
	testing.expect_value(t, pts[2], page.Norm_Pt{5000, 5000})

	hs := []page.Page_Highlight {
		{id = 1, page = 0, rects = []page.Norm_Rect{{1000, 1000, 2000, 2000}}, rgba = {1, 0, 0, 1}},
		{id = 2, page = 0, rects = []page.Norm_Rect{{3000, 3000, 4000, 4000}, {2000, 2000, 3000, 3000}}, rgba = {0, 1, 0, 1}},
	}
	proj, ok := project_highlights(hs, CROP, context.allocator)
	if !testing.expect(t, ok) {
		return
	}
	defer free_copy(proj, context.allocator)
	if !testing.expect_value(t, len(proj), 1) {
		return
	}
	testing.expect_value(t, proj[0].id, u64(2))
	testing.expect_value(t, len(proj[0].rects), 2)
	testing.expect_value(t, proj[0].rects[0], page.Norm_Rect{1000, 1000, 3000, 3000})
	testing.expect_value(t, proj[0].rects[1], page.Norm_Rect{0, 0, 1000, 1000})
}

@(test)
cropped_books_keep_full_page_highlights_for_the_caller :: proc(t: ^testing.T) {
	env: Env
	if !crop_env_init(t, &env) {
		return
	}
	defer env_destroy(t, &env)
	for k in ([]eh.Key{{81, "pdf-book", CROP_SECOND_BOOK}, {82, "pdf-book", CROP_SECOND_CATALOG}}) {
		h := host_with(t, &env, 1, []eh.Key{k})
		r, ok := resolve_ok(t, &env, h, 1, k)
		if !ok {
			return
		}
		testing.expect_value(t, layout(&env.e, r.token, CROP_VIEW, CROP_VIEW), Error.None)
		hs := []page.Page_Highlight{{id = 1, page = 2, rects = []page.Norm_Rect{{3000, 3000, 4000, 4000}}, rgba = {1, 0, 0, 1}}}
		testing.expect_value(t, set_highlights(&env.e, r.token, hs), Error.None)
		snap, _ := snapshot(&env.e, r.token)
		testing.expect_value(t, snap.highlights, 1)
		s := slot_of(&env.e, r.token)
		testing.expect_value(t, s.highlights[0].rects[0], page.Norm_Rect{3000, 3000, 4000, 4000})
		testing.expect_value(t, set_highlights(&env.e, r.token, nil), Error.None)
		snap, _ = snapshot(&env.e, r.token)
		testing.expect_value(t, snap.highlights, 0)
		testing.expect_value(t, release(&env.e, h), Error.None)
	}
}
