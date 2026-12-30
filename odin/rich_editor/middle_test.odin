#+build darwin
#+test
package rich_editor

import "core:testing"
import d "../drawing"
import rc "../rich_commands"

@(test)
middle_pans_embedded :: proc(t: ^testing.T) {
	for focused in ([2]bool{true, false}) {
		r: Canvas_Rig
		if !canvas_setup(t, &r) {return}
		defer canvas_teardown(t, &r)
		p := &r.f.p
		if !focused {
			_ = configure(p, tall_viewport(focused = false), r.f.style)
		} else {
			_ = dispatch(p, {kind = .Mark, text = "仮"})
			if !testing.expect(t, p.comp.active) {return}
		}
		block := canvas_block(&r.blocks, 5)
		block.doc.camera = {10, 20, 2}
		before := observe(p)
		tool, selected := block.doc.tool, block.doc.selected_id
		undo, redo := d.history_depths(&block.doc)
		at := point_in(p, 1, 60, 40)
		down := send(p, .Middle_Down, at)
		drag := send(p, .Middle_Drag, at + {30, -10})
		up := send(p, .Middle_Up, at + {30, -10})
		testing.expect(t, down.handled && drag.redraw && up.handled)
		testing.expect(t, !down.request_focus && !drag.changed && !up.changed)
		testing.expect_value(t, block.doc.camera, d.Canvas_Camera{-5, 25, 2})
		testing.expect_value(t, block.doc.tool, tool)
		testing.expect_value(t, block.doc.selected_id, selected)
		u, r_count := d.history_depths(&block.doc)
		testing.expect(t, u == undo && r_count == redo)
		testing.expect_value(t, p.focused, focused)
		testing.expect_value(t, observe(p), before)
	}
}

@(test)
left_and_middle_exclude :: proc(t: ^testing.T) {
	r: Canvas_Rig
	if !canvas_setup(t, &r) {return}
	defer canvas_teardown(t, &r)
	p := &r.f.p
	at := point_in(p, 1, 40, 40)
	_ = send(p, .Down, at)
	testing.expect(t, !send(p, .Middle_Down, at).handled)
	_ = send(p, .Up, at)
	testing.expect(t, send(p, .Middle_Down, at).handled)
	_ = send(p, .Drag, at + {10, 0})
	testing.expect(t, r.blocks.gesture.stamp.free)
	_ = send(p, .Down, at)
	testing.expect(t, !r.blocks.gesture.stamp.free)
	testing.expect(t, !send(p, .Middle_Drag, at + {20, 0}).handled)
	_ = send(p, .Up, at)
}

@(test)
pinch_keeps_the_point :: proc(t: ^testing.T) {
	r: Canvas_Rig
	if !canvas_setup(t, &r) {return}
	defer canvas_teardown(t, &r)
	p := &r.f.p
	block := canvas_block(&r.blocks, 5)
	block.doc.camera = {10, 20, 2}
	at := point_in(p, 1, 30, 40)
	selection := rc.selection(owner(p))
	result := dispatch(p, {kind = .Pinch, x = at.x, y = at.y, change = 1})
	testing.expect(t, result.handled && result.redraw && !result.changed)
	testing.expect_value(t, block.doc.camera, d.Canvas_Camera{17.5, 30, 4})
	testing.expect_value(t, rc.selection(owner(p)), selection)
}
