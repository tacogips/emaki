#+build darwin
package main

// Public Odin consumer of odin/pdf_embed. It uses only exported names through the emaki
// collection, from open through release, on a synthetic page source. It opens no window.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import eh "emaki:element_host"
import page "emaki:page"
import pc "emaki:pdf_cache"
import rd "emaki:pdf_reader"
import pe "emaki:pdf_embed"

Host_State :: struct {
	acquired, dropped: int,
	text_rel, text_acq: int,
	blocks:  [1]page.Text_Block,
	words:   [2]page.Word_Box,
}

state: Host_State

src_id :: proc(raw: rawptr) -> u64 {
	return 0xC0DE
}

src_count :: proc(raw: rawptr) -> u32 {
	return 2
}

src_meta :: proc(raw: rawptr, pg: u32) -> (page.Page_Meta, bool) {
	return page.Page_Meta{width = 200, height = 100}, pg < 2
}

src_release :: proc(owner: rawptr) {
	state.text_rel += 1
}

src_text :: proc(raw: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	state.text_acq += 1
	return page.Text_Layer_Lease{layer = page.Text_Layer{blocks = state.blocks[:]}, owner = &state, release = src_release}, true, .None
}

src_regions :: proc(raw: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error) {
	return {}, .None
}

src_render :: proc(raw: rawptr, pg, w, h: u32, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	bm, res := page.bitmap_init(w, h, allocator)
	for i in 0 ..< len(bm.pixels) / 4 {
		bm.pixels[i * 4 + 2] = u8(60 + 50 * pg)
		bm.pixels[i * 4 + 3] = 255
	}
	return bm, {}, res
}

table := page.Page_Source_Table{src_id, src_count, src_meta, src_text, src_regions, src_render, nil}

acquire :: proc(user: rawptr, src: string, allocator: runtime.Allocator) -> (eh.Lease, eh.Error) {
	state.acquired += 1
	return eh.Lease{handle = &state, source = page.Page_Source{state = &state, table = &table}}, .None
}

drop :: proc(user: rawptr, handle: rawptr) {
	state.dropped += 1
}

sink :: proc(s: rawptr, ev: pc.Drop) {}

fail :: proc(what: string) -> ! {
	fmt.eprintln("pdf_embed consumer failed:", what)
	os.exit(1)
}

main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	alloc := mem.tracking_allocator(&track)
	text := "Hello world. Again."
	state.words[0] = page.Word_Box{0, 5, page.Norm_Rect{3000, 3000, 4000, 3500}}
	state.words[1] = page.Word_Box{6, 11, page.Norm_Rect{5000, 3000, 6000, 3500}}
	state.blocks[0] = page.Text_Block{id = 1, text = text, words = state.words[:]}

	cache: pc.Page_Bitmap_Cache
	if pc.cache_init(&cache, pc.Cache_Config{max_entries = 16, max_bytes = 16 << 20}, nil, alloc) != .None {
		fail("cache")
	}
	reg: rd.Registry
	if rd.registry_init(&reg, &cache, rd.Drop_Sink{drop = sink}, alloc) != .None {
		fail("registry")
	}
	embeds: pe.Embeds
	if pe.init(&embeds, alloc, eh.Provider{acquire = acquire, drop = drop}, &cache, &reg) != pe.Error.None {
		fail("init")
	}
	host, herr := pe.open(&embeds)
	if herr != .None {
		fail("open")
	}
	key := eh.Key{42, "pdf-page", "doc.pdf#page=1&crop=0.25,0.25,0.75,0.75"}
	if pe.report(&embeds, host, 1, []eh.Key{key}) != .None {
		fail("report")
	}
	res := pe.resolve(&embeds, eh.Context{host, 1, key}, 0)
	if !res.ok {
		fail("resolve")
	}
	tok := res.resolved.token
	pe.set_tool(&embeds, tok, .Text_Drag)
	area := pe.Rect{0, 0, 100, 50}
	if pe.layout(&embeds, tok, area, area) != .None {
		fail("layout")
	}
	d := pe.down(&embeds, tok, 5, 5)
	if !d.consumed {
		fail("down")
	}
	u := pe.up(&embeds, tok, d.capture, 95, 45)
	sel, has := u.selection.?
	if !has {
		fail("selection")
	}
	if id, ok := sel.embed_id.?; !ok || id != 42 {
		fail("embed id")
	}
	page.selection_destroy(&sel)
	f, ferr := pe.frame_prepare(&embeds, tok, eh.Context{host, 1, key}, 1)
	if ferr != .None || !pe.frame_fresh(&embeds, &f) {
		fail("frame")
	}
	pe.frame_destroy(&f)
	if pe.release(&embeds, host) != .None {
		fail("release")
	}
	if left, perr := pe.poll(&embeds); perr != .None || left != 0 {
		fail("poll")
	}
	if pe.destroy(&embeds) != .None {
		fail("destroy")
	}
	pc.cache_shutdown(&cache)
	rd.registry_destroy(&reg)
	if state.acquired != state.dropped || state.text_acq != state.text_rel {
		fail("lease balance")
	}
	fmt.printfln("pdf_embed consumer: ok leaks=%d bad_frees=%d", len(track.allocation_map), len(track.bad_free_array))
	if len(track.allocation_map) != 0 || len(track.bad_free_array) != 0 {
		os.exit(1)
	}
}
