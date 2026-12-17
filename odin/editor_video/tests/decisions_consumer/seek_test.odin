#+test
package decisions_consumer

import "core:testing"
import "core:math"
import decisions "../../decisions"

@(test)
external_quantization_boundaries :: proc(t: ^testing.T) {
 indices := []u32{0, 1, 123_456, 499_999, 999_999}
 for n in indices {
  below, below_ok := decisions.seek_units((f64(n) + 0.25) / 1_000_000)
  above, above_ok := decisions.seek_units((f64(n) + 0.75) / 1_000_000)
  testing.expect(t, below_ok && above_ok)
  testing.expect_value(t, below, n)
  testing.expect_value(t, above, n + 1)
 }
 invalid := []f64{math.nan_f64(), math.inf_f64(1), math.inf_f64(-1)}
 for value in invalid {
  _, ok := decisions.seek_units(value)
  testing.expect(t, !ok)
 }
 endpoints := []f64{-100, 0, 1, 100}
 for value in endpoints {
  actual, ok := decisions.seek_units(value)
  testing.expect(t, ok)
  expected: u32 = 0
  if value >= 1 {expected = 1_000_000}
  testing.expect_value(t, actual, expected)
 }
}

// Fixed vectors derived from floor(duration * min(units, 1_000_000) / 1_000_000).
@(test)
external_seek_vectors :: proc(t: ^testing.T) {
 cases := []struct {duration: u64, units: u32, expected: u64}{
  {0, 1_000_000, 0}, {1, 999_999, 0}, {1, 1_000_000, 1},
  {1_001, 500_000, 500}, {1_000_001, 999_999, 999_999},
  {max(u64), 500_000, 9_223_372_036_854_775_807},
  {max(u64), 1_000_000, max(u64)}, {max(u64), max(u32), max(u64)},
 }
 for c in cases {
  testing.expect_value(t, decisions.seek_ms(c.duration, c.units), c.expected)
 }
 // Increasing the track position cannot move the seek target backward.
 durations := []u64{1, 1_000_001, max(u64)}
 for d in durations {
  previous: u64
  for u: u32 = 0; u <= 1_000_000; u += 10_000 {
   actual := decisions.seek_ms(d, u)
   testing.expect(t, actual >= previous && actual <= d)
   previous = actual
  }
 }
 // Independent quotient/remainder oracle avoids the production wide product.
 // Exercise both sides of division boundaries and values beyond the endpoint.
 oracle_durations := []u64{0, 999_999, 1_000_000, 1_000_001, max(u64) - 1, max(u64)}
 oracle_units := []u32{0, 1, 499_999, 500_001, 999_999, 1_000_000, max(u32)}
 for d in oracle_durations {
  for u in oracle_units {
   clamped := min(u64(u), 1_000_000)
   expected := (d / 1_000_000) * clamped + (d % 1_000_000) * clamped / 1_000_000
   testing.expect_value(t, decisions.seek_ms(d, u), expected)
  }
 }
}
