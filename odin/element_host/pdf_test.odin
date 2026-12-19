#+test
package element_host

import "base:runtime"
import "core:math"
import "core:strings"
import "core:testing"
import "../page"

// PDF adapter against a provider double. The double is NOT platform evidence: real PDF pixels are
// checked by host_integration/. Pixel (x, y) of page p is {x, y, p, 255} so orientation, crop
// origin and page selection are all visible in the output.

Lease_Mode :: enum u8 {
	Good,
	Nil_Handle,
	Nil_Table,
	Missing_Render,
	Missing_Count,
}

Meta_Mode :: enum u8 {
	Good,
	Absent,
	Nan,
	Zero_Width,
	Negative_Height,
}

Render_Mode :: enum u8 {
	Good,
	Err_Cancelled,
	Err_Out_Of_Range,
	Err_Backend,
	Res_Oom,
	Res_Overflow,
	Res_And_Err,
	Wrong_Dims,
	Nil_Pixels,
	Short_Pixels,
	Err_And_Bitmap,
	Cancel_During,
}

Fx :: struct {
	id:          u64,
	count:       u32,
	acquires:    int,
	nested_registry: ^Registry,
	nested_busy: int,
	nested_other: int,
	issued:      int, // non-nil handles handed out: each carries one drop obligation
	drops:       int,
	renders:     int,
	last_page:   u32,
	srcs:        [dynamic]string,
	dropped:     [dynamic]uintptr,
	acquire_err: Error,
	handle_with_err: bool,
	lease:       Lease_Mode,
	meta:        Meta_Mode,
	mode:        Render_Mode,
	cancel:      ^page.Cancel_Token,
	table:       page.Page_Source_Table,
	bad_table:   page.Page_Source_Table,
}

fx_source_id :: proc(state: rawptr) -> u64 {
	return (^Fx)(state).id
}

fx_count :: proc(state: rawptr) -> u32 {
	return (^Fx)(state).count
}

fx_meta :: proc(state: rawptr, pg: u32) -> (page.Page_Meta, bool) {
	fx := (^Fx)(state)
	switch fx.meta {
	case .Good:
		return page.Page_Meta{width = 100, height = 200}, true
	case .Absent:
		return {}, false
	case .Nan:
		return page.Page_Meta{width = math.nan_f32(), height = 200}, true
	case .Zero_Width:
		return page.Page_Meta{width = 0, height = 200}, true
	case .Negative_Height:
		return page.Page_Meta{width = 100, height = -1}, true
	}
	return {}, false
}

fx_render :: proc(state: rawptr, pg, w, h: u32, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	fx := (^Fx)(state)
	fx.renders += 1
	fx.last_page = pg
	good :: proc(gp, gw, gh: u32, ga: runtime.Allocator) -> page.Rgba_Bitmap {
		bm, _ := page.bitmap_init(gw, gh, ga)
		for y in 0 ..< int(gh) {
			for x in 0 ..< int(gw) {
				o := (y * int(gw) + x) * 4
				bm.pixels[o + 0] = u8(x)
				bm.pixels[o + 1] = u8(y)
				bm.pixels[o + 2] = u8(gp)
				bm.pixels[o + 3] = 255
			}
		}
		return bm
	}
	switch fx.mode {
	case .Good:
		// Surface allocation failure like a real backend, so fault sweeps see Out_Of_Memory.
		bm, res := page.bitmap_init(w, h, allocator)
		if res != .None {
			return {}, {}, res
		}
		for y in 0 ..< int(h) {
			for x in 0 ..< int(w) {
				o := (y * int(w) + x) * 4
				bm.pixels[o + 0] = u8(x)
				bm.pixels[o + 1] = u8(y)
				bm.pixels[o + 2] = u8(pg)
				bm.pixels[o + 3] = 255
			}
		}
		return bm, {}, .None
	case .Err_Cancelled:
		return {}, page.Render_Error{kind = .Cancelled}, .None
	case .Err_Out_Of_Range:
		return {}, page.Render_Error{kind = .Page_Out_Of_Range}, .None
	case .Err_Backend:
		e, _, _ := page.render_error_backend("boom", allocator)
		return {}, e, .None
	case .Res_Oom:
		return {}, {}, .Out_Of_Memory
	case .Res_Overflow:
		return {}, {}, .Overflow
	case .Res_And_Err:
		e, _, _ := page.render_error_backend("boom", allocator)
		return good(pg, w, h, allocator), e, .Out_Of_Memory
	case .Wrong_Dims:
		return good(pg, w + 1, h, allocator), {}, .None
	case .Nil_Pixels:
		return page.Rgba_Bitmap{allocator = allocator, width = w, height = h}, {}, .None
	case .Short_Pixels:
		bm := good(pg, w, h, allocator)
		bm.pixels = bm.pixels[:len(bm.pixels) - 1]
		return bm, {}, .None
	case .Err_And_Bitmap:
		e, _, _ := page.render_error_backend("boom", allocator)
		return good(pg, w, h, allocator), e, .None
	case .Cancel_During:
		page.cancel_token_cancel(fx.cancel^)
		return good(pg, w, h, allocator), {}, .None
	}
	return {}, {}, .None
}

