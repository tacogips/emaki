#+build darwin
#+test
package rich_layout

import "core:fmt"
import "core:testing"
import c "../rich_commands"

@(test)
whole_reservation_eliminates_growth_after_insert :: proc(tt: ^testing.T) {
	line :: "0123456789 12345678 0123456789 123456789"
	body: [2048 * (len(line) + 1) - 1]u8
	for i in 0 ..< 2048 {
		start := i * (len(line) + 1)
		copy(body[start:], line)
		if i < 2047 {body[start + len(line)] = '\n'}
	}
	commands: c.Rich_Commands
	if !testing.expect_value(tt, c.init(&commands, string(body[:]), nil), c.Error.None) {return}
	defer c.destroy(&commands)
	w: Workspace
	if !testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None) {return}
	defer workspace_destroy(&w)
	p, oracle: Plan
	defer plan_destroy(&p)
	defer plan_destroy(&oracle)
	count_slab_growths = true
	defer count_slab_growths = false
	slab_growths = 0
	options := test_options(540)
	if !testing.expect_value(tt, build_commands(&p, &w, &commands, options), Error.None) {return}
	cold_growths := slab_growths

	applied, err := c.insert(&commands, "x")
	if !testing.expect(tt, applied && err == .None) {return}
	slab_growths = 0
	if !testing.expect_value(tt, build_commands(&p, &w, &commands, options), Error.None) {return}
	warm_growths := slab_growths
	check_slab_capacities(tt, &p.data)

	whole_reserve_disabled = true
	defer whole_reserve_disabled = false
	slab_growths = 0
	if !testing.expect_value(tt, build_commands(&oracle, &w, &commands, options), Error.None) {return}
	disabled_growths := slab_growths
	// Count the first build on the same edited input, including its selection.
	fresh: Workspace
	if !testing.expect_value(tt, workspace_init(&fresh, context.allocator), Error.None) {return}
	defer workspace_destroy(&fresh)
	slab_growths = 0
	if !testing.expect_value(tt, build_commands(&oracle, &fresh, &commands, options), Error.None) {return}
	fmt.printf("SLAB_GROWTHS first=%d reserved=%d disabled=%d cold_edited=%d\n", cold_growths, warm_growths, disabled_growths, slab_growths)
	testing.expect(tt, cold_growths > 0 && disabled_growths > 0)
	testing.expect_value(tt, warm_growths, 0)
	testing.expect_value(tt, disabled_growths, slab_growths)
	views_equal(tt, view(&p), view(&oracle), "one insert with or without reservations")
}

check_slab_capacities :: proc(tt: ^testing.T, data: ^Plan_Data) {
	check_slab_capacity(tt, data.faces)
	check_slab_capacity(tt, data.face_ascents)
	check_slab_capacity(tt, data.details)
	check_slab_capacity(tt, data.rows)
	check_slab_capacity(tt, data.heights)
	check_slab_capacity(tt, data.line_offsets)
	check_slab_capacity(tt, data.visible)
	check_slab_capacity(tt, data.media)
	check_slab_capacity(tt, data.raw_media)
	check_slab_capacity(tt, data.backgrounds)
	check_slab_capacity(tt, data.fixed_backgrounds)
	check_slab_capacity(tt, data.pieces)
	check_slab_capacity(tt, data.piece_glyphs)
	check_slab_capacity(tt, data.glyphs)
	check_slab_capacity(tt, data.positions)
	check_slab_capacity(tt, data.marked_rects)
	check_slab_capacity(tt, data.selection_part.rects)
	check_slab_capacity(tt, data.selection_part.rows)
	check_slab_capacity(tt, data.runs)
	check_slab_capacity(tt, data.vis_runs)
	check_slab_capacity(tt, data.ime_stops)
	check_slab_capacity(tt, data.ime_glyphs)
	check_slab_capacity(tt, data.offsets)
	check_slab_capacity(tt, data.vis_offsets)
	check_slab_capacity(tt, data.scalar_bytes)
	check_slab_capacity(tt, data.scalar_units)
	check_slab_capacity(tt, data.measures.rows)
	check_slab_capacity(tt, data.measures.boxes)
	check_slab_capacity(tt, data.measures.stops)
	check_slab_capacity(tt, data.measures.bounds)
	check_slab_capacity(tt, data.measures.pen_bounds)
	check_slab_capacity(tt, data.measures.row_glyphs)
	check_slab_capacity(tt, data.measures.row_runs)
	check_slab_capacity(tt, data.measures.order)
	check_slab_capacity(tt, data.measures.lines)
}

check_slab_capacity :: proc(tt: ^testing.T, slab: [dynamic]$T, loc := #caller_location) {
	testing.expectf(tt, cap(slab) <= len(slab) + len(slab) / 8 + 16,
		"capacity %d exceeds the bound for length %d", cap(slab), len(slab), loc = loc)
}

@(test)
whole_reservation_ignores_counts_outside_the_band :: proc(tt: ^testing.T) {
	w: Workspace
	if !testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None) {return}
	defer workspace_destroy(&w)
	p, oracle: Plan
	defer plan_destroy(&p)
	defer plan_destroy(&oracle)
	options := test_options()
	if !build_text(tt, &p, &w, "a long line of text to prime the whole build", options) {return}
	previous := w.whole_counts
	count_slab_growths = true
	defer count_slab_growths = false
	slab_growths = 0
	if !build_text(tt, &p, &w, "short", options) {return}
	shrunk := slab_growths
	testing.expect(tt, shrunk > 0)
	testing.expect(tt, previous.text_len > w.whole_counts.text_len * 2)
	testing.expect_value(tt, w.whole_counts, whole_counts(&p.data))
	whole_reserve_disabled = true
	defer whole_reserve_disabled = false
	slab_growths = 0
	if !build_text(tt, &oracle, &w, "short", options) {return}
	testing.expect_value(tt, shrunk, slab_growths)
	views_equal(tt, view(&p), view(&oracle), "out of band")
}

@(test)
whole_reservation_allocation_failures_preserve_plan_and_counts :: proc(tt: ^testing.T) {
	state := Fail_State{backing = context.allocator}
	w: Workspace
	if !testing.expect_value(tt, workspace_init(&w, fail_allocator(&state)), Error.None) {return}
	defer workspace_destroy(&w)
	p: Plan
	defer plan_destroy(&p)
	options := test_options()
	if !build_text(tt, &p, &w, "first line 😀\nsecond line", options) {return}
	counts, stamp, before := w.whole_counts, p.revision, view(&p)
	updated := Content{text = "first line 😀\nsecond line!"}
	for ordinal in 1 ..= 4000 {
		state.count, state.fail_at = 0, ordinal
		err := build(&p, &w, updated, options)
		state.fail_at = 0
		if err == .None {
			testing.expect(tt, state.count < ordinal, "the final build reached the failed allocation")
			testing.expect_value(tt, w.whole_counts, whole_counts(&p.data))
			return
		}
		if !testing.expect_value(tt, err, Error.Out_Of_Memory) {return}
		testing.expect_value(tt, p.revision, stamp)
		testing.expect_value(tt, w.whole_counts, counts)
		testing.expect(tt, raw_data(view(&p).rows) == raw_data(before.rows))
		views_equal(tt, view(&p), before, "failed whole reservation build")
	}
	testing.expect(tt, false, "allocation sweep never reached success")
}
