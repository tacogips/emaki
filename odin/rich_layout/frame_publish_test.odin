#+build darwin
#+test
package rich_layout

import "core:strings"
import "core:testing"
import r "../rich"
import dec "../decor"

FRAME_RANGE_CONTROL :: #config(RICH_LAYOUT_FRAME_RANGE_CONTROL, 0)

@(test)
frame_publication_matches_walk :: proc(tt: ^testing.T) {
	body :: "one two three four five six seven eight\nabc שלום def\n￼\nlast"
	elements := [?]r.Rich_Element{
		{id = 9, pos = len("one two three four five six seven eight\nabc שלום def\n"),
		 display = .Block, media = r.Image{"frame", ""}, metrics = {width = 70, height = 32}},
	}
	spans := [?]r.Rich_Span{{from = 8, to = 11, highlight = {true, {1, 1, 0, 1}}}}
	source, err := strings.repeat(FRAME_DUMP_LINE + "\n", 2048, context.allocator)
	if !testing.expect_value(tt, err, nil) {return}
	defer delete(source)
	content := [?]Content{
		{text = body, elements = elements[:], spans = spans[:], selection = {4, 39}, marked = {true, {0, 3}}},
		{text = "￼\nlast", elements = []r.Rich_Element{{id = 1, pos = 0, display = .Block,
			media = r.Image{"tall", ""}, metrics = {width = 70, height = 200}}}, selection = {0, 3}},
		{text = body, elements = elements[:], spans = spans[:], selection = {0, len(body)}},
		{text = source[:len(source) - 1], selection = {0, uint(len(source) - 1)}},
	}

	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, context.allocator), Error.None) {return}
	defer workspace_destroy(&work)
	for fixture, i in content {
		options := test_options(100 if i < 3 else 540)
		options.inputs.viewport.h = 64
		if i == 2 {
			options.formats = []dec.Resolved_Line_Format{{line = 0, style = {background = Color{0, 0, 1, 1}}}}
		}
		plan: Plan
		defer plan_destroy(&plan)
		if !testing.expect_value(tt, build_with(&plan, &work, fixture, options, nil, capture = true), Error.None) {return}
		doc := &plan.data
		for scroll, j in ([?]f32{0, 7.375, 104, 500_000, -19.5, 7.375}) {
			inputs := doc.view.inputs
			inputs.scroll_y = scroll
			if j == 5 {inputs.viewport.y = 1 << 30}
			if !check_frame_walk(tt, doc, inputs, i == 1) {return}
		}
	}

	// A zero-height row can sit between a tall box and the next live row.
	doc: Plan_Data
	plan_data_init(&doc, context.allocator)
	defer plan_data_destroy(&doc, context.allocator)
	tops := [?]f32{0, 16, 64}
	for height, i in ([?]i32{64, 0, 23}) {
		top, err := content_top(tops[i])
		if !testing.expect_value(tt, err, Error.None) {return}
		if !testing.expect(tt, push(&doc.rows, Row{content_top = top, height = f32(height), visual = {box = {0, 20, height}}}) &&
		                       push(&doc.offsets, Row_Offsets{})) {return}
	}
	inputs := Inputs{viewport = {0, 0, 20, 12}, scroll_y = 20}
	if !testing.expect_value(tt, publish_slices(&doc, "", inputs, nil, nil, &work.audit), Error.None) {return}
	if !check_frame_walk(tt, &doc, inputs, false) {return}
	// Force the fallback with an out-of-order top and rebuild the document index.
	doc.rows[1].content_top, doc.rows[2].content_top = doc.rows[2].content_top, doc.rows[1].content_top
	other: Plan_Data
	plan_data_init(&other, context.allocator)
	defer plan_data_destroy(&other, context.allocator)
	if !testing.expect(tt, append_all(&other.rows, doc.rows[:]) && append_all(&other.offsets, doc.offsets[:])) {return}
	if !testing.expect_value(tt, publish_slices(&other, "", inputs, nil, nil, &work.audit), Error.None) {return}
	testing.expect(tt, !other.row_index.sorted)
	check_frame_walk(tt, &other, inputs, false)
}

