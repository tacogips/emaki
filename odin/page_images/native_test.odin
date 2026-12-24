#+test
#+build darwin
package page_images

// Native decode, render, file-policy, cancellation, injection and ownership tests. Every
// fixture is a deterministic byte string written under the scratch directory; nothing
// needs a window or a GPU.

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:mem"
import "core:testing"
import codec "../../vendor/gekko/image_codec"
import "../page"
import fx "fixtures"

RGB_12_34_56 :: [3]u8{12, 34, 56}

@(private = "file")
open_paths :: proc(paths: []string, a := context.allocator) -> (Deck, Error) {
	return deck_open(paths, a)
}

@(private = "file")
px_at :: proc(bm: page.Rgba_Bitmap, x, y: int) -> [4]u8 {
	o := (y * int(bm.width) + x) * 4
	return {bm.pixels[o], bm.pixels[o + 1], bm.pixels[o + 2], bm.pixels[o + 3]}
}

@(private = "file")
three_pages :: proc(s: ^Scratch) -> [3]string {
	png := fx.png_solid(12, 16, 12, 34, 56, 255)
	jpg := fx.jpeg_solid(12, 16, 12, 34, 56)
	webp := fx.webp_solid(12, 16, 12, 34, 56)
	defer delete(png)
	defer delete(jpg)
	defer delete(webp)
	return {scratch_write(s, "page.png", png), scratch_write(s, "page.jpg", jpg), scratch_write(s, "page.webp", webp)}
}

@(test)
test_deck_search_and_selection :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr, context.allocator)
	defer end_track(t, &tr)
	s: Scratch
	scratch_init(&s, "deck")
	defer scratch_destroy(&s)
	paths := three_pages(&s)
	deck, err := deck_open(paths[:], a)
	testing.expect(t, error_is_ok(err))
	defer deck_destroy(&deck)
	src := deck_source(deck)
	testing.expect_value(t, page.page_source_page_count(src), u32(3))
	for i in u32(0) ..< 3 {
		meta, ok := page.page_source_page_meta(src, i)
		testing.expect(t, ok)
		testing.expect(t, meta.width == 12 && meta.height == 16)
		testing.expect(t, !page.source_kind_supports_text(meta.kind))
		testing.expect(t, meta.kind.tag == .Scanned_Image && !meta.kind.has_ocr)
	}
	_, ok_missing := page.page_source_page_meta(src, 3)
	testing.expect(t, !ok_missing)
	empty, eres := page.find_text(src, "猫", a)
	testing.expect_value(t, eres, page.Resource_Error.None)
	testing.expect_value(t, len(empty.items), 0)
	page.match_list_destroy(&empty)

	bm, rerr, res := page.page_source_render(src, 0, 120, 160, nil, a)
	testing.expect(t, rerr.kind == .None && res == .None)
	testing.expect_value(t, len(bm.pixels), 76800)
	testing.expect_value(t, px_at(bm, 0, 0), [4]u8{12, 34, 56, 255})
	testing.expect_value(t, px_at(bm, 119, 159), [4]u8{12, 34, 56, 255})
	page.bitmap_destroy(&bm)

	tok, tres := page.cancel_token_create(a)
	testing.expect_value(t, tres, page.Resource_Error.None)
	page.cancel_token_cancel(tok)
	bm2, rerr2, res2 := page.page_source_render(src, 0, 1, 1, &tok, a)
	testing.expect(t, rerr2.kind == .Cancelled && res2 == .None && bm2.pixels == nil)
	page.cancel_token_release(&tok)

	doc, perr := parse_ocr_sidecar(REPEATED_JSON, a)
	testing.expect(t, error_is_ok(perr))
	defer ocr_destroy(&doc)
	testing.expect(t, error_is_ok(deck_attach_ocr(deck, 0, doc.view)))
	meta, _ := page.page_source_page_meta(src, 0)
	testing.expect(t, meta.kind.has_ocr && page.source_kind_supports_text(meta.kind))
	matches, mres := page.find_text(src, "猫", a)
	testing.expect_value(t, mres, page.Resource_Error.None)
	testing.expect_value(t, len(matches.items), 2)
	testing.expect(t, matches.items[0].end < matches.items[1].start)
	testing.expect(t, matches.items[0].start == 0 && matches.items[0].end == 3)
	testing.expect(t, matches.items[1].start == 4 && matches.items[1].end == 7)
	testing.expect(t, len(matches.items[0].rects) == 1 && len(matches.items[1].rects) == 1)
	page.match_list_destroy(&matches)
}

