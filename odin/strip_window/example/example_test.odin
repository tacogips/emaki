#+build darwin
#+test
package emaki_strip_window_example

// Unit tests of the example panes and argument parsing. No window, no device: the editor pane
// runs over odin/editor and the canvas pane over odin/drawing with no renderer (the typed
// custom draw operation is covered by the offscreen readback in gpu_test.odin).

import "core:strings"
import "core:testing"
import sw ".."

@(test)
parse_cli_accepts_only_smoke_once :: proc(t: ^testing.T) {
	none := parse_cli({"strip-window"})
	testing.expect(t, none.ok && !none.smoke)
	testing.expect(t, parse_cli({}).ok)
	smoke := parse_cli({"strip-window", "--smoke"})
	testing.expect(t, smoke.ok && smoke.smoke)
	twice := parse_cli({"strip-window", "--smoke", "--smoke"})
	testing.expect(t, !twice.ok)
	testing.expect_value(t, twice.msg, "duplicate --smoke")
	bad := parse_cli({"strip-window", "--bogus"})
	testing.expect(t, !bad.ok)
	testing.expect_value(t, bad.msg, "unknown option")
	mixed := parse_cli({"strip-window", "--smoke", "extra"})
	testing.expect(t, !mixed.ok)
}

@(test)
editor_pane_edits_undoes_and_survives_unmounting :: proc(t: ^testing.T) {
	p := editor_pane_new("Hello")
	if !testing.expect(t, p != nil) {
		return
	}
	defer editor_destroy(0, p)
	editor_layout(0, p, sw.Placement{bounds = sw.Rect{0, 24, 300, 200}})
	editor_focus(0, p, true)
	testing.expect(t, p.focused)
	// Committed text edits the document and asks for a repaint.
	r := editor_event(0, p, sw.Text_Event{text = "X"})
	testing.expect(t, r.handled && r.damage)
	testing.expect_value(t, len(editor_text(p)), 6)
	testing.expect(t, strings.contains(editor_text(p), "X"))
	// Command-Z undoes it, Shift-Command-Z redoes it.
	u := editor_event(0, p, sw.Key_Event{code = 6, mods = {.Command}})
	testing.expect(t, u.handled)
	testing.expect_value(t, editor_text(p), "Hello")
	rd := editor_event(0, p, sw.Key_Event{code = 6, mods = {.Command, .Shift}})
	testing.expect(t, rd.handled)
	testing.expect_value(t, len(editor_text(p)), 6)
	_ = editor_event(0, p, sw.Key_Event{code = 6, mods = {.Command}})
	// Select all and delete, then undo.
	_ = editor_event(0, p, sw.Key_Event{code = 0, mods = {.Command}})
	del := editor_event(0, p, sw.Key_Event{code = 51})
	testing.expect(t, del.handled && del.damage)
	testing.expect_value(t, editor_text(p), "")
	_ = editor_event(0, p, sw.Key_Event{code = 6, mods = {.Command}})
	testing.expect_value(t, editor_text(p), "Hello")
	// An unhandled key is not claimed.
	testing.expect(t, !editor_event(0, p, sw.Key_Event{code = 122}).handled)
	// Unmounting pauses derived work but keeps the document.
	editor_visibility(0, p, .Offscreen)
	testing.expect(t, p.paused)
	testing.expect_value(t, len(p.rows), 0)
	testing.expect_value(t, editor_text(p), "Hello")
	editor_visibility(0, p, .Active)
	testing.expect(t, !p.paused)
	testing.expect_value(t, p.visibility, 2)
}

