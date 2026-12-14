package main

import "core:fmt"
import strip "../../odin/strip"

apply :: proc(s: ^strip.Strip, cmd: strip.Command, viewport: u64) -> strip.Result {
	result := strip.apply(s, cmd, viewport)
	assert(result.status == .Ok)
	return result
}

sample :: proc(f, op: int) {
	widths := [?]strip.Width_Spec{
		strip.fixed_width(93), strip.proportion(1, 3),
		strip.proportion(2, 4), strip.proportion(2, 3),
	}
	viewports := [?]u64{1, 73, 177, 320, 1001}
	steps := [?]i64{min(i64), -1, 0, 1, max(i64)}
	zooms := [?]u32{1, 47, 130}
	cameras := [?]u64{0, 71, 5000}
	viewport := viewports[f % 5]
	n := f / 5 % 8
	config := strip.Config{
		gap       = u64(f / 40 % 2) * 7,
		min_width = 1 + u64(f / 80 % 2) * 41,
		center    = strip.Center_Mode(f % 3),
	}
	s: strip.Strip
	status := strip.init(&s, config)
	assert(status == .Ok)
	defer strip.release(&s)
	for p in 1 ..= n {
		apply(&s, strip.cmd_insert_column_after(u64(p), widths[(p + f) % 4]), viewport)
	}
	apply(&s, strip.cmd_focus_column(u64(f % max(n, 1))), viewport)
	if f >= 160 {
		apply(&s, strip.cmd_consume_right_into_focused(), viewport)
		apply(&s, strip.cmd_toggle_overview(55), viewport)
	}
	step := steps[f / 8 % 5]
	pane := u64(f % 9 + 1)
	commands := [?]strip.Command{
		strip.cmd_insert_column_after(99, widths[f % 4]),
		strip.cmd_close_pane(pane),
		strip.cmd_focus_step(step),
		strip.cmd_focus_column(u64(f % 10)),
		strip.cmd_focus_pane_step(step),
		strip.cmd_swap_columns(f % 2 == 1),
		strip.cmd_cycle_width_preset(),
		strip.cmd_toggle_maximize(),
		strip.cmd_consume_right_into_focused(),
		strip.cmd_expel_active_from_focused(),
		strip.cmd_set_center_mode(strip.Center_Mode((f + 1) % 3)),
		strip.cmd_toggle_overview(zooms[f % 3]),
		strip.cmd_set_camera_x(cameras[f % 3]),
		strip.cmd_open_adjacent(pane, widths[f % 4]),
	}
	result := apply(&s, commands[op], viewport)
	a, valid := strip.snapshot(&s)
	assert(valid)
	fmt.printf("%d %d %d %d %d %d %d", f, op, a.focus_column, a.camera_x, u8(a.center), a.mode.zoom_pct, strip.strip_width(&s, viewport))
	cursor, visible_ok := strip.visible_columns(&s, viewport, a.camera_x, a.camera_x + viewport)
	assert(visible_ok)
	span, more := strip.cursor_next(&cursor)
	for i in u64(0) ..< a.columns {
		col, ok := strip.column_at(&s, i)
		l, r, found := strip.column_bounds(&s, i, viewport)
		assert(ok && found)
		visible := more && span.index == i
		if visible {
			assert(span.left == l && span.right == r)
			span, more = strip.cursor_next(&cursor)
		}
		fmt.printf(" C:%d:%d:%d:%d:%d", col.active, int(col.maximized), l, r, int(visible))
		for j in u64(0) ..< col.panes {
			id, exists := strip.pane_at(&s, i, j)
			assert(exists)
			fmt.printf("/%d", id)
		}
	}
	assert(!more)
	for e in strip.result_events(&result) {
		switch e.kind {
		case .Layout_Changed: fmt.print(" L")
		case .Focus_Changed:  fmt.printf(" F:%d:%d", e.column, e.pane if e.has_pane else 0)
		case .Camera_Target:  fmt.printf(" X:%d", e.camera_x)
		case .Mode_Changed:   fmt.printf(" M:%d", e.mode.zoom_pct)
		case .Pane_Removed:   fmt.printf(" R:%d", e.pane)
		}
	}
	fmt.println()
}

main :: proc() {
	for f in 0 ..< 320 {
		for op in 0 ..< 14 {
			sample(f, op)
		}
	}
}