fx_nested :: proc(fx: ^Fx) {
	if fx.nested_registry == nil { return }
	_, err := open(fx.nested_registry)
	if err == .Busy { fx.nested_busy += 1 } else { fx.nested_other += 1 }
}

Fx_Lease :: struct {
	allocator: runtime.Allocator,
	id: uintptr,
}

fx_acquire :: proc(user: rawptr, src: string, allocator: runtime.Allocator) -> (Lease, Error) {
	fx := (^Fx)(user)
	fx_nested(fx)
	fx.acquires += 1
	append(&fx.srcs, strings.clone(src, context.allocator))
	handle: rawptr
	if fx.lease != .Nil_Handle && (fx.acquire_err == .None || fx.handle_with_err) {
		lease, err := new(Fx_Lease, allocator)
		if err != nil { return {}, .Out_Of_Memory }
		lease^ = Fx_Lease{allocator = allocator, id = uintptr(fx.acquires)}
		handle = lease
	}
	source := page.Page_Source{state = fx, table = &fx.table}
	switch fx.lease {
	case .Good:
	case .Nil_Handle:
		handle = nil
	case .Nil_Table:
		source.table = nil
	case .Missing_Render:
		source.table = &fx.bad_table
	case .Missing_Count:
		source.table = &fx.bad_table
		fx.bad_table.render = fx_render
		fx.bad_table.page_count = nil
	}
	if handle != nil && (fx.acquire_err == .None || fx.handle_with_err) {
		fx.issued += 1
	}
	if fx.acquire_err != .None {
		if fx.handle_with_err {
			return Lease{handle = handle, source = source}, fx.acquire_err
		}
		return {}, fx.acquire_err
	}
	return Lease{handle = handle, source = source}, .None
}

fx_drop :: proc(user: rawptr, handle: rawptr) {
	fx := (^Fx)(user)
	fx_nested(fx)
	fx.drops += 1
	lease := (^Fx_Lease)(handle)
	append(&fx.dropped, lease.id)
	free(lease, lease.allocator)
}

Pdf_Rig :: struct {
	fx:  Fx,
	pdf: Pdf_Renderer,
	r:   Registry,
	h:   Host,
	rev: u64,
}

pdf_rig_init :: proc(t: ^testing.T, g: ^Pdf_Rig, count: u32 = 3, allocator := context.allocator) {
	g.fx.id = 42
	g.fx.count = count
	g.fx.table = page.Page_Source_Table {
		source_id  = fx_source_id,
		page_count = fx_count,
		page_meta  = fx_meta,
		render     = fx_render,
	}
	g.fx.bad_table = g.fx.table
	g.fx.bad_table.render = nil
	testing.expect_value(t, pdf_init(&g.pdf, Provider{user = &g.fx, acquire = fx_acquire, drop = fx_drop}), Error.None)
	testing.expect_value(t, init(&g.r, allocator), Error.None)
	testing.expect_value(t, register_pdf(&g.r, &g.pdf), Error.None)
	err: Error
	g.h, err = open(&g.r)
	testing.expect_value(t, err, Error.None)
}

// pdf_rig_setup wires the double and the renderer but leaves the registry to the caller.
pdf_rig_setup :: proc(t: ^testing.T, g: ^Pdf_Rig, count: u32 = 3) {
	g.fx.id = 42
	g.fx.count = count
	g.fx.table = page.Page_Source_Table {
		source_id  = fx_source_id,
		page_count = fx_count,
		page_meta  = fx_meta,
		render     = fx_render,
	}
	g.fx.bad_table = g.fx.table
	g.fx.bad_table.render = nil
	testing.expect_value(t, pdf_init(&g.pdf, Provider{user = &g.fx, acquire = fx_acquire, drop = fx_drop}), Error.None)
}

