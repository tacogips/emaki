#+test
package editor_scene

// Headless Gekko adapter tests: a real ui.Window, a deterministic shaped-text
// fixture and assertions on the committed commands, focus and capture.
// Run from the repository root with:
//   odin test odin/editor_scene -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$(raven home --create)/editor-scene-test"

import "core:testing"
import "core:mem"
import "core:unicode/utf8"
import "../document"
import "../editor"
import "../heightmap"
import ui "../../vendor/gekko/ui"

nan32 :: proc() -> f32 {
	bits: u32 = 0x7FC00000
	return transmute(f32)bits
}

sel :: proc(a, h: uint) -> document.Selection {
	return document.Selection{a, h}
}

// ---- shaped fixture -------------------------------------------------------
//
// Widths by UTF-8 size: 1 byte -> 10, 2 -> 15, 3 -> 20, 4 -> 30. For "a漢🙂"
// the byte stops 0,1,4,8 sit at x = 0,10,30,60: distinct and nonuniform.

Shape_Fixture :: struct {
	fail_hit:     bool,
	fail_measure: bool,
	interior:     bool, // hit returns byte 2 (inside 漢) for any x
	overshoot:    bool, // hit returns past the end of the line
}

scalar_width :: proc(size: int) -> f32 {
	switch size {
	case 1:
		return 10
	case 2:
		return 15
	case 3:
		return 20
	}
	return 30
}

fixture_measure :: proc(user: rawptr, row: uint, text: string, offset: uint) -> (x: f32, ok: bool) {
	f := (^Shape_Fixture)(user)
	if f.fail_measure || offset > uint(len(text)) {
		return 0, false
	}
	i := 0
	for i < int(offset) {
		_, n := utf8.decode_rune_in_string(text[i:])
		x += scalar_width(n)
		i += n
	}
	if i != int(offset) {
		return 0, false // not a scalar boundary
	}
	return x, true
}

fixture_hit :: proc(user: rawptr, row: uint, text: string, lx: f32) -> (offset: uint, ok: bool) {
	f := (^Shape_Fixture)(user)
	if f.fail_hit {
		return 0, false
	}
	if f.interior {
		return 2, true
	}
	if f.overshoot {
		return uint(len(text)) + 50, true
	}
	x: f32
	i := 0
	for i < len(text) {
		_, n := utf8.decode_rune_in_string(text[i:])
		w := scalar_width(n)
		if x + w > lx {
			break
		}
		x += w
		i += n
	}
	return uint(i), true
}

// ---- scene ----------------------------------------------------------------

VIEWPORT :: ui.Rect{0, 0, 300, 200}
CONTENT :: ui.Rect{10, 20, 100, 40}
SCENE_TEXT :: "a漢🙂\nxy\nlast"

Scene :: struct {
	w:      ui.Window,
	a:      Adapter,
	e:      editor.Engine,
	fx:     Shape_Fixture,
	shaper: Shaper,
}

scene_init :: proc(t: ^testing.T, s: ^Scene, text := SCENE_TEXT, read_only := false) {
	ui.window_init(&s.w)
	id, ok := ui.window_allocate_id(&s.w)
	testing.expect(t, ok)
	adapter_init(&s.a, id, style_default())
	cfg := editor.config_default()
	cfg.read_only = read_only
	testing.expect_value(t, editor.engine_init(&s.e, text, cfg), editor.Error.None)
	s.shaper = Shaper{user = &s.fx, hit = fixture_hit, measure = fixture_measure}
}

scene_destroy :: proc(s: ^Scene) {
	ui.window_close(&s.w)
	editor.engine_destroy(&s.e)
}

scene_frame :: proc(s: ^Scene, content := CONTENT) -> ui.Frame_Error {
	if err := adapter_build(&s.a, &s.e, &s.w, VIEWPORT, content, s.shaper); err != .None {
		return err
	}
	return adapter_commit(&s.a, &s.e, s.shaper, &s.w)
}

