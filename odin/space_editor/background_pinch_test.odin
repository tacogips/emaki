#+build darwin
#+test
package space_editor

import "core:testing"
import space "../space"

@(test)
background_touch_can_become_pinch :: proc(t: ^testing.T) {
	style, ok := t_style(t)
	if !ok {return}
	h: Host
	vp := space.Viewport{width = 800, height = 600}
	if !testing.expect_value(t, init(&h, context.allocator, {planes = 4, spans = 4}, t_cam(), vp, style), Status.Ok) {
		return
	}
	defer close(&h)
	// A mouse orbit cannot be taken over, even with the same pointer ID.
	testing.expect_value(t, background_begin(&h, {30, 30}, 21, .Orbit), Status.Ok)
	testing.expect_value(t, touch_begin(&h, 21, {30, 30}), Status.Busy)
	testing.expect_value(t, background_end(&h, {30, 30}, 21), Status.Ok)
	testing.expect_value(t, touch_begin(&h, 21, {30, 30}), Status.Ok)
	testing.expect_value(t, touch_begin(&h, 22, {90, 30}), Status.Ok)
	before := camera_of_host(t, &h)
	testing.expect_value(t, touch_move(&h, 22, {150, 30}), Status.Ok)
	after := camera_of_host(t, &h)
	testing.expect(t, t_close(after.distance, before.distance / 2, 1e-9))
	testing.expect_value(t, after.yaw_deg, before.yaw_deg)
	testing.expect_value(t, touch_end(&h, 22, {150, 30}), Status.Ok)
	testing.expect_value(t, touch_move(&h, 21, {300, 200}), Status.Ok)
	testing.expect_value(t, camera_of_host(t, &h).yaw_deg, after.yaw_deg)
	testing.expect_value(t, touch_end(&h, 21, {300, 200}), Status.Ok)
}
