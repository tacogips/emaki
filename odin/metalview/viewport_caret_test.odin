#+build darwin
#+test
package metalview

import "core:testing"
import "../editor"
import "../vim"
import metal "../../vendor/gekko/metal"

@(private = "file")
caret_view :: proc(e: ^editor.Engine) -> (v: View) {
	v.eng, v.size, v.style = e, 20, style_default()
	v.adapter.caret_visible = true
	v.root = {0, 0, 200, 100}
	v.content = {10, 0, 80, 100}
	return
}

// A caret within one caret width of the right edge arrives already clipped narrower than
// caret_width; it must still be found and reshaped.
@(test)
caret_found_when_clipped_at_right_edge :: proc(t: ^testing.T) {
	e: editor.Engine
	cfg := editor.config_default()
	cfg.vim_enabled = true
	if !testing.expect(t, editor.engine_init(&e, "abc", cfg, context.allocator) == .None) {
		return
	}
	defer editor.engine_destroy(&e)
	v := caret_view(&e)
	r := metal.Rect{89.5, 4, 0.5, 20}
	quads := [1]metal.Quad{{bounds = r, clip = r, rgba = v.style.editor.caret}}
	apply_caret_shape(&v, quads[:])
	testing.expect(t, v.caret_set)
}

// The Block caret paints behind the glyph, so it must not be fully opaque.
@(test)
block_caret_stays_translucent :: proc(t: ^testing.T) {
	e: editor.Engine
	cfg := editor.config_default()
	cfg.vim_enabled = true
	if !testing.expect(t, editor.engine_init(&e, "abc", cfg, context.allocator) == .None) {
		return
	}
	defer editor.engine_destroy(&e)
	v := caret_view(&e)
	testing.expect_value(t, editor.engine_cursor_shape(&e), vim.Cursor_Shape.Block)
	r := metal.Rect{10, 4, f64(v.style.editor.caret_width), 20}
	quads := [1]metal.Quad{{bounds = r, clip = r, rgba = v.style.editor.caret}}
	apply_caret_shape(&v, quads[:])
	testing.expect(t, quads[0].rgba[3] <= VIM_BLOCK_ALPHA)
	testing.expect(t, quads[0].rgba[3] > 0)
}

// A row cut off at the viewport bottom keeps its underline below the cut (nothing painted).
@(test)
underline_is_clipped_on_bottom_cut_row :: proc(t: ^testing.T) {
	clip := metal.Rect{0, 0, 100, 50}
	cut := shaped_caret(metal.Rect{10, 40, 2, 10}, clip, .Underline, 20, 20)
	testing.expect_value(t, cut.height, f64(0))
	whole := shaped_caret(metal.Rect{10, 20, 2, 20}, clip, .Underline, 20, 20)
	testing.expect_value(t, whole.y, f64(38))
	testing.expect_value(t, whole.height, f64(2))
}

// bridge.command_quad intersects the clip with the original one-point bar.
// Expanding that bar must respect the editor viewport and update both rectangles.
@(test)
caret_expands_inside_content_but_not_past_right_edge :: proc(t: ^testing.T) {
	e: editor.Engine
	cfg := editor.config_default()
	cfg.vim_enabled = true
	if !testing.expect(t, editor.engine_init(&e, "abc", cfg, context.allocator) == .None) {
		return
	}
	defer editor.engine_destroy(&e)
	v: View
	v.eng, v.size, v.style = &e, 20, style_default()
	v.adapter.caret_visible = true
	v.root = {0, 0, 200, 100}
	v.content = {10, 0, 80, 100}
	for x in ([]f64{10, 87}) {
		r := metal.Rect{x, 4, f64(v.style.editor.caret_width), 20}
		quads := [1]metal.Quad{{bounds = r, clip = r, rgba = v.style.editor.caret}}
		apply_caret_shape(&v, quads[:])
		testing.expect(t, v.caret_set)
		testing.expect_value(t, quads[0].bounds.width, min(f64(12), 90 - x))
		testing.expect_value(t, quads[0].clip, quads[0].bounds)
	}
}
