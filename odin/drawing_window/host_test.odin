#+test
#+build darwin
package emaki_drawing_window

// Headless host tests: the production hooks, dispatch, lifecycle and document owners with
// no AppKit window and no Metal. Pointer sequences enter through host_pointer, keys through
// host_key and resizes through host_resize, exactly as Gekko delivers them.

import "core:testing"
import d "../drawing"
import g "../drawing_input"
import window "../../vendor/gekko/window"

g_choice: Close_Choice
g_asked: int

fake_ask :: proc(h: ^Host, can_save: bool) -> Close_Choice {
	g_asked += 1
	return g_choice
}

demo_host :: proc(t: ^testing.T, read_only: bool) -> ^Host {
	h, ok := host_make_demo(read_only)
	testing.expect(t, ok, "the demo opens")
	if !ok {
		return nil
	}
	testing.expect(t, h.layout.valid && h.layout.canvas_valid && host_single_authority(h))
	return h
}

shapes_of :: proc(h: ^Host) -> []d.Shape {
	return d.shapes(host_canvas(h))
}

@(test)
test_host_rect_undo_redo :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	press_ctl(h, .Rect)
	testing.expect_value(t, host_canvas(h).tool, d.Draw_Tool.Rect)
	testing.expect_value(t, len(shapes_of(h)), 1)
	// Down and Drag keep a live capture and a preview without adding a shape.
	ax, ay := h.layout.canvas.x + 40, h.layout.canvas.y + 48
	bx, by := h.layout.canvas.x + 160, h.layout.canvas.y + 112
	pointer(h, .Down, ax, ay)
	testing.expect(t, h.route == .Canvas && h.token != 0)
	pointer(h, .Drag, bx, by)
	pv, has := g.preview(host_ctrl(h))
	_, is_rect := pv.kind.(d.Rect)
	testing.expect(t, has && is_rect, "a Rect preview is live")
	testing.expect_value(t, len(shapes_of(h)), 1)
	pointer(h, .Up, bx, by)
	testing.expect(t, h.route == .None)
	shapes := shapes_of(h)
	testing.expect_value(t, len(shapes), 2)
	rect, ok := shapes[1].kind.(d.Rect)
	testing.expect(t, ok && rect.a == d.Pt{40, 48} && rect.b == d.Pt{160, 112})
	testing.expect_value(t, shapes[1].id, u64(2))
	testing.expect(t, shapes[1].fill.present && shapes[1].fill.value[3] == 0.18)
	u, r := d.history_depths(host_canvas(h))
	testing.expect(t, u == 1 && r == 0)
	testing.expect(t, !h.lc.clean && h.lc.gen == 2, "one valid release is one edit")
	_, has = g.preview(host_ctrl(h))
	testing.expect(t, !has)
	// Undo back to the saved content is clean; redo returns the same geometry.
	press_ctl(h, .Undo)
	testing.expect_value(t, len(shapes_of(h)), 1)
	testing.expect(t, h.lc.clean)
	u, r = d.history_depths(host_canvas(h))
	testing.expect(t, u == 0 && r == 1)
	press_ctl(h, .Redo)
	shapes = shapes_of(h)
	rect, ok = shapes[1].kind.(d.Rect)
	testing.expect(t, len(shapes) == 2 && ok && rect.a == d.Pt{40, 48} && shapes[1].id == 2)
	testing.expect(t, !h.lc.clean)
	// Cmd-Z and Cmd-Shift-Z take the same route.
	testing.expect(t, key(h, window.KEY_Z, {.Command}))
	testing.expect_value(t, len(shapes_of(h)), 1)
	testing.expect(t, key(h, window.KEY_Z, {.Command, .Shift}))
	testing.expect_value(t, len(shapes_of(h)), 2)
	ok2, why := lc_invariants(&h.lc)
	testing.expectf(t, ok2, "%s", why)
}