@(test)
test_two_column_through_deck :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "twocol")
	defer scratch_destroy(&s)
	png := fx.png_solid(12, 16, 1, 2, 3, 255)
	defer delete(png)
	paths := []string{scratch_write(&s, "p.png", png)}
	deck, err := deck_open(paths)
	testing.expect(t, error_is_ok(err))
	defer deck_destroy(&deck)
	doc, _ := parse_ocr_sidecar(TWO_COLUMN_JSON)
	defer ocr_destroy(&doc)
	testing.expect(t, error_is_ok(deck_attach_ocr(deck, 0, doc.view)))
	src := deck_source(deck)
	lease, present, lres := page.page_source_text_layer(src, 0)
	testing.expect(t, present && lres == .None)
	regions, rres := page.page_source_image_regions(src, 0)
	testing.expect_value(t, rres, page.Resource_Error.None)
	testing.expect_value(t, len(regions.regions), 0)
	poly := [4]page.Norm_Pt{{1100, 1100}, {1900, 1100}, {1900, 1900}, {1100, 1900}}
	sel, ok, sres := page.select_lasso(lease.layer, regions.regions, poly[:], page.Lasso_Ctx{abs_page = 0})
	testing.expect(t, ok && sres == .None)
	testing.expect_value(t, sel.text, "Alpha one.")
	page.text_layer_lease_release(&lease)
	page.image_region_lease_release(&regions)
	// regions of an unknown page are still a static empty lease
	r2, r2res := page.page_source_image_regions(src, 99)
	testing.expect(t, r2res == .None && len(r2.regions) == 0)
	page.image_region_lease_release(&r2)
	page.selection_destroy(&sel)
}

@(test)
test_japanese_search_and_lasso_through_deck :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "ja")
	defer scratch_destroy(&s)
	png := fx.png_solid(12, 16, 1, 2, 3, 255)
	defer delete(png)
	paths := []string{scratch_write(&s, "p.png", png)}
	deck, err := deck_open(paths)
	testing.expect(t, error_is_ok(err))
	doc, _ := parse_ocr_sidecar(JAPANESE_JSON)
	testing.expect(t, error_is_ok(deck_attach_ocr(deck, 0, doc.view)))
	ocr_destroy(&doc)
	src := deck_source(deck)
	matches, mres := page.find_text(src, "犬")
	testing.expect_value(t, mres, page.Resource_Error.None)
	testing.expect_value(t, len(matches.items), 1)
	testing.expect(t, matches.items[0].block_id == 0 && matches.items[0].start == 12 && matches.items[0].end == 15)
	lease, present, _ := page.page_source_text_layer(src, 0)
	testing.expect(t, present)
	poly := [4]page.Norm_Pt{{4500, 500}, {6500, 500}, {6500, 2500}, {4500, 2500}}
	sel, ok, _ := page.select_lasso(lease.layer, nil, poly[:], page.Lasso_Ctx{abs_page = 0})
	testing.expect(t, ok)
	// release leases and destroy the deck, then check the owned results again
	page.text_layer_lease_release(&lease)
	deck_destroy(&deck)
	testing.expect_value(t, sel.text, "犬です。")
	testing.expect(t, sel.raw_ranges[0].start == 12 && sel.raw_ranges[0].end == 15)
	testing.expect(t, sel.expanded_ranges[0].start == 12 && sel.expanded_ranges[0].end == 24)
	testing.expect_value(t, len(matches.items[0].rects), 1)
	page.match_list_destroy(&matches)
	page.selection_destroy(&sel)
}

// ---------------------------------------------------------------------------
// Orientation, pixels, alpha

@(private = "file")
LETTERS := [6][3]u8{{255, 0, 0}, {0, 255, 0}, {0, 0, 255}, {255, 255, 0}, {0, 255, 255}, {255, 0, 255}}

