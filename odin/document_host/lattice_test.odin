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
