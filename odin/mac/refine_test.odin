#+build darwin
#+test
package main

import "core:testing"

// Host frame retirement (syntax review finding 4): after a frame is encoded and its slot
// is registered, a failed follow-up timer must not make host_draw return false, because
// that abandons a registered command buffer. The failure is latched through the same
// path retain_damage uses (fail: h.failed plus a close request).

// Synchronous callbacks run on the test worker. Parallel tests need independent counts.
@(private = "file", thread_local)
retain_calls: int

@(private = "file")
failing_retain :: proc(h: ^Host) -> bool {
	retain_calls += 1
	h.failed = true // what retain_damage's fail path latches
	return false
}

@(private = "file")
working_retain :: proc(h: ^Host) -> bool {
	retain_calls += 1
	h.deferred_damage = true
	return true
}

@(test)
test_refinement_scheduling_failure_still_commits_the_encoded_frame :: proc(t: ^testing.T) {
	h: Host
	retain_calls = 0
	// exact rows: no timer work at all
	testing.expect(t, schedule_refinement(&h, false, failing_retain))
	testing.expect_value(t, retain_calls, 0)
	testing.expect(t, !h.failed && !h.deferred_damage)
	// approximate rows with a timer failure: one attempt, failure latched, buffer committed
	testing.expect(t, schedule_refinement(&h, true, failing_retain), "the encoded buffer is not abandoned")
	testing.expect_value(t, retain_calls, 1)
	testing.expect(t, h.failed)
}

@(test)
test_refinement_scheduling_requests_one_coalesced_followup :: proc(t: ^testing.T) {
	h: Host
	retain_calls = 0
	testing.expect(t, schedule_refinement(&h, true, working_retain))
	testing.expect_value(t, retain_calls, 1)
	testing.expect(t, h.deferred_damage && !h.failed)
}
