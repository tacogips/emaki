#+build darwin
package scan_reader_tests

// External tests of odin/scan_reader. Only the public package, page_images, page and the
// production page-step decision are imported. Every fixture is generated here, offline and
// independently of the production sort and OCR parser, under SCAN_READER_TMP.
//
// Run by tests/scan_reader/check.py with one test thread, because the descriptor counters and
// the enumeration fault are process globals of the package under test.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "emaki:page"
import pi "emaki:page_images"
import fx "emaki:page_images/fixtures"
import scans "emaki:scan_reader"
import dec "emaki:workspace_host/decision"

// ---------------------------------------------------------------------------
// Fixture environment

Env :: struct {
	dir:   string,
	files: [dynamic]string,
	dirs:  [dynamic]string,
}

@(private)
env_counter: int

env_make :: proc(name: string) -> ^Env {
	base := fx.env("SCAN_READER_TMP")
	if len(base) == 0 {
		base = "/tmp"
	}
	n := sync.atomic_add(&env_counter, 1)
	e := new(Env)
	e.dir = fmt.aprintf("%s/sr-%s-%d", base, name, n)
	fx.make_dir(e.dir)
	append(&e.dirs, strings.clone(e.dir))
	return e
}

env_free :: proc(e: ^Env) {
	#reverse for p in e.files {
		fx.remove_file(p)
		delete(p)
	}
	#reverse for d in e.dirs {
		fx.remove_dir(d)
		delete(d)
	}
	delete(e.files)
	delete(e.dirs)
	delete(e.dir)
	free(e)
}

path_in :: proc(e: ^Env, rel: string) -> string {
	return fmt.aprintf("%s/%s", e.dir, rel)
}

add_file :: proc(e: ^Env, rel: string, data: []u8) -> bool {
	p := path_in(e, rel)
	append(&e.files, p)
	return fx.write_file(p, data)
}

add_text :: proc(e: ^Env, rel, text: string) -> bool {
	return add_file(e, rel, transmute([]u8)text)
}

add_dir :: proc(e: ^Env, rel: string) -> bool {
	p := path_in(e, rel)
	append(&e.dirs, p)
	return fx.make_dir(p)
}

add_fifo :: proc(e: ^Env, rel: string) -> bool {
	p := path_in(e, rel)
	append(&e.files, p)
	return fx.make_fifo(p)
}

add_symlink :: proc(e: ^Env, target, rel: string) -> bool {
	p := path_in(e, rel)
	append(&e.files, p)
	return fx.make_symlink(target, p)
}

// ---------------------------------------------------------------------------
// Warning log

Entry :: struct {
	kind:   scans.Warning_Kind,
	path:   string,
	page:   int,
	reason: string,
}

Log :: struct {
	items: [dynamic]Entry,
}

log_emit :: proc(user: rawptr, w: scans.Warning) {
	l := (^Log)(user)
	append(&l.items, Entry{kind = w.kind, path = strings.clone(w.path), page = w.page, reason = strings.clone(w.reason)})
}

log_free :: proc(l: ^Log) {
	for it in l.items {
		delete(it.path)
		delete(it.reason)
	}
	delete(l.items)
}

sink_of :: proc(l: ^Log) -> scans.Sink {
	return {user = l, emit = log_emit}
}

count_kind :: proc(l: ^Log, kind: scans.Warning_Kind) -> int {
	n := 0
	for it in l.items {
		if it.kind == kind {
			n += 1
		}
	}
	return n
}

// ---------------------------------------------------------------------------
// Images

Format :: enum {
	PNG,
	JPEG,
	WEBP,
}

Image :: struct {
	name: string,
	w, h: int,
	rgb:  [3]u8,
	format: Format,
}

image_bytes :: proc(im: Image) -> []u8 {
	switch im.format {
	case .PNG:
		return fx.png_solid(im.w, im.h, im.rgb.x, im.rgb.y, im.rgb.z, 255)
	case .JPEG:
		return fx.jpeg_solid(im.w, im.h, im.rgb.x, im.rgb.y, im.rgb.z)
	case .WEBP:
		return fx.webp_solid(im.w, im.h, im.rgb.x, im.rgb.y, im.rgb.z)
	}
	return nil
}

add_image :: proc(e: ^Env, im: Image) -> bool {
	data := image_bytes(im)
	defer delete(data)
	return add_file(e, im.name, data)
}

// The center pixel of a page rendered at its own size.
center_pixel :: proc(src: page.Page_Source, index: u32, w, h: int) -> (px: [4]u8, ok: bool) {
	bm, rerr, res := page.page_source_render(src, index, u32(w), u32(h), nil)
	defer page.bitmap_destroy(&bm)
	if rerr.kind != .None || res != .None || len(bm.pixels) != w * h * 4 {
		return {}, false
	}
	at := 4 * ((h / 2) * w + w / 2)
	return {bm.pixels[at], bm.pixels[at + 1], bm.pixels[at + 2], bm.pixels[at + 3]}, true
}

near :: proc(px: [4]u8, rgb: [3]u8, tolerance: int) -> bool {
	if px[3] != 255 {
		return false
	}
	for i in 0 ..< 3 {
		if abs(int(px[i]) - int(rgb[i])) > tolerance {
			return false
		}
	}
	return true
}

layer_text :: proc(src: page.Page_Source, index: u32) -> (text: string, present: bool, blocks: int) {
	lease, has, res := page.page_source_text_layer(src, index)
	defer page.text_layer_lease_release(&lease)
	if res != .None || !has {
		return "", false, 0
	}
	if len(lease.layer.blocks) > 0 {
		text = fmt.tprintf("%s", lease.layer.blocks[0].text)
	}
	return text, true, len(lease.layer.blocks)
}