@(test)
test_host_toolbar_state_reflects_the_document :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	press_ctl(h, .Ellipse)
	press_ctl(h, .Green)
	press_ctl(h, .Width_Plus)
	press_ctl(h, .Width_Plus)
	f := host_facts(h)
	testing.expect_value(t, f.tool, d.Draw_Tool.Ellipse)
	testing.expect_value(t, f.width, f32(4.5))
	testing.expect(t, ctl_state(f, .Ellipse).active && !ctl_state(f, .Rect).active)
	testing.expect(t, ctl_state(f, .Green).active && !ctl_state(f, .Cyan).active)
	testing.expect(t, !ctl_state(f, .Undo).enabled && !ctl_state(f, .Redo).enabled && !ctl_state(f, .Save).enabled)
	press_ctl(h, .Width_Minus)
	testing.expect_value(t, host_canvas(h).stroke_width, f32(3.5))
	press_ctl(h, .Zoom_Plus)
	testing.expect_value(t, host_canvas(h).camera.zoom, f32(1.2))
	press_ctl(h, .Zoom_Minus)
	testing.expect_value(t, host_canvas(h).camera.zoom, f32(1.0))
	testing.expect(t, h.lc.clean, "zoom back to the original camera is clean")
}

@(test)
test_host_read_only_blocks_edits_but_allows_navigation :: proc(t: ^testing.T) {
	h := demo_host(t, true)
	if h == nil {return}
	defer host_free(h)
	testing.expect(t, !h.lc.editable && !h.doc.ctrl.editable)
	press_ctl(h, .Rect)
	testing.expect_value(t, host_canvas(h).tool, d.Draw_Tool.Pen)
	testing.expect_value(t, status_text(h), "read-only")
	drag_rect(h, 40, 48, 160, 112)
	testing.expect_value(t, len(shapes_of(h)), 1)
	testing.expect(t, h.route == .None)
	// Zoom works in read-only.
	press_ctl(h, .Zoom_Plus)
	testing.expect(t, host_canvas(h).camera.zoom > 1)
	// Space plus primary drag pans through the middle button.
	testing.expect(t, key(h, window.KEY_SPACE))
	testing.expect(t, h.space)
	ax, ay := h.layout.canvas.x + 50, h.layout.canvas.y + 50
	pointer(h, .Down, ax, ay)
	testing.expect(t, h.route == .Pan)
	pointer(h, .Drag, ax + 30, ay + 12)
	pointer(h, .Up, ax + 30, ay + 12)
	testing.expect(t, host_canvas(h).camera.pan_x != 0 && host_canvas(h).camera.pan_y != 0)
	testing.expect(t, key(h, window.KEY_SPACE, {}, .Up))
	testing.expect(t, !h.space)
	// Shortcuts and Save are refused; nothing becomes dirty or writable.
	_ = key(h, window.KEY_Z, {.Command})
	_ = key(h, window.KEY_S, {.Command})
	testing.expect_value(t, status_text(h), "read-only: not saved")
	testing.expect(t, h.lc.clean && h.lc.baseline == 1 && h.io_calls == 0)
	testing.expect_value(t, lc_save_begin(&h.lc), Save_Auth.Read_Only)
	// A read-only session closes without a decision.
	testing.expect(t, host_close_intent(h))
	testing.expect(t, h.lc.phase == .Stopping)
}

