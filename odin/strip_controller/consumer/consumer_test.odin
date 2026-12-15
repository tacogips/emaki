package strip_controller_consumer

// External-consumer tests: everything goes through the public API with a fake
// clock, an event sink and a frame reader.

import "base:runtime"
import "core:mem"
import "core:math"
import "core:testing"
import ctl ".."
import strip "../../strip"
import layout "../../strip_layout"
import gest "../../strip_gesture"

// ---------------------------------------------------------------------------
// Failing allocator for allocation-failure sweeps.

Fail_Alloc :: struct {
	inner:   runtime.Allocator,
	fail_at: int,
	count:   int,
}

fail_alloc_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	f := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.count == f.fail_at {
			f.count += 1
			return nil, .Out_Of_Memory
		}
		f.count += 1
	}
	return f.inner.procedure(f.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

// ---------------------------------------------------------------------------
// Registry

@(test)
test_registry_ids_titles_and_stale_reopen :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 0))
	r0 := add(&h, "Alpha")
	r1 := add(&h, "beta")
	r2 := add(&h, "BETA")
	testing.expect_value(t, r0.id, 0)
	testing.expect_value(t, r1.id, 1)
	testing.expect_value(t, r2.id, 2)
	testing.expect_value(t, ctl.pane_count(&h.c), 3)
	info, ok := ctl.entry_info(&h.c, 1)
	testing.expect(t, ok)
	testing.expect_value(t, info.title, "beta")
	testing.expect_value(t, info.weight, 1.0)
	testing.expect_value(t, info.kind, ctl.Pane_Kind.Custom)
	// First title match in strip order, ASCII case folding.
	col, found := ctl.column_of_title(&h.c, "BETA")
	testing.expect(t, found)
	testing.expect_value(t, col, 1)
	_, missing := ctl.column_of_title(&h.c, "gamma")
	testing.expect(t, !missing)

	// Close through the Pane_Removed path; metadata disappears, IDs never reuse.
	clear(&h.events)
	rc := absorb(&h, ctl.close_pane(&h.c, 1))
	testing.expect_value(t, rc.status, ctl.Status.Ok)
	testing.expect(t, has_event(&h, .Pane_Removed))
	_, still := ctl.entry_info(&h.c, 1)
	testing.expect(t, !still)
	testing.expect_value(t, ctl.pane_count(&h.c), 2)
	r3 := add(&h, "delta")
	testing.expect_value(t, r3.id, 3)
	// A stale ID cannot be reopened and bypass registration.
	ro := ctl.open_pane(&h.c, 1)
	testing.expect_value(t, ro.status, ctl.Status.Invalid_Input)
	// Bijection with the reducer order.
	ids: [8]ctl.Pane_Id
	n, st := ctl.pane_ids(&h.c, ids[:])
	testing.expect_value(t, st, ctl.Status.Ok)
	testing.expect_value(t, n, 3)
	for i in 0 ..< n {
		_, live := ctl.entry_info(&h.c, ids[i])
		testing.expect(t, live)
	}
}

@(test)
test_open_existing_activates_without_replacing :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 3))
	r := absorb(&h, ctl.open_pane(&h.c, 0))
	testing.expect_value(t, r.status, ctl.Status.Ok)
	snap, _ := ctl.snapshot(&h.c)
	testing.expect_value(t, snap.focus_pane, 0)
	testing.expect_value(t, ctl.pane_count(&h.c), 3)
	info, _ := ctl.entry_info(&h.c, 0)
	testing.expect_value(t, info.title, "p0")
}

// ---------------------------------------------------------------------------
// Capacity and lifetime

@(test)
test_id_exhaustion_after_the_last_representable_id :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 0))
	testing.expect_value(t, ctl.skip_ids(&h.c, max(u64) - 1), ctl.Status.Ok) // fast forward the issuer
	r1 := add(&h, "a")
	testing.expect_value(t, r1.status, ctl.Status.Ok)
	testing.expect_value(t, r1.id, max(u64) - 1)
	r2 := add(&h, "b")
	testing.expect_value(t, r2.status, ctl.Status.Ok)
	testing.expect_value(t, r2.id, max(u64)) // ID zero and max(u64) are both valid
	r3 := add(&h, "c")
	testing.expect_value(t, r3.status, ctl.Status.Exhausted_Ids)
	testing.expect_value(t, ctl.pane_count(&h.c), 2)
	// Closing a pane never recycles its ID.
	ctl.close_pane(&h.c, max(u64))
	testing.expect_value(t, add(&h, "d").status, ctl.Status.Exhausted_Ids)
}

