#+build darwin
#+test
package metalview

// Offscreen GPU tests. The same View renders into a private BGRA8Unorm target at 1x and
// 2x; a blit appends a copy into a shared buffer with a 256-byte aligned row pitch, the
// command buffer is committed, awaited and required to be Completed, and the top-down
// BGRA pixels (padding ignored) are compared with known colors and an independent CPU
// raster of the same line. No window or drawable exists. A missing GPU fails these
// tests: that is an unverified check, not a pass.

import "core:math"
import "core:mem"
import "core:strings"
import "core:testing"
import "../document"
import "../editor"
import text "../../vendor/gekko/text"
import gpu "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/gputest"
import rf "../../vendor/gekko/gputest/frame"
import ui "../../vendor/gekko/ui"
import NS "core:sys/darwin/Foundation"

Image :: struct {
	pixels: []byte, // tightly packed top-down BGRA
	w, h:   int,
}

image_destroy :: proc(img: ^Image) {
	delete(img.pixels)
	img^ = {}
}

// RGBA at (x, y); the texture stores BGRA.
px :: proc(img: Image, x, y: int) -> [4]int {
	o := (y * img.w + x) * 4
	return {int(img.pixels[o + 2]), int(img.pixels[o + 1]), int(img.pixels[o + 0]), int(img.pixels[o + 3])}
}

@(private = "file")
near :: proc(t: ^testing.T, got, want: [4]int, what: string, tol := 2) -> bool {
	for i in 0 ..< 4 {
		if abs(got[i] - want[i]) > tol {
			testing.expectf(t, false, "%s: got %v want %v", what, got, want)
			return false
		}
	}
	return true
}

// Encodes the prepared frame, appends the readback blit, waits and returns the pixels.
render :: proc(t: ^testing.T, h: ^Harness, p: Prepare_Params) -> (img: Image, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	w, hgt := p.pixels.x, p.pixels.y
	frame: rf.Frame
	if !testing.expect_value(t, rf.begin(&frame, &h.fixture, p.pixels), gt.Status.Ok) {return}
	defer rf.release(&frame)
	tok, err := encode(&h.view, frame.cmd, frame.pass, frame.target)
	if !testing.expectf(t, err == .None, "encode: %v (%s, text %v)", err, h.view.last_encode, h.view.last_text) {
		return
	}
	st := rf.finish(&frame, true)
	frame_complete(&h.view, tok, st == .Ok)
	if !testing.expect_value(t, st, gt.Status.Ok) {return}
	pixels, read := gt.take_bgra(&frame.work)
	if !testing.expect_value(t, read, gt.Status.Ok) {return}
	return Image{pixels = pixels, w = w, h = hgt}, true
}

@(private = "file")
blend :: proc(bg: [3]int, c: [4]f32) -> [4]int {
	a := f64(c[3])
	ch :: proc(bg: int, c: f32, a: f64) -> int {
		return int(math.floor(f64(bg) * (1 - a) + f64(c) * 255 * a + 0.5))
	}
	return {ch(bg[0], c[0], a), ch(bg[1], c[1], a), ch(bg[2], c[2], a), 255}
}

@(private = "file")
region_equal :: proc(a, b: Image, ax, ay, bx, by, w, hgt: int) -> bool {
	for y in 0 ..< hgt {
		for x in 0 ..< w {
			if px(a, ax + x, ay + y) != px(b, bx + x, by + y) {
				return false
			}
		}
	}
	return true
}

@(private)
region_has_ink :: proc(img: Image, x0, y0, x1, y1: int) -> bool {
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			if px(img, x, y) != {255, 255, 255, 255} {
				return true
			}
		}
	}
	return false
}

