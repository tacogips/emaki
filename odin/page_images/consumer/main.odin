package main

// A separate consumer of odin/page_images through its public API only. It opens the
// image paths given on the command line as one deck, attaches an embedded OCR result to
// page 0, and prints deterministic evidence lines that check.py verifies:
//
//   pages=<n>
//   page <i> <w>x<h> ocr=<bool>
//   render bytes=<n> first=<r>,<g>,<b>,<a>
//   search matches=<n> ranges=<s>-<e>,...
//   select text=<text>
//
// Exit status 0 on success, 1 on any failure, 2 on usage errors.

import "core:fmt"
import "core:os"
import pi ".."
import "../../page"

OCR_JSON :: `{"version":1,"page_width":12,"page_height":16,"blocks":[{"text":"猫 猫","words":[{"text":"猫","rect":[0.1,0.1,0.2,0.2]},{"text":"猫","rect":[0.3,0.1,0.4,0.2]}]}]}`

main :: proc() {
	os.exit(run(os.args[1:]))
}

run :: proc(paths: []string) -> int {
	if len(paths) == 0 {
		fmt.eprintln("usage: consumer IMAGE...")
		return 2
	}
	deck, err := pi.deck_open(paths)
	if err.status != .None || err.res != .None {
		fmt.eprintfln("open failed: %v", err)
		return 1
	}
	defer pi.deck_destroy(&deck)
	src := pi.deck_source(deck)
	count := page.page_source_page_count(src)
	fmt.printfln("pages=%d", count)
	for i in u32(0) ..< count {
		meta, _ := page.page_source_page_meta(src, i)
		fmt.printfln("page %d %dx%d ocr=%v", i, int(meta.width), int(meta.height), meta.kind.has_ocr)
	}

	doc, perr := pi.parse_ocr_sidecar(OCR_JSON)
	if perr.status != .None || perr.res != .None {
		fmt.eprintfln("parse failed: %v", perr)
		return 1
	}
	defer pi.ocr_destroy(&doc)
	if aerr := pi.deck_attach_ocr(deck, 0, doc.view); aerr.status != .None || aerr.res != .None {
		fmt.eprintfln("attach failed: %v", aerr)
		return 1
	}

	bm, rerr, res := page.page_source_render(src, 0, 24, 32, nil)
	if rerr.kind != .None || res != .None {
		fmt.eprintfln("render failed: %v %v", rerr.kind, res)
		page.render_error_destroy(&rerr)
		return 1
	}
	fmt.printfln("render bytes=%d first=%d,%d,%d,%d", len(bm.pixels), bm.pixels[0], bm.pixels[1], bm.pixels[2], bm.pixels[3])
	page.bitmap_destroy(&bm)

	matches, mres := page.find_text(src, "猫")
	if mres != .None {
		fmt.eprintfln("search failed: %v", mres)
		return 1
	}
	defer page.match_list_destroy(&matches)
	fmt.printf("search matches=%d ranges=", len(matches.items))
	for m, i in matches.items {
		if i > 0 {
			fmt.print(",")
		}
		fmt.printf("%d-%d", m.start, m.end)
	}
	fmt.println()

	lease, present, lres := page.page_source_text_layer(src, 0)
	if lres != .None || !present {
		fmt.eprintln("text layer missing")
		return 1
	}
	defer page.text_layer_lease_release(&lease)
	poly := [4]page.Norm_Pt{{900, 900}, {2100, 900}, {2100, 2100}, {900, 2100}}
	sel, ok, sres := page.select_lasso(lease.layer, nil, poly[:], page.Lasso_Ctx{})
	if !ok || sres != .None {
		fmt.eprintln("selection failed")
		return 1
	}
	defer page.selection_destroy(&sel)
	fmt.printfln("select text=%s", sel.text)
	return 0
}