@(test)
test_capacity_limits_and_next_id :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	lim := ctl.Limits{columns = 2, panes = 2, stack = 2, title_bytes = 4, triggers = 2}
	testing.expect_value(t, host_open(&h, lim, ctl.default_config()), ctl.Status.Ok)
	testing.expect_value(t, add(&h, "ab").status, ctl.Status.Ok)
	testing.expect_value(t, add(&h, "cd").status, ctl.Status.Ok)
	// Pane limit, and the failed add consumed no ID.
	r := add(&h, "")
	testing.expect_value(t, r.status, ctl.Status.Insufficient_Capacity)
	testing.expect_value(t, ctl.pane_count(&h.c), 2)
	ctl.close_pane(&h.c, 0)
	// Title bytes: "ab" was reclaimed, so two more bytes fit and a third does not.
	testing.expect_value(t, add(&h, "xyz").status, ctl.Status.Insufficient_Capacity)
	r2 := add(&h, "ef")
	testing.expect_value(t, r2.status, ctl.Status.Ok)
	testing.expect_value(t, r2.id, 2)
}

@(test)
test_init_validation_and_zero_limits :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	// Zero limits are valid (no storage); every add is refused.
	testing.expect_value(t, host_open(&h, ctl.Limits{}, ctl.Config{min_width = 1}), ctl.Status.Ok)
	testing.expect_value(t, add(&h, "").status, ctl.Status.Insufficient_Capacity)
	testing.expect_value(t, host_open(&h, ctl.Limits{}, ctl.Config{}), ctl.Status.Invalid_State) // live reinit
	host_close(&h)
	// Default triggers need two entries.
	lim := default_limits()
	lim.triggers = 1
	testing.expect_value(t, host_open(&h, lim, ctl.default_config()), ctl.Status.Insufficient_Capacity)
	// Negative and overflowing limits.
	testing.expect_value(t, host_open(&h, ctl.Limits{columns = -1}, ctl.default_config()), ctl.Status.Invalid_Input)
	big := ctl.Limits{columns = max(int), panes = max(int), stack = max(int), title_bytes = max(int), triggers = max(int)}
	testing.expect_value(t, host_open(&h, big, ctl.default_config()), ctl.Status.Size_Overflow)
}

@(test)
test_copied_handle_and_repeated_release :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 2))
	cp := h.c // shallow copy of a live controller
	testing.expect_value(t, ctl.add_pane(&cp, .Custom, "x", strip.proportion(1, 2)).status, ctl.Status.Invalid_State)
	_, copied := ctl.frame(&cp, 1000000)
	testing.expect_value(t, copied.status, ctl.Status.Invalid_State)
	ctl.release(&cp) // only clears the copy
	testing.expect_value(t, ctl.pane_count(&h.c), 2)
	ctl.release(&h.c)
	ctl.release(&h.c)
	testing.expect_value(t, ctl.add_pane(&h.c, .Custom, "x", strip.proportion(1, 2)).status, ctl.Status.Invalid_State)
}

@(test)
test_allocation_failure_sweep_leaves_no_leaks :: proc(t: ^testing.T) {
	for fail_at in 0 ..< 70 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fa := Fail_Alloc {
			inner   = mem.tracking_allocator(&track),
			fail_at = fail_at,
		}
		a := runtime.Allocator {
			procedure = fail_alloc_proc,
			data      = &fa,
		}
		h: Host
		st := host_open(&h, default_limits(), ctl.default_config(), a)
		testing.expectf(t, st == .Ok || st == .Out_Of_Memory, "init at %d gave %v", fail_at, st)
		if st == .Ok {
			// Structural growth can fail too; the registry must stay consistent.
			for i in 0 ..< 6 {
				r := add(&h, "t")
				if r.status != .Ok {
					testing.expect_value(t, r.status, ctl.Status.Out_Of_Memory)
					testing.expect_value(t, ctl.pane_count(&h.c), i)
					break
				}
			}
		}
		host_close(&h)
		testing.expectf(t, len(track.allocation_map) == 0, "leak at fail_at %d", fail_at)
		mem.tracking_allocator_destroy(&track)
	}
}

