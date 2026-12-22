#+build darwin
package rich_layout_integration

import "core:testing"
import NS "core:sys/darwin/Foundation"
import c "../../odin/rich_commands"
import d "../../odin/document"
import editor "../../odin/editor"
import lasso "../../odin/lasso"
import ll "../../odin/lasso/layout"
import l "../../odin/rich_layout"
import t "../../odin/typography"

// Surface publication through the exported API only. Font size 16 and wrap
// width 40 put two full-width scalars on each row of the second line.

// é猫, then 猫鳥 | 魚。 | 犬。 | 牛羊. Line 1 starts at byte 6.
@(private = "file")
BODY :: "\u00e9猫\n猫鳥魚。犬。牛羊"
@(private = "file")
LINE :: "猫鳥魚。犬。牛羊"

// The viewport starts right of a gutter. Scroll 50 hides line 0 and the first
// wrap of line 1 and cuts the rows above and below the middle one.
@(private = "file")
wrapped_options :: proc() -> l.Options {
	return l.Options {
		inputs = {viewport = {40, 0, 100, 40}, scroll_y = 50, wrap = true, wrap_width = 40},
		font = t.Text_Style_Spec{size = 16, weight = 400, line_height = 20},
		foreground = {0, 0, 0, 1},
	}
}

@(private = "file")
check_surface :: proc(test: ^testing.T, p: ^l.Plan, w: ^l.Workspace) {
	a := context.allocator
	published := l.view(p)
	live := published.inputs
	stamp, current := l.current_revision(p, live)
	if !testing.expect(test, current) {return}

	// Glyph advances belong to the system fallback font, so only the horizontal
	// extent is read from the published runs. Everything else is literal.
	if !testing.expect_value(test, len(published.visible), 3) {return}
	body := string(BODY)
	bytes := [3]l.R{{12, 18}, {18, 24}, {24, 30}}
	slices := [3]string{"魚。", "犬。", "牛羊"}
	widths: [3]i32
	for row, index in published.visible {
		if !testing.expect_value(test, len(row.runs), 1) {return}
		testing.expect_value(test, row.runs[0].bytes, bytes[index])
		testing.expect_value(test, body[row.runs[0].bytes.from:row.runs[0].bytes.to], slices[index])
		testing.expect_value(test, row.runs[0].rect.x, i32(40))
		widths[index] = row.runs[0].rect.w
		// Wider than one 16px scalar and within the wrap width.
		testing.expect(test, widths[index] > 16 && widths[index] <= 40)
	}

	frame, present, err := l.plan_frame(p, live, a)
	defer l.frame_destroy(&frame)
	if !testing.expect(test, present && err == .None) {return}
	testing.expect_value(test, frame.revision, stamp)
	converted, convert_err := ll.convert(ll.Frame_Source{frame.revision, frame.targets}, a)
	defer ll.converted_destroy(&converted)
	testing.expect_value(test, convert_err, lasso.Error.None)
	expected := [3]lasso.Target {
		{box = {40, 0, 40 + widths[0], 10}, kind = .Text, id = 1, from = 6, to = 12},
		{box = {40, 10, 40 + widths[1], 30}, kind = .Text, id = 1, from = 12, to = 18},
		{box = {40, 30, 40 + widths[2], 40}, kind = .Text, id = 1, from = 18, to = 24},
	}
	testing.expect_value(test, converted.frame.revision, stamp)
	if testing.expect_value(test, len(converted.frame.targets), 3) {
		for target, index in converted.frame.targets {
			testing.expect_value(test, target, expected[index])
		}
	}

	line, found := l.line_text(p, live, stamp, 1)
	testing.expect(test, found)
	testing.expect_value(test, line, LINE)
	_, unknown := l.line_text(p, live, stamp, 2)
	testing.expect(test, !unknown)
	blocks := []lasso.Block{{1, line}}
	inside := []lasso.Point{{41, 14}, {50, 14}, {50, 20}, {41, 20}}
	selected, select_err := lasso.extract(inside, converted.frame.targets, blocks, a)
	defer lasso.selection_destroy(&selected)
	testing.expect_value(test, select_err, lasso.Error.None)
	testing.expect_value(test, selected.text, "犬。")
	if testing.expect_value(test, len(selected.ranges), 1) {
		testing.expect_value(test, selected.ranges[0], lasso.Text_Range{1, 12, 18})
	}
	gutter := []lasso.Point{{1, 14}, {11, 14}, {11, 20}, {1, 20}}
	missed, miss_err := lasso.extract(gutter, converted.frame.targets, blocks, a)
	defer lasso.selection_destroy(&missed)
	testing.expect(test, miss_err == .None && len(missed.ranges) == 0 && missed.text == "")

	// Real wrapped rows answer locally and through a window origin.
	partial, partial_ok := l.revision_ime_bounds(p, live, stamp, {12, 18})
	testing.expect(test, partial_ok)
	testing.expect_value(test, partial, l.IRect{40, 0, widths[0], 10})
	local, local_ok := l.revision_ime_bounds(p, live, stamp, {18, 24})
	testing.expect(test, local_ok)
	testing.expect_value(test, local, l.IRect{40, 10, widths[1], 20})
	window, window_ok := l.ime_bounds_window(p, live, {7, 9}, {5, 7})
	testing.expect(test, window_ok)
	testing.expect_value(test, window, l.Rect{45, 17, f32(widths[1]), 20})

	// Only the selection start differs.
	drifted := live
	drifted.selection.anchor = 12
	_, stale := l.line_text(p, drifted, stamp, 1)
	testing.expect(test, !stale)

	// The same inputs published again reject the old stamp.
	options := wrapped_options()
	data := l.Content{text = BODY, selection = live.selection, revision = live.doc_version}
	testing.expect_value(test, l.build(p, w, data, options), l.Error.None)
	testing.expect(test, l.is_current(p, live))
	testing.expect(test, !l.is_revision_current(p, stamp, live))
	_, old_text := l.line_text(p, live, stamp, 1)
	testing.expect(test, !old_text)
	_, new_text := l.line_text(p, live, stamp + 1, 1)
	testing.expect(test, new_text)
	// IME freshness follows the same stamp on wrapped rows.
	_, old_ime := l.revision_ime_bounds(p, live, stamp, {18, 24})
	testing.expect(test, !old_ime)
	new_bounds, new_ime := l.revision_ime_bounds(p, live, stamp + 1, {18, 24})
	testing.expect(test, new_ime)
	testing.expect_value(test, new_bounds, l.IRect{40, 10, widths[1], 20})
	// The retained frame is unaffected by the replacement.
	if testing.expect_value(test, len(frame.targets), 3) {
		testing.expect_value(test, frame.targets[1].bytes, l.R{12, 18})
	}
}

