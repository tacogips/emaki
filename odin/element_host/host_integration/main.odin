#+build darwin
package main

// Test-only Darwin executable for odin/element_host: real platform evidence, kept apart from
// the provider doubles of the unit tests and the headless example.
//
//   odin run odin/element_host/host_integration -collection:emaki=odin -vet -vet-packages:main
//
// Run from the checkout root. The provider below is a CoreGraphics `page.Page_Source` that
// opens a real local multi-page PDF (fixtures/pages.pdf). The application PDF provider lives
// downstream in Bukko; this one exists only to exercise the production pipeline. Native
// handles (CFURL, CGPDFDocument, CGColorSpace, CGContext) are counted and must balance.
//
// Fixture geometry, PDF user space, 200 x 300 points, origin bottom left:
//   page 1: red x 0..100 y 150..300 (top left), blue x 100..200 y 0..150 (bottom right)
//   page 2: green x 0..100 y 0..150 (bottom left), yellow x 100..200 y 150..300 (top right)
//   page 3: magenta strip y 250..300 across, cyan x 0..50 y 0..250 (left column)
// The provider stretches the media box over the requested raster, so the fractions below
// apply at every size and scale. Image rows are top row first.

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import dv "emaki:document_view"
import eh "emaki:element_host"
import "emaki:page"
import "emaki:rich"
import rl "emaki:rich_layout"
import typ "emaki:typography"

foreign import libc "system:System"
foreign import cf "system:CoreFoundation.framework"
foreign import cg "system:CoreGraphics.framework"

FIXTURES :: "odin/element_host/host_integration/fixtures/"
BITMAP_INFO_RGBA_PREMUL :: u32(1 | (4 << 12)) // kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big

CG_Rect :: struct {
	x, y, w, h: f64,
}

@(default_calling_convention = "c")
foreign libc {
	access :: proc(path: cstring, mode: c.int) -> c.int ---
}

@(default_calling_convention = "c")
foreign cf {
	CFRelease :: proc(obj: rawptr) ---
	CFURLCreateFromFileSystemRepresentation :: proc(alloc: rawptr, buffer: [^]u8, length: c.long, is_directory: u8) -> rawptr ---
}

@(default_calling_convention = "c")
foreign cg {
	CGPDFDocumentCreateWithURL :: proc(url: rawptr) -> rawptr ---
	CGPDFDocumentRelease :: proc(doc: rawptr) ---
	CGPDFDocumentGetNumberOfPages :: proc(doc: rawptr) -> c.size_t ---
	CGPDFDocumentGetPage :: proc(doc: rawptr, number: c.size_t) -> rawptr ---
	CGPDFPageGetBoxRect :: proc(pg: rawptr, box: i32) -> CG_Rect ---
	CGContextDrawPDFPage :: proc(ctx: rawptr, pg: rawptr) ---
	CGColorSpaceCreateDeviceRGB :: proc() -> rawptr ---
	CGColorSpaceRelease :: proc(space: rawptr) ---
	CGBitmapContextCreate :: proc(data: rawptr, width, height, bits, bytes_per_row: c.size_t, space: rawptr, info: u32) -> rawptr ---
	CGContextRelease :: proc(ctx: rawptr) ---
	CGContextSetRGBFillColor :: proc(ctx: rawptr, r, g, b, a: f64) ---
	CGContextFillRect :: proc(ctx: rawptr, rect: CG_Rect) ---
	CGContextScaleCTM :: proc(ctx: rawptr, sx, sy: f64) ---
	CGContextTranslateCTM :: proc(ctx: rawptr, tx, ty: f64) ---
}

failures := 0
native_live := 0 // successful native acquisitions minus releases
acquires := 0
drops := 0
renders := 0

expect :: proc(ok: bool, what: string, loc := #caller_location) {
	if !ok {
		failures += 1
		fmt.eprintfln("host_integration: FAILED %s (line %d)", what, loc.line)
	}
}

// ---------------------------------------------------------------------------
// CoreGraphics Page_Source provider

Doc :: struct {
	alloc: runtime.Allocator,
	doc:   rawptr,
	id:    u64,
}

table: page.Page_Source_Table

fnv :: proc(s: string) -> u64 {
	h := u64(0xcbf29ce484222325)
	for i in 0 ..< len(s) {
		h = (h ~ u64(s[i])) * 0x100000001b3
	}
	return h
}