// ---------------------------------------------------------------------------
// Keys

@(test)
test_default_chord_table :: proc(t: ^testing.T) {
	cmd := ctl.Modifiers{platform = true}
	cmd_shift := ctl.Modifiers{platform = true, shift = true}
	cases := []struct {
		key:   ctl.Key,
		mods:  ctl.Modifiers,
		want:  ctl.Command_Action,
		valid: bool,
	} {
		{.H, cmd, .Focus_Left, true},
		{.Left, cmd, .Focus_Left, true},
		{.L, cmd, .Focus_Right, true},
		{.Right, cmd, .Focus_Right, true},
		{.K, cmd, .Focus_Pane_Up, true},
		{.J, cmd, .Focus_Pane_Down, true},
		{.H, cmd_shift, .Move_Column_Left, true},
		{.L, cmd_shift, .Move_Column_Right, true},
		{.R, cmd, .Cycle_Column_Width, true},
		{.F, cmd, .Toggle_Maximize_Column, true},
		{.Comma, cmd, .Consume_Into_Column, true},
		{.Period, cmd, .Expel_From_Column, true},
		{.O, cmd, .Toggle_Overview, true},
		// Not bound: missing or extra modifiers, shifted non-move keys.
		{.H, ctl.Modifiers{}, .Focus_Left, false},
		{.H, ctl.Modifiers{platform = true, alt = true}, .Focus_Left, false},
		{.H, ctl.Modifiers{platform = true, control = true}, .Focus_Left, false},
		{.O, cmd_shift, .Focus_Left, false},
		{.Left, cmd_shift, .Focus_Left, false},
		{.Other, cmd, .Focus_Left, false},
	}
	for c in cases {
		a, ok := ctl.chord_action(ctl.Chord{c.key, c.mods})
		testing.expectf(t, ok == c.valid, "chord %v %v", c.key, c.mods)
		if ok {
			testing.expect_value(t, a, c.want)
		}
	}
	testing.expect_value(t, ctl.action_command(.Toggle_Overview).zoom, 45)
}

@(test)
test_keys_dispatch_in_context_only :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 3))
	clear(&h.events)
	// Wrong context and unbound chords pass.
	r := ctl.key(&h.c, ctl.Chord{.H, {platform = true}}, false)
	testing.expect(t, !r.consumed)
	r = ctl.key(&h.c, ctl.Chord{.H, {platform = true, alt = true}}, true)
	testing.expect(t, !r.consumed)
	testing.expect_value(t, len(h.events), 0)

	r = absorb(&h, ctl.key(&h.c, ctl.Chord{.H, {platform = true}}, true))
	testing.expect(t, r.consumed)
	snap, _ := ctl.snapshot(&h.c)
	testing.expect_value(t, snap.focus_column, 1)
	testing.expect_value(t, snap.focus_pane, 1)
	// Focus_Changed carries the new target in order.
	found := false
	for e in ctl.result_events(&r) {
		if e.kind == .Focus_Changed {
			found = true
			testing.expect_value(t, e.column, 1)
			testing.expect_value(t, e.pane, 1)
		}
	}
	testing.expect(t, found)

	// Swap right moves the focused column and reports a layout change first.
	clear(&h.events)
	r = absorb(&h, ctl.key(&h.c, ctl.Chord{.L, {platform = true, shift = true}}, true))
	testing.expect(t, r.consumed)
	testing.expect(t, r.count >= 1)
	testing.expect_value(t, r.events[0].kind, strip.Event_Kind.Layout_Changed)
	// A blocked edge is still consumed with no events.
	clear(&h.events)
	r = absorb(&h, ctl.key(&h.c, ctl.Chord{.L, {platform = true, shift = true}}, true))
	testing.expect(t, r.consumed)
	testing.expect_value(t, r.count, 0)
}

