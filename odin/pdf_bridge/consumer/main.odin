#+build darwin
package main

// Public consumer for emaki:pdf_bridge. A real rich_editor panel is composed
// through the bridge's public API and encoded into real Gekko frames that are
// submitted, completed and read back. A test-only allowlisted CoreGraphics
// provider serves the real pages.pdf/corrupt.pdf fixtures. Interior probes
// are calculated independently from fixture fractions and layout slot
// geometry. Prints PDF_BRIDGE_CONSUMER_OK exactly once after every check
// and cleanup succeeds.

import "base:runtime"
import cc "core:c"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import bridge "emaki:pdf_bridge"
import eh "emaki:element_host"
import "emaki:page"
import "emaki:rich"
import re "emaki:rich_editor"
import rp "emaki:rich_paint"
import typography "emaki:typography"
import window "../../../vendor/gekko/window"
import gt "../../../vendor/gekko/gputest"
import gpu "../../../vendor/gekko/gpu"
import gtext "../../../vendor/gekko/text"
import rf "../../../vendor/gekko/gputest/frame"
import NS "core:sys/darwin/Foundation"

foreign import libc "system:System"
foreign import cf "system:CoreFoundation.framework"
foreign import cg "system:CoreGraphics.framework"

FIXTURES :: "odin/element_host/host_integration/fixtures/"
BITMAP_INFO :: u32(1 | (4 << 12))

CG_Rect :: struct {
	x, y, w, h: f64,
}

@(default_calling_convention = "c")
foreign libc {
	access :: proc(path: cstring, mode: cc.int) -> cc.int ---
}

@(default_calling_convention = "c")
foreign cf {
	CFRelease :: proc(obj: rawptr) ---
	CFURLCreateFromFileSystemRepresentation :: proc(alloc: rawptr, buffer: [^]u8, length: cc.long, is_directory: u8) -> rawptr ---
}

@(default_calling_convention = "c")
foreign cg {
	CGPDFDocumentCreateWithURL :: proc(url: rawptr) -> rawptr ---
	CGPDFDocumentRelease :: proc(doc: rawptr) ---
	CGPDFDocumentGetNumberOfPages :: proc(doc: rawptr) -> cc.size_t ---
	CGPDFDocumentGetPage :: proc(doc: rawptr, number: cc.size_t) -> rawptr ---
	CGPDFPageGetBoxRect :: proc(pg: rawptr, box: i32) -> CG_Rect ---
	CGContextDrawPDFPage :: proc(ctx: rawptr, pg: rawptr) ---
	CGColorSpaceCreateDeviceRGB :: proc() -> rawptr ---
	CGColorSpaceRelease :: proc(space: rawptr) ---
	CGBitmapContextCreate :: proc(data: rawptr, width, height, bits, bytes_per_row: cc.size_t, space: rawptr, info: u32) -> rawptr ---
	CGContextRelease :: proc(ctx: rawptr) ---
	CGContextSetRGBFillColor :: proc(ctx: rawptr, r, g, b, a: f64) ---
	CGContextFillRect :: proc(ctx: rawptr, rect: CG_Rect) ---
	CGContextScaleCTM :: proc(ctx: rawptr, sx, sy: f64) ---
	CGContextTranslateCTM :: proc(ctx: rawptr, tx, ty: f64) ---
}

Ctx :: struct {
	ok:       bool,
	checks:   int,
	fx:       gt.Fixture,
	tp:       gtext.Painter,
	painter:  rp.Painter,
	bridge:   bridge.Bridge,
	p1, p2:   ^re.Panel,
	acquires: int,
	drops:    int,
	renders:  int,
	native:   int,
}

check :: proc(c: ^Ctx, cond: bool, msg: string) {
	c.checks += 1
	if !cond {
		c.ok = false
		fmt.eprintfln("consumer FAILED: %s", msg)
	}
}

Doc :: struct {
	replaced: bool,
	alloc: runtime.Allocator,
	doc:   rawptr,
	id:    u64,
}

