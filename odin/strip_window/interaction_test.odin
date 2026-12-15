#+build darwin
#+test
package emaki_strip_window

// Host interaction coverage on the fake clock: divider drag, overview header reorder with a
// suppressed click, pinch exit, pan triggers (Option-Left, a custom middle trigger and a
// disabled list), glide followed by a wheel takeover and text-cache backpressure through
// host_begin_attempt. Geometry is read back from the probes' delivered placements, so nothing
// here depends on a private controller field.

import "core:testing"
import strip "../strip"
import ctl "../strip_controller"
import gest "../strip_gesture"

Clock :: struct {
	now: u64,
	seq: u32,
}

// Draws and completes `frames` frames 16 ms apart.
settle :: proc(r: ^Rig, c: ^Clock, frames: int) {
	for _ in 0 ..< frames {
		c.now += 16
		c.seq += 1
		_, _ = rig_draw(r, c.now, c.seq)
		rig_finish(r, c.seq)
	}
}

in_overview :: proc(r: ^Rig) -> bool {
	s, ok := ctl.snapshot(&r.host.ctl)
	return ok && s.mode.kind == .Overview
}

rig_ready_with :: proc(t: ^testing.T, count: int, edit: proc(cfg: ^Host_Config)) -> ^Rig {
	r := rig_new(t, {}, edit)
	if r == nil {
		return nil
	}
	host_resize(&r.host, TEST_METRICS, 0)
	rig_seed(t, r, count)
	host_focus(&r.host, true, 0)
	a, _ := rig_draw(r, 0, 1)
	testing.expect_value(t, a, Attempt.Go)
	rig_finish(r, 1)
	return r
}

@(test)
divider_drag_resizes_a_stack_and_ends_with_the_press :: proc(t: ^testing.T) {
	r := rig_ready(t, 4)
	if r == nil {
		return
	}
	defer rig_free(r)
	c := Clock {
		now = 100,
		seq = 1,
	}
	testing.expect_value(t, host_command(&r.host, strip.cmd_consume_right_into_focused(), c.now), Host_Status.Ok)
	settle(r, &c, 30)
	top, bot := &r.probes[0], &r.probes[1]
	h0, h1 := top.last.bounds.height, bot.last.bounds.height
	testing.expect(t, h0 > 100 && h1 > 100, "both stacked panes have height")
	testing.expect(t, top.last.bounds.y < bot.last.bounds.y, "the second pane is below the first")
	y := top.last.bounds.y + h0 + 1 // inside the 4 point divider
	before0, before1 := pointer_count(top), pointer_count(bot)
	c.now += 16
	consumed := host_pointer(&r.host, Pointer_In{phase = .Down, button = .Left, pos = {100, y}, click_count = 1, token = 50}, c.now)
	testing.expect(t, consumed, "the divider press is the controller's")
	testing.expect_value(t, pointer_count(top), before0) // no child sees a chrome press
	testing.expect_value(t, pointer_count(bot), before1)
	testing.expect(t, !r.host.child_cap.active)
	c.now += 16
	moved := host_pointer(&r.host, Pointer_In{phase = .Move, button = .Left, pos = {100, y + 40}, any_button = true}, c.now)
	testing.expect(t, moved, "the drag is consumed")
	c.now += 16
	_ = host_pointer(&r.host, Pointer_In{phase = .Up, button = .Left, pos = {100, y + 40}}, c.now)
	settle(r, &c, 30)
	testing.expectf(t, top.last.bounds.height > h0 + 20, "top grew: %v -> %v", h0, top.last.bounds.height)
	testing.expectf(t, bot.last.bounds.height < h1 - 20, "bottom shrank: %v -> %v", h1, bot.last.bounds.height)
	testing.expect_value(t, pointer_count(top), before0)
	testing.expect_value(t, pointer_count(bot), before1)
	// The sequence ended with the release: a later move changes nothing.
	grown := top.last.bounds.height
	c.now += 16
	_ = host_pointer(&r.host, Pointer_In{phase = .Move, button = .Left, pos = {100, y + 120}, any_button = true}, c.now)
	settle(r, &c, 10)
	testing.expect_value(t, top.last.bounds.height, grown)
}