@(test)
test_raw_commands_cannot_bypass_registration :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 1))
	testing.expect_value(t, ctl.command(&h.c, strip.cmd_insert_column_after(99, strip.proportion(1, 2))).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.command(&h.c, strip.cmd_close_pane(0)).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.command(&h.c, strip.cmd_open_adjacent(99, strip.proportion(1, 2))).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.pane_count(&h.c), 1)
}

// ---------------------------------------------------------------------------
// Measurement and frames

@(test)
test_first_measure_jumps_and_idle_requests_no_redraw :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect_value(t, host_open(&h, default_limits(), ctl.default_config()), ctl.Status.Ok)
	for i in 0 ..< 4 {
		_ = i
		testing.expect_value(t, add(&h, "p").status, ctl.Status.Ok)
	}
	r := absorb(&h, ctl.measure(&h.c, gest.Pos{0, 0}, 1200, 524, nil))
	testing.expect_value(t, r.status, ctl.Status.Ok)
	f := tick(&h, 0)
	testing.expect_value(t, f.status, ctl.Status.Ok)
	snap, _ := ctl.snapshot(&h.c)
	testing.expect(t, layout.pos_equal(f.position, layout.pos_from_u64(snap.camera_x)))
	testing.expect(t, !f.animating)
	testing.expect(t, !h.redraw_next)
	// Every new pane notifies once, ascending, including Offscreen ones.
	testing.expect_value(t, len(f.layout.changes), 4)
	for i in 1 ..< len(f.layout.changes) {
		testing.expect(t, f.layout.changes[i - 1].id < f.layout.changes[i].id)
	}
	f2 := tick(&h, 16)
	testing.expect_value(t, len(f2.layout.changes), 0)
	testing.expect_value(t, f2.generation, f.generation + 1)
}

@(test)
test_measure_and_clock_validation :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 2))
	nan := math.nan_f64()
	testing.expect_value(t, ctl.measure(&h.c, gest.Pos{}, 0, 100, nil).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.measure(&h.c, gest.Pos{}, 100, nan, nil).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.measure(&h.c, gest.Pos{}, 100, -1, nil).status, ctl.Status.Invalid_Input)
	// Reversed clocks are rejected, equal times are accepted.
	_, r := ctl.frame(&h.c, h.now - 1)
	testing.expect_value(t, r.status, ctl.Status.Invalid_Input)
	f, r2 := ctl.frame(&h.c, h.now)
	testing.expect_value(t, r2.status, ctl.Status.Ok)
	testing.expect_value(t, f.status, ctl.Status.Ok)
	// A width change keeps the focused column on screen and re-targets.
	testing.expect_value(t, absorb(&h, ctl.measure(&h.c, gest.Pos{10, 20}, 800, 524, nil)).status, ctl.Status.Ok)
	snap, _ := ctl.snapshot(&h.c)
	left, right, ok := ctl.focused_bounds(&h.c)
	testing.expect(t, ok)
	testing.expect(t, left >= snap.camera_x && right <= snap.camera_x + 800)
	testing.expect(t, settle(&h))
}

// ---------------------------------------------------------------------------
// Wheel

@(test)
test_wheel_settlement_and_stale_timers :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	base := h.now
	h.now = base + 1000
	r1 := wheel(&h, -50, 0)
	testing.expect(t, r1.consumed)
	testing.expect(t, r1.has_deadline)
	testing.expect_value(t, r1.deadline_ms, h.now + 150)
	tok1 := r1.token
	// A later update replaces the sole pending token and deadline.
	h.now += 100
	r2 := wheel(&h, -50, 0)
	testing.expect(t, r2.has_deadline)
	testing.expect_value(t, r2.deadline_ms, h.now + 150)
	testing.expect(t, r2.token != tok1)
	tok2 := r2.token
	deadline := r2.deadline_ms
	// The first timer is stale.
	testing.expect_value(t, ctl.timer(&h.c, tok1, base + 1150).status, ctl.Status.Stale)
	// Early wake keeps the deadline and commits nothing.
	re := ctl.timer(&h.c, tok2, deadline - 1)
	testing.expect_value(t, re.status, ctl.Status.Ok)
	testing.expect(t, re.has_deadline)
	testing.expect_value(t, re.deadline_ms, deadline)
	// At the deadline it commits exactly once.
	rc := ctl.timer(&h.c, tok2, deadline)
	testing.expect_value(t, rc.status, ctl.Status.Ok)
	testing.expect(t, rc.consumed)
	testing.expect(t, !rc.has_deadline)
	// Repeated wake has no effect.
	testing.expect_value(t, ctl.timer(&h.c, tok2, deadline + 1000).status, ctl.Status.Stale)
}

