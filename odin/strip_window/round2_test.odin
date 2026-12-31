#+build darwin
#+test
package emaki_strip_window

// Round 2 regression tests: teardown ordering on unwind, reentrant close and destroy, early
// and abandoned completions, replay invalidation, counter exhaustion, focus, in-flight
// custom operations and pointer routing. Expected values are literals.

import "core:testing"
import ctl "../strip_controller"

pointer_count :: proc(p: ^Probe) -> int {
	evs := pointer_events(p)
	defer delete(evs)
	return len(evs)
}

cancel_count :: proc(p: ^Probe) -> int {
	n := 0
	for l in p.logs {
		if l.kind != .Event {
			continue
		}
		if _, ok := l.event.(Cancel_Event); ok {
			n += 1
		}
	}
	return n
}

// ---- unwind order -------------------------------------------------------------------------------

@(test)
latched_close_discards_retained_work_before_it_is_delivered :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	target := &r.probes[1]
	before := len(target.logs)
	// A dispatch is running: a terminal up and an action are retained, then a close latches.
	h.busy = true
	_ = host_pointer(h, Pointer_In{phase = .Up, button = .Left, pos = {400, 100}}, 5)
	testing.expect(t, h.pend_up != nil)
	testing.expect(t, host_enqueue_action(h, ctl.Command_Action.Focus_Right))
	host_close(h)
	testing.expect(t, h.pend_close)
	host_leave(h, 6)
	testing.expect(t, !h.pend_close)
	testing.expect(t, h.pend_up == nil) // discarded, never delivered
	testing.expect_value(t, h.npend_actions, 0)
	testing.expect(t, h.lc.phase != .Live)
	testing.expect_value(t, len(target.logs), before) // the child saw nothing
	testing.expect_value(t, h.cnt.replays, 0)
}

@(test)
blur_and_resize_invalidate_a_queued_replay_before_it_runs :: proc(t: ^testing.T) {
	r := rig_ready(t, 4)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	target := &r.probes[1]
	p := [2]f64{400, 100}
	// The press is physical; the release arrives while another dispatch holds the host.
	_ = host_pointer(h, Pointer_In{phase = .Down, button = .Right, pos = p, click_count = 1, token = 7}, 5)
	h.busy = true
	_ = host_pointer(h, Pointer_In{phase = .Up, button = .Right, pos = p, click_count = 1}, 6)
	host_focus(h, false, 6) // a genuine blur is latched, not dropped
	testing.expect(t, h.pend_blur)
	host_leave(h, 7)
	testing.expect(t, !h.active)
	testing.expect_value(t, h.cnt.replays, 0) // the stale click never reached the child
	testing.expect_value(t, pointer_count(target), 0)
	testing.expect(t, !h.replay_has)
	testing.expect(t, !h.win_capture)
}

@(test)
latched_resize_invalidates_hits_before_a_replay :: proc(t: ^testing.T) {
	r := rig_ready(t, 4)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	target := &r.probes[1]
	p := [2]f64{400, 100}
	_ = host_pointer(h, Pointer_In{phase = .Down, button = .Right, pos = p, click_count = 1, token = 7}, 5)
	h.busy = true
	_ = host_pointer(h, Pointer_In{phase = .Up, button = .Right, pos = p, click_count = 1}, 6)
	bigger := TEST_METRICS
	bigger.width = 1000
	bigger.pixel_w = 1000
	bigger.revision = 2
	host_resize(h, bigger, 6)
	testing.expect(t, h.pend_resize != nil)
	host_leave(h, 7)
	testing.expect_value(t, h.cnt.replays, 0)
	testing.expect_value(t, pointer_count(target), 0)
	testing.expect(t, !h.hits_ok)
}

@(test)
replay_up_carries_its_own_modifiers :: proc(t: ^testing.T) {
	r := rig_ready(t, 4)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	target := &r.probes[1]
	p := [2]f64{400, 100}
	_ = host_pointer(h, Pointer_In{phase = .Down, button = .Right, pos = p, click_count = 1, token = 7}, 5)
	_ = host_pointer(h, Pointer_In{phase = .Up, button = .Right, pos = p, click_count = 1, mods = {.Shift}}, 6)
	evs := pointer_events(target)
	defer delete(evs)
	testing.expect_value(t, len(evs), 2)
	if len(evs) == 2 {
		testing.expect_value(t, evs[0].mods, Mods{})
		testing.expect_value(t, evs[1].mods, Mods{.Shift})
	}
}