// Independent CPU model of one text row over a white background: shaped and
// rasterized here, placed at the snapped baseline, composited source-over.
@(private = "file")
cpu_row_region :: proc(t: ^testing.T, h: ^Harness, src: string, row_top, row_h: f64, scale: int, x_from: int, w, y_to: int) -> (out: []int, ok: bool) {
	line: text.Line
	if err := text.line_init(&line, src, "", f64(editor.engine_font_size(&h.eng))); !testing.expectf(t, err == .None, "line_init: %v", err) {
		return
	}
	defer text.line_destroy(&line)
	bm: text.Bitmap
	s := f64(scale)
	if err := text.rasterize(&bm, &line, {0, 0, 0, 1}, {s, s}); !testing.expectf(t, err == .None, "rasterize: %v", err) {
		return
	}
	defer text.bitmap_destroy(&bm)
	m := line.metrics
	base_y := row_top + (row_h - m.ascent - m.descent) / 2 + m.ascent
	ox := int(math.floor(f64(40) * s + 0.5)) + bm.left
	oy := int(math.floor(base_y * s + 0.5)) + bm.top
	// region [x_from, w) x [0, y_to) in B,G,R,A premultiplied over opaque white
	rw := w - x_from
	buf := make([]int, rw * y_to * 4, context.temp_allocator)
	for i in 0 ..< rw * y_to {
		buf[i * 4 + 0], buf[i * 4 + 1], buf[i * 4 + 2], buf[i * 4 + 3] = 255, 255, 255, 255
	}
	for by in 0 ..< bm.height {
		for bx in 0 ..< bm.width {
			x, y := ox + bx, oy + by
			if x < x_from || x >= w || y < 0 || y >= y_to {
				continue // the clip: content rect and the band
			}
			o := by * bm.stride + 4 * bx
			a := int(bm.pixels[o + 3])
			i := ((y * rw) + (x - x_from)) * 4
			for c in 0 ..< 3 {
				src_c := int(bm.pixels[o + c])
				buf[i + c] = src_c + (buf[i + c] * (255 - a) + 127) / 255
			}
			buf[i + 3] = a + (buf[i + 3] * (255 - a) + 127) / 255
		}
	}
	return buf, true
}

@(test)
test_gpu_colors_ink_clip_caret_1x_2x :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		h: Harness
		if !harness_init(t, &h, "Hello\n\nWorld") {return}
		p := params_for(160, 80, scale)
		if !testing.expect_value(t, prepare(&h.view, p), Error.None) {
			harness_destroy(&h)
			return
		}
		img, ok := render(t, &h, p)
		if !ok {
			harness_destroy(&h)
			return
		}
		s := scale
		st := h.view.style
		gutter := [4]int{int(math.floor(f64(st.gutter_fill[0]) * 255 + 0.5)), int(math.floor(f64(st.gutter_fill[1]) * 255 + 0.5)), int(math.floor(f64(st.gutter_fill[2]) * 255 + 0.5)), 255}
		near(t, px(img, 2 * s, 70 * s), gutter, "gutter fill below the labels")
		near(t, px(img, 150 * s, 70 * s), {255, 255, 255, 255}, "clear color in the content area")
		near(t, px(img, 150 * s, 10 * s), {255, 255, 255, 255}, "clear color right of the text")
		testing.expect_value(t, img.w, 160 * s)

		// the first pass clears the ENTIRE target; the presented frame is now clean
		testing.expect(t, !h.view.present_dirty && h.view.outstanding == 0)
		testing.expect(t, !needs_redraw(&h.view, p), "an unchanged scene needs no redraw")
		again, ok2 := render(t, &h, p) // repaint without preparing: deterministic
		if ok2 {
			testing.expect(t, mem.compare(img.pixels, again.pixels) == 0, "repeated frames are identical")
			image_destroy(&again)
		}

		// ink: CPU raster of the same line at the snapped baseline, row 0, content area
		if expected, eok := cpu_row_region(t, &h, "Hello", 0, 20, scale, 40 * s, 160 * s, 20 * s); eok {
			rw := 160 * s - 40 * s
			bad := 0
			for y in 0 ..< 20 * s {
				for x in 0 ..< rw {
					got := px(img, 40 * s + x, y)
					i := (y * rw + x) * 4
					want := [4]int{expected[i + 2], expected[i + 1], expected[i + 0], expected[i + 3]}
					if abs(got[0] - want[0]) > 2 || abs(got[1] - want[1]) > 2 || abs(got[2] - want[2]) > 2 {
						bad += 1
					}
				}
			}
			testing.expectf(t, bad == 0, "%d ink pixels differ from the CPU raster at %dx", bad, scale)
			testing.expect(t, region_has_ink(img, 40 * s, 0, 160 * s, 20 * s), "row 0 has ink")
		}
		image_destroy(&img)

		// selection: a selected LF on the empty row paints a 4pt marker with the blended color
		_, _ = select_all(&h.view)
		testing.expect(t, needs_redraw(&h.view, p), "a selection change redraws without an edit")
		testing.expect_value(t, prepare(&h.view, p), Error.None)
		sel_img, sok := render(t, &h, p)
		if sok {
			near(t, px(sel_img, 42 * s, 30 * s), blend({255, 255, 255}, st.editor.selection), "LF marker on the empty row")
			near(t, px(sel_img, 38 * s, 30 * s), gutter, "gutter is not selected")
			image_destroy(&sel_img)
		}

		// caret: press on the empty row; a focused collapsed head draws before the ink
		_, perr := pointer_down(&h.view, ui.Point{50, 30}, false)
		testing.expect_value(t, perr, Error.None)
		_, _ = pointer_up(&h.view, ui.Point{50, 30})
		testing.expect(t, needs_redraw(&h.view, p))
		testing.expect_value(t, prepare(&h.view, p), Error.None)
		caret_img, cok := render(t, &h, p)
		if cok {
			near(t, px(caret_img, 40 * s, 30 * s), {0, 0, 0, 255}, "caret column", 1)
			near(t, px(caret_img, 40 * s + 3 * s, 30 * s), {255, 255, 255, 255}, "right of the caret")
			image_destroy(&caret_img)
		}
		harness_destroy(&h)
	}
}

