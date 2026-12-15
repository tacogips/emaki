#+build darwin
#+test
package metalview

// Decoration geometry and real Metal readback (style_docs/design.md invariants 3 and 4,
// acceptance rows "Mapping and metrics" and "Real Metal"). Geometry tests compare the
// committed overlay with positions measured from the very shaped lines; readback tests
// render the committed frame to a private BGRA target at 1x and 2x and sample pixels.
// A missing GPU fails these tests: that is an unverified check, not a pass.

import "core:math"
import "core:testing"
import "../decor"
import "../document"
import "../editor"
import hl "../highlight"
import text "../../vendor/gekko/text"
import ui "../../vendor/gekko/ui"

@(private = "file")
pt_near :: proc(t: ^testing.T, got: [4]int, want: [3]int, what: string, tol := 3) -> bool {
	for i in 0 ..< 3 {
		if abs(got[i] - want[i]) > tol {
			testing.expectf(t, false, "%s: got %v want %v", what, got, want)
			return false
		}
	}
	return true
}

// Straight-alpha `c` composited over opaque `bg`.
@(private = "file")
pt_over :: proc(bg: [3]int, c: [4]f32) -> [3]int {
	a := f64(c[3])
	ch :: proc(b: int, c: f32, a: f64) -> int {
		return int(math.floor(f64(b) * (1 - a) + f64(c) * 255 * a + 0.5))
	}
	return {ch(bg[0], c[0], a), ch(bg[1], c[1], a), ch(bg[2], c[2], a)}
}

@(private = "file")
pt_rgb :: proc(c: [4]f32) -> [3]int {
	return {int(math.floor(f64(c[0]) * 255 + 0.5)), int(math.floor(f64(c[1]) * 255 + 0.5)), int(math.floor(f64(c[2]) * 255 + 0.5))}
}

@(private = "file")
pt_white := [3]int{255, 255, 255}

// x of source byte `off` of ASCII row `row` on its shaped line (identity display map).
@(private = "file")
pt_x :: proc(t: ^testing.T, h: ^Harness, row: uint, off: int) -> f64 {
	line := row_line(&h.view, row)
	if !testing.expect(t, line != nil, "row resident") {
		return 0
	}
	c, err := text.caret_at(line, off, .Primary)
	testing.expect_value(t, err, text.Error.None)
	return c.x
}

// ---- geometry ----------------------------------------------------------------------------

@(test)
test_paint_line_gutter_and_marker_geometry :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "one\ntwo\nthree\n") {return}
	defer harness_destroy(&h)
	teal := [4]f32{0, 0.5, 0.5, 1}
	yellow := [4]f32{1, 1, 0, 1}
	red := [4]f32{1, 0, 0, 1}
	fmts := []decor.Line_Format {
		{
			pos = 4, // row 1
			style = decor.Line_Format_Style {
				background = teal,
				gutter_background = yellow,
				bar_color = red,
				bar_width = f32(3),
				gutter_marker = decor.Gutter_Marker{text = "!", color = red},
			},
		},
	}
	testing.expect_value(t, editor.engine_set_line_formats(&h.eng, "f", fmts), editor.Error.None)
	p := params_for(240, 100, 1)
	if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
	gutter, lines, marks, fg := overlay_quads(&h.view)
	testing.expect_value(t, len(marks), 0)
	testing.expect_value(t, len(fg), 0)
	if testing.expect_value(t, len(lines), 1) {
		b := lines[0].bounds
		testing.expect(t, close_to(b.x, 40, 1e-4) && close_to(b.y, 20, 1e-4) && close_to(b.width, 200, 1e-4) && close_to(b.height, 20, 1e-4))
		testing.expect_value(t, lines[0].rgba, teal)
		testing.expect_value(t, lines[0].clip, lines[0].bounds)
	}
	if testing.expect_value(t, len(gutter), 2) {
		fill, bar := gutter[0].bounds, gutter[1].bounds
		testing.expect(t, close_to(fill.x, 0, 1e-4) && close_to(fill.y, 20, 1e-4) && close_to(fill.width, 40, 1e-4) && close_to(fill.height, 20, 1e-4))
		testing.expect(t, close_to(bar.x, 0, 1e-4) && close_to(bar.width, 3, 1e-4) && close_to(bar.height, 20, 1e-4))
		testing.expect_value(t, gutter[0].rgba, yellow)
		testing.expect_value(t, gutter[1].rgba, red)
	}
	testing.expect_value(t, marker_count(&h.view), 1)
	if len(h.view.draws) > 0 && len(h.view.markers) > 0 {
		last := h.view.draws[len(h.view.draws) - 1]
		testing.expect(t, last.sprite == &h.view.markers[0].sprite, "the marker label is the last sprite draw")
	}

	// an unchanged frame reuses the marker label: no new shape or upload
	shaped, uploaded := h.view.stats.label_shaped, h.view.stats.label_uploaded
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect_value(t, h.view.stats.label_shaped, shaped)
	testing.expect_value(t, h.view.stats.label_uploaded, uploaded)
	testing.expect_value(t, marker_count(&h.view), 1)

	// clearing the owner drops the overlay and the label
	testing.expect_value(t, editor.engine_clear_line_formats(&h.eng, "f"), editor.Error.None)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	gutter, lines, marks, fg = overlay_quads(&h.view)
	testing.expect_value(t, len(gutter) + len(lines) + len(marks) + len(fg), 0)
	testing.expect_value(t, marker_count(&h.view), 0)
}

