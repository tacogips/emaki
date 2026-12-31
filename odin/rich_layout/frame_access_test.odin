#+build darwin
#+test
package rich_layout

import "core:math"
import "core:testing"
import d "../document"
import r "../rich"

@(test)
frame_access_matches_published_geometry :: proc(tt: ^testing.T) {
	w: Workspace
	if !testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None) {return}
	defer workspace_destroy(&w)
	p: Plan
	defer plan_destroy(&p)
	body :: "one two three four five six seven eight\nabc שלום def\n￼\nlast"
	elements := [?]r.Rich_Element{
		{id = 9, pos = len("one two three four five six seven eight\nabc שלום def\n"),
		 display = .Block, media = r.Image{"frame", ""}, metrics = {width = 70, height = 32}},
	}
	options := test_options(100)
	options.cursor = .Bar
	highlight := r.Rgba{1, 1, 0, 1}
	spans := [?]r.Rich_Span{{from = 8, to = 11, highlight = {true, highlight}}}
	for scroll in ([?]f32{0, 7.375}) {
		options.inputs.scroll_y = scroll
		for collapsed in ([?]bool{false, true}) {
			data := Content{text = body, elements = elements[:], spans = spans[:], marked = {true, {0, 3}}}
			data.selection = d.Selection{4, 4} if collapsed else d.Selection{4, 39}
			if !testing.expect_value(tt, build(&p, &w, data, options), Error.None) {return}
			v := view(&p)
			wrapped, block, rtl, marked, caret := false, false, false, false, false
			selected_rows := 0
			for row, i in v.rows {
				wrapped ||= row.visual.wrap_index > 0
				block ||= row.block.present
				testing.expect_value(tt, transmute(u32)row_top(v, i), transmute(u32)row.y)
				testing.expect_value(tt, transmute(u32)row_baseline(v, i), transmute(u32)row.baseline)
				testing.expect_value(tt, row_rect(v, i), row.visual.rect)
				testing.expect_value(tt, row_ime_rect(v, i), row.ime.rect)
				got_caret := row_caret(v, i)
				caret ||= got_caret.present
				testing.expect_value(tt, got_caret.present, row.caret.present)
				testing.expect_value(tt, transmute([4]u32)got_caret.value, transmute([4]u32)row.caret.value)
				if len(row.selection) > 0 {selected_rows += 1}
				for rect, j in row.selection {
					testing.expect_value(tt, transmute([4]u32)row_selection_rect(v, i, j), transmute([4]u32)rect)
				}
				for rect, j in row.marked {
					marked = true
					testing.expect_value(tt, transmute([4]u32)row_marked_rect(v, i, j), transmute([4]u32)rect)
				}
				for run, j in row.visual.runs {
					testing.expect_value(tt, row_run_rect(v, i, j), run.rect)
				}
				for piece, j in row.pieces {
					rtl ||= piece.rtl
					testing.expect_value(tt, transmute([2]u32)piece_origin(v, i, j), transmute([2]u32)piece.origin)
					for glyph, k in piece.glyphs {
						testing.expect_value(tt, transmute([2]u32)glyph_origin(v, i, j, k), transmute([2]u32)glyph.origin)
					}
				}
			}
			testing.expect(tt, wrapped && block && rtl && marked, "fixture must exercise wrapped, block, RTL and marked rows")
			if collapsed {
				testing.expect(tt, caret, "collapsed selection must have a caret")
			} else {
				testing.expect(tt, selected_rows >= 3 && background_count(v) > 0, "selection must span at least three rows and publish backgrounds")
			}
			testing.expect_value(tt, background_count(v), len(v.backgrounds))
			highlighted := false
			for want, i in v.backgrounds {
				highlighted ||= want.color == Color(highlight)
				got := background(v, i)
				testing.expect_value(tt, transmute([4]u32)got.rect, transmute([4]u32)want.rect)
				testing.expect_value(tt, transmute([4]u32)got.color, transmute([4]u32)want.color)
			}
			testing.expect(tt, highlighted, "fixture must publish a highlight")

			for band in 0 ..< 200 {
				top := f32(band * 3 - 150) + 0.375
				bottom := top + f32(band % 17) * 2.5
				first, end := len(v.rows), len(v.rows)
				for row, i in v.rows {
					if row.y + row.height >= top {
						first, end = i, i
						break
					}
				}
				for i in first ..< len(v.rows) {
					if v.rows[i].y > bottom {break}
					end = i + 1
				}
				testing.expect_value(tt, rows_reaching(v, top, bottom), [2]int{first, end})
			}
			nan := math.nan_f32()
			testing.expect_value(tt, rows_reaching(v, nan, 0), [2]int{})
			testing.expect_value(tt, rows_reaching(v, 0, nan), [2]int{})
			testing.expect_value(tt, rows_reaching({}, -10, 10), [2]int{})
			testing.expect_value(tt, row_top(v, -1), f32(0))
			testing.expect_value(tt, row_baseline(v, len(v.rows)), f32(0))
			testing.expect_value(tt, row_rect(v, -1), IRect{})
			testing.expect_value(tt, row_run_rect(v, 0, -1), IRect{})
			testing.expect_value(tt, row_ime_rect(v, -1), IRect{})
			testing.expect(tt, !row_caret(v, len(v.rows)).present)
			testing.expect_value(tt, row_selection_rect(v, 0, -1), Rect{})
			testing.expect_value(tt, row_marked_rect(v, 0, len(v.rows[0].marked)), Rect{})
			testing.expect_value(tt, piece_origin(v, 0, len(v.rows[0].pieces)), Point{})
			testing.expect_value(tt, glyph_origin(v, 0, 0, -1), Point{})
			testing.expect_value(tt, background(v, -1), Background{})
		}
	}
}
