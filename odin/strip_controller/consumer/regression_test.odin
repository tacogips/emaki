package strip_controller_consumer

// Round-2 regression tests (review.md findings 1-7). Each test drives only the
// public API through the headless host and fails against the Round-1 behavior
// it names.

import "core:math"
import "core:testing"
import ctl ".."
import strip "../../strip"
import gest "../../strip_gesture"

// start_pan presses Right over the first visible pane and drags 120 px right
// in six 5 ms steps (a fast flick that leaves release velocity).
start_pan :: proc(h: ^Host) -> (pos: gest.Pos, x: f32) {
	pos, _, _ = visible_center(h)
	down(h, .Right, pos)
	x = pos.x
	for _ in 0 ..< 6 {
		h.now += 5
		x += 20
		move(h, gest.Pos{x, pos.y})
	}
	return
}

// ---------------------------------------------------------------------------
// Finding 1: the glide has its own clock; layout time keeps running.

@(test)
test_r2_glide_neither_freezes_nor_discards_layout_transition_time :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	cycled := absorb(&h, ctl.action(&h.c, .Cycle_Column_Width))
	testing.expect(t, cycled.consumed)
	start := tick(&h, 0)
	testing.expect(t, len(start.layout.transitions) > 0, "a width change starts a transition")
	e0 := start.layout.elapsed_ms

	h.now += 10
	pos, x := start_pan(&h)
	h.now += 1
	released := up(&h, .Right, gest.Pos{x, pos.y})
	testing.expect(t, released.consumed)
	_, gliding := ctl.glide_state(&h.c)
	testing.expect(t, gliding, "the flick leaves a glide")

	// 10 + 30 + 1 ms of pan, then 16 ms: the layout clock saw all of them.
	first := tick(&h, 16)
	testing.expect_value(t, first.status, ctl.Status.Ok)
	testing.expect(t, len(first.layout.transitions) > 0)
	testing.expectf(t, abs(first.layout.elapsed_ms - (e0 + 57)) < 1.0, "elapsed %v, want %v", first.layout.elapsed_ms, e0 + 57)
	// And it keeps advancing with wall time while the glide runs.
	if _, still := ctl.glide_state(&h.c); still {
		second := tick(&h, 16)
		testing.expectf(t, abs(second.layout.elapsed_ms - (e0 + 73)) < 1.0, "elapsed %v, want %v", second.layout.elapsed_ms, e0 + 73)
	}
	testing.expect(t, settle(&h))
}

// ---------------------------------------------------------------------------
// Finding 2: a header drag's click suppression never outlives its press.

@(test)
test_r2_overview_reorder_release_before_frame_does_not_swallow_a_normal_click :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	testing.expect(t, absorb(&h, ctl.key(&h.c, ctl.Chord{.O, {platform = true}}, true)).consumed)
	testing.expect(t, settle(&h))
	pos, ok := header_center(&h, 1)
	testing.expect(t, ok)
	testing.expect(t, down(&h, .Left, pos).consumed)
	h.now += 5
	move(&h, gest.Pos{pos.x + 140, pos.y}) // swaps columns 1 and 2: hits are now dirty
	// Release before any frame: the hit rectangles are stale, no click happens.
	h.now += 5
	released := up(&h, .Left, pos)
	testing.expect_value(t, released.status, ctl.Status.Ok)
	snap, _ := ctl.snapshot(&h.c)
	testing.expect_value(t, snap.mode.kind, strip.Mode_Kind.Overview)

	// Back to Normal, then an ordinary header click must focus its column.
	testing.expect(t, absorb(&h, ctl.key(&h.c, ctl.Chord{.O, {platform = true}}, true)).consumed)
	testing.expect(t, settle(&h))
	snap, _ = ctl.snapshot(&h.c)
	testing.expect_value(t, snap.mode.kind, strip.Mode_Kind.Normal)
	target := u64(max(u64))
	for col in 0 ..< snap.columns {
		if col != snap.focus_column {
			if _, vis := header_center(&h, col); vis {
				target = col
				break
			}
		}
	}
	testing.expect(t, target != max(u64), "a second header is visible")
	hp, _ := header_center(&h, target)
	testing.expect(t, down(&h, .Left, hp).consumed)
	h.now += 5
	click := up(&h, .Left, hp)
	testing.expect_value(t, click.status, ctl.Status.Ok)
	snap, _ = ctl.snapshot(&h.c)
	testing.expect_value(t, snap.focus_column, target)
}

