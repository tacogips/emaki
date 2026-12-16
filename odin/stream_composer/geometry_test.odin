#+test
package stream_composer

import "core:testing"

@(test)
fractional_anchor_clamps_exactly :: proc(t: ^testing.T) {
	whole, fraction, ok := clamp_position(100, 100, 20, 0.1, 0.25, false)
	testing.expect(t, ok && whole == 79 && fraction == 0.75)
	whole, fraction, ok = clamp_position(79, 100, 20, 0.9, 0.25, false)
	testing.expect(t, ok && whole == 79 && fraction == 0.75)
	whole, fraction, ok = clamp_position(79, 100, 20, 0.5, 0.25, false)
	testing.expect(t, ok && whole == 79 && fraction == 0.5)
	whole, fraction, ok = clamp_position(0, 100, 20, 0, 0.25, true)
	testing.expect(t, ok && whole == 79 && fraction == 0.75)
	whole, fraction, ok = clamp_position(max(u64), max(u64), max(u64), 0, 0.5, false)
	testing.expect(t, ok && whole == 0 && fraction == 0)
	whole, fraction, ok = clamp_position(100, 100, 20, 0, 1e-30, true)
	testing.expect(t, ok && whole == 79 && fraction < 1 && fraction > 0.99)
	_, _, ok = clamp_position(0, 100, 20, 1, 0, false)
	testing.expect(t, !ok)
}