@(test)
test_paint_mark_geometry_is_measured_from_the_shaped_line :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "hello world\n") {return}
	defer harness_destroy(&h)
	magenta := [4]f32{1, 0, 1, 1}
	yellow := [4]f32{1, 1, 0, 1}
	red := [4]f32{1, 0, 0, 1}
	blue := [4]f32{0, 0, 1, 1}
	set := []decor.Mark {
		{from = 0, to = 5, style = decor.Mark_Style{background = magenta}},
		{from = 6, to = 11, style = decor.Mark_Style{underline = decor.Underline{color = red, thickness = 2}, strike = blue}},
		{from = 5, to = 5, style = decor.Mark_Style{background = yellow, min_width = f32(6)}}, // width-bearing point
	}
	testing.expect_value(t, editor.engine_set_marks(&h.eng, "o", set), editor.Error.None)
	p := params_for(240, 100, 1)
	if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
	_, _, marks, fg := overlay_quads(&h.view)
	x0, x5, x6, x11 := pt_x(t, &h, 0, 0), pt_x(t, &h, 0, 5), pt_x(t, &h, 0, 6), pt_x(t, &h, 0, 11)
	// canonical ordinal order merges the span and the point
	if testing.expect_value(t, len(marks), 2) {
		testing.expect(t, close_to(marks[0].bounds.x, 40 + x0, 1e-3), "span background starts at the measured x")
		testing.expect(t, close_to(marks[0].bounds.width, x5 - x0, 1e-3), "span background spans the measured width")
		testing.expect_value(t, marks[0].rgba, magenta)
		testing.expect(t, close_to(marks[1].bounds.x, 40 + x5, 1e-3), "point sits at its measured x")
		testing.expect(t, close_to(marks[1].bounds.width, 6, 1e-3), "positive min_width gives the point its width")
		testing.expect_value(t, marks[1].rgba, yellow)
	}
	if testing.expect_value(t, len(fg), 2) {
		testing.expect(t, close_to(fg[0].bounds.x, 40 + x6, 1e-3) && close_to(fg[0].bounds.width, x11 - x6, 1e-3))
		testing.expect(t, close_to(fg[0].bounds.height, 2, 1e-4), "underline thickness")
		testing.expect_value(t, fg[0].rgba, red)
		testing.expect(t, close_to(fg[1].bounds.height, 1, 1e-4), "strike thickness")
		testing.expect_value(t, fg[1].rgba, blue)
		testing.expect(t, fg[1].bounds.y < fg[0].bounds.y, "the strike runs above the underline")
	}
}