// The JSON is concatenated so that its literal braces never pass through a format string.
// text must not need JSON escaping.
sidecar_json :: proc(w, h: int, text: string) -> string {
	parts := [?]string {
		`{"version":1,"page_width":`, fmt.tprintf("%d", w),
		`,"page_height":`, fmt.tprintf("%d", h),
		`,"blocks":[{"text":"`, text,
		`","words":[{"text":"`, text,
		`","rect":[0.1,0.1,0.5,0.2]}]}]}`,
	}
	return strings.concatenate(parts[:], context.temp_allocator)
}

EMPTY_LAYER :: `{"version":1,"page_width":12,"page_height":16,"blocks":[]}`

balanced :: proc(t: ^testing.T, before: scans.Counters, loc := #caller_location) {
	after := scans.test_counters()
	testing.expectf(t, after.fd_opened - before.fd_opened == after.fd_closed - before.fd_closed, "descriptors opened %d closed %d", after.fd_opened - before.fd_opened, after.fd_closed - before.fd_closed, loc = loc)
	testing.expectf(t, after.dir_opened - before.dir_opened == after.dir_closed - before.dir_closed, "directories opened %d closed %d", after.dir_opened - before.dir_opened, after.dir_closed - before.dir_closed, loc = loc)
}

// ---------------------------------------------------------------------------
// Order, filters and pixels

// Independent expectations: reverse creation order must still give the byte order
// 10.JPG, 2.png, A.b.JpEg, a.WEBP. Names that only look like images are excluded.
@(test)
test_order_filters_and_pixels :: proc(t: ^testing.T) {
	e := env_make("order")
	defer env_free(e)
	want := [4]Image {
		{"10.JPG", 12, 16, {255, 255, 0}, .JPEG},
		{"2.png", 14, 18, {255, 0, 0}, .PNG},
		{"A.b.JpEg", 12, 16, {0, 255, 0}, .JPEG},
		{"a.WEBP", 12, 16, {0, 0, 255}, .WEBP},
	}
	for i := 3; i >= 0; i -= 1 {
		if !testing.expect(t, add_image(e, want[i])) {return}
	}
	decoy := fx.png_solid(12, 16, 9, 9, 9, 255)
	defer delete(decoy)
	testing.expect(t, add_file(e, ".png", decoy))
	testing.expect(t, add_file(e, "dotted.png.", decoy))
	testing.expect(t, add_file(e, "noext", decoy))
	testing.expect(t, add_file(e, "image.png.bak", decoy))
	testing.expect(t, add_file(e, "page.pngx", decoy))
	testing.expect(t, add_text(e, "notes.txt", "text"))
	testing.expect(t, add_dir(e, "folder.png"))
	testing.expect(t, add_file(e, "folder.png/inside.png", decoy))
	testing.expect(t, add_dir(e, "nested"))
	testing.expect(t, add_file(e, "nested/deep.png", decoy))
	testing.expect(t, add_fifo(e, "pipe.png"))
	link := path_in(e, "10.JPG")
	defer delete(link)
	testing.expect(t, add_symlink(e, link, "link.png"))

	before := scans.test_counters()
	log: Log
	defer log_free(&log)
	src, err := scans.open(e.dir, sink_of(&log))
	defer scans.error_destroy(&err)
	if !testing.expect_value(t, err.status, scans.Status.None) {return}
	defer scans.close(&src)
	testing.expect_value(t, src.count, u32(4))
	testing.expect_value(t, len(log.items), 0)
	ps := scans.source(src)
	testing.expect_value(t, page.page_source_page_count(ps), u32(4))
	for im, i in want {
		meta, present := page.page_source_page_meta(ps, u32(i))
		testing.expectf(t, present, "page %d absent", i)
		testing.expect_value(t, [2]f32{meta.width, meta.height}, [2]f32{f32(im.w), f32(im.h)})
		testing.expect(t, !meta.kind.has_ocr)
		px, ok := center_pixel(ps, u32(i), im.w, im.h)
		tolerance := 0 if im.format == .PNG else 12
		testing.expectf(t, ok && near(px, im.rgb, tolerance), "page %d %s pixel %v want %v", i, im.name, px, im.rgb)
	}
	_, beyond := page.page_source_page_meta(ps, 4)
	testing.expect(t, !beyond)
	testing.expect_value(t, page.page_source_id(ps) != 0, true)
	balanced(t, before)

	// The same directory with a trailing separator opens the same ordered source.
	slash := fmt.aprintf("%s/", e.dir)
	defer delete(slash)
	src2, err2 := scans.open(slash, {})
	defer scans.error_destroy(&err2)
	if testing.expect_value(t, err2.status, scans.Status.None) {
		testing.expect_value(t, src2.count, u32(4))
		scans.close(&src2)
	}
}

