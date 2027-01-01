#+build darwin
#+test
package rich_layout

import "core:bufio"
import "core:fmt"
import "core:io"
import "core:os"
import "core:strings"
import "core:testing"
import d "../document"
import r "../rich"

FRAME_DUMP_LINE :: "0123456789 12345678 0123456789 123456789"

@(test)
frame_geometry_dump :: proc(tt: ^testing.T) {
	if !#config(RICH_LAYOUT_FRAME_DUMP, false) {return}
	buffer: [32 * 1024]byte
	writer: bufio.Writer
	bufio.writer_init_with_buf(&writer, os.to_writer(os.stdout), buffer[:])
	defer testing.expect_value(tt, bufio.writer_flush(&writer), nil)
	out := bufio.writer_to_writer(&writer)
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
		dump_fixture(tt, out, "wrapped", small, options, 4)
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
			dump_fixture(tt, out, name, data, options, 0)
			options.inputs.scroll_y = f32(middle * 20)
			dump_fixture(tt, out, name, data, options, uint(middle * (len(FRAME_DUMP_LINE) + 1)))
		} else {
			middle = count - 36
		}
		options.inputs.scroll_y = f32(middle * 20) + 0.375
		dump_fixture(tt, out, name, data, options, uint(middle * (len(FRAME_DUMP_LINE) + 1)))
	}
}

// Exercise the same retained placement as the editor, with explicit scroll
// and UTF-16 selection inputs so runs are independent of the native event loop.
@(private = "file")
dump_fixture :: proc(tt: ^testing.T, out: io.Writer, name: string, data: Content, options: Options, caret: uint) {
	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, context.allocator), Error.None) {return}
	defer workspace_destroy(&work)
	plan: Plan
	defer plan_destroy(&plan)
	if !testing.expect_value(tt, build_with(&plan, &work, data, options, nil, capture = true), Error.None) {return}

	dump_printf(out, "frame %s %08x cold\n", name, transmute(u32)options.inputs.scroll_y)
	dump_frame(tt, out, &plan.data)
	inputs := options
	inputs.inputs.scroll_y += 2.5
	stage: Plan_Data
	plan_data_init(&stage, work.allocator)
	defer plan_data_destroy(&stage, work.allocator)
	if !testing.expect_value(tt, stage_retained_frame(&stage, &work, &plan.data, layout_inputs(data, inputs), inputs, plan.data.selection_part.placement, true), Error.None) {return}
	dump_printf(out, "frame %s %08x wheel\n", name, transmute(u32)options.inputs.scroll_y)
	dump_frame(tt, out, &stage)
	if #config(RICH_LAYOUT_FRAME_DUMP_WHEEL_COLD, false) {
		cold: Plan
		defer plan_destroy(&cold)
		if !testing.expect_value(tt, build_with(&cold, &work, data, inputs, nil, capture = true), Error.None) {return}
		dump_printf(out, "frame %s %08x wheel-cold\n", name, transmute(u32)options.inputs.scroll_y)
		dump_frame(tt, out, &cold.data)
	}


	next := data
	next.selection = d.Selection{caret + 1, caret + 1}
	arrow: Plan_Data
	plan_data_init(&arrow, work.allocator)
	defer plan_data_destroy(&arrow, work.allocator)
	if !testing.expect_value(tt, stage_retained_frame(&arrow, &work, &plan.data, layout_inputs(next, inputs), inputs, selection_placement(next, inputs), false), Error.None) {return}
	dump_printf(out, "frame %s %08x right\n", name, transmute(u32)options.inputs.scroll_y)
	dump_frame(tt, out, &arrow)
	if !#config(RICH_LAYOUT_FRAME_DUMP_SELECTION, false) {return}
	{
		cold: Plan
		defer plan_destroy(&cold)
		if !testing.expect_value(tt, build_with(&cold, &work, next, inputs, nil, capture = true), Error.None) ||
		   !views_equal(tt, arrow.view, cold.data.view, "right") {return}
	}

	// Explicit selections keep the event fixture independent of native input.
	// For the wrapped document the extension crosses both the RTL and block rows.
	end := uint(len(data.text)) - 1 if name == "wrapped" else caret + 3 * uint(len(FRAME_DUMP_LINE) + 1)
	for label, i in ([?]string{"shift-right", "extend", "cursor-block"}) {
		phase := inputs
		switch i {
		case 0: next.selection = {caret, caret + 1}
		case 1: next.selection = {caret, end}
		case 2:
			next.selection = {caret + 1, caret + 1}
			phase.cursor = .Block
		}
		retained: Plan_Data
		plan_data_init(&retained, work.allocator)
		defer plan_data_destroy(&retained, work.allocator)
		if !testing.expect_value(tt, stage_retained_frame(&retained, &work, &plan.data, layout_inputs(next, phase), phase, selection_placement(next, phase), false), Error.None) {return}
		cold: Plan
		defer plan_destroy(&cold)
		if !testing.expect_value(tt, build_with(&cold, &work, next, phase, nil, capture = true), Error.None) ||
		   !views_equal(tt, retained.view, cold.data.view, label) {return}
		dump_printf(out, "frame %s %08x %s\n", name, transmute(u32)options.inputs.scroll_y, label)
		dump_frame(tt, out, &retained)
	}
}