// ---- reentrant close and destroy ----------------------------------------------------------------

@(test)
destroy_blurs_the_focused_child_before_releasing_it :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	testing.expect(t, h.fchild_has)
	testing.expect(t, host_destroy(h))
	p := &r.probes[0]
	n := len(p.logs)
	testing.expect(t, n >= 2)
	if n >= 2 {
		testing.expect_value(t, p.logs[n - 1].kind, Probe_Kind.Destroy)
		testing.expect_value(t, p.logs[n - 2].kind, Probe_Kind.Focus)
		testing.expect(t, !p.logs[n - 2].active)
	}
	testing.expect_value(t, p.destroyed, 1)
}

@(test)
destroy_refuses_while_busy_and_with_an_unfinished_slot :: proc(t: ^testing.T) {
	r := rig_ready(t, 2)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	h.busy = true
	testing.expect(t, !host_destroy(h)) // reentrant: refused, the close is latched
	testing.expect(t, h.pend_close)
	testing.expect_value(t, r.probes[0].destroyed, 0)
	host_leave(h, 1) // applies the close first
	testing.expect(t, h.lc.phase == .Stopping)
	testing.expect(t, host_destroy(h)) // idle and drained: now it proceeds
	testing.expect_value(t, r.probes[0].destroyed, 1)
	testing.expect_value(t, r.probes[1].destroyed, 1)
}

// ---- completion ordering ------------------------------------------------------------------------

@(test)
early_completion_before_reconcile_charges_once_and_late_reconcile_is_inert :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	commits := h.cnt.commits
	host_damage(h)
	a, i := rig_draw(r, 1, 2)
	testing.expect_value(t, a, Attempt.Go)
	inc := h.lc.slots[i].inc
	// The completion block ran before the draw's submission was reconciled.
	testing.expect_value(t, host_complete(h, i, inc, true), Complete_Result.Done)
	testing.expect_value(t, h.cnt.commits, commits + 1)
	host_reconcile(h, 2)
	testing.expect_value(t, h.cnt.commits, commits + 1) // never charged twice
	testing.expect_value(t, h.cnt.abandoned, 0)
	testing.expect_value(t, host_complete(h, i, inc, true), Complete_Result.Ignored) // duplicate
	testing.expect_value(t, lc_occupied(&h.lc), 0)
	testing.expect_value(t, h.lc.created, h.lc.released)
}

@(test)
gpu_error_completion_retires_and_fails_the_host :: proc(t: ^testing.T) {
	r := rig_ready(t, 2)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	host_damage(h)
	a, i := rig_draw(r, 1, 2)
	testing.expect_value(t, a, Attempt.Go)
	host_reconcile(h, 2)
	closes := r.fake.closes
	testing.expect_value(t, host_complete(h, i, h.lc.slots[i].inc, false), Complete_Result.Done)
	testing.expect(t, h.failed)
	testing.expect(t, h.lc.failed)
	testing.expect(t, r.fake.closes > closes)
	testing.expect_value(t, lc_occupied(&h.lc), 0)
	testing.expect_value(t, tc_pin_count(&h.cache), 0)
	testing.expect_value(t, h.lc.created, h.lc.released)
}

// ---- in-flight custom operations ----------------------------------------------------------------

@(test)
closing_a_pane_with_an_inflight_custom_op_defers_its_destroy :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	cp: Custom_Probe
	r.probes[1].custom = &cp
	host_damage(h)
	a, i := rig_draw(r, 1, 2)
	testing.expect_value(t, a, Attempt.Go)
	testing.expect_value(t, cp.prepared, 1)
	ri := find_rec_any(h, r.ids[1])
	testing.expect(t, ri >= 0)
	if ri >= 0 {
		testing.expect_value(t, h.recs[ri].refs, 1)
	}
	testing.expect_value(t, host_close_pane(h, r.ids[1], 2), Host_Status.Ok)
	// The pane is gone from the registry but its state lives until the slot retires.
	testing.expect(t, find_rec(h, r.ids[1]) < 0)
	testing.expect(t, find_rec_any(h, r.ids[1]) >= 0)
	testing.expect_value(t, host_dying_count(h), 1)
	testing.expect_value(t, r.probes[1].destroyed, 0)
	testing.expect_value(t, cp.retired, 0)
	host_reconcile(h, 2)
	testing.expect_value(t, host_complete(h, i, h.lc.slots[i].inc, true), Complete_Result.Done)
	testing.expect_value(t, cp.retired, 1)
	testing.expect_value(t, r.probes[1].destroyed, 1)
	testing.expect(t, find_rec_any(h, r.ids[1]) < 0)
	testing.expect_value(t, host_dying_count(h), 0)
}

