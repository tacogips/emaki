#+test
package stream_composer

import "core:testing"

// Expected positions come from max(0, total - viewport - fraction),
// evaluated here only at exactly representable quarter-point boundaries.
@(test)
fractional_anchor_independent_boundaries :: proc(t: ^testing.T) {
	for total in u64(0)..=8 {
		for viewport in u64(0)..=8 {
			for quarter in 0..=3 {
				fraction := f64(quarter) / 4
				limit := max(0, i64(total)*4 - i64(viewport)*4 - i64(quarter))
				for requested in u64(0)..=9 {
					for part in 0..=3 {
						want := i64(requested)*4 + i64(part)
						expected := min(want, limit)
						whole, frac, ok := clamp_position(requested, total, viewport, f64(part)/4, fraction, false)
						testing.expect(t, ok && whole == u64(expected/4) && frac == f64(expected%4)/4)
						whole, frac, ok = clamp_position(requested, total, viewport, f64(part)/4, fraction, true)
						testing.expect(t, ok && whole == u64(limit/4) && frac == f64(limit%4)/4)
					}
				}
			}
		}
	}
	invalid_values := []f64{-0.25, 1}
	for invalid in invalid_values {
		_, _, ok := clamp_position(0, 1, 0, invalid, 0, false)
		testing.expect(t, !ok)
		_, _, ok = clamp_position(0, 1, 0, 0, invalid, false)
		testing.expect(t, !ok)
	}
}
