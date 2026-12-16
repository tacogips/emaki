package stream_composer

import "core:math"
import decisions "./decisions"

// clamp_position keeps the integer extent exact even when it exceeds the
// precision of a floating-point value. Fractions must be finite and in [0,1).
// The caller retains its previous anchor when this procedure rejects input.
@(private)
clamp_position :: proc(want, total, viewport: u64, want_fraction, viewport_fraction: f64, follow: bool) -> (u64, f64, bool) {
	if math.is_nan(want_fraction) || math.is_inf(want_fraction) ||
	   math.is_nan(viewport_fraction) || math.is_inf(viewport_fraction) ||
	   want_fraction < 0 || want_fraction >= 1 || viewport_fraction < 0 || viewport_fraction >= 1 {
		return 0, 0, false
	}
	maximum: u64
	max_fraction: f64
	if total > viewport {
		maximum = total - viewport
		if viewport_fraction > 0 {
			maximum -= 1
			max_fraction = 1 - viewport_fraction
			// A very small positive fraction can round the subtraction to 1.
			// Keep the represented position below the mathematical maximum.
			if max_fraction == 1 { max_fraction = math.nextafter(f64(1), f64(0)) }
		}
	}
	// A fractional viewport needs its ceiling, except when the ceiling would
	// overflow: then the maximum is necessarily zero for a u64 total.
	ceiling := viewport
	if viewport_fraction > 0 && ceiling < max(u64) { ceiling += 1 }
	whole := decisions.clamp_top(want, total, ceiling, follow)
	if follow || want > maximum { return whole, max_fraction, true }
	if want == maximum && want_fraction > max_fraction { return whole, max_fraction, true }
	return whole, want_fraction, true
}
