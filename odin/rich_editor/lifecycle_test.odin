#+build darwin
#+test
package rich_editor

// Pure slot accounting: saturation, abandonment, delayed and reversed completions, duplicates
// and close under load. No Metal.

import "core:testing"

@(test)
display_wake_respects_viewport_and_capacity :: proc(t: ^testing.T) {
	f: Frames
	f.deferred = true
	testing.expect(t, !display_wake(&f, false, true, true) && !f.deferred)
	a, _ := frames_reserve(&f)
	testing.expect(t, !display_wake(&f, true, true, false))
	testing.expect(t, display_wake(&f, true, true, true))
	b, _ := frames_reserve(&f)
	testing.expect(t, !display_wake(&f, true, true, true) && f.deferred)
	frames_cancel(&f, a)
	testing.expect(t, display_wake(&f, true, true, false) && !f.deferred)
	testing.expect(t, !display_wake(&f, true, true, false))
	frames_cancel(&f, b)
	testing.expect(t, display_wake(&f, true, true, false))
}

@(test)
slots_saturate_and_defer :: proc(tt: ^testing.T) {
	f: Frames
	a, ok := frames_reserve(&f)
	testing.expect(tt, ok && a == 0, "first slot")
	b, ok2 := frames_reserve(&f)
	testing.expect(tt, ok2 && b == 1, "second slot")
	_, ok3 := frames_reserve(&f)
	testing.expect(tt, !ok3 && f.deferred, "saturation defers and retains damage")
	frames_cancel(&f, a)
	testing.expect_value(tt, frames_occupied(&f), 1)
	testing.expect_value(tt, frames_outstanding(&f), 0) // cancelled before encoding: no obligation
}

@(test)
encode_reconcile_complete_once :: proc(tt: ^testing.T) {
	f: Frames
	i, _ := frames_reserve(&f)
	testing.expect(tt, frames_encoded(&f, i, 5, 9), "encoded")
	testing.expect_value(tt, frames_outstanding(&f), 1)
	inc := f.slots[i].inc
	conf, aband := frames_reconcile(&f, 4) // Gekko committed only through sequence 4
	testing.expect(tt, conf == {} && aband == {0}, "an uncommitted attempt is abandoned")
	testing.expect_value(tt, frames_outstanding(&f), 0)
	testing.expect_value(tt, frames_complete(&f, i, inc), Complete_Result.Ignored) // stale incarnation

	j, _ := frames_reserve(&f)
	frames_encoded(&f, j, 6, 10)
	inc2 := f.slots[j].inc
	testing.expect(tt, inc2 != inc, "incarnations are unique")
	conf, aband = frames_reconcile(&f, 6)
	testing.expect(tt, conf == {j} && aband == {}, "committed")
	testing.expect_value(tt, frames_complete(&f, j, inc2), Complete_Result.Done)
	testing.expect_value(tt, frames_complete(&f, j, inc2), Complete_Result.Ignored) // duplicate
	testing.expect(tt, frames_drained(&f), "drained")
	testing.expect_value(tt, f.created, f.released) // at most one retirement per submission
}

@(test)
completion_before_reconcile_and_reversed_order :: proc(tt: ^testing.T) {
	f: Frames
	a, _ := frames_reserve(&f)
	b, _ := frames_reserve(&f)
	frames_encoded(&f, a, 1, 1)
	frames_encoded(&f, b, 2, 2)
	ia, ib := f.slots[a].inc, f.slots[b].inc
	// The newer frame completes first, before any reconcile: a completion proves the commit.
	testing.expect(tt, frames_confirm(&f, b, ib), "confirm by completion")
	testing.expect_value(tt, frames_complete(&f, b, ib), Complete_Result.Done)
	testing.expect(tt, !frames_drained(&f), "the older frame is still outstanding")
	frames_reconcile(&f, 2)
	testing.expect_value(tt, frames_complete(&f, a, ia), Complete_Result.Done)
	testing.expect(tt, frames_drained(&f), "drained")
}

@(test)
close_under_load_blocks_new_work_and_requires_drain :: proc(tt: ^testing.T) {
	f: Frames
	a, _ := frames_reserve(&f)
	frames_encoded(&f, a, 1, 1)
	frames_close(&f)
	_, ok := frames_reserve(&f)
	testing.expect(tt, !ok, "no new admission after close")
	testing.expect(tt, !frames_drained(&f), "teardown refused with an outstanding obligation")
	frames_reconcile(&f, 0) // close between draw and commit: abandoned
	testing.expect(tt, frames_drained(&f), "abandonment drains")
}

@(test)
encoded_requires_a_reservation :: proc(tt: ^testing.T) {
	f: Frames
	testing.expect(tt, !frames_encoded(&f, 0, 1, 1), "unreserved slot")
	testing.expect(tt, !frames_encoded(&f, -1, 1, 1), "bad index")
	testing.expect(tt, !frames_confirm(&f, 0, 1), "unoccupied slot")
	testing.expect_value(tt, frames_complete(&f, 7, 1), Complete_Result.Ignored)
}

@(test)
stale_retry_needs_proven_progress :: proc(t: ^testing.T) {
	for proof in 0..<3 {
		f := Frames{single=true}
		testing.expect(t,frames_retry_stale(&f) && display_wake(&f,true,true,false))
		idx,ok := frames_reserve(&f)
		if !testing.expect(t,ok && frames_encoded(&f,idx,1,7)) {return}
		inc := f.slots[idx].inc
		testing.expect(t,!frames_confirm(&f,idx,inc+1) && f.stale_retry_used)
		testing.expect(t,!frames_retry_stale(&f) && !f.failed)
		switch proof {
		case 0:
			_,abandoned := frames_reconcile(&f,0)
			testing.expect(t,idx in abandoned && f.stale_retry_used)
			testing.expect(t,!frames_retry_stale(&f) && f.failed)
			testing.expect(t,!display_wake(&f,true,true,true))
			_,again := frames_reserve(&f)
			testing.expect(t,!again)
		case 1,2:
			if proof == 1 {
				confirmed,_ := frames_reconcile(&f,1)
				testing.expect(t,idx in confirmed)
			} else {
				testing.expect(t,frames_confirm(&f,idx,inc))
			}
			testing.expect(t,!f.stale_retry_used)
			testing.expect(t,frames_complete(&f,idx,inc) == .Done)
			testing.expect(t,frames_retry_stale(&f))
		}
		testing.expect(t,frames_drained(&f) && f.created == 1 && f.released == 1)
	}
}
