#+test
package drawing

import "core:testing"

@(test)
zoom_at_by_hand :: proc(t: ^testing.T) {
	camera := Canvas_Camera{10, 20, 2}
	testing.expect(t, zoom_at(&camera, {30, 40}, 1.5))
	testing.expect_value(t, camera.zoom, f32(3))
	testing.expect_value(t, camera.pan_x, f32(15))
	testing.expect(t, abs(camera.pan_y - 26.666667) < 0.00001)
	testing.expect(t, zoom_at(&camera, {30, 40}, 10))
	testing.expect_value(t, camera, Canvas_Camera{17.5, 30, 4})
	for factor in ([3]f32{0, -1, transmute(f32)u32(0x7fc00000)}) {
		testing.expect(t, !zoom_at(&camera, {30, 40}, factor))
		testing.expect_value(t, camera, Canvas_Camera{17.5, 30, 4})
	}
}