src_id :: proc(state: rawptr) -> u64 {
	return (^Doc)(state).id
}

src_count :: proc(state: rawptr) -> u32 {
	return u32(CGPDFDocumentGetNumberOfPages((^Doc)(state).doc))
}

src_meta :: proc(state: rawptr, p: u32) -> (page.Page_Meta, bool) {
	pg := CGPDFDocumentGetPage((^Doc)(state).doc, c.size_t(p) + 1)
	if pg == nil {
		return {}, false
	}
	box := CGPDFPageGetBoxRect(pg, 0) // kCGPDFMediaBox
	return page.Page_Meta{width = f32(box.w), height = f32(box.h), kind = page.source_kind_pdf()}, true
}

src_text :: proc(state: rawptr, p: u32, allocator: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	return {}, false, .None
}

src_regions :: proc(state: rawptr, p: u32, allocator: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error) {
	return {}, .None
}

src_render :: proc(
	state: rawptr,
	p, w, h: u32,
	cancel: ^page.Cancel_Token,
	allocator: runtime.Allocator,
) -> (
	page.Rgba_Bitmap,
	page.Render_Error,
	page.Resource_Error,
) {
	renders += 1
	if cancel != nil && page.cancel_token_is_cancelled(cancel^) {
		return {}, page.Render_Error{kind = .Cancelled}, .None
	}
	pg := CGPDFDocumentGetPage((^Doc)(state).doc, c.size_t(p) + 1)
	if pg == nil {
		return {}, page.Render_Error{kind = .Page_Out_Of_Range}, .None
	}
	box := CGPDFPageGetBoxRect(pg, 0)
	bm, res := page.bitmap_init(w, h, allocator)
	if res != .None {
		return {}, {}, res
	}
	space := CGColorSpaceCreateDeviceRGB()
	native_live += 1
	defer {
		CGColorSpaceRelease(space)
		native_live -= 1
	}
	ctx := CGBitmapContextCreate(raw_data(bm.pixels), c.size_t(w), c.size_t(h), 8, c.size_t(w) * 4, space, BITMAP_INFO_RGBA_PREMUL)
	if ctx == nil {
		page.bitmap_destroy(&bm)
		msg, ok, mres := page.render_error_backend("bitmap context unavailable", allocator)
		if mres != .None || !ok {
			return {}, {}, .Out_Of_Memory
		}
		return {}, msg, .None
	}
	native_live += 1
	defer {
		CGContextRelease(ctx)
		native_live -= 1
	}
	CGContextSetRGBFillColor(ctx, 1, 1, 1, 1)
	CGContextFillRect(ctx, CG_Rect{0, 0, f64(w), f64(h)})
	CGContextScaleCTM(ctx, f64(w) / box.w, f64(h) / box.h)
	CGContextTranslateCTM(ctx, -box.x, -box.y)
	CGContextDrawPDFPage(ctx, pg)
	return bm, {}, .None
}

// acquire applies the host policy: relative names under the fixture directory only.
acquire :: proc(user: rawptr, src: string, allocator: runtime.Allocator) -> (eh.Lease, eh.Error) {
	if len(src) == 0 || src[0] == '/' || strings.contains(src, "..") || strings.contains_rune(src, 0) {
		return {}, .Invalid_Source
	}
	path := strings.concatenate({FIXTURES, src}, context.temp_allocator)
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	if access(cpath, 0) != 0 {
		return {}, .Unavailable
	}
	url := CFURLCreateFromFileSystemRepresentation(nil, raw_data(path), c.long(len(path)), 0)
	if url == nil {
		return {}, .Backend
	}
	native_live += 1
	doc := CGPDFDocumentCreateWithURL(url)
	CFRelease(url)
	native_live -= 1
	if doc == nil {
		return {}, .Invalid_Source
	}
	native_live += 1
	count := CGPDFDocumentGetNumberOfPages(doc)
	if count == 0 || count > c.size_t(max(u32)) {
		CGPDFDocumentRelease(doc)
		native_live -= 1
		return {}, .Invalid_Source
	}
	state, merr := new(Doc, allocator)
	if merr != nil {
		CGPDFDocumentRelease(doc)
		native_live -= 1
		return {}, .Out_Of_Memory
	}
	state^ = Doc{allocator, doc, fnv(src)}
	acquires += 1 // successful leases only: each carries exactly one drop obligation
	return eh.Lease{handle = state, source = page.Page_Source{state = state, table = &table}}, .None
}

