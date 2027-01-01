#+build darwin
#+test
package rich_paint

// Round 5 acceptance tests (review-r4.md R4-4, groups 1-3): readbacks of real
// rich_layout.build views (alignment, justification, mixed point sizes, overlapping sized
// rows, leading block + gutter, wide line numbers), caret shapes and z-order, and
// patterned media that is cropped by the viewport with encoder state handed between
// panels. Every test renders offscreen on the real device at 1x and 2x.

import "core:math"
import "core:testing"
import d "../document"
import r "../rich"
import rl "../rich_layout"
import t_ "../typography"
import gm "../../vendor/gekko/gpu"

// ---------------------------------------------------------------------------
// Helpers

// build_content shapes `content` with Helvetica inside `viewport` (wrap width = viewport
// width). Spans, block alignment, elements and the selection all come from `content`.
build_content :: proc(
	tt: ^testing.T,
	l: ^Layout,
	content: rl.Content,
	viewport: rl.IRect,
	cursor := rl.Cursor.Bar,
	size: f32 = 16,
	line_height: f32 = 20,
	scroll_y: f32 = 0,
) -> (
	rl.View,
	bool,
) {
	font, status := t_.named_font("Helvetica")
	if !testing.expect_value(tt, status, t_.Status.Ok) {
		return {}, false
	}
	options := rl.Options {
		inputs = rl.Inputs{viewport = viewport, scroll_y = scroll_y, wrap_width = viewport.w, wrap = true},
		font = t_.Text_Style_Spec{size = size, weight = 400, line_height = line_height, family = font},
		cursor = cursor,
		foreground = rl.Color{0, 0, 0, 1},
	}
	if !testing.expect_value(tt, rl.build(&l.plan, &l.work, content, options), rl.Error.None) {
		return {}, false
	}
	return rl.view(&l.plan), true
}

// ink_bbox is the half-open bounding box of the non-clear pixels inside `b`.
ink_bbox :: proc(img: Image, b: gm.Pixel_Box) -> (x0, y0, x1, y1: int, ok: bool) {
	x0, y0 = max(int), max(int)
	x1, y1 = -1, -1
	for y in max(b.top, 0) ..< min(b.bottom, img.h) {
		for x in max(b.left, 0) ..< min(b.right, img.w) {
			if !is_clear(img, x, y) {
				x0, y0 = min(x0, x), min(y0, y)
				x1, y1 = max(x1, x + 1), max(y1, y + 1)
				ok = true
			}
		}
	}
	return
}

// row_extent is the horizontal extent [lo, hi] of the glyph advances of one row.
row_extent :: proc(row: rl.Row) -> (lo, hi: f32, ok: bool) {
	lo, hi = max(f32), -max(f32)
	for piece in row.pieces {
		for g in piece.glyphs {
			a, b := g.pen.x, g.pen.x + g.advance.x
			lo, hi = min(lo, min(a, b)), max(hi, max(a, b))
			ok = true
		}
	}
	return
}

region_equal :: proc(a, b: Image, box: gm.Pixel_Box) -> bool {
	if a.w != b.w || a.h != b.h {
		return false
	}
	for y in max(box.top, 0) ..< min(box.bottom, a.h) {
		for x in max(box.left, 0) ..< min(box.right, a.w) {
			if pixel(a, x, y) != pixel(b, x, y) {
				return false
			}
		}
	}
	return true
}

row_band :: proc(view: rl.View, index: int, scale: f64, width: int) -> gm.Pixel_Box {
	top := rl.row_top(view, index)
	return gm.Pixel_Box{0, int(f64(top) * scale), width, int(math.ceil(f64(top + view.rows[index].height) * scale))}
}

// ---------------------------------------------------------------------------
// Alignment