@(test)
test_wheel_ended_commits_immediately_and_ignores_vertical :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	// Unrelated vertical scroll passes.
	r := wheel(&h, 0, 30)
	testing.expect(t, !r.consumed)
	testing.expect(t, !r.has_deadline)
	r = wheel(&h, -40, 0, true)
	testing.expect(t, r.consumed)
	testing.expect(t, !r.has_deadline)
	testing.expect_value(t, r.status, ctl.Status.Ok)
}

@(test)
test_old_instance_timer_cannot_revive :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	h.now += 1000
	r := wheel(&h, -50, 0)
	old := r.token
	ctl.release(&h.c)
	testing.expect_value(t, ctl.init(&h.c, default_limits(), ctl.default_config()), ctl.Status.Ok)
	testing.expect(t, ctl.measure(&h.c, gest.Pos{}, 1200, 524, nil).status == .Ok)
	for _ in 0 ..< 4 {
		testing.expect_value(t, ctl.add_pane(&h.c, .Custom, "q", strip.proportion(1, 2)).status, ctl.Status.Ok)
	}
	// Fresh instance, even if the serial happens to match.
	w := ctl.wheel(&h.c, ctl.Wheel_Event{dx = -50, time_ms = h.now})
	testing.expect(t, w.has_deadline)
	testing.expect(t, w.token != old)
	testing.expect_value(t, ctl.timer(&h.c, old, h.now + 10000).status, ctl.Status.Stale)
}

@(test)
test_deactivate_flushes_wheel_once :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	h.now += 1000
	r := wheel(&h, -50, 0)
	testing.expect(t, r.has_deadline)
	d := absorb(&h, ctl.deactivate(&h.c, h.now + 10))
	testing.expect_value(t, d.status, ctl.Status.Ok)
	testing.expect(t, !d.has_deadline)
	testing.expect_value(t, d.capture, ctl.Capture.None)
	testing.expect_value(t, ctl.timer(&h.c, r.token, h.now + 1000).status, ctl.Status.Stale)
}

// ---------------------------------------------------------------------------
// Overview

@(test)
test_overview_toggle_and_pinch :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	clear(&h.events)
	r := absorb(&h, ctl.key(&h.c, ctl.Chord{.O, {platform = true}}, true))
	testing.expect(t, r.consumed)
	snap, _ := ctl.snapshot(&h.c)
	testing.expect_value(t, snap.mode.kind, strip.Mode_Kind.Overview)
	testing.expect_value(t, snap.mode.zoom_pct, 45)
	testing.expect(t, has_event(&h, .Mode_Changed))
	f := tick(&h, 16)
	testing.expect_value(t, f.layout.overview, true)
	testing.expect_value(t, f.scale, 0.45)
	// Toggling back keeps the reducer focus.
	focus := snap.focus_column
	ctl.key(&h.c, ctl.Chord{.O, {platform = true}}, true)
	snap, _ = ctl.snapshot(&h.c)
	testing.expect_value(t, snap.mode.kind, strip.Mode_Kind.Normal)
	testing.expect_value(t, snap.focus_column, focus)

	// Pinch below 0.85 enters overview; above 1.15 exits.
	now := h.now + 1
	testing.expect_value(t, ctl.pinch(&h.c, .Started, -0.2, now).status, ctl.Status.Ok)
	snap, _ = ctl.snapshot(&h.c)
	testing.expect_value(t, snap.mode.kind, strip.Mode_Kind.Overview)
	testing.expect_value(t, ctl.pinch(&h.c, .Started, 0.2, now + 1).status, ctl.Status.Ok)
	snap, _ = ctl.snapshot(&h.c)
	testing.expect_value(t, snap.mode.kind, strip.Mode_Kind.Normal)
	// Invalid factors are rejected.
	testing.expect_value(t, ctl.pinch(&h.c, .Started, -1, now + 2).status, ctl.Status.Invalid_Input)
	testing.expect_value(t, ctl.pinch(&h.c, .Started, 0, now + 2).status, ctl.Status.Ok)
}