@(test)
test_exif_orientations_are_exact :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "exif")
	defer scratch_destroy(&s)
	rgb: [18]u8 // stored rows ABC / DEF
	for i in 0 ..< 6 {
		copy(rgb[i * 3:], LETTERS[i][:])
	}
	// displayed layouts as rows of letter indices, A=0 .. F=5
	expected := [8][]string{{"ABC", "DEF"}, {"CBA", "FED"}, {"FED", "CBA"}, {"DEF", "ABC"}, {"AD", "BE", "CF"}, {"DA", "EB", "FC"}, {"FC", "EB", "DA"}, {"CF", "BE", "AD"}}
	for orient in 1 ..= 8 {
		data := fx.tiff_rgb(3, 2, rgb[:], u16(orient))
		path := scratch_write(&s, fmt.tprintf("o%d.tiff", orient), data)
		delete(data)
		deck, err := deck_open([]string{path})
		if !error_is_ok(err) {
			testing.expectf(t, false, "orientation %d open failed: %v", orient, err)
			continue
		}
		src := deck_source(deck)
		meta, _ := page.page_source_page_meta(src, 0)
		rows := expected[orient - 1]
		w, h := len(rows[0]), len(rows)
		testing.expectf(t, int(meta.width) == w && int(meta.height) == h, "orientation %d displays %vx%v", orient, meta.width, meta.height)
		bm, rerr, res := page.page_source_render(src, 0, u32(w), u32(h), nil)
		testing.expectf(t, rerr.kind == .None && res == .None, "orientation %d render failed", orient)
		for y in 0 ..< h {
			for x in 0 ..< w {
				letter := int(rows[y][x] - 'A')
				want := [4]u8{LETTERS[letter][0], LETTERS[letter][1], LETTERS[letter][2], 255}
				got := px_at(bm, x, y)
				testing.expectf(t, got == want, "orientation %d pixel (%d,%d): want %v got %v", orient, x, y, want, got)
			}
		}
		page.bitmap_destroy(&bm)
		deck_destroy(&deck)
	}
}

@(test)
test_alpha_gray_and_scaling :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "alpha")
	defer scratch_destroy(&s)
	// transparent black, half-alpha saturated red, opaque blue
	rgba := []u8{0, 0, 0, 0, 255, 0, 0, 128, 0, 0, 255, 255}
	apng := fx.png(3, 1, 6, rgba)
	defer delete(apng)
	gray := fx.png(2, 1, 0, []u8{0x80, 0x40}, true)
	defer delete(gray)
	p1 := scratch_write(&s, "alpha.png", apng)
	p2 := scratch_write(&s, "gray.png", gray)
	deck, err := deck_open([]string{p1, p2})
	testing.expect(t, error_is_ok(err))
	defer deck_destroy(&deck)
	src := deck_source(deck)
	bm, _, res := page.page_source_render(src, 0, 3, 1, nil)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, px_at(bm, 0, 0), [4]u8{0, 0, 0, 0})
	testing.expect_value(t, px_at(bm, 1, 0), [4]u8{255, 0, 0, 128})
	testing.expect_value(t, px_at(bm, 2, 0), [4]u8{0, 0, 255, 255})
	page.bitmap_destroy(&bm)
	g, _, gres := page.page_source_render(src, 1, 2, 1, nil)
	testing.expect_value(t, gres, page.Resource_Error.None)
	testing.expect_value(t, px_at(g, 0, 0), [4]u8{0x80, 0x80, 0x80, 255})
	testing.expect_value(t, px_at(g, 1, 0), [4]u8{0x40, 0x40, 0x40, 255})
	page.bitmap_destroy(&g)
	// odd widths and nonuniform resizing of a solid image keep the color and full alpha
	solid := fx.png_solid(7, 3, 9, 99, 199, 255)
	defer delete(solid)
	p3 := scratch_write(&s, "solid.png", solid)
	d2, e2 := deck_open([]string{p3})
	testing.expect(t, error_is_ok(e2))
	defer deck_destroy(&d2)
	for dims in ([][2]u32{{2, 2}, {5, 1}, {3, 9}, {7, 3}, {1, 1}, {21, 9}}) {
		b, _, r := page.page_source_render(deck_source(d2), 0, dims.x, dims.y, nil)
		testing.expect_value(t, r, page.Resource_Error.None)
		testing.expect_value(t, len(b.pixels), int(dims.x * dims.y * 4))
		for y in 0 ..< int(dims.y) {
			for x in 0 ..< int(dims.x) {
				testing.expectf(t, px_at(b, x, y) == [4]u8{9, 99, 199, 255}, "%v pixel (%d,%d) = %v", dims, x, y, px_at(b, x, y))
			}
		}
		page.bitmap_destroy(&b)
	}
}

