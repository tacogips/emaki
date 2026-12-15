#+test
#+build darwin
package main

// Consumer tests: only the public API of odin/page_images and odin/page is used, so a
// private declaration that leaked into the contract would be visible here by name.

import "core:fmt"
import "core:mem"
import "core:testing"
import pi ".."
import "../../page"
import fx "../fixtures"

@(private = "file")
tmp_dir :: proc(name: string) -> string {
	base := fx.env("PAGE_IMAGES_TMP")
	if len(base) == 0 {
		base = "/tmp"
	}
	dir := fmt.aprintf("%s/pi-consumer-%s", base, name)
	fx.make_dir(dir)
	return dir
}

@(test)
test_run_usage_and_failure :: proc(t: ^testing.T) {
	testing.expect_value(t, run(nil), 2)
	testing.expect_value(t, run([]string{"/nonexistent/pi-consumer-missing.png"}), 1)
}

@(test)
test_run_on_fixture_deck :: proc(t: ^testing.T) {
	dir := tmp_dir("deck")
	defer delete(dir)
	png := fx.png_solid(12, 16, 12, 34, 56, 255)
	jpg := fx.jpeg_solid(12, 16, 12, 34, 56)
	webp := fx.webp_solid(12, 16, 12, 34, 56)
	defer delete(png)
	defer delete(jpg)
	defer delete(webp)
	p1 := fmt.aprintf("%s/a.png", dir)
	p2 := fmt.aprintf("%s/b.jpg", dir)
	p3 := fmt.aprintf("%s/c.webp", dir)
	defer {
		fx.remove_file(p1)
		fx.remove_file(p2)
		fx.remove_file(p3)
		fx.remove_dir(dir)
		delete(p1)
		delete(p2)
		delete(p3)
	}
	testing.expect(t, fx.write_file(p1, png) && fx.write_file(p2, jpg) && fx.write_file(p3, webp))
	testing.expect_value(t, run([]string{p1, p2, p3}), 0)
}

@(test)
test_public_api_round_trip :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	mem.tracking_allocator_init(&tr, context.allocator)
	a := mem.tracking_allocator(&tr)
	defer {
		testing.expect_value(t, len(tr.allocation_map), 0)
		testing.expect_value(t, len(tr.bad_free_array), 0)
		mem.tracking_allocator_destroy(&tr)
	}
	doc, err := pi.parse_ocr_sidecar(OCR_JSON, a)
	testing.expect(t, err.status == .None && err.res == .None)
	js, serr := pi.serialize_ocr_sidecar(doc.view, a)
	testing.expect(t, serr.status == .None && serr.res == .None)
	again, aerr := pi.parse_ocr_sidecar(string(js.data), a)
	testing.expect(t, aerr.status == .None)
	testing.expect_value(t, again.view.blocks[0].text, "猫 猫")
	testing.expect_value(t, len(again.view.blocks[0].words), 2)
	lease, lerr := pi.ocr_to_text_layer(again.view, a)
	testing.expect(t, lerr.status == .None)
	testing.expect_value(t, len(lease.layer.blocks[0].words), 2)
	page.text_layer_lease_release(&lease)
	pi.ocr_destroy(&again)
	pi.json_destroy(&js)
	pi.ocr_destroy(&doc)
}

@(test)
test_zero_handles :: proc(t: ^testing.T) {
	zero: pi.Deck
	testing.expect(t, pi.deck_source(zero).table == nil)
	testing.expect_value(t, pi.deck_attach_ocr(zero, 0, pi.Ocr_View{}).status, pi.Status.Invalid_Deck)
	pi.deck_destroy(&zero)
	pi.deck_destroy(&zero)
}

@(test)
test_error_statuses_are_distinct_from_resources :: proc(t: ^testing.T) {
	_, err := pi.parse_ocr_sidecar("{")
	testing.expect_value(t, err.status, pi.Status.Schema)
	testing.expect_value(t, err.res, page.Resource_Error.None)
	_, err2 := pi.parse_ocr_sidecar("\xff")
	testing.expect_value(t, err2.status, pi.Status.Invalid_UTF8)
}
