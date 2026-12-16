#+test
package editor_video_decisions

import "core:testing"
import "core:math"

@(test)
seek_quantization :: proc(t: ^testing.T) {
	cases := []struct {fraction: f64, expected: u32}{
		{-1, 0}, {0, 0}, {0.00000049, 0}, {0.0000005, 1},
		{0.5, 500_000}, {0.9999995, 1_000_000}, {1, 1_000_000}, {2, 1_000_000},
	}
	for c in cases {
		actual, ok := seek_units(c.fraction)
		testing.expect(t, ok && actual == c.expected)
	}
	invalid := []f64{math.nan_f64(), math.inf_f64(1), math.inf_f64(-1)}
	for v in invalid {
		_, ok := seek_units(v)
		testing.expect(t, !ok)
	}
}

@(test)
seek_boundaries :: proc(t: ^testing.T) {
	durations := [6]u64{0, 1, 999_999, 1_000_000, 1_000_001, max(u64)}
	units := [8]u32{0, 1, 499_999, 500_000, 999_999, 1_000_000, 1_000_001, max(u32)}
	for d in durations {
		previous: u64
		for u in units {
			// Quotient/remainder decomposition is independent of a wide product.
			v := u64(min(u, u32(SEEK_UNITS)))
			expected := (d / SEEK_UNITS) * v + ((d % SEEK_UNITS) * v) / SEEK_UNITS
			actual := seek_ms(d, u)
			testing.expect(t, actual == expected)
			testing.expect(t, actual >= previous && actual <= d)
			previous = actual
		}
	}
}