@(test)
test_formats_decode :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "formats")
	defer scratch_destroy(&s)
	paths := three_pages(&s)
	deck, err := deck_open(paths[:])
	testing.expect(t, error_is_ok(err))
	defer deck_destroy(&deck)
	src := deck_source(deck)
	for i in u32(0) ..< 3 {
		bm, rerr, res := page.page_source_render(src, i, 12, 16, nil)
		testing.expectf(t, rerr.kind == .None && res == .None, "format %d failed to render", i)
		for y in 0 ..< 16 {
			for x in 0 ..< 12 {
				p := px_at(bm, x, y)
				tol := 3 if i == 1 else 0 // the JPEG is lossy
				ok := p[3] == 255
				expected := RGB_12_34_56
				for c in 0 ..< 3 {
					d := int(p[c]) - int(expected[c])
					ok &&= (d if d >= 0 else -d) <= tol
				}
				if !ok {
					testing.expectf(t, false, "format %d pixel (%d,%d) = %v", i, x, y, p)
					return
				}
			}
		}
		page.bitmap_destroy(&bm)
	}
}

// ---------------------------------------------------------------------------
// Precedence and limits

@(test)
test_render_precedence :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr, context.allocator)
	defer end_track(t, &tr)
	s: Scratch
	scratch_init(&s, "prec")
	defer scratch_destroy(&s)
	png := fx.png_solid(4, 4, 1, 2, 3, 255)
	defer delete(png)
	deck, err := deck_open([]string{scratch_write(&s, "p.png", png)}, a)
	testing.expect(t, error_is_ok(err))
	defer deck_destroy(&deck)
	src := deck_source(deck)
	tok, _ := page.cancel_token_create(a)
	defer page.cancel_token_release(&tok)

	// zero axes are backend errors with an owned diagnostic, whatever the other axis
	for dims in ([][2]u32{{0, 100000}, {max(u32), 0}, {0, 0}}) {
		bm, rerr, res := page.page_source_render(src, 0, dims.x, dims.y, nil, a)
		testing.expect(t, rerr.kind == .Backend && res == .None && len(rerr.message) > 0 && bm.pixels == nil)
		page.render_error_destroy(&rerr)
	}
	// limits are resource overflows, before any allocation
	before := tr.total_allocation_count
	for dims in ([][2]u32{{16385, 1}, {1, 16385}, {4097, 4096}, {max(u32), max(u32)}}) {
		bm, rerr, res := page.page_source_render(src, 0, dims.x, dims.y, nil, a)
		testing.expect(t, res == .Overflow && rerr.kind == .None && bm.pixels == nil)
	}
	testing.expect_value(t, tr.total_allocation_count, before)
	// bad page beats a zero axis
	_, rerr2, res2 := page.page_source_render(src, 7, 0, 0, nil, a)
	testing.expect(t, rerr2.kind == .Page_Out_Of_Range && res2 == .None)
	// cancellation beats a bad page and a zero axis
	page.cancel_token_cancel(tok)
	_, rerr3, _ := page.page_source_render(src, 7, 0, 0, &tok, a)
	testing.expect_value(t, rerr3.kind, page.Render_Error_Kind.Cancelled)
	// a nil token never cancels
	bm4, rerr4, res4 := page.page_source_render(src, 0, 2, 2, nil, a)
	testing.expect(t, rerr4.kind == .None && res4 == .None)
	page.bitmap_destroy(&bm4)
	testing.expect_value(t, native_balance(), 0)
}

// ---------------------------------------------------------------------------
// Files

