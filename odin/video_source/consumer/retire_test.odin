#+test
#+build darwin
package main

import "core:testing"
import pb "../../../vendor/gekko/pixel_buffer"

@(test)
test_refused_cleanup_never_publishes :: proc(t: ^testing.T) {
	modes := [2]bool{false, true}
	for submitted in modes {
		st, publish := retire(nil, {}, submitted)
		testing.expect_value(t, st, pb.Status.Owner)
		testing.expect(t, !publish)
	}
}

@(test)
test_unavailable_renderer :: proc(t: ^testing.T) {
	testing.expect(t, exercise())
}
