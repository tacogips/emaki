#+test
package document_host

import "core:testing"

// Exact lattice points must survive quantization even where adding one half
// would round to the next even f64 integer. Half keys round toward +infinity.
@(test)
lattice_rounding_preserves_large_integral_keys :: proc(t: ^testing.T) {
	cases := []struct{x: f64, want: i64}{
		{f64((1 << 51) + 1) / LATTICE, (1 << 51) + 1},
		{-f64((1 << 51) - 1) / LATTICE, -((1 << 51) - 1)},
		{0.5 / LATTICE, 1},
		{-0.5 / LATTICE, 0},
	}
	for c in cases {
		got, ok := lattice_key(c.x)
		testing.expect_value(t, ok, true)
		testing.expect_value(t, got, c.want)
	}
}

// Production row_window must enumerate exactly the bands intersecting a
// nonempty clip (the Lean windowSpec), and nothing for an empty clip.
@(test)
row_window_matches_intersection_spec :: proc(t: ^testing.T) {
	bands := []Band{{y = 0, h = 20}, {y = 20, h = 20}, {y = 50, h = 10}, {y = 60, h = 30}}
	clips := [][2]f64{{0, 50}, {20, 50}, {40, 50}, {50, 50}, {60, 50}, {-10, 0}, {59, 61}, {0, 1000}}
	for clip in clips {
		first, last := row_window(bands, clip[0], clip[1])
		bi := 0
		for band, i in bands {
			want := clip[0] < clip[1] && band.y + band.h > clip[0] && band.y < clip[1]
			if want {
				testing.expect(t, first <= i && i < last)
				bi += 1
			}
		}
		testing.expect_value(t, last - first, bi)
	}
	// choose_stop: distance first, then lower byte, then primary before
	// secondary, then ordinal (the Lean lessKey order).
	stops := []Stop{
		{byte = 5, x = 0},
		{byte = 5, x = 100, secondary = true, ordinal = 9},
		{byte = 3, x = 50},
	}
	idx, ok := choose_stop(stops, 100)
	testing.expect(t, ok && idx == 1) // exact secondary stop wins on distance
	idx, ok = choose_stop(stops, 50)
	testing.expect(t, ok && idx == 2) // exact primary stop
	idx, ok = choose_stop(stops, 25)
	testing.expect(t, ok && idx == 2) // distance tie 25: lower byte 3 wins
	idx, ok = choose_stop(stops, 24)
	testing.expect(t, ok && idx == 0) // nearer primary at byte 5
	// Positive-area intersection agrees with the axis-overlap predicate.
	for a in ([2]Box{{0, 0, 10, 10}, {5, 5, 5, 9}}) {
		for b in ([4]Box{{0, 0, 20, 20}, {5, 5, 20, 20}, {10, 0, 20, 10}, {-5, -5, 0, 0}}) {
			_, ok = visible_intersection(a, b)
			want := a.x0 < a.x1 && a.y0 < a.y1 && b.x0 < b.x1 && b.y0 < b.y1 && a.x0 < b.x1 && b.x0 < a.x1 && a.y0 < b.y1 && b.y0 < a.y1
			testing.expect_value(t, ok, want)
		}
	}
}
