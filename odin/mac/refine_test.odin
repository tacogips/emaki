#+build darwin
#+test
package main

import "core:testing"

// Host frame retirement (syntax review finding 4): after a frame is encoded and its slot
// is registered, a failed follow-up timer must not make host_draw return false, because
// that abandons a registered command buffer. The failure is latched through the same
// host failure path.

// Synchronous callbacks run on the test worker. Parallel tests need independent counts.
@(private = "file", thread_local)
timer_calls: int

@(private = "file")
failing_timer :: proc(h: ^Host) -> bool {
	timer_calls += 1
	return false
}

@(private = "file")
working_timer :: proc(h: ^Host) -> bool {
	timer_calls += 1
	return true
}

@(test)
test_refinement_scheduling_failure_still_commits_the_encoded_frame :: proc(t: ^testing.T) {
	h: Host
	timer_calls = 0
	// exact rows: no timer work at all
	testing.expect(t, schedule_refinement(&h, false, failing_timer))
	testing.expect_value(t, timer_calls, 0)
	testing.expect(t, !h.failed && !h.deferred_damage)
	// approximate rows with a timer failure: one attempt, failure latched, buffer committed
	testing.expect(t, schedule_refinement(&h, true, failing_timer), "the encoded buffer is not abandoned")
	testing.expect_value(t, timer_calls, 1)
	testing.expect(t, h.failed)
}

@(test)
test_refinement_scheduling_starts_service_without_requesting_damage :: proc(t: ^testing.T) {
	h: Host
	timer_calls = 0
	testing.expect(t, schedule_refinement(&h, true, working_timer))
	testing.expect_value(t, timer_calls, 1)
	testing.expect(t, h.refinement_waiting && !h.deferred_damage && !h.failed)
}
