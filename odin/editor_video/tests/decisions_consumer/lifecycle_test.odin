#+test
package decisions_consumer

import "core:testing"
import decisions "../../decisions"

// Expected legal edges come from the reviewed lifecycle table, not the
// implementation. Every other state/action pair must remain unchanged.
@(test)
external_lifecycle_table :: proc(t: ^testing.T) {
	S :: decisions.Slot_State
	A :: decisions.Slot_Action
	Edge :: struct { from: S, action: A, to: S, needs_clean: bool }
	edges := [?]Edge {
		{.Free, .Admit, .Starting, false},
		{.Starting, .Setup_Ok, .Live, false},
		{.Starting, .Setup_Failed, .Failed, false},
		{.Live, .Unavailable, .Failed, false},
		{.Live, .Revoke, .Draining, false},
		{.Failed, .Revoke, .Draining, false},
		{.Failed, .Retry, .Draining, true},
		{.Draining, .Drained, .Free, true},
	}
	debts := [2]bool{false, true}
	for state in S {
		for action in A {
			for debt in debts {
				want, accepted := state, false
				for edge in edges {
					if edge.from == state && edge.action == action && !(edge.needs_clean && debt) {
						want, accepted = edge.to, true
					}
				}
				got, ok := decisions.slot_transition(state, action, debt)
				testing.expect_value(t, got, want)
				testing.expect_value(t, ok, accepted)
			}
		}
	}
}