// A source owns copies of every image and layer. Removing the directory afterwards
// changes nothing that the pages render or report.
@(test)
test_source_survives_directory_changes :: proc(t: ^testing.T) {
	e := env_make("retain")
	defer env_free(e)
	red := Image{"r.png", 12, 16, {255, 0, 0}, .PNG}
	testing.expect(t, add_image(e, red))
	testing.expect(t, add_text(e, "r.ocr.json", sidecar_json(12, 16, "kept")))
	src, err := scans.open(e.dir, {})
	defer scans.error_destroy(&err)
	if !testing.expect_value(t, err.status, scans.Status.None) {return}
	defer scans.close(&src)
	// Replace the image and layer on disk with different content, then delete them.
	other := fx.png_solid(12, 16, 0, 0, 255, 255)
	defer delete(other)
	p := path_in(e, "r.png")
	defer delete(p)
	testing.expect(t, fx.write_file(p, other))
	testing.expect(t, add_text(e, "r.ocr.json", sidecar_json(12, 16, "changed")))
	ps := scans.source(src)
	px, ok := center_pixel(ps, 0, 12, 16)
	testing.expect(t, ok && near(px, red.rgb, 0))
	text, present, blocks := layer_text(ps, 0)
	testing.expect(t, present && text == "kept" && blocks == 1)
}

// ---------------------------------------------------------------------------
// OCR layers and warnings

// The generated sidecar is exactly the intended JSON, and the production parser and reader
// both accept it.
@(test)
test_sidecar_fixture_bytes_attach :: proc(t: ^testing.T) {
	data := sidecar_json(12, 16, "one")
	testing.expect_value(t, data, `{"version":1,"page_width":12,"page_height":16,"blocks":[{"text":"one","words":[{"text":"one","rect":[0.1,0.1,0.5,0.2]}]}]}`)

	doc, perr := pi.parse_ocr_sidecar(data)
	defer pi.ocr_destroy(&doc)
	if !testing.expect_value(t, perr.status, pi.Status.None) {return}
	testing.expect_value(t, doc.view.page_width, u32(12))
	testing.expect_value(t, doc.view.page_height, u32(16))
	if !testing.expect_value(t, len(doc.view.blocks), 1) {return}
	testing.expect_value(t, doc.view.blocks[0].text, "one")
	testing.expect_value(t, len(doc.view.blocks[0].words), 1)

	e := env_make("bytes")
	defer env_free(e)
	if !testing.expect(t, add_image(e, {"a.png", 12, 16, {1, 2, 3}, .PNG})) {return}
	testing.expect(t, add_text(e, "a.ocr.json", data))
	log: Log
	defer log_free(&log)
	src, err := scans.open(e.dir, sink_of(&log))
	defer scans.error_destroy(&err)
	if !testing.expect_value(t, err.status, scans.Status.None) {return}
	defer scans.close(&src)
	text, present, blocks := layer_text(scans.source(src), 0)
	testing.expect(t, present && text == "one" && blocks == 1)
	testing.expect_value(t, len(log.items), 0)
}

@(test)
test_partial_ocr_warnings_and_stems :: proc(t: ^testing.T) {
	e := env_make("ocr")
	defer env_free(e)
	names := [?]string{"e.png", "f.png", "p1.png", "p2.png", "p3.png", "p4.png", "s.jpg", "s.png"}
	for name in names {
		im := Image{name, 12, 16, {10, 20, 30}, .JPEG if strings.has_suffix(name, ".jpg") else .PNG}
		if !testing.expect(t, add_image(e, im)) {return}
	}
	testing.expect(t, add_text(e, "e.ocr.json", EMPTY_LAYER))
	testing.expect(t, add_fifo(e, "f.ocr.json"))
	testing.expect(t, add_text(e, "p1.ocr.json", sidecar_json(12, 16, "one")))
	testing.expect(t, add_text(e, "p2.ocr.json", `{"version":1,`))
	testing.expect(t, add_dir(e, "p3.ocr.json"))
	testing.expect(t, add_text(e, "p4.ocr.json", sidecar_json(99, 99, "wrong size")))
	testing.expect(t, add_text(e, "s.ocr.json", sidecar_json(12, 16, "shared")))
	// Decoys: other stems and spellings never attach.
	testing.expect(t, add_text(e, "p1.png.ocr.json", sidecar_json(12, 16, "decoy")))
	// A case-only variant would be the same file on a case-insensitive volume, so the decoy
	// differs by a byte instead.
	testing.expect(t, add_text(e, "p.ocr.json", sidecar_json(12, 16, "decoy")))

	before := scans.test_counters()
	log: Log
	defer log_free(&log)
	src, err := scans.open(e.dir, sink_of(&log))
	defer scans.error_destroy(&err)
	if !testing.expect_value(t, err.status, scans.Status.None) {return}
	defer scans.close(&src)
	testing.expect_value(t, src.count, u32(8))
	ps := scans.source(src)
	// Expected layer presence in sorted order: e f p1 p2 p3 p4 s.jpg s.png
	present_want := [8]bool{true, false, true, false, false, false, true, true}
	text_want := [8]string{"", "", "one", "", "", "", "shared", "shared"}
	for i in 0 ..< 8 {
		meta, _ := page.page_source_page_meta(ps, u32(i))
		testing.expectf(t, meta.kind.has_ocr == present_want[i], "page %d has_ocr %v", i, meta.kind.has_ocr)
		text, present, blocks := layer_text(ps, u32(i))
		testing.expectf(t, present == present_want[i], "page %d layer present %v", i, present)
		if present && i != 0 {
			testing.expectf(t, text == text_want[i] && blocks == 1, "page %d text %q", i, text)
		}
		if i == 0 {
			testing.expect(t, present && blocks == 0) // a valid empty layer is not an absent one
		}
	}
	// One warning per bad sidecar, with its path, kind and the first page that reported it.
	testing.expect_value(t, len(log.items), 4)
	testing.expect_value(t, count_kind(&log, .Ocr_Malformed), 1)
	testing.expect_value(t, count_kind(&log, .Ocr_Unreadable), 2)
	testing.expect_value(t, count_kind(&log, .Ocr_Rejected), 1)
	for it in log.items {
		testing.expect(t, strings.has_suffix(it.path, ".ocr.json"))
		testing.expect(t, len(it.reason) > 0)
		switch it.kind {
		case .Ocr_Malformed:
			testing.expect(t, strings.has_suffix(it.path, "/p2.ocr.json") && it.page == 3)
		case .Ocr_Rejected:
			testing.expect(t, strings.has_suffix(it.path, "/p4.ocr.json") && it.page == 5)
		case .Ocr_Unreadable:
			testing.expect(t, (strings.has_suffix(it.path, "/f.ocr.json") && it.page == 1) || (strings.has_suffix(it.path, "/p3.ocr.json") && it.page == 4))
		case .Ocr_Oversized:
			testing.expect(t, false)
		}
	}
	// Reading and navigating again never warns again.
	for _ in 0 ..< 3 {
		for i in 0 ..< 8 {
			_, _, _ = layer_text(ps, u32(i))
			_, _ = page.page_source_page_meta(ps, u32(i))
		}
	}
	testing.expect_value(t, len(log.items), 4)
	balanced(t, before)
}