// First y in the top band where a left press is taken by the controller (a header).
find_header_y :: proc(r: ^Rig, c: ^Clock, x: f64) -> (y: f64, ok: bool) {
	for yy := 1.0; yy < 40; yy += 2 {
		c.now += 4
		taken := host_pointer(&r.host, Pointer_In{phase = .Down, button = .Left, pos = {x, yy}, click_count = 1, token = 70}, c.now)
		if taken {
			return yy, true
		}
		c.now += 4
		_ = host_pointer(&r.host, Pointer_In{phase = .Up, button = .Left, pos = {x, yy}}, c.now)
	}
	return 0, false
}

@(test)
overview_header_drag_reorders_and_suppresses_the_click :: proc(t: ^testing.T) {
	r := rig_ready(t, 4)
	if r == nil {
		return
	}
	defer rig_free(r)
	c := Clock {
		now = 100,
		seq = 1,
	}
	testing.expect_value(t, host_command(&r.host, strip.cmd_toggle_overview(45), c.now), Host_Status.Ok)
	settle(r, &c, 30)
	testing.expect(t, in_overview(r))
	x := r.probes[0].last.bounds.x + 10
	y, found := find_header_y(r, &c, x)
	if !testing.expect(t, found, "a header band exists") {
		return
	}
	// The press is held; a horizontal drag past the neighbor threshold swaps the columns.
	c.now += 8
	moved := host_pointer(&r.host, Pointer_In{phase = .Move, button = .Left, pos = {x + 120, y}, any_button = true}, c.now)
	testing.expect(t, moved, "the reorder drag is consumed")
	c.now += 8
	_ = host_pointer(&r.host, Pointer_In{phase = .Up, button = .Left, pos = {x + 120, y}}, c.now)
	buf: [8]Pane_Id
	n, st := ctl.pane_ids(&r.host.ctl, buf[:])
	testing.expect_value(t, st, ctl.Status.Ok)
	testing.expect(t, n == 4 && buf[0] == r.ids[1] && buf[1] == r.ids[0], "the first two columns swapped")
	testing.expect(t, in_overview(r), "the release of a reorder is not a click: overview stays")
	for i in 0 ..< 4 {
		testing.expect_value(t, pointer_count(&r.probes[i]), 0) // chrome input never reaches a child
	}
	// A plain header click in overview exits it.
	settle(r, &c, 30)
	y2, found2 := find_header_y(r, &c, r.probes[1].last.bounds.x + 10)
	if !testing.expect(t, found2, "the header is still pressable") {
		return
	}
	c.now += 8
	_ = host_pointer(&r.host, Pointer_In{phase = .Up, button = .Left, pos = {r.probes[1].last.bounds.x + 10, y2}}, c.now)
	testing.expect(t, !in_overview(r), "a header click leaves overview")
}

@(test)
pinch_enters_and_exits_overview :: proc(t: ^testing.T) {
	r := rig_ready(t, 4)
	if r == nil {
		return
	}
	defer rig_free(r)
	testing.expect(t, !in_overview(r))
	testing.expect(t, host_pinch(&r.host, true, -0.2, 10)) // factor 0.8 < 0.85
	testing.expect(t, in_overview(r))
	_ = host_pinch(&r.host, true, 0.2, 20) // factor 1.2 > 1.15 after a reset
	testing.expect(t, !in_overview(r))
	// A small gesture changes nothing, and a nested pinch while busy is refused.
	testing.expect(t, host_pinch(&r.host, true, -0.05, 30))
	testing.expect(t, !in_overview(r))
	r.host.busy = true
	nested := r.host.cnt.inputs
	testing.expect(t, !host_pinch(&r.host, true, -0.5, 40))
	testing.expect_value(t, r.host.cnt.inputs, nested)
	r.host.busy = false
	testing.expect(t, !in_overview(r))
}

