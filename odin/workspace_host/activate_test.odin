#+test
#+build darwin
package emaki_workspace_host

import "core:testing"

@(test)
activation_once :: proc(t: ^testing.T) {
	for bits in 0..<16 {
		call, done := activation_step((bits & 8) != 0, (bits & 4) != 0, (bits & 2) != 0, (bits & 1) != 0)
		testing.expect_value(t, call, bits == 6)
		testing.expect_value(t, done, bits != 4 && bits != 5)
	}
}