@(test)
test_gpu_clip_sentinels_and_partial_rows :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		h: Harness
		if !harness_init(t, &h, "Hello\nWorld\nthird\nfourth\nfifth") {return}
		defer harness_destroy(&h)
		s := scale
		// the viewport clips the editor on the right (x < 50) and bottom (y < 50)
		p := Prepare_Params {
			logical  = {160, 80},
			pixels   = {160 * s, 80 * s},
			viewport = ui.Rect{0, 0, 50, 50},
			bounds   = ui.Rect{0, 0, 160, 80},
		}
		if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
		img, ok := render(t, &h, p)
		if !ok {return}
		defer image_destroy(&img)
		white := [4]int{255, 255, 255, 255}
		testing.expect(t, region_has_ink(img, 40 * s, 0, 50 * s, 20 * s), "ink inside the clip")
		testing.expect(t, !region_has_ink(img, 50 * s, 0, 160 * s, 80 * s), "nothing right of the viewport")
		testing.expect(t, !region_has_ink(img, 0, 50 * s, 160 * s, 80 * s), "nothing below the viewport")
		near(t, px(img, 2 * s, 40 * s), {235, 235, 235, 255}, "gutter fill inside the clip", 2)
		near(t, px(img, 2 * s, 60 * s), white, "gutter fill clipped away below the viewport")
		near(t, px(img, 100 * s, 10 * s), white, "sentinel outside the clip")

		// a fractional scroll leaves a partial first and last row inside the content
		editor.engine_scroll_to(&h.eng, 10)
		testing.expect_value(t, prepare(&h.view, p), Error.None)
		img2, ok2 := render(t, &h, p)
		if ok2 {
			testing.expect(t, region_has_ink(img2, 40 * s, 0, 50 * s, 10 * s), "partial first row shows its lower half")
			testing.expect(t, !region_has_ink(img2, 50 * s, 0, 160 * s, 80 * s), "still clipped right")
			image_destroy(&img2)
		}
	}
}