// Ends the registry first (retiring every lease), then frees the double. Returns the final drop
// balance for the caller to assert.
pdf_rig_free :: proc(t: ^testing.T, g: ^Pdf_Rig) {
	testing.expect_value(t, destroy(&g.r), Error.None)
	pdf_destroy(&g.pdf)
	testing.expect_value(t, g.fx.drops, g.fx.issued)
	// every handle dropped exactly once
	for a, i in g.fx.dropped {
		for b in g.fx.dropped[i + 1:] {
			testing.expect(t, a != b, "handle dropped twice")
		}
	}
	for s in g.fx.srcs {
		delete(s)
	}
	delete(g.fx.srcs)
	delete(g.fx.dropped)
}

pdf_report :: proc(g: ^Pdf_Rig, kind, payload: string) -> Key {
	g.rev += 1
	k := Key{1, kind, payload}
	_ = report(&g.r, g.h, g.rev, []Key{k})
	return k
}

pdf_render :: proc(g: ^Pdf_Rig, k: Key, w, h: u32, index: u64 = 0, cancel: ^page.Cancel_Token = nil) -> (Result, Error) {
	return render_element(&g.r, Context{g.h, g.rev, k}, Request{width = w, height = h, index = index, cancel = cancel, allocator = context.allocator})
}

px :: proc(bm: page.Rgba_Bitmap, x, y: u32) -> [4]u8 {
	o := (int(y) * int(bm.width) + int(x)) * 4
	return {bm.pixels[o], bm.pixels[o + 1], bm.pixels[o + 2], bm.pixels[o + 3]}
}

// ---------------------------------------------------------------------------

@(test)
pdf_init_validation_and_registration :: proc(t: ^testing.T) {
	testing.expect_value(t, pdf_init(nil, Provider{}), Error.Invalid)
	pdf: Pdf_Renderer
	testing.expect_value(t, pdf_init(&pdf, Provider{}), Error.Invalid)
	testing.expect(t, !pdf.ready)
	testing.expect_value(t, pdf_init(&pdf, Provider{acquire = fx_acquire}), Error.Invalid)
	testing.expect_value(t, pdf_init(&pdf, Provider{drop = fx_drop}), Error.Invalid)
	testing.expect(t, !pdf.ready && pdf.provider.acquire == nil) // untouched on error
	fx: Fx
	testing.expect_value(t, pdf_init(&pdf, Provider{user = &fx, acquire = fx_acquire, drop = fx_drop}), Error.None)
	testing.expect_value(t, pdf_init(&pdf, Provider{user = &fx, acquire = fx_acquire, drop = fx_drop}), Error.In_Use)
	r := new_registry(t)
	defer free_registry(t, r)
	blank: Pdf_Renderer
	testing.expect_value(t, register_pdf(r, nil), Error.Invalid)
	testing.expect_value(t, register_pdf(r, &blank), Error.Invalid)
	testing.expect_value(t, register_pdf(r, &pdf), Error.None)
	testing.expect_value(t, len(r.routes), 2)
	testing.expect_value(t, r.routes[0].kind, "pdf-page")
	testing.expect_value(t, r.routes[1].kind, "pdf-book")
	testing.expect(t, r.routes[0].renderer == r.routes[1].renderer)
	testing.expect_value(t, register_pdf(r, &pdf), Error.None) // identical, replaces in place
	testing.expect_value(t, len(r.routes), 2)
	pdf_destroy(&pdf)
	pdf_destroy(nil)
	testing.expect(t, !pdf.ready)
}