@(test)
rich_and_code_selections_reach_the_lasso :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	testing.expect_value(test, l.workspace_init(&w, context.allocator), l.Error.None)
	defer l.workspace_destroy(&w)

	rich: c.Rich_Commands
	testing.expect_value(test, c.init(&rich, BODY), c.Error.None)
	defer c.destroy(&rich)
	c.set_selection(&rich, {18, 24})
	rich_plan: l.Plan
	defer l.plan_destroy(&rich_plan)
	if !testing.expect_value(test, l.build_commands(&rich_plan, &w, &rich, wrapped_options()), l.Error.None) {return}
	testing.expect_value(test, l.view(&rich_plan).inputs.selection, d.Selection{18, 24})
	check_surface(test, &rich_plan, &w)

	// Invalidation keeps cached shapes and a cache hit still takes a new stamp.
	live := l.view(&rich_plan).inputs
	stamp, _ := l.current_revision(&rich_plan, live)
	l.invalidate(&rich_plan)
	before := l.workspace_cache_stats(&w)
	testing.expect_value(test, l.build_commands(&rich_plan, &w, &rich, wrapped_options()), l.Error.None)
	after := l.workspace_cache_stats(&w)
	testing.expect(test, after.shape_hits + after.layout_hits > before.shape_hits + before.layout_hits)
	testing.expect(test, l.is_revision_current(&rich_plan, stamp + 1, live))

	code: editor.Engine
	if !testing.expect(test, editor.engine_init(&code, BODY, editor.config_default(), context.allocator) == .None) {return}
	defer editor.engine_destroy(&code)
	editor.engine_set_selection(&code, {18, 24})
	data := l.Content {
		text      = editor.engine_text(&code),
		selection = editor.engine_selection(&code),
		revision  = editor.engine_revision(&code),
	}
	code_plan: l.Plan
	defer l.plan_destroy(&code_plan)
	if !testing.expect_value(test, l.build(&code_plan, &w, data, wrapped_options()), l.Error.None) {return}
	testing.expect_value(test, l.view(&code_plan).inputs.selection, d.Selection{18, 24})
	check_surface(test, &code_plan, &w)
}