// ---------------------------------------------------------------------------
// Pan capture and replay

@(test)
test_default_triggers_and_click_replay :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	pos, id, ok := visible_center(&h)
	testing.expect(t, ok)

	// Bare Left does not claim; Other buttons never claim.
	r := down(&h, .Left, pos)
	testing.expect(t, !r.consumed)
	up(&h, .Left, pos)
	r = down(&h, .Other, pos)
	testing.expect(t, !r.consumed)
	up(&h, .Other, pos)

	// Bare Right claims and a motionless click replays a single pair.
	h.now += 5
	r = down(&h, .Right, pos)
	testing.expect(t, r.consumed)
	testing.expect_value(t, r.capture, ctl.Capture.Acquire)
	testing.expect(t, h.captured)
	h.now += 5
	r = up(&h, .Right, pos)
	testing.expect(t, r.consumed)
	testing.expect_value(t, r.capture, ctl.Capture.Release)
	testing.expect(t, r.has_replay)
	testing.expect_value(t, r.replay.target, id)
	testing.expect(t, r.replay.down.synthetic && r.replay.up.synthetic)
	testing.expect_value(t, r.replay.down.button, ctl.Button.Right)
	testing.expect(t, ctl.replay_valid(&h.c, r.replay))
	// Any later structural change invalidates the deferred pair.
	add(&h, "late")
	testing.expect(t, !ctl.replay_valid(&h.c, r.replay))
	testing.expect_value(t, len(h.replays), 1)
}

@(test)
test_alt_left_claims_and_left_down_blocks_wheel :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	pos, _, _ := visible_center(&h)
	r := down(&h, .Left, pos, gest.Pan_Modifiers{alt = true})
	testing.expect(t, r.consumed)
	up(&h, .Left, pos, )
	// Plain left down: the wheel is ignored until the button is released.
	down(&h, .Left, pos)
	w := wheel(&h, -50, 0)
	testing.expect(t, !w.consumed)
	up(&h, .Left, pos)
	w = wheel(&h, -50, 0)
	testing.expect(t, w.consumed)
}

@(test)
test_empty_trigger_list_disables_pan :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	cfg := ctl.default_config()
	cfg.default_triggers = false
	testing.expect(t, standard_setup(&h, 3, cfg))
	pos, _, _ := visible_center(&h)
	r := down(&h, .Right, pos)
	testing.expect(t, !r.consumed)
	testing.expect_value(t, r.capture, ctl.Capture.None)
}

@(test)
test_custom_middle_trigger :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	cfg := ctl.default_config()
	cfg.default_triggers = false
	trig := []gest.Pan_Trigger{{button = .Middle}}
	cfg.triggers = trig
	testing.expect(t, standard_setup(&h, 3, cfg))
	pos, _, _ := visible_center(&h)
	testing.expect(t, !down(&h, .Right, pos).consumed)
	up(&h, .Right, pos)
	testing.expect(t, down(&h, .Middle, pos).consumed)
	up(&h, .Middle, pos)
}

@(test)
test_drag_moves_camera_and_does_not_replay :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	pos, _, _ := visible_center(&h)
	before, _ := ctl.snapshot(&h.c)
	r := down(&h, .Right, pos)
	testing.expect(t, r.consumed)
	// Wrong button up leaves ownership intact.
	wr := up(&h, .Left, pos)
	testing.expect(t, !wr.consumed)
	h.now += 10
	m := move(&h, gest.Pos{pos.x + 100, pos.y})
	testing.expect(t, m.consumed)
	f := tick(&h, 1)
	testing.expect_value(t, f.status, ctl.Status.Ok)
	// Dragging right pulls the camera left of the settled position.
	testing.expect(t, layout.pos_to_f64(f.position) < f64(before.camera_x))
	h.now += 100 // long pause: no glide
	u := up(&h, .Right, gest.Pos{pos.x + 100, pos.y})
	testing.expect(t, u.consumed)
	testing.expect(t, !u.has_replay)
	testing.expect(t, !h.captured)
	testing.expect(t, settle(&h))
}

