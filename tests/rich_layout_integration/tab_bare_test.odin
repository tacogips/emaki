#+build darwin
package rich_layout_integration

// Rust rich_text_tests spans_style_utf8_and_tab_boundaries_and_override with its
// exact two spans and no token, line format or mark that could supply a default.
// Checked through colored_runs and through a real store and command layout. A
// second body adds a preceding line so absolute span offsets cannot be read as
// segment offsets. Unchanged X and the base color are additional Odin checks.

import "core:testing"
import NS "core:sys/darwin/Foundation"
import r "../../odin/rich"
import l "../../odin/rich_layout"
import c "../../odin/rich_commands"

@(test)
tab_bare_span_override :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	a := context.allocator
	base := l.Color{0.25, 0.5, 0.75, 1}
	bold_lined := l.Style{weight = 700, color = base, underline = {true, {base, 1}}}
	plain := l.Style{weight = 400, color = base}
	want := [3]l.Style{bold_lined, plain, plain}
	lengths := [3]uint{3, 3, 1}
	display := [3]l.R{{0, 3}, {3, 6}, {6, 7}}
	source := [3]l.R{{0, 3}, {3, 4}, {4, 5}}

	tabs, expand_err := l.expand_tabs("猫\tX", a)
	if !testing.expect_value(t, expand_err, l.Error.None) {return}
	defer l.expanded_destroy(&tabs, a)
	testing.expect_value(t, tabs.text, "猫   X")
	if !testing.expect_value(t, len(tabs.boundaries), 4) {return}
	for boundary, i in ([4]l.Boundary{{0, 0}, {3, 3}, {4, 6}, {5, 7}}) {
		testing.expect_value(t, tabs.boundaries[i], boundary)
	}

	for body, line in ([2]string{"猫\tX", "a\n猫\tX"}) {
		start := uint(len(body)) - 5
		spans := [2]r.Rich_Span {
			{from = start, to = start + 4, bold = {true, true}, underline = {true, true}},
			{from = start + 3, to = start + 4, bold = {true, false}, underline = {true, false}},
		}

		runs, runs_err := l.colored_runs(tabs, start, {base = plain, spans = spans[:]}, a)
		defer l.free_slice(runs, a)
		if !testing.expect_value(t, runs_err, l.Error.None) || !testing.expect_value(t, len(runs), 3) {return}
		for run, i in runs {
			testing.expect_value(t, run.len, lengths[i])
			testing.expect_value(t, run.style, want[i])
		}

		store: r.Rich_Store
		r.store_init(&store)
		defer r.store_destroy(&store)
		if !testing.expect_value(t, r.store_restore(&store, body, spans[:], nil, nil), r.Error.None) {return}
		editor: c.Rich_Commands
		if !testing.expect_value(t, c.init(&editor, body, &store), c.Error.None) {return}
		defer c.destroy(&editor)
		w: l.Workspace
		if !testing.expect_value(t, l.workspace_init(&w, a), l.Error.None) {return}
		defer l.workspace_destroy(&w)
		p: l.Plan
		defer l.plan_destroy(&p)
		options := options_for(600)
		options.font.weight = 400
		options.font.italic = false
		options.foreground = base
		options.inputs.wrap = false
		if !testing.expect_value(t, l.build_commands(&p, &w, &editor, options), l.Error.None) {return}
		view := l.view(&p)
		if !testing.expect_value(t, len(view.rows), line + 1) {return}

		if line == 1 {
			for piece in view.rows[0].pieces {
				testing.expect_value(t, piece.style, plain)
			}
		}
		covered: [7]bool
		for piece in view.rows[line].pieces {
			k := 0 if piece.display.from < 3 else (1 if piece.display.from < 6 else 2)
			testing.expect_value(t, piece.style, want[k])
			testing.expect(t, piece.display.to <= display[k].to)
			for g in piece.glyphs {
				testing.expect_value(t, g.bytes, l.R{start + source[k].from, start + source[k].to})
				if !testing.expect(t, g.display.from >= display[k].from && g.display.to <= display[k].to) {return}
				for i in g.display.from ..< g.display.to {covered[i] = true}
			}
		}
		for value in covered {testing.expect(t, value)}
	}
}
