#+build darwin
#+test
package emaki_workspace_host

import "core:testing"
import sw "../strip_window"
import win "../../vendor/gekko/window"

@(test)
rich_requires_matching_native_sample :: proc(t: ^testing.T) {
	ws: Workspace
	b := Pane_Box{ws = &ws}
	pl := sw.Placement{logical = {800, 600}, pixels = {1600, 1200}, scale = {2, 2}}
	m := win.Metrics{width = 800, height = 600, pixel_w = 1600, pixel_h = 1200, scale = 2, revision = 1}
	_, available := rich_metrics_now(&b, pl)
	testing.expect(t, !available)
	testing.expect(t, workspace_metrics(&ws, m))
	ws.frame = Frame_Scope{valid = true, metrics = m}
	m.revision += 1
	testing.expect(t, workspace_metrics(&ws, m))
	_, stale := rich_metrics_now(&b, pl)
	testing.expect(t, !stale)
	ws.frame.metrics = m
	got, fresh := rich_metrics_now(&b, pl)
	testing.expect(t, fresh && got == m)
	pl.pixels[0] -= 1
	_, mismatch := rich_metrics_now(&b, pl)
	testing.expect(t, !mismatch)
	pl.pixels[0] += 1
	pl.logical[1] -= 1
	_, changed := rich_metrics_now(&b, pl)
	testing.expect(t, !changed)
	pl.logical[1] += 1
	for bad in ([2]win.Metrics{{}, {width=800, height=600, pixel_w=1600, pixel_h=1200, scale=-1}}) {
		testing.expect(t, workspace_metrics(&ws, m))
		testing.expect(t, !workspace_metrics(&ws, bad))
		_, reused := rich_metrics_now(&b, pl)
		testing.expect(t, !reused)
	}
}

@(test)
number_commands_respect_modifiers_and_composition :: proc(t: ^testing.T) {
	for code, i in ([5]u16{18, 19, 20, 21, 23}) {
		key := win.Key{kind=.Down, modifiers={.Command}, key_code=code}
		testing.expect_value(t, focus_digit(key), i+1)
		key.modifiers += {.Caps_Lock}
		testing.expect_value(t, focus_digit(key), i+1)
		key.modifiers += {.Shift}
		testing.expect_value(t, focus_digit(key), 0)
		key.modifiers = {.Command}
		key.is_repeat = true
		testing.expect_value(t, focus_digit(key), 0)
		key.is_repeat, key.kind = false, .Up
		testing.expect_value(t, focus_digit(key), 0)
	}
	ws: Workspace
	b := Pane_Box{kind=.Rich, panel_ready=true}
	ws.boxes[0], ws.nboxes = &b, 1
	testing.expect(t, !composing(&ws))
	b.panel.comp.active = true
	testing.expect(t, composing(&ws))
}

@(test)
older_frame_cannot_republish_after_revision_only_resize :: proc(t: ^testing.T) {
	ws: Workspace
	original := win.Metrics{width=640, height=480, pixel_w=1280, pixel_h=960, scale=2, revision=4}
	latest := original
	latest.revision += 1
	testing.expect(t,workspace_metrics(&ws,original))
	ws.published = true
	testing.expect(t,workspace_metrics(&ws,latest))
	testing.expect(t,!ws.published)
	testing.expect(t,!workspace_metrics(&ws,original))
	testing.expect(t,ws.have_metrics && ws.metrics == latest && !ws.published)
}

// A pixel-only resize invalidates an otherwise matching logical placement.
@(test)
rich_rejects_old_pixels_after_pixel_only_resize :: proc(t: ^testing.T) {
 ws: Workspace
 b := Pane_Box{ws = &ws}
 old := win.Metrics{width=640, height=480, pixel_w=1280, pixel_h=960, scale=2, revision=1}
 next := old
 next.pixel_w = 1279
 next.revision = 2
 placement := sw.Placement{logical={640, 480}, pixels={1280, 960}, scale={2, 2}}
 testing.expect(t, workspace_metrics(&ws, old))
 ws.frame = Frame_Scope{valid=true, metrics=old}
 _, before := rich_metrics_now(&b, placement)
 testing.expect(t, before)
 testing.expect(t, workspace_metrics(&ws, next))
 _, stale := rich_metrics_now(&b, placement)
 testing.expect(t, !stale)
 ws.frame.metrics = next
 _, old_pixels := rich_metrics_now(&b, placement)
 testing.expect(t, !old_pixels)
 placement.pixels[0] = 1279
 _, fresh := rich_metrics_now(&b, placement)
 testing.expect(t, fresh)
}

// Oversized positive metrics satisfy the strip's weaker predicate; the installed
// workspace resize hook must withhold them and invalidate published geometry.
@(test)
resize_hook_withholds_oversized_metrics :: proc(t: ^testing.T) {
 ws: Workspace
 app: sw.App
 app.cfg.user = &ws
 ws.app = &app
 old := win.Metrics{width=640, height=480, pixel_w=1280, pixel_h=960, scale=2, revision=1}
 testing.expect(t, workspace_metrics(&ws, old))
 ws.published = true
 before := app.host.metrics
 bad := win.Metrics{width=16385, height=480, pixel_w=16385, pixel_h=480, scale=1, revision=2}
 workspace_resize(nil, &app, bad)
 testing.expect(t, !ws.have_metrics && !ws.published)
 testing.expect(t, app.host.metrics == before)
}