@(test)
aligned_rows_paint_at_the_layout_origin_at_both_scales :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	logical := [2]f64{200, 40}
	aligns := [3]r.Block_Align{.Left, .Center, .Right}
	for scale in SCALES {
		s := int(scale)
		lefts: [3]int
		for a, i in aligns {
			lay: Layout
			if !layout_init(tt, &lay) {return}
			defer layout_destroy(&lay)
			content := rl.Content {
				text   = "Hi there",
				blocks = []r.Block_Entry{{line = 0, layout = {align = a}}},
			}
			view, built := build_content(tt, &lay, content, rl.IRect{0, 0, 200, 40})
			if !built {return}
			if !testing.expect_value(tt, len(view.rows), 1) {return}
			lo, hi, has := row_extent(view.rows[0])
			if !testing.expect(tt, has) {return}
			params := default_params(view, logical)
			params.cursor = {} // isolate the glyph ink from the caret
			img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
			if !ok {continue}
			x0, _, x1, _, inked := ink_bbox(img, gm.Pixel_Box{0, 0, img.w, img.h})
			if !testing.expect(tt, inked) {continue}
			lo_px := int(f64(lo) * scale)
			hi_px := int(math.ceil(f64(hi) * scale))
			testing.expectf(tt, x0 >= lo_px - s && x0 <= lo_px + 6 * s, "%v at %vx: ink starts at %d, layout origin %d", a, scale, x0, lo_px)
			testing.expectf(tt, x1 <= hi_px + s && x1 >= hi_px - 6 * s, "%v at %vx: ink ends at %d, layout end %d", a, scale, x1, hi_px)
			lefts[i] = x0
		}
		testing.expectf(tt, lefts[0] < lefts[1] && lefts[1] < lefts[2], "left < center < right at %vx: %v", scale, lefts)
	}
}

@(test)
justified_rows_stretch_to_the_wrap_width_inside_their_row_bands :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	content := rl.Content {
		text   = "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda",
		blocks = []r.Block_Entry{{line = 0, layout = {align = .Justify}}},
	}
	view, built := build_content(tt, &lay, content, rl.IRect{0, 0, 150, 200})
	if !built {return}
	if !testing.expect(tt, len(view.rows) >= 3, "the paragraph must wrap into several rows") {return}
	logical := [2]f64{150, 200}
	for scale in SCALES {
		s := int(scale)
		params := default_params(view, logical)
		params.cursor = {}
		img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
		if !ok {continue}
		stretched := 0
		for row, i in view.rows {
			lo, hi, has := row_extent(row)
			if !has {continue}
			x0, _, x1, _, inked := ink_bbox(img, row_band(view, i, scale, img.w))
			if !testing.expectf(tt, inked, "row %d must leave ink at %vx", i, scale) {continue}
			lo_px := int(f64(lo) * scale)
			hi_px := int(math.ceil(f64(hi) * scale))
			testing.expectf(tt, x0 >= lo_px - s, "row %d: ink starts at %d before layout %d", i, x0, lo_px)
			testing.expectf(tt, x1 <= hi_px + s && x1 >= hi_px - 6 * s, "row %d: ink ends at %d, layout %d", i, x1, hi_px)
			if i + 1 < len(view.rows) && hi >= 150 - 3 {
				stretched += 1
			}
		}
		testing.expect(tt, stretched >= 1, "at least one justified row must reach the wrap width")
	}
}

// ---------------------------------------------------------------------------
// Mixed point sizes through Rich_Span.font_size

