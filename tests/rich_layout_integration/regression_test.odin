#+build darwin
package rich_layout_integration

import "core:testing"
import NS "core:sys/darwin/Foundation"
import c "../../odin/rich_commands"
import d "../../odin/document"
import r "../../odin/rich"
import l "../../odin/rich_layout"
import t "../../odin/typography"

// Round 2 focused integration: only the exported API of rich_layout is used,
// against real CoreText shaping and a real rich_commands editor. It pins the
// reviewed defects (bidi boxes, cluster IME bounds, block hit testing) and the
// ownership rule that a published plan outlives every input.

options_for :: proc(width: i32) -> l.Options {
	return l.Options{
		inputs = {viewport = {0, 0, 400, 300}, wrap = true, wrap_width = width, font_key = 1, content_key = 1},
		font = t.default_scale().body,
		foreground = {0, 0, 0, 1},
	}
}

@(test)
bidi_boxes_and_selection_are_positive_and_disjoint :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	testing.expect_value(test, l.workspace_init(&w, context.allocator), l.Error.None)
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	text := "abc שלום مرحبا def"
	data := l.Content{text = text, selection = d.Selection{2, 15}}
	if !testing.expect_value(test, l.build(&p, &w, data, options_for(400)), l.Error.None) {return}
	frozen := l.view(&p)
	testing.expect(test, len(frozen.rows) >= 1)
	selected := 0
	for row, i in frozen.rows {
		for index in 0 ..< len(row.visual.runs) {
			run := l.row_run_rect(frozen, i, index)
			testing.expect(test, run.w >= 1)
			for j in index + 1 ..< len(row.visual.runs) {
				other := l.row_run_rect(frozen, i, j)
				testing.expect(test, run.x + run.w <= other.x || other.x + other.w <= run.x)
			}
		}
		for j in 0 ..< l.row_selection_count(frozen, i) {
			rect := l.row_selection_rect(frozen, i, j)
			testing.expect(test, rect.w > 0)
			selected += 1
		}
		for glyph in row.ime.glyphs {
			testing.expect(test, glyph.x1 >= glyph.x0)
		}
	}
	// With nothing else painted, the backgrounds are exactly the selection.
	testing.expect_value(test, l.background_count(frozen), selected)
	for row in frozen.rows {
		for position in row.positions {
			testing.expect(test, position.offset <= uint(len(text)))
		}
	}
}

@(test)
combining_cluster_bounds_cover_the_whole_cluster :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	testing.expect_value(test, l.workspace_init(&w, context.allocator), l.Error.None)
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	editor: c.Rich_Commands
	testing.expect_value(test, c.init(&editor, "é x"), c.Error.None)
	defer c.destroy(&editor)
	if !testing.expect_value(test, l.build_commands(&p, &w, &editor, options_for(400)), l.Error.None) {return}
	live := l.view(&p).inputs
	whole, whole_ok := l.ime_bounds_window(&p, live, {0, 2}, {})
	lead, lead_ok := l.ime_bounds_window(&p, live, {0, 1}, {})
	accent, accent_ok := l.ime_bounds_window(&p, live, {1, 2}, {})
	testing.expect(test, whole_ok && lead_ok && accent_ok)
	testing.expect(test, whole.w > 0)
	testing.expect_value(test, lead, whole)
	testing.expect_value(test, accent, whole)
}

@(test)
block_edges_and_lone_scalars_are_clickable :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	testing.expect_value(test, l.workspace_init(&w, context.allocator), l.Error.None)
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	elements := []r.Rich_Element {
		{id = 1, pos = 0, display = .Block, media = r.Image{"a", "b"}, metrics = {width = 100, height = 20}},
		{id = 2, pos = 4, display = .Block, media = r.Image{"a", "b"}, metrics = {width = 100, height = 20}},
	}
	data := l.Content{text = "￼A￼", elements = elements}
	if !testing.expect_value(test, l.build(&p, &w, data, options_for(400)), l.Error.None) {return}
	frozen := l.view(&p)
	testing.expect_value(test, len(frozen.rows), 3)
	live := frozen.inputs
	// The right half of the first block chooses its end edge, and the text
	// between the two markers is hit testable.
	end, end_ok := l.hit_test(&p, live, {395, 10})
	testing.expect(test, end_ok)
	testing.expect_value(test, end.position.offset, uint(3))
	testing.expect(test, end.media.present && end.media.value == 1)
	text, text_ok := l.hit_test(&p, live, {2, 25})
	testing.expect(test, text_ok)
	testing.expect_value(test, text.row, uint(1))
}

@(test)
published_plan_survives_edit_undo_and_destroy :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	p: l.Plan
	defer l.plan_destroy(&p)
	{
		w: l.Workspace
		testing.expect_value(test, l.workspace_init(&w, context.allocator), l.Error.None)
		defer l.workspace_destroy(&w)
		editor: c.Rich_Commands
		testing.expect_value(test, c.init(&editor, "日本語 abc"), c.Error.None)
		defer c.destroy(&editor)
		if !testing.expect_value(test, l.build_commands(&p, &w, &editor, options_for(300)), l.Error.None) {return}
		live := l.view(&p).inputs
		before, before_ok := l.ime_bounds_window(&p, live, {1, 2}, {})
		testing.expect(test, before_ok)
		changed, err := c.replace_ime(&editor, {}, "変換", .Mark)
		testing.expect(test, changed && err == .None)
		// A failed rebuild leaves the published plan and its borrows alone.
		failing := options_for(300)
		failing.font.size = 0
		rows_before := l.view(&p).rows
		testing.expect_value(test, l.build_commands(&p, &w, &editor, failing), l.Error.Invalid_Data)
		testing.expect(test, raw_data(l.view(&p).rows) == raw_data(rows_before))
		after, after_ok := l.ime_bounds_window(&p, live, {1, 2}, {})
		testing.expect(test, after_ok)
		testing.expect_value(test, after, before)
	}
	// Editor and workspace are gone; the plan still answers.
	live := l.view(&p).inputs
	testing.expect_value(test, l.view(&p).text, "日本語 abc")
	bounds, ok := l.ime_bounds_window(&p, live, {1, 2}, {})
	testing.expect(test, ok && bounds.w > 0)
	hit, hit_ok := l.hit_test(&p, live, {bounds.x + 1, bounds.y + 1})
	testing.expect(test, hit_ok)
	testing.expect_value(test, hit.position.units <= 3, true)
}