@(test)
test_paint_owner_order_and_clipping_follow_canonical_precedence :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "r0\nr1\nr2\nr3\nr4\nr5\nr6\nr7\n") {return}
	defer harness_destroy(&h)
	red := [4]f32{1, 0, 0, 1}
	green := [4]f32{0, 1, 0, 1}
	// owner "b" is stored first but orders after "a" (ascending owner bytes)
	whole := []decor.Mark{{from = 0, to = 23, style = decor.Mark_Style{background = green}}}
	part := []decor.Mark{{from = 0, to = 2, style = decor.Mark_Style{background = red}}}
	testing.expect_value(t, editor.engine_set_marks(&h.eng, "b", whole), editor.Error.None)
	testing.expect_value(t, editor.engine_set_marks(&h.eng, "a", part), editor.Error.None)
	p := params_for(240, 100, 1)
	p.viewport = ui.Rect{0, 0, 240, 30} // clips the second row at y = 30
	if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
	_, _, marks, _ := overlay_quads(&h.view)
	// row 0: a (red) then b (green); row 1: b (green) clipped to the viewport; row 2 is clipped away
	if testing.expect_value(t, len(marks), 3) {
		testing.expect_value(t, marks[0].rgba, red)
		testing.expect_value(t, marks[1].rgba, green)
		testing.expect_value(t, marks[2].rgba, green)
		testing.expect(t, close_to(marks[2].bounds.y, 20, 1e-4) && close_to(marks[2].bounds.height, 10, 1e-4), "clipped to the viewport")
	}
	for q in marks {
		testing.expect(t, q.bounds.y >= 0 && q.bounds.y + q.bounds.height <= 30 + 1e-4)
		testing.expect(t, q.bounds.x >= 40 - 1e-4, "never into the gutter")
	}
	// a partial scroll clips the first row at the content top
	editor.engine_scroll_to(&h.eng, 10)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	_, _, marks, _ = overlay_quads(&h.view)
	if len(marks) > 0 {
		testing.expect(t, close_to(marks[0].bounds.y, 0, 1e-4), "the cut row starts at the content top")
		testing.expect(t, marks[0].bounds.height <= 10 + 1e-4)
	}
}

@(test)
test_paint_composition_strip_moves_without_an_edit :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "abcdef\n") {return}
	defer harness_destroy(&h)
	p := params_for(240, 100, 1)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	_, _, _, fg := overlay_quads(&h.view)
	testing.expect_value(t, len(fg), 0)
	pal, perr := editor.engine_palette(&h.eng)
	if !testing.expect_value(t, perr, editor.Error.None) {return}
	rev := h.eng.revision

	editor.engine_set_composition(&h.eng, document.Range{from = 0, to = 2}, true)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	_, _, _, fg = overlay_quads(&h.view)
	x0, x2 := pt_x(t, &h, 0, 0), pt_x(t, &h, 0, 2)
	if testing.expect_value(t, len(fg), 1) {
		testing.expect(t, close_to(fg[0].bounds.x, 40 + x0, 1e-3) && close_to(fg[0].bounds.width, x2 - x0, 1e-3))
		testing.expect_value(t, fg[0].rgba, pal.composition)
	}

	editor.engine_set_composition(&h.eng, document.Range{from = 2, to = 5}, true)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	_, _, _, fg = overlay_quads(&h.view)
	x5 := pt_x(t, &h, 0, 5)
	if testing.expect_value(t, len(fg), 1) {
		testing.expect(t, close_to(fg[0].bounds.x, 40 + x2, 1e-3) && close_to(fg[0].bounds.width, x5 - x2, 1e-3))
	}
	testing.expect_value(t, h.eng.revision, rev) // composition moved without a text edit

	editor.engine_set_composition(&h.eng, {}, false)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	_, _, _, fg = overlay_quads(&h.view)
	testing.expect_value(t, len(fg), 0)
}

// ---- metrics parity ------------------------------------------------------------------------