@(test)
test_gpu_edit_scroll_drag_history_redraw_1x_2x :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		h: Harness
		if !harness_init(t, &h, "one\ntwo\nthree\nfour\nfive\nsix\nseven\neight\n") {return}
		s := scale
		p := params_for(160, 80, scale)
		v := &h.view
		eng := &h.eng
		if prepare(v, p) != .None {
			harness_destroy(&h)
			return
		}
		img0, ok := render(t, &h, p)
		if !ok {
			harness_destroy(&h)
			return
		}

		// scroll by one row: the row-1 band becomes the row-0 band, byte for byte
		testing.expect(t, wheel(v, ui.Point{100, 40}, -20))
		testing.expect_value(t, eng.scroll_top, f32(20))
		testing.expect(t, needs_redraw(v, p))
		testing.expect_value(t, prepare(v, p), Error.None)
		img1, ok1 := render(t, &h, p)
		if ok1 {
			rw := 120 * s
			testing.expect(t, region_equal(img0, img1, 40 * s, 20 * s, 40 * s, 0, rw, 20 * s), "scrolled band identical")
			testing.expect(t, region_has_ink(img1, 40 * s, 0, 160 * s, 20 * s))
		}

		// drag backward-free selection from row 2 to row 4
		from, _ := pointer_down(v, point_at_row(&h, 2, 1), false)
		testing.expect(t, from.handled)
		_, _ = pointer_move(v, point_at_row(&h, 4, 2))
		_, _ = pointer_up(v, point_at_row(&h, 4, 2))
		anchor := document.document_line_range(editor.engine_doc(eng), 2).from + 1
		head := document.document_line_range(editor.engine_doc(eng), 4).from + 2
		testing.expect_value(t, eng.selection, document.Selection{anchor, head})
		testing.expect_value(t, prepare(v, p), Error.None)
		img2, ok2 := render(t, &h, p)
		if ok2 {
			// row 3 is fully selected: the LF marker right after the text is blended, no ink
			adv := row_line(v, 3).metrics.advance
			x := int((40 + adv + 2) * f64(s))
			y := int((40 + 10) * s)
			near(t, px(img2, x, y), blend({255, 255, 255}, v.style.editor.selection), "selection marker on a middle row")
			testing.expect(t, !region_equal(img1, img2, 40 * s, 0, 40 * s, 0, 120 * s, 80 * s), "selection changed pixels")
		}

		// an edit over the selection, then undo restores the earlier frame exactly
		sel_before := eng.selection
		doc_before := strings.clone(document.document_text(editor.engine_doc(eng)), context.temp_allocator)
		res, err := insert_text(v, "ZZ")
		testing.expect_value(t, err, Error.None)
		testing.expect(t, res.handled && res.revision_changed)
		testing.expect(t, needs_redraw(v, p))
		testing.expect_value(t, prepare(v, p), Error.None)
		img3, ok3 := render(t, &h, p)
		if ok3 && ok2 {
			testing.expect(t, !region_equal(img2, img3, 40 * s, 0, 40 * s, 0, 120 * s, 80 * s), "edit changed pixels")
		}
		_, uerr := undo(v)
		testing.expect_value(t, uerr, Error.None)
		testing.expect_value(t, document.document_text(editor.engine_doc(eng)), doc_before)
		testing.expect_value(t, eng.selection, sel_before)
		testing.expect_value(t, prepare(v, p), Error.None)
		img4, ok4 := render(t, &h, p)
		if ok4 && ok2 {
			testing.expect(t, mem.compare(img2.pixels, img4.pixels) == 0, "history restore repaints the earlier frame")
		}
		// a third frame without changes is identical (deterministic)
		testing.expect(t, !needs_redraw(v, p))
		img5, ok5 := render(t, &h, p)
		if ok4 && ok5 {
			testing.expect(t, mem.compare(img4.pixels, img5.pixels) == 0)
		}
		for im in ([]^Image{&img0, &img1, &img2, &img3, &img4, &img5}) {
			if im.pixels != nil {
				image_destroy(im)
			}
		}
		harness_destroy(&h)
	}
}

@(private = "file")
point_at_row :: proc(h: ^Harness, row: uint, off: uint) -> ui.Point {
	src := document.document_line_text(editor.engine_doc(&h.eng), row)
	x, _ := shaper_measure(&h.view.ctx, row, src, off)
	top, bh := row_band(&h.eng.hm, h.view.content.top, h.eng.scroll_top, row)
	return ui.Point{h.view.content.left + x, top + bh / 2}
}