// The sidecar boundary: exactly 16 MiB is read through EOF and reported as malformed data,
// one byte more is reported as oversized. Both are real bounded reads of real files.
@(test)
test_sidecar_read_limit :: proc(t: ^testing.T) {
	e := env_make("limit")
	defer env_free(e)
	testing.expect(t, add_image(e, {"a.png", 12, 16, {1, 2, 3}, .PNG}))
	testing.expect(t, add_image(e, {"b.png", 12, 16, {1, 2, 3}, .PNG}))
	exact := make([]u8, scans.MAX_JSON_BYTES)
	defer delete(exact)
	for &b in exact {b = ' '}
	testing.expect(t, add_file(e, "a.ocr.json", exact))
	over := make([]u8, scans.MAX_JSON_BYTES + 1)
	defer delete(over)
	for &b in over {b = ' '}
	testing.expect(t, add_file(e, "b.ocr.json", over))
	log: Log
	defer log_free(&log)
	src, err := scans.open(e.dir, sink_of(&log))
	defer scans.error_destroy(&err)
	if !testing.expect_value(t, err.status, scans.Status.None) {return}
	defer scans.close(&src)
	testing.expect_value(t, len(log.items), 2)
	testing.expect_value(t, count_kind(&log, .Ocr_Malformed), 1)
	testing.expect_value(t, count_kind(&log, .Ocr_Oversized), 1)
	for it in log.items {
		if it.kind == .Ocr_Oversized {
			testing.expect(t, strings.has_suffix(it.path, "/b.ocr.json"))
		} else {
			testing.expect(t, strings.has_suffix(it.path, "/a.ocr.json"))
		}
	}
	ps := scans.source(src)
	for i in 0 ..< 2 {
		meta, _ := page.page_source_page_meta(ps, u32(i))
		testing.expect(t, !meta.kind.has_ocr)
	}
}

@(test)
test_invalid_utf8_sidecar_is_malformed :: proc(t: ^testing.T) {
	e := env_make("utf8")
	defer env_free(e)
	testing.expect(t, add_image(e, {"猫 の ページ.png", 12, 16, {5, 5, 5}, .PNG}))
	bad := []u8{'{', 0xff, '}'}
	testing.expect(t, add_file(e, "猫 の ページ.ocr.json", bad))
	log: Log
	defer log_free(&log)
	src, err := scans.open(e.dir, sink_of(&log))
	defer scans.error_destroy(&err)
	if !testing.expect_value(t, err.status, scans.Status.None) {return}
	defer scans.close(&src)
	testing.expect_value(t, src.count, u32(1))
	testing.expect_value(t, count_kind(&log, .Ocr_Malformed), 1)
	if len(log.items) == 1 {
		testing.expect(t, strings.has_suffix(log.items[0].path, "猫 の ページ.ocr.json"))
	}
}

// ---------------------------------------------------------------------------
// Failures

@(test)
test_open_failures :: proc(t: ^testing.T) {
	e := env_make("fail")
	defer env_free(e)
	before := scans.test_counters()

	missing := path_in(e, "absent")
	defer delete(missing)
	_, err := scans.open(missing, {})
	testing.expect_value(t, err.status, scans.Status.Missing)
	testing.expect_value(t, err.path, missing)
	scans.error_destroy(&err)

	testing.expect(t, add_text(e, "plain.txt", "file"))
	file := path_in(e, "plain.txt")
	defer delete(file)
	_, err = scans.open(file, {})
	testing.expect_value(t, err.status, scans.Status.Not_Directory)
	scans.error_destroy(&err)

	// Only non-images and nonregular entries: empty.
	testing.expect(t, add_dir(e, "only.png"))
	testing.expect(t, add_fifo(e, "pipe.jpg"))
	_, err = scans.open(e.dir, {})
	testing.expect_value(t, err.status, scans.Status.Empty)
	scans.error_destroy(&err)

	_, err = scans.open("", {})
	testing.expect_value(t, err.status, scans.Status.Invalid_Directory)
	scans.error_destroy(&err)
	_, err = scans.open("a\x00b", {})
	testing.expect_value(t, err.status, scans.Status.Invalid_Directory)
	scans.error_destroy(&err)

	// Arithmetic-only: a real path this long cannot be created on Darwin.
	long := strings.repeat("x", 4097)
	defer delete(long)
	_, err = scans.open(long, {})
	testing.expect_value(t, err.status, scans.Status.Path_Too_Long)
	scans.error_destroy(&err)

	// A corrupt middle image fails the whole open with its sorted index and publishes nothing.
	good := Image{"a.png", 12, 16, {1, 1, 1}, .PNG}
	testing.expect(t, add_image(e, good))
	testing.expect(t, add_text(e, "b.png", "this is not an image"))
	testing.expect(t, add_image(e, {"c.png", 12, 16, {1, 1, 1}, .PNG}))
	src, err2 := scans.open(e.dir, {})
	testing.expect_value(t, err2.status, scans.Status.Image)
	testing.expect_value(t, err2.index, 1)
	testing.expect(t, strings.has_suffix(err2.path, "/b.png"))
	testing.expect_value(t, err2.image.status, pi.Status.Invalid_Image)
	testing.expect(t, scans.source(src).table == nil)
	scans.error_destroy(&err2)

	// Not covered: an image that vanishes between enumeration and read. It would need a
	// race or an injected fault, and surfaces as a page_images IO status with its index.
	balanced(t, before)
}