@(test)
custom_op_is_retired_on_compose_failure_and_on_abandoned_encode :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	cp: Custom_Probe
	r.probes[1].custom = &cp
	// A later pane refuses. The earlier pane retains its operation until completion.
	r.probes[2].fail_draw = true
	host_damage(h)
	a, idx := host_begin_attempt(h, 1, 2, TEST_METRICS)
	if !testing.expect_value(t, a, Attempt.Go) {return}
	testing.expect_value(t, cp.retired, 0)
	_ = host_encoded(h, idx)
	host_end_attempt(h, 1)
	rig_finish(r, 2)
	testing.expect_value(t, cp.retired, cp.prepared)
	if ri := find_rec_any(h, r.ids[1]); ri >= 0 {
		testing.expect_value(t, h.recs[ri].refs, 0)
	}
	testing.expect_value(t, lc_occupied(&h.lc), 0)

	// Refuse the header text after another pane has recorded a custom operation.
	m := TEST_METRICS
	m.scale, m.pixel_w, m.pixel_h = 2, 1920, 1200
	for &probe in r.probes[:3] {probe.label = ""}
	r.probes[2].fail_draw = false
	r.fake.fail_text = true
	host_resize(h, m, 10)
	refused, _ := host_begin_attempt(h, 10, 3, m)
	testing.expect_value(t, refused, Attempt.Defer)
	testing.expect_value(t, cp.prepared, 2)
	testing.expect_value(t, cp.retired, 2)
	testing.expect(t, !h.failed && lc_occupied(&h.lc) == 0 && tc_pin_count(&h.cache) == 0)

}

@(test)
custom_op_is_retired_when_gekko_never_commits_the_attempt :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	cp: Custom_Probe
	r.probes[1].custom = &cp
	host_damage(h)
	a, i := rig_draw(r, 1, 5)
	testing.expect_value(t, a, Attempt.Go)
	testing.expect_value(t, cp.retired, 0)
	host_reconcile(h, 4) // sequence 5 never reached the GPU
	testing.expect_value(t, cp.retired, 1)
	testing.expect_value(t, h.cnt.abandoned, 1)
	testing.expect(t, h.lc.deferred) // the damage is retained
	testing.expect_value(t, h.lc.created, h.lc.released)
	_ = i
	if ri := find_rec_any(h, r.ids[1]); ri >= 0 {
		testing.expect_value(t, h.recs[ri].refs, 0)
	}
}

// ---- animation and damage -----------------------------------------------------------------------

@(test)
frame_events_request_no_damage_and_failed_attempts_request_no_animation :: proc(t: ^testing.T) {
	fault := Fail_At{backing = context.allocator}
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	host_damage(h)
	gen := h.lc.gen
	displays := r.fake.displays
	a, idx := host_begin_attempt(h, 1, 2, TEST_METRICS)
	testing.expect_value(t, a, Attempt.Go)
	testing.expect_value(t, h.lc.gen, gen) // composing bumps nothing
	testing.expect_value(t, r.fake.displays, displays)
	_ = host_encoded(h, idx)
	h.anim = false
	host_end_attempt(h, 1)
	testing.expect_value(t, r.fake.displays, displays)
	rig_finish(r, 2)
	// An attempt that fails to compose requests nothing and keeps no stale animation.
	cold_chrome_fault(h, &fault)
	host_damage(h)
	gen = h.lc.gen
	displays = r.fake.displays
	a2, _ := host_begin_attempt(h, 2, 3, TEST_METRICS)
	testing.expect_value(t, a2, Attempt.Defer)
	testing.expect_value(t, h.lc.gen, gen)
	testing.expect_value(t, r.fake.displays, displays)
}

@(test)
animation_requests_the_next_frame_only_after_encode :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	host_damage(h)
	a, idx := host_begin_attempt(h, 1, 2, TEST_METRICS)
	testing.expect_value(t, a, Attempt.Go)
	gen, displays, demand := h.lc.gen, r.fake.displays, h.lc.demand
	_ = host_encoded(h, idx)
	h.anim = true // the controller asked for another frame
	testing.expect_value(t, r.fake.displays, displays) // nothing requested mid-attempt
	host_end_attempt(h, 1)
	testing.expect_value(t, h.lc.gen, gen + 1)
	testing.expect_value(t, h.lc.demand, demand + 1)
	testing.expect_value(t, r.fake.displays, displays + 1)
	rig_finish(r, 2)
	// Once the controller stops animating nothing keeps requesting frames.
	h.anim = false
	displays = r.fake.displays
	for i in 0 ..< 200 {
		host_tick(h, 3)
		host_timer(h, u64(10 + i))
	}
	testing.expect_value(t, r.fake.displays, displays)
}