@(test)
option_left_pans_and_replays_a_click_with_its_modifier :: proc(t: ^testing.T) {
	r := rig_ready(t, 4)
	if r == nil {
		return
	}
	defer rig_free(r)
	target := &r.probes[1]
	p := [2]f64{400, 100}
	_ = host_pointer(&r.host, Pointer_In{phase = .Down, button = .Left, mods = {.Option}, pos = p, click_count = 1, token = 11}, 5)
	testing.expect(t, r.host.win_capture, "Option-Left claims the press")
	testing.expect_value(t, pointer_count(target), 0)
	_ = host_pointer(&r.host, Pointer_In{phase = .Up, button = .Left, mods = {.Option}, pos = p, click_count = 1}, 6)
	testing.expect_value(t, r.host.cnt.replays, 1)
	evs := pointer_events(target)
	defer delete(evs)
	testing.expect_value(t, len(evs), 2)
	if len(evs) == 2 {
		testing.expect_value(t, evs[0].button, ctl.Button.Left)
		testing.expect_value(t, evs[0].source, Source.Synthetic)
		testing.expect(t, .Option in evs[0].mods)
	}
}

@(test)
middle_press_is_not_a_pan_by_default :: proc(t: ^testing.T) {
	r := rig_ready(t, 4)
	if r == nil {
		return
	}
	defer rig_free(r)
	target := &r.probes[1]
	p := [2]f64{400, 100}
	_ = host_pointer(&r.host, Pointer_In{phase = .Down, button = .Middle, pos = p, click_count = 1, token = 12}, 5)
	testing.expect(t, !r.host.win_capture)
	testing.expect_value(t, pointer_count(target), 1) // a physical middle press reaches the child
	_ = host_pointer(&r.host, Pointer_In{phase = .Up, button = .Middle, pos = p}, 6)
	testing.expect_value(t, r.host.cnt.replays, 0)
}

custom_triggers := [1]gest.Pan_Trigger{{button = .Middle}}

only_middle_pans :: proc(cfg: ^Host_Config) {
	cfg.controller.default_triggers = false
	cfg.controller.triggers = custom_triggers[:]
}

pan_disabled :: proc(cfg: ^Host_Config) {
	cfg.controller.default_triggers = false
	cfg.controller.triggers = nil
}

@(test)
custom_trigger_list_replaces_the_defaults :: proc(t: ^testing.T) {
	r := rig_ready_with(t, 4, only_middle_pans)
	if r == nil {
		return
	}
	defer rig_free(r)
	target := &r.probes[1]
	p := [2]f64{400, 100}
	_ = host_pointer(&r.host, Pointer_In{phase = .Down, button = .Right, pos = p, click_count = 1, token = 13}, 5)
	testing.expect(t, !r.host.win_capture, "the default Right trigger is gone")
	testing.expect_value(t, pointer_count(target), 1)
	_ = host_pointer(&r.host, Pointer_In{phase = .Up, button = .Right, pos = p}, 6)
	_ = host_pointer(&r.host, Pointer_In{phase = .Down, button = .Middle, pos = p, click_count = 1, token = 14}, 10)
	testing.expect(t, r.host.win_capture, "the custom Middle trigger claims")
	_ = host_pointer(&r.host, Pointer_In{phase = .Up, button = .Middle, pos = p, click_count = 1}, 11)
	testing.expect_value(t, r.host.cnt.replays, 1)
}

@(test)
disabled_triggers_never_pan_or_replay :: proc(t: ^testing.T) {
	r := rig_ready_with(t, 4, pan_disabled)
	if r == nil {
		return
	}
	defer rig_free(r)
	target := &r.probes[1]
	p := [2]f64{400, 100}
	for b, i in ([3]ctl.Button{.Right, .Middle, .Left}) {
		mods: Mods
		if b == .Left {
			mods = {.Option}
		}
		_ = host_pointer(&r.host, Pointer_In{phase = .Down, button = b, mods = mods, pos = p, click_count = 1, token = 20 + u64(i)}, 5 + 2 * u64(i))
		testing.expect(t, !r.host.win_capture)
		_ = host_pointer(&r.host, Pointer_In{phase = .Up, button = b, mods = mods, pos = p}, 6 + 2 * u64(i))
	}
	testing.expect_value(t, r.host.cnt.replays, 0)
	// Every physical down reached the child (an unhandled down holds no capture, so no up does).
	testing.expect_value(t, pointer_count(target), 3)
	testing.expect_value(t, ctl.pan_phase(&r.host.ctl), gest.Phase.Idle)
}