@(test)
test_enumeration_failure_is_not_published :: proc(t: ^testing.T) {
	e := env_make("enum")
	defer env_free(e)
	for name in ([?]string{"a.png", "b.png", "c.png"}) {
		testing.expect(t, add_image(e, {name, 12, 16, {7, 7, 7}, .PNG}))
	}
	before := scans.test_counters()
	scans.test_fail_readdir_at(3)
	src, err := scans.open(e.dir, {})
	scans.test_fail_readdir_at(0)
	testing.expect_value(t, err.status, scans.Status.Enumeration)
	testing.expect(t, scans.source(src).table == nil)
	scans.error_destroy(&err)
	balanced(t, before)
	// With the injection removed the same directory opens normally. The fault is injected,
	// so this is evidence of cleanup and recovery, not of a native readdir failure.
	ok_src, err2 := scans.open(e.dir, {})
	defer scans.error_destroy(&err2)
	if testing.expect_value(t, err2.status, scans.Status.None) {
		testing.expect_value(t, ok_src.count, u32(3))
		scans.close(&ok_src)
	}
}

@(test)
test_repeated_open_close_releases_everything :: proc(t: ^testing.T) {
	e := env_make("repeat")
	defer env_free(e)
	testing.expect(t, add_image(e, {"a.png", 12, 16, {7, 7, 7}, .PNG}))
	testing.expect(t, add_text(e, "a.ocr.json", sidecar_json(12, 16, "x")))
	before := scans.test_counters()
	for _ in 0 ..< 25 {
		src, err := scans.open(e.dir, {})
		testing.expect_value(t, err.status, scans.Status.None)
		scans.close(&src)
		testing.expect(t, scans.source(src).table == nil)
		scans.error_destroy(&err)
	}
	balanced(t, before)
	after := scans.test_counters()
	testing.expect_value(t, after.dir_opened - before.dir_opened, 25)
	testing.expect_value(t, after.fd_opened - before.fd_opened, 25)
}

// ---------------------------------------------------------------------------
// Allocation failure at every owned stage

Fail_Alloc :: struct {
	backing: runtime.Allocator,
	fail_at: int,
	count:   int,
	failed:  bool,
}

fail_alloc_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	s := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		s.count += 1
		if s.count == s.fail_at {
			s.failed = true
			return nil, .Out_Of_Memory
		}
	}
	return s.backing.procedure(s.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// Checks that each allocation is released once, to this allocator, at its address and size.
// free of a single object passes no size, so a zero size is accepted except for sidecar buffers.
Held :: struct {
	size:  int,
	exact: bool,
}

Size_Watch :: struct {
	backing: runtime.Allocator,
	live:    map[rawptr]Held,
	bad:     int,
	buffers: int,
}

size_watch_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	w := (^Size_Watch)(data)
	exact := loc.procedure == "read_sidecar"
	#partial switch mode {
	case .Free, .Resize, .Resize_Non_Zeroed:
		if old_memory != nil {
			held, known := w.live[old_memory]
			if !known || (held.size != old_size && (held.exact || old_size != 0)) {
				w.bad += 1
				fmt.printfln("release of %d bytes, allocated %d (known %v), from %v", old_size, held.size, known, loc)
			}
			delete_key(&w.live, old_memory)
		}
	}
	out, err := w.backing.procedure(w.backing.data, mode, size, alignment, old_memory, old_size, loc)
	if err == nil && mode != .Free && raw_data(out) != nil {
		w.live[raw_data(out)] = {size, exact}
		if exact {
			w.buffers += 1
		}
	}
	return out, err
}

// The sidecar buffer keeps its probe byte until it is released: stable, empty and oversized files.
@(test)
test_sidecar_buffers_are_released_whole :: proc(t: ^testing.T) {
	e := env_make("sizes")
	defer env_free(e)
	for name in ([?]string{"a.png", "b.png", "c.png"}) {
		testing.expect(t, add_image(e, {name, 12, 16, {7, 7, 7}, .PNG}))
	}
	testing.expect(t, add_text(e, "a.ocr.json", sidecar_json(12, 16, "alpha")))
	testing.expect(t, add_text(e, "b.ocr.json", ""))
	over := make([]u8, scans.MAX_JSON_BYTES + 1)
	defer delete(over)
	for &byte in over {byte = ' '}
	testing.expect(t, add_file(e, "c.ocr.json", over))
	w := Size_Watch {
		backing = runtime.heap_allocator(),
		live    = make(map[rawptr]Held),
	}
	defer delete(w.live)
	log: Log
	defer log_free(&log)
	allocator := runtime.Allocator{procedure = size_watch_proc, data = &w}
	src, err := scans.open(e.dir, sink_of(&log), allocator)
	if testing.expect_value(t, err.status, scans.Status.None) {
		testing.expect_value(t, count_kind(&log, .Ocr_Malformed), 1)
		testing.expect_value(t, count_kind(&log, .Ocr_Oversized), 1)
		text, present, _ := layer_text(scans.source(src), 0)
		testing.expect(t, present && text == "alpha", "the stable sidecar is attached")
	}
	scans.close(&src)
	scans.error_destroy(&err)
	testing.expect_value(t, w.buffers, 3)
	testing.expect_value(t, w.bad, 0)
	testing.expect_value(t, len(w.live), 0)
}