@(private = "file")
Action :: enum {
	Observe,
	Drift,
	Publish_A,
	Publish_B,
	Fail,
	Invalidate,
}

@(private = "file")
Step :: struct {
	action:  Action,
	stamp:   u64, // latest published stamp
	current: bool,
	text:    string, // first line of the retained snapshot
}

@(test)
publication_lifecycle_replays_the_action_table :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	a := context.allocator
	w: l.Workspace
	testing.expect_value(test, l.workspace_init(&w, a), l.Error.None)
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	options := options_for(400)
	options.inputs.wrap = false
	options.font = t.Text_Style_Spec{size = 16, weight = 400, line_height = 20}
	bad := options
	bad.font.size = 0

	steps := []Step {
		{.Observe, 0, false, ""},
		{.Publish_A, 1, true, "ab"},
		{.Publish_A, 2, true, "ab"},
		{.Drift, 2, false, "ab"},
		{.Observe, 2, true, "ab"},
		{.Fail, 2, true, "ab"},
		{.Invalidate, 2, false, "ab"},
		{.Invalidate, 2, false, "ab"},
		{.Fail, 2, false, "ab"},
		{.Publish_B, 3, true, "xyz"},
	}
	retained: l.Frame
	defer l.frame_destroy(&retained)
	for step, index in steps {
		live := options.inputs
		switch step.action {
		case .Observe:
		case .Drift:
			live.scroll_y = 1
		case .Publish_A:
			testing.expect_value(test, l.build(&p, &w, {text = "ab\ncd"}, options), l.Error.None)
		case .Publish_B:
			testing.expect_value(test, l.build(&p, &w, {text = "xyz"}, options), l.Error.None)
		case .Fail:
			testing.expect_value(test, l.build(&p, &w, {text = "xyz"}, bad), l.Error.Invalid_Data)
		case .Invalidate:
			l.invalidate(&p)
		}

		stamp, current := l.current_revision(&p, live)
		testing.expectf(test, current == step.current, "step %d current", index)
		testing.expect_value(test, stamp, step.stamp if step.current else 0)
		for candidate in u64(0) ..= 4 {
			want := step.current && candidate == step.stamp
			testing.expectf(test, l.is_revision_current(&p, candidate, live) == want, "step %d stamp %d", index, candidate)
			if !want {
				// Byte 0 exists in A and B, so only the stamp or freshness can miss.
				_, stale_text := l.line_text(&p, live, candidate, 0)
				_, stale_ime := l.revision_ime_bounds(&p, live, candidate, {0, 0})
				testing.expectf(test, !stale_text && !stale_ime, "step %d stale read %d", index, candidate)
			}
		}
		retained_line := l.view(&p).text
		if step.text == "ab" {
			testing.expect_value(test, retained_line, "ab\ncd")
		} else {
			testing.expect_value(test, retained_line, step.text)
		}
		line, found := l.line_text(&p, live, step.stamp, 0)
		testing.expectf(test, found == step.current, "step %d text", index)
		testing.expect_value(test, line, step.text if step.current else "")

		frame, present, err := l.plan_frame(&p, live, a)
		testing.expect_value(test, err, l.Error.None)
		testing.expectf(test, present == step.current, "step %d frame", index)
		if present {
			testing.expect_value(test, frame.revision, step.stamp)
			if step.text == "ab" {
				if testing.expect_value(test, len(frame.targets), 2) {
					testing.expect_value(test, frame.targets[0].id, u64(0))
					testing.expect_value(test, frame.targets[0].bytes, l.R{0, 2})
					testing.expect_value(test, frame.targets[1].id, u64(1))
					testing.expect_value(test, frame.targets[1].bytes, l.R{0, 2})
				}
			} else if testing.expect_value(test, len(frame.targets), 1) {
				testing.expect_value(test, frame.targets[0].bytes, l.R{0, 3})
			}
		}
		if index == 1 {
			retained = frame
		} else {
			l.frame_destroy(&frame)
		}

		// Byte 4 has a stop on the second row of A and none in B.
		bounds, bounded := l.revision_ime_bounds(&p, live, step.stamp, {4, 4})
		testing.expectf(test, bounded == (step.current && step.text == "ab"), "step %d ime", index)
		if bounded {
			testing.expect_value(test, bounds.y, i32(20))
			testing.expect_value(test, bounds.w, i32(0))
		}
	}

	// The frame taken at stamp 1 outlives replacement and destruction.
	l.invalidate(&p)
	l.plan_destroy(&p)
	testing.expect_value(test, retained.revision, u64(1))
	if testing.expect_value(test, len(retained.targets), 2) {
		testing.expect_value(test, retained.targets[1].id, u64(1))
	}
	_, gone := l.line_text(&p, options.inputs, 3, 0)
	testing.expect(test, !gone)
}

