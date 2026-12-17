#+test
package decisions_consumer

import "core:math"
import "core:testing"
import decisions "../../decisions"

@(test)
control_geometry_external :: proc(t: ^testing.T) {
	slot := decisions.Control_Rect{100, 200, 80, 40}
	clip := decisions.Control_Rect{130, 220, 30, 20}
	hit, fraction := decisions.control_hit(slot, clip, 130, 220)
	testing.expect(t, hit == .Seek && fraction == 6.0/56.0)
	hit, _ = decisions.control_hit(slot, clip, 160, 220)
	testing.expect(t, hit == .None)
	hit, _ = decisions.control_hit(slot, clip, 130, 240)
	testing.expect(t, hit == .None)
	hit, _ = decisions.control_hit(slot, {0, 0, 300, 300}, 123, 220)
	testing.expect(t, hit == .Toggle)
	hit, fraction = decisions.control_hit(slot, {0, 0, 300, 300}, 124, 220)
	testing.expect(t, hit == .Seek && fraction == 0)
	hit, _ = decisions.control_hit(slot, {0, 0, 300, 300}, 124, 219)
	testing.expect(t, hit == .None)
	hit, _ = decisions.control_hit({0, 0, 48, 32}, {0, 0, 48, 32}, 0, 12)
	testing.expect(t, hit == .Toggle)
	hit, _ = decisions.control_hit({0, 0, 48, 31}, {0, 0, 48, 32}, 0, 12)
	testing.expect(t, hit == .None)
	hit, _ = decisions.control_hit(slot, clip, math.inf_f64(1), 220)
	testing.expect(t, hit == .None)
}
