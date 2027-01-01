#+build darwin
#+test
package rich_layout

import "core:math"
import "core:strings"
import "core:testing"

@(test)
exact_content_row_positions :: proc(tt: ^testing.T) {
	count :: 16_384
	line_height :: f32(20.1)
	repeated, alloc_err := strings.repeat(FRAME_DUMP_LINE + "\n", count, context.allocator)
	if !testing.expect_value(tt, alloc_err, nil) {return}
	defer delete(repeated)
	long := repeated[:len(repeated) - 1]

	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, context.allocator), Error.None) {return}
	defer workspace_destroy(&work)
	plan: Plan
	defer plan_destroy(&plan)

	options := test_options(100)
	options.inputs.viewport.y = 23
	options.font.line_height = line_height
	body :: "one two three four five six seven eight\nlast"
	for scroll in ([?]f32{0, 60, 60.375}) {
		options.inputs.scroll_y = scroll
		if !testing.expect_value(tt, build(&plan, &work, {text = body}, options), Error.None) {return}
		if !testing.expect(tt, len(view(&plan).rows) > 2) {return}
		if !check_exact_positions(tt, view(&plan)) {return}
	}
	options.inputs.wrap_width = 540
	end_points := f64(line_height) * (count - 30)
	near_end := f32(i32(end_points))
	for scroll in ([?]f32{0, near_end, near_end + 0.375}) {
		options.inputs.scroll_y = scroll
		if !testing.expect_value(tt, build(&plan, &work, {text = long}, options), Error.None) {return}
		if !testing.expect_value(tt, len(view(&plan).rows), count) {return}
		if !check_exact_positions(tt, view(&plan)) {return}
	}
}

@(private = "file")
check_exact_positions :: proc(tt: ^testing.T, v: View) -> bool {
	line, y, offset := uint(0), f64(0), f32(0)
	translation := f64(v.inputs.viewport.y) - f64(v.inputs.scroll_y)
	for &row, i in v.rows {
		for line < row.visual.line {
			y += f64(v.heights[line])
			line += 1
			offset = 0
		}
		want := f32(y + f64(offset) + translation)
		got := row_top(v, i)
		if !testing.expectf(tt, transmute(u32)got == transmute(u32)want,
			"scroll %v row %d of %d: got %v, want %v", v.inputs.scroll_y, i, len(v.rows), got, want) {return false}
		offset += row.height
	}
	return true
}

@(test)
content_top_checks_range_and_cancellation :: proc(tt: ^testing.T) {
	top, err := content_top(-f32(1 << 39))
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, top, min(Content_Top))
	_, err = content_top(f32(1 << 39))
	testing.expect_value(tt, err, Error.Overflow)
	_, err = content_top(math.nan_f32())
	testing.expect_value(tt, err, Error.Invalid_Data)
	_, err = offset_top(max(Content_Top), 1.0 / TOP_UNIT)
	testing.expect_value(tt, err, Error.Overflow)

	top = Content_Top((i64(1) << 62) + 1)
	testing.expect_value(tt, project_top(top, -f64(1 << 38)), f32(1.0 / TOP_UNIT))
}