@(test)
gpu_error_cancels_the_wheel_wake :: proc(t: ^testing.T) {
	cp: Custom_Probe
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	// A pending wheel wake exists when the GPU reports a failure.
	h.sched = Sched {
		has      = true,
		deadline = 500,
		armed    = true,
	}
	r.probes[1].custom = &cp
	host_damage(h)
	cancels := r.fake.cancels
	a, idx := rig_draw(r, 1, 2)
	if !testing.expect_value(t, a, Attempt.Go) {return}
	testing.expect_value(t, host_complete(h, idx, h.lc.slots[idx].inc, false), Complete_Result.Done)
	testing.expect(t, r.fake.cancels > cancels)
	testing.expect(t, !h.sched.has)
	testing.expect(t, h.failed)
}

// ---- focus ---------------------------------------------------------------------------------------

@(test)
focus_changes_repaint_and_blur_is_delivered_once :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	p := &r.probes[0]
	demand := h.lc.demand
	displays := r.fake.displays
	host_focus(h, false, 10)
	testing.expect(t, h.lc.demand > demand) // the border and caret repaint
	testing.expect_value(t, r.fake.displays, displays + 1)
	testing.expect_value(t, blur_count(p), 1)
	// A second loss is a no-op: no second deactivate, no second blur, no new damage.
	demand = h.lc.demand
	focus_calls := h.cnt.focus_calls
	host_focus(h, false, 11)
	testing.expect_value(t, h.lc.demand, demand)
	testing.expect_value(t, h.cnt.focus_calls, focus_calls)
	testing.expect_value(t, blur_count(p), 1)
	host_focus(h, true, 12)
	testing.expect(t, h.lc.demand > demand) // regaining focus repaints too
	testing.expect(t, h.fchild_has)
}

blur_count :: proc(p: ^Probe) -> int {
	n := 0
	for l in p.logs {
		if l.kind == .Focus && !l.active {
			n += 1
		}
	}
	return n
}

@(test)
blur_drops_and_counts_a_pending_replay :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	h.replay_has = true
	dropped := h.cnt.replays_dropped
	host_focus(h, false, 10)
	testing.expect(t, !h.replay_has)
	testing.expect_value(t, h.cnt.replays_dropped, dropped + 1)
}

@(test)
nested_blur_then_gain_is_not_lost :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	p := &r.probes[0]
	h.busy = true
	host_focus(h, false, 10)
	host_focus(h, true, 11)
	testing.expect(t, h.pend_blur && h.pend_gain)
	host_leave(h, 12)
	testing.expect(t, h.active) // the later request wins ...
	testing.expect_value(t, blur_count(p), 1) // ... but the blur still happened
	testing.expect(t, h.fchild_has)
}

@(test)
nested_trailing_blur_wins_from_active :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	p := &r.probes[0]
	h.busy = true
	host_focus(h, false, 10)
	host_focus(h, true, 11)
	host_focus(h, false, 12) // blur -> gain -> blur: the last request is a blur
	testing.expect(t, h.pend_blur && !h.pend_gain)
	host_leave(h, 13)
	testing.expect(t, !h.active)
	testing.expect(t, !h.fchild_has)
	testing.expect_value(t, blur_count(p), 1)
}

@(test)
nested_trailing_blur_wins_from_inactive :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	host_focus(h, false, 5)
	testing.expect(t, !h.active)
	h.busy = true
	host_focus(h, true, 10)
	testing.expect(t, h.pend_gain)
	host_focus(h, false, 11) // gain -> blur while inactive
	testing.expect(t, !h.pend_gain)
	host_leave(h, 12)
	testing.expect(t, !h.active)
	testing.expect(t, !h.fchild_has)
}