@(test)
direct_pdf_draw_needs_a_host_and_rejects_requests_before_any_acquisition :: proc(t: ^testing.T) {
	g: Pdf_Rig
	pdf_rig_init(t, &g)
	defer pdf_rig_free(t, &g)
	res, err := render(&g.r, "pdf-page", "doc.pdf#page=1", small_req())
	testing.expect_value(t, err, Error.Needs_Context)
	testing.expect_value(t, res.reason, Placeholder_Reason.Needs_Context)
	testing.expect_value(t, res.label, "PDF embed needs a host context")
	// no parsing: an invalid payload still reports the missing context
	_, err = render(&g.r, "pdf-book", "not valid at all #", small_req())
	testing.expect_value(t, err, Error.Needs_Context)
	_, err = render(&g.r, "pdf-page", "doc.pdf#page=1", Request{width = max(u32), height = max(u32), allocator = context.allocator})
	testing.expect_value(t, err, Error.Overflow)
	tok, _ := page.cancel_token_create()
	defer page.cancel_token_release(&tok)
	page.cancel_token_cancel(tok)
	_, err = render(&g.r, "pdf-page", "doc.pdf#page=1", Request{width = 4, height = 4, cancel = &tok, allocator = context.allocator})
	testing.expect_value(t, err, Error.Cancelled)
	// cold, contextual and oversized or pre-cancelled: zero acquisitions
	k := pdf_report(&g, "pdf-page", "doc.pdf#page=1")
	_, err = pdf_render(&g, k, max(u32), max(u32))
	testing.expect_value(t, err, Error.Overflow)
	_, err = pdf_render(&g, k, 4, 4, 0, &tok)
	testing.expect_value(t, err, Error.Cancelled)
	testing.expect_value(t, g.fx.acquires, 0)
	testing.expect_value(t, g.fx.renders, 0)
}

@(test)
page_embed_renders_the_selected_page_and_keeps_one_lease_until_release :: proc(t: ^testing.T) {
	g: Pdf_Rig
	pdf_rig_init(t, &g)
	defer pdf_rig_free(t, &g)
	k := pdf_report(&g, "pdf-page", "doc.pdf#page=2")
	res, err := pdf_render(&g, k, 8, 6)
	testing.expect_value(t, err, Error.None)
	defer result_destroy(&res)
	testing.expect_value(t, res.tag, Result_Tag.Pdf)
	testing.expect_value(t, res.pdf.index, u64(1)) // page=2 is zero-based 1
	testing.expect_value(t, res.pdf.source_id, u64(42))
	testing.expect_value(t, res.pdf.lo, u32(1))
	testing.expect_value(t, res.pdf.hi, u32(2))
	testing.expect_value(t, res.pdf.meta.width, f32(100))
	testing.expect_value(t, res.pdf.cropped, false)
	testing.expect_value(t, res.pdf.crop, page.Px_Rect{0, 0, 8, 6})
	testing.expect_value(t, res.pdf.bitmap.width, u32(8))
	testing.expect_value(t, len(res.pdf.bitmap.pixels), 8 * 6 * 4)
	testing.expect_value(t, px(res.pdf.bitmap, 0, 0), [4]u8{0, 0, 1, 255})
	testing.expect_value(t, px(res.pdf.bitmap, 7, 5), [4]u8{7, 5, 1, 255}) // not transposed
	testing.expect_value(t, px(res.pdf.bitmap, 3, 1), [4]u8{3, 1, 1, 255})
	testing.expect_value(t, g.fx.last_page, u32(1))
	testing.expect_value(t, g.fx.srcs[0], "doc.pdf")
	// redraw: same lease, no second acquisition, a different resolution
	res2, err2 := pdf_render(&g, k, 16, 12)
	testing.expect_value(t, err2, Error.None)
	result_destroy(&res2)
	testing.expect_value(t, g.fx.acquires, 1)
	testing.expect_value(t, g.fx.renders, 2)
	testing.expect_value(t, g.fx.drops, 0)
	// a nonzero local index is out of range for a page and costs no render
	_, err = pdf_render(&g, k, 8, 6, 1)
	testing.expect_value(t, err, Error.Out_Of_Range)
	testing.expect_value(t, g.fx.renders, 2)
	// a new revision drops the old lease exactly once
	_ = pdf_report(&g, "pdf-page", "doc.pdf#page=2")
	testing.expect_value(t, g.fx.drops, 1)
}

@(test)
source_text_is_forwarded_verbatim_to_the_provider :: proc(t: ^testing.T) {
	g: Pdf_Rig
	pdf_rig_init(t, &g)
	defer pdf_rig_free(t, &g)
	k := pdf_report(&g, "pdf-page", "../x y/日本 語.PDF#page=1")
	res, err := pdf_render(&g, k, 2, 2)
	testing.expect_value(t, err, Error.None)
	result_destroy(&res)
	testing.expect_value(t, g.fx.srcs[0], "../x y/日本 語.PDF")
}