@(test)
test_paint_decorated_rows_keep_text_metrics_identical :: proc(t: ^testing.T) {
	src := "a\tb é中ffi\nline two\r\nlone\rcr\n"
	plain, deco: Harness
	if !harness_init(t, &plain, src) {return}
	defer harness_destroy(&plain)
	if !harness_init(t, &deco, src) {return}
	defer harness_destroy(&deco)

	red := [4]f32{1, 0, 0, 1}
	marks := []decor.Mark {
		{from = 5, to = 9, style = decor.Mark_Style{color = red, background = red}}, // interior start (inside the e-acute)
		{from = 1, to = 3, style = decor.Mark_Style{underline = decor.Underline{color = red, thickness = 1}}}, // tab
		{from = 9, to = 12, style = decor.Mark_Style{strike = red, opacity = f32(0.5)}}, // ligature
		{from = 4, to = 4, style = decor.Mark_Style{background = red, min_width = f32(3)}},
	}
	testing.expect_value(t, editor.engine_set_marks(&deco.eng, "m", marks), editor.Error.None)
	fmts := []decor.Line_Format{{pos = 0, style = decor.Line_Format_Style{color = red, background = red, opacity = f32(0.5)}}}
	testing.expect_value(t, editor.engine_set_line_formats(&deco.eng, "l", fmts), editor.Error.None)
	editor.engine_set_composition(&deco.eng, document.Range{from = 4, to = 9}, true)

	p := params_for(240, 100, 1)
	testing.expect_value(t, prepare(&plain.view, p), Error.None)
	testing.expect_value(t, prepare(&deco.view, p), Error.None)
	testing.expect_value(t, deco.view.stats.shaped, plain.view.stats.shaped)
	for row in 0 ..< uint(4) {
		a, b := row_entry(&plain.view, row), row_entry(&deco.view, row)
		if !testing.expect(t, a != nil && b != nil) {return}
		testing.expect_value(t, b.line.text, a.line.text)
		testing.expect_value(t, b.line.metrics, a.line.metrics)
		testing.expect_value(t, len(b.line.stops), len(a.line.stops))
		for i in 0 ..< min(len(a.line.stops), len(b.line.stops)) {
			testing.expect_value(t, b.line.stops[i], a.line.stops[i])
		}
		testing.expect_value(t, len(b.dmap.pairs), len(a.dmap.pairs))
		for i in 0 ..< min(len(a.dmap.pairs), len(b.dmap.pairs)) {
			testing.expect_value(t, b.dmap.pairs[i], a.dmap.pairs[i])
		}
		for xi in 0 ..< 40 {
			x := f64(xi) * 2.5
			ca, ea := text.hit_test(&a.line, x)
			cb, eb := text.hit_test(&b.line, x)
			testing.expect_value(t, eb, ea)
			testing.expect_value(t, cb.byte_offset, ca.byte_offset)
		}
	}
	// the decorated frame did draw something, so the parity above is not vacuous
	gutter, lines, mk, fg := overlay_quads(&deco.view)
	testing.expect(t, len(gutter) + len(lines) + len(mk) + len(fg) > 0)
}

// ---- readback ------------------------------------------------------------------------------

@(test)
test_paint_gpu_decorations_order_and_clipping_1x_2x :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		h: Harness
		if !harness_init(t, &h, "hello world\nsecond row\nthird\n") {return}
		teal := [4]f32{0, 0.6, 0.6, 1}
		yellow := [4]f32{1, 1, 0, 1}
		red := [4]f32{1, 0, 0, 1}
		magenta := [4]f32{1, 0, 1, 1}
		blue := [4]f32{0, 0, 1, 1}
		fmts := []decor.Line_Format{{pos = 12, style = decor.Line_Format_Style{background = teal, gutter_background = yellow, bar_color = red, bar_width = f32(3)}}}
		marks := []decor.Mark {
			{from = 0, to = 5, style = decor.Mark_Style{background = magenta}},
			{from = 6, to = 11, style = decor.Mark_Style{underline = decor.Underline{color = blue, thickness = 2}}},
		}
		testing.expect_value(t, editor.engine_set_line_formats(&h.eng, "f", fmts), editor.Error.None)
		testing.expect_value(t, editor.engine_set_marks(&h.eng, "m", marks), editor.Error.None)
		p := params_for(240, 100, scale)
		if !testing.expect_value(t, prepare(&h.view, p), Error.None) {
			harness_destroy(&h)
			return
		}
		s := scale
		img, ok := render(t, &h, p)
		if !ok {
			harness_destroy(&h)
			return
		}
		_, _, mq, fq := overlay_quads(&h.view)
		if len(mq) > 0 && len(fq) > 0 {
			// mark background: first pixel row of the band is ink-free
			q := mq[0].bounds
			pt_near(t, px(img, int((q.x + q.width / 2) * f64(s)), int(q.y * f64(s))), pt_rgb(magenta), "mark background")
			// underline strip drawn after the glyphs
			u := fq[0].bounds
			pt_near(t, px(img, int((u.x + u.width / 2) * f64(s)), int((u.y + u.height / 2) * f64(s))), pt_rgb(blue), "underline strip")
		} else {
			testing.expect(t, false, "overlay quads present")
		}
		// line background right of the text, gutter fill and bar on row 1
		pt_near(t, px(img, 220 * s, 30 * s), pt_rgb(teal), "line background")
		pt_near(t, px(img, 8 * s, 30 * s), pt_rgb(yellow), "gutter background")
		pt_near(t, px(img, 1 * s, 30 * s), pt_rgb(red), "gutter bar")
		pt_near(t, px(img, 230 * s, 90 * s), pt_white, "outside decorations")
		testing.expect_value(t, img.w, 240 * s)
		image_destroy(&img)

		// surface -> line background -> selection -> mark background: select everything
		_, _ = select_all(&h.view)
		testing.expect_value(t, prepare(&h.view, p), Error.None)
		sel, sok := render(t, &h, p)
		if sok {
			sc := h.view.style.editor.selection
			_, _, mq2, _ := overlay_quads(&h.view)
			pt_near(t, px(sel, 45 * s, 20 * s), pt_over(pt_rgb(teal), sc), "selection over the line background")
			if testing.expect(t, len(mq2) > 0) {
				q := mq2[0].bounds
				pt_near(t, px(sel, int((q.x + q.width / 2) * f64(s)), int(q.y * f64(s))), pt_rgb(magenta), "mark background above the selection")
			}
			pt_near(t, px(sel, 45 * s, 40 * s), pt_over(pt_white, sc), "selection over the plain surface")
			image_destroy(&sel)
		}
		harness_destroy(&h)
	}
}

