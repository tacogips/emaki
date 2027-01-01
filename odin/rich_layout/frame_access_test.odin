#+build darwin
#+test
package rich_layout

import "core:math"
import "core:strings"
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
	base_bits := FRAME_ACCESS_BASE_BITS
	for scroll, fixture in ([?]f32{0, 7.375}) {
		options.inputs.scroll_y = scroll
		for collapsed in ([?]bool{false, true}) {
			data := Content{text = body, elements = elements[:], spans = spans[:], marked = {true, {0, 3}}}
			data.selection = d.Selection{4, 4} if collapsed else d.Selection{4, 39}
			if !testing.expect_value(tt, build(&p, &w, data, options), Error.None) {return}
			v := view(&p)
			wrapped, block, rtl, marked, caret := false, false, false, false, false
			selected_rows := 0
			bits := base_bits[fixture][:]
			for row, i in v.rows {
				wrapped ||= row.visual.wrap_index > 0
				block ||= row.block.present
				bits = expect_frame_bits(tt, bits, [2]u32{transmute(u32)row_top(v, i), transmute(u32)row_baseline(v, i)})
				bits = expect_frame_bits(tt, bits, transmute([4]u32)row_rect(v, i))
				bits = expect_frame_bits(tt, bits, transmute([4]u32)row_ime_rect(v, i))
				got_caret := row_caret(v, i)
				caret ||= got_caret.present
				stored, present := p.data.selection_part.caret.?
				expected_caret := Rect{}
				has_caret := present && stored.row == i
				testing.expect_value(tt, got_caret.present, has_caret)
				if has_caret {expected_caret = stored.rect}
				if got_caret.present {
					expected_caret.y = row_top(v, i) + expected_caret.y
					if row.block.present {expected_caret.y = f32(row_rect(v, i).y)}
				}
				testing.expect_value(tt, transmute([4]u32)got_caret.value, transmute([4]u32)expected_caret)
				if row_selection_count(v, i) > 0 {selected_rows += 1}
				for local, j in selection_rects_for_row(v, i) {
					rect := local
					rect.y = f32(row_rect(v, i).y) if row.block.present else row_top(v, i)
					testing.expect_value(tt, transmute([4]u32)row_selection_rect(v, i, j), transmute([4]u32)rect)
				}
				for local, j in row.marked_local {
					rect := local
					rect.y = row_top(v, i)
					marked = true
					testing.expect_value(tt, transmute([4]u32)row_marked_rect(v, i, j), transmute([4]u32)rect)
				}
				for _, j in row.visual.runs {
					bits = expect_frame_bits(tt, bits, transmute([4]u32)row_run_rect(v, i, j))
				}
				for piece, j in row.pieces {
					rtl ||= piece.rtl
					bits = expect_frame_bits(tt, bits, transmute([2]u32)piece_origin(v, i, j))
					for _, k in piece.glyphs {
						bits = expect_frame_bits(tt, bits, transmute([2]u32)glyph_origin(v, i, j, k))
					}
				}
			}
			testing.expect_value(tt, len(bits), 0)
			testing.expect(tt, wrapped && block && rtl && marked, "fixture must exercise wrapped, block, RTL and marked rows")
			if collapsed {
				testing.expect(tt, caret, "collapsed selection must have a caret")
			} else {
				_, shown := caret_row(view(&p))
				testing.expect(tt, !shown)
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
					if row_top(v, i) + row.height >= top {
						first, end = i, i
						break
					}
				}
				for i in first ..< len(v.rows) {
					if row_top(v, i) > bottom {break}
					end = i + 1
				}
				testing.expect_value(tt, rows_reaching(v, top, bottom), [2]int{first, end})
			}
			testing.expect_value(tt, rows_reaching(v, 10, 5), [2]int{})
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
			testing.expect_value(tt, row_marked_rect(v, 0, len(v.rows[0].marked_local)), Rect{})
			testing.expect_value(tt, piece_origin(v, 0, len(v.rows[0].pieces)), Point{})
			testing.expect_value(tt, glyph_origin(v, 0, 0, -1), Point{})
			testing.expect_value(tt, background(v, -1), Background{})
		}
	}
}


// Walk the base dump values in row, run, piece and glyph order.
@(private = "file")
expect_frame_bits :: proc(tt: ^testing.T, expected: []u32, got: [$N]u32, loc := #caller_location) -> []u32 {
	if !testing.expect(tt, len(expected) >= N, "unexpected extra fixture geometry", loc = loc) {return {}}
	for value, i in got {testing.expect_value(tt, value, expected[i], loc = loc)}
	return expected[N:]
}

