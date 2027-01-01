#+build darwin
#+test
package rich_layout

import "core:math"
import "core:testing"
import c "../rich_commands"

@(test)
scroll_translation_uses_whole_pixels :: proc(tt: ^testing.T) {
	inputs := Inputs{viewport = {0, 11, 180, 70}}
	for scale in ([?]f32{1, 2, 3, 1.5}) {
		inputs.pixel_scale = scale
		for step in -512 ..= 512 {
			inputs.scroll_y = f32(step) / 64
			pixels := (f64(inputs.viewport.y) - frame_translation(inputs)) * f64(scale)
			testing.expectf(tt, abs(pixels - math.round(pixels)) < 1e-12 &&
				abs(pixels - f64(inputs.scroll_y) * f64(scale)) <= 0.5 + 1e-12,
				"scroll %v at %v pixels per point produces %v pixels", inputs.scroll_y, scale, pixels)
		}
	}
	inputs.pixel_scale = 2
	for scroll in ([?]f32{-0.25, 0.25}) {
		inputs.scroll_y = scroll
		testing.expect_value(tt, f64(inputs.viewport.y) - frame_translation(inputs), f64(scroll) * 2)
	}

	inputs = Inputs{viewport = {0, 1 << 30, 180, 70}, scroll_y = transmute(f32)u32(0x8000_0000)}
	v := View{inputs = inputs, translation = frame_translation(inputs)}
	testing.expect_value(tt, transmute(u32)frame_scroll(v), u32(0x8000_0000))
}

@(test)
retained_scroll_scale_matches_cold :: proc(tt: ^testing.T) {
	body :: "one two three four five six seven eight nine ten"
	editor: c.Rich_Commands
	if !testing.expect_value(tt, c.init(&editor, body), c.Error.None) {return}
	defer c.destroy(&editor)
	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, context.allocator), Error.None) {return}
	defer workspace_destroy(&work)
	retained, cold: Plan
	defer plan_destroy(&retained)
	defer plan_destroy(&cold)
	options := test_options(90)
	options.inputs.viewport = {0, 11, 90, 42}
	options.inputs.scroll_y = 7.375
	if !testing.expect_value(tt, build_commands(&retained, &work, &editor, options), Error.None) {return}
	before := view(&retained)
	for scale in ([?]f32{1, 2, 3, 1.5}) {
		options.inputs.pixel_scale = scale
		live := layout_inputs(content(&editor), options)
		testing.expect(tt, !is_current(&retained, live))
		invalidate(&retained)
		pending: Pending_Build
		// lifetime: retained owns its document and selection until commit or discard.
		defer pending_discard(&pending)
		if !testing.expect_value(tt, stage_refreshed_commands(&pending, &retained, retained.revision, &work, &editor, options), Error.None) ||
		   !testing.expect(tt, pending.borrows_document && pending.borrows_selection) ||
		   !testing.expect_value(tt, pending_commit(&pending, &retained), Error.None) ||
		   !testing.expect_value(tt, build_commands(&cold, &work, &editor, options), Error.None) {return}

		got := view(&retained)
		testing.expect(tt, is_current(&retained, live))
		testing.expect(tt, raw_data(got.rows) == raw_data(before.rows))
		want := math.round(f64(options.inputs.scroll_y) * f64(scale)) / f64(scale)
		testing.expect_value(tt, frame_scroll(got), f32(want))
		testing.expect_value(tt, row_top(got, 0), f32(f64(options.inputs.viewport.y) - want))
		if !views_equal(tt, got, view(&cold), "scale-only retained refresh") {return}
	}
	for bad in ([?]f32{-1, math.nan_f32(), transmute(f32)u32(0x7f80_0000)}) {
		options.inputs.pixel_scale = bad
		testing.expect_value(tt, build_commands(&cold, &work, &editor, options), Error.Invalid_Data)
	}
}