@(test)
test_glide_runs_to_one_settlement :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	pos, _, _ := visible_center(&h)
	before, _ := ctl.snapshot(&h.c)
	down(&h, .Right, pos)
	x := pos.x
	for _ in 0 ..< 6 {
		h.now += 5
		x += 20
		move(&h, gest.Pos{x, pos.y})
	}
	h.now += 1
	u := up(&h, .Right, gest.Pos{x, pos.y})
	testing.expect(t, u.consumed)
	testing.expect(t, u.redraw_next_frame) // a glide is live
	clear(&h.events)
	testing.expect(t, settle(&h))
	after, _ := ctl.snapshot(&h.c)
	testing.expect(t, after.camera_x < before.camera_x)
	// Exactly one settlement camera event after the glide ends.
	n := 0
	for e in h.events {
		if e.kind == .Camera_Target {
			n += 1
		}
	}
	testing.expect_value(t, n, 1)
	f := tick(&h, 16)
	testing.expect(t, !f.animating)
}

@(test)
test_deactivate_releases_capture_but_preserves_owned_up :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	pos, _, _ := visible_center(&h)
	// Pending.
	down(&h, .Right, pos)
	d := absorb(&h, ctl.deactivate(&h.c, h.now + 1))
	testing.expect_value(t, d.capture, ctl.Capture.Release)
	testing.expect(t, !h.captured)
	h.now += 2
	testing.expect_value(t, absorb(&h, ctl.deactivate(&h.c, h.now)).capture, ctl.Capture.None)
	owed := up(&h, .Right, pos)
	testing.expect(t, owed.consumed)
	testing.expect_value(t, owed.capture, ctl.Capture.None)
	testing.expect(t, !up(&h, .Right, pos).consumed)
	testing.expect_value(t, up(&h, .Right, pos).status, ctl.Status.Ok) // not a clock rejection
	// Panning.
	h.now += 5
	down(&h, .Right, pos)
	h.now += 5
	move(&h, gest.Pos{pos.x + 60, pos.y})
	ctl.deactivate(&h.c, h.now + 1)
	h.now += 1
	testing.expect(t, up(&h, .Right, pos).consumed)
	testing.expect(t, !up(&h, .Right, pos).consumed)
	testing.expect(t, settle(&h))
}

@(test)
test_no_button_move_recovers_held_state :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	pos, _, _ := visible_center(&h)
	down(&h, .Right, pos)
	h.now += 2
	m := move(&h, gest.Pos{pos.x + 1, pos.y}, false)
	testing.expect_value(t, m.capture, ctl.Capture.Release)
	testing.expect(t, !up(&h, .Right, pos).consumed)
}

@(test)
test_stale_generation_cannot_initiate_pan :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	pos, _, _ := visible_center(&h)
	p := pointer(&h, .Right, pos)
	p.generation = h.gen - 1
	r := ctl.pointer_down(&h.c, p)
	testing.expect_value(t, r.status, ctl.Status.Stale)
	testing.expect(t, !r.consumed)
	// An edit invalidates hits until the next frame.
	add(&h, "x")
	r = down(&h, .Right, pos)
	testing.expect_value(t, r.status, ctl.Status.Stale)
}

@(test)
test_malformed_pointer_input_is_rejected :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 2))
	p := pointer(&h, .Left, gest.Pos{5, 5})
	bigf := f32(1.0e30)
	p.pos.x = bigf * bigf * bigf // +inf at runtime
	testing.expect_value(t, ctl.pointer_down(&h.c, p).status, ctl.Status.Invalid_Input)
	p = pointer(&h, .Left, gest.Pos{5, 5})
	p.button = ctl.Button(77)
	testing.expect_value(t, ctl.pointer_move(&h.c, p).status, ctl.Status.Invalid_Input)
	p = pointer(&h, .Left, gest.Pos{5, 5})
	p.time_ms = 0 // reversed clock
	testing.expect_value(t, ctl.pointer_up(&h.c, p).status, ctl.Status.Invalid_Input)
}

// ---------------------------------------------------------------------------
// Chrome: dividers and headers