// The three publishers share one counter, so identical inputs through another
// entry point still retire the earlier stamp.
@(test)
every_publisher_advances_one_stamp :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	testing.expect_value(test, l.workspace_init(&w, context.allocator), l.Error.None)
	defer l.workspace_destroy(&w)
	rich: c.Rich_Commands
	testing.expect_value(test, c.init(&rich, "ab"), c.Error.None)
	defer c.destroy(&rich)
	p: l.Plan
	defer l.plan_destroy(&p)
	options := options_for(400)
	data := l.content(&rich)

	testing.expect_value(test, l.build(&p, &w, data, options), l.Error.None)
	live := l.view(&p).inputs
	testing.expect(test, l.is_revision_current(&p, 1, live))

	testing.expect_value(test, l.build_catalog(&p, &w, data, options), l.Error.None)
	testing.expect(test, l.is_revision_current(&p, 2, live))
	testing.expect(test, !l.is_revision_current(&p, 1, live))

	l.invalidate(&p)
	testing.expect_value(test, l.build_commands(&p, &w, &rich, options), l.Error.None)
	testing.expect(test, l.is_revision_current(&p, 3, live))
	testing.expect(test, !l.is_revision_current(&p, 2, live))
}

@(test)
every_live_input_and_owner_is_independent :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	testing.expect_value(test, l.workspace_init(&w, context.allocator), l.Error.None)
	defer l.workspace_destroy(&w)
	first, second: l.Plan
	defer l.plan_destroy(&first)
	defer l.plan_destroy(&second)
	data := l.Content{text = "abcd", selection = {1, 3}, marked = {true, {1, 2}}, revision = 5}
	options := options_for(400)
	for _ in 0 ..< 2 {
		testing.expect_value(test, l.build(&first, &w, data, options), l.Error.None)
	}
	testing.expect_value(test, l.build(&second, &w, data, options), l.Error.None)
	base := l.view(&first).inputs
	testing.expect(test, l.is_revision_current(&first, 2, base))
	testing.expect(test, l.is_revision_current(&second, 1, base))

	changed: [18]l.Inputs
	for &item in changed {item = base}
	changed[0].doc_version += 1
	changed[1].fold_version += 1
	changed[2].font_key += 1
	changed[3].content_key += 1
	changed[4].viewport.x += 1
	changed[5].viewport.y += 1
	changed[6].viewport.w += 1
	changed[7].viewport.h += 1
	changed[8].scroll_y += 1
	changed[9].wrap_width += 1
	changed[10].wrap = !changed[10].wrap
	changed[11].marked.present = false
	changed[12].marked.value.from = 0
	changed[13].marked.value.to = 3
	changed[14].selection.anchor = 0
	changed[15].selection.head = 4
	changed[16].selection = {3, 1}
	changed[17].marked = {}
	for live, index in changed {
		_, found := l.line_text(&first, live, 2, 0)
		testing.expectf(test, !found && !l.is_current(&first, live), "input %d", index)
	}
	testing.expect(test, l.is_revision_current(&first, 2, base))

	l.invalidate(&first)
	testing.expect(test, !l.is_current(&first, base))
	testing.expect(test, l.is_revision_current(&second, 1, base))
}