@(test)
crop_copies_the_asymmetric_region_with_its_origin :: proc(t: ^testing.T) {
	for scale in ([]u32{1, 2}) {
		g: Pdf_Rig
		pdf_rig_init(t, &g)
		k := pdf_report(&g, "pdf-page", "doc.pdf#page=3&crop=0.25,0.5,0.75,1")
		res, err := pdf_render(&g, k, 8 * scale, 6 * scale)
		testing.expect_value(t, err, Error.None)
		c := res.pdf.crop
		testing.expect(t, res.pdf.cropped)
		testing.expect(t, c.x0 > 0 && c.y0 > 0, "crop origin must not be zero")
		testing.expect(t, c.x1 <= 8 * scale && c.y1 <= 6 * scale)
		testing.expect_value(t, res.pdf.bitmap.width, c.x1 - c.x0)
		testing.expect_value(t, res.pdf.bitmap.height, c.y1 - c.y0)
		testing.expect_value(t, len(res.pdf.bitmap.pixels), int(c.x1 - c.x0) * int(c.y1 - c.y0) * 4)
		testing.expect_value(t, px(res.pdf.bitmap, 0, 0), [4]u8{u8(c.x0), u8(c.y0), 2, 255})
		testing.expect_value(t, px(res.pdf.bitmap, c.x1 - c.x0 - 1, c.y1 - c.y0 - 1), [4]u8{u8(c.x1 - 1), u8(c.y1 - 1), 2, 255})
		testing.expect(t, c.x1 - c.x0 < 8 * scale && c.y1 - c.y0 < 6 * scale) // rows copied, not the full raster
		result_destroy(&res)
		pdf_rig_free(t, &g)
	}
}

@(test)
tiny_crop_projects_to_at_least_one_pixel_and_failed_mounts_are_not_cached :: proc(t: ^testing.T) {
	g: Pdf_Rig
	pdf_rig_init(t, &g)
	defer pdf_rig_free(t, &g)
	// page.norm_rect_to_px floors the low edge and ceils the high edge, so a positive-area crop
	// of a 1x1 raster is the whole pixel rather than an empty rectangle.
	k := pdf_report(&g, "pdf-page", "doc.pdf#page=1&crop=0.1,0.1,0.2,0.2")
	res, err := pdf_render(&g, k, 1, 1)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, res.pdf.cropped)
	testing.expect_value(t, res.pdf.crop, page.Px_Rect{0, 0, 1, 1})
	testing.expect_value(t, res.pdf.bitmap.width, u32(1))
	result_destroy(&res)
	res, err = pdf_render(&g, k, 40, 40)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, res.pdf.crop.x0 >= 3 && res.pdf.crop.x0 <= 4)
	testing.expect(t, res.pdf.crop.x1 >= 8 && res.pdf.crop.x1 <= 9)
	result_destroy(&res)
	// no negative caching: a page that does not exist is re-acquired on every attempt
	k = pdf_report(&g, "pdf-page", "doc.pdf#page=9")
	for attempt in 1 ..= 2 {
		_, err = pdf_render(&g, k, 4, 4)
		testing.expect_value(t, err, Error.Out_Of_Range)
		testing.expect_value(t, g.fx.acquires, 1 + attempt)
		testing.expect_value(t, g.fx.issued - g.fx.drops, 0) // earlier lease retired, failures dropped theirs
	}
}

@(test)
book_selects_ranges_views_and_local_indices :: proc(t: ^testing.T) {
	g: Pdf_Rig
	pdf_rig_init(t, &g, 4)
	defer pdf_rig_free(t, &g)
	k := pdf_report(&g, "pdf-book", "doc.pdf#pages=2-3&view=catalog")
	for local in 0 ..< u64(2) {
		res, err := pdf_render(&g, k, 4, 4, local)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, res.pdf.index, local + 1)
		testing.expect_value(t, res.pdf.lo, u32(1))
		testing.expect_value(t, res.pdf.hi, u32(3))
		testing.expect_value(t, res.pdf.view, page.Embed_View.Catalog)
		testing.expect_value(t, px(res.pdf.bitmap, 1, 2), [4]u8{1, 2, u8(local + 1), 255})
		result_destroy(&res)
	}
	renders := g.fx.renders
	for bad in ([]u64{2, 3, u64(max(u32)), max(u64)}) {
		_, err := pdf_render(&g, k, 4, 4, bad)
		testing.expect_value(t, err, Error.Out_Of_Range)
	}
	testing.expect_value(t, g.fx.renders, renders) // rejected before metadata or rendering
	// default: whole book in reader view
	k = pdf_report(&g, "pdf-book", "doc.pdf")
	res, err := pdf_render(&g, k, 4, 4, 3)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, res.pdf.index, u64(3))
	testing.expect_value(t, res.pdf.lo, u32(0))
	testing.expect_value(t, res.pdf.hi, u32(4))
	testing.expect_value(t, res.pdf.view, page.Embed_View.Reader)
	result_destroy(&res)
}

