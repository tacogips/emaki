#+test
package video_pass_decisions

import "core:testing"

// Each sequence independently specifies the issued identities and terminal state.
@(test)
serial_sequences :: proc(t: ^testing.T) {
	starts := [4]u64{0, 41, max(u64) - 2, max(u64)}
	expected := [4][3]u64{{1, 2, 3}, {42, 43, 44}, {max(u64) - 1, max(u64), 0}, {0, 0, 0}}
	for start, i in starts {
		counter := start
		for want in expected[i] {
			got, ok := next_serial(&counter)
			testing.expect_value(t, got, want)
			testing.expect_value(t, ok, want != 0)
			if want != 0 {
				testing.expect_value(t, counter, want)
			} else {
				testing.expect_value(t, counter, max(u64))
			}
		}
	}
}

// A missing counter cannot reserve an identity, including the returned value.
@(test)
serial_missing_counter :: proc(t: ^testing.T) {
	serial, ok := next_serial(nil)
	testing.expect_value(t, serial, u64(0))
	testing.expect_value(t, ok, false)
}