@(test)
test_r2_lost_button_and_deactivate_clear_click_suppression :: proc(t: ^testing.T) {
	for blur in ([2]bool{false, true}) {
		h: Host
		defer host_close(&h)
		testing.expect(t, standard_setup(&h, 4))
		testing.expect(t, absorb(&h, ctl.key(&h.c, ctl.Chord{.O, {platform = true}}, true)).consumed)
		testing.expect(t, settle(&h))
		pos, _ := header_center(&h, 1)
		testing.expect(t, down(&h, .Left, pos).consumed)
		h.now += 5
		move(&h, gest.Pos{pos.x + 140, pos.y})
		h.now += 5
		lost: ctl.Result
		if blur {
			lost = absorb(&h, ctl.deactivate(&h.c, h.now))
		} else {
			lost = absorb(&h, ctl.pointer_move(&h.c, ctl.Pointer{button = .Left, pos = pos, time_ms = h.now, generation = h.gen}))
		}
		testing.expect_value(t, lost.status, ctl.Status.Ok)
		testing.expect_value(t, lost.capture, ctl.Capture.Release)
		testing.expect(t, !h.captured)
		testing.expect(t, settle(&h))
		hc, ok := header_center(&h, 2)
		testing.expect(t, ok)
		testing.expect(t, down(&h, .Left, hc).consumed)
		exit := up(&h, .Left, hc)
		testing.expect_value(t, exit.status, ctl.Status.Ok)
		snap, _ := ctl.snapshot(&h.c)
		testing.expect_value(t, snap.mode.kind, strip.Mode_Kind.Normal) // not swallowed
	}
}

// ---------------------------------------------------------------------------
// Finding 3: malformed tags fail before any gesture is disturbed.

@(test)
test_r2_invalid_tags_leave_pan_glide_and_wheel_untouched :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))

	// A pending wheel burst survives every refused request.
	started := wheel(&h, 300, 0)
	testing.expect(t, started.has_deadline)
	bad := absorb(&h, ctl.action(&h.c, ctl.Command_Action(99)))
	testing.expect_value(t, bad.status, ctl.Status.Invalid_Input)
	testing.expect(t, !bad.consumed && bad.count == 0)
	testing.expect(t, bad.has_deadline && bad.token == started.token && bad.deadline_ms == started.deadline_ms)
	badc := absorb(&h, ctl.command(&h.c, strip.cmd_set_center_mode(strip.Center_Mode(9))))
	testing.expect_value(t, badc.status, ctl.Status.Invalid_Input)
	testing.expect(t, badc.has_deadline && badc.token == started.token)
	badw := absorb(&h, ctl.add_pane(&h.c, .Custom, "x", strip.Width_Spec{kind = strip.Width_Kind(7)}))
	testing.expect_value(t, badw.status, ctl.Status.Invalid_Input)
	testing.expect(t, badw.has_deadline && badw.token == started.token)
	testing.expect_value(t, ctl.pane_count(&h.c), 4)
	h.now = started.deadline_ms
	fired := absorb(&h, ctl.timer(&h.c, started.token, h.now))
	testing.expect(t, fired.consumed, "the burst still settles once")
	testing.expect(t, settle(&h))

	// An active pan is not interrupted.
	pos, x := start_pan(&h)
	testing.expect_value(t, ctl.pan_phase(&h.c), gest.Phase.Panning)
	testing.expect_value(t, ctl.action(&h.c, ctl.Command_Action(200)).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.command(&h.c, strip.cmd_set_center_mode(strip.Center_Mode(9))).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.add_pane(&h.c, .Custom, "x", strip.Width_Spec{kind = strip.Width_Kind(7)}).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.pan_phase(&h.c), gest.Phase.Panning)

	// Nor is a glide.
	h.now += 1
	testing.expect(t, up(&h, .Right, gest.Pos{x, pos.y}).consumed)
	_, gliding := ctl.glide_state(&h.c)
	testing.expect(t, gliding)
	testing.expect_value(t, ctl.action(&h.c, ctl.Command_Action(200)).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.command(&h.c, strip.cmd_set_center_mode(strip.Center_Mode(9))).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.add_pane(&h.c, .Custom, "x", strip.Width_Spec{kind = strip.Width_Kind(7)}).status, ctl.Status.Invalid_Input)
	_, still := ctl.glide_state(&h.c)
	testing.expect(t, still, "the glide survived")
	testing.expect_value(t, ctl.pane_count(&h.c), 4)
	// No ID was consumed by the refusals.
	next := add(&h, "n")
	testing.expect_value(t, next.id, 4)
	testing.expect(t, settle(&h))
	check_registry(t, &h)

	// A valid action still works, and an invalid one on a dead slot is a state error.
	testing.expect(t, ctl.action(&h.c, .Focus_Left).consumed)
	dead: ctl.Controller
	testing.expect_value(t, ctl.action(&dead, ctl.Command_Action(99)).status, ctl.Status.Invalid_State)
}