@(test)
test_open_failures :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr, context.allocator)
	defer end_track(t, &tr)
	s: Scratch
	scratch_init(&s, "open")
	defer scratch_destroy(&s)
	good := fx.png_solid(2, 2, 1, 2, 3, 255)
	defer delete(good)
	good_path := scratch_write(&s, "good.png", good)

	check :: proc(t: ^testing.T, a: runtime.Allocator, paths: []string, status: Status, res: page.Resource_Error, index: int, what: string) {
		deck, err := deck_open(paths, a)
		testing.expectf(t, err.status == status && err.res == res && err.index == index, "%s: want %v/%v@%d got %v", what, status, res, index, err)
		testing.expect(t, deck.state == nil)
		deck_destroy(&deck)
	}
	check(t, a, {""}, .Invalid_Path, .None, 0, "empty name")
	check(t, a, {good_path, "a\x00b"}, .Invalid_Path, .None, 1, "embedded NUL")
	check(t, a, {good_path, scratch_path(&s, "missing.png")}, .IO, .None, 1, "missing file")
	empty_path := scratch_write(&s, "empty.bin", nil)
	check(t, a, {empty_path}, .Invalid_Image, .None, 0, "empty file")
	junk := transmute([]u8)string("this is not an image at all")
	check(t, a, {scratch_write(&s, "junk.png", junk)}, .Invalid_Image, .None, 0, "unidentifiable data")
	gif := []u8{0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0x01, 0x00, 0x01, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0xff, 0xff, 0xff, 0x21, 0xf9, 0x04, 0x01, 0x00, 0x00, 0x00, 0x00, 0x2c, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x02, 0x02, 0x44, 0x01, 0x00, 0x3b}
	check(t, a, {scratch_write(&s, "one.gif", gif)}, .Unsupported_Type, .None, 0, "disallowed UTI")
	check(t, a, {s.dir}, .Not_Regular, .None, 0, "directory")
	// a path of 4097 bytes is a resource overflow, independent of the OS path limit
	long := make([]u8, MAX_PATH_BYTES + 1, context.temp_allocator)
	for i in 0 ..< len(long) {
		long[i] = 'a'
	}
	check(t, a, {string(long)}, .None, .Overflow, 0, "4097-byte path")
	check(t, a, {string(long[:MAX_PATH_BYTES])}, .IO, .None, 0, "4096-byte path reaches the OS")
	// a truncated PNG fails at open, or decodes no further than a Backend error later
	trunc := good[:len(good) / 2]
	tpath := scratch_write(&s, "trunc.png", trunc)
	deck, err := deck_open([]string{tpath}, a)
	if error_is_ok(err) {
		bm, rerr, res := page.page_source_render(deck_source(deck), 0, 2, 2, nil, a)
		testing.expect(t, rerr.kind == .Backend || res != .None || bm.pixels != nil)
		page.render_error_destroy(&rerr)
		page.bitmap_destroy(&bm)
		deck_destroy(&deck)
	} else {
		testing.expect_value(t, err.status, Status.Invalid_Image)
	}
	// a valid first page followed by a corrupt one reports the failing index
	check(t, a, {good_path, scratch_write(&s, "junk2.png", junk)}, .Invalid_Image, .None, 1, "failure after a valid page")
	testing.expect_value(t, native_balance(), 0)
	testing.expect_value(t, fd_opened, fd_closed)
}

@(test)
test_fifo_symlink_and_duplicates :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "fifo")
	defer scratch_destroy(&s)
	good := fx.png_solid(2, 2, 1, 2, 3, 255)
	defer delete(good)
	good_path := scratch_write(&s, "good.png", good)
	link := scratch_path(&s, "link.png")
	testing.expect(t, fx.make_symlink(good_path, link))
	fifo := scratch_path(&s, "pipe.png")
	testing.expect(t, fx.make_fifo(fifo))
	// writerless FIFO: open must return at once with a not-regular status
	d1, e1 := deck_open([]string{fifo})
	testing.expect_value(t, e1.status, Status.Not_Regular)
	deck_destroy(&d1)
	// a symlink to a regular file is followed; duplicate paths are accepted
	d2, e2 := deck_open([]string{link, good_path, link})
	testing.expect(t, error_is_ok(e2))
	testing.expect_value(t, page.page_source_page_count(deck_source(d2)), u32(3))
	testing.expect_value(t, deck_id(d2), path_key([]string{link, good_path, link}))
	deck_destroy(&d2)
	// an empty deck is valid; its table is live and has no pages
	d3, e3 := deck_open(nil)
	testing.expect(t, error_is_ok(e3))
	src := deck_source(d3)
	testing.expect(t, src.table != nil)
	testing.expect_value(t, page.page_source_page_count(src), u32(0))
	_, present, _ := page.page_source_text_layer(src, 0)
	testing.expect(t, !present)
	deck_destroy(&d3)
	// a zero handle yields a zero source and tolerates destruction
	zero: Deck
	testing.expect(t, deck_source(zero).table == nil)
	deck_destroy(&zero)
	testing.expect_value(t, deck_attach_ocr(zero, 0, Ocr_View{}).status, Status.Invalid_Deck)
}

@(private = "file")
rewrite_path: string

@(private = "file")
mutate_in_place :: proc(fd: c.int) {
	data := fx.png_solid(5, 5, 9, 9, 9, 255)
	defer delete(data)
	fx.write_file(rewrite_path, data)
}

