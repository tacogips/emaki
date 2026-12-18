#+test
package document_host

import "core:testing"

// The intersection must contain exactly the common positive-area region;
// touching edges and degenerate inputs are not visible.
@(test)
intersection_boundaries_and_symmetry :: proc(t: ^testing.T) {
	cases := []struct {a, b, want: Box, ok: bool}{
		{{0, 0, 10, 10}, {3, -2, 12, 6}, {3, 0, 10, 6}, true},
		{{-5, -4, 8, 9}, {-2, -1, 2, 3}, {-2, -1, 2, 3}, true},
		{{0, 0, 2, 2}, {2, 0, 4, 2}, {2, 0, 2, 2}, false},
		{{0, 0, 2, 2}, {0, 2, 2, 4}, {0, 2, 2, 2}, false},
		{{0, 0, 1, 1}, {3, 3, 4, 4}, {3, 3, 1, 1}, false},
		{{0, 0, 0, 2}, {-1, -1, 1, 3}, {0, 0, 0, 2}, false},
		// An overlap on one axis cannot make a disjoint other axis visible.
		{{-4, -4, 4, 4}, {-2, 5, 2, 8}, {-2, 5, 2, 4}, false},
		{{-4, -4, 4, 4}, {5, -2, 8, 2}, {5, -2, 4, 2}, false},
		// Endpoint comparisons must not overflow at the signed limits.
		{{min(i64), min(i64), max(i64), max(i64)}, {-1, -2, 1, 2}, {-1, -2, 1, 2}, true},
		{{min(i64), 0, min(i64) + 1, 1}, {max(i64) - 1, 0, max(i64), 1}, {max(i64) - 1, 0, min(i64) + 1, 1}, false},
	}
	for c in cases {
		got, ok := visible_intersection(c.a, c.b)
		reverse, reverse_ok := visible_intersection(c.b, c.a)
		testing.expect_value(t, got, c.want)
		testing.expect_value(t, ok, c.ok)
		testing.expect_value(t, reverse, c.want)
		testing.expect_value(t, reverse_ok, c.ok)
	}
}