// ---------------------------------------------------------------------------
// Finding 4: stale input does not advance the clock or start chrome drags.

@(test)
test_r2_stale_down_does_not_advance_the_clock :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	pos, _, _ := visible_center(&h)
	p := pointer(&h, .Left, pos)
	p.generation = h.gen + 1 // the host tested against a frame we never published
	p.time_ms = h.now + 5000
	stale := ctl.pointer_down(&h.c, p)
	testing.expect_value(t, stale.status, ctl.Status.Stale)
	testing.expect(t, !stale.consumed)
	// Earlier than the stale event but not earlier than the controller clock.
	ok := ctl.wheel(&h.c, ctl.Wheel_Event{dx = 50, time_ms = h.now + 1})
	testing.expect_value(t, ok.status, ctl.Status.Ok)
	testing.expect(t, ok.consumed)
}

@(test)
test_r2_down_that_dirties_hits_cannot_start_a_chrome_drag :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	pos, x := start_pan(&h)
	h.now += 1
	testing.expect(t, up(&h, .Right, gest.Pos{x, pos.y}).consumed)
	_, gliding := ctl.glide_state(&h.c)
	testing.expect(t, gliding)
	// Publish the moved geometry first. An already-stale press would be
	// rejected before observe_down and could never exercise this branch.
	frame := tick(&h, 1)
	testing.expect_value(t, frame.status, ctl.Status.Ok)
	hp, ok := header_center(&h, 2)
	if !testing.expect(t, ok) {
		return
	}
	h.now += 1
	// The stop commits, but the old chrome geometry cannot start a drag.
	r := down(&h, .Left, hp)
	testing.expect(t, ctl.pan_phase(&h.c) != .Gliding)
	testing.expect_value(t, r.status, ctl.Status.Ok)
	testing.expect(t, !r.consumed && !h.captured)
	testing.expect_value(t, r.capture, ctl.Capture.None)
	after, _ := ctl.snapshot(&h.c)
	h.now += 5
	up(&h, .Left, hp)
	release, _ := ctl.snapshot(&h.c)
	testing.expect_value(t, release.focus_column, after.focus_column)
	testing.expect(t, settle(&h))
	check_registry(t, &h)
}

// ---------------------------------------------------------------------------
// Finding 5: chrome presses hold balanced capture and die with the geometry.

@(test)
test_r2_divider_drag_acquires_and_releases_capture_once :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	_, _, mid := build_stack(t, &h)
	pressed := down(&h, .Left, mid)
	testing.expect(t, pressed.consumed)
	testing.expect_value(t, pressed.capture, ctl.Capture.Acquire)
	testing.expect(t, h.captured)
	h.now += 5
	moved := move(&h, gest.Pos{mid.x, mid.y + 20})
	testing.expect_value(t, moved.capture, ctl.Capture.None) // no duplicate Acquire or Release
	h.now += 5
	released := up(&h, .Left, gest.Pos{-5000, -5000}) // outside the window
	testing.expect_value(t, released.capture, ctl.Capture.Release)
	testing.expect(t, !h.captured)
	h.now += 5
	again := up(&h, .Left, mid)
	testing.expect_value(t, again.capture, ctl.Capture.None)
}