table: page.Page_Source_Table
ctx_global: ^Ctx
c: Ctx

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
	// The replacement resolver exposes page two in place of page one.
	index := u32(1) if (^Doc)(state).replaced && p == 0 else p
	pg := CGPDFDocumentGetPage((^Doc)(state).doc, cc.size_t(index) + 1)
	if pg == nil {
		return {}, false
	}
	box := CGPDFPageGetBoxRect(pg, 0)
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
) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	ctx_global.renders += 1
	if cancel != nil && page.cancel_token_is_cancelled(cancel^) {
		return {}, page.Render_Error{kind = .Cancelled}, .None
	}
	// The replacement resolver exposes page two in place of page one.
	index := u32(1) if (^Doc)(state).replaced && p == 0 else p
	pg := CGPDFDocumentGetPage((^Doc)(state).doc, cc.size_t(index) + 1)
	if pg == nil {
		return {}, page.Render_Error{kind = .Page_Out_Of_Range}, .None
	}
	box := CGPDFPageGetBoxRect(pg, 0)
	bm, res := page.bitmap_init(w, h, allocator)
	if res != .None {
		return {}, {}, res
	}
	space := CGColorSpaceCreateDeviceRGB()
	ctx_global.native += 1
	defer {
		CGColorSpaceRelease(space)
		ctx_global.native -= 1
	}
	gctx := CGBitmapContextCreate(raw_data(bm.pixels), cc.size_t(w), cc.size_t(h), 8, cc.size_t(w) * 4, space, BITMAP_INFO)
	if gctx == nil {
		page.bitmap_destroy(&bm)
		return {}, page.Render_Error{kind = .Backend}, .None
	}
	ctx_global.native += 1
	defer {
		CGContextRelease(gctx)
		ctx_global.native -= 1
	}
	CGContextSetRGBFillColor(gctx, 1, 1, 1, 1)
	CGContextFillRect(gctx, CG_Rect{0, 0, f64(w), f64(h)})
	CGContextScaleCTM(gctx, f64(w) / box.w, f64(h) / box.h)
	CGContextTranslateCTM(gctx, -box.x, -box.y)
	CGContextDrawPDFPage(gctx, pg)
	return bm, {}, .None
}

cg_acquire :: proc(user: rawptr, src: string, allocator: runtime.Allocator) -> (eh.Lease, eh.Error) {
	if src == "no-memory.pdf" {return {},.Out_Of_Memory}
	if len(src) == 0 || src[0] == '/' || strings.contains(src, "..") || strings.contains_rune(src, 0) {
		return {}, .Invalid_Source
	}
	path := strings.concatenate({FIXTURES, src}, context.temp_allocator)
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	if access(cpath, 0) != 0 {
		return {}, .Unavailable
	}
	url := CFURLCreateFromFileSystemRepresentation(nil, raw_data(path), cc.long(len(path)), 0)
	if url == nil {
		return {}, .Backend
	}
	ctx_global.native += 1
	doc := CGPDFDocumentCreateWithURL(url)
	CFRelease(url)
	ctx_global.native -= 1
	if doc == nil {
		return {}, .Invalid_Source
	}
	ctx_global.native += 1
	count := CGPDFDocumentGetNumberOfPages(doc)
	if count == 0 || count > cc.size_t(max(u32)) {
		CGPDFDocumentRelease(doc)
		ctx_global.native -= 1
		return {}, .Invalid_Source
	}
	state, merr := new(Doc, allocator)
	if merr != nil {
		CGPDFDocumentRelease(doc)
		ctx_global.native -= 1
		return {}, .Out_Of_Memory
	}
	state^ = Doc{activated == 2 || activated == 3, allocator, doc, fnv(src)}
	if replace_on_acquire {
		replace_on_acquire = false
		check(&c,bridge.request_source_replacement(&sources) == .None,"replacement during PDF acquisition")
		edit := re.dispatch(window_panel,{kind=.Insert,text="再 "})
		check(&c,edit.changed && edit.err == .None,"edit during PDF acquisition")
	}
	ctx_global.acquires += 1
	return eh.Lease{handle = state, source = page.Page_Source{state = state, table = &table}}, .None
}

