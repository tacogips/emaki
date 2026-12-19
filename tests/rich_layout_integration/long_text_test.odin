#+build darwin
#+test
package rich_layout_integration

// External integration checks for bounded long-paragraph layout through the
// public rich_layout and rich_editor APIs:
// - Single-segment control-replacement probe (LF -> U+200B) and MAX_TEXT_BYTES + 1 rejection
// - rich_editor two-pass reveal + second-pass failure rollback preserving prior plan pointers
// - Horizontal scroll (scroll_x and wheel dx) on unwrapped long paragraphs
// - IME bounds_for_range and character_index across scrolled views

import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import rc "../../odin/rich_commands"
import re "../../odin/rich_editor"
import rl "../../odin/rich_layout"
import t "../../odin/typography"
import gpu "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/text"
import window "../../vendor/gekko/window"

@(test)
single_segment_probe_replaces_controls_and_rejects_overflow :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: rl.Workspace
	p: rl.Plan
	testing.expect_value(tt, rl.workspace_init(&w, context.allocator), rl.Error.None)
	defer rl.workspace_destroy(&w)
	defer rl.plan_destroy(&p)

	opts := rl.Options{
		inputs = rl.Inputs{viewport = {0, 0, 400, 120}, wrap = false, wrap_width = 400},
		font   = t.Text_Style_Spec{size = 16, weight = 400, line_height = 20},
		foreground = {0, 0, 0, 1},
	}

	// Forced single-segment probe replaces embedded LF (1B) by U+200B (3B).
	rl.workspace_set_long_config(&w, rl.Long_Text_Config{force_long = true, max_request_bytes = 64, max_request_units = 64, target_payload = 16, halo_override = 4})
	sample := "alpha beta gamma delta\n"
	prep, stats, err := rl.probe_single_segment(&p, &w, sample, opts)
	testing.expect_value(tt, err, rl.Error.None)
	testing.expect_value(tt, prep, uint(len(sample) + 2))
	testing.expect(tt, stats.max_request_bytes <= 64)
	testing.expect_value(tt, len(rl.view(&p).rows), 1)

	// Post-replacement MAX_TEXT_BYTES + 1 is rejected with Overflow before any shaping.
	rl.workspace_set_long_config(&w, rl.Long_Text_Config{})
	over := make([]u8, gt.MAX_TEXT_BYTES - 1)
	defer delete(over)
	for i := 0; i < len(over) - 1; i += 1 {
		over[i] = 'a'
	}
	over[len(over) - 1] = '\n' // +2 bytes -> MAX_TEXT_BYTES + 1
	over_prep, over_stats, over_err := rl.probe_single_segment(&p, &w, string(over), opts)
	testing.expect_value(tt, over_err, rl.Error.Overflow)
	testing.expect_value(tt, over_prep, uint(gt.MAX_TEXT_BYTES + 1))
	testing.expect_value(tt, over_stats.shaping_requests, u64(0))
}

@(test)
editor_second_pass_failure_rolls_back_and_horizontal_scroll_works :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	b := strings.builder_make(context.allocator)
	defer strings.builder_destroy(&b)
	for _ in 0 ..< 40 {
		strings.write_string(&b, "abcdefghij ")
	}
	long_line := strings.to_string(b)

	style := re.Style{
		font        = t.Text_Style_Spec{size = 16, weight = 400, line_height = 20},
		wrap        = false,
		cursor      = .Bar,
		foreground  = {0, 0, 0, 1},
		caret       = {0, 0, 0, 1},
		composition = {0, 0, 1, 1},
	}
	panel: re.Panel
	testing.expect_value(tt, re.init(&panel, long_line, nil, style, context.allocator), re.Error.None)
	defer _ = re.destroy(&panel)

	box := gpu.Rect{0, 0, 240, 120}
	vp := re.Viewport{
		bounds  = box,
		clip    = box,
		metrics = window.Metrics{width = 240, height = 120, scale = 1, pixel_w = 240, pixel_h = 120, revision = 1},
		focused = true,
	}
	testing.expect_value(tt, re.configure(&panel, vp, style).err, re.Error.None)
	re.set_long_config(&panel, rl.Long_Text_Config{force_long = true, max_request_bytes = 128, max_request_units = 128, target_payload = 48, halo_override = 16})
	testing.expect_value(tt, re.layout(&panel), re.Error.None)

	// Capture live borrowed view pointers before triggering a two-pass reveal that fails on pass 2.
	v_before, vok := re.view(&panel)
	testing.expect(tt, vok)
	rows_ptr := raw_data(v_before.rows)
	text_ptr := raw_data(v_before.text)
	saved_scroll_x := re.state(&panel).scroll_x

	// Move caret to the far end (triggers horizontal reveal pass 2), inject Fail_Second_Pass.
	tail_u16 := uint(len(long_line))
	sel_res := re.dispatch(&panel, re.Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{tail_u16 - 5, tail_u16}}})
	testing.expect_value(tt, sel_res.err, re.Error.None)
	re.set_long_config(&panel, rl.Long_Text_Config{force_long = true, max_request_bytes = 128, max_request_units = 128, target_payload = 48, halo_override = 16, fault = .Fail_Second_Pass})
	testing.expect_value(tt, re.layout(&panel), re.Error.Native)
	testing.expect(tt, !re.state(&panel).current)
	testing.expect_value(tt, re.state(&panel).scroll_x, saved_scroll_x)
	// Prior plan pointers preserved intact across failed pass 2!
	testing.expect_value(tt, raw_data(rl.view(&panel.plan).rows), rows_ptr)
	testing.expect_value(tt, raw_data(rl.view(&panel.plan).text), text_ptr)

	// Clear fault and retry: succeeds, reveals tail horizontally, bounds_for_range & character_index succeed.
	re.set_long_config(&panel, rl.Long_Text_Config{force_long = true, max_request_bytes = 128, max_request_units = 128, target_payload = 48, halo_override = 16})
	testing.expect_value(tt, re.layout(&panel), re.Error.None)
	testing.expect(tt, re.state(&panel).current)
	testing.expect(tt, re.state(&panel).scroll_x > 100.0)
	rect, rok := re.bounds_for_range(&panel, rc.UTF16_Range{tail_u16 - 5, tail_u16})
	testing.expect(tt, rok && rect.w > 0)
	hit_u16, hok := re.character_index(&panel, rl.Point{rect.x + rect.w * 0.5, rect.y + rect.h * 0.5})
	testing.expect(tt, hok && hit_u16 >= tail_u16 - 6 && hit_u16 <= tail_u16)

	// Horizontal wheel scroll moves scroll_x back leftward.
	sx_before := re.state(&panel).scroll_x
	wh := re.dispatch(&panel, re.Event{kind = .Scroll, x = 100, y = 40, dx = 80, dy = 0, precise = true})
	testing.expect_value(tt, wh.err, re.Error.None)
	testing.expect(tt, re.state(&panel).scroll_x < sx_before)
}
