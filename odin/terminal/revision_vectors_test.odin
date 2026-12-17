#+test
package emaki_terminal

import "core:fmt"
import "core:testing"

@(test)
revision_vectors :: proc(t: ^testing.T) {
	cap :: max(u64)
	for cmd in ([]string{"run", "cd"}) {
		for rev in ([]u64{0, 1, cap-3, cap-2, cap-1, cap}) {
			s: Session
			new_session(t, &s, context.allocator)
			defer session_destroy(&s)
			type_text(t, &s, cmd)
			s.revision = rev
			req, status, err := session_submit(&s, 1)
			issued := status == .Dispatched
			after_submit := session_revision(&s)
			if issued {
				testing.expect(t, err == .None && rev <= cap-2)
				complete_with(t, &s, &req, "")
				testing.expect_value(t, session_revision(&s), rev + 2)
			} else {
				testing.expect(t, status == .Failed && err == .Overflow && rev > cap-2)
				testing.expect(t, req.kind == .None && session_input(&s) == cmd)
				testing.expect_value(t, after_submit, rev)
			}
			if #config(TERMINAL_BOUNDARY_VECTORS, false) {
				fmt.printfln("revision %s %d %t %d %d", cmd, rev, issued, after_submit, session_revision(&s))
			}
		}
	}
}