@(private = "file")
dump_printf :: proc(out: io.Writer, format: string, args: ..any) {
	fmt.wprintf(out, format, ..args, flush = false)
}

@(private = "file")
dump_i_rect :: proc(out: io.Writer, label: string, rect: IRect) {
	dump_printf(out, "geom %s i %08x %08x %08x %08x\n", label,
		u32(rect.x), u32(rect.y), u32(rect.w), u32(rect.h))
}

@(private = "file")
dump_rect :: proc(out: io.Writer, label: string, rect: Rect) {
	dump_four(out, label, transmute([4]u32)rect)
}

@(private = "file")
dump_four :: proc(out: io.Writer, label: string, bits: [4]u32) {
	dump_printf(out, "geom %s f %08x %08x %08x %08x\n", label, bits[0], bits[1], bits[2], bits[3])
}

@(private = "file")
dump_point :: proc(out: io.Writer, label: string, point: Point) {
	dump_printf(out, "geom %s f %08x %08x\n", label, transmute(u32)point.x, transmute(u32)point.y)
}

@(private = "file")
dump_frame :: proc(tt: ^testing.T, out: io.Writer, data: ^Plan_Data) {
	v := data.view
	dump_printf(out, "geom counts i %x %x %x %x %x\n", len(v.rows), background_count(v), len(v.visible), len(v.media), len(v.raw_media))
	carets := 0
	for &row, i in v.rows {
		dump_printf(out, "geom row i %x %x %x %x\n", len(row.visual.runs), row_selection_count(v, i), len(row.marked_local), len(row.pieces))
		dump_printf(out, "geom top f %08x\n", transmute(u32)row_top(v, i))
		dump_printf(out, "geom baseline f %08x\n", transmute(u32)row_baseline(v, i))
		dump_i_rect(out, "row", row_rect(v, i))
		dump_i_rect(out, "ime", row_ime_rect(v, i))
		for stop in row.ime.stops {
			rect, found := frame_ime_bounds(data, R{stop.offset, stop.offset})
			dump_printf(out, "geom ime-found b %v\n", found)
			dump_i_rect(out, "ime-stop", rect)
		}
		caret := row_caret(v, i)
		if caret.present {carets += 1}
		dump_printf(out, "geom caret-present b %v\n", caret.present)
		dump_rect(out, "caret", caret.value)
		for _, j in row.visual.runs {dump_i_rect(out, "run", row_run_rect(v, i, j))}
		for j in 0 ..< row_selection_count(v, i) {dump_rect(out, "selection", row_selection_rect(v, i, j))}
		for _, j in row.marked_local {dump_rect(out, "marked", row_marked_rect(v, i, j))}
		for &piece, j in row.pieces {
			dump_point(out, "piece", piece_origin(v, i, j))
			for _, k in piece.glyphs {dump_point(out, "glyph", glyph_origin(v, i, j, k))}
		}
	}
	testing.expectf(tt, carets <= 1, "found %d carets", carets)
	for i in 0 ..< background_count(v) {
		bg := background(v, i)
		dump_rect(out, "background", bg.rect)
		dump_four(out, "background-color", transmute([4]u32)bg.color)
	}
	for band in 0 ..< 200 {
		top := f32(band * 3 - 150) + 0.375
		span := rows_reaching(v, top, top + f32(band % 17) * 2.5)
		dump_printf(out, "geom band i %x %x\n", span[0], span[1])
	}
	for &row in v.visible {
		dump_printf(out, "geom visible i %x %x %x %x %x\n", row.line, row.wrap_index, row.bytes.from, row.bytes.to, len(row.runs))
		dump_i_rect(out, "visible", row.rect)
		for &run in row.runs {
			dump_printf(out, "geom visible-run-range i %x %x %v\n", run.bytes.from, run.bytes.to, run.composing)
			dump_i_rect(out, "visible-run", run.rect)
		}
	}
	for item in v.media {
		dump_printf(out, "geom media-id i %x\n", item.id)
		dump_i_rect(out, "media", item.rect)
	}
	for item in v.raw_media {
		dump_printf(out, "geom raw-media-id i %x\n", item.id)
		dump_i_rect(out, "raw-media", item.rect)
	}
	if reach, ok := v.paint_reach.?; ok {
		dump_printf(out, "geom paint-range i %x %x %x\n", reach.rows[0], reach.rows[1], reach.row_count)
		dump_printf(out, "geom paint-margin d %016x\n", transmute(u64)reach.margin)
		dump_i_rect(out, "paint-viewport", reach.viewport)
	}
}

