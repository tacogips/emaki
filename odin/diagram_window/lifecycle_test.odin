#+build darwin
#+test
package emaki_diagram_window

import "core:testing"

lc_ok :: proc(t: ^testing.T, lc: ^Lifecycle, what: string) -> bool {
	ok, why := lc_invariants(lc)
	return testing.expectf(t, ok, "%s: %s", what, why)
}

// Draws, prepares and encodes one frame; returns the slot index.
draw_frame :: proc(t: ^testing.T, lc: ^Lifecycle, seq: u32, has_sub := true) -> int {
	d, idx := lc_begin_draw(lc, seq, true)
	if !testing.expect_value(t, d, Draw_Decision.Go) {
		return -1
	}
	lc_prepared(lc, true)
	testing.expect(t, lc_encoded(lc, idx, has_sub))
	lc_ok(t, lc, "after encode")
	return idx
}

fresh :: proc(t: ^testing.T, editable := true) -> Lifecycle {
	lc: Lifecycle
	testing.expect(t, lc_open(&lc, 7, editable))
	return lc
}

@(test)
open_requires_a_nonzero_epoch :: proc(t: ^testing.T) {
	lc: Lifecycle
	testing.expect(t, !lc_open(&lc, 0, true))
	testing.expect(t, lc_open(&lc, 1, true))
	testing.expect_value(t, lc.phase, Phase.Live)
	lc_ok(t, &lc, "open")
}

@(test)
busy_edit_wake_publishes_the_new_damage :: proc(t: ^testing.T) {
	lc := fresh(t)
	i0 := draw_frame(t, &lc, 1)
	_ = lc_reconcile(&lc, 1)
	testing.expect_value(t, lc.slots[i0].state, Slot_State.Submitted)
	testing.expect(t, lc_changed(&lc, 2, false, false)) // edit: display requested
	i1 := draw_frame(t, &lc, 2)
	_ = lc_reconcile(&lc, 2)
	testing.expect(t, lc_changed(&lc, 3, false, false))
	// Both slots are busy: the attempt is deferred and the damage retained.
	d, _ := lc_begin_draw(&lc, 3, true)
	testing.expect_value(t, d, Draw_Decision.Defer)
	testing.expect(t, lc.deferred)
	lc_ok(t, &lc, "deferred")
	// An edit while waiting coalesces: demand advances, no extra request.
	testing.expect(t, !lc_changed(&lc, 4, false, false))
	testing.expect(t, !lc_tick(&lc)) // no capacity yet: no wake
	// Capacity returns: exactly one wake.
	testing.expect_value(t, lc_complete(&lc, i0, lc.slots[i0].inc, true), Complete_Result.Done)
	testing.expect(t, lc_tick(&lc))
	testing.expect(t, !lc_tick(&lc))
	testing.expect_value(t, lc.wakes, u64(1))
	i2 := draw_frame(t, &lc, 3)
	testing.expect_value(t, lc.slots[i2].serial, lc.demand) // the new publication covers the edits
	_ = lc_complete(&lc, i1, lc.slots[i1].inc, true)
	_ = lc_reconcile(&lc, 3)
	_ = lc_complete(&lc, i2, lc.slots[i2].inc, true)
	testing.expect_value(t, lc.ack, lc.demand)
	testing.expect_value(t, lc.created, lc.released)
	lc_ok(t, &lc, "settled")
}

@(test)
stale_completion_after_newer_damage_cannot_regress :: proc(t: ^testing.T) {
	lc := fresh(t)
	i0 := draw_frame(t, &lc, 1)
	_ = lc_reconcile(&lc, 1)
	_ = lc_changed(&lc, 2, false, false)
	i1 := draw_frame(t, &lc, 2)
	_ = lc_reconcile(&lc, 2)
	newer := lc.slots[i1].serial
	older_inc := lc.slots[i0].inc
	testing.expect_value(t, lc_complete(&lc, i1, lc.slots[i1].inc, true), Complete_Result.Done)
	testing.expect_value(t, lc.ack, newer)
	// The older frame completes last: resources release, acknowledgement does not regress.
	testing.expect_value(t, lc_complete(&lc, i0, older_inc, true), Complete_Result.Done)
	testing.expect_value(t, lc.ack, newer)
	// A duplicate or wrong-incarnation report is ignored and releases nothing.
	released := lc.released
	testing.expect_value(t, lc_complete(&lc, i0, older_inc, true), Complete_Result.Ignored)
	testing.expect_value(t, lc.released, released)
	lc_ok(t, &lc, "late callbacks")
}

