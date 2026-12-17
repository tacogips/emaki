#+test
package decisions_consumer

import "core:testing"
import decisions "../../decisions"

// Authority requires both nonzero identity components, an exact match, and
// a resident state. This checks the public decision independently of a host.
@(test)
external_identity_authority :: proc(t: ^testing.T) {
	for state in decisions.Slot_State {
		values := [3]u64{0, 1, 2}
		for host in values {
			for incarnation in values {
				for requested_host in values {
					for requested_incarnation in values {
						want := host != 0 && incarnation != 0 && host == requested_host &&
							incarnation == requested_incarnation && (state == .Live || state == .Failed)
						testing.expect_value(t, decisions.current_identity(host, incarnation, state, requested_host, requested_incarnation), want)
					}
				}
			}
		}
	}
	counter := decisions.Identity_Counter{}
	for expected in u64(1)..=u64(3) {
		id, ok := decisions.issue_identity(&counter)
		testing.expect(t, ok)
		testing.expect_value(t, id, expected)
	}
}