// Captured before changing the layout at scroll 0 and 7.375.
FRAME_ACCESS_BASE_BITS :: [2][246]u32{
	{
		0x00000000, 0x41806000, 0x00000000, 0x00000000, 0x00000064, 0x00000014, 0x00000000, 0x00000000,
		0x00000064, 0x00000014, 0x00000000, 0x00000000, 0x0000001a, 0x00000014, 0x0000001f, 0x00000000,
		0x0000001a, 0x00000014, 0x0000003d, 0x00000000, 0x00000025, 0x00000014, 0x00000000, 0x41806000,
		0x00000000, 0x41806000, 0x41124000, 0x41806000, 0x41915000, 0x41806000, 0x41d7f000, 0x41806000,
		0x41f97000, 0x41806000, 0x41f97000, 0x41806000, 0x4212b800, 0x41806000, 0x4241c800, 0x41806000,
		0x42665800, 0x41806000, 0x42771800, 0x41806000, 0x42771800, 0x41806000, 0x42868c00, 0x41806000,
		0x4298c000, 0x41806000, 0x42a3d800, 0x41806000, 0x42a3d800, 0x41806000, 0x42b58000, 0x41806000,
		0x42c72800, 0x41806000, 0x41a00000, 0x42103000, 0x00000000, 0x00000014, 0x00000064, 0x00000014,
		0x00000000, 0x00000014, 0x00000064, 0x00000014, 0x00000000, 0x00000014, 0x0000001d, 0x00000014,
		0x00000021, 0x00000014, 0x00000019, 0x00000014, 0x0000003f, 0x00000014, 0x00000013, 0x00000014,
		0x00000000, 0x42103000, 0x00000000, 0x42103000, 0x40a40000, 0x42103000, 0x41644000, 0x42103000,
		0x41ba5000, 0x42103000, 0x41e89000, 0x42103000, 0x42050800, 0x42103000, 0x42050800, 0x42103000,
		0x421af000, 0x42103000, 0x42298000, 0x42103000, 0x4249b000, 0x42103000, 0x426d0000, 0x42103000,
		0x427dc000, 0x42103000, 0x427dc000, 0x42103000, 0x428f0000, 0x42103000, 0x42964800, 0x42103000,
		0x42a67000, 0x42103000, 0x42200000, 0x42603000, 0x00000000, 0x00000028, 0x00000064, 0x00000014,
		0x00000000, 0x00000028, 0x00000064, 0x00000014, 0x00000000, 0x00000028, 0x0000002a, 0x00000014,
		0x0000002e, 0x00000028, 0x00000024, 0x00000014, 0x00000000, 0x42603000, 0x00000000, 0x42603000,
		0x41010000, 0x42603000, 0x4185e000, 0x42603000, 0x41c64000, 0x42603000, 0x42067000, 0x42603000,
		0x422a8800, 0x42603000, 0x423b4800, 0x42603000, 0x423b4800, 0x42603000, 0x425e9800, 0x42603000,
		0x426d2800, 0x42603000, 0x42897400, 0x42603000, 0x429ba800, 0x42603000, 0x42700000, 0x42979c00,
		0x00000000, 0x0000003c, 0x00000064, 0x00000014, 0x00000000, 0x0000003c, 0x00000064, 0x00000014,
		0x00000000, 0x0000003c, 0x0000001a, 0x00000014, 0x0000001e, 0x0000003c, 0x00000022, 0x00000014,
		0x00000046, 0x0000003c, 0x00000017, 0x00000014, 0x00000000, 0x42979c00, 0x00000000, 0x42979c00,
		0x41084000, 0x42979c00, 0x41904000, 0x42979c00, 0x41d56000, 0x42979c00, 0x41f6e000, 0x42979c00,
		0x41f6e000, 0x42979c00, 0x4225f000, 0x42979c00, 0x42351000, 0x42979c00, 0x42569000, 0x42979c00,
		0x4283b000, 0x42979c00, 0x4283b000, 0x42979c00, 0x428c1000, 0x42979c00, 0x428c1000, 0x42979c00,
		0x429f1800, 0x42979c00, 0x42b0c000, 0x42979c00, 0x42a00000, 0x42e00000, 0x00000000, 0x00000050,
		0x00000190, 0x00000020, 0x00000000, 0x00000050, 0x00000190, 0x00000020, 0x42e00000, 0x43000c00,
		0x00000000, 0x00000070, 0x00000064, 0x00000014, 0x00000000, 0x00000070, 0x00000064, 0x00000014,
		0x00000000, 0x00000070, 0x00000019, 0x00000014, 0x00000000, 0x43000c00, 0x00000000, 0x43000c00,
		0x406f0000, 0x43000c00, 0x41440000, 0x43000c00, 0x41a1e000, 0x43000c00,
	},
	{
		0xc0ec0000, 0x410ac000, 0x00000000, 0xfffffff8, 0x00000064, 0x00000014, 0x00000000, 0xfffffff8,
		0x00000064, 0x00000014, 0x00000000, 0xfffffff8, 0x0000001a, 0x00000014, 0x0000001f, 0xfffffff8,
		0x0000001a, 0x00000014, 0x0000003d, 0xfffffff8, 0x00000025, 0x00000014, 0x00000000, 0x410ac000,
		0x00000000, 0x410ac000, 0x41124000, 0x410ac000, 0x41915000, 0x410ac000, 0x41d7f000, 0x410ac000,
		0x41f97000, 0x410ac000, 0x41f97000, 0x410ac000, 0x4212b800, 0x410ac000, 0x4241c800, 0x410ac000,
		0x42665800, 0x410ac000, 0x42771800, 0x410ac000, 0x42771800, 0x410ac000, 0x42868c00, 0x410ac000,
		0x4298c000, 0x410ac000, 0x42a3d800, 0x410ac000, 0x42a3d800, 0x410ac000, 0x42b58000, 0x410ac000,
		0x42c72800, 0x410ac000, 0x414a0000, 0x41e56000, 0x00000000, 0x0000000c, 0x00000064, 0x00000014,
		0x00000000, 0x0000000c, 0x00000064, 0x00000014, 0x00000000, 0x0000000c, 0x0000001d, 0x00000014,
		0x00000021, 0x0000000c, 0x00000019, 0x00000014, 0x0000003f, 0x0000000c, 0x00000013, 0x00000014,
		0x00000000, 0x41e56000, 0x00000000, 0x41e56000, 0x40a40000, 0x41e56000, 0x41644000, 0x41e56000,
		0x41ba5000, 0x41e56000, 0x41e89000, 0x41e56000, 0x42050800, 0x41e56000, 0x42050800, 0x41e56000,
		0x421af000, 0x41e56000, 0x42298000, 0x41e56000, 0x4249b000, 0x41e56000, 0x426d0000, 0x41e56000,
		0x427dc000, 0x41e56000, 0x427dc000, 0x41e56000, 0x428f0000, 0x41e56000, 0x42964800, 0x41e56000,
		0x42a67000, 0x41e56000, 0x42028000, 0x4242b000, 0x00000000, 0x00000020, 0x00000064, 0x00000014,
		0x00000000, 0x00000020, 0x00000064, 0x00000014, 0x00000000, 0x00000020, 0x0000002a, 0x00000014,
		0x0000002e, 0x00000020, 0x00000024, 0x00000014, 0x00000000, 0x4242b000, 0x00000000, 0x4242b000,
		0x41010000, 0x4242b000, 0x4185e000, 0x4242b000, 0x41c64000, 0x4242b000, 0x42067000, 0x4242b000,
		0x422a8800, 0x4242b000, 0x423b4800, 0x4242b000, 0x423b4800, 0x4242b000, 0x425e9800, 0x4242b000,
		0x426d2800, 0x4242b000, 0x42897400, 0x4242b000, 0x429ba800, 0x4242b000, 0x42528000, 0x4288dc00,
		0x00000000, 0x00000034, 0x00000064, 0x00000014, 0x00000000, 0x00000034, 0x00000064, 0x00000014,
		0x00000000, 0x00000034, 0x0000001a, 0x00000014, 0x0000001e, 0x00000034, 0x00000022, 0x00000014,
		0x00000046, 0x00000034, 0x00000017, 0x00000014, 0x00000000, 0x4288dc00, 0x00000000, 0x4288dc00,
		0x41084000, 0x4288dc00, 0x41904000, 0x4288dc00, 0x41d56000, 0x4288dc00, 0x41f6e000, 0x4288dc00,
		0x41f6e000, 0x4288dc00, 0x4225f000, 0x4288dc00, 0x42351000, 0x4288dc00, 0x42569000, 0x4288dc00,
		0x4283b000, 0x4288dc00, 0x4283b000, 0x4288dc00, 0x428c1000, 0x4288dc00, 0x428c1000, 0x4288dc00,
		0x429f1800, 0x4288dc00, 0x42b0c000, 0x4288dc00, 0x42914000, 0x42d14000, 0x00000000, 0x00000048,
		0x00000190, 0x00000020, 0x00000000, 0x00000048, 0x00000190, 0x00000020, 0x42d14000, 0x42f15800,
		0x00000000, 0x00000068, 0x00000064, 0x00000014, 0x00000000, 0x00000068, 0x00000064, 0x00000014,
		0x00000000, 0x00000068, 0x00000019, 0x00000014, 0x00000000, 0x42f15800, 0x00000000, 0x42f15800,
		0x406f0000, 0x42f15800, 0x41440000, 0x42f15800, 0x41a1e000, 0x42f15800,
	},
}