@(test)
test_r2_header_press_holds_capture_until_left_up_even_outside :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	snap, _ := ctl.snapshot(&h.c)
	hp: gest.Pos
	found := false
	for col in 0 ..< snap.columns {
		if p, vis := header_center(&h, col); vis {
			hp, found = p, true
			break
		}
	}
	testing.expect(t, found)
	pressed := down(&h, .Left, hp)
	testing.expect_value(t, pressed.capture, ctl.Capture.Acquire)
	testing.expect(t, h.captured)
	h.now += 5
	released := up(&h, .Left, gest.Pos{-5000, -5000})
	testing.expect_value(t, released.capture, ctl.Capture.Release)
	testing.expect(t, !h.captured)
	testing.expect(t, ctl.capture_active(&h.c) == false)
}

@(test)
test_r2_geometry_change_ends_divider_drag_and_releases_capture :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	above, below, mid := build_stack(t, &h)
	testing.expect_value(t, down(&h, .Left, mid).capture, ctl.Capture.Acquire)
	a0, _ := ctl.entry_info(&h.c, above)
	// A height-only change keeps the width but moves every rectangle.
	m := absorb(&h, ctl.measure(&h.c, gest.Pos{10, 20}, 1200, 480, nil))
	testing.expect_value(t, m.status, ctl.Status.Ok)
	testing.expect_value(t, m.capture, ctl.Capture.Release)
	testing.expect(t, !h.captured)
	h.now += 5
	move(&h, gest.Pos{mid.x, mid.y + 40})
	a1, _ := ctl.entry_info(&h.c, above)
	b1, _ := ctl.entry_info(&h.c, below)
	testing.expect_value(t, a1.weight, a0.weight)
	testing.expect(t, abs(a1.weight + b1.weight - 2) < 1e-9)
}

@(test)
test_r2_closing_the_dragged_pane_releases_capture :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	above, _, mid := build_stack(t, &h)
	testing.expect_value(t, down(&h, .Left, mid).capture, ctl.Capture.Acquire)
	closed := absorb(&h, ctl.close_pane(&h.c, above))
	testing.expect_value(t, closed.status, ctl.Status.Ok)
	testing.expect_value(t, closed.capture, ctl.Capture.Release)
	testing.expect(t, !h.captured)
}

// ---------------------------------------------------------------------------
// Finding 6: numeric boundaries.

@(test)
test_r2_measure_accepts_the_largest_finite_f32_and_rejects_negative_clips :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 2))
	huge := gest.Rect{math.F32_MAX, math.F32_MAX, 10, 10}
	testing.expect_value(t, ctl.measure(&h.c, gest.Pos{10, 20}, 1200, 524, huge).status, ctl.Status.Ok)
	testing.expect_value(t, ctl.measure(&h.c, gest.Pos{10, 20}, 1200, 524, nil).status, ctl.Status.Ok)
	testing.expect_value(t, ctl.measure(&h.c, gest.Pos{10, 20}, 1200, 524, gest.Rect{0, 0, -1, 10}).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.measure(&h.c, gest.Pos{10, 20}, 1200, 524, gest.Rect{0, 0, 10, -1}).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.measure(&h.c, gest.Pos{math.F32_MAX, 20}, 1200, 524, nil).status, ctl.Status.Ok)
	testing.expect_value(t, ctl.measure(&h.c, gest.Pos{10, 20}, 1200, 524, nil).status, ctl.Status.Ok)
	testing.expect(t, settle(&h))
}