@(test)
test_divider_drag_conserves_pair_weight :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 3))
	// Focus the first column and consume the right neighbour into it.
	ctl.key(&h.c, ctl.Chord{.H, {platform = true}}, true)
	ctl.key(&h.c, ctl.Chord{.H, {platform = true}}, true)
	r := absorb(&h, ctl.key(&h.c, ctl.Chord{.Comma, {platform = true}}, true))
	testing.expect(t, r.consumed)
	testing.expect(t, settle(&h))
	f := h.frame
	testing.expect(t, len(f.layout.dividers) >= 1)
	d := f.layout.dividers[0]
	pos := gest.Pos{f.origin.x + f32(d.rect.x + d.rect.w / 2), f.origin.y + f32(d.rect.y + d.rect.h / 2)}
	above := d.above
	r = down(&h, .Left, pos)
	testing.expect(t, r.consumed)
	h.now += 5
	m := move(&h, gest.Pos{pos.x, pos.y + 30})
	testing.expect_value(t, m.status, ctl.Status.Ok)
	i0, _ := ctl.entry_info(&h.c, above)
	loc, _ := ctl.pane_location(&h.c, above)
	below, _ := ctl.column_pane(&h.c, loc.column, loc.index + 1)
	i1, _ := ctl.entry_info(&h.c, below)
	testing.expect(t, i0.weight > i1.weight)
	testing.expect(t, abs(i0.weight + i1.weight - 2.0) < 1e-9)
	// Left up ends the drag; further moves change nothing.
	up(&h, .Left, pos)
	w0 := i0.weight
	h.now += 5
	move(&h, gest.Pos{pos.x, pos.y + 60})
	i0, _ = ctl.entry_info(&h.c, above)
	testing.expect_value(t, i0.weight, w0)
}

@(test)
test_header_click_focuses_column :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	f := h.frame
	snap, _ := ctl.snapshot(&h.c)
	target := u64(0)
	pos: gest.Pos
	found := false
	for hd in f.layout.headers {
		cx := f.origin.x + f32(hd.rect.x + hd.rect.w / 2)
		cy := f.origin.y + f32(hd.rect.y + hd.rect.h / 2)
		if hd.column != snap.focus_column && cx >= f.origin.x && cx < f.origin.x + f32(f.viewport) {
			target = hd.column
			pos = gest.Pos{cx, cy}
			found = true
			break
		}
	}
	testing.expect(t, found)
	down(&h, .Left, pos)
	up(&h, .Left, pos)
	snap, _ = ctl.snapshot(&h.c)
	testing.expect_value(t, snap.focus_column, target)
	title, tok := ctl.column_title(&h.c, target)
	testing.expect(t, tok)
	testing.expect(t, len(title) == 2)
}

// ---------------------------------------------------------------------------
// Cost

@(test)
test_hot_paths_allocate_nothing :: proc(t: ^testing.T) {
	h: Host
	defer host_close(&h)
	testing.expect(t, standard_setup(&h, 4))
	pos, _, _ := visible_center(&h)
	// Call the controller directly: the host sink itself appends.
	now := h.now
	gen := h.gen
	{
		context.allocator = mem.panic_allocator()
		context.temp_allocator = mem.panic_allocator()
		for _ in 0 ..< 50 {
			now += 16
			f, _ := ctl.frame(&h.c, now)
			gen = f.generation
		}
		now += 1000
		ctl.wheel(&h.c, ctl.Wheel_Event{dx = -30, time_ms = now})
		ctl.wheel(&h.c, ctl.Wheel_Event{dx = 20, time_ms = now})
		ctl.wheel(&h.c, ctl.Wheel_Event{dx = 20, ended = true, time_ms = now})
		now += 16
		f, _ := ctl.frame(&h.c, now)
		gen = f.generation
		p := ctl.Pointer{button = .Right, pos = pos, time_ms = now, generation = gen, over_strip = true, any_button = true}
		ctl.pointer_down(&h.c, p)
		p.time_ms += 5
		p.pos.x += 30
		ctl.pointer_move(&h.c, p)
		p.time_ms += 5
		ctl.pointer_up(&h.c, p)
		for _ in 0 ..< 20 {
			now += 16
			ctl.frame(&h.c, now)
		}
	}
	h.now = now
	testing.expect(t, settle(&h))
}