@(test)
enqueued_action_runs_on_leave :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	h.busy = true
	testing.expect(t, host_enqueue_action(h, .Toggle_Overview))
	testing.expect_value(t, h.npend_actions, 1)
	before, _ := ctl.snapshot(&h.ctl)
	testing.expect(t, before.mode.kind != .Overview)
	host_leave(h, 30)
	testing.expect_value(t, h.npend_actions, 0)
	after, _ := ctl.snapshot(&h.ctl)
	testing.expect(t, after.mode.kind == .Overview)
}

@(test)
nested_gain_blur_gain_ends_active ::proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	h.busy = true
	host_focus(h, false, 10)
	host_focus(h, true, 11)
	host_focus(h, false, 12)
	host_focus(h, true, 13)
	host_leave(h, 14)
	testing.expect(t, h.active)
	testing.expect(t, h.fchild_has)
}

@(test)
unmounted_focus_is_retained_but_suppressed_and_restored ::proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	p := &r.probes[0]
	ri := find_rec(h, r.ids[0])
	testing.expect(t, ri >= 0 && h.fchild_has)
	h.recs[ri].tier = .Offscreen // the pane scrolled out of the mounted range
	host_reconcile_focus(h)
	testing.expect(t, !h.fchild_has) // blurred, no effective focus
	testing.expect_value(t, blur_count(p), 1)
	snap, _ := ctl.snapshot(&h.ctl)
	testing.expect(t, snap.has_focus_pane && snap.focus_pane == r.ids[0]) // logical focus kept
	before := probe_count(p, .Event)
	_ = host_key(h, Key_In{code = 0, text = "a"}, 20)
	testing.expect_value(t, probe_count(p, .Event), before) // input suppressed
	h.recs[ri].tier = .Active // remounted
	host_reconcile_focus(h)
	testing.expect(t, h.fchild_has && h.fchild == r.ids[0])
	testing.expect(t, h.recs[ri].focused)
}

// ---- pointer routing ----------------------------------------------------------------------------

@(test)
other_button_down_does_not_cancel_or_retarget_a_held_child_sequence :: proc(t: ^testing.T) {
	r := rig_ready(t, 4)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	target := &r.probes[1]
	target.reply = Reply {
		handled = true,
		capture = .Acquire,
	}
	_ = host_pointer(h, Pointer_In{phase = .Down, button = .Left, pos = {400, 100}, click_count = 1, token = 1}, 5)
	testing.expect(t, h.child_cap.active)
	testing.expect_value(t, pointer_count(target), 1)
	// A middle press (no default trigger) is unconsumed: it neither cancels nor reaches the child.
	_ = host_pointer(h, Pointer_In{phase = .Down, button = .Middle, pos = {420, 110}, click_count = 1, token = 2}, 6)
	testing.expect(t, h.child_cap.active)
	testing.expect_value(t, h.child_cap.button, ctl.Button.Left)
	testing.expect_value(t, cancel_count(target), 0)
	testing.expect_value(t, pointer_count(target), 1)
	_ = host_pointer(h, Pointer_In{phase = .Up, button = .Left, pos = {420, 110}}, 7)
	testing.expect_value(t, pointer_count(target), 2)
	testing.expect(t, !h.child_cap.active)
}

@(test)
stale_geometry_reaches_the_controller_as_an_in_strip_press :: proc(t: ^testing.T) {
	r := rig_ready(t, 4)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	target := &r.probes[1]
	target.reply = Reply {
		handled = true,
		capture = .Acquire,
	}
	h.hits_ok = false // geometry went stale: no child dispatch is possible
	_ = host_pointer(h, Pointer_In{phase = .Down, button = .Left, pos = {400, 100}, click_count = 1, token = 1}, 5)
	testing.expect_value(t, pointer_count(target), 0)
	testing.expect(t, !h.child_cap.active)
	testing.expect_value(t, h.cnt.stale, 1) // the controller reported .Stale for the in-strip press
}

// ---- counter exhaustion -------------------------------------------------------------------------

