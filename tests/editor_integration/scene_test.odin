package editor_integration

import "core:testing"
import "../../odin/document"
import ed "../../odin/editor"
import es "../../odin/editor_scene"
import "../../odin/heightmap"
import ui "../../vendor/gekko/ui"
import br "../../vendor/gekko/bridge"
import metal "../../vendor/gekko/metal"

// Fixture caret stops for "あB" at x = 0, 16 and 24 points.
fixture_hit :: proc(_: rawptr, _: uint, _: string, x: f32) -> (uint, bool) {
	if x < 8 {return 0, true}
	if x < 20 {return 3, true}
	return 4, true
}

fixture_measure :: proc(_: rawptr, _: uint, _: string, off: uint) -> (f32, bool) {
	if off == 0 {return 0, true}
	if off == 3 {return 16, true}
	return 24, off == 4
}

@(test)
drag_projects_selection :: proc(t: ^testing.T) {
	e: ed.Engine
	if !testing.expect(t, ed.engine_init(&e, "あB", ed.config_default()) == .None) {return}
	defer ed.engine_destroy(&e)
	w: ui.Window
	ui.window_init(&w)
	defer ui.window_close(&w)
	id, ok := ui.window_allocate_id(&w)
	if !testing.expect(t, ok) {return}
	a: es.Adapter
	es.adapter_init(&a, id, es.style_default())
	s := es.Shaper{hit = fixture_hit, measure = fixture_measure}
	box := ui.Rect{10, 20, 150, 60}
	for pass in 0 ..< 2 {
		if !testing.expect(t, es.adapter_build(&a, &e, &w, box, box, s) == .None) {return}
		if !testing.expect(t, es.adapter_commit(&a, &e, s, &w) == .None) {return}
		if pass == 0 {
			es.adapter_pointer_down(&a, &e, s, &w, {11, 25})
			testing.expect_value(t, ui.window_capture(&w), id)
			es.adapter_pointer_up(&a, &e, s, &w, {26, 25})
			testing.expect_value(t, ui.window_capture(&w), ui.NO_ID)
			testing.expect_value(t, ed.engine_selected_text(&e), "あ")
		}
	}
	quads: [8]metal.Quad
	// The default transparent input surface produces no Metal quad.
	count, err := br.project(&w, quads[:])
	if !testing.expect(t, err == .None && count == 1) {return}
	testing.expect_value(t, quads[0].bounds.x, f64(10))
	testing.expect_value(t, quads[0].bounds.width, f64(16))
}

// Public-API check of the extracted adapter. Expectations come from the fixture
// constants (stops 0, 16, 24; content (10,20) 100x40), not from adapter helpers.
@(test)
reverse_drag_layout_change_redraws_and_repositions_selection :: proc(t: ^testing.T) {
	e: ed.Engine
	if !testing.expect(t, ed.engine_init(&e, "あB", ed.config_default()) == .None) {return}
	defer ed.engine_destroy(&e)
	w: ui.Window
	ui.window_init(&w)
	defer ui.window_close(&w)
	id, ok := ui.window_allocate_id(&w)
	if !testing.expect(t, ok) {return}
	a: es.Adapter
	es.adapter_init(&a, id, es.style_default())
	s := es.Shaper{hit = fixture_hit, measure = fixture_measure}
	viewport := ui.Rect{0, 0, 300, 200}
	content := ui.Rect{10, 20, 100, 40}

	if !testing.expect(t, es.adapter_build(&a, &e, &w, viewport, content, s) == .None) {return}
	if !testing.expect(t, es.adapter_commit(&a, &e, s, &w) == .None) {return}

	// Local x 24 -> byte 4; local x 16 -> byte 3: a leftward, directed drag.
	es.adapter_pointer_down(&a, &e, s, &w, {34, 25})
	testing.expect_value(t, ui.window_capture(&w), id)
	es.adapter_pointer_up(&a, &e, s, &w, {26, 25})
	testing.expect_value(t, ui.window_capture(&w), ui.NO_ID)
	testing.expect_value(t, ed.engine_selection(&e), document.Selection{4, 3})
	testing.expect_value(t, ed.engine_selected_text(&e), "B")
	testing.expect(t, es.adapter_needs_redraw(&a, &e))

	if !testing.expect(t, es.adapter_build(&a, &e, &w, viewport, content, s) == .None) {return}
	if !testing.expect(t, es.adapter_commit(&a, &e, s, &w) == .None) {return}
	testing.expect(t, !es.adapter_needs_redraw(&a, &e))

	// Layout-only change: four points above row zero, no engine revision bump.
	revision := ed.engine_revision(&e)
	heightmap.set_blocks(ed.engine_heightmap_mut(&e), {{line = 0, above = 4, below = 0}})
	testing.expect_value(t, ed.engine_revision(&e), revision)
	testing.expect(t, es.adapter_needs_redraw(&a, &e))

	if !testing.expect(t, es.adapter_build(&a, &e, &w, viewport, content, s) == .None) {return}
	if !testing.expect(t, es.adapter_commit(&a, &e, s, &w) == .None) {return}
	testing.expect(t, !es.adapter_needs_redraw(&a, &e))

	found := 0
	for c in ui.window_commands(&w) {
		if c.kind == .Decoration && c.color == a.style.selection {
			found += 1
			testing.expect_value(t, c.rect, ui.Rect{26, 24, 8, 20})
		}
	}
	testing.expect_value(t, found, 1)
}