@(test)
sized_span_paints_a_larger_face_on_the_shared_baseline :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	content := rl.Content {
		text  = "small BIG small",
		spans = []r.Rich_Span{{from = 6, to = 9, font_size = r.Opt(f32){true, 32}}},
	}
	view, built := build_content(tt, &lay, content, rl.IRect{0, 0, 300, 120})
	if !built {return}
	has32, has_distinct_size := false, false
	for f in view.faces {
		has32 ||= f.size == 32
		has_distinct_size ||= f.size != view.faces[0].size
	}
	if !testing.expect(tt, has32 && has_distinct_size, "the span must resolve a second, 32 pt face") {return}
	big_lo, big_hi, small_lo, small_hi := max(f32), -max(f32), max(f32), -max(f32)
	big_base, small_base: f32
	for &row, ri in view.rows {
		for &piece, pi in row.pieces {
			for g, gi in piece.glyphs {
				pen := rl.glyph_origin(view, ri, pi, gi)
				if g.bytes.from >= 6 && g.bytes.to <= 9 {
					big_lo, big_hi = min(big_lo, pen.x), max(big_hi, pen.x + g.advance.x)
					big_base = pen.y
				} else if g.bytes.to <= 5 {
					small_lo, small_hi = min(small_lo, pen.x), max(small_hi, pen.x + g.advance.x)
					small_base = pen.y
				}
			}
		}
	}
	if !testing.expect(tt, big_lo < big_hi && small_lo < small_hi) {return}
	logical := [2]f64{300, 120}
	for scale in SCALES {
		s := int(scale)
		params := default_params(view, logical)
		params.cursor = {}
		img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
		if !ok {continue}
		_, by0, _, by1, bok := ink_bbox(img, gm.Pixel_Box{int(f64(big_lo) * scale), 0, int(math.ceil(f64(big_hi) * scale)), img.h})
		_, sy0, _, sy1, sok := ink_bbox(img, gm.Pixel_Box{int(f64(small_lo) * scale), 0, int(math.ceil(f64(small_hi) * scale)), img.h})
		if !testing.expect(tt, bok && sok) {continue}
		testing.expectf(tt, by1 - by0 > sy1 - sy0 + 6 * s, "32 pt ink height %d must exceed the 16 pt height %d at %vx", by1 - by0, sy1 - sy0, scale)
		// Both words sit on the baseline their glyph origins carry (overshoot < 2 pt).
		testing.expectf(tt, abs(by1 - int(f64(big_base) * scale)) <= 2 * s, "big word bottom %d vs baseline %v at %vx", by1, big_base, scale)
		testing.expectf(tt, abs(sy1 - int(f64(small_base) * scale)) <= 2 * s, "small word bottom %d vs baseline %v at %vx", sy1, small_base, scale)
	}
	testing.expect(tt, len(rig.painter.fonts) >= 2, "one CoreText font per distinct face and size")
}

// ---------------------------------------------------------------------------
// Overlapping normal and sized rows

segment_classes :: proc(view: rl.View, sized: []bool) -> []Segment_Class {
	out := make([]Segment_Class, len(view.rows), context.temp_allocator)
	for row, i in view.rows {
		out[i] = Segment_Class{line = row.visual.line, bytes = row.segment, sized = sized[i]}
	}
	return out
}

@(test)
overlapping_rows_follow_the_ordinary_then_sized_draw_order :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	// Line height 12 under 32 pt capitals: the two rows overlap by about half a glyph.
	content := rl.Content {
		text  = "IIIIII\nIIIIII",
		spans = []r.Rich_Span {
			{from = 0, to = 6, color = r.Opt(r.Rgba){true, r.Rgba{1, 0, 0, 1}}},
			{from = 7, to = 13, color = r.Opt(r.Rgba){true, r.Rgba{0, 0, 1, 1}}},
		},
	}
	view, built := build_content(tt, &lay, content, rl.IRect{0, 0, 200, 60}, .Bar, 32, 12)
	if !built {return}
	if !testing.expect_value(tt, len(view.rows), 2) {return}
	testing.expect(tt, rl.row_baseline(view, 1) - rl.row_baseline(view, 0) < 20, "the fixture rows must overlap")
	logical := [2]f64{200, 60}
	for scale in SCALES {
		natural := default_params(view, logical)
		natural.cursor = {}
		img_a, ok_a := render(tt, &rig, logical, scale, []Panel_Case{{view, natural}})
		first_sized := natural
		first_sized.meta.classes = segment_classes(view, []bool{true, false})
		img_b, ok_b := render(tt, &rig, logical, scale, []Panel_Case{{view, first_sized}})
		second_sized := natural
		second_sized.meta.classes = segment_classes(view, []bool{false, true})
		img_c, ok_c := render(tt, &rig, logical, scale, []Panel_Case{{view, second_sized}})
		if !ok_a || !ok_b || !ok_c {continue}
		full := gm.Pixel_Box{0, 0, img_a.w, img_a.h}
		// Row 1 is ordinary and drawn last in A and C; marking row 0 sized moves it on top.
		testing.expect_value(tt, string(img_a.px), string(img_c.px))
		testing.expect(tt, string(img_a.px) != string(img_b.px), "marking a row sized must change the overlap")
		red_a, red_b := count_where(img_a, full, is_red), count_where(img_b, full, is_red)
		blue_a, blue_b := count_where(img_a, full, is_blue), count_where(img_b, full, is_blue)
		testing.expectf(tt, red_b > red_a, "sized red row must win the overlap: red %d -> %d at %vx", red_a, red_b, scale)
		testing.expectf(tt, blue_b < blue_a, "ordinary blue row must lose the overlap: blue %d -> %d at %vx", blue_a, blue_b, scale)
	}
}

