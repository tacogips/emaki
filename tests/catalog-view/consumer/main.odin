#+build darwin
package main

// Runnable external consumer of emaki:catalog_view. Built by check.py with
// -collection:emaki=odin -vet, so it uses only the published packages and no test code.
//
// It hosts one registry and one headless cache shared by a Reader and a catalog pane over the
// same Page_Source, drives the pane through the public API (viewport, keyboard, wheel, pointer,
// preparation, frame lifecycle), pumps the registry, and prints one `consumer: key=value` line
// per observation. It exits 1 on any unexpected result. It never touches Gekko directly: a GPU
// host passes its rd.Gpu to catalog_view.prepare and encodes the returned frame with
// rd.frame_encode / rd.frame_submit on its own pass (see implementation.md).

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:time"
import cv "emaki:catalog_view"
import grid "emaki:page_catalog"
import page "emaki:page"
import pi "emaki:page_images"
import pc "emaki:pdf_cache"
import rd "emaki:pdf_reader"

COUNT :: u32(40)

state: u8 // the source needs a stable address only

src_id :: proc(s: rawptr) -> u64 {
	return 0xC0FFEE
}

src_count :: proc(s: rawptr) -> u32 {
	return COUNT
}

src_meta :: proc(s: rawptr, pg: u32) -> (page.Page_Meta, bool) {
	if pg >= COUNT {
		return {}, false
	}
	return page.Page_Meta{width = 600, height = 800, kind = page.source_kind_pdf()}, true
}

src_text :: proc(s: rawptr, pg: u32, a: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	return {}, false, .None
}

src_regions :: proc(s: rawptr, pg: u32, a: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error) {
	return {}, .None
}

src_render :: proc(s: rawptr, pg, w, h: u32, c: ^page.Cancel_Token, a: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	bm, res := page.bitmap_init(w, h, a)
	if res != .None {
		return {}, {}, res
	}
	for i in 0 ..< len(bm.pixels) {
		bm.pixels[i] = u8(0x40 + pg)
	}
	return bm, {}, .None
}

table := page.Page_Source_Table {
	source_id     = src_id,
	page_count    = src_count,
	page_meta     = src_meta,
	text_layer    = src_text,
	image_regions = src_regions,
	render        = src_render,
}

fail :: proc(msg: string) -> ! {
	fmt.eprintfln("consumer: FAIL %s", msg)
	os.exit(1)
}

main :: proc() {
	if len(os.args) != 2 {fail("expected image fixture")}
	exercise(page.Page_Source{state = &state, table = &table}, false)

	deck, opened := pi.deck_open(os.args[1:])
	if opened.status != .None || opened.res != .None {fail("image deck")}
	defer pi.deck_destroy(&deck)
	ocr := `{"version":1,"page_width":12,"page_height":16,"blocks":[{"text":"猫 犬","words":[{"text":"猫","rect":[0.1,0.1,0.2,0.2]},{"text":"犬","rect":[0.6,0.1,0.7,0.2]}]}]}`
	doc, parsed := pi.parse_ocr_sidecar(ocr)
	if parsed.status != .None || parsed.res != .None {fail("OCR parse")}
	defer pi.ocr_destroy(&doc)
	attached := pi.deck_attach_ocr(deck, 0, doc.view)
	if attached.status != .None || attached.res != .None {fail("OCR attach")}
	exercise(pi.deck_source(deck), true)
	fmt.println("consumer: ok")
}

