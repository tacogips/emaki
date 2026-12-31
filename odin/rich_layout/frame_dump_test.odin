#+build darwin
#+test
package rich_layout

import "core:fmt"
import "core:strings"
import "core:testing"
import d "../document"
import r "../rich"

FRAME_DUMP_LINE :: "0123456789 12345678 0123456789 123456789"

@(test)
frame_geometry_dump :: proc(tt: ^testing.T) {
	if !#config(RICH_LAYOUT_FRAME_DUMP, false) {return}
	body :: "one two three four five six seven eight\nabc שלום def\n￼\nlast"
	elements := [?]r.Rich_Element{
		{id = 9, pos = len("one two three four five six seven eight\nabc שלום def\n"),
		 display = .Block, media = r.Image{"frame", ""}, metrics = {width = 70, height = 32}},
	}
	spans := [?]r.Rich_Span{{from = 8, to = 11, highlight = {true, {1, 1, 0, 1}}}}
	small := Content{text = body, elements = elements[:], spans = spans[:],
		selection = {4, 39}, marked = {true, {0, 3}}}
	for scroll in ([?]f32{0, 7.375, 64}) {
		options := test_options(100)
		options.cursor = .Bar
		options.inputs.scroll_y = scroll
		dump_fixture(tt, "wrapped", small, options, 4)
	}

	for count in ([?]int{2048, 16384}) {
		source, alloc_err := strings.repeat(FRAME_DUMP_LINE + "\n", count, context.allocator)
		if !testing.expect_value(tt, alloc_err, nil) {return}
		defer delete(source)
		data := Content{text = source[:len(source) - 1]}
		options := test_options(540)
		options.inputs.viewport = {10, 20, 540, 704}
		options.font.size, options.font.line_height = 16, 20
		name := "edit_rows_2048" if count == 2048 else "edit_rows_16384"
		middle := count / 2
		if count == 2048 {
			dump_fixture(tt, name, data, options, 0)
			options.inputs.scroll_y = f32(middle * 20)
			dump_fixture(tt, name, data, options, uint(middle * (len(FRAME_DUMP_LINE) + 1)))
		} else {
			middle = count - 36
		}
		options.inputs.scroll_y = f32(middle * 20) + 0.375
		dump_fixture(tt, name, data, options, uint(middle * (len(FRAME_DUMP_LINE) + 1)))
	}
}

// Exercise the same retained placement as the editor, with explicit scroll
// and UTF-16 selection inputs so runs are independent of the native event loop.
@(private = "file")
dump_fixture :: proc(tt: ^testing.T, name: string, data: Content, options: Options, caret: uint) {
	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, context.allocator), Error.None) {return}
	defer workspace_destroy(&work)
	plan: Plan
	defer plan_destroy(&plan)
	if !testing.expect_value(tt, build_with(&plan, &work, data, options, nil, capture = true), Error.None) {return}

	fmt.printf("frame %s %08x cold\n", name, transmute(u32)options.inputs.scroll_y)
	dump_frame(view(&plan))
	inputs := options
	inputs.inputs.scroll_y += 2.5
	stage: Plan_Data
	plan_data_init(&stage, work.allocator)
	defer plan_data_destroy(&stage, work.allocator)
	if !testing.expect_value(tt, refresh_stage(&stage, &work, data, inputs, layout_inputs(data, inputs), &plan.data), Error.None) {return}
	fmt.printf("frame %s %08x wheel\n", name, transmute(u32)options.inputs.scroll_y)
	dump_frame(stage.view)

	next := data
	next.selection = d.Selection{caret + 1, caret + 1}
	arrow: Plan_Data
	plan_data_init(&arrow, work.allocator)
	defer plan_data_destroy(&arrow, work.allocator)
	if !testing.expect_value(tt, refresh_stage(&arrow, &work, next, inputs, layout_inputs(next, inputs), &plan.data), Error.None) {return}
	fmt.printf("frame %s %08x right\n", name, transmute(u32)options.inputs.scroll_y)
	dump_frame(arrow.view)
}

@(private = "file")
dump_i_rect :: proc(label: string, rect: IRect) {
	fmt.printf("geom %s i %08x %08x %08x %08x\n", label,
		u32(rect.x), u32(rect.y), u32(rect.w), u32(rect.h))
}

@(private = "file")
dump_rect :: proc(label: string, rect: Rect) {
	dump_four(label, transmute([4]u32)rect)
}

@(private = "file")
dump_four :: proc(label: string, bits: [4]u32) {
	fmt.printf("geom %s f %08x %08x %08x %08x\n", label, bits[0], bits[1], bits[2], bits[3])
}

@(private = "file")
dump_point :: proc(label: string, point: Point) {
	fmt.printf("geom %s f %08x %08x\n", label, transmute(u32)point.x, transmute(u32)point.y)
}

@(private = "file")
dump_frame :: proc(v: View) {
	fmt.printf("geom counts i %x %x %x %x %x\n", len(v.rows), background_count(v), len(v.visible), len(v.media), len(v.raw_media))
	for &row, i in v.rows {
		fmt.printf("geom row i %x %x %x %x\n", len(row.visual.runs), len(row.selection), len(row.marked), len(row.pieces))
		fmt.printf("geom top f %08x\n", transmute(u32)row_top(v, i))
		fmt.printf("geom baseline f %08x\n", transmute(u32)row_baseline(v, i))
		dump_i_rect("row", row_rect(v, i))
		dump_i_rect("ime", row_ime_rect(v, i))
		caret := row_caret(v, i)
		fmt.printf("geom caret-present b %v\n", caret.present)
		dump_rect("caret", caret.value)
		for _, j in row.visual.runs {dump_i_rect("run", row_run_rect(v, i, j))}
		for _, j in row.selection {dump_rect("selection", row_selection_rect(v, i, j))}
		for _, j in row.marked {dump_rect("marked", row_marked_rect(v, i, j))}
		for &piece, j in row.pieces {
			dump_point("piece", piece_origin(v, i, j))
			for _, k in piece.glyphs {dump_point("glyph", glyph_origin(v, i, j, k))}
		}
	}
	for i in 0 ..< background_count(v) {
		bg := background(v, i)
		dump_rect("background", bg.rect)
		dump_four("background-color", transmute([4]u32)bg.color)
	}
	for band in 0 ..< 200 {
		top := f32(band * 3 - 150) + 0.375
		span := rows_reaching(v, top, top + f32(band % 17) * 2.5)
		fmt.printf("geom band i %x %x\n", span[0], span[1])
	}
	for &row in v.visible {
		fmt.printf("geom visible i %x %x %x %x %x\n", row.line, row.wrap_index, row.bytes.from, row.bytes.to, len(row.runs))
		dump_i_rect("visible", row.rect)
		for &run in row.runs {
			fmt.printf("geom visible-run-range i %x %x %v\n", run.bytes.from, run.bytes.to, run.composing)
			dump_i_rect("visible-run", run.rect)
		}
	}
	for item in v.media {
		fmt.printf("geom media-id i %x\n", item.id)
		dump_i_rect("media", item.rect)
	}
	for item in v.raw_media {
		fmt.printf("geom raw-media-id i %x\n", item.id)
		dump_i_rect("raw-media", item.rect)
	}
	if reach, ok := v.paint_reach.?; ok {
		fmt.printf("geom paint-range i %x %x %x\n", reach.rows[0], reach.rows[1], reach.row_count)
		fmt.printf("geom paint-margin d %016x\n", transmute(u64)reach.margin)
		dump_i_rect("paint-viewport", reach.viewport)
	}
}