rects_with_color :: proc(w: ^ui.Window, color: ui.Color) -> [dynamic]ui.Rect {
	out: [dynamic]ui.Rect
	for c in ui.window_commands(w) {
		if c.kind == .Decoration && c.color == color {
			append(&out, c.rect)
		}
	}
	return out
}

// ---- tests ----------------------------------------------------------------

@(test)
frame_publishes_target_geometry_and_viewport :: proc(t: ^testing.T) {
	s: Scene
	scene_init(t, &s)
	defer scene_destroy(&s)
	testing.expect(t, !s.a.has_geometry)
	testing.expect_value(t, scene_frame(&s), ui.Frame_Error.None)
	testing.expect(t, s.a.has_geometry)
	testing.expect_value(t, s.a.content, CONTENT)
	testing.expect_value(t, editor.engine_viewport_height(&s.e), f32(40)) // applied only on commit
	cmds := ui.window_commands(&s.w)
	testing.expect_value(t, len(cmds), 1) // target only: unfocused, no selection
	if len(cmds) == 1 {
		testing.expect_value(t, cmds[0].kind, ui.Command_Kind.Target)
		testing.expect_value(t, cmds[0].id, s.a.id)
		testing.expect(t, cmds[0].focusable)
		testing.expect_value(t, cmds[0].mode, ui.Hit_Mode.Ordinary)
		testing.expect_value(t, cmds[0].rect, CONTENT)
	}
}

@(test)
focus_down_drag_outside_and_up :: proc(t: ^testing.T) {
	s: Scene
	scene_init(t, &s)
	defer scene_destroy(&s)
	testing.expect_value(t, scene_frame(&s), ui.Frame_Error.None)

	// Nonzero content origin: window (41,25) is local (31,5) -> row 0, stop at x=30.
	adapter_pointer_down(&s.a, &s.e, s.shaper, &s.w, ui.Point{41, 25})
	testing.expect_value(t, ui.window_focus(&s.w), s.a.id)
	testing.expect_value(t, ui.window_capture(&s.w), s.a.id)
	testing.expect(t, s.a.focused && s.a.caret_visible && s.a.dragging)
	testing.expect_value(t, editor.engine_selection(&s.e), sel(4, 4))

	adapter_pointer_move(&s.a, &s.e, s.shaper, &s.w, ui.Point{75, 25}) // local x 65 -> stop 8
	testing.expect_value(t, editor.engine_selection(&s.e), sel(4, 8))

	// Captured move far outside clamps to the visible content's bottom-right.
	adapter_pointer_move(&s.a, &s.e, s.shaper, &s.w, ui.Point{500, 500})
	testing.expect_value(t, editor.engine_selection(&s.e), sel(4, 11)) // end of row 1 ("xy")

	adapter_pointer_up(&s.a, &s.e, s.shaper, &s.w, ui.Point{500, 500})
	testing.expect_value(t, editor.engine_selection(&s.e), sel(4, 11))
	testing.expect(t, !s.a.dragging)
	testing.expect_value(t, ui.window_capture(&s.w), ui.NO_ID)
	testing.expect_value(t, ui.window_focus(&s.w), s.a.id) // Up does not blur

	// After Up an outside move is ignored.
	adapter_pointer_move(&s.a, &s.e, s.shaper, &s.w, ui.Point{500, 500})
	testing.expect_value(t, editor.engine_selection(&s.e), sel(4, 11))

	// Above the content, clamped to the top row.
	adapter_pointer_down(&s.a, &s.e, s.shaper, &s.w, ui.Point{41, 25})
	adapter_pointer_move(&s.a, &s.e, s.shaper, &s.w, ui.Point{-50, -50})
	testing.expect_value(t, editor.engine_selection(&s.e), sel(4, 0))
	adapter_pointer_up(&s.a, &s.e, s.shaper, &s.w, ui.Point{-50, -50})
}