@(test)
test_paint_gpu_composition_and_viewport_clip_1x_2x :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		h: Harness
		if !harness_init(t, &h, "abcdef\nsecond\n") {return}
		editor.engine_set_composition(&h.eng, document.Range{from = 1, to = 4}, true)
		pal, perr := editor.engine_palette(&h.eng)
		if !testing.expect_value(t, perr, editor.Error.None) {
			harness_destroy(&h)
			return
		}
		red := [4]f32{1, 0, 0, 1}
		// a background wider than the viewport must be clipped at its right edge
		wide := []decor.Mark{{from = 7, to = 13, style = decor.Mark_Style{background = red}}}
		testing.expect_value(t, editor.engine_set_marks(&h.eng, "w", wide), editor.Error.None)
		p := params_for(100, 60, scale)
		p.viewport = ui.Rect{0, 0, 70, 60} // clips the content at x = 70
		if !testing.expect_value(t, prepare(&h.view, p), Error.None) {
			harness_destroy(&h)
			return
		}
		img, ok := render(t, &h, p)
		if ok {
			_, _, mq, fq := overlay_quads(&h.view)
			if testing.expect_value(t, len(fq), 1) {
				u := fq[0].bounds
				pt_near(t, px(img, int((u.x + u.width / 2) * f64(scale)), int((u.y + u.height / 2) * f64(scale))), pt_rgb(pal.composition), "composition strip")
			}
			if testing.expect_value(t, len(mq), 1) {
				q := mq[0].bounds
				testing.expect(t, q.x + q.width <= 70 + 1e-4, "background clipped to the viewport")
				pt_near(t, px(img, int((q.x + 1) * f64(scale)), int(q.y * f64(scale))), pt_rgb(red), "clipped background")
			}
			pt_near(t, px(img, 80 * scale, 30 * scale), pt_white, "clear color outside the viewport clip")
			image_destroy(&img)
		}
		harness_destroy(&h)
	}
}

@(private = "file")
pt_count_hue :: proc(img: Image, x0, y0, x1, y1: int, red_dominant: bool) -> int {
	n := 0
	for y in y0 ..< min(y1, img.h) {
		for x in x0 ..< min(x1, img.w) {
			c := px(img, x, y)
			if red_dominant {
				if c[0] - max(c[1], c[2]) > 60 {n += 1}
			}
		}
	}
	return n
}

