package main

// External consumer of the public element_host API (headless, in-memory page source):
//
//   odin run odin/element_host/example -collection:emaki=odin -vet
//
// Supply a provider, convert Markdown into rich anchors, bind the view, report every custom
// element, render a caller-chosen visible subset through the host, release and tear down in
// dependency order. A tracking allocator proves nothing is left behind.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import dv "emaki:document_view"
import eh "emaki:element_host"
import "emaki:page"
import "emaki:rich"

failures := 0

check :: proc(ok: bool, what: string, loc := #caller_location) {
	if !ok {
		failures += 1
		fmt.eprintfln("example: FAILED %s (line %d)", what, loc.line)
	}
}

Source_State :: struct {
	acquires, drops, renders: int,
	last_src:                 [64]u8,
	last_len:                 int,
}

table: page.Page_Source_Table

src_id :: proc(state: rawptr) -> u64 {
	return 7
}

src_count :: proc(state: rawptr) -> u32 {
	return 3
}

src_meta :: proc(state: rawptr, p: u32) -> (page.Page_Meta, bool) {
	if p >= 3 {
		return {}, false
	}
	return page.Page_Meta{width = 600, height = 800, kind = page.source_kind_pdf()}, true
}

src_text :: proc(state: rawptr, p: u32, allocator: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	return {}, false, .None
}

src_regions :: proc(state: rawptr, p: u32, allocator: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error) {
	return {}, .None
}

// Each page is a flat colour keyed by its index.
src_render :: proc(state: rawptr, p, w, h: u32, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	s := cast(^Source_State)state
	s.renders += 1
	bm, res := page.bitmap_init(w, h, allocator)
	if res != .None {
		return {}, {}, res
	}
	for i in 0 ..< int(w * h) {
		bm.pixels[i * 4 + 0] = u8(40 + 60 * p)
		bm.pixels[i * 4 + 3] = 255
	}
	return bm, {}, .None
}

acquire :: proc(user: rawptr, src: string, allocator: runtime.Allocator) -> (eh.Lease, eh.Error) {
	s := cast(^Source_State)user
	s.acquires += 1
	s.last_len = copy(s.last_src[:], src)
	return eh.Lease{handle = user, source = page.Page_Source{state = user, table = &table}}, .None
}

drop :: proc(user: rawptr, handle: rawptr) {
	(cast(^Source_State)user).drops += 1
}

run :: proc() {
	table = page.Page_Source_Table {
		source_id     = src_id,
		page_count    = src_count,
		page_meta     = src_meta,
		text_layer    = src_text,
		image_regions = src_regions,
		render        = src_render,
	}
	state: Source_State
	pdf: eh.Pdf_Renderer
	check(eh.pdf_init(&pdf, eh.Provider{user = &state, acquire = acquire, drop = drop}) == .None, "pdf_init")
	defer eh.pdf_destroy(&pdf)

	reg: eh.Registry
	check(eh.init(&reg, context.allocator) == .None, "init")
	check(eh.register_pdf(&reg, &pdf) == .None, "register_pdf")

	md: eh.Markdown
	check(eh.markdown_init(&md, "intro\n![[a.pdf#page=2]]\n![[b.pdf#pages=1-3]]\n", context.allocator) == .None, "markdown")
	defer eh.markdown_destroy(&md)

	view: dv.View
	check(dv.init(&view) == .None, "view init")
	defer dv.destroy(&view)
	_, serr := dv.set_source(&view, eh.markdown_source(&md))
	check(serr == .None, "bind source")

	elements := eh.markdown_elements(&md)
	check(len(elements) == 2, "two anchors")
	keys: [2]eh.Key
	for el, i in elements {
		c := el.media.(rich.Custom)
		keys[i] = eh.Key{el.id, c.kind, c.payload}
	}

	h, oerr := eh.open(&reg)
	check(oerr == .None, "open")
	check(eh.report(&reg, h, 1, keys[:]) == .None, "report")

	// Only the first anchor is visible in this example.
	visible := [1]int{0}
	for idx in visible {
		res, rerr := eh.render_element(&reg, eh.Context{h, 1, keys[idx]}, eh.Request{width = 8, height = 8, allocator = context.allocator})
		check(rerr == .None && res.tag == .Pdf, "render")
		check(res.pdf.index == 1 && res.pdf.bitmap.pixels[0] == 100, "page two pixels")
		eh.result_destroy(&res)
	}
	// An unreported key is never admitted.
	_, uerr := eh.render_element(&reg, eh.Context{h, 1, eh.Key{99, "pdf-page", "x.pdf#page=1"}}, eh.Request{width = 8, height = 8, allocator = context.allocator})
	check(uerr == .Stale, "unreported key is stale")
	check(eh.report(&reg, h, 2, nil) == .None, "empty replacement")
	check(eh.release(&reg, h) == .None, "release")
	check(eh.destroy(&reg) == .None, "destroy")
	check(state.acquires == 1 && state.drops == 1 && state.renders == 1, "provider counts")
}

main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)
	run()
	leaks := len(track.allocation_map)
	bad := len(track.bad_free_array)
	mem.tracking_allocator_destroy(&track)
	if failures == 0 {
		fmt.println("example: ok")
	}
	fmt.printfln("example: leaks=%d bad_frees=%d", leaks, bad)
	if failures != 0 || leaks != 0 || bad != 0 {
		os.exit(1)
	}
}