@(test)
wrong_incarnation_is_ignored :: proc(t: ^testing.T) {
	lc := fresh(t)
	i0 := draw_frame(t, &lc, 1)
	_ = lc_reconcile(&lc, 1)
	testing.expect_value(t, lc_complete(&lc, i0, lc.slots[i0].inc + 1, true), Complete_Result.Ignored)
	testing.expect_value(t, lc.slots[i0].state, Slot_State.Submitted)
	testing.expect_value(t, lc_complete(&lc, 5, 1, true), Complete_Result.Ignored)
	lc_ok(t, &lc, "ignored")
}

@(test)
close_with_pending_and_deferred_work_drains_then_destroys :: proc(t: ^testing.T) {
	lc := fresh(t)
	i0 := draw_frame(t, &lc, 1)
	_ = lc_reconcile(&lc, 1)
	_ = lc_changed(&lc, 2, false, false)
	i1 := draw_frame(t, &lc, 2)
	_ = lc_reconcile(&lc, 2)
	_ = lc_changed(&lc, 3, false, false)
	d, _ := lc_begin_draw(&lc, 3, true)
	testing.expect_value(t, d, Draw_Decision.Defer)
	lc_close(&lc)
	lc_close(&lc) // repeated close changes nothing
	testing.expect_value(t, lc.phase, Phase.Stopping)
	testing.expect(t, !lc.deferred)
	testing.expect(t, !lc_may_edit(&lc))
	testing.expect_value(t, lc_save_begin(&lc), Save_Auth.Not_Live)
	d2, _ := lc_begin_draw(&lc, 3, true)
	testing.expect_value(t, d2, Draw_Decision.Skip)
	testing.expect(t, !lc_tick(&lc))
	testing.expect(t, !lc_drain(&lc))
	testing.expect(t, !lc_teardown(&lc)) // never while busy
	_ = lc_complete(&lc, i0, lc.slots[i0].inc, true)
	testing.expect(t, !lc_drain(&lc))
	_ = lc_complete(&lc, i1, lc.slots[i1].inc, true)
	testing.expect(t, lc_drain(&lc))
	testing.expect(t, lc_teardown(&lc))
	testing.expect_value(t, lc.phase, Phase.Destroyed)
	testing.expect_value(t, lc.created, lc.released)
	lc_ok(t, &lc, "teardown")
}

@(test)
close_between_encode_and_submit_retires_the_obligation :: proc(t: ^testing.T) {
	lc := fresh(t)
	i0 := draw_frame(t, &lc, 1)
	testing.expect_value(t, lc.created, u64(1))
	lc_close(&lc)
	// Gekko never committed sequence 1: only one submission number (0) exists.
	testing.expect_value(t, lc_reconcile(&lc, 0), 1)
	testing.expect_value(t, lc.slots[i0].state, Slot_State.Free)
	testing.expect_value(t, lc.released, u64(1))
	testing.expect(t, lc_drain(&lc))
	testing.expect(t, lc_teardown(&lc))
}

@(test)
abandoned_attempt_retains_damage_and_reuses_the_sequence :: proc(t: ^testing.T) {
	lc := fresh(t)
	_ = draw_frame(t, &lc, 1) // encoded but not committed
	testing.expect_value(t, lc_reconcile(&lc, 0), 1)
	testing.expect(t, lc.deferred)
	testing.expect_value(t, lc.ack, u64(0))
	testing.expect(t, lc_tick(&lc)) // one wake
	i := draw_frame(t, &lc, 1) // the same sequence is reused
	_ = lc_reconcile(&lc, 1)
	_ = lc_complete(&lc, i, lc.slots[i].inc, true)
	testing.expect_value(t, lc.ack, lc.demand)
	lc_ok(t, &lc, "reuse")
}