@(private = "file")
check_frame_walk :: proc(tt: ^testing.T, doc: ^Plan_Data, inputs: Inputs, tall: bool) -> bool {
	stage: Plan_Data
	plan_data_init(&stage, context.allocator)
	defer plan_data_destroy(&stage, context.allocator)
	audit: Work_Audit
	if FRAME_RANGE_CONTROL == 2 && tall {doc.row_index.max_height /= 2}
	if !testing.expect_value(tt, publish_frame(&stage, doc, &doc.selection_part, doc.text, inputs,
		doc.measures.pen_bounds[:], doc.measures.boxes[:], &audit), Error.None) {return false}
	if FRAME_RANGE_CONTROL == 1 && stage.viewport_rows[0] < stage.viewport_rows[1] {
		stage.viewport_rows[0] += 1
	}
	v := stage.view
	first, end := len(v.rows), 0
	greatest := min(i32)
	paint := v.paint_reach.?
	first_paint, end_paint := len(v.rows), 0
	paint_top := f64(inputs.viewport.y) - paint.margin - 1
	paint_bottom := f64(inputs.viewport.y) + f64(inputs.viewport.h) + paint.margin + 1
	visible := 0
	for &row, i in v.rows {
		rect := row_rect(v, i)
		greatest = max(greatest, add_i32(rect.y, rect.h))
		if greatest > inputs.viewport.y {first = min(first, i)}
		if rect.y < add_i32(inputs.viewport.y, inputs.viewport.h) {end = i + 1}
		span := doc.offsets[i].pieces
		extent := paint_extent(&row, doc.measures.pen_bounds[span[0]:span[1]], row_top(v, i), doc.selection_part.caret, i)
		if extent.bottom >= paint_top && extent.top <= paint_bottom {
			first_paint = min(first_paint, i)
			end_paint = i + 1
		}
		clipped := intersect(rect, inputs.viewport)
		if is_empty(clipped) {continue}
		if !testing.expectf(tt, visible < len(v.visible), "visible row %v missing", i) {return false}
		got := v.visible[visible]
		visible += 1
		if !testing.expect(tt, got.rect == clipped && got.line == row.visual.line &&
			got.wrap_index == row.visual.wrap_index && got.bytes == row.visual.bytes) {return false}
		run_index := 0
		for run, j in row.visual.runs {
			clipped_run := intersect(row_run_rect(v, i, j), inputs.viewport)
			if is_empty(clipped_run) {continue}
			if !testing.expect(tt, run_index < len(got.runs) &&
				got.runs[run_index] == Geom_Run{run.bytes, clipped_run, run.composing}) {return false}
			run_index += 1
		}
		if !testing.expect_value(tt, run_index, len(got.runs)) {return false}
	}
	if !testing.expect_value(tt, visible, len(v.visible)) ||
	   !testing.expect_value(tt, stage.viewport_rows, [2]int{first, max(first, end)}) ||
	   !testing.expect_value(tt, paint.rows, [2]int{first_paint, max(first_paint, end_paint)}) {return false}

	top: Content_Top
	box, shown, row_index, bg, fixed := 0, 0, 0, 0, 0
	for height, line in v.heights {
		for box < len(doc.measures.boxes) && doc.measures.boxes[box].line == uint(line) {
			source := doc.measures.boxes[box]
			placed, err := offset_top(top, f64(source.stack_h))
			if !testing.expect_value(tt, err, Error.None) {return false}
			rect := IRect{source.x, sat_i32(floor32(project_top(placed, v.translation))), source.w, source.h}
			if clipped, ok := clipped_media(rect, inputs.viewport); ok {
				if !testing.expect(tt, shown < len(v.media) && shown < len(v.raw_media) &&
					v.media[shown] == Media{source.id, clipped} && v.raw_media[shown] == Media{source.id, rect}) {return false}
				shown += 1
			}
			box += 1
		}
		for row_index < len(v.rows) && v.rows[row_index].visual.line == uint(line) {
			row := &v.rows[row_index]
			rm := doc.measures.rows[row_index]
			count := rm.fixed_bg + (1 if rm.lead_bg else 0)
			// Old emission order: line background, highlights, selection.
			for j in 0 ..< count {
				source := doc.fixed_backgrounds[fixed]
				fixed += 1
				want := source.rect
				want.y = row_top(v, row_index)
				if rm.lead_bg && j == 0 {
					lead, err := offset_top(top, f64(rm.stack_h))
					if !testing.expect_value(tt, err, Error.None) {return false}
					want.y = project_top(lead, v.translation)
				}
				if !expect_background(tt, v.backgrounds, bg, Background{want, source.color}) {return false}
				bg += 1
			}
			for local in selection_rects_for_row(v, row_index) {
				want := local
				want.y = f32(row_rect(v, row_index).y) if row.block.present else row_top(v, row_index)
				if !expect_background(tt, v.backgrounds, bg, Background{want, doc.selection_part.placement.color}) {return false}
				bg += 1
			}
			row_index += 1
		}
		next, err := offset_top(top, f64(height))
		if !testing.expect_value(tt, err, Error.None) {return false}
		top = next
	}
	return testing.expect_value(tt, shown, len(v.media)) && testing.expect_value(tt, shown, len(v.raw_media)) &&
		testing.expect_value(tt, bg, len(v.backgrounds))
}


@(private = "file")
expect_background :: proc(tt: ^testing.T, backgrounds: []Background, index: int, want: Background) -> bool {
	return testing.expectf(tt, index < len(backgrounds) &&
		transmute([4]u32)backgrounds[index].rect == transmute([4]u32)want.rect &&
		transmute([4]u32)backgrounds[index].color == transmute([4]u32)want.color,
		"background %v differs from row-order emission", index)
}
