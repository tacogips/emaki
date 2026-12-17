#+test
package main

import "core:testing"

@(test)
completed_probe_is_terminal :: proc(t: ^testing.T) {
	h := Host{phase = 7}
	testing.expect(t, advance(&h))
	testing.expect_value(t, h.phase, 7)
	testing.expect(t, advance(&h))
	testing.expect_value(t, h.phase, 7)
}

@(test)
restored_viewport_requires_new_frame :: proc(t: ^testing.T) {
	h := Host{phase=6, shown=8, restore_sequence=9, presented_sequence=9}
	testing.expect(t, !ready_to_advance(&h))
	h.presented_sequence = 10
	testing.expect(t, ready_to_advance(&h))
}