@(test)
failed_prepare_cannot_publish_the_previous_image :: proc(t: ^testing.T) {
	lc := fresh(t)
	i0 := draw_frame(t, &lc, 1)
	_ = lc_reconcile(&lc, 1)
	_ = lc_complete(&lc, i0, lc.slots[i0].inc, true)
	_ = lc_changed(&lc, 2, false, false)
	d, idx := lc_begin_draw(&lc, 2, true)
	testing.expect_value(t, d, Draw_Decision.Go)
	lc_prepared(&lc, false) // a failed prepare leaves the old stamp
	testing.expect_value(t, lc.prep_gen, u64(1))
	testing.expect(t, !lc_encoded(&lc, idx, true), "the previous image must not be encoded")
	testing.expect_value(t, lc.created, u64(1))
	lc_cancel_draw(&lc, idx, false)
	lc_fail(&lc) // the host fails the run instead of showing the previous image
	testing.expect_value(t, lc.phase, Phase.Stopping)
	lc_ok(t, &lc, "failed prepare")
	// A descriptor change alone (camera) also makes the old stamp unusable.
	lc2 := fresh(t)
	j := draw_frame(t, &lc2, 1)
	_ = lc_reconcile(&lc2, 1)
	_ = lc_complete(&lc2, j, lc2.slots[j].inc, true)
	_ = lc_changed(&lc2, 1, true, true)
	_, k := lc_begin_draw(&lc2, 2, true)
	testing.expect(t, !lc_encoded(&lc2, k, true))
}

@(test)
busy_prepare_retries_without_an_obligation :: proc(t: ^testing.T) {
	lc := fresh(t)
	_, idx := lc_begin_draw(&lc, 1, true)
	lc_cancel_draw(&lc, idx, true)
	testing.expect(t, lc.deferred)
	testing.expect_value(t, lc.created, u64(0))
	testing.expect(t, lc_tick(&lc))
	lc_ok(t, &lc, "busy")
}

@(test)
empty_scene_has_no_release_obligation :: proc(t: ^testing.T) {
	lc := fresh(t)
	i := draw_frame(t, &lc, 1, false)
	testing.expect_value(t, lc.created, u64(0))
	testing.expect_value(t, lc_outstanding(&lc), 0)
	_ = lc_reconcile(&lc, 1)
	_ = lc_complete(&lc, i, lc.slots[i].inc, true)
	testing.expect_value(t, lc.released, u64(0))
	lc_ok(t, &lc, "empty")
}

@(test)
read_only_forbids_edit_and_persistence :: proc(t: ^testing.T) {
	lc := fresh(t, false)
	testing.expect(t, !lc_may_edit(&lc))
	testing.expect_value(t, lc_save_begin(&lc), Save_Auth.Read_Only)
	// A generation change without authority is recorded as a violation.
	_ = lc_changed(&lc, 2, false, false)
	testing.expect(t, lc.violation)
	ok, _ := lc_invariants(&lc)
	testing.expect(t, !ok)
}

@(test)
save_results_move_the_baseline_only_when_verified :: proc(t: ^testing.T) {
	lc := fresh(t)
	_ = lc_changed(&lc, 2, false, false)
	testing.expect(t, !lc.clean)
	testing.expect_value(t, lc_save_begin(&lc), Save_Auth.Granted)
	testing.expect_value(t, lc_save_begin(&lc), Save_Auth.Busy) // nested saves refused
	lc_save_end(&lc, .Conflict, false)
	testing.expect_value(t, lc.baseline, u64(1))
	testing.expect(t, !lc.clean)
	testing.expect_value(t, lc_save_begin(&lc), Save_Auth.Granted)
	lc_save_end(&lc, .Pre_Rename, false)
	testing.expect_value(t, lc.baseline, u64(1))
	testing.expect_value(t, lc_save_begin(&lc), Save_Auth.Granted)
	lc_save_end(&lc, .Verified, true)
	testing.expect_value(t, lc.baseline, u64(2))
	testing.expect(t, lc.clean)
	testing.expect_value(t, lc_save_begin(&lc), Save_Auth.Granted)
	lc_save_end(&lc, .Uncertain, false)
	testing.expect_value(t, lc.baseline, u64(2))
	testing.expect_value(t, lc_save_begin(&lc), Save_Auth.Disabled)
}

@(test)
timeout_pins_the_host :: proc(t: ^testing.T) {
	lc := fresh(t)
	_ = draw_frame(t, &lc, 1)
	_ = lc_reconcile(&lc, 1)
	lc_close(&lc)
	lc_timeout(&lc)
	testing.expect(t, lc.pinned && lc.failed)
	testing.expect(t, !lc_drain(&lc))
	testing.expect(t, !lc_teardown(&lc))
	lc_ok(t, &lc, "pinned")
}

