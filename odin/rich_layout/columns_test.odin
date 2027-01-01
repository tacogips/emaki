#+build darwin
#+test
package rich_layout

import "core:testing"
import dec "../decor"
import c "../rich_commands"
import r "../rich"

@(test)
cells_wrap_inside_their_box :: proc(t: ^testing.T) {
	for body in ([2]string{"onemmmmmmlast", "one日本語の長い文章ですlast"}) {
		end := uint(len(body) - 4)
		boxes := [3]Column_Box{{{0, 3}, 0, 100, .Left, false}, {{3, end}, 100, 20, .Left, true},
			{{end, uint(len(body))}, 120, 80, .Left, false}}
		w: Workspace
		if !testing.expect_value(t, workspace_init(&w, context.allocator), Error.None) {return}
		defer workspace_destroy(&w)
		p: Plan
		defer plan_destroy(&p)
		if !testing.expect_value(t, build(&p, &w, {text = body, columns = boxes[:]}, test_options()), Error.None) {return}
		v := view(&p)
		if !testing.expect(t, len(v.rows) > 3) {return}
		testing.expect(t, row_top(v, 0) == row_top(v, 1) && row_top(v, 1) == row_top(v, len(v.rows) - 1))
		testing.expect_value(t, v.heights[0], f32(len(v.rows) - 2) * 20)
		at: uint
		for row in v.rows {
			testing.expect_value(t, row.visual.bytes.from, at)
			at = row.visual.bytes.to
			for pos in row.positions {
				testing.expect(t, pos.x >= row.column[0] && pos.x <= row.column[1] + 1.0/64)
			}
		}
		testing.expect_value(t, at, uint(len(body)))
	}
}

@(test)
right_cells_end_at_the_edge :: proc(t: ^testing.T) {
	body := "xxxxxxx"
	boxes := [1]Column_Box{{{0, 7}, 100, 24, .Right, true}}
	w: Workspace
	if !testing.expect_value(t, workspace_init(&w, context.allocator), Error.None) {return}
	defer workspace_destroy(&w)
	p: Plan
	defer plan_destroy(&p)
	if !testing.expect_value(t, build(&p, &w, {text = body, columns = boxes[:]}, test_options()), Error.None) {return}
	v := view(&p)
	testing.expect(t, len(v.rows) > 1)
	for _, i in v.rows {
		_, edge, ok := row_extent(v, i)
		testing.expectf(t, ok && abs(edge - 124) < 1.0/64, "line %d right edge is %v", i, edge)
	}
}

@(test)
hit_uses_the_column :: proc(t: ^testing.T) {
	boxes := [2]Column_Box{{{0, 1}, 0, 40, .Left, false}, {{1, 7}, 40, 16, .Left, true}}
	w: Workspace
	if !testing.expect_value(t, workspace_init(&w, context.allocator), Error.None) {return}
	defer workspace_destroy(&w)
	p: Plan
	defer plan_destroy(&p)
	if !testing.expect_value(t, build(&p, &w, {text = "Axxxxxx", columns = boxes[:]}, test_options()), Error.None) {return}
	h, ok := hit_test(&p, view(&p).inputs, {2, 45})
	testing.expect(t, ok && h.row == 0 && h.position.offset <= 1)
	h, ok = hit_test(&p, view(&p).inputs, {43, 45})
	testing.expect(t, ok && h.row == 3)
}

@(test)
row_extent_covers_the_row :: proc(t: ^testing.T) {
	w: Workspace
	if !testing.expect_value(t, workspace_init(&w, context.allocator), Error.None) {return}
	defer workspace_destroy(&w)
	editor: c.Rich_Commands
	body := "abc\nשלום\nabc שלום xyz\n\n"
	if !testing.expect_value(t, c.init(&editor, body), c.Error.None) {return}
	defer c.destroy(&editor)
	c.set_selection(&editor, {uint(len(body)), uint(len(body))})
	_, err := c.insert_element(&editor, r.Image{"a", "b"})
	if !testing.expect_value(t, err, c.Error.None) {return}
	p: Plan
	defer plan_destroy(&p)
	if !testing.expect_value(t, build(&p, &w, content(&editor), test_options()), Error.None) {return}
	v := view(&p)
	for row, i in v.rows {
		lo, hi, ok := row_extent(v, i)
		if row.block.present && len(row.positions) == 0 {testing.expect(t, !ok); continue}
		testing.expect(t, ok && hi >= lo)
		for piece in row.pieces {
			for g in piece.glyphs {testing.expect(t, g.pen.x >= lo && g.pen.x + g.advance.x <= hi)}
		}
		if i == 0 {testing.expect_value(t, hi, row.positions[len(row.positions)-1].x)}
	}
	_, _, bad := row_extent(v, -1)
	_, _, past := row_extent(v, len(v.rows))
	testing.expect(t, !bad && !past)
}

