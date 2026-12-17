#+test
#+build darwin
package terminal_view

import "core:testing"

// Out-of-bounds offsets must be rejected before any UTF-8 byte is read.
@(test)
parity_ime_range_outside_text :: proc(t: ^testing.T) {
	strings := [2]string{"", "日😀"}
	for s in strings {
		n := len(s)
		pairs := [6][2]int{{-1, 0}, {-1, -1}, {0, n + 1}, {n, n + 1}, {n + 1, n + 1}, {n + 1, 0}}
		for pair in pairs {
			testing.expect(t, !proj_range_valid(s, pair[0], pair[1]))
		}
		testing.expect(t, proj_range_valid(s, 0, n))
		testing.expect(t, proj_range_valid(s, n, n))
	}
}
