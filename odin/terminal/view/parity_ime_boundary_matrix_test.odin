#+test
#+build darwin
package terminal_view

import "core:testing"

// Byte boundaries are specified independently for ASCII, combining, and
// supplementary scalars; every ordered and reversed pair is exercised.
@(test)
parity_ime_boundary_matrix :: proc(t: ^testing.T) {
	s := "a\u0301😀z"
	boundary := [9]bool{true, true, false, true, false, false, false, true, true}
	for lo in 0..<len(boundary) {
		for hi in 0..<len(boundary) {
			want := lo <= hi && boundary[lo] && boundary[hi]
			testing.expect_value(t, proj_range_valid(s, lo, hi), want)
		}
	}
}