drop :: proc(user: rawptr, handle: rawptr) {
	drops += 1
	d := (^Doc)(handle)
	CGPDFDocumentRelease(d.doc)
	native_live -= 1
	free(d, d.alloc)
}

// ---------------------------------------------------------------------------
// Pixel helpers

Rgba :: [4]u8

RED :: Rgba{255, 0, 0, 255}
BLUE :: Rgba{0, 0, 255, 255}
WHITE :: Rgba{255, 255, 255, 255}
GREEN :: Rgba{0, 255, 0, 255}
YELLOW :: Rgba{255, 255, 0, 255}
MAGENTA :: Rgba{255, 0, 255, 255}
CYAN :: Rgba{0, 255, 255, 255}

sample :: proc(bm: page.Rgba_Bitmap, fx, fy: f64) -> Rgba {
	x := min(int(f64(bm.width) * fx), int(bm.width) - 1)
	y := min(int(f64(bm.height) * fy), int(bm.height) - 1)
	i := (y * int(bm.width) + x) * 4
	return Rgba{bm.pixels[i], bm.pixels[i + 1], bm.pixels[i + 2], bm.pixels[i + 3]}
}

near :: proc(a, b: Rgba) -> bool {
	for i in 0 ..< 4 {
		d := int(a[i]) - int(b[i])
		if d < -3 || d > 3 {
			return false
		}
	}
	return true
}

expect_px :: proc(bm: page.Rgba_Bitmap, fx, fy: f64, want: Rgba, what: string, loc := #caller_location) {
	got := sample(bm, fx, fy)
	if !near(got, want) {
		failures += 1
		fmt.eprintfln("host_integration: FAILED %s at (%.2f,%.2f): got %v want %v (line %d)", what, fx, fy, got, want, loc.line)
	}
}

check_page_one :: proc(bm: page.Rgba_Bitmap, what: string) {
	expect_px(bm, 0.25, 0.25, RED, what)
	expect_px(bm, 0.75, 0.75, BLUE, what)
	expect_px(bm, 0.75, 0.25, WHITE, what)
	expect_px(bm, 0.25, 0.75, WHITE, what)
}

render_key :: proc(reg: ^eh.Registry, h: eh.Host, rev: u64, key: eh.Key, w, ht: u32, index: u64 = 0) -> (eh.Result, eh.Error) {
	return eh.render_element(reg, eh.Context{h, rev, key}, eh.Request{width = w, height = ht, index = index, allocator = context.allocator})
}

// ---------------------------------------------------------------------------
// Layout (rich_layout uses its own allocator: the CoreText stack keeps process caches)

layout_frame :: proc(content: rl.Content, keep: runtime.Allocator) -> (raw, vis: []rl.Media, ok: bool) {
	context.allocator = runtime.heap_allocator()
	ws: rl.Workspace
	plan: rl.Plan
	if rl.workspace_init(&ws, context.allocator) != .None {
		return nil, nil, false
	}
	defer rl.workspace_destroy(&ws)
	defer rl.plan_destroy(&plan)
	options := rl.Options {
		inputs     = rl.Inputs{viewport = rl.IRect{0, 0, 800, 600}, wrap_width = 800, wrap = true},
		font       = typ.Text_Style_Spec{size = 16, weight = 400, line_height = 20},
		foreground = rl.Color{0, 0, 0, 1},
	}
	if rl.build(&plan, &ws, content, options) != .None {
		return nil, nil, false
	}
	v := rl.view(&plan)
	raw = make([]rl.Media, len(v.raw_media), keep)
	copy(raw, v.raw_media)
	vis = make([]rl.Media, len(v.media), keep)
	copy(vis, v.media)
	return raw, vis, true
}

find_media :: proc(list: []rl.Media, id: u64) -> (rl.Media, bool) {
	for m in list {
		if m.id == id {
			return m, true
		}
	}
	return {}, false
}

// ---------------------------------------------------------------------------