cg_drop :: proc(user: rawptr, handle: rawptr) {
	ctx_global.drops += 1
	d := (^Doc)(handle)
	CGPDFDocumentRelease(d.doc)
	ctx_global.native -= 1
	free(d, d.alloc)
}

LOGICAL :: [2]f64{800, 2000}

make_style :: proc(c: ^Ctx) -> re.Style {
	font, fst := typography.named_font("Helvetica")
	check(c, fst == .Ok, "named_font")
	return re.Style {
		font        = typography.Text_Style_Spec{size = 16, weight = 400, line_height = 20, family = font},
		font_key    = 1,
		wrap        = true,
		cursor      = .Bar,
		foreground  = {0, 0, 0, 1},
		caret       = {0, 0, 0, 1},
		composition = {0.2, 0.2, 0.9, 1},
	}
}

make_panel :: proc(c: ^Ctx, markdown: string) -> ^re.Panel {
	style := make_style(c)
	p := new(re.Panel)
	if bridge.init_markdown(p, markdown, style, context.allocator) != .None {
		check(c, false, "init_markdown")
		free(p)
		return nil
	}
	vp := re.Viewport {
		bounds  = gpu.Rect{0, 0, LOGICAL.x, LOGICAL.y},
		clip    = gpu.Rect{0, 0, 560, LOGICAL.y},
		metrics = window.Metrics{width = LOGICAL.x, height = LOGICAL.y, scale = 1, pixel_w = 800, pixel_h = 2000, revision = 1},
		focused = true,
	}
	res := re.configure(p, vp, style)
	check(c, res.err == .None, "configure")
	return p
}

drop_panel :: proc(p: ^re.Panel) {
	_ = re.destroy(p)
	free(p)
}

encode_shot :: proc(c: ^Ctx, panel: ^re.Panel, rev: u64, scale: int) -> []u8 {
	pixels := [2]int{800 * scale, 2000 * scale}
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	capture: rf.Frame
	if st := rf.begin(&capture, &c.fx, pixels); st != .Ok {
		check(c, false, "frame begin")
		return nil
	}
	defer rf.release(&capture)
	frame, gen, _, err := bridge.encode(&c.bridge, panel, rev, &c.painter, capture.cmd, capture.pass, LOGICAL, {}, nil)
	check(c, err == .None, "bridge encode")
	if err != .None {
		return nil
	}
	token, serr := rp.submit(&c.painter, frame)
	check(c, serr == .None, "rp submit")
	if serr != .None {
		return nil
	}
	ok_st := rf.finish(&capture, true)
	complete_err := rp.complete(&c.painter, token)
	check(c, ok_st == .Ok && complete_err == .None, "finish and complete")
	if ok_st != .Ok {
		_ = re.frame_finished(panel, gen, false)
		return nil
	}
	check(c, re.frame_finished(panel, gen, true) == .None, "frame_finished")
	return read_rgba(c,&capture)
}

read_rgba :: proc(c: ^Ctx,capture: ^rf.Frame) -> []u8 {
	bytes, read := gt.take_bgra(&capture.work, context.allocator)
	check(c, read == .Ok, "take_bgra")
	if read != .Ok {
		return nil
	}
	for i := 0; i < len(bytes); i += 4 {
		bytes[i], bytes[i + 2] = bytes[i + 2], bytes[i]
	}
	return bytes
}

slots_of :: proc(c: ^Ctx, panel: ^re.Panel) -> [3]gpu.Rect {
	_ = re.layout(panel)
	view, ok := re.view(panel)
	check(c, ok, "view current")
	out: [3]gpu.Rect
	// raw_media is in document order for block anchors.
	for m, i in view.raw_media {
		if i < 3 {
			out[i] = gpu.Rect{f64(m.rect.x), f64(m.rect.y), f64(m.rect.w), f64(m.rect.h)}
		}
	}
	return out
}

// fit_rect independently applies the design fit: bitmap pixels to logical
// extents through the scale, one uniform minimum factor, centered.
fit_rect :: proc(slot: gpu.Rect, bw, bh: f64, scale: f64) -> gpu.Rect {
	x := bw / scale
	y := bh / scale
	s := min(slot.width / x, slot.height / y)
	w := x * s
	h := y * s
	return gpu.Rect{slot.x + (slot.width - w) / 2, slot.y + (slot.height - h) / 2, w, h}
}