@(test)
selection_rectangles_clip_to_text_bands :: proc(t: ^testing.T) {
	s: Scene
	scene_init(t, &s)
	defer scene_destroy(&s)
	testing.expect_value(t, scene_frame(&s), ui.Frame_Error.None)
	adapter_pointer_down(&s.a, &s.e, s.shaper, &s.w, ui.Point{41, 25})
	adapter_pointer_move(&s.a, &s.e, s.shaper, &s.w, ui.Point{500, 500})
	adapter_pointer_up(&s.a, &s.e, s.shaper, &s.w, ui.Point{500, 500})
	testing.expect(t, adapter_needs_redraw(&s.a, &s.e))
	testing.expect_value(t, scene_frame(&s), ui.Frame_Error.None)
	testing.expect(t, !adapter_needs_redraw(&s.a, &s.e))

	// Selection (4, 11): row 0 spans x 30..60 plus the LF marker; row 1 spans 0..20.
	// Row 2 starts at the bottom edge and is clipped away entirely. No caret for a range.
	rects := rects_with_color(&s.w, s.a.style.selection)
	defer delete(rects)
	testing.expect_value(t, len(rects), 2)
	if len(rects) == 2 {
		testing.expect_value(t, rects[0], ui.Rect{40, 20, 34, 20})
		testing.expect_value(t, rects[1], ui.Rect{10, 40, 20, 20})
	}
	carets := rects_with_color(&s.w, s.a.style.caret)
	defer delete(carets)
	testing.expect_value(t, len(carets), 0)
}

@(test)
caret_follows_focus_and_blur :: proc(t: ^testing.T) {
	s: Scene
	scene_init(t, &s)
	defer scene_destroy(&s)
	testing.expect_value(t, scene_frame(&s), ui.Frame_Error.None)
	adapter_pointer_down(&s.a, &s.e, s.shaper, &s.w, ui.Point{41, 25})
	adapter_pointer_up(&s.a, &s.e, s.shaper, &s.w, ui.Point{41, 25})
	testing.expect_value(t, scene_frame(&s), ui.Frame_Error.None)
	carets := rects_with_color(&s.w, s.a.style.caret)
	testing.expect_value(t, len(carets), 1)
	if len(carets) == 1 {
		testing.expect_value(t, carets[0], ui.Rect{40, 20, 1, 20})
	}
	delete(carets)

	// Blur hides the caret and clears any drag.
	adapter_pointer_down(&s.a, &s.e, s.shaper, &s.w, ui.Point{41, 25})
	adapter_deliver(&s.a, &s.e, s.shaper, &s.w, ui.request_focus(&s.w, ui.NO_ID))
	testing.expect(t, !s.a.caret_visible && !s.a.dragging && !s.a.focused)
	testing.expect_value(t, scene_frame(&s), ui.Frame_Error.None)
	carets = rects_with_color(&s.w, s.a.style.caret)
	defer delete(carets)
	testing.expect_value(t, len(carets), 0)
}

@(test)
cancel_ends_drag_without_blur :: proc(t: ^testing.T) {
	s: Scene
	scene_init(t, &s)
	defer scene_destroy(&s)
	testing.expect_value(t, scene_frame(&s), ui.Frame_Error.None)
	adapter_pointer_down(&s.a, &s.e, s.shaper, &s.w, ui.Point{41, 25})
	testing.expect(t, s.a.dragging)
	adapter_pointer_cancel(&s.a, &s.e, s.shaper, &s.w)
	testing.expect(t, !s.a.dragging)
	testing.expect_value(t, ui.window_capture(&s.w), ui.NO_ID)
	testing.expect_value(t, ui.window_focus(&s.w), s.a.id)
	testing.expect(t, s.a.caret_visible)
	// A later move must not extend.
	adapter_pointer_move(&s.a, &s.e, s.shaper, &s.w, ui.Point{75, 25})
	testing.expect_value(t, editor.engine_selection(&s.e), sel(4, 4))
}