@(test)
test_host_press_and_release_rules :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	// A press on a control released elsewhere does not activate it.
	x, y := cell_center(h.layout.cells[Ctl.Rect])
	pointer(h, .Down, x, y)
	pointer(h, .Up, h.layout.canvas.x + 10, h.layout.canvas.y + 10)
	testing.expect_value(t, host_canvas(h).tool, d.Draw_Tool.Pen)
	// A canvas drag released over a control never reaches the button.
	press_ctl(h, .Rect)
	ax, ay := h.layout.canvas.x + 40, h.layout.canvas.y + 48
	pointer(h, .Down, ax, ay)
	rx, ry := cell_center(h.layout.cells[Ctl.Red])
	pointer(h, .Drag, rx, ry)
	pointer(h, .Up, rx, ry)
	testing.expect(t, h.route == .None)
	testing.expect(t, swatch_matches(host_canvas(h).active_color, .Cyan), "the release was not routed to the Red button")
	// An orphan release is ignored.
	before := len(shapes_of(h))
	pointer(h, .Up, ax, ay)
	testing.expect_value(t, len(shapes_of(h)), before)
	// A zero-area gesture adds nothing.
	pointer(h, .Down, ax, ay)
	pointer(h, .Up, ax, ay)
	testing.expect_value(t, len(shapes_of(h)), before)
}

@(test)
test_host_cancel_paths_clear_capture :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	press_ctl(h, .Rect)
	ax, ay := h.layout.canvas.x + 40, h.layout.canvas.y + 48
	pointer(h, .Down, ax, ay)
	testing.expect(t, h.route == .Canvas)
	testing.expect(t, key(h, window.KEY_ESCAPE))
	testing.expect(t, h.route == .None && g.state(host_ctrl(h)).left == 0)
	pointer(h, .Up, ax + 50, ay + 50)
	testing.expect_value(t, len(shapes_of(h)), 1)
	// Focus loss.
	pointer(h, .Down, ax, ay)
	host_focus(nil, h, false)
	testing.expect(t, h.route == .None && g.state(host_ctrl(h)).left == 0 && !h.space)
	// Resize mid-drag.
	pointer(h, .Down, ax, ay)
	smaller := HEADLESS_METRICS
	smaller.width, smaller.height, smaller.pixel_w, smaller.pixel_h = 1040, 680, 1040, 680
	smaller.revision = 2
	host_resize(nil, h, smaller)
	testing.expect(t, h.route == .None && g.state(host_ctrl(h)).left == 0)
	pointer(h, .Up, ax + 50, ay + 50)
	testing.expect_value(t, len(shapes_of(h)), 1)
	testing.expect(t, host_bounds_match(h))
}

@(test)
test_host_first_resize_coalescing_and_suspend :: proc(t: ^testing.T) {
	h, h_err := host_make(.Demo, false)
	assert(h_err == nil)
	defer host_free(h)
	testing.expect(t, host_open_demo(h))
	testing.expect(t, !h.have_metrics && !h.layout.valid)
	testing.expect(t, !host_ctrl(h).bounds.present, "no bounds before the first sample")
	host_resize(nil, h, HEADLESS_METRICS)
	testing.expect(t, h.have_metrics && h.layout.valid, "the first sample is new even at the configured size")
	demand := h.lc.demand
	testing.expect(t, demand > 1 && h.display_requests > 0)
	m := HEADLESS_METRICS
	m.revision = 9
	host_resize(nil, h, m)
	testing.expect_value(t, h.lc.demand, demand)
	// A scale-only change invalidates.
	retina := HEADLESS_METRICS
	retina.scale, retina.pixel_w, retina.pixel_h, retina.revision = 2, 2200, 1440, 10
	host_resize(nil, h, retina)
	testing.expect_value(t, h.lc.demand, demand + 1)
	// Transient zero size suspends and clears the bounds; the next valid sample resumes.
	zero := HEADLESS_METRICS
	zero.width, zero.pixel_w, zero.revision = 0, 0, 11
	host_resize(nil, h, zero)
	testing.expect(t, h.lc.susp && !h.layout.valid && !host_ctrl(h).bounds.present)
	host_resize(nil, h, HEADLESS_METRICS)
	testing.expect(t, !h.lc.susp && h.layout.valid && host_ctrl(h).bounds.present)
	ok, why := lc_invariants(&h.lc)
	testing.expectf(t, ok, "%s", why)
}