probe :: proc(c: ^Ctx, px: []u8, pw: int, rect: gpu.Rect, fx, fy: f64, scale: int, want: [4]u8, label: string) {
	if px == nil {
		check(c, false, label)
		return
	}
	x := int((rect.x + fx * rect.width) * f64(scale))
	y := int((rect.y + fy * rect.height) * f64(scale))
	o := 4 * (y * pw + x)
	got := [4]u8{px[o], px[o + 1], px[o + 2], px[o + 3]}
	ok := true
	for i in 0 ..< 4 {
		d := int(got[i]) - int(want[i])
		if d < -4 || d > 4 {
			ok = false
		}
	}
	if !ok {
		fmt.eprintfln("probe %s at (%d,%d): got %v want %v", label, x, y, got, want)
	}
	check(c, ok, label)
}

RED :: [4]u8{255, 0, 0, 255}
BLUE :: [4]u8{0, 0, 255, 255}
WHITE :: [4]u8{255, 255, 255, 255}
GREEN :: [4]u8{0, 255, 0, 255}
YELLOW :: [4]u8{255, 255, 0, 255}
MAGENTA :: [4]u8{255, 0, 255, 255}
CYAN :: [4]u8{0, 255, 255, 255}
BG :: [4]u8{247, 247, 250, 255}

dark_count :: proc(c: ^Ctx, px: []u8, pw: int, x0, x1, y0, y1: int) -> int {
	n := 0
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			o := 4 * (y * pw + x)
			if px[o] < 90 && px[o + 1] < 90 && px[o + 2] < 90 {
				n += 1
			}
		}
	}
	return n
}

release_shot :: proc(px: []u8) {
	if px != nil {
		delete(px, context.allocator)
	}
}

element_key :: proc(c: ^Ctx, panel: ^re.Panel, index: int) -> eh.Key {
	elements := re.state(panel).content.elements
	pdf_index := -1
	for el in elements {
		custom, is_custom := el.media.(rich.Custom)
		if !is_custom {
			continue
		}
		if custom.kind != "pdf-page" && custom.kind != "pdf-book" {
			continue
		}
		pdf_index += 1
		if pdf_index == index {
			return eh.Key{id = el.id, kind = custom.kind, payload = custom.payload}
		}
	}
	check(c, false, "element key lookup")
	return {}
}