@(test)
target_removal_delivers_cancel_and_blur :: proc(t: ^testing.T) {
	s: Scene
	scene_init(t, &s)
	defer scene_destroy(&s)
	testing.expect_value(t, scene_frame(&s), ui.Frame_Error.None)
	adapter_pointer_down(&s.a, &s.e, s.shaper, &s.w, ui.Point{41, 25})
	testing.expect(t, s.a.dragging && s.a.caret_visible)

	// A frame without the editor target: commit effects name the old ID.
	testing.expect_value(t, ui.begin_frame(&s.w, VIEWPORT), ui.Frame_Error.None)
	fx, err := ui.commit_frame(&s.w)
	testing.expect_value(t, err, ui.Frame_Error.None)
	adapter_deliver(&s.a, &s.e, s.shaper, &s.w, fx)
	testing.expect(t, !s.a.dragging && !s.a.caret_visible && !s.a.focused)
	testing.expect_value(t, ui.window_capture(&s.w), ui.NO_ID)
	testing.expect_value(t, ui.window_focus(&s.w), ui.NO_ID)
}

@(test)
failed_frame_keeps_prior_geometry :: proc(t: ^testing.T) {
	s: Scene
	scene_init(t, &s)
	defer scene_destroy(&s)
	testing.expect_value(t, scene_frame(&s), ui.Frame_Error.None)
	before := ui.window_commands(&s.w)
	n := len(before)

	// Invalid rectangle: nothing staged or published.
	bad := ui.Rect{10, 20, nan32(), 40}
	testing.expect_value(t, scene_frame(&s, bad), ui.Frame_Error.Invalid_Rect)
	testing.expect_value(t, s.a.content, CONTENT)
	testing.expect_value(t, editor.engine_viewport_height(&s.e), f32(40))
	testing.expect(t, !s.a.staged.valid)

	// A duplicate ID added by the host fails the commit.
	bigger := ui.Rect{10, 20, 100, 90}
	testing.expect_value(t, ui.begin_frame(&s.w, VIEWPORT), ui.Frame_Error.None)
	testing.expect_value(t, adapter_add(&s.a, &s.e, &s.w, bigger, s.shaper), ui.Frame_Error.None)
	testing.expect(t, s.a.staged.valid)
	testing.expect_value(
		t,
		ui.add_target(&s.w, s.a.id, ui.Rect{0, 0, 1, 1}, .Ordinary, true, ui.Color{}),
		ui.Frame_Error.Duplicate_Id,
	)
	testing.expect_value(t, adapter_commit(&s.a, &s.e, s.shaper, &s.w), ui.Frame_Error.Duplicate_Id)
	testing.expect_value(t, s.a.content, CONTENT) // unchanged
	testing.expect_value(t, editor.engine_viewport_height(&s.e), f32(40))
	testing.expect(t, !s.a.staged.valid)
	testing.expect_value(t, len(ui.window_commands(&s.w)), n)
	testing.expect_value(t, ui.window_commands(&s.w)[0].rect, CONTENT)
}