@(test)
frame_ime_matches_row_walk :: proc(tt: ^testing.T) {
	body :: "one two three four five six seven eight\nabc שלום def\n￼\nlast"
	elements := [?]r.Rich_Element{
		{id = 9, pos = len("one two three four five six seven eight\nabc שלום def\n"),
		 display = .Block, media = r.Image{"frame", ""}, metrics = {width = 70, height = 32}},
	}
	options := test_options(100)
	options.inputs.viewport.h = 64
	for scroll in ([?]f32{0, 7.375, 64}) {
		options.inputs.scroll_y = scroll
		check_ime_walk(tt, Content{text = body, elements = elements[:], marked = {true, {0, 3}}}, options)
	}
	source, err := strings.repeat(FRAME_DUMP_LINE + "\n", 2048, context.allocator)
	if !testing.expect_value(tt, err, nil) {return}
	defer delete(source)
	options = test_options(540)
	options.inputs.viewport = {10, 20, 540, 704}
	options.font.size, options.font.line_height = 16, 20
	options.inputs.scroll_y = 20_480.375
	check_ime_walk(tt, Content{text = source[:len(source) - 1]}, options)
}

@(private = "file")
check_ime_walk :: proc(tt: ^testing.T, data: Content, options: Options) {
	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, context.allocator), Error.None) {return}
	defer workspace_destroy(&work)
	plan: Plan
	defer plan_destroy(&plan)
	if !testing.expect_value(tt, build(&plan, &work, data, options), Error.None) {return}

	v := view(&plan)
	// The old walk discards any row with an empty intersection before looking
	// at stops. Cache that exact filtering once for the exhaustive queries.
	oracle := make([dynamic]Ime_Row, 0, 0, context.allocator)
	defer delete(oracle)
	for row, i in v.rows {
		placed := row_ime_rect(v, i)
		if !is_empty(intersect(placed, v.inputs.viewport)) {
			if !testing.expect(tt, push(&oracle, Ime_Row{placed, row.ime.stops, row.ime.glyphs})) {return}
		}
	}
	if #config(FRAME_IME_START_LATE_CONTROL, false) {
		plan.data.viewport_rows[0] = min(plan.data.viewport_rows[0] + 1, plan.data.viewport_rows[1])
	}
	compare :: proc(tt: ^testing.T, plan: ^Plan_Data, rows: []Ime_Row, bytes: R) -> bool {
		want, hit := ime_bounds(rows, plan.view.inputs.viewport, bytes)
		got, found := frame_ime_bounds(plan, bytes)
		return testing.expectf(tt, got == want && found == hit, "IME %v got %v/%v want %v/%v", bytes, got, found, want, hit)
	}
	for row in v.rows {
		for stop in row.ime.stops {
			if !compare(tt, &plan.data, oracle[:], {stop.offset, stop.offset}) {return}
		}
		for glyph in row.ime.glyphs {
			if !compare(tt, &plan.data, oracle[:], glyph.bytes) {return}
		}
	}
	testing.expect(tt, compare(tt, &plan.data, oracle[:], {1, 0}))
	testing.expect(tt, compare(tt, &plan.data, oracle[:], {max(uint), max(uint)}))
}