@(test)
test_gpu_scale_switch_matches_fresh_view :: proc(t: ^testing.T) {
	a: Harness
	if !harness_init(t, &a, "Switch\nscale\n\n") {return}
	defer harness_destroy(&a)
	p1 := params_for(160, 80, 1)
	p2 := params_for(160, 80, 2)
	if !testing.expect_value(t, prepare(&a.view, p1), Error.None) {return}
	img1, ok1 := render(t, &a, p1)
	if !ok1 {return}
	defer image_destroy(&img1)
	shaped := a.view.stats.shaped
	// identical logical size, new pixel extent: presentation is invalid immediately
	testing.expect(t, needs_redraw(&a.view, p2))
	testing.expect(t, !geometry_fresh(&a.view, p2))
	testing.expect_value(t, prepare(&a.view, p2), Error.None)
	testing.expect_value(t, a.view.stats.shaped, shaped) // reshaped nothing
	img2, ok2 := render(t, &a, p2)
	if !ok2 {return}
	defer image_destroy(&img2)
	testing.expect_value(t, img2.w, 320)

	b: Harness
	if !harness_init(t, &b, "Switch\nscale\n\n") {return}
	defer harness_destroy(&b)
	testing.expect_value(t, prepare(&b.view, p2), Error.None)
	fresh, okf := render(t, &b, p2)
	if !okf {return}
	defer image_destroy(&fresh)
	testing.expect(t, mem.compare(img2.pixels, fresh.pixels) == 0, "a switched view equals a fresh 2x view")

	// and back again
	testing.expect_value(t, prepare(&a.view, p1), Error.None)
	back, okb := render(t, &a, p1)
	if okb {
		testing.expect(t, mem.compare(img1.pixels, back.pixels) == 0, "2x -> 1x repaints the original 1x frame")
		image_destroy(&back)
	}
}