@(test)
test_in_place_change_is_detected :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "change")
	defer scratch_destroy(&s)
	good := fx.png_solid(2, 2, 1, 2, 3, 255)
	defer delete(good)
	rewrite_path = scratch_write(&s, "file.png", good)
	fs_after_read_hook = mutate_in_place
	defer fs_after_read_hook = nil
	deck, err := deck_open([]string{rewrite_path})
	testing.expect_value(t, err.status, Status.File_Changed)
	deck_destroy(&deck)
	testing.expect_value(t, native_balance(), 0)
}

@(test)
test_replacement_after_open_has_no_effect :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "replace")
	defer scratch_destroy(&s)
	first := fx.png_solid(4, 4, 10, 20, 30, 255)
	defer delete(first)
	path := scratch_write(&s, "f.png", first)
	deck, err := deck_open([]string{path})
	testing.expect(t, error_is_ok(err))
	defer deck_destroy(&deck)
	id := deck_id(deck)
	// same-size recoloring, then a different size, then deletion
	recolor := fx.png_solid(4, 4, 200, 100, 50, 255)
	defer delete(recolor)
	fx.write_file(path, recolor)
	resized := fx.png_solid(9, 9, 200, 100, 50, 255)
	defer delete(resized)
	fx.write_file(path, resized)
	fx.remove_file(path)
	src := deck_source(deck)
	meta, _ := page.page_source_page_meta(src, 0)
	testing.expect(t, meta.width == 4 && meta.height == 4)
	bm, rerr, res := page.page_source_render(src, 0, 4, 4, nil)
	testing.expect(t, rerr.kind == .None && res == .None)
	testing.expect_value(t, px_at(bm, 1, 1), [4]u8{10, 20, 30, 255})
	page.bitmap_destroy(&bm)
	testing.expect_value(t, deck_id(deck), id)
	// a reopen sees the new state: the file is gone
	d2, e2 := deck_open([]string{path})
	testing.expect_value(t, e2.status, Status.IO)
	deck_destroy(&d2)
}

// ---------------------------------------------------------------------------
// Native fault injection

@(test)
test_native_acquisition_faults_at_open :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "inject-open")
	defer scratch_destroy(&s)
	png := fx.png_solid(3, 3, 1, 2, 3, 255)
	defer delete(png)
	path := scratch_write(&s, "p.png", png)
	defer native_reset()
	native_reset()
	base, berr := deck_open([]string{path})
	testing.expect(t, error_is_ok(berr))
	deck_destroy(&base)
	clean := native_obs()
	// Options dictionary, CFData, image source and frame properties.
	testing.expect_value(t, clean.acquired, 4)
	sites := 0
	for site in codec.Site {
		if clean.reached[site] == 0 {
			continue
		}
		sites += 1
		native_reset()
		native_arm(site)
		d, err := deck_open([]string{path})
		testing.expectf(t, native_obs().fired, "%v never failed", site)
		testing.expectf(t, err.status == .Invalid_Image && d.state == nil, "%v gave %v", site, err)
		deck_destroy(&d)
		testing.expectf(t, native_balance() == 0, "%v leaked %d native objects", site, native_balance())
	}
	testing.expect_value(t, sites, 5) // the four objects and the key lookup
	again, aerr := deck_open([]string{path})
	testing.expect(t, error_is_ok(aerr))
	deck_destroy(&again)
}

@(test)
test_native_acquisition_faults_at_render :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "inject-render")
	defer scratch_destroy(&s)
	png := fx.png_solid(3, 3, 1, 2, 3, 255)
	defer delete(png)
	deck, err := deck_open([]string{scratch_write(&s, "p.png", png)})
	testing.expect(t, error_is_ok(err))
	defer deck_destroy(&deck)
	src := deck_source(deck)
	defer native_reset()
	// Full size, then a reduced size that also needs the thumbnail edge number.
	for size in ([]u32{3, 1}) {
		native_reset()
		bm0, e0, r0 := page.page_source_render(src, 0, size, size, nil)
		testing.expect(t, e0.kind == .None && r0 == .None)
		page.bitmap_destroy(&bm0)
		clean := native_obs()
		sites := 0
		for site in codec.Site {
			if clean.reached[site] == 0 {
				continue
			}
			sites += 1
			native_reset()
			native_arm(site)
			bm, rerr, res := page.page_source_render(src, 0, size, size, nil)
			testing.expectf(t, native_obs().fired, "%v never failed", site)
			testing.expectf(t, rerr.kind == .Backend && res == .None && bm.pixels == nil, "%v gave %v/%v", site, rerr.kind, res)
			page.render_error_destroy(&rerr)
			testing.expectf(t, native_balance() == 0, "%v leaked %d native objects", site, native_balance())
		}
		testing.expect_value(t, sites, 9 if size == 3 else 10)
	}
}