@(test)
wheel_routes_through_pick_and_scrolls_downward :: proc(t: ^testing.T) {
	s: Scene
	scene_init(t, &s)
	defer scene_destroy(&s)
	testing.expect_value(t, scene_frame(&s), ui.Frame_Error.None)
	testing.expect(t, !adapter_wheel(&s.a, &s.e, &s.w, ui.Point{500, 500}, 20))
	testing.expect(t, !adapter_wheel(&s.a, &s.e, &s.w, ui.Point{50, 30}, nan32()))
	testing.expect_value(t, editor.engine_scroll_top(&s.e), f32(0))
	testing.expect(t, adapter_wheel(&s.a, &s.e, &s.w, ui.Point{50, 30}, 20))
	testing.expect_value(t, editor.engine_scroll_top(&s.e), f32(20))
	testing.expect(t, adapter_needs_redraw(&s.a, &s.e)) // redraw although the revision is unchanged
	testing.expect_value(t, editor.engine_revision(&s.e), u64(0))
	testing.expect(t, adapter_wheel(&s.a, &s.e, &s.w, ui.Point{50, 30}, 500)) // clamps to max
	testing.expect_value(t, editor.engine_scroll_top(&s.e), f32(20))

	// With scroll 20 the window y 25 is local 5 + 20 -> row 1.
	adapter_pointer_down(&s.a, &s.e, s.shaper, &s.w, ui.Point{41, 25})
	testing.expect_value(t, editor.engine_selection(&s.e), sel(11, 11))
	adapter_pointer_up(&s.a, &s.e, s.shaper, &s.w, ui.Point{41, 25})
	testing.expect_value(t, scene_frame(&s), ui.Frame_Error.None)
	carets := rects_with_color(&s.w, s.a.style.caret)
	defer delete(carets)
	testing.expect_value(t, len(carets), 1)
	if len(carets) == 1 {
		testing.expect_value(t, carets[0], ui.Rect{30, 20, 1, 20}) // row 1 sits at the content top
	}
}

@(test)
overlapping_targets_pick_the_top_editor :: proc(t: ^testing.T) {
	s: Scene
	scene_init(t, &s)
	defer scene_destroy(&s)
	// A second editor in the same window, drawn above the first.
	b: Adapter
	eb: editor.Engine
	shaper_b := s.shaper
	id_b, ok := ui.window_allocate_id(&s.w)
	testing.expect(t, ok)
	adapter_init(&b, id_b, style_default())
	testing.expect_value(t, editor.engine_init(&eb, "xyz", editor.config_default()), editor.Error.None)
	defer editor.engine_destroy(&eb)

	content_b := ui.Rect{60, 20, 100, 40}
	testing.expect_value(t, ui.begin_frame(&s.w, VIEWPORT), ui.Frame_Error.None)
	testing.expect_value(t, adapter_add(&s.a, &s.e, &s.w, CONTENT, s.shaper), ui.Frame_Error.None)
	testing.expect_value(t, adapter_add(&b, &eb, &s.w, content_b, shaper_b), ui.Frame_Error.None)
	fx, err := ui.commit_frame(&s.w)
	testing.expect_value(t, err, ui.Frame_Error.None)
	adapter_publish(&s.a, &s.e)
	adapter_publish(&b, &eb)
	adapter_deliver(&s.a, &s.e, s.shaper, &s.w, fx)
	adapter_deliver(&b, &eb, shaper_b, &s.w, fx)

	// (70,30) lies in both rectangles: b wins focus, capture and wheel.
	fx2 := ui.input_down(&s.w, ui.Point{70, 30})
	adapter_deliver(&s.a, &s.e, s.shaper, &s.w, fx2)
	adapter_deliver(&b, &eb, shaper_b, &s.w, fx2)
	testing.expect_value(t, ui.window_focus(&s.w), id_b)
	testing.expect(t, b.dragging && !s.a.dragging && !s.a.caret_visible)
	testing.expect_value(t, editor.engine_selection(&s.e), sel(0, 0))
	testing.expect_value(t, editor.engine_selection(&eb), sel(1, 1)) // local x 10 -> stop 1
	testing.expect(t, !adapter_wheel(&s.a, &s.e, &s.w, ui.Point{70, 30}, 20))
	// (20,30) is only in a.
	fx3 := ui.input_up(&s.w, ui.Point{70, 30})
	adapter_deliver(&b, &eb, shaper_b, &s.w, fx3)
	testing.expect(t, !adapter_wheel(&b, &eb, &s.w, ui.Point{20, 30}, 20))
	testing.expect(t, adapter_wheel(&s.a, &s.e, &s.w, ui.Point{20, 30}, 20))
}