@(test)
test_encode_validation_and_frame_tokens :: proc(t: ^testing.T) {
	lim := limits_default()
	lim.max_pending = 3
	h: Harness
	if !harness_init(t, &h, "tokens\nand targets", lim) {return}
	defer harness_destroy(&h)
	p := params_for(160, 80, 1)
	v := &h.view

	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	color: gt.Color
	if !testing.expect_value(t, gt.make_color(&h.fixture, &color, p.pixels, .Private), gt.Status.Ok) {return}
	defer assert(gt.release_color(&color) == .Ok)
	good := gt.target(&color)
	// Use genuine mismatched attachments, including a descriptor with none.
	check: gt.Command
	if !testing.expect_value(t, gt.begin(&h.fixture, &check, &color, p.pixels), gt.Status.Ok) {return}
	defer assert(gt.discard(&check) == .Ok)
	cmd := gt.handle(&check)
	valid, st := gt.pass(&check, .Clear)
	if !testing.expect_value(t, st, gt.Status.Ok) {return}
	cases := [4]gt.Diagnostic_Kind{.BGRA, .RGBA, .Sample_Only, .Missing}
	owners: [4]gt.Diagnostic_Pass
	descs: [4]^gpu.Pass
	defer {
		for &owner in owners {assert(gt.release_diagnostic_pass(&owner) == .Ok)}
	}
	for kind, i in cases {
		size := p.pixels
		if kind == .BGRA {size *= 2}
		st = gt.make_diagnostic_pass(&h.fixture, &owners[i], size, kind)
		if !testing.expect_value(t, st, gt.Status.Ok) {return}
		descs[i], st = gt.diagnostic_pass(&owners[i], &check)
		if !testing.expect_value(t, st, gt.Status.Ok) {return}
	}
	big := gpu.color_target(descs[0])

	// nothing prepared yet
	_, err := encode(v, cmd, valid, good)
	testing.expect_value(t, err, Error.Not_Prepared)
	if !testing.expect_value(t, prepare(v, p), Error.None) {return}

	_, err = encode(v, nil, valid, good)
	testing.expect_value(t, err, Error.Bad_Input)
	_, err = encode(v, cmd, descs[0], big) // 2x extents against a 1x frame
	testing.expect_value(t, err, Error.Stale_Target)
	_, err = encode(v, cmd, descs[1], gpu.color_target(descs[1]))
	testing.expect_value(t, err, Error.Target_Mismatch)
	_, err = encode(v, cmd, descs[2], gpu.color_target(descs[2]))
	testing.expect_value(t, err, Error.Target_Mismatch)
	_, err = encode(v, cmd, valid, big) // attachment 0 is not the target
	testing.expect_value(t, err, Error.Target_Mismatch)
	_, err = encode(v, cmd, descs[3], good) // no attachment
	testing.expect_value(t, err, Error.Target_Mismatch)
	testing.expect_value(t, pending_frames(v), 0)
	testing.expect(t, v.present_dirty, "a rejected encode keeps presentation dirty")

	assert(gt.discard(&check) == .Ok)
	submit :: proc(t: ^testing.T, h: ^Harness, color: ^gt.Color) -> (Frame_Token, bool) {
		tok, e, done := submit_color(t, h, color, {160, 80})
		if !testing.expect_value(t, e, Error.None) {return {}, false}
		if !testing.expect(t, done, "GPU completion") {
			frame_complete(&h.view, tok, false)
			return {}, false
		}
		return tok, true
	}
	tok1, ok1 := submit(t, &h, &color)
	if !ok1 {return}
	testing.expect_value(t, pending_frames(v), 1)
	// damage after the encode: a late completion must not clear it
	invalidate(v)
	tok2, ok2 := submit(t, &h, &color)
	if !ok2 {return}
	frame_complete(v, tok1, true)
	testing.expect(t, v.present_dirty, "an older frame cannot clear newer damage")
	frame_complete(v, tok2, true)
	testing.expect(t, !v.present_dirty)
	testing.expect_value(t, pending_frames(v), 0)
	// a GPU failure requests a redraw
	tok3, ok3 := submit(t, &h, &color)
	if !ok3 {return}
	frame_complete(v, tok3, false)
	testing.expect(t, v.present_dirty && needs_redraw(v, p))

	// the pending-submission bound
	toks: [3]Frame_Token
	for i in 0 ..< 3 {
		tk, okk := submit(t, &h, &color)
		if !okk {return}
		toks[i] = tk
	}
	frame_complete(v, Frame_Token{}, true)
	testing.expect_value(t, pending_frames(v), len(toks))
	_, err, _ = submit_color(t, &h, &color, p.pixels)
	testing.expect_value(t, err, Error.Too_Many_Pending)
	for tk in toks {
		frame_complete(v, tk, true)
	}
	testing.expect_value(t, pending_frames(v), 0)

	// suspended frames are not encoded
	zero := params_for(160, 80, 1)
	zero.logical = {0, 0}
	testing.expect_value(t, prepare(v, zero), Error.Suspended)
	_, err, _ = submit_color(t, &h, &color, p.pixels)
	testing.expect_value(t, err, Error.Suspended)
}

// Wait for GPU completion while leaving token retirement to the caller.
submit_color :: proc(t: ^testing.T, h: ^Harness, color: ^gt.Color, size: [2]int) -> (tok: Frame_Token, err: Error, completed: bool) {
	NS.scoped_autoreleasepool()
	work: gt.Command
	if !testing.expect_value(t, gt.begin(&h.fixture, &work, color, size), gt.Status.Ok) {
		return {}, .Not_Ready, false
	}
	submitted := false
	defer {
		if submitted {
			assert(gt.close(&work) == .Ok)
		} else {
			assert(gt.discard(&work) == .Ok)
		}
	}
	pass, st := gt.pass(&work, .Clear)
	if !testing.expect_value(t, st, gt.Status.Ok) {return {}, .Not_Ready, false}
	tok, err = encode(&h.view, gt.handle(&work), pass, gt.target(color))
	if err != .None {return tok, err, false}
	if !testing.expect_value(t, gt.commit(&work), gt.Status.Ok) {return tok, .Not_Ready, false}
	submitted = true
	return tok, .None, gt.wait(&work) == .Ok
}