@(test)
test_host_nested_resize_is_coalesced_and_applied_once :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	m1, m2 := HEADLESS_METRICS, HEADLESS_METRICS
	m1.width, m1.height, m1.pixel_w, m1.pixel_h = 900, 600, 900, 600
	m2.width, m2.height, m2.pixel_w, m2.pixel_h = 1040, 680, 1040, 680
	h.busy = true
	host_resize(nil, h, m1)
	host_resize(nil, h, m2)
	testing.expect(t, h.has_pending_resize && h.resize_coalesced == 2)
	testing.expect_value(t, h.layout.size, [2]f64{1100, 720})
	// Events during the section are refused before any host flag changes.
	pointer(h, .Down, 10, 10)
	testing.expect(t, h.route == .None && h.nested_dropped > 0)
	host_leave(h)
	testing.expect_value(t, h.layout.size, [2]f64{1040, 680})
	testing.expect(t, !h.has_pending_resize && !h.busy)
}

@(test)
test_host_dirty_close_decision :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	h.ask = fake_ask
	// A clean session closes without asking.
	clean := demo_host(t, false)
	if clean != nil {
		testing.expect(t, host_close_intent(clean))
		testing.expect(t, clean.lc.phase == .Stopping && clean.close_requests == 1)
		host_free(clean)
	}
	press_ctl(h, .Rect)
	drag_rect(h, 40, 48, 160, 112)
	testing.expect(t, !h.lc.clean)
	// The close is vetoed and a decision is scheduled outside the callback.
	testing.expect(t, !host_close_intent(h))
	testing.expect(t, h.lc.phase == .Live && h.decision_pending && g_asked == 0)
	// Cancel keeps the session open and its edits.
	g_choice, g_asked = .Cancel, 0
	host_run_decision(h)
	testing.expect_value(t, g_asked, 1)
	testing.expect(t, h.lc.phase == .Live && !h.lc.clean && h.close_requests == 0)
	// Nested close intents are coalesced, not bypassed.
	h.busy = true
	testing.expect(t, !host_close_intent(h))
	testing.expect(t, h.close_intent)
	h.busy = false
	h.close_intent = false
	// Save is not authorized for the in-memory demo.
	testing.expect(t, !host_can_save(h))
	g_choice = .Save
	testing.expect(t, !host_close_intent(h))
	host_run_decision(h)
	testing.expect(t, h.lc.phase == .Live, "Save without authority does not close")
	// Explicit Discard closes and writes nothing.
	g_choice = .Discard
	testing.expect(t, !host_close_intent(h))
	host_run_decision(h)
	testing.expect(t, h.lc.phase == .Stopping && h.lc.discard && h.close_requests == 1)
	testing.expect_value(t, h.io_calls, 0)
}

@(test)
test_host_cmd_s_without_a_file_writes_nothing :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	press_ctl(h, .Rect)
	drag_rect(h, 40, 48, 160, 112)
	testing.expect(t, key(h, window.KEY_S, {.Command}))
	testing.expect(t, h.io_calls == 0 && !h.lc.saving && !h.lc.clean && h.lc.baseline == 1)
	press_ctl(h, .Save)
	testing.expect(t, h.io_calls == 0, "the Save button is disabled for the demo")
}

@(test)
test_host_key_repeat_and_space_latch :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	testing.expect(t, key(h, window.KEY_SPACE))
	testing.expect(t, h.space)
	rep := window.Key{kind = .Down, key_code = window.KEY_SPACE, is_repeat = true}
	testing.expect(t, host_key(nil, h, rep), "repeats are consumed")
	// Blur releases Space.
	host_focus(nil, h, false)
	testing.expect(t, !h.space)
	// A Space release that arrives inside a section is remembered and applied on unwind.
	_ = key(h, window.KEY_SPACE)
	h.busy = true
	_ = key(h, window.KEY_SPACE, {}, .Up)
	testing.expect(t, h.space && h.space_up_pending)
	host_leave(h)
	testing.expect(t, !h.space)
}
