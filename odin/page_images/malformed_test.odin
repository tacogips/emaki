#+test
#+build darwin
package page_images

// Independent malformed-input, Unicode-path and trailing-data tests. Every input is a
// deterministic byte string derived from the local fixture builders; nothing needs a window,
// a GPU or the network. For each input the contract is the same: the deck either fails to
// open with a documented status and no deck state, or it opens and a render either yields
// exactly width * height * 4 bytes or fails with no pixels. Native objects and descriptors
// balance and the tracking allocator sees no leak and no bad free on every path.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:testing"
import "../page"
import fx "fixtures"

@(private = "file")
IMG_W :: 12
@(private = "file")
IMG_H :: 16

// Opens one file and renders it. Returns whether it opened and whether it rendered.
@(private = "file")
probe_bytes :: proc(t: ^testing.T, s: ^Scratch, a: runtime.Allocator, file: string, data: []u8, what: string) -> (opened, rendered: bool) {
	path := scratch_write(s, file, data)
	deck, err := deck_open([]string{path}, a)
	if !error_is_ok(err) {
		allowed := err.status == .Invalid_Image || err.status == .Unsupported_Type || err.res == .Overflow
		testing.expectf(t, allowed, "%s: unexpected open failure %v", what, err)
		testing.expectf(t, deck.state == nil, "%s: failed open left a deck", what)
		deck_destroy(&deck)
		return false, false
	}
	bm, rerr, res := page.page_source_render(deck_source(deck), 0, IMG_W, IMG_H, nil, a)
	if rerr.kind == .None && res == .None {
		testing.expectf(t, len(bm.pixels) == IMG_W * IMG_H * 4, "%s: rendered %d bytes", what, len(bm.pixels))
		rendered = true
	} else {
		testing.expectf(t, len(bm.pixels) == 0, "%s: %d pixel bytes returned with an error", what, len(bm.pixels))
	}
	page.render_error_destroy(&rerr)
	page.bitmap_destroy(&bm)
	deck_destroy(&deck)
	return true, rendered
}

@(private = "file")
Sample :: struct {
	name: string,
	data: []u8,
}

@(private = "file")
samples :: proc() -> [3]Sample {
	return {
		{"png", fx.png_solid(IMG_W, IMG_H, 12, 34, 56, 255)},
		{"jpg", fx.jpeg_solid(IMG_W, IMG_H, 12, 34, 56)},
		{"webp", fx.webp_solid(IMG_W, IMG_H, 12, 34, 56)},
	}
}

@(test)
test_truncation_sweep_all_formats :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr, context.allocator)
	defer end_track(t, &tr)
	s: Scratch
	scratch_init(&s, "trunc-sweep")
	defer scratch_destroy(&s)
	imgs := samples()
	defer for sm in imgs {
		delete(sm.data)
	}
	for sm in imgs {
		n := len(sm.data)
		// the whole file is the control: it must open and render
		opened, rendered := probe_bytes(t, &s, a, "whole.bin", sm.data, sm.name)
		testing.expectf(t, opened && rendered, "%s: the complete file did not render", sm.name)
		// every sixteenth, plus the first bytes and the last byte removed
		for k in 0 ..< 16 {
			cut := n * k / 16
			probe_bytes(t, &s, a, "cut.bin", sm.data[:cut], fmt_cut(sm.name, cut))
		}
		for cut in 1 ..< min(n, 24) {
			probe_bytes(t, &s, a, "cut.bin", sm.data[:cut], fmt_cut(sm.name, cut))
		}
		probe_bytes(t, &s, a, "cut.bin", sm.data[:n - 1], fmt_cut(sm.name, n - 1))
	}
	testing.expect_value(t, native_balance(), 0)
	testing.expect_value(t, fd_opened, fd_closed)
}

@(private = "file")
fmt_cut :: proc(name: string, cut: int) -> string {
	return fmt.tprintf("%s truncated to %d bytes", name, cut)
}

@(private = "file")
tprint_flip :: proc(name: string, off: int) -> string {
	return fmt.tprintf("%s with byte %d inverted", name, off)
}

@(test)
test_corrupted_headers_never_crash :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr, context.allocator)
	defer end_track(t, &tr)
	s: Scratch
	scratch_init(&s, "corrupt")
	defer scratch_destroy(&s)
	imgs := samples()
	defer for sm in imgs {
		delete(sm.data)
	}
	for sm in imgs {
		limit := min(len(sm.data), 64)
		work := make([]u8, len(sm.data), context.temp_allocator)
		for off in 0 ..< limit {
			copy(work, sm.data)
			work[off] ~= 0xFF
			probe_bytes(t, &s, a, "flip.bin", work, tprint_flip(sm.name, off))
		}
	}
	testing.expect_value(t, native_balance(), 0)
	testing.expect_value(t, fd_opened, fd_closed)
}

@(test)
test_garbage_after_valid_image_is_safe :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr, context.allocator)
	defer end_track(t, &tr)
	s: Scratch
	scratch_init(&s, "trailing")
	defer scratch_destroy(&s)
	imgs := samples()
	defer for sm in imgs {
		delete(sm.data)
	}
	for sm in imgs {
		padded := make([]u8, len(sm.data) + 64, context.temp_allocator)
		copy(padded, sm.data)
		for i in len(sm.data) ..< len(padded) {
			padded[i] = 0xAA
		}
		probe_bytes(t, &s, a, "padded.bin", padded, sm.name)
	}
	testing.expect_value(t, native_balance(), 0)
	testing.expect_value(t, fd_opened, fd_closed)
}

@(test)
test_unicode_and_space_paths :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr, context.allocator)
	defer end_track(t, &tr)
	s: Scratch
	scratch_init(&s, "unicode")
	defer scratch_destroy(&s)
	png := fx.png_solid(IMG_W, IMG_H, 12, 34, 56, 255)
	defer delete(png)
	names := [?]string{"猫 の ページ.png", "page with  spaces.png", "emoji-🐈.png", "line\nbreak.png", "é.png"}
	paths: [len(names)]string
	for n, i in names {
		paths[i] = scratch_write(&s, n, png)
	}
	deck, err := deck_open(paths[:], a)
	testing.expectf(t, error_is_ok(err), "Unicode and space names did not open: %v", err)
	defer deck_destroy(&deck)
	if !error_is_ok(err) {
		return
	}
	src := deck_source(deck)
	testing.expect_value(t, page.page_source_page_count(src), u32(len(names)))
	for i in u32(0) ..< u32(len(names)) {
		bm, rerr, res := page.page_source_render(src, i, IMG_W, IMG_H, nil, a)
		testing.expectf(t, rerr.kind == .None && res == .None, "page %d failed to render", i)
		if rerr.kind == .None && res == .None && len(bm.pixels) >= 4 {
			got := [4]u8{bm.pixels[0], bm.pixels[1], bm.pixels[2], bm.pixels[3]}
			testing.expectf(t, got == [4]u8{12, 34, 56, 255}, "page %d first pixel %v", i, got)
		}
		page.render_error_destroy(&rerr)
		page.bitmap_destroy(&bm)
	}
}