// ---------------------------------------------------------------------------
// Leading block + gutter, wide line numbers

GUTTER_STYLE :: Gutter{true, "Helvetica", 16, 20, Color{0.8, 0.8, 0.8, 1}, Color{0, 0, 0.6, 1}}

is_label_blue :: proc(p: [4]int) -> bool {
	return p[2] > p[0] + 60 && p[2] > p[1] + 60
}

@(test)
leading_block_row_is_unlabelled_and_numbers_follow_logical_lines :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	content := rl.Content {
		text     = "￼\nsecond line\nthird 日本語",
		elements = []r.Rich_Element{{id = 1, pos = 0, display = .Block, media = r.Image{"a", "b"}, metrics = {width = 100, height = 30}}},
	}
	view, built := build_content(tt, &lay, content, rl.IRect{40, 0, 160, 120})
	if !built {return}
	block_row, eligible := -1, 0
	for row, i in view.rows {
		if row.block.present {
			block_row = i
		} else if row.visual.wrap_index == 0 {
			eligible += 1
		}
	}
	if !testing.expect(tt, block_row == 0 && eligible == 2, "fixture: a leading block row, then two labelled lines") {return}
	logical := [2]f64{200, 120}
	for scale in SCALES {
		s := int(scale)
		params := default_params(view, logical)
		params.cursor = {}
		params.gutter = GUTTER_STYLE
		of, ok := open_frame(tt, &rig, logical, scale)
		if !ok {return}
		_, perr := prepare_panel(&rig.painter, of.frame, view, &params)
		testing.expect_value(tt, perr, Error.None)
		fr := frame_slabs(&rig, of)
		seam_px := u32(gm.edge_to_pixel(GUTTER_WIDTH, logical.x, fr.pixels.x))
		labels := 0
		for dr in fr.draws {
			if dr.scissor[2] <= seam_px {
				labels += 1
			}
		}
		testing.expect_value(tt, labels, eligible)
		close_frame(&rig, of)

		img, rok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
		if !rok {continue}
		for _, i in view.rows {
			band := row_band(view, i, scale, int(math.ceil(GUTTER_WIDTH * scale)))
			blue := count_where(img, band, is_label_blue)
			if i == block_row {
				testing.expect_value(tt, blue, 0) // the block row consumes a line but has no number
			} else {
				testing.expectf(tt, blue > 6 * s, "row %d must carry a label (blue pixels: %d)", i, blue)
			}
		}
	}
}

@(test)
four_digit_width_line_numbers_clamp_to_the_gutter_edge :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	// 120 one-glyph lines. A 24 pt "100" is 40 pt wide: 40 - advance - 5 < 0 clamps x to 0.
	lines :: 120
	body := make([]u8, lines * 2 - 1)
	defer delete(body)
	for i in 0 ..< lines {
		body[2 * i] = 'x'
		if 2 * i + 1 < len(body) {
			body[2 * i + 1] = '\n'
		}
	}
	view, built := build_content(tt, &lay, rl.Content{text = string(body)}, rl.IRect{40, 0, 160, 2400})
	if !built {return}
	if !testing.expect_value(tt, len(view.rows), lines) {return}
	logical := [2]f64{200, 2400}
	gutter := GUTTER_STYLE
	gutter.size = 24
	gutter.line_height = 28
	fill := int(math.round(0.8 * 255))
	for scale in SCALES {
		s := int(scale)
		params := default_params(view, logical)
		params.cursor = {}
		params.gutter = gutter
		img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
		if !ok {continue}
		gutter_px := int(math.ceil(GUTTER_WIDTH * scale))
		for idx in ([2]int{98, 99}) { // "99" keeps a positive x, "100" clamps to 0
			label_band := row_band(view, idx, scale, gutter_px)
			label := count_where(img, label_band, is_label_blue)
			testing.expectf(tt, label > 10 * s, "label %d must paint inside the gutter (blue pixels: %d)", idx + 1, label)
		}
		// The clamped label never starts left of the gutter: its first column keeps the fill.
		band := row_band(view, 99, scale, gutter_px)
		edge := gm.Pixel_Box{0, band.top, s, band.bottom}
		changed := 0
		for y in edge.top ..< edge.bottom {
			for x in edge.left ..< edge.right {
				p := pixel(img, x, y)
				if abs(p[0] - fill) > 2 || abs(p[1] - fill) > 2 || abs(p[2] - fill) > 2 {
					changed += 1
				}
			}
		}
		testing.expect_value(tt, changed, 0)
		// ... and nothing of the gutter reaches into the text column.
		seam := int(math.ceil(GUTTER_WIDTH * scale - 0.5))
		testing.expect_value(tt, count_where(img, gm.Pixel_Box{seam, band.top, seam + 2 * s, band.bottom}, is_label_blue), 0)
	}
}