@(test)
line_access_matches_the_tables :: proc(tt: ^testing.T) {
	w: Workspace
	if !testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None) {return}
	defer workspace_destroy(&w)
	p: Plan
	defer plan_destroy(&p)
	fixture :: "one two three four five six seven eight\n"
	body: [256 * len(fixture)]u8
	for i in 0 ..< 256 {copy(body[i*len(fixture):], fixture)}
	text, err := strings.concatenate({string(body[:]), "\n￼\npreview"})
	if !testing.expect_value(tt, err, nil) {return}
	defer delete(text)
	options := test_options(100)
	blocks := [1]r.Block_Entry{{line = 20, layout = {align = .Justify}}}
	previews := [1]Line_Preview{{at = uint(len(text) - len("preview")), height = 37.125}}
	options.previews = previews[:]
	if !testing.expect_value(tt, build(&p, &w, Content{text = text, blocks = blocks[:]}, options), Error.None) {return}
	v := view(&p)
	testing.expect_value(tt, line_count(v), len(v.heights))
	testing.expect(tt, len(v.rows) > line_count(v))
	testing.expect_value(tt, line_height(v, -1), 0)
	testing.expect_value(tt, line_height(v, line_count(v)), 0)
	testing.expect_value(tt, line_top(v, -1), 0)
	testing.expect_value(tt, line_top(v, line_count(v)+1), 0)
	_, empty := line_at({}, 0)
	testing.expect(tt, !empty)
	top: f32
	for height, i in v.heights {
		testing.expect_value(tt, transmute(u32)line_top(v, i), transmute(u32)top)
		testing.expect_value(tt, line_height(v, i), height)
		for edge in ([2]f32{top, top + height}) {
			for offset in ([3]f32{math.nextafter(edge, math.inf_f32(-1)), edge, math.nextafter(edge, math.inf_f32(1))}) {
				expect_line_at(tt, v, offset)
			}
		}
		top += height
	}
	testing.expect_value(tt, transmute(u32)line_top(v, line_count(v)), transmute(u32)top)
	for offset in ([3]f32{-1, top + 100, math.nan_f32()}) {expect_line_at(tt, v, offset)}
}

expect_line_at :: proc(tt: ^testing.T, v: View, offset: f32) {
	top: f32
	expected := len(v.heights) - 1
	for height, index in v.heights {
		top += height
		if offset < top {
			expected = index
			break
		}
	}
	line, ok := line_at(v, offset)
	testing.expectf(tt, ok && line == expected, "offset %v: line %d, want %d", offset, line, expected)
}

@(test)
paint_rows_checks_hint :: proc(tt: ^testing.T) {
	rows: [3]Row
	v := View{rows = rows[:]}
	hint := Paint_Reach{rows = {1, 2}, row_count = len(rows)}
	v.paint_reach = hint
	band, known := paint_rows(v)
	testing.expect(tt, known && band == [2]int{1, 2})
	for invalid in ([3]Paint_Reach{
		{rows = {1, 2}, row_count = 2},
		{rows = {1, 4}, row_count = len(rows)},
		{rows = {1, 2}, row_count = len(rows), viewport = {x = 1}},
	}) {
		v.paint_reach = invalid
		band, known = paint_rows(v)
		testing.expect(tt, !known && band == [2]int{0, len(rows)})
	}
}