@(test)
failed_and_interior_hits :: proc(t: ^testing.T) {
	s: Scene
	scene_init(t, &s)
	defer scene_destroy(&s)
	testing.expect_value(t, scene_frame(&s), ui.Frame_Error.None)

	// A failed hit leaves the selection unchanged and starts no drag.
	editor.engine_set_selection(&s.e, sel(1, 1))
	s.fx.fail_hit = true
	adapter_pointer_down(&s.a, &s.e, s.shaper, &s.w, ui.Point{41, 25})
	testing.expect_value(t, editor.engine_selection(&s.e), sel(1, 1))
	testing.expect(t, !s.a.dragging)
	testing.expect_value(t, ui.window_focus(&s.w), s.a.id) // focus still changed
	adapter_pointer_up(&s.a, &s.e, s.shaper, &s.w, ui.Point{41, 25})

	// An interior hit is clamped back to a scalar boundary.
	s.fx.fail_hit = false
	s.fx.interior = true
	editor.engine_set_selection(&s.e, sel(8, 8))
	adapter_pointer_down(&s.a, &s.e, s.shaper, &s.w, ui.Point{41, 25})
	testing.expect_value(t, editor.engine_selection(&s.e), sel(1, 1)) // byte 2 retreats to 1
	adapter_pointer_up(&s.a, &s.e, s.shaper, &s.w, ui.Point{41, 25})

	// A hit past the line end is bounded to the line length before the line start is added.
	s.fx.interior = false
	s.fx.overshoot = true
	adapter_pointer_down(&s.a, &s.e, s.shaper, &s.w, ui.Point{41, 45}) // row 1 starts at byte 9
	testing.expect_value(t, editor.engine_selection(&s.e), sel(11, 11))
	adapter_pointer_up(&s.a, &s.e, s.shaper, &s.w, ui.Point{41, 45})
	s.fx.overshoot = false

	// A failed measurement skips geometry but never breaks the frame.
	s.fx.fail_measure = true
	editor.engine_select_all(&s.e)
	testing.expect_value(t, scene_frame(&s), ui.Frame_Error.None)
	rects := rects_with_color(&s.w, s.a.style.selection)
	defer delete(rects)
	testing.expect_value(t, len(rects), 0)
}

@(test)
read_only_editor_still_selects :: proc(t: ^testing.T) {
	s: Scene
	scene_init(t, &s, SCENE_TEXT, true)
	defer scene_destroy(&s)
	testing.expect_value(t, scene_frame(&s), ui.Frame_Error.None)
	adapter_pointer_down(&s.a, &s.e, s.shaper, &s.w, ui.Point{41, 25})
	adapter_pointer_move(&s.a, &s.e, s.shaper, &s.w, ui.Point{75, 25})
	adapter_pointer_up(&s.a, &s.e, s.shaper, &s.w, ui.Point{75, 25})
	testing.expect_value(t, editor.engine_selection(&s.e), sel(4, 8))
	applied, err := editor.engine_insert_text(&s.e, "x")
	testing.expect_value(t, err, editor.Error.None)
	testing.expect(t, !applied, "expected a rejection")
}

@(test)
wide_selection_is_clipped_to_content_and_lf_marker_on_empty_rows :: proc(t: ^testing.T) {
	s: Scene
	scene_init(t, &s, "漢漢漢漢漢漢") // 6 * 20 = 120 px in a 100 px wide content
	editor.engine_select_all(&s.e)
	testing.expect_value(t, scene_frame(&s), ui.Frame_Error.None)
	rects := rects_with_color(&s.w, s.a.style.selection)
	testing.expect_value(t, len(rects), 1)
	if len(rects) == 1 {
		testing.expect_value(t, rects[0], ui.Rect{10, 20, 100, 20})
	}
	delete(rects)
	scene_destroy(&s)

	// A selected LF on an empty row gets a narrow end marker.
	scene_init(t, &s, "\n\nx")
	defer scene_destroy(&s)
	editor.engine_set_selection(&s.e, sel(0, 2))
	testing.expect_value(t, scene_frame(&s), ui.Frame_Error.None)
	rects = rects_with_color(&s.w, s.a.style.selection)
	defer delete(rects)
	testing.expect_value(t, len(rects), 2)
	if len(rects) == 2 {
		testing.expect_value(t, rects[0], ui.Rect{10, 20, 4, 20})
		testing.expect_value(t, rects[1], ui.Rect{10, 40, 4, 20})
	}
}

