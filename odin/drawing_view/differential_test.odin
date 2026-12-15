#+test
#+build darwin
package drawing_view

// Independent differential test for the grid candidate interval. The oracle works in exact
// signed integer ticks (1 tick = 1/64 logical point) and shares no arithmetic with
// grid_axis, which works in f64. All inputs are dyadic, so the f64 values are exact.
// CPU only: no Metal device is needed.

import "core:testing"

TICKS :: 64 // ticks per logical point
DOT_TICKS :: 96 // 1.5 points

@(private = "file")
lcg_next :: proc(seed: ^u64) -> u64 {
	seed^ = seed^ * 6364136223846793005 + 1442695040888963407
	return seed^ >> 33
}

@(private = "file")
int_mod :: proc(a, m: i64) -> i64 {
	r := a % m
	if r < 0 {r += m}
	return r
}

@(test)
grid_axis_matches_integer_tick_oracle :: proc(t: ^testing.T) {
	seed: u64 = 987654321
	cases := 0
	for _ in 0 ..< 4000 {
		// zoom = zq/32 in [1/32, 64]; pan = pq/8 with pq a multiple of 4 (half points),
		// so -pan*zoom is an integer number of ticks.
		zq := i64(lcg_next(&seed) % 2048) + 1
		pq := (i64(lcg_next(&seed) % 4001) - 2000) * 4
		extent_t := i64(lcg_next(&seed) % (400 * TICKS)) + 1
		lo_t := i64(lcg_next(&seed)) % extent_t
		hi_t := lo_t + 1 + i64(lcg_next(&seed)) % (extent_t - lo_t)

		zoom := f64(zq) / 32
		pan := f64(pq) / 8
		step_t := max(i64(48) * zq, i64(8 * TICKS)) // max(24z, 8) in ticks
		phase_t := int_mod(-(pq * zq) / 4, step_t)
		if (pq * zq) % 4 != 0 {continue} // keep the oracle exact
		cases += 1

		r, e := grid_axis(pan, zoom, f64(lo_t) / TICKS, f64(hi_t) / TICKS)
		testing.expect_value(t, e, Error.None)
		testing.expect_value(t, r.step * TICKS, f64(step_t))
		testing.expect_value(t, r.phase * TICKS, f64(phase_t))

		// Oracle hit set, enumerated over the whole possible range.
		extent := f64(extent_t) / TICKS
		oracle := make([dynamic]u64, context.temp_allocator)
		for k: i64 = 0; phase_t + k * step_t < extent_t + DOT_TICKS; k += 1 {
			p := phase_t + k * step_t
			if p > lo_t - DOT_TICKS && p < hi_t && p < extent_t {append(&oracle, u64(k))}
		}
		got := make([dynamic]u64, context.temp_allocator)
		for k in r.first ..< r.first + r.count {
			if grid_hit(r.phase + f64(k) * r.step, f64(lo_t) / TICKS, f64(hi_t) / TICKS, extent) {
				append(&got, k)
			}
		}
		testing.expectf(t, len(got) == len(oracle), "zq %d pq %d lo %d hi %d ext %d: %d hits, oracle %d", zq, pq, lo_t, hi_t, extent_t, len(got), len(oracle))
		if len(got) == len(oracle) {
			for k in 0 ..< len(got) {
				testing.expect_value(t, got[k], oracle[k])
			}
		}
		// The padded interval never starts below zero and is a superset of the oracle.
		for k in oracle {
			testing.expectf(t, k >= r.first && k < r.first + r.count, "oracle index %d outside [%d, %d)", k, r.first, r.first + r.count)
		}
	}
	testing.expect(t, cases > 1000, "too few exact oracle cases")
}