@(test)
book_with_the_maximum_page_count_addresses_the_last_page :: proc(t: ^testing.T) {
	g: Pdf_Rig
	pdf_rig_init(t, &g, max(u32))
	defer pdf_rig_free(t, &g)
	k := pdf_report(&g, "pdf-book", "doc.pdf")
	res, err := pdf_render(&g, k, 2, 2, u64(max(u32)) - 1)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, res.pdf.index, u64(max(u32)) - 1)
	result_destroy(&res)
	_, err = pdf_render(&g, k, 2, 2, u64(max(u32)))
	testing.expect_value(t, err, Error.Out_Of_Range)
}

@(test)
grammar_and_range_errors_map_to_distinct_placeholders :: proc(t: ^testing.T) {
	cases := []struct {
		count:   u32,
		kind:    string,
		payload: string,
		want:    Error,
		reason:  Placeholder_Reason,
		acquire: int, // acquisitions the failure is allowed to cost
	} {
		{3, "pdf-page", "doc.pdf", .Invalid_Spec, .Invalid_Spec, 0}, // page= is required
		{3, "pdf-page", "doc.pdf#page=0", .Invalid_Spec, .Invalid_Spec, 0},
		{3, "pdf-page", "#page=1", .Invalid_Spec, .Invalid_Spec, 0},
		{3, "pdf-book", "doc.pdf#pages=3-2", .Invalid_Spec, .Invalid_Spec, 0},
		{3, "pdf-book", "doc.pdf#view=reader", .Invalid_Spec, .Invalid_Spec, 0},
		{3, "pdf-page", "doc.pdf#page=4", .Out_Of_Range, .Out_Of_Range, 1},
		{3, "pdf-book", "doc.pdf#pages=2-4", .Out_Of_Range, .Out_Of_Range, 1},
		{0, "pdf-book", "doc.pdf", .Out_Of_Range, .Out_Of_Range, 1}, // All on zero pages is empty
		{0, "pdf-page", "doc.pdf#page=1", .Out_Of_Range, .Out_Of_Range, 1},
	}
	for c in cases {
		g: Pdf_Rig
		pdf_rig_init(t, &g, c.count)
		k := pdf_report(&g, c.kind, c.payload)
		res, err := pdf_render(&g, k, 4, 4)
		testing.expect_value(t, err, c.want)
		testing.expect_value(t, res.reason, c.reason)
		testing.expect_value(t, g.fx.acquires, c.acquire)
		testing.expect_value(t, g.fx.drops, c.acquire) // dropped before the failure returned
		testing.expect_value(t, g.fx.renders, 0)
		pdf_rig_free(t, &g)
	}
}

@(test)
acquire_errors_pass_through_or_become_callback_and_handles_are_dropped_once :: proc(t: ^testing.T) {
	pass := []Error{.Invalid_Source, .Unavailable, .Backend, .Overflow, .Out_Of_Memory, .Cancelled}
	other := []Error{.Invalid, .Callback, .Stale, .Missing, .Needs_Context, .Invalid_Spec, .Out_Of_Range, .Hidden}
	for with_handle in ([]bool{false, true}) {
		for e in pass {
			g: Pdf_Rig
			pdf_rig_init(t, &g)
			g.fx.acquire_err = e
			g.fx.handle_with_err = with_handle
			k := pdf_report(&g, "pdf-page", "doc.pdf#page=1")
			_, err := pdf_render(&g, k, 4, 4)
			testing.expect_value(t, err, e)
			testing.expect_value(t, g.fx.acquires, 1)
			testing.expect_value(t, g.fx.drops, 1 if with_handle else 0)
			testing.expect_value(t, g.fx.renders, 0)
			pdf_rig_free(t, &g)
		}
		for e in other {
			g: Pdf_Rig
			pdf_rig_init(t, &g)
			g.fx.acquire_err = e
			g.fx.handle_with_err = with_handle
			k := pdf_report(&g, "pdf-page", "doc.pdf#page=1")
			_, err := pdf_render(&g, k, 4, 4)
			testing.expect_value(t, err, Error.Callback)
			testing.expect_value(t, g.fx.drops, 1 if with_handle else 0)
			pdf_rig_free(t, &g)
		}
	}
}

