#+test
package emaki_diagram_watch

// Boundary vectors shared with Watch.lean. check.py (step lean-vectors) extracts the tables
// between the VECTORS markers of both files and requires identical tokens; Watch.lean proves
// every listed value from its definitions and the tests below assert production Odin returns
// the same values. Keep the layout one vector per line.

import "core:testing"

// VECTORS within: used, limit, n, expected
WITHIN_VECTORS :: [?]struct {
	used, limit, n: u64,
	expected:       bool,
} {
	{0, 0, 0, true},
	{0, 10, 10, true},
	{0, 10, 11, false},
	{10, 10, 0, true},
	{11, 10, 0, false},
	{18446744073709551615, 18446744073709551615, 0, true},
	{18446744073709551615, 18446744073709551615, 1, false},
	{18446744073709551614, 18446744073709551615, 2, false},
	{18446744073709551614, 18446744073709551615, 1, true},
	{0, 18446744073709551615, 18446744073709551615, true},
	{18446744073709551615, 0, 0, false},
	{120, 128, 16, false},
}
// END VECTORS

// VECTORS due: last, now, interval, expected
DUE_VECTORS :: [?]struct {
	last, now, interval: u64,
	expected:            bool,
} {
	{0, 0, 0, true},
	{5, 4, 0, false},
	{0, 250, 250, true},
	{0, 249, 250, false},
	{18446744073709551614, 18446744073709551615, 1, true},
	{18446744073709551614, 18446744073709551615, 2, false},
	{18446744073709551615, 18446744073709551615, 0, true},
	{0, 18446744073709551615, 18446744073709551615, true},
	{1, 18446744073709551615, 18446744073709551615, false},
}
// END VECTORS

// VECTORS succ: x, ok, value
SUCC_VECTORS :: [?]struct {
	x:     u64,
	ok:    bool,
	value: u64,
} {
	{0, true, 1},
	{18446744073709551614, true, 18446744073709551615},
	{18446744073709551615, false, 18446744073709551615},
}
// END VECTORS

// VECTORS size: size, used, per_file, total, expected
SIZE_VECTORS :: [?]struct {
	size:             i64,
	used, per, total: u64,
	expected:         bool,
} {
	{0, 0, 10, 10, true},
	{-1, 0, 10, 10, false},
	{10, 0, 10, 10, true},
	{11, 0, 10, 10, false},
	{5, 6, 10, 10, false},
	{4, 6, 10, 10, true},
	{1, 18446744073709551615, 10, 18446744073709551615, false},
	{0, 18446744073709551615, 10, 18446744073709551615, true},
	{9223372036854775807, 0, 18446744073709551615, 18446744073709551615, true},
}
// END VECTORS

// VECTORS charge: size, align, ok, charged, pad
CHARGE_VECTORS :: [?]struct {
	size, align:  int,
	ok:           bool,
	charged, pad: u64,
} {
	{0, 8, true, 16, 16},
	{10, 32, true, 42, 32},
	{5, 16, true, 21, 16},
	{5, 4096, true, 4101, 4096},
	{0, 1, true, 16, 16},
	{1, 0, false, 0, 0},
	{1, 3, false, 0, 0},
	{1, 8192, false, 0, 0},
	{1, -1, false, 0, 0},
	{-1, 8, false, 0, 0},
	{9223372036854775807, 8, false, 0, 0},
	{9223372036854775791, 8, true, 9223372036854775807, 16},
	{9223372036854775792, 8, false, 0, 0},
	{9223372036854771711, 4096, true, 9223372036854775807, 4096},
	{9223372036854771712, 4096, false, 0, 0},
}
// END VECTORS

@(test)
production_matches_the_lean_boundary_vectors :: proc(t: ^testing.T) {
	for v, i in WITHIN_VECTORS {
		testing.expectf(t, within(v.used, v.limit, v.n) == v.expected, "within vector %d", i)
	}
	for v, i in DUE_VECTORS {
		testing.expectf(t, elapsed_due(v.last, v.now, v.interval) == v.expected, "due vector %d", i)
	}
	for v, i in SUCC_VECTORS {
		r, ok := succ(v.x)
		testing.expectf(t, ok == v.ok && r == v.value, "succ vector %d", i)
	}
	for v, i in SIZE_VECTORS {
		testing.expectf(t, size_admit(v.size, v.used, v.per, v.total) == v.expected, "size vector %d", i)
	}
	for v, i in CHARGE_VECTORS {
		c, p, ok := charge_for(v.size, v.align)
		testing.expectf(t, ok == v.ok && c == v.charged && p == v.pad, "charge vector %d", i)
	}
}