@(test)
editor_pane_pointer_capture_and_blur :: proc(t: ^testing.T) {
	p := editor_pane_new("Hello")
	if !testing.expect(t, p != nil) {
		return
	}
	defer editor_destroy(0, p)
	editor_layout(0, p, sw.Placement{bounds = sw.Rect{0, 24, 300, 200}})
	editor_focus(0, p, true)
	down := editor_event(0, p, sw.Pointer_Event{phase = .Down, button = .Left, local = {EDITOR_PAD + 4, 6}, click_count = 1})
	testing.expect(t, down.handled)
	testing.expect_value(t, down.capture, sw.Capture_Request.Acquire)
	up := editor_event(0, p, sw.Pointer_Event{phase = .Up, button = .Left, local = {EDITOR_PAD + 4, 6}})
	testing.expect_value(t, up.capture, sw.Capture_Request.Release)
	// A replayed click is counted and ignored; other buttons are not the editor's.
	syn := editor_event(0, p, sw.Pointer_Event{phase = .Down, button = .Left, source = .Synthetic})
	testing.expect(t, !syn.handled)
	testing.expect_value(t, p.synthetic, 1)
	testing.expect(t, !editor_event(0, p, sw.Pointer_Event{phase = .Down, button = .Right}).handled)
	// A wheel scrolls without editing, a cancel is counted and blur clears the focus flag.
	w := editor_event(0, p, sw.Wheel_Event{dy = 3, lines = true})
	testing.expect(t, w.handled)
	testing.expect_value(t, editor_text(p), "Hello")
	_ = editor_event(0, p, sw.Cancel_Event{})
	testing.expect_value(t, p.cancels, 1)
	editor_focus(0, p, false)
	testing.expect(t, !p.focused)
	testing.expect_value(t, p.events, 6)
}

@(test)
canvas_pane_draws_a_shape_and_undoes_it :: proc(t: ^testing.T) {
	p := canvas_pane_new(nil, nil)
	if !testing.expect(t, p != nil) {
		return
	}
	defer canvas_destroy(0, p)
	testing.expect(t, p.ready && !p.has_pp)
	canvas_layout(0, p, sw.Placement{bounds = sw.Rect{0, 24, 300, 300}})
	canvas_focus(0, p, true)
	testing.expect_value(t, canvas_shapes(p), 0)
	// A physical left drag with the rectangle tool commits one shape.
	d := canvas_event(0, p, sw.Pointer_Event{phase = .Down, button = .Left, local = {10, 10}})
	testing.expect(t, d.handled)
	testing.expect_value(t, d.capture, sw.Capture_Request.Acquire)
	_ = canvas_event(0, p, sw.Pointer_Event{phase = .Move, button = .Left, local = {60, 50}})
	u := canvas_event(0, p, sw.Pointer_Event{phase = .Up, button = .Left, local = {100, 80}})
	testing.expect_value(t, u.capture, sw.Capture_Request.Release)
	testing.expect_value(t, canvas_shapes(p), 1)
	// Undo and redo through the focused key path.
	_ = canvas_event(0, p, sw.Key_Event{code = 6, mods = {.Command}})
	testing.expect_value(t, canvas_shapes(p), 0)
	_ = canvas_event(0, p, sw.Key_Event{code = 6, mods = {.Command, .Shift}})
	testing.expect_value(t, canvas_shapes(p), 1)
	// A replayed click draws nothing; a text digit only selects a tool; a cancel is counted.
	before := canvas_shapes(p)
	_ = canvas_event(0, p, sw.Pointer_Event{phase = .Down, button = .Left, local = {20, 20}, source = .Synthetic})
	testing.expect_value(t, p.synthetic, 1)
	testing.expect_value(t, canvas_shapes(p), before)
	tool := canvas_event(0, p, sw.Text_Event{text = "3"})
	testing.expect(t, tool.handled)
	testing.expect(t, !canvas_event(0, p, sw.Text_Event{text = "x"}).handled)
	_ = canvas_event(0, p, sw.Cancel_Event{})
	testing.expect_value(t, p.cancels, 1)
	canvas_visibility(0, p, .Offscreen)
	testing.expect_value(t, p.visibility, 1)
	testing.expect_value(t, canvas_shapes(p), before) // the document survives unmounting
}
