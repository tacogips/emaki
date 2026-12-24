#+build darwin
#+test
package emaki_diagram_window

// Host outcomes that replace the Rust toolbar. Zoom in, zoom out and fit run through the
// native keys, and library errors reach the window title instead of stderr only.

import "core:strings"
import "core:testing"
import dg "../diagram"
import input "../diagram_input"
import watch "../diagram_watch"
import window "../../vendor/gekko/window"

@(test)
zoom_keys_apply_the_toolbar_factors_about_the_viewport_center :: proc(t: ^testing.T) {
	h := open_or_fail(t, ZOOM_BOXES, true)
	if h == nil {return}
	defer host_free(h)
	host_resize(nil, h, HEADLESS_METRICS)
	cam0 :=input.controller_camera(&h.ctrl)
	testing.expect_value(t, cam0.zoom, u32(10000))
	cx, cy := f64(HEADLESS_METRICS.width) / 2, f64(HEADLESS_METRICS.height) / 2
	wx0, wy0 := dg.camera_screen_to_world_f64(cam0, cx, cy)

	testing.expect(t, press(h, window.KEY_EQUAL, {.Shift}))
	zin := input.controller_camera(&h.ctrl)
	testing.expect_value(t, zin.zoom, u32(12500)) // 1.25 times the previous scale
	wx1, wy1 := dg.camera_screen_to_world_f64(zin, cx, cy)
	testing.expect(t, abs(wx1 - wx0) < 0.05 && abs(wy1 - wy0) < 0.05, "zoom in keeps the viewport center")

	testing.expect(t, press(h, window.KEY_MINUS))
	testing.expect(t, press(h, window.KEY_MINUS))
	zout := input.controller_camera(&h.ctrl)
	testing.expect_value(t, zout.zoom, u32(8000)) // 1.25 * 0.8 * 0.8
	wx2, wy2 := dg.camera_screen_to_world_f64(zout, cx, cy)
	testing.expect(t, abs(wx2 - wx0) < 0.05 && abs(wy2 - wy0) < 0.05, "zoom out keeps the viewport center")
	expect_lc(t, h, "zoom keys")
}

@(test)
fit_key_frames_all_content_with_the_24_point_margin :: proc(t: ^testing.T) {
	h := open_or_fail(t, ZOOM_BOXES, true)
	if h == nil {return}
	defer host_free(h)
	host_resize(nil, h, HEADLESS_METRICS)
	testing.expect(t, press(h, window.KEY_0))
	cam := input.controller_camera(&h.ctrl)
	// Content spans x 210..710 and y 170..455 in a 400 by 300 viewport. The usable width is
	// 400 - 2*24 = 352 and 352 / 500 = 0.704 is the smaller factor.
	testing.expect_value(t, cam.zoom, u32(7040))
	l, tp := dg.camera_world_to_screen_f64(cam, 210, 170)
	r, b := dg.camera_world_to_screen_f64(cam, 710, 455)
	testing.expect(t, abs(l - 24) < 0.1 && abs(r - 376) < 0.1, "content spans the width minus the margin")
	testing.expect(t, abs((tp + b) / 2 - 150) < 0.1, "content is vertically centered")
	testing.expect(t, tp >= 24 && b <= 276, "content stays inside the margin")
	expect_lc(t, h, "fit key")
}

@(test)
rejected_library_reload_shows_its_error_in_the_title :: proc(t: ^testing.T) {
	f: Lib_Fake
	base := lib_line("custom/rect")
	fake_one(&f, base)
	h, ok := lib_host(&f, LIB_DOC)
	testing.expect(t, ok)
	if !ok {return}
	defer host_free(h)
	f.bytes[0] = lib_edit(base, `{"id":"e",`, `{"id":"ee",`)
	testing.expect_value(t, tick(h, INTERVAL), Reload_Outcome.Rejected)
	reason := watch.diag_string(&h.libs.diag)
	testing.expect(t, strings.has_prefix(reason, "compatibility: missing port"), reason)
	sb: strings.Builder
	strings.builder_init(&sb, context.temp_allocator)
	build_title(h, &sb)
	title := strings.to_string(sb)
	testing.expect(t, strings.contains(title, "libraries: compatibility: missing port"), title)

	// A valid library restores the success status in place of the error.
	f.bytes[0] = lib_edit(base, `"name":"Rect"`, `"name":"R"`)
	testing.expect_value(t, tick(h, 2 * INTERVAL), Reload_Outcome.Committed)
	strings.builder_reset(&sb)
	build_title(h, &sb)
	title = strings.to_string(sb)
	testing.expect(t, strings.contains(title, "libraries reloaded"), title)
	testing.expect(t, !strings.contains(title, "missing port"), title)
}