main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)

	c = {}
	c.ok = true
	ctx_global = &c
	table = page.Page_Source_Table {
		source_id     = src_id,
		page_count    = src_count,
		page_meta     = src_meta,
		text_layer    = src_text,
		image_regions = src_regions,
		render        = src_render,
	}
	if st := gt.init(&c.fx); st != .Ok {
		fmt.eprintfln("consumer failure: fixture init %v", st)
		os.exit(1)
	}
	if e := gtext.painter_init(&c.tp, gt.renderer(&c.fx)); e != .None {
		fmt.eprintfln("consumer failure: text painter %v", e)
		os.exit(1)
	}
	if e := rp.painter_init(&c.painter, gt.renderer(&c.fx), &c.tp, context.allocator); e != .None {
		fmt.eprintfln("consumer failure: rich painter %v", e)
		os.exit(1)
	}

	md1 := "Neighbor before\n![[pages.pdf#page=1]]\nbetween neighbor text\n![[pages.pdf#page=2&crop=0,0,1,0.5]]\n![[pages.pdf#pages=2-3]]\nafter neighbor\n"
	c.p1 = make_panel(&c, md1)
	provider := eh.Provider{acquire = cg_acquire, drop = cg_drop}
	check(&c, bridge.init(&c.bridge, c.p1, gt.renderer(&c.fx), provider, context.allocator, bridge.DEFAULT_LIMITS) == .None, "bridge init")
	check(&c, bridge.sync(&c.bridge, c.p1, 1) == .None, "sync rev1")
	slots := slots_of(&c, c.p1)
	book_key := element_key(&c, c.p1, 2)

	// 1x: page one, clipped crop, book page two, neighbor text, outside clip.
	shot1 := encode_shot(&c, c.p1, 1, 1)
	check(&c, c.renders == 3 && c.acquires == 3 && c.drops == 0, "1x provider counts")
	check(&c, bridge.stats(&c.bridge).uploads == 3, "1x uploads")
	fit1 := fit_rect(slots[0], slots[0].width, slots[0].height, 1)
	probe(&c, shot1, 800, fit1, 0.25, 0.25, 1, RED, "page1 red upper left")
	probe(&c, shot1, 800, fit1, 0.6, 0.75, 1, BLUE, "page1 blue lower right")
	probe(&c, shot1, 800, slots[0], 0.85, 0.5, 1, BG, "page1 outside ancestor clip")
	fitc := fit_rect(slots[1], slots[1].width, slots[1].height / 2, 1)
	probe(&c, shot1, 800, fitc, 0.25, 0.5, 1, WHITE, "crop white left")
	probe(&c, shot1, 800, fitc, 0.6, 0.5, 1, YELLOW, "crop yellow right")
	fitb := fit_rect(slots[2], slots[2].width, slots[2].height, 1)
	probe(&c, shot1, 800, fitb, 0.25, 0.75, 1, GREEN, "book page2 green")
	probe(&c, shot1, 800, fitb, 0.6, 0.25, 1, YELLOW, "book page2 yellow")
	if shot1 != nil {
		y0 := int(slots[0].y + slots[0].height)
		y1 := int(slots[1].y)
		check(&c, dark_count(&c, shot1, 800, 0, 560, y0, y1) > 20, "neighbor text between slots")
	}
	release_shot(shot1)

	// 2x: same probes at doubled pixels, fresh rasters for the new size.
	shot2 := encode_shot(&c, c.p1, 1, 2)
	check(&c, c.renders == 6, "2x re-renders at new size")
	fit1_2 := fit_rect(slots[0], slots[0].width * 2, slots[0].height * 2, 2)
	probe(&c, shot2, 1600, fit1_2, 0.25, 0.25, 2, RED, "2x page1 red")
	probe(&c, shot2, 1600, fit1_2, 0.6, 0.75, 2, BLUE, "2x page1 blue")
	fitc2 := fit_rect(slots[1], slots[1].width * 2, slots[1].height, 2)
	probe(&c, shot2, 1600, fitc2, 0.25, 0.5, 2, WHITE, "2x crop white")
	probe(&c, shot2, 1600, fitc2, 0.6, 0.5, 2, YELLOW, "2x crop yellow")
	release_shot(shot2)

	// Reuse at the same size: no new renders.
	release_shot(encode_shot(&c, c.p1, 1, 2))
	check(&c, c.renders == 6, "2x cache reuse renders nothing")
	check(&c, bridge.stats(&c.bridge).hits >= 3, "hits counted")

	// Changed book page: only the book re-renders, probes switch to page three.
	check(&c, bridge.set_page(&c.bridge, 1, book_key, 1) == .None, "set_page book 1")
	shot3 := encode_shot(&c, c.p1, 1, 2)
	check(&c, c.renders == 7, "page change renders only the book")
	probe(&c, shot3, 1600, fitb, 0.6, 0.05, 2, MAGENTA, "book page3 magenta strip")
	probe(&c, shot3, 1600, fitb, 0.1, 0.5, 2, CYAN, "book page3 cyan column")
	probe(&c, shot3, 1600, fitb, 0.6, 0.5, 2, WHITE, "book page3 white body")
	probe(&c, shot3, 1600, fit1_2, 0.25, 0.25, 2, RED, "page1 unchanged after page switch")
	release_shot(shot3)

	// Hidden: slots blank, no provider work; showing again hits the cache.
	check(&c, bridge.set_visible(&c.bridge, 1, false) == .None, "hide")
	shot4 := encode_shot(&c, c.p1, 1, 2)
	probe(&c, shot4, 1600, fit1_2, 0.25, 0.25, 2, BG, "hidden page1 blank")
	release_shot(shot4)
	check(&c, c.renders == 7, "hidden renders nothing")
	check(&c, bridge.set_visible(&c.bridge, 1, true) == .None, "show")
	shot5 := encode_shot(&c, c.p1, 1, 2)
	probe(&c, shot5, 1600, fit1_2, 0.25, 0.25, 2, RED, "shown page1 back")
	release_shot(shot5)
	check(&c, c.renders == 7, "reshow hits cache")

	// Replacement panel at a newer revision: corrupt blank, page one back.
	c.p2 = make_panel(&c, "new neighbor\n![[corrupt.pdf#page=1]]\n![[pages.pdf#page=1]]\n")
	check(&c, bridge.sync(&c.bridge, c.p2, 2) == .None, "sync replacement rev2")
	check(&c, c.drops == 3, "replacement drops old mounts")
	slots2 := slots_of(&c, c.p2)
	shot6 := encode_shot(&c, c.p2, 2, 2)
	fitp2 := fit_rect(slots2[1], slots2[1].width * 2, slots2[1].height * 2, 2)
	probe(&c, shot6, 1600, slots2[0], 0.25, 0.5, 2, BG, "corrupt slot blank")
	probe(&c, shot6, 1600, fitp2, 0.25, 0.25, 2, RED, "replacement page1 red")
	release_shot(shot6)
	check(&c, c.renders == 8, "replacement renders only the new page")
	check(&c, c.acquires == 4 && c.drops == 3, "replacement lease counts")
	{
		_, _, _, e := bridge.encode(&c.bridge, c.p1, 2, &c.painter, nil, nil, LOGICAL, {}, nil)
		check(&c, e == .Stale, "old panel rejected after switch")
	}

	// Release during flight: submit, destroy the bridge, then complete.
	{
		pool := NS.AutoreleasePool.alloc()->init()
		capture: rf.Frame
		pixels := [2]int{1600, 4000}
		check(&c, rf.begin(&capture, &c.fx, pixels) == .Ok, "flight frame begin")
		frame, gen, _, eerr := bridge.encode(&c.bridge, c.p2, 2, &c.painter, capture.cmd, capture.pass, LOGICAL, {}, nil)
		check(&c, eerr == .None, "flight encode")
		token, serr := rp.submit(&c.painter, frame)
		check(&c, serr == .None, "flight submit")
		check(&c, bridge.destroy(&c.bridge) == .None, "destroy during flight")
		check(&c, c.acquires == c.drops, "leases balanced during flight")
		check(&c, rf.finish(&capture, false) == .Ok, "flight finish")
		check(&c, rp.complete(&c.painter, token) == .None, "flight complete")
		check(&c, re.frame_finished(c.p2, gen, true) == .None, "flight frame_finished")
		rf.release(&capture)
		pool->drain()
	}
	check(&c, bridge.destroy(&c.bridge) == .None, "destroy idempotent")
	check(&c, c.native == 0, "native handles balanced")
	check(&c, c.acquires == c.drops && c.acquires > 0, "every lease dropped exactly once")

	drop_panel(c.p2)
	drop_panel(c.p1)
	exercise_window(provider,md1)
	exercise_window(provider,md1,.Exhaust)
	exercise_window(provider,"candidate text",.Late)
	exercise_window(provider,"Intro\n![[missing.pdf#page=1]]\n![[corrupt.pdf#page=1]]\n![[pages.pdf#page=1]]\n",.Resources)
	exercise_window(provider,"Intro\n![[pages.pdf#page=1]]\n![[no-memory.pdf#page=1]]\n",.Allocation)
	check(&c, rp.painter_destroy(&c.painter) == .None, "painter destroy")
	gtext.painter_destroy(&c.tp)
	check(&c, gt.destroy(&c.fx) == .Ok, "fixture destroy")
	free_all(context.temp_allocator)
	leaks := len(track.allocation_map)
	bad := len(track.bad_free_array)
	mem.tracking_allocator_destroy(&track)
	check(&c, leaks == 0 && bad == 0, "tracking allocator balance")
	if c.ok && leaks == 0 && bad == 0 {
		fmt.println("PDF_BRIDGE_CONSUMER_OK")
		return
	}
	os.exit(1)
}