// ---------------------------------------------------------------------------
// Caret variants and z-order

box_all :: proc(img: Image, box: gm.Pixel_Box, pred: proc(p: [4]int) -> bool) -> bool {
	n := (box.right - box.left) * (box.bottom - box.top)
	return n > 0 && count_where(img, box, pred) == n
}

@(test)
caret_shapes_paint_over_ink_in_their_exact_boxes :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	logical := [2]f64{100, 40}
	shapes := [3]rl.Cursor{.Bar, .Block, .Underline}
	for shape in shapes {
		lay: Layout
		if !layout_init(tt, &lay) {return}
		defer layout_destroy(&lay)
		view, built := build_content(tt, &lay, rl.Content{text = "WWW"}, rl.IRect{0, 0, 100, 40}, shape)
		if !built {return}
		if !testing.expect_value(tt, len(view.rows), 1) {return}
		caret := rl.row_caret(view, 0)
		if !testing.expect(tt, caret.present) {return}
		c := caret.value
		if shape == .Bar {c.w = 1} // This panel starts at its clip edge.
		for scale in SCALES {
			s := int(scale)
			with_caret := default_params(view, logical)
			with_caret.cursor = Color{1, 0, 0, 1}
			without := with_caret
			without.cursor = {}
			img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, with_caret}})
			bare, bok := render(tt, &rig, logical, scale, []Panel_Case{{view, without}})
			if !ok || !bok {continue}
			box, visible := rect_pixel_box(gm.Rect{f64(c.x), f64(c.y), f64(c.w), f64(c.h)}, logical.x, logical.y, img.w, img.h)
			if !testing.expect(tt, visible) {continue}
			testing.expectf(tt, box_all(img, box, is_red), "%v caret must fill its whole box with the cursor color at %vx", shape, scale)
			// Just outside the box nothing is red.
			ring := gm.Pixel_Box{box.left - 1, box.top - 1, box.right + 1, box.bottom + 1}
			testing.expect_value(tt, count_where(img, ring, is_red), (box.right - box.left) * (box.bottom - box.top))
			switch shape {
			case .Bar:
				testing.expect_value(tt, box.right - box.left, s)
			case .Block:
				// The glyph under the block would be black without the caret; the caret wins.
				testing.expect(tt, count_where(bare, box, is_black) > 0, "the block caret must sit over ink")
				testing.expect_value(tt, count_where(img, box, is_black), 0)
				testing.expect(tt, ink_outside(img, box) > 0, "ink beside the caret stays visible")
			case .Underline:
				testing.expect_value(tt, box.bottom - box.top, 2 * s)
				bottom := int(math.round(f64(rl.row_top(view, 0) + view.rows[0].height) * scale))
				testing.expect(tt, abs(box.bottom - bottom) <= 1, "the underline caret hugs the row bottom")
			}
		}
	}
}