@(test)
suspended_extent_waits_for_a_valid_resize :: proc(t: ^testing.T) {
	lc := fresh(t)
	d, _ := lc_begin_draw(&lc, 1, false)
	testing.expect_value(t, d, Draw_Decision.Suspend)
	testing.expect(t, !lc_tick(&lc))
	lc_ok(t, &lc, "suspended")
	testing.expect(t, lc_resize(&lc, true)) // valid metrics arrive: one request
	lc_ok(t, &lc, "resumed")
}

@(test)
counters_do_not_wrap :: proc(t: ^testing.T) {
	lc := fresh(t)
	lc.demand = max(u64)
	lc.ack = max(u64)
	testing.expect(t, !lc_changed(&lc, 2, false, false))
	testing.expect(t, lc.failed)
	testing.expect_value(t, lc.phase, Phase.Stopping)
	testing.expect_value(t, lc.demand, max(u64))
}

// A deterministic walk over every action. The invariants must hold after each one, each
// kind of action must occur and the walks must reach the interesting states.
Walk_Counts :: struct {
	edits, overlays, resizes, draws, defers, busy, prepare_fail, encodes, commits, abandons: int,
	completes, ignored, errors, wakes, closes, drains, teardowns, saves:                     int,
}

@(test)
random_walk_keeps_every_invariant :: proc(t: ^testing.T) {
	rng := u64(12345)
	next :: proc(s: ^u64) -> u64 {
		s^ ~= s^ << 13
		s^ ~= s^ >> 7
		s^ ~= s^ << 17
		return s^
	}
	c: Walk_Counts
	for walk in 0 ..< 100 {
		lc: Lifecycle
		_ = lc_open(&lc, u64(walk + 1), walk % 5 != 0)
		committed := u32(0)
		gen := u64(1)
		for _ in 0 ..< 60 {
			r := next(&rng) % 16
			switch r {
			case 0, 1:
				if lc_may_edit(&lc) {
					gen += 1
					_ = lc_changed(&lc, gen, false, next(&rng) % 2 == 0)
					c.edits += 1
				}
			case 2:
				_ = lc_changed(&lc, gen, true, lc.clean)
				c.overlays += 1
			case 3:
				_ = lc_resize(&lc, next(&rng) % 4 != 0)
				c.resizes += 1
			case 4, 5, 6:
				_ = lc_reconcile(&lc, committed)
				d, idx := lc_begin_draw(&lc, committed + 1, true)
				c.draws += 1
				switch d {
				case .Go:
					switch next(&rng) % 12 {
					case 0:
						lc_cancel_draw(&lc, idx, true)
						c.busy += 1
					case 1:
						lc_prepared(&lc, false)
						if lc_encoded(&lc, idx, true) {
							testing.expect(t, lc.prep_gen == lc.gen && lc.prep_dsc == lc.dsc)
						} else {
							// The host fails the run: no old image is published.
							lc_cancel_draw(&lc, idx, false)
							lc_fail(&lc)
							c.prepare_fail += 1
						}
					case:
						lc_prepared(&lc, true)
						if lc_encoded(&lc, idx, next(&rng) % 8 != 0) {
							c.encodes += 1
							if next(&rng) % 4 != 0 {
								committed = lc.slots[idx].seq
								c.commits += 1
							}
						}
					}
				case .Defer:
					c.defers += 1
				case .Skip, .Fail, .Suspend:
				}
			case 7, 8:
				before := lc.ack
				i := int(next(&rng) % 2)
				s := lc.slots[i]
				if (s.state == .Encoded || s.state == .Submitted) && s.seq <= committed {
					ok := next(&rng) % 6 != 0
					testing.expect_value(t, lc_complete(&lc, i, s.inc, ok), Complete_Result.Done)
					c.completes += 1
					if !ok {
						c.errors += 1
					}
					testing.expect(t, lc.ack >= before)
				} else {
					testing.expect_value(t, lc_complete(&lc, i, s.inc + 100, true), Complete_Result.Ignored)
					c.ignored += 1
				}
			case 9, 10:
				if lc_tick(&lc) {
					c.wakes += 1
				}
			case 11:
				if next(&rng) % 4 == 0 {
					lc_close(&lc)
					c.closes += 1
				}
			case 12:
				if lc_drain(&lc) {
					c.drains += 1
				}
			case 13:
				if lc_teardown(&lc) {
					c.teardowns += 1
					// A fresh run after teardown with a fresh identity.
					_ = lc_open(&lc, u64(walk + 1) * 1000 + u64(c.teardowns), true)
					committed = 0
					gen = 1
				}
			case 14:
				if lc_save_begin(&lc) == .Granted {
					lc_save_end(&lc, Save_Result(next(&rng) % 4), true)
					c.saves += 1
				}
			case 15:
				_ = lc_reconcile(&lc, committed)
			}
			if !lc_ok(t, &lc, "walk") {
				return
			}
		}
	}
	// Each action kind and the interesting states occurred (the walk is not vacuous).
	testing.expect(t, c.edits > 50 && c.overlays > 50 && c.resizes > 50 && c.draws > 100, "actions")
	testing.expect(t, c.defers > 0 && c.busy > 0 && c.prepare_fail > 0 && c.encodes > 50, "publication paths")
	testing.expect(t, c.completes > 20 && c.ignored > 20 && c.errors > 0 && c.wakes > 0, "completion paths")
	testing.expect(t, c.closes > 0 && c.drains > 0 && c.teardowns > 0 && c.saves > 0, "close paths")
}