// check.py runs this test a second time against a copy of Gekko whose float test always
// answers true, so every property then looks like a floating point number.
FLOAT_PROPS :: #config(PAGE_IMAGES_FLOAT_PROPS, false)

@(test)
test_floating_metadata_is_rejected :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "float")
	defer scratch_destroy(&s)
	png := fx.png_solid(3, 3, 1, 2, 3, 255)
	defer delete(png)
	path := scratch_write(&s, "p.png", png)
	d, err := deck_open([]string{path})
	testing.expect_value(t, err.status, Status.Invalid_Image if FLOAT_PROPS else Status.None)
	deck_destroy(&d)
	testing.expect_value(t, native_balance(), 0)
}

// ---------------------------------------------------------------------------
// Attachment, leases and reclamation

@(test)
test_attach_precedence_and_failed_replacement :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "attach")
	defer scratch_destroy(&s)
	png := fx.png_solid(12, 16, 1, 2, 3, 255)
	defer delete(png)
	deck, _ := deck_open([]string{scratch_write(&s, "p.png", png)})
	defer deck_destroy(&deck)
	src := deck_source(deck)
	good, _ := parse_ocr_sidecar(REPEATED_JSON)
	defer ocr_destroy(&good)
	words: [1]Ocr_Word
	blocks: [1]Ocr_Block
	invalid := single_view(page.Norm_Rect{5, 0, 4, 1}, &words, &blocks)
	invalid.page_width, invalid.page_height = 99, 99 // invalid data AND mismatched size
	testing.expect_value(t, deck_attach_ocr(Deck{}, 0, invalid).status, Status.Invalid_Deck)
	testing.expect_value(t, deck_attach_ocr(deck, 5, invalid).status, Status.Bad_Page)
	testing.expect_value(t, deck_attach_ocr(deck, 0, invalid).status, Status.Geometry)
	mismatch := good.view
	mismatch.page_width = 13
	testing.expect_value(t, deck_attach_ocr(deck, 0, mismatch).status, Status.Dimension_Mismatch)
	// a failed attachment leaves the slot empty
	meta, _ := page.page_source_page_meta(src, 0)
	testing.expect(t, !meta.kind.has_ocr)
	testing.expect(t, error_is_ok(deck_attach_ocr(deck, 0, good.view)))
	lease, present, _ := page.page_source_text_layer(src, 0)
	testing.expect(t, present)
	// a failed replacement preserves the published layer and every lease
	testing.expect_value(t, deck_attach_ocr(deck, 0, invalid).status, Status.Geometry)
	testing.expect_value(t, deck_attach_ocr(deck, 0, mismatch).status, Status.Dimension_Mismatch)
	l2, p2, _ := page.page_source_text_layer(src, 0)
	testing.expect(t, p2 && l2.owner == lease.owner)
	testing.expect_value(t, lease.layer.blocks[0].text, "猫 猫")
	page.text_layer_lease_release(&l2)
	page.text_layer_lease_release(&lease)
}

@(test)
test_lease_reclamation_is_exact :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr, context.allocator)
	defer end_track(t, &tr)
	s: Scratch
	scratch_init(&s, "reclaim")
	defer scratch_destroy(&s)
	png := fx.png_solid(12, 16, 1, 2, 3, 255)
	defer delete(png)
	deck, _ := deck_open([]string{scratch_write(&s, "p.png", png)}, a)
	src := deck_source(deck)
	doc_a, _ := parse_ocr_sidecar(REPEATED_JSON)
	doc_b, _ := parse_ocr_sidecar(JAPANESE_JSON)
	defer ocr_destroy(&doc_a)
	defer ocr_destroy(&doc_b)
	base := len(tr.allocation_map)
	testing.expect(t, error_is_ok(deck_attach_ocr(deck, 0, doc_a.view)))
	count_a := len(tr.allocation_map) - base
	testing.expect(t, count_a > 0)
	l1, _, _ := page.page_source_text_layer(src, 0, a)
	l2, _, _ := page.page_source_text_layer(src, 0, a)
	testing.expect_value(t, len(tr.allocation_map), base + count_a) // acquisition allocates nothing
	// replacement while two leases are held frees nothing
	testing.expect(t, error_is_ok(deck_attach_ocr(deck, 0, doc_b.view)))
	count_b := len(tr.allocation_map) - base - count_a
	testing.expect(t, count_b > 0)
	page.text_layer_lease_release(&l1)
	testing.expect_value(t, len(tr.allocation_map), base + count_a + count_b)
	testing.expect_value(t, l2.layer.blocks[0].text, "猫 猫") // the old snapshot is intact
	page.text_layer_lease_release(&l2)
	testing.expect_value(t, len(tr.allocation_map), base + count_b) // last drop frees exactly A
	// an unleased replacement frees immediately
	testing.expect(t, error_is_ok(deck_attach_ocr(deck, 0, doc_a.view)))
	testing.expect_value(t, len(tr.allocation_map), base + count_a)
	// a lease survives deck destruction and frees on its own release
	l3, _, _ := page.page_source_text_layer(src, 0, a)
	deck_destroy(&deck)
	testing.expect_value(t, len(tr.allocation_map), count_a) // only the leased snapshot is left
	testing.expect_value(t, l3.layer.blocks[0].text, "猫 猫")
	page.text_layer_lease_release(&l3)
	testing.expect_value(t, len(tr.allocation_map), 0)
}

