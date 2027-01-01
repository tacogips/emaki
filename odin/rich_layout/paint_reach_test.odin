#+build darwin
#+test
package rich_layout

import "core:testing"
import r "../rich"

@(test)
paint_reach_covers_emitted_geometry :: proc(tt: ^testing.T) {
	spans := [?]r.Rich_Span{
		{from = 6, to = 10, font_size = {true, 32}, underline = {true, true}},
		{from = 11, to = 12, font_size = {true, 10}},
		{from = 13, to = 19, strike = {true, true}},
	}
	shifts := [?]Baseline_Shift{{{11, 12}, 16, 6}}
	elements := [?]r.Rich_Element{
		{id = 9, pos = 2, display = .Block, media = r.Image{"a", "b"}, metrics = {width = 60, height = 34}},
	}
	body: [61 * 7]u8
	strikes: [7]r.Rich_Span
	for line in 0 ..< 61 {
		copy(body[line * 7:], "strike\n")
		if line % 10 == 0 {
			start := uint(line * 7)
			strikes[line / 10] = {from = start, to = start + 6, strike = {true, true}}
		}
	}
	strike_shifts := [?]Baseline_Shift{{{70, 72}, 16, 6}, {{74, 76}, 16, -6}}
	fixtures := [?]Content{
		{text = "first\nsecond\nthird\nfourth\nfifth\nsixth\nlast", selection = {25, 25}, marked = {true, {6, 12}}},
		{text = "wrapping text wraps around the viewport\nnext wrapped line"},
		{text = "ab￼cd\nrow after the media\nlast", elements = elements[:], selection = {2, 2}},
		{text = "small\nTALL 2\nstrike\nlast", spans = spans[:], shifts = shifts[:]},
		{text = ""},
		{text = string(body[:len(body)-1]), spans = strikes[:], shifts = strike_shifts[:]},
	}
	options := shift_options(94)
	options.inputs.viewport = {40, 0, 94, 49}
	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, context.allocator), Error.None) {return}
	defer workspace_destroy(&work)
	plan: Plan
	defer plan_destroy(&plan)
	for fixture, kind in fixtures {
		options.inputs.wrap = kind == 1
		for step in 0 ..< 200 {
			options.inputs.scroll_y = f32(step) * 3.25 - 130.5
			if !testing.expect_value(tt, build(&plan, &work, fixture, options), Error.None) {return}
			v := view(&plan)
			hint, known := v.paint_reach.?
			if !testing.expect(tt, known) {return}
			lo, hi := hint.rows[0], hint.rows[1]
			if !testing.expect(tt, 0 <= lo && lo <= hi && hi <= len(v.rows)) {return}
			top := f64(v.inputs.viewport.y) - hint.margin
			bottom := f64(v.inputs.viewport.y) + f64(v.inputs.viewport.h) + hint.margin
			for row, index in v.rows {
				if lo <= index && index < hi {continue}
				clear_y :: proc(a, b, top, bottom: f64) -> bool {
					return b < top || a > bottom
				}
				y, end := f64(row_top(v, index)), f64(row_top(v, index)) + f64(row.height)
				ok := clear_y(y, end, top, bottom)
				if placed := row_caret(v, index); placed.present {
					caret := placed.value
					ok = ok && clear_y(f64(caret.y), f64(caret.y) + f64(caret.h), top, bottom)
				}
				for _, i in row.marked_local {
					mark := row_marked_rect(v, index, i)
					ok = ok && clear_y(f64(mark.y), f64(mark.y) + f64(mark.h), top, bottom)
					strip := min(f64(row_baseline(v, index)) + 1, end - PAINT_COMPOSITION_THICKNESS)
					ok = ok && clear_y(strip, strip + PAINT_COMPOSITION_THICKNESS, top, bottom)
				}
				for &piece, pi in row.pieces {
					if piece.style.strike.present {
						t := f64(piece.style.strike.value.thickness)
						for glyph in piece.glyphs {
							ascent := v.face_ascents[glyph.face]
							a := f64(row_baseline(v, index)) - f64(piece.rise) - 0.35 * ascent - t / 2
							ok = ok && clear_y(a, a + t, top, bottom)
						}
					}
					if piece.style.underline.present {
						t := f64(piece.style.underline.value.thickness)
						a := min(f64(row_baseline(v, index)) + 1, end - t)
						ok = ok && clear_y(a, a + t, top, bottom)
					}
					for _, gi in piece.glyphs {
						pen := f64(glyph_origin(v, index, pi, gi).y)
						ok = ok && clear_y(pen, pen, top, bottom)
					}
				}
				if !testing.expectf(tt, ok, "fixture %d scroll %v excludes reachable row %d (hint %v)", kind, options.inputs.scroll_y, index, hint) {
					return
				}
			}
		}
	}
}

@(test)
strike_extent_uses_resolved_ascent_and_rise :: proc(tt: ^testing.T) {
	style := Style{strike = {true, Decoration{thickness = 4}}}
	for rise in ([2]f32{6, -6}) {
		baseline: f32 = 50
		ascent := 30.0
		extent := Paint_Extent{50, 50}
		include_paint_decoration(&extent, style, baseline, rise, ascent)
		edge := f64(baseline) - f64(rise) - 0.35 * ascent - 2
		testing.expect(tt, extent.top <= edge && extent.bottom >= edge + 4)
	}
}