@(test)
incomplete_leases_are_invalid_source_and_partial_handles_are_dropped :: proc(t: ^testing.T) {
	cases := []struct {
		mode:  Lease_Mode,
		drops: int,
	}{{.Nil_Handle, 0}, {.Nil_Table, 1}, {.Missing_Render, 1}, {.Missing_Count, 1}}
	for c in cases {
		g: Pdf_Rig
		pdf_rig_init(t, &g)
		g.fx.lease = c.mode
		k := pdf_report(&g, "pdf-page", "doc.pdf#page=1")
		res, err := pdf_render(&g, k, 4, 4)
		testing.expect_value(t, err, Error.Invalid_Source)
		testing.expect_value(t, res.label, "Invalid PDF source")
		testing.expect_value(t, g.fx.drops, c.drops)
		testing.expect_value(t, g.fx.renders, 0)
		pdf_rig_free(t, &g)
	}
}

@(test)
bad_page_metadata_is_invalid_source_without_rendering :: proc(t: ^testing.T) {
	for m in ([]Meta_Mode{.Absent, .Nan, .Zero_Width, .Negative_Height}) {
		g: Pdf_Rig
		pdf_rig_init(t, &g)
		g.fx.meta = m
		k := pdf_report(&g, "pdf-page", "doc.pdf#page=1")
		_, err := pdf_render(&g, k, 4, 4)
		testing.expect_value(t, err, Error.Invalid_Source)
		testing.expect_value(t, g.fx.renders, 0)
		testing.expect_value(t, g.fx.drops, 1) // failed first draw retired the lease
		pdf_rig_free(t, &g)
	}
}

@(test)
render_outcomes_map_in_priority_order_and_free_every_output :: proc(t: ^testing.T) {
	cases := []struct {
		mode: Render_Mode,
		want: Error,
	} {
		{.Err_Cancelled, .Cancelled},
		{.Err_Out_Of_Range, .Out_Of_Range},
		{.Err_Backend, .Backend},
		{.Res_Oom, .Out_Of_Memory},
		{.Res_Overflow, .Overflow},
		{.Res_And_Err, .Out_Of_Memory}, // resource failure beats the render error
		{.Wrong_Dims, .Backend},
		{.Nil_Pixels, .Backend},
		{.Short_Pixels, .Backend},
		{.Err_And_Bitmap, .Backend}, // simultaneous outputs are all destroyed
	}
	for c in cases {
		g: Pdf_Rig
		pdf_rig_init(t, &g)
		g.fx.mode = c.mode
		k := pdf_report(&g, "pdf-page", "doc.pdf#page=1")
		res, err := pdf_render(&g, k, 4, 4)
		testing.expect_value(t, err, c.want)
		testing.expect(t, res.pdf.bitmap.pixels == nil)
		testing.expect_value(t, g.fx.drops, 1)
		pdf_rig_free(t, &g)
	}
}

@(test)
cancellation_before_and_after_rendering_never_publishes_pixels :: proc(t: ^testing.T) {
	g: Pdf_Rig
	pdf_rig_init(t, &g)
	defer pdf_rig_free(t, &g)
	tok, _ := page.cancel_token_create()
	defer page.cancel_token_release(&tok)
	g.fx.cancel = &tok
	g.fx.mode = .Cancel_During
	k := pdf_report(&g, "pdf-page", "doc.pdf#page=1")
	res, err := pdf_render(&g, k, 4, 4, 0, &tok)
	testing.expect_value(t, err, Error.Cancelled)
	testing.expect(t, res.pdf.bitmap.pixels == nil)
	testing.expect_value(t, g.fx.renders, 1)
	testing.expect_value(t, g.fx.drops, 1)
	// the token stays cancelled: later requests stop before any acquisition
	_, err = pdf_render(&g, k, 4, 4, 0, &tok)
	testing.expect_value(t, err, Error.Cancelled)
	testing.expect_value(t, g.fx.acquires, 1)
}