@(test)
zero_next_incarnation_is_invalid_even_with_free_slots :: proc(t: ^testing.T) {
	lc := fresh(t)
	lc.next_inc = 0
	ok, why := lc_invariants(&lc)
	testing.expect(t, !ok)
	testing.expect_value(t, why, "zero next slot incarnation")
}

@(test)
busy_draw_retains_damage_without_reserving_anything :: proc(t: ^testing.T) {
	lc := fresh(t)
	testing.expect(t, lc_busy_draw(&lc))
	testing.expect(t, lc.deferred && !lc.req, "the request is consumed and the damage retained")
	testing.expect_value(t, lc_occupied(&lc), 0)
	testing.expect_value(t, lc.created, u64(0))
	testing.expect_value(t, lc.ack, u64(0))
	lc_ok(t, &lc, "busy draw")
	// Edits while waiting coalesce: no second request, the newest serial is covered.
	testing.expect(t, !lc_changed(&lc, 2, true, false))
	testing.expect_value(t, lc.demand, u64(2))
	// Exactly one wake once capacity exists.
	testing.expect(t, lc_tick(&lc))
	testing.expect(t, lc.req && !lc.deferred)
	testing.expect_value(t, lc.wakes, u64(1))
	testing.expect(t, !lc_tick(&lc), "no second wake for the same damage")
	lc_ok(t, &lc, "woken")
	// A closing or failed lifecycle retains nothing and requests nothing.
	lc_close(&lc)
	testing.expect(t, !lc_busy_draw(&lc))
	testing.expect(t, !lc.deferred && !lc.req)
	lc_ok(t, &lc, "closed")
	failed := fresh(t)
	lc_fail(&failed)
	testing.expect(t, !lc_busy_draw(&failed))
}

@(test)
busy_draw_while_suspended_wakes_without_a_request :: proc(t: ^testing.T) {
	lc := fresh(t)
	_ = lc_resize(&lc, false) // zero extent
	testing.expect(t, lc.susp)
	testing.expect(t, lc_busy_draw(&lc))
	lc_ok(t, &lc, "suspended busy")
	testing.expect(t, !lc_tick(&lc), "a suspended window is woken by a valid resize, not by the tick")
	testing.expect(t, !lc.deferred && !lc.req)
	testing.expect(t, lc_resize(&lc, true))
	testing.expect(t, lc.req)
	lc_ok(t, &lc, "resumed")
}

@(test)
non_retry_cancel_fails_in_the_same_transition :: proc(t: ^testing.T) {
	lc := fresh(t)
	_, idx := lc_begin_draw(&lc, 1, true)
	lc_cancel_draw(&lc, idx, false)
	testing.expect(t, lc.failed && lc.phase == .Stopping, "no resting state with uncovered damage")
	testing.expect_value(t, lc_occupied(&lc), 0)
	lc_ok(t, &lc, "cancel without retry")
	// The retry form keeps the lifecycle live.
	live := fresh(t)
	_, i2 := lc_begin_draw(&live, 1, true)
	lc_cancel_draw(&live, i2, true)
	testing.expect(t, !live.failed && live.deferred)
	lc_ok(t, &live, "cancel with retry")
	// Cancelling a slot that is not reserved changes nothing, not even the failure flag.
	other := fresh(t)
	lc_cancel_draw(&other, 0, false)
	testing.expect(t, !other.failed && other.phase == .Live)
}