@(test)
test_paint_gpu_palette_override_and_removed_tag_1x_2x :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		pal: decor.Palette
		if !testing.expect_value(t, decor.palette_init_default(&pal), decor.Error.None) {return}
		defer decor.palette_destroy(&pal)
		testing.expect_value(t, decor.palette_set_token(&pal, hl.TAG_KEYWORD, [4]f32{1, 0, 0, 1}), decor.Error.None)
		cfg := editor.config_default()
		cfg.palette = &pal

		src := "fn a() {}\n"
		over, def, gone, plain: Harness
		p := params_for(160, 40, scale)
		render_with :: proc(t: ^testing.T, h: ^Harness, src: string, path: string, p: Prepare_Params, cfg: editor.Config) -> (Image, bool) {
			if !harness_init(t, h, src, {}, context.allocator, cfg) {return {}, false}
			if len(path) > 0 {
				testing.expect_value(t, syntax_bind(&h.view, path), Error.None)
			}
			if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return {}, false}
			return render(t, h, p)
		}
		oimg, ook := render_with(t, &over, src, "a.rs", p, cfg)
		dimg, dok := render_with(t, &def, src, "a.rs", p, {})
		// the keyword is removed from a second palette: "fn" must paint as base ink
		testing.expect(t, decor.palette_remove_token(&pal, hl.TAG_KEYWORD))
		gimg, gok := render_with(t, &gone, src, "a.rs", p, cfg)
		pimg, pok := render_with(t, &plain, src, "", p, {})
		if ook && dok && gok && pok {
			x0, x1 := 40 * scale, 52 * scale // the two "fn" cells
			reds := pt_count_hue(oimg, x0, 0, x1, 20 * scale, true)
			testing.expect(t, reds > 0, "the configured keyword color reaches the pixels")
			testing.expect_value(t, pt_count_hue(dimg, x0, 0, x1, 20 * scale, true), 0)
			testing.expect_value(t, pt_count_hue(gimg, x0, 0, x1, 20 * scale, true), 0)
			differs := 0
			same := 0
			for y in 0 ..< 20 * scale {
				for x in x0 ..< x1 {
					a, b, c := px(gimg, x, y), px(pimg, x, y), px(dimg, x, y)
					if abs(a[0] - b[0]) <= 2 && abs(a[1] - b[1]) <= 2 && abs(a[2] - b[2]) <= 2 {same += 1}
					if abs(c[0] - b[0]) > 20 || abs(c[1] - b[1]) > 20 || abs(c[2] - b[2]) > 20 {differs += 1}
				}
			}
			// a removed tag is plaintext ink (the rest of the row may take the styled raster
			// path, so allow a small antialiasing tolerance rather than exact equality)
			testing.expect(t, same * 100 >= (x1 - x0) * 20 * scale * 95, "removed tag paints as base ink")
			testing.expect(t, differs > 0, "the default keyword color differs from plaintext")
		}
		if ook {image_destroy(&oimg)}
		if dok {image_destroy(&dimg)}
		if gok {image_destroy(&gimg)}
		if pok {image_destroy(&pimg)}
		harness_destroy(&over)
		harness_destroy(&def)
		harness_destroy(&gone)
		harness_destroy(&plain)
	}
}

@(test)
test_paint_gpu_vim_shapes_and_a_caret_colored_decoration :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		h: Harness
		cfg := editor.config_default()
		cfg.vim_enabled = true
		if !harness_init(t, &h, "abcdef\nsecond\n", {}, context.allocator, cfg) {return}
		// a point decoration with the caret color and width, drawn before the real caret
		caret := h.view.style.editor.caret
		deco := []decor.Mark{{from = 3, to = 3, style = decor.Mark_Style{background = caret, min_width = f32(h.view.style.editor.caret_width)}}}
		testing.expect_value(t, editor.engine_set_marks(&h.eng, "d", deco), editor.Error.None)
		p := params_for(240, 100, scale)
		testing.expect_value(t, prepare(&h.view, p), Error.None)
		_, _ = pointer_down(&h.view, ui.Point{41, 10}, false)
		_, _ = pointer_up(&h.view, ui.Point{41, 10})
		keys := [3]string{"escape", "i", "d"}
		shapes := [3]string{"Block", "Bar", "Underline"}
		for k in 0 ..< 3 {
			if k > 0 {
				// Normal -> Insert (Bar); Escape then d -> Operator_Pending (Underline)
				if keys[k] == "d" {
					_, _, _, _ = editor.engine_handle_vim_key(&h.eng, "escape", false)
				}
				_, _, _, kerr := editor.engine_handle_vim_key(&h.eng, keys[k], false)
				testing.expect_value(t, kerr, editor.Error.None)
			}
			if !testing.expect_value(t, prepare(&h.view, p), Error.None) {break}
			img, ok := render(t, &h, p)
			if !ok {break}
			if testing.expectf(t, h.view.caret_set, "a shaped caret for %s", shapes[k]) {
				cq := h.view.caret_quad
				x0 := 40 + pt_x(t, &h, 0, 0)
				testing.expectf(t, close_to(cq.x, x0, 1.01), "%s is the real caret at x %v, not the decoration (got %v)", shapes[k], x0, cq.x)
				sx, sy := int((cq.x + 0.5) * f64(scale)), int(cq.y * f64(scale))
				want := pt_over(pt_white, {0, 0, 0, 1})
				if k == 0 {
					want = pt_over(pt_white, {0, 0, 0, VIM_BLOCK_ALPHA})
				}
				if k == 2 {
					sy = int((cq.y + cq.height / 2) * f64(scale))
				}
				pt_near(t, px(img, sx, sy), want, shapes[k])
			}
			image_destroy(&img)
		}
		harness_destroy(&h)
	}
}
