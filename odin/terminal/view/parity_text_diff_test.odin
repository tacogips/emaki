#+test
#+build darwin
package terminal_view

import "core:testing"

// Shared UTF-8 byte prefixes and suffixes must not split a scalar in an IME commit.
@(test)
parity_text_diff_scalar_boundaries :: proc(t: ^testing.T) {
	cases := []struct {before, after: string, start, old_end, new_end: int}{
		{"a😀z", "a😁z", 1, 5, 5},
		{"xéy", "xêy", 1, 3, 3},
		{"xéz", "xe\u0301z", 1, 3, 4},
		{"日本", "日a本", 3, 3, 4},
		{"a😀z", "az", 1, 5, 1},
		{"same", "same", 4, 4, 4},
		{"", "日", 0, 0, 3},
	}
	for c in cases {
		start, old_end, new_end := text_diff(c.before, c.after)
		testing.expect_value(t, start, c.start)
		testing.expect_value(t, old_end, c.old_end)
		testing.expect_value(t, new_end, c.new_end)
	}
}