// The bytes that the hook writes over a sidecar between its size probe and its first read.
@(private)
rewrite: struct {
	data:  []u8,
	calls: int,
}

@(private)
rewrite_hook :: proc(path: string) {
	rewrite.calls += 1
	fx.write_file(path, rewrite.data)
}

Growth_Result :: struct {
	warnings, malformed, oversized: int,
	attached:                       bool,
	status:                         scans.Status,
	buffers, bad, live:             int,
}

// Open one page whose sidecar holds before at the size probe and after at the read.
grow_case :: proc(t: ^testing.T, before_text: string, after: []u8, interrupts := 0) -> (r: Growth_Result) {
	e := env_make("grow")
	defer env_free(e)
	testing.expect(t, add_image(e, {"a.png", 12, 16, {7, 7, 7}, .PNG}))
	testing.expect(t, add_text(e, "a.ocr.json", before_text))
	w := Size_Watch {
		backing = runtime.heap_allocator(),
		live    = make(map[rawptr]Held),
	}
	defer delete(w.live)
	log: Log
	defer log_free(&log)
	rewrite = {data = after}
	if after != nil {scans.test_after_sidecar_stat(rewrite_hook)}
	scans.test_interrupt_reads(interrupts)
	counters := scans.test_counters()
	src, err := scans.open(e.dir, sink_of(&log), runtime.Allocator{procedure = size_watch_proc, data = &w})
	scans.test_after_sidecar_stat(nil)
	testing.expect_value(t, scans.test_pending_interrupts(), 0)
	r.status = err.status
	if err.status == .None {
		_, r.attached, _ = layer_text(scans.source(src), 0)
	}
	scans.close(&src)
	scans.error_destroy(&err)
	balanced(t, counters)
	r.warnings = len(log.items)
	r.malformed = count_kind(&log, .Ocr_Malformed)
	r.oversized = count_kind(&log, .Ocr_Oversized)
	r.buffers, r.bad, r.live = w.buffers, w.bad, len(w.live)
	return
}

// n bytes: the text followed by spaces.
padded :: proc(text: string, n: int) -> []u8 {
	out := make([]u8, n)
	for &b in out {b = ' '}
	copy(out, text)
	return out
}

@(test)
test_sidecar_growth_cannot_hide_a_suffix :: proc(t: ^testing.T) {
	good := sidecar_json(12, 16, "alpha")
	after := strings.concatenate({good, " junk"})
	defer delete(after)
	r := grow_case(t, good, transmute([]u8)after)
	testing.expect_value(t, r.status, scans.Status.None)
	testing.expect_value(t, r.warnings, 1)
	testing.expect_value(t, r.malformed, 1)
	testing.expect(t, !r.attached, "a sidecar with a hidden suffix was attached")
	testing.expect_value(t, r.bad, 0)
	testing.expect_value(t, r.live, 0)
}

@(test)
test_sidecar_growth_is_read_to_the_cap :: proc(t: ^testing.T) {
	good := sidecar_json(12, 16, "alpha")
	// Valid growth, far past the first buffer.
	grown := padded(good, 64 * 1024)
	defer delete(grown)
	r := grow_case(t, good, grown)
	testing.expect(t, r.status == .None && r.attached && r.warnings == 0)
	testing.expect(t, r.buffers > 1 && r.bad == 0 && r.live == 0)
	exact := padded(good, scans.MAX_JSON_BYTES)
	defer delete(exact)
	r = grow_case(t, good, exact)
	testing.expect(t, r.status == .None && r.attached && r.warnings == 0)
	testing.expect(t, r.bad == 0 && r.live == 0)
	over := padded(good, scans.MAX_JSON_BYTES + 1)
	defer delete(over)
	r = grow_case(t, good, over)
	testing.expect(t, r.status == .None && !r.attached)
	testing.expect(t, r.warnings == 1 && r.oversized == 1 && r.bad == 0 && r.live == 0)
	// A stable file needs one buffer, also when its reads are interrupted.
	r = grow_case(t, good, nil, interrupts = 3)
	testing.expect(t, r.status == .None && r.attached && r.warnings == 0)
	testing.expect_value(t, r.buffers, 1)
	testing.expect(t, r.bad == 0 && r.live == 0)
}

// Refuse every read_sidecar allocation after the first.
Fail_Growth :: struct {
	backing: runtime.Allocator,
	buffers: int,
	refused: int,
}