run :: proc() {
	table = page.Page_Source_Table {
		source_id     = src_id,
		page_count    = src_count,
		page_meta     = src_meta,
		text_layer    = src_text,
		image_regions = src_regions,
		render        = src_render,
	}
	fmt.println("provider: darwin-coregraphics")

	pdf: eh.Pdf_Renderer
	expect(eh.pdf_init(&pdf, eh.Provider{acquire = acquire, drop = drop}) == .None, "pdf_init")
	defer eh.pdf_destroy(&pdf)
	reg: eh.Registry
	expect(eh.init(&reg, context.allocator) == .None, "registry init")
	expect(eh.register_pdf(&reg, &pdf) == .None, "register_pdf")

	text := "日本語 intro\r\n![[pages.pdf#page=1]]\nmiddle\n![[pages.pdf#page=2&crop=0,0,1,0.5]]\n![[pages.pdf#pages=2-3]]\n"
	md: eh.Markdown
	expect(eh.markdown_init(&md, text, context.allocator) == .None, "markdown_init")
	defer eh.markdown_destroy(&md)
	view: dv.View
	expect(dv.init(&view) == .None, "view init")
	defer dv.destroy(&view)
	_, serr := dv.set_source(&view, eh.markdown_source(&md))
	expect(serr == .None, "bind source")

	elements := eh.markdown_elements(&md)
	expect(len(elements) == 3, "three anchors")
	if len(elements) != 3 {
		return
	}
	keys: [3]eh.Key
	for el, i in elements {
		custom := el.media.(rich.Custom)
		keys[i] = eh.Key{el.id, custom.kind, custom.payload}
	}
	expect(keys[0].kind == "pdf-page" && keys[1].kind == "pdf-page" && keys[2].kind == "pdf-book", "anchor kinds")
	expect(rich.buffer_text(&md.buffer) == "日本語 intro\r\n￼\nmiddle\n￼\n￼\n", "converted text")
	expect(elements[0].pos == 17 && elements[1].pos == 28 && elements[2].pos == 32, "UTF-8 anchor byte offsets")

	h, oerr := eh.open(&reg)
	expect(oerr == .None, "open")
	expect(eh.report(&reg, h, 1, keys[:]) == .None, "report")

	// Full-slot renders of page one at 1x and 2x through the production pipeline.
	for scale in 1 ..= 2 {
		w := u32(600 * scale)
		ht := u32(420 * scale)
		before := failures
		res, err := render_key(&reg, h, 1, keys[0], w, ht)
		expect(err == .None && res.tag == .Pdf, "page render")
		if err == .None && res.tag == .Pdf {
			expect(res.pdf.bitmap.width == w && res.pdf.bitmap.height == ht, "page dimensions")
			expect(res.pdf.index == 0 && res.pdf.lo == 0 && res.pdf.hi == 1 && !res.pdf.cropped, "page metadata")
			expect(res.pdf.meta.width == 200 && res.pdf.meta.height == 300, "page media box")
			check_page_one(res.pdf.bitmap, "page one")
		}
		eh.result_destroy(&res)
		if failures == before {
			fmt.printfln("real_pdf scale=%d ok", scale)
		}
	}

	// Cropped page two at both scales.
	for scale in 1 ..= 2 {
		before := failures
		res, err := render_key(&reg, h, 1, keys[1], u32(600 * scale), u32(420 * scale))
		expect(err == .None && res.tag == .Pdf, "crop render")
		if err == .None && res.tag == .Pdf {
			expect(res.pdf.bitmap.width == u32(600 * scale) && res.pdf.bitmap.height == u32(210 * scale), "crop dimensions")
			expect(res.pdf.cropped && res.pdf.crop == page.Px_Rect{0, 0, u32(600 * scale), u32(210 * scale)} && res.pdf.index == 1, "crop metadata")
			expect_px(res.pdf.bitmap, 0.25, 0.5, WHITE, "crop left")
			expect_px(res.pdf.bitmap, 0.75, 0.5, YELLOW, "crop right")
		}
		eh.result_destroy(&res)
		if failures == before {
			fmt.println("real_pdf crop ok")
		}
	}

	// Book pages two and three by local index.
	{
		before := failures
		first, ferr := render_key(&reg, h, 1, keys[2], 600, 480, 0)
		expect(ferr == .None && first.tag == .Pdf && first.pdf.index == 1, "book first page")
		if ferr == .None && first.tag == .Pdf {
			expect(first.pdf.lo == 1 && first.pdf.hi == 3, "book range")
			expect_px(first.pdf.bitmap, 0.25, 0.75, GREEN, "book page two green")
			expect_px(first.pdf.bitmap, 0.75, 0.25, YELLOW, "book page two yellow")
		}
		eh.result_destroy(&first)
		for scale in 1 ..= 2 {
		second, serr2 := render_key(&reg, h, 1, keys[2], u32(600 * scale), u32(480 * scale), 1)
		expect(serr2 == .None && second.tag == .Pdf && second.pdf.index == 2, "book second page")
		if serr2 == .None && second.tag == .Pdf {
			expect(second.pdf.bitmap.width == u32(600 * scale) && second.pdf.bitmap.height == u32(480 * scale), "book dimensions")
			expect_px(second.pdf.bitmap, 0.6, 0.05, MAGENTA, "book page three strip")
			expect_px(second.pdf.bitmap, 0.1, 0.5, CYAN, "book page three column")
			expect_px(second.pdf.bitmap, 0.6, 0.5, WHITE, "book page three body")
		}
		eh.result_destroy(&second)
		}
		_, rerr := render_key(&reg, h, 1, keys[2], 600, 480, 2)
		expect(rerr == .Out_Of_Range, "book index past the range")
		if failures == before {
			fmt.println("real_pdf book page ok")
		}
	}

	// Placement: build the real layout from the same text and elements, join the visible media
	// ids to the reported keys and render each at its raw slot size.
	{
		before := failures
		content := rl.Content {
			text     = rich.buffer_text(&md.buffer),
			spans    = rich.spans(&md.store),
			blocks   = rich.blocks(&md.store),
			elements = elements,
		}
		raw, vis, ok := layout_frame(content, context.allocator)
		expect(ok, "layout build")
		if ok {
			// raw_media lists only anchors intersecting the viewport: 420 + 420 + 480 high
			// slots in a 600 high viewport leave the third entirely below it.
			expect(len(raw) == 2 && len(vis) == 2, "two visible raw media rectangles")
			if len(raw) == 2 && len(vis) == 2 {
				for i in 0 ..< 2 {
					expect(raw[i].id == elements[i].id, "raw media follows document order")
					// Block anchors fill the 800 wide wrap width of the layout viewport.
					expect(raw[i].rect.w == 800, "raw media width")
				}
				expect(raw[0].rect.h == 420 && raw[1].rect.h == 420, "raw media heights")
				expect(raw[0].rect.y > 0, "text above the first anchor")
				expect(raw[0].rect.y + raw[0].rect.h <= raw[1].rect.y, "first and second anchors do not overlap")
				first, first_vis := find_media(vis, raw[0].id)
				expect(first_vis && first.rect == raw[0].rect, "first anchor fully visible")
				second, second_vis := find_media(vis, raw[1].id)
				expect(second_vis && second.rect.h < raw[1].rect.h && second.rect.y + second.rect.h == 600, "second anchor clipped to viewport")
				_, third_vis := find_media(vis, elements[2].id)
				expect(!third_vis, "offscreen third anchor suppressed")
				for m in vis {
					expect(m.rect.y + m.rect.h <= 600 && m.rect.x >= 0, "visible media stays inside the viewport")
				}
				rendered := 0
				for m in vis {
					slot, has := find_media(raw, m.id)
					expect(has, "visible id has a raw slot")
					idx := -1
					for el, i in elements {
						if el.id == m.id {
							idx = i
						}
					}
					expect(idx >= 0, "visible id joins a reported key")
					if !has || idx < 0 {
						continue
					}
					for scale in 1 ..= 2 {
						res, err := render_key(&reg, h, 1, keys[idx], u32(slot.rect.w) * u32(scale), u32(slot.rect.h) * u32(scale))
						expect(err == .None && res.tag == .Pdf, "visible render")
						if err == .None && res.tag == .Pdf && idx == 0 {
							check_page_one(res.pdf.bitmap, "placed page one")
						}
						if err == .None && res.tag == .Pdf && idx == 1 {
							expect(res.pdf.bitmap.width == u32(slot.rect.w) * u32(scale) && res.pdf.bitmap.height == u32(slot.rect.h) * u32(scale) / 2, "placed crop dimensions")
							expect_px(res.pdf.bitmap, 0.25, 0.5, WHITE, "placed crop left")
							expect_px(res.pdf.bitmap, 0.75, 0.5, YELLOW, "placed crop right")
						}
						eh.result_destroy(&res)
					}
					rendered += 1
				}
				expect(rendered >= 1 && rendered <= 2, "only visible anchors rendered")
			}
		}
		delete(raw, context.allocator)
		delete(vis, context.allocator)
		if failures == before {
			fmt.println("placement ok")
		}
	}

	// The frame above belongs to revision 1 and cannot dispatch after replacement.
	expect(eh.report(&reg, h, 2, keys[:]) == .None, "advance revision")
	prior_renders := renders
	obsolete, obsolete_err := render_key(&reg, h, 1, keys[0], 600, 420)
	expect(obsolete_err == .Stale && obsolete.tag == .Empty && renders == prior_renders, "obsolete frame rejected before rendering")
	eh.result_destroy(&obsolete)

	// Source failures through the same host path, in a second host and revision.
	h2, oerr2 := eh.open(&reg)
	expect(oerr2 == .None, "second open")
	bad := [3]eh.Key {
		{90, "pdf-page", "missing.pdf#page=1"},
		{91, "pdf-page", "corrupt.pdf#page=1"},
		{92, "pdf-page", "pages.pdf#page=9"},
	}
	expect(eh.report(&reg, h2, 1, bad[:]) == .None, "report bad keys")
	{
		before := failures
		res, err := render_key(&reg, h2, 1, bad[0], 200, 300)
		expect(err == .Unavailable && res.tag == .Placeholder && res.reason == .Unavailable, "missing file is unavailable")
		eh.result_destroy(&res)
		if failures == before {
			fmt.println("unavailable ok")
		}
	}
	{
		before := failures
		res, err := render_key(&reg, h2, 1, bad[1], 200, 300)
		expect(err == .Invalid_Source && res.tag == .Placeholder && res.reason == .Invalid_Source, "corrupt file is an invalid source")
		eh.result_destroy(&res)
		res2, err2 := render_key(&reg, h2, 1, bad[2], 200, 300)
		expect(err2 == .Out_Of_Range && res2.tag == .Placeholder && res2.reason == .Out_Of_Range, "page past the end")
		eh.result_destroy(&res2)
		if failures == before {
			fmt.println("invalid_source ok")
		}
	}

	// Reuse the same mounted book for both local indices. Sample the
	// asymmetric upper-right quadrant of each real PDF page.
	{
		before := failures
		book := [1]eh.Key{{93, "pdf-book", "pages.pdf#pages=2-3&crop=0.5,0,1,0.5"}}
		expect(eh.report(&reg, h2, 2, book[:]) == .None, "report cropped book")
		for scale in 1 ..= 2 {
			w, hgt := u32(600*scale), u32(480*scale)
			for local in 0 ..< u64(2) {
				res, err := render_key(&reg, h2, 2, book[0], w, hgt, local)
				defer eh.result_destroy(&res)
				expect(err == .None && res.tag == .Pdf, "book crop render")
				if err != .None || res.tag != .Pdf {continue}
				expect(res.pdf.index == local+1 && res.pdf.cropped, "book crop page")
				expect(res.pdf.crop == page.Px_Rect{w/2, 0, w, hgt/2}, "book crop rectangle")
				expect(res.pdf.bitmap.width == w/2 && res.pdf.bitmap.height == hgt/2, "book crop dimensions")
				if local == 0 {
					expect_px(res.pdf.bitmap, 0.5, 0.5, YELLOW, "cropped second page")
				} else {
					expect_px(res.pdf.bitmap, 0.2, 0.1, MAGENTA, "cropped third page strip")
					expect_px(res.pdf.bitmap, 0.2, 0.8, WHITE, "cropped third page body")
				}
			}
		}
		if failures == before {
			fmt.println("real_pdf cropped book ok")
		}
	}

	expect(eh.report(&reg, h, 2, nil) == .None, "empty replacement")
	expect(eh.release(&reg, h) == .None, "release first host")
	expect(eh.release(&reg, h2) == .None, "release second host")
	expect(eh.destroy(&reg) == .None, "destroy")
	expect(acquires > 0 && acquires == drops, "every successful lease has exactly one drop")
	expect(renders > 0, "the provider rendered")
}

main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)
	run()
	free_all(context.temp_allocator)
	leaks := len(track.allocation_map)
	bad := len(track.bad_free_array)
	mem.tracking_allocator_destroy(&track)
	if native_live == 0 {
		fmt.println("native handles balanced")
	} else {
		failures += 1
		fmt.eprintfln("host_integration: native handles unbalanced: %d", native_live)
	}
	if failures == 0 {
		fmt.println("host_integration: ok")
	}
	fmt.printfln("host_integration: leaks=%d bad_frees=%d", leaks, bad)
	if failures != 0 || leaks != 0 || bad != 0 {
		os.exit(1)
	}
}