@(test)
document_not_dependent_on_ui_types :: proc(t: ^testing.T) {
	// The core API takes only document and heightmap types; this guards the
	// layering by exercising it without a Window at all.
	e: editor.Engine
	testing.expect_value(t, editor.engine_init(&e, "plain", editor.config_default()), editor.Error.None)
	defer editor.engine_destroy(&e)
	applied, err := editor.engine_apply_edit(&e, document.Edit{0, 0, "x"}, sel(1, 1), .Programmatic, true)
	testing.expect_value(t, err, editor.Error.None)
	testing.expect(t, applied, "expected the operation to apply")
}

@(test)
layout_revision_and_block_hits :: proc(t: ^testing.T) {
	s: Scene
	scene_init(t, &s, "a\nb")
	defer scene_destroy(&s)
	testing.expect_value(t, scene_frame(&s), ui.Frame_Error.None)
	testing.expect(t, !adapter_needs_redraw(&s.a, &s.e))
	heightmap.set_blocks(editor.engine_heightmap_mut(&s.e), {{line = 0, above = 4, below = 4}})
	testing.expect(t, adapter_needs_redraw(&s.a, &s.e))
	testing.expect_value(t, scene_frame(&s), ui.Frame_Error.None)
	testing.expect(t, !adapter_needs_redraw(&s.a, &s.e))
	for y in ([?]f32{21, 46, 49}) {
		off, ok := adapter_hit(&s.a, &s.e, s.shaper, {10, y})
		testing.expect(t, ok)
		testing.expect_value(t, off, uint(2) if y == 49 else uint(0))
	}
}

@(test)
overflowing_clip_is_rejected :: proc(t: ^testing.T) {
	r := ui.Rect{3e38, 0, 3e38, 1}
	_, ok := clip_rect(r, r)
	testing.expect(t, !ok)
}

// Track the allocator captured at initialization as well as context.allocator.
// Warm both scene buffers with selection, capture and scrolling before sampling.
@(test)
steady_drag_scroll_and_commit_do_not_allocate :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	s: Scene
	scene_init(t, &s)
	defer scene_destroy(&s)
	testing.expect_value(t, scene_frame(&s), ui.Frame_Error.None)

	cycle :: proc(s: ^Scene) -> bool {
		start := ui.Point{41, 25}
		end := ui.Point{75, 25}
		adapter_pointer_down(&s.a, &s.e, s.shaper, &s.w, start)
		adapter_pointer_move(&s.a, &s.e, s.shaper, &s.w, end)
		if editor.engine_selection(&s.e) != sel(4, 8) || scene_frame(s) != .None {
			return false
		}
		adapter_pointer_up(&s.a, &s.e, s.shaper, &s.w, end)
		for dy in ([2]f32{10, -10}) {
			if !adapter_wheel(&s.a, &s.e, &s.w, start, dy) || scene_frame(s) != .None {
				return false
			}
			if editor.engine_scroll_top(&s.e) != (10 if dy > 0 else 0) {
				return false
			}
		}
		return true
	}

	for _ in 0..<4 {
		if !testing.expect(t, cycle(&s), "warm drag and scroll") {return}
	}
	before := track.total_allocation_count
	bytes := track.total_memory_allocated
	for _ in 0..<128 {
		if !cycle(&s) {
			testing.expect(t, false, "steady drag and scroll")
			return
		}
	}
	allocs, growth := track.total_allocation_count - before, track.total_memory_allocated - bytes
	testing.expect_value(t, allocs, 0)
	testing.expect_value(t, growth, 0)
}
