#+test
#+build darwin
package main

import "core:fmt"
import "core:testing"

// Use actual addresses for identities. Only their stable indices cross the
// oracle boundary. The host appends where the Lean list prepends.
@(test)
tied_vectors :: proc(t: ^testing.T) {
	ids: [34]int
	for n in ([]int{0, 1, 31, 32, 33}) {
		for probe in 0..=n {
			h: Host
			for i in 0..<n {
				ok := host_fresh_event(&h, Key_Input{timestamp = 7, identity = &ids[i]})
				testing.expect(t, ok == (i < 32))
			}
			fresh := host_fresh_event(&h, Key_Input{timestamp = 7, identity = &ids[probe]})
			testing.expect(t, fresh == (probe == n && n < 32))
			testing.expect_value(t, h.event_count, min(n, 32) + int(fresh))
			if #config(TERMINAL_BOUNDARY_VECTORS, false) {
				fmt.printf("tied %d %d %t %d", n, probe, fresh, h.event_count)
				for i := h.event_count - 1; i >= 0; i -= 1 {
					for j in 0..<len(ids) {
						if h.event_ids[i] == &ids[j] {
							fmt.printf(" %d", j)
						}
					}
				}
				fmt.println()
			}
		}
	}
}