@(test)
bad_columns_are_refused :: proc(t: ^testing.T) {
	w: Workspace
	if !testing.expect_value(t, workspace_init(&w, context.allocator), Error.None) {return}
	defer workspace_destroy(&w)
	p: Plan
	defer plan_destroy(&p)
	for bad in ([5]Column_Box{{{0, 2}, 0, 100, .Left, true}, {{0, 0}, 0, 100, .Left, true},
		{{0, 4}, 0, 0, .Left, true}, {{0, 4}, -1, 100, .Left, true}, {{1, 4}, 0, 100, .Left, true}}) {
		boxes := [1]Column_Box{bad}
		testing.expect_value(t, build(&p, &w, {text = "日a", columns = boxes[:]}, test_options()), Error.Invalid_Data)
	}
}

@(test)
width_change_equals_a_cold_build :: proc(t: ^testing.T) {
	cmd: c.Rich_Commands
	if !testing.expect_value(t, c.init(&cmd, "abc\n日本\nשלום abc\n"), c.Error.None) {return}
	defer c.destroy(&cmd)
	w: Workspace
	if !testing.expect_value(t, workspace_init(&w, context.allocator), Error.None) {return}
	defer workspace_destroy(&w)
	p, cold: Plan
	defer plan_destroy(&p)
	defer plan_destroy(&cold)
	opts := test_options(1, false)
	opts.inputs.viewport.w = 1
	if !testing.expect_value(t, build_commands(&p, &w, &cmd, opts), Error.None) {return}
	lines := w.audit_lines
	stamp := p.revision
	invalidate(&p)
	opts.inputs.viewport.w, opts.inputs.wrap_width = 2000, 2000
	pending: Pending_Build
	defer pending_discard(&pending)
	if !testing.expect_value(t, stage_refreshed_commands(&pending, &p, stamp, &w, &cmd, opts), Error.None) {return}
	testing.expect_value(t, w.audit_lines, lines)
	if !testing.expect_value(t, pending_commit(&pending, &p), Error.None) {return}
	if !testing.expect_value(t, build(&cold, &w, content(&cmd), opts), Error.None) {return}
	a, b := view(&p), view(&cold)
	testing.expect_value(t, len(a.visible), len(b.visible))
	for _, i in b.rows {
		testing.expect_value(t, row_rect(a, i), row_rect(b, i))
		testing.expect_value(t, a.visible[i].rect, b.visible[i].rect)
	}
	for xy in ([3]Point{{0, 5}, {1500, 25}, {50, 45}}) {
		pa, oka := hit_test(&p, a.inputs, xy)
		pb, okb := hit_test(&cold, b.inputs, xy)
		testing.expect(t, oka == okb && pa == pb)
	}
}

@(test)
width_change_refuses_width_dependent_geometry :: proc(t: ^testing.T) {
	for scenario in 0 ..< 4 {
		cmd: c.Rich_Commands
		if !testing.expect_value(t, c.init(&cmd, "one two three"), c.Error.None) {return}
		defer c.destroy(&cmd)
		opts := test_options(50, scenario == 0)
		formats := [1]dec.Resolved_Line_Format{{line = 0, style = {background = Color{1, 0, 0, 1}}}}
		switch scenario {
		case 1:
			if !testing.expect_value(t, r.set_block(&cmd.store, 0, {align = .Right}), r.Error.None) {return}
		case 2: opts.formats = formats[:]
		case 3:
			_, e := c.insert_element(&cmd, r.Image{"a", "b"})
			if !testing.expect_value(t, e, c.Error.None) {return}
		}
		w: Workspace
		if !testing.expect_value(t, workspace_init(&w, context.allocator), Error.None) {return}
		defer workspace_destroy(&w)
		p: Plan
		defer plan_destroy(&p)
		if !testing.expect_value(t, build_commands(&p, &w, &cmd, opts), Error.None) {return}
		stamp := p.revision
		invalidate(&p)
		opts.inputs.viewport.w += 50
		opts.inputs.wrap_width += 50
		pending: Pending_Build
		defer pending_discard(&pending)
		testing.expect_value(t, stage_refreshed_commands(&pending, &p, stamp, &w, &cmd, opts), Error.Invalid_Data)
	}
}