@(test)
failed_first_draw_retires_the_lease_and_a_live_redraw_failure_keeps_it :: proc(t: ^testing.T) {
	g: Pdf_Rig
	pdf_rig_init(t, &g)
	defer pdf_rig_free(t, &g)
	k := pdf_report(&g, "pdf-page", "doc.pdf#page=1")
	g.fx.mode = .Err_Backend
	_, err := pdf_render(&g, k, 4, 4)
	testing.expect_value(t, err, Error.Backend)
	testing.expect_value(t, g.fx.acquires, 1)
	testing.expect_value(t, g.fx.drops, 1)
	snap, _ := inspect(&g.r, g.h)
	_, serial := snapshot_row(snap, 0)
	testing.expect_value(t, serial, u64(0))
	g.fx.mode = .Good
	res, err2 := pdf_render(&g, k, 4, 4) // retry mounts again with the same candidate number
	testing.expect_value(t, err2, Error.None)
	result_destroy(&res)
	testing.expect_value(t, g.fx.acquires, 2)
	snap, _ = inspect(&g.r, g.h)
	_, serial = snapshot_row(snap, 0)
	testing.expect_value(t, serial, u64(1))
	g.fx.mode = .Err_Backend
	_, err = pdf_render(&g, k, 4, 4)
	testing.expect_value(t, err, Error.Backend)
	testing.expect_value(t, g.fx.acquires, 2)
	testing.expect_value(t, g.fx.drops, 1) // the live slot stays attached
}

@(test)
release_and_eviction_drop_every_lease_exactly_once :: proc(t: ^testing.T) {
	g: Pdf_Rig
	pdf_rig_init(t, &g)
	keys: [20]Key
	g.rev = 1
	for i in 0 ..< 20 {
		keys[i] = Key{u64(i), "pdf-page", "doc.pdf#page=1"}
	}
	_ = report(&g.r, g.h, 1, keys[:])
	for k in keys {
		res, err := render_element(&g.r, Context{g.h, 1, k}, Request{width = 2, height = 2, allocator = context.allocator})
		testing.expect_value(t, err, Error.None)
		result_destroy(&res)
	}
	testing.expect_value(t, g.fx.acquires, 20)
	_ = report(&g.r, g.h, 1, nil) // 20 mounted deletions: 4 evicted past the 16 tombstones
	testing.expect_value(t, g.fx.drops, 4)
	testing.expect_value(t, release(&g.r, g.h), Error.None)
	testing.expect_value(t, g.fx.drops, 20)
	pdf_rig_free(t, &g)
}

@(test)
pdf_provider_reentry_is_busy_during_acquire_and_drop :: proc(t: ^testing.T) {
	g: Pdf_Rig
	pdf_rig_init(t, &g)
	g.fx.nested_registry = &g.r
	k := Key{1, "pdf-page", "doc.pdf#page=1"}
	testing.expect_value(t, report(&g.r, g.h, 1, []Key{k}), Error.None)
	draw_key(t, &g.r, g.h, 1, k)
	testing.expect_value(t, report(&g.r, g.h, 2, []Key{k}), Error.None)
	draw_key(t, &g.r, g.h, 2, k)
	testing.expect_value(t, release(&g.r, g.h), Error.None)
	g.h, _ = open(&g.r)
	testing.expect_value(t, report(&g.r, g.h, 3, []Key{k}), Error.None)
	draw_key(t, &g.r, g.h, 3, k)
	testing.expect_value(t, destroy(&g.r), Error.None)
	testing.expect_value(t, g.fx.nested_busy, 6)
	testing.expect_value(t, g.fx.nested_other, 0)
	pdf_rig_free(t, &g)
}

@(test)
book_crop_is_applied_to_each_selected_page :: proc(t: ^testing.T) {
	g: Pdf_Rig
	pdf_rig_init(t, &g, 4)
	defer pdf_rig_free(t, &g)
	k := pdf_report(&g, "pdf-book", "doc.pdf#crop=0.25,0.375,0.75,0.625&pages=2-3&view=catalog")
	for local in 0 ..< u64(2) {
		res, err := pdf_render(&g, k, 4, 3, local)
		if !testing.expect_value(t, err, Error.None) {return}
		defer result_destroy(&res)
		testing.expect_value(t, res.pdf.index, local + 1)
		testing.expect_value(t, res.pdf.view, page.Embed_View.Catalog)
		testing.expect(t, res.pdf.cropped)
		testing.expect_value(t, res.pdf.crop, page.Px_Rect{1, 1, 3, 2})
		if !testing.expect(t, res.pdf.bitmap.width == 2 && res.pdf.bitmap.height == 1) {return}
		testing.expect_value(t, px(res.pdf.bitmap, 0, 0), [4]u8{1, 1, u8(local+1), 255})
		testing.expect_value(t, px(res.pdf.bitmap, 1, 0), [4]u8{2, 1, u8(local+1), 255})
	}
	testing.expect_value(t, g.fx.acquires, 1)
	_, err := pdf_render(&g, k, 4, 3, 2)
	testing.expect_value(t, err, Error.Out_Of_Range)
}
