#+build darwin
package emaki_strip_window

import "core:testing"

// Draining Metal callbacks and polling the submitted count may happen in either order.
// Only the first observation of a committed incarnation can charge the counter.
@(test)
completion_order_accounts_once :: proc(t: ^testing.T) {
	for early in ([2]bool{true, false}) {
		h: Host
		h.lc.phase = .Live
		h.lc.slots[0] = Slot{state = .Encoded, inc = 9, seq = 3, serial = 7}
		h.slots[0].live = true
		testing.expect(t, host_complete(&h, 0, 8, true) == .Ignored)
		testing.expect(t, host_complete(&h, -1, 9, true) == .Ignored)
		testing.expect_value(t, h.cnt.commits, 0)
		if !early {
			host_reconcile(&h, 3)
		}
		testing.expect(t, host_complete(&h, 0, 9, true) == .Done)
		host_reconcile(&h, 3)
		testing.expect(t, host_complete(&h, 0, 9, true) == .Ignored)
		testing.expect_value(t, h.cnt.commits, 1)
		testing.expect_value(t, h.cnt.completions, 1)
		testing.expect_value(t, h.cnt.abandoned, 0)
		testing.expect(t, h.lc.ack == 7 && !h.slots[0].live)
	}
}