@(test)
exhausted_counters_fail_atomically_and_never_wrap :: proc(t: ^testing.T) {
	// gen exhausted: nothing moves, the host fails.
	lc: Lifecycle
	testing.expect(t, lc_open(&lc, 1))
	lc.gen = max(u64)
	dsc, demand := lc.dsc, lc.demand
	testing.expect(t, !lc_changed(&lc, true, true))
	testing.expect_value(t, lc.gen, max(u64))
	testing.expect_value(t, lc.dsc, dsc)
	testing.expect_value(t, lc.demand, demand)
	testing.expect(t, lc.failed && lc.phase == .Stopping)

	// dsc exhausted while gen has room: gen is not advanced either.
	lc2: Lifecycle
	testing.expect(t, lc_open(&lc2, 2))
	lc2.dsc = max(u64)
	gen2, demand2 := lc2.gen, lc2.demand
	testing.expect(t, !lc_changed(&lc2, true, true))
	testing.expect_value(t, lc2.gen, gen2)
	testing.expect_value(t, lc2.demand, demand2)
	testing.expect(t, lc2.failed)

	// demand exhausted: gen and dsc stay put.
	lc3: Lifecycle
	testing.expect(t, lc_open(&lc3, 3))
	lc3.demand = max(u64)
	gen3, dsc3 := lc3.gen, lc3.dsc
	testing.expect(t, !lc_changed(&lc3, true, true))
	testing.expect_value(t, lc3.gen, gen3)
	testing.expect_value(t, lc3.dsc, dsc3)
	testing.expect(t, lc3.failed)

	// resize: demand exhausted leaves dsc untouched.
	lc4: Lifecycle
	testing.expect(t, lc_open(&lc4, 4))
	lc4.demand = max(u64)
	dsc4 := lc4.dsc
	testing.expect(t, !lc_resize(&lc4, true))
	testing.expect_value(t, lc4.dsc, dsc4)
	testing.expect(t, lc4.failed)

	// created exhausted: the encode is refused and the slot stays reserved.
	lc5: Lifecycle
	testing.expect(t, lc_open(&lc5, 5))
	d, idx := lc_begin_draw(&lc5, 1, true)
	testing.expect_value(t, d, Draw_Decision.Go)
	lc_prepared(&lc5, true)
	lc5.created = max(u64)
	lc5.released = max(u64)
	testing.expect(t, !lc_encoded(&lc5, idx, true))
	testing.expect_value(t, lc5.slots[idx].state, Slot_State.Reserved)
	testing.expect_value(t, lc5.created, max(u64))
	// Without an obligation the same slot still encodes.
	testing.expect(t, lc_encoded(&lc5, idx, false))

	// wakes exhausted: the tick fails the host instead of wrapping.
	lc6: Lifecycle
	testing.expect(t, lc_open(&lc6, 6))
	lc6.deferred = true
	lc6.wakes = max(u64)
	testing.expect(t, !lc_tick(&lc6))
	testing.expect_value(t, lc6.wakes, max(u64))
	testing.expect(t, lc6.failed)
}

// ---- glide and wheel ownership ------------------------------------------------------------------

@(test)
blur_during_pending_wheel_cancels_the_wake_and_keeps_one_settlement :: proc(t: ^testing.T) {
	r := rig_ready(t, 5)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	_ = host_wheel(h, Wheel_In{pos = {10, 100}, dx = -100, precise = true}, 100)
	testing.expect(t, h.sched.has) // a settlement deadline is pending
	timers := h.cnt.timer_services
	host_focus(h, false, 120) // deactivate settles it now
	testing.expect(t, !h.sched.has)
	host_timer(h, 400) // a stale wake has no effect
	testing.expect_value(t, h.cnt.timer_services, timers)
}

@(test)
custom_retirement_observes_exact_attempt_across_sequence_reuse :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {return}
	defer rig_free(r)
	h := &r.host
	cp: Custom_Probe
	r.probes[1].custom = &cp
	previous: u64
	for outcome, step in ([3]Retirement{.Discard, .Success, .Failure}) {
		host_damage(h)
		seq := u32(2 if step < 2 else 3)
		a, i := rig_draw(r, u64(step+1), seq)
		if !testing.expect_value(t,a,Attempt.Go) {return}
		cp.slot = &h.slots[i]
		inc := h.lc.slots[i].inc
		testing.expect(t,inc > previous)
		if step == 0 {
			host_reconcile(h,1)
		} else {
			testing.expect_value(t,host_complete(h,i,previous,true),Complete_Result.Ignored)
			testing.expect_value(t,cp.retired,step)
			if step == 2 {host_reconcile(h,seq)}
			testing.expect_value(t,host_complete(h,i,inc,outcome == .Success),Complete_Result.Done)
		}
		testing.expect_value(t,cp.retired,step+1)
		testing.expect_value(t,cp.outcome,outcome)
		testing.expect_value(t,cp.inc,inc)
		testing.expect_value(t,cp.seq,seq)
		testing.expect_value(t,cp.slot.retiring,Retirement.Pending)
		testing.expect_value(t,cp.slot.inc,u64(0))
		previous = inc
	}
}