@(test)
fast_pan_glides_and_a_wheel_takes_the_glide_over :: proc(t: ^testing.T) {
	r := rig_ready(t, 8)
	if r == nil {
		return
	}
	defer rig_free(r)
	// A quick right-button drag, released while moving.
	_ = host_pointer(&r.host, Pointer_In{phase = .Down, button = .Right, pos = {700, 100}, token = 30}, 1000)
	_ = host_pointer(&r.host, Pointer_In{phase = .Move, button = .Right, pos = {600, 100}, any_button = true}, 1008)
	_ = host_pointer(&r.host, Pointer_In{phase = .Move, button = .Right, pos = {450, 100}, any_button = true}, 1016)
	_ = host_pointer(&r.host, Pointer_In{phase = .Move, button = .Right, pos = {250, 100}, any_button = true}, 1024)
	_ = host_pointer(&r.host, Pointer_In{phase = .Up, button = .Right, pos = {250, 100}}, 1026)
	testing.expect_value(t, ctl.pan_phase(&r.host.ctl), gest.Phase.Gliding)
	testing.expect_value(t, r.host.cnt.replays, 0) // a drag is never a click
	c := Clock {
		now = 1030,
		seq = 1,
	}
	settle(r, &c, 2)
	testing.expect_value(t, ctl.pan_phase(&r.host.ctl), gest.Phase.Gliding)
	testing.expect(t, r.host.anim, "a gliding strip asks for the next frame")
	// A wheel burst abandons the glide and is consumed by the strip.
	took := host_wheel(&r.host, Wheel_In{pos = {10, 100}, dx = -40, precise = true}, 1080)
	testing.expect(t, took)
	testing.expect(t, ctl.pan_phase(&r.host.ctl) != gest.Phase.Gliding, "the wheel took the glide over")
	testing.expect(t, r.host.sched.has, "the wheel burst owns a settle deadline")
}

// ---- text-cache backpressure -----------------------------------------------------------------

busy_entries := 0

cap_cache_entries :: proc(cfg: ^Host_Config) {
	cfg.cache_entries = busy_entries
}

@(test)
cache_busy_defers_the_attempt_until_a_slot_completes :: proc(t: ^testing.T) {
	// Measure how many distinct sprites a two-pane frame needs, then cap the cache there.
	probe := rig_new(t)
	if probe == nil {
		return
	}
	host_resize(&probe.host, TEST_METRICS, 0)
	rig_seed(t, probe, 2)
	host_focus(&probe.host, true, 0)
	a0, _ := rig_draw(probe, 0, 1)
	testing.expect_value(t, a0, Attempt.Go)
	busy_entries = len(probe.host.cache.entries)
	frame_pins := tc_pin_count(&probe.host.cache)
	rig_finish(probe, 1)
	rig_free(probe)
	if !testing.expect(t, busy_entries > 0, "a frame uses text") {
		return
	}

	r := rig_new(t, {}, cap_cache_entries)
	if r == nil {
		return
	}
	defer rig_free(r)
	host_resize(&r.host, TEST_METRICS, 0)
	rig_seed(t, r, 2)
	host_focus(&r.host, true, 0)
	a1, _ := rig_draw(r, 0, 1) // slot 0 pins every entry and stays in flight
	testing.expect_value(t, a1, Attempt.Go)
	testing.expect_value(t, tc_pin_count(&r.host.cache), frame_pins)
	// Both panes share one sprite. Replace both references so the new
	// frame fits the budget once the preceding frame retires.
	r.probes[0].label = "a different label"
	r.probes[1].label = r.probes[0].label
	a2, idx2 := rig_draw(r, 16, 2)
	testing.expect_value(t, a2, Attempt.Defer)
	testing.expect_value(t, idx2, -1)
	testing.expect(t, !r.host.failed, "backpressure is not a failure")
	testing.expect(t, !r.host.busy, "the deferred attempt released the host")
	testing.expect_value(t, lc_occupied(&r.host.lc), 1) // only the in-flight slot remains
	// The first frame completes, the budget frees and the retry succeeds.
	rig_finish(r, 1)
	testing.expect_value(t, int(tc_pin_count(&r.host.cache)), 0)
	a3, _ := rig_draw(r, 32, 3)
	testing.expect_value(t, a3, Attempt.Go)
	rig_finish(r, 3)
	testing.expect_value(t, int(tc_pin_count(&r.host.cache)), 0)
	testing.expect(t, len(r.host.cache.entries) <= busy_entries)
}