exercise :: proc(source: page.Page_Source, image: bool) {
	cache: pc.Page_Bitmap_Cache
	if pc.cache_init(&cache, pc.Cache_Config{max_entries = 64, max_bytes = 64 * 1024 * 1024}, nil) != .None {
		fail("cache_init")
	}
	reg: rd.Registry
	if rd.registry_init(&reg, &cache, {}) != .None {
		fail("registry_init")
	}

	reader: rd.Reader
	if rd.reader_init(&reader, &cache, &reg, source) != .None {
		fail("reader_init")
	}
	owner: cv.Owner
	h, err := cv.init(&owner, &reg, source)
	if err != .None {
		fail("catalog init")
	}
	pane := cv.Bounds{0, 0, 400, 300}
	target := rd.Frame_Params{logical = {400, 300}, pixels = {800, 600}, clip = {0, 0, 400, 300}}
	if cv.set_viewport(h, pane, target) != .None || cv.set_card_size(h, 120) != .None {
		fail("viewport")
	}
	if cv.key(h, .Down, true).err != .None || cv.wheel(h, grid.Point{20, 20}, -80, .Pixels, true).err != .None {
		fail("input")
	}
	press := cv.pointer_down(h, grid.Point{10, 10})
	release := cv.pointer_up(h, press.capture, grid.Point{10, 10})

	// One host pump serves the reader and the catalog.
	deadline := time.tick_now()
	for {
		f, perr := cv.prepare(h, nil)
		if perr != .None {
			fail("prepare")
		}
		if !rd.frame_abort(f) {
			fail("abort")
		}
		_, res := rd.registry_poll(&reg)
		if res != .None {
			fail("poll")
		}
		if pc.job_count(pc.cache_core(&cache)) == 0 {
			break
		}
		if time.duration_seconds(time.tick_since(deadline)) > 10 {
			fail("worker timeout")
		}
		time.sleep(time.Millisecond)
	}
	f, perr := cv.prepare(h, nil)
	if perr != .None {
		fail("final prepare")
	}
	s, _ := cv.snapshot(h)
	fmt.printfln("consumer: activated=%v page=%d", release.event.kind == .Page_Activated, release.event.page)
	fmt.printfln("consumer: cells=%d wanted=%d focus=%d scroll=%v leases=%d", len(s.cells), len(s.wanted), s.focus, s.scroll, reg.live_leases)
	if reg.live_leases == 0 {
		fail("no thumbnail was leased by the frame")
	}
	if rd.frame_submit(f, nil) != .None || !rd.frame_complete_manual(f, true) || rd.registry_retire_done(&reg) != 1 {
		fail("frame lifecycle")
	}

	if image {
		if cv.set_mode(h, .Select) != .None {fail("select mode")}
		view, serr := cv.snapshot(h)
		if serr != .None || len(view.cells) != 1 || !view.cells[0].ok {fail("image cell")}
		r := view.cells[0].rect
		w, height := r.right - r.left, r.bottom - r.top
		x0, x1 := r.left + w * 0.05, r.left + w * 0.25
		y0, y1 := r.top + height * 0.05, r.top + height * 0.25
		down := cv.pointer_down(h, {x0, y0})
		cv.pointer_move(h, down.capture, {x1, y0})
		cv.pointer_move(h, down.capture, {x1, y1})
		up := cv.pointer_up(h, down.capture, {x0, y1})
		if up.event.kind != .Lasso_Done || up.event.page != 0 {fail("image lasso")}
		sel, found, result := cv.extract(h, up.event)
		if result != .None || !found {fail("OCR extraction")}
		defer page.selection_destroy(&sel)
		// Lasso hits a single word. The public selection also includes its sentence.
		if len(sel.raw_ranges) != 1 || sel.raw_ranges[0].start != 0 || sel.raw_ranges[0].end != len("猫") {
			fail("OCR word boundary")
		}
		if len(sel.expanded_ranges) != 1 || sel.text != "猫 犬" {fail("OCR sentence")}
		fmt.printfln("consumer: image-ocr=%s", sel.text)
	}

	// A terminal failure retires exactly once and releases the image.
	retry, retry_err := cv.prepare(h, nil)
	if retry_err != .None || reg.live_leases == 0 || rd.frame_submit(retry, nil) != .None ||
	   !rd.frame_complete_manual(retry, false) || rd.frame_complete_manual(retry, true) ||
	   rd.registry_retire_done(&reg) != 1 || reg.live_leases != 0 || rd.registry_frames(&reg) != 0 {
		fail("failed frame retirement")
	}

	// Closing the catalog leaves the reader subscribed.
	if !cv.close(h) {
		fail("close")
	}
	subs, inflight, live := rd.registry_pending(&reg)
	fmt.printfln("consumer: subs=%d inflight=%d live=%d reader_subscribed=%v", subs, inflight, live, rd.reader_snapshot(&reader).subscribed)
	if subs != 1 || inflight != 0 || live != 0 {
		fail("ownership")
	}
	rd.reader_release(&reader)
	pc.cache_shutdown(&cache)
	rd.registry_destroy(&reg)
}