@(test)
marker_edge_carets_fill_the_block_row_height_at_both_edges :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	logical := [2]f64{200, 40}
	edges := [2]uint{0, 3} // marker start, marker end
	for edge in edges {
		lay: Layout
		if !layout_init(tt, &lay) {return}
		defer layout_destroy(&lay)
		content := rl.Content {
			text      = "￼",
			elements  = []r.Rich_Element{{id = 1, pos = 0, display = .Block, media = r.Image{"a", "b"}, metrics = {width = 100, height = 30}}},
			selection = d.Selection{edge, edge},
		}
		view, built := build_content(tt, &lay, content, rl.IRect{0, 0, 200, 40})
		if !built {return}
		carets, at := 0, -1
		for _, i in view.rows {
			if rl.row_caret(view, i).present {
				carets += 1
				at = i
			}
		}
		if !testing.expect_value(tt, carets, 1) {return}
		row := view.rows[at]
		testing.expect(tt, row.block.present, "the marker caret belongs to the block row")
		c := rl.row_caret(view, at).value
		testing.expectf(tt, c.h >= row.height - 0.5, "a marker caret fills the row height (%v of %v)", c.h, row.height)
		for scale in SCALES {
			params := default_params(view, logical)
			params.cursor = Color{1, 0, 0, 1}
			img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
			if !ok {continue}
			box, visible := rect_pixel_box(gm.Rect{f64(c.x), f64(c.y), f64(c.w), f64(c.h)}, logical.x, logical.y, img.w, img.h)
			if !testing.expect(tt, visible) {continue}
			testing.expectf(tt, box_all(img, box, is_red), "marker edge %d caret must be solid at %vx", edge, scale)
			// No provider: everything but the caret stays at the clear color.
			testing.expect_value(tt, ink_outside(img, box), 0)
			if edge == 0 {
				testing.expect(tt, box.left <= 1, "the start caret sits at the left edge of the slot")
			} else {
				// rich_layout sizes block slots to the viewport width (200), not the media width.
				testing.expect(tt, len(view.raw_media) == 1, "one block media slot")
				if len(view.raw_media) == 1 {
					slot := view.raw_media[0].rect
					want := int(math.round(f64(slot.x + slot.w) * scale))
					testing.expect(tt, abs(box.right - want) <= 1, "the end caret sits at the right edge of the slot")
				}
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Patterned media, cropped by the viewport; encoder state across panels

STRIPE :: 10.0

// patterned_draw paints horizontal stripes (red on even bands, blue on odd) anchored at the
// top of the FULL slot. A callback that honors the contract draws the slot unscaled and lets
// the clip crop it, so the stripe phase at the clip edge reveals how much was cropped.
patterned_draw :: proc(user: rawptr, enc: ^gm.Encoder, draw: ^Media_Draw) -> bool {
	log := (^Media_Log)(user)
	request := draw.request
	append(&log.requests, request)
	n := int(request.slot.height / STRIPE)
	quads := make([]gm.Quad, n, context.temp_allocator)
	for k in 0 ..< n {
		color := Color{1, 0, 0, 1} if k % 2 == 0 else Color{0, 0, 1, 1}
		quads[k] = gm.Quad {
			bounds = gm.Rect{request.slot.x, request.slot.y + f64(k) * STRIPE, request.slot.width, STRIPE},
			clip   = request.clip,
			rgba   = color,
		}
	}
	gm.emit_quads(log.rig.renderer, enc, request.logical, request.pixels, quads, nil)
	return true
}

@(test)
patterned_media_cropped_above_the_viewport_keeps_its_source_phase :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	logical := [2]f64{100, 60}
	for scale in SCALES {
		s := int(scale)
		// The slot starts 20 pt above the viewport; the published slot is its visible part.
		raw := []rl.Media{{5, rl.IRect{10, -20, 60, 80}}}
		pub := []rl.Media{{5, rl.IRect{10, 0, 60, 40}}}
		view := synthetic_view(rl.IRect{0, 0, 100, 40}, nil, nil)
		view.media, view.raw_media = pub, raw
		log := Media_Log {
			rig = &rig,
		}
		log.requests = make([dynamic]Media_Request, context.allocator)
		defer delete(log.requests)
		params := default_params(view, logical)
		params.media = Media_Provider{&log, patterned_draw}
		img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
		if !ok {continue}
		if !testing.expect_value(tt, len(log.requests), 1) {continue}
		req := log.requests[0]
		testing.expect_value(tt, req.slot, gm.Rect{10, -20, 60, 80}) // never shrunk to the visible part
		testing.expect_value(tt, req.clip, gm.Rect{10, 0, 60, 40})
		// Bands: [-20,-10) red, [-10,0) blue, [0,10) red, [10,20) blue, [20,30) red, [30,40) blue.
		x := 40 * s
		testing.expect(tt, is_red(pixel(img, x, 5 * s)), "first visible band is the third source band")
		testing.expect(tt, is_blue(pixel(img, x, 15 * s)))
		testing.expect(tt, is_red(pixel(img, x, 25 * s)))
		testing.expect(tt, is_blue(pixel(img, x, 35 * s)))
		// A squashed slot would show eight bands in 40 pt; the crop shows four.
		testing.expect(tt, is_red(pixel(img, x, 2 * s)) && is_red(pixel(img, x, 8 * s)), "the band keeps its 10 pt height")
		// Nothing outside the visible clip.
		testing.expect(tt, is_clear(img, x, 45 * s))
		testing.expect(tt, is_clear(img, 5 * s, 20 * s))
		testing.expect(tt, is_clear(img, 75 * s, 20 * s))
		box, _ := rect_pixel_box(gm.Rect{10, 0, 60, 40}, logical.x, logical.y, img.w, img.h)
		testing.expect_value(tt, ink_outside(img, box), 0)
		testing.expect_value(tt, req.clip_px, box)
	}
}

@(test)
media_callback_state_never_leaks_into_the_next_panel_on_the_same_encoder :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	text_view, built := layout_build(tt, &lay, "Handoff 日本語 text WWW", 0, 100, 60)
	if !built {return}
	logical := [2]f64{200, 60}
	for scale in SCALES {
		s := int(scale)
		// Panel A: media only, left half. The callback switches pipeline and leaves the
		// scissor wherever it likes; the next panel must not notice.
		media_view := synthetic_view(rl.IRect{0, 0, 100, 60}, nil, nil)
		media_view.raw_media = []rl.Media{{5, rl.IRect{10, 10, 60, 40}}}
		media_view.media = []rl.Media{{5, rl.IRect{10, 10, 60, 40}}}
		log := Media_Log {
			rig = &rig,
		}
		log.requests = make([dynamic]Media_Request, context.allocator)
		defer delete(log.requests)
		pa := default_params(media_view, logical)
		pa.bounds = gm.Rect{0, 0, 100, 60}
		pa.clip = pa.bounds
		pa.media = Media_Provider{&log, patterned_draw}
		// Panel B: shaped text translated into the right half.
		pb := default_params(text_view, logical)
		pb.origin = {100, 0}
		pb.bounds = gm.Rect{100, 0, 100, 60}
		pb.clip = pb.bounds
		pb.cursor = {}

		left := gm.Pixel_Box{0, 0, 100 * s, 60 * s}
		right := gm.Pixel_Box{100 * s, 0, 200 * s, 60 * s}
		only_a, ok1 := render(tt, &rig, logical, scale, []Panel_Case{{media_view, pa}})
		only_b, ok2 := render(tt, &rig, logical, scale, []Panel_Case{{text_view, pb}})
		a_then_b, ok3 := render(tt, &rig, logical, scale, []Panel_Case{{media_view, pa}, {text_view, pb}})
		b_then_a, ok4 := render(tt, &rig, logical, scale, []Panel_Case{{text_view, pb}, {media_view, pa}})
		if !ok1 || !ok2 || !ok3 || !ok4 {continue}
		testing.expect_value(tt, len(log.requests), 3) // A alone, A then B, B then A
		testing.expect(tt, ink_in(only_a, left) > 40 && ink_in(only_a, right) == 0)
		testing.expect(tt, ink_in(only_b, right) > 40 && ink_in(only_b, left) == 0)
		testing.expect(tt, region_equal(a_then_b, only_a, left), "media before text: the media half is unchanged")
		testing.expect(tt, region_equal(a_then_b, only_b, right), "media before text: the text half is unchanged")
		testing.expect(tt, region_equal(b_then_a, only_a, left), "media after text: the media half is unchanged")
		testing.expect(tt, region_equal(b_then_a, only_b, right), "media after text: the text half is unchanged")
	}
}