fail_growth_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	f := (^Fail_Growth)(data)
	if (mode == .Alloc || mode == .Alloc_Non_Zeroed) && loc.procedure == "read_sidecar" {
		f.buffers += 1
		if f.buffers > 1 {
			f.refused += 1
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
test_sidecar_growth_refusal_unwinds :: proc(t: ^testing.T) {
	e := env_make("nogrow")
	defer env_free(e)
	testing.expect(t, add_image(e, {"a.png", 12, 16, {7, 7, 7}, .PNG}))
	good := sidecar_json(12, 16, "alpha")
	testing.expect(t, add_text(e, "a.ocr.json", good))
	grown := padded(good, 64 * 1024)
	defer delete(grown)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, runtime.heap_allocator())
	defer mem.tracking_allocator_destroy(&track)
	f := Fail_Growth{backing = mem.tracking_allocator(&track)}
	rewrite = {data = grown}
	scans.test_after_sidecar_stat(rewrite_hook)
	counters := scans.test_counters()
	src, err := scans.open(e.dir, {}, runtime.Allocator{procedure = fail_growth_proc, data = &f})
	scans.test_after_sidecar_stat(nil)
	testing.expect_value(t, f.refused, 1)
	testing.expect_value(t, err.status, scans.Status.Out_Of_Memory)
	testing.expect(t, scans.source(src).table == nil)
	scans.close(&src)
	scans.error_destroy(&err)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	balanced(t, counters)
}

// The allocator of the sidecar paths: it refuses every request while refuse is set.
Path_Guard :: struct {
	backing: runtime.Allocator,
	refuse:  bool,
	requests: int,
}

path_guard_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	g := (^Path_Guard)(data)
	if mode == .Alloc || mode == .Alloc_Non_Zeroed {
		g.requests += 1
		if g.refuse {
			return nil, .Out_Of_Memory
		}
	}
	return g.backing.procedure(g.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
test_sidecar_path_refusal_is_out_of_memory :: proc(t: ^testing.T) {
	e := env_make("nopath")
	defer env_free(e)
	testing.expect(t, add_image(e, {"page.png", 12, 16, {7, 7, 7}, .PNG}))
	testing.expect(t, add_text(e, "page.ocr.json", sidecar_json(12, 16, "alpha")))
	for refuse in ([?]bool{true, false}) {
		paths, track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&paths, runtime.heap_allocator())
		defer mem.tracking_allocator_destroy(&paths)
		mem.tracking_allocator_init(&track, runtime.heap_allocator())
		defer mem.tracking_allocator_destroy(&track)
		// lifetime: the guard outlives the override, which is cleared below.
		g := Path_Guard{backing = mem.tracking_allocator(&paths), refuse = refuse}
		scans.test_path_allocator({procedure = path_guard_proc, data = &g})
		counters := scans.test_counters()
		src, err := scans.open(e.dir, {}, mem.tracking_allocator(&track))
		scans.test_path_allocator({})
		testing.expect_value(t, g.requests, 1)
		if refuse {
			testing.expect_value(t, err.status, scans.Status.Out_Of_Memory)
			testing.expect(t, scans.source(src).table == nil)
		} else if testing.expect_value(t, err.status, scans.Status.None) {
			text, present, _ := layer_text(scans.source(src), 0)
			testing.expect(t, present && text == "alpha", "the sidecar is attached on retry")
		}
		scans.close(&src)
		scans.error_destroy(&err)
		balanced(t, counters)
		testing.expect_value(t, len(paths.allocation_map), 0)
		testing.expect_value(t, len(paths.bad_free_array), 0)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}
}

@(test)
test_allocation_failure_sweep :: proc(t: ^testing.T) {
	e := env_make("alloc")
	defer env_free(e)
	for name in ([?]string{"a.png", "b.png", "c.png"} ) {
		testing.expect(t, add_image(e, {name, 12, 16, {7, 7, 7}, .PNG}))
	}
	testing.expect(t, add_text(e, "a.ocr.json", sidecar_json(12, 16, "alpha")))
	testing.expect(t, add_text(e, "b.ocr.json", "{"))
	testing.expect(t, add_text(e, "c.ocr.json", sidecar_json(12, 16, "gamma")))
	before := scans.test_counters()
	failures := 0
	succeeded := false
	for n in 1 ..= 400 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, runtime.heap_allocator())
		fa := Fail_Alloc{backing = mem.tracking_allocator(&track), fail_at = n}
		allocator := runtime.Allocator{procedure = fail_alloc_proc, data = &fa}
		log: Log
		src, err := scans.open(e.dir, sink_of(&log), allocator)
		if fa.failed {
			failures += 1
			testing.expectf(t, err.status != .None, "allocation %d failed but open reported success", n)
			testing.expect(t, scans.source(src).table == nil)
			scans.error_destroy(&err)
		} else {
			testing.expect_value(t, err.status, scans.Status.None)
			scans.close(&src)
			scans.error_destroy(&err)
			succeeded = true
		}
		leaked := len(track.allocation_map)
		bad := len(track.bad_free_array)
		testing.expectf(t, leaked == 0 && bad == 0, "allocation %d: leaked %d bad frees %d", n, leaked, bad)
		log_free(&log)
		mem.tracking_allocator_destroy(&track)
		if succeeded {
			break
		}
	}
	testing.expect(t, succeeded)
	testing.expectf(t, failures >= 10, "only %d injected failures", failures)
	balanced(t, before)
}

// ---------------------------------------------------------------------------
// Arithmetic and navigation decisions