@(test)
test_r2_unrelated_vertical_scroll_does_not_flush_a_pending_burst :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	started := wheel(&h, 300, 0)
	testing.expect(t, started.has_deadline)
	h.now += 10
	vertical := ctl.wheel(&h.c, ctl.Wheel_Event{dy = 20, ended = true, time_ms = h.now})
	testing.expect_value(t, vertical.status, ctl.Status.Ok)
	testing.expect(t, !vertical.consumed, "an unrelated vertical scroll passes")
	testing.expect(t, vertical.has_deadline && vertical.token == started.token, "the burst is still pending")
	// A terminal zero-axis event does flush, exactly once.
	h.now += 10
	flush := absorb(&h, ctl.wheel(&h.c, ctl.Wheel_Event{ended = true, time_ms = h.now}))
	testing.expect(t, flush.consumed)
	testing.expect(t, !flush.has_deadline)
	again := ctl.wheel(&h.c, ctl.Wheel_Event{ended = true, time_ms = h.now})
	testing.expect(t, !again.consumed)
	testing.expect_value(t, ctl.timer(&h.c, started.token, h.now + 500).status, ctl.Status.Stale)
}

@(test)
test_r2_second_button_cancelling_a_pan_keeps_the_owed_release :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	pos, _, _ := visible_center(&h)
	testing.expect(t, down(&h, .Right, pos).consumed)
	testing.expect(t, h.captured)
	h.now += 5
	down(&h, .Middle, pos) // another button cancels the pending pan
	testing.expect(t, ctl.pan_phase(&h.c) != .Pending)
	h.now += 5
	released := up(&h, .Right, pos)
	testing.expect(t, released.consumed, "the right release is still owned")
	testing.expect(t, !released.has_replay, "a cancelled press never replays")
	up(&h, .Middle, pos)
	testing.expect(t, !h.captured || released.capture == .Release)
}

// ---------------------------------------------------------------------------
// Finding 7: observers replace field access.

@(test)
test_r2_observers_report_identity_phase_and_owed_release :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 3))
	testing.expect(t, ctl.instance_id(&h.c) != 0)
	testing.expect_value(t, ctl.pan_phase(&h.c), gest.Phase.Idle)
	testing.expect(t, !ctl.release_owed(&h.c))
	pos, _, _ := visible_center(&h)
	down(&h, .Right, pos)
	testing.expect_value(t, ctl.pan_phase(&h.c), gest.Phase.Pending)
	testing.expect(t, ctl.release_owed(&h.c))
	testing.expect(t, ctl.capture_active(&h.c))
	up(&h, .Right, pos)
	testing.expect(t, !ctl.release_owed(&h.c))
	testing.expect(t, !ctl.capture_active(&h.c))
	dead: ctl.Controller
	testing.expect_value(t, ctl.instance_id(&dead), 0)
	testing.expect_value(t, ctl.pan_phase(&dead), gest.Phase.Idle)
	testing.expect_value(t, ctl.skip_ids(&dead, 5), ctl.Status.Invalid_State)
	_, ok := ctl.pane_location(&dead, 0)
	testing.expect(t, !ok)
}

@(test)
width_round_trip :: proc(t: ^testing.T) {
	cfg := ctl.default_config()
	cfg.gap = 0
	for columns in ([2]int{3, 8}) {
		h: Host
		defer host_close(&h)
		if !testing.expect(t, standard_setup(&h, columns, cfg)) {return}
		for _ in 1 ..< columns {
			testing.expect(t, absorb(&h, ctl.action(&h.c, .Focus_Right)).consumed)
		}
		for viewport in ([2]u64{1728, 1200}) {
			result := absorb(&h, ctl.measure(&h.c, {10, 20}, viewport, 524, nil))
			testing.expect_value(t, result.status, ctl.Status.Ok)
			snap, _ := ctl.snapshot(&h.c)
			testing.expect_value(t, snap.focus_column, u64(columns - 1))
			testing.expect_value(t, snap.camera_x, u64(columns - 2) * (viewport / 2))
		}
		for _ in 1 ..< columns {
			testing.expect(t, absorb(&h, ctl.action(&h.c, .Focus_Left)).consumed)
		}
		for viewport in ([2]u64{1728, 1200}) {
			testing.expect_value(t, absorb(&h, ctl.measure(&h.c, {10, 20}, viewport, 524, nil)).status, ctl.Status.Ok)
			snap, _ := ctl.snapshot(&h.c)
			testing.expect_value(t, snap.focus_column, 0)
			testing.expect_value(t, snap.camera_x, 0)
		}
	}
}
