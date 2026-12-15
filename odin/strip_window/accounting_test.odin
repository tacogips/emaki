#+build darwin
#+test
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

@(test)
logical_resume_invalidates_geometry_and_requests_a_frame :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	m := TEST_METRICS
	m.width = 0
	host_resize(h, m, 1)
	testing.expect(t, h.lc.susp && !h.lc.req && !h.hits_ok)
	old := h.lc
	m = TEST_METRICS
	m.width += 40
	m.pixel_w += 40
	host_resize(h, m, 2)
	testing.expect(t, !h.lc.susp && h.lc.req && !h.hits_ok)
	testing.expect_value(t, h.lc.dsc, old.dsc + 1)
	testing.expect(t, h.lc.gen > old.gen && h.lc.demand > old.demand)
	// An unchanged measurement must not queue another display.
	requests := h.cnt.display_requests
	host_resize(h, m, 3)
	testing.expect_value(t, h.cnt.display_requests, requests)
}