@(test)
test_limit_arithmetic :: proc(t: ^testing.T) {
	// Arithmetic-only evidence: real paths this long cannot be created on Darwin.
	n, ok := scans.joined_len(4000, false, 95)
	testing.expect(t, ok && n == 4096)
	_, ok = scans.joined_len(4000, false, 96)
	testing.expect(t, !ok)
	n, ok = scans.joined_len(4000, true, 96)
	testing.expect(t, ok && n == 4096)
	_, ok = scans.joined_len(max(int), false, max(int))
	testing.expect(t, !ok)
	n, ok = scans.sidecar_len(100, 5, 1)
	testing.expect(t, ok && n == 100 - 5 + 1 + 9)
	_, ok = scans.sidecar_len(4096, 5, 1)
	testing.expect(t, !ok)
	testing.expect(t, scans.admit(0, 0, 1))
	testing.expect(t, scans.admit(scans.MAX_PAGES - 1, 0, 1))
	testing.expect(t, !scans.admit(scans.MAX_PAGES, 0, 1))
	testing.expect(t, !scans.admit(-1, 0, 1))
	testing.expect(t, !scans.admit(0, 0, 0))
	testing.expect(t, scans.admit(0, 0, scans.MAX_PATH_BYTES))
	testing.expect(t, !scans.admit(0, 0, scans.MAX_PATH_BYTES + 1))
	testing.expect(t, scans.admit(0, scans.MAX_PATHS_TOTAL - 7, 7))
	testing.expect(t, !scans.admit(0, scans.MAX_PATHS_TOTAL - 7, 8))
	testing.expect(t, !scans.admit(0, max(u64), 1))
}

// page_step is the production keyboard decision of the Scans pane. The expectation is a
// plain clamp written here.
@(test)
test_page_step_vectors :: proc(t: ^testing.T) {
	for count in u32(0) ..= 4 {
		for cur in u32(0) ..= 5 {
			for next in ([2]bool{false, true}) {
				want: u32
				if count > 0 {
					c := min(cur, count - 1)
					if next {
						want = min(c + 1, count - 1)
					} else {
						want = c - 1 if c > 0 else 0
					}
				}
				testing.expectf(t, dec.page_step(cur, count, next) == want, "cur %d count %d next %v", cur, count, next)
			}
		}
	}
	testing.expect(t, dec.can_close_scans(0, 0))
	testing.expect(t, !dec.can_close_scans(1, 0))
	testing.expect(t, !dec.can_close_scans(0, 1))
}

// ---------------------------------------------------------------------------
// Lean oracle

@(test)
test_lean_oracle :: proc(t: ^testing.T) {
	path := fx.env("SCAN_READER_ORACLE")
	report := fx.env("SCAN_READER_ORACLE_REPORT")
	if !testing.expect(t, len(path) > 0, "SCAN_READER_ORACLE is required") {return}
	data, rerr := os.read_entire_file(path, context.allocator)
	if !testing.expect(t, rerr == nil, "oracle file unreadable") {return}
	defer delete(data)
	lines := strings.split(string(data), "\n", context.temp_allocator)
	seen := map[string]int{}
	defer delete(seen)
	header := ""
	failures := 0
	first := ""
	note :: proc(failures: ^int, first: ^string, row: string) {
		if failures^ == 0 {
			first^ = fmt.aprintf("%s", row)
		}
		failures^ += 1
	}
	for line in lines {
		if len(line) == 0 {
			continue
		}
		if line[0] == '#' {
			header = line
			continue
		}
		eq := strings.last_index(line, " = ")
		if eq < 0 {
			note(&failures, &first, line)
			continue
		}
		lhs, value := line[:eq], line[eq + 3:]
		space := strings.index_byte(lhs, ' ')
		if space < 0 {
			note(&failures, &first, line)
			continue
		}
		op, arg := lhs[:space], lhs[space + 1:]
		seen[op] += 1
		switch op {
		case "ext":
			if fmt.tprintf("%d", 1 if scans.is_image_name(arg) else 0) != value {
				note(&failures, &first, line)
			}
		case "stem":
			if fmt.tprintf("%d", scans.stem_len(arg)) != value {
				note(&failures, &first, line)
			}
		case "order":
			names := strings.split(arg, ",", context.temp_allocator)
			got := make([dynamic]string, context.temp_allocator)
			for n in names {
				append(&got, fmt.tprintf("%d", scans.rank(names, n)))
			}
			if strings.join(got[:], ",", context.temp_allocator) != value {
				note(&failures, &first, line)
			}
		case:
			note(&failures, &first, line)
		}
	}
	want := fmt.tprintf("# counts ext=%d stem=%d order=%d", seen["ext"], seen["stem"], seen["order"])
	if header != want {
		note(&failures, &first, header)
	}
	verdict := "ORACLE OK rows" if failures == 0 else fmt.tprintf("ORACLE MISMATCH first=%s", first)
	if len(report) > 0 {
		_ = os.write_entire_file(report, transmute([]u8)verdict)
	}
	delete(first)
	testing.expectf(t, failures == 0, "oracle mismatches %d", failures)
	testing.expect(t, seen["ext"] > 20 && seen["stem"] > 5 && seen["order"] >= 8)
}

// The production comparator orders every vector of the oracle by raw bytes.
@(test)
test_comparator_orders_raw_bytes :: proc(t: ^testing.T) {
	testing.expect(t, scans.path_less("10.JPG", "2.png"))
	testing.expect(t, scans.path_less("2.png", "A.b.JpEg"))
	testing.expect(t, scans.path_less("A.b.JpEg", "a.WEBP"))
	testing.expect(t, scans.path_less("a", "a.png"))
	testing.expect(t, !scans.path_less("a.png", "a.png"))
	testing.expect(t, scans.path_less("e.png", "é.png"))
	testing.expect_value(t, scans.rank([]string{"b", "a", "c"}, "b"), 1)
}
