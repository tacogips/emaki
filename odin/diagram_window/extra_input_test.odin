#+build darwin
#+test
package emaki_diagram_window

// Middle button pan and pinch zoom through the hook-level entry points. Expected values are
// worked out by hand: pan is stored in hundredths of a world point, so at zoom 1 a drag by
// (30, -20) points moves the camera by (-3000, +2000). Zoom is stored in 1/10000.

import "core:math"
import "core:testing"
import window "../../vendor/gekko/window"

extra_host :: proc(t: ^testing.T, read_only: bool) -> (h: ^Host, ok: bool) {
	h, ok = host_make_open(SMOKE_FIXTURE, read_only)
	testing.expect(t, ok, "open")
	return
}

btn :: proc(h: ^Host, middle: bool, kind: window.Pointer_Kind, x, y: f64, clicks := 1) {
	host_button(h, .Middle if middle else .Left, window.Pointer{kind = kind, x = x, y = y, click_count = clicks})
}

@(test)
middle_drag_pans_and_never_edits :: proc(t: ^testing.T) {
	for read_only in ([2]bool{false, true}) {
		h, ok := extra_host(t, read_only)
		if !ok {return}
		defer host_free(h)
		before := h.ctrl.camera
		x := x_of(h, "box")
		btn(h, true, .Down, 90, 90) // over the box: a left press here would grab it
		btn(h, true, .Drag, 120, 70)
		testing.expect_value(t, h.ctrl.camera.pan_x, before.pan_x - 3000)
		testing.expect_value(t, h.ctrl.camera.pan_y, before.pan_y + 2000)
		btn(h, true, .Up, 120, 70)
		testing.expect(t, !h.capture)
		btn(h, true, .Drag, 300, 300) // after the release nothing moves
		testing.expect_value(t, h.ctrl.camera.pan_x, before.pan_x - 3000)
		testing.expect_value(t, x_of(h, "box"), x)
		testing.expect(t, h.lc.clean)
	}
}

@(test)
double_middle_click_opens_no_label :: proc(t: ^testing.T) {
	h, ok := extra_host(t, false)
	if !ok {return}
	defer host_free(h)
	btn(h, true, .Down, 90, 90, 2)
	testing.expect(t, !h.ctrl.draft.active && !h.swallow && h.capture)
	btn(h, true, .Up, 90, 90, 2)
	testing.expect(t, !h.capture)
}

@(test)
other_button_takes_over_and_its_loser_release_is_ignored :: proc(t: ^testing.T) {
	h, ok := extra_host(t, false)
	if !ok {return}
	defer host_free(h)
	x := x_of(h, "box")
	btn(h, false, .Down, 90, 90)
	btn(h, false, .Drag, 150, 90)
	btn(h, true, .Down, 150, 90) // the box drag ends without an edit
	btn(h, false, .Up, 150, 90) // the lost button must not finish the pan
	testing.expect(t, h.capture)
	before := h.ctrl.camera
	btn(h, false, .Drag, 300, 90) // nor move it
	testing.expect_value(t, h.ctrl.camera.pan_x, before.pan_x)
	btn(h, true, .Drag, 160, 90)
	testing.expect_value(t, h.ctrl.camera.pan_x, before.pan_x - 1000)
	btn(h, true, .Up, 900, 90) // outside the 400 point canvas
	testing.expect(t, !h.capture)
	testing.expect_value(t, x_of(h, "box"), x)
	testing.expect(t, h.lc.clean)
}

@(test)
pinch_scales_by_one_plus_magnification_about_the_pointer :: proc(t: ^testing.T) {
	h, ok := extra_host(t, true)
	if !ok {return}
	defer host_free(h)
	// Zoom 1, pan 0: the world point under (200, 100) is (200, 100). After a factor of 1.25
	// it is still there only when pan = 200 - 200/1.25 = 40 and 100 - 100/1.25 = 20.
	testing.expect_value(t, h.ctrl.camera.zoom, u32(10000))
	base := h.ctrl.camera
	host_pinch(h, 200, 100, 0.25)
	testing.expect_value(t, h.ctrl.camera.zoom, u32(12500))
	testing.expect_value(t, h.ctrl.camera.pan_x, base.pan_x + 4000)
	testing.expect_value(t, h.ctrl.camera.pan_y, base.pan_y + 2000)
	host_pinch(h, 200, 100, -0.2) // 1.25 * 0.8 = 1
	testing.expect_value(t, h.ctrl.camera.zoom, u32(10000))
	bad := [?][3]f64{{200, 100, -1}, {200, 100, -2}, {200, 100, f_nan()}, {200, 100, math.INF_F64}, {f_nan(), 100, 0.1}, {200, 1e12, 0.1}}
	for b in bad {
		host_pinch(h, b[0], b[1], b[2])
	}
	testing.expect_value(t, h.ctrl.camera.zoom, u32(10000))
	h.busy = true
	host_pinch(h, 200, 100, 0.25)
	h.busy = false
	testing.expect_value(t, h.ctrl.camera.zoom, u32(10000))
}