// ---------------------------------------------------------------------------
// Allocation failures through the public API

@(test)
test_alloc_failure_open_attach :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "oom-open")
	defer scratch_destroy(&s)
	png := fx.png_solid(12, 16, 1, 2, 3, 255)
	defer delete(png)
	@(static) path: string
	path = scratch_write(&s, "p.png", png)
	sweep_alloc_failures(t, "open+attach", proc(a: runtime.Allocator) -> Error {
		deck, err := deck_open([]string{path}, a)
		if !error_is_ok(err) {
			return err
		}
		defer deck_destroy(&deck)
		doc, perr := parse_ocr_sidecar(REPEATED_JSON)
		defer ocr_destroy(&doc)
		if !error_is_ok(perr) {
			return perr
		}
		return deck_attach_ocr(deck, 0, doc.view)
	})
}

@(test)
test_alloc_failure_render_and_queries :: proc(t: ^testing.T) {
	s: Scratch
	scratch_init(&s, "oom-render")
	defer scratch_destroy(&s)
	png := fx.png_solid(12, 16, 1, 2, 3, 255)
	defer delete(png)
	@(static) deck: Deck
	deck, _ = deck_open([]string{scratch_write(&s, "p.png", png)})
	defer deck_destroy(&deck)
	doc, _ := parse_ocr_sidecar(JAPANESE_JSON)
	defer ocr_destroy(&doc)
	testing.expect(t, error_is_ok(deck_attach_ocr(deck, 0, doc.view)))
	sweep_alloc_failures(t, "bitmap", proc(a: runtime.Allocator) -> Error {
		bm, rerr, res := page.page_source_render(deck_source(deck), 0, 6, 8, nil, a)
		if res != .None {
			return error_res(res)
		}
		page.bitmap_destroy(&bm)
		return error_ok() if rerr.kind == .None else error_status(.Invalid_Image)
	})
	sweep_alloc_failures(t, "backend message", proc(a: runtime.Allocator) -> Error {
		_, rerr, res := page.page_source_render(deck_source(deck), 0, 0, 5, nil, a)
		if res != .None {
			return error_res(res)
		}
		defer page.render_error_destroy(&rerr)
		return error_ok() if rerr.kind == .Backend else error_status(.Invalid_Image)
	})
	sweep_alloc_failures(t, "search", proc(a: runtime.Allocator) -> Error {
		list, res := page.find_text(deck_source(deck), "犬", a)
		if res != .None {
			return error_res(res)
		}
		page.match_list_destroy(&list)
		return error_ok()
	})
	sweep_alloc_failures(t, "selection", proc(a: runtime.Allocator) -> Error {
		lease, present, lres := page.page_source_text_layer(deck_source(deck), 0, a)
		if lres != .None || !present {
			return error_res(lres)
		}
		defer page.text_layer_lease_release(&lease)
		poly := [4]page.Norm_Pt{{4500, 500}, {6500, 500}, {6500, 2500}, {4500, 2500}}
		sel, ok, res := page.select_lasso(lease.layer, nil, poly[:], page.Lasso_Ctx{}, a)
		if res != .None {
			return error_res(res)
		}
		if !ok {
			return error_status(.Schema)
		}
		page.selection_destroy(&sel)
		return error_ok()
	})
}
