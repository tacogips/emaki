#+test
package editor_video_decisions

import "core:math"
import "core:testing"

@(test)
control_geometry :: proc(t: ^testing.T) {
	slot := Control_Rect{10, 20, 100, 50}
	clip := Control_Rect{50, 0, 40, 100}
	hit, fraction := control_hit(slot, clip, 50, 50)
	testing.expect(t, hit == .Seek && fraction == 16.0/76.0)
	hit, _ = control_hit(slot, clip, 90, 50)
	testing.expect(t, hit == .None) // clip's right edge is exclusive
	hit, _ = control_hit(slot, {0, 0, 200, 200}, 10, 50)
	testing.expect(t, hit == .Toggle)
	hit, fraction = control_hit(slot, {0, 0, 200, 200}, 34, 50)
	testing.expect(t, hit == .Seek && fraction == 0)
	hit, _ = control_hit(slot, {0, 0, 200, 200}, 110, 50)
	testing.expect(t, hit == .None)
	hit, _ = control_hit({10, 20, 47, 50}, clip, 50, 50)
	testing.expect(t, hit == .None)
	hit, _ = control_hit(slot, clip, math.nan_f64(), 50)
	testing.expect(t, hit == .None)
}
