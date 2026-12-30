#+build darwin
#+test
package emaki_strip_window

// Independent host tests on a fake clock. Expected values are literals computed by hand from
// the layout contract (viewport 960, gap 8, one-third columns of 320 at x = 0, 328, 656, ...,
// header 24 high, panes 576 high), not from production helpers.

import "base:runtime"
import "core:testing"
import strip "../strip"
import ctl "../strip_controller"

focus_column :: proc(r: ^Rig) -> u64 {
	s, _ := ctl.snapshot(&r.host.ctl)
	return s.focus_column
}

// A seeded, measured, activated rig with one committed first frame.
rig_ready :: proc(t: ^testing.T, count: int) -> ^Rig {
	r := rig_new(t)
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

pointer_events :: proc(p: ^Probe) -> (out: [dynamic]Pointer_Event) {
	for l in p.logs {
		if l.kind == .Event {
			if pe, ok := l.event.(Pointer_Event); ok {
				_, _ = append(&out, pe)
			}
		}
	}
	return
}

@(test)
registration_zero_id_and_exactly_one_destroy :: proc(t: ^testing.T) {
	r := rig_new(t)
	if r == nil {
		return
	}
	defer rig_free(r)
	rig_seed(t, r, 2)
	testing.expect_value(t, r.ids[0], Pane_Id(0)) // zero is a valid stable ID
	testing.expect_value(t, r.ids[1], Pane_Id(1))
	buf: [8]Pane_Id
	n, st := ctl.pane_ids(&r.host.ctl, buf[:])
	testing.expect_value(t, st, ctl.Status.Ok)
	testing.expect_value(t, n, host_live_count(&r.host))
	for i in 0 ..< n {
		testing.expect(t, find_rec(&r.host, buf[i]) >= 0)
	}
	testing.expect_value(t, host_close_pane(&r.host, 0, 1), Host_Status.Ok)
	testing.expect_value(t, r.probes[0].destroyed, 1)
	testing.expect(t, find_rec(&r.host, 0) < 0)
	testing.expect_value(t, host_live_count(&r.host), 1)
	// open_pane on a removed ID is refused and nothing is recreated.
	testing.expect(t, host_open_pane(&r.host, 0, 2) != Host_Status.Ok)
	testing.expect_value(t, host_live_count(&r.host), 1)
	testing.expect(t, host_destroy(&r.host))
	testing.expect_value(t, r.probes[1].destroyed, 1)
	testing.expect_value(t, r.probes[0].destroyed, 1)
	testing.expect(t, host_destroy(&r.host)) // repeated teardown is harmless
	testing.expect_value(t, r.probes[1].destroyed, 1)
}

@(test)
rejected_registration_keeps_ownership :: proc(t: ^testing.T) {
	limits := ctl.Limits {
		columns     = 2,
		panes       = 2,
		stack       = 2,
		title_bytes = 8,
		triggers    = 4,
	}
	r := rig_new(t, limits)
	if r == nil {
		return
	}
	defer rig_free(r)
	rig_seed(t, r, 2)
	extra: Probe
	extra.logs = make([dynamic]Probe_Log)
	defer delete(extra.logs)
	_, st := host_add_pane(
		&r.host,
		Registration{kind = .Custom, title = "x", width = strip.proportion(1, 3), user = &extra, ops = probe_ops()},
		0,
	)
	testing.expect_value(t, st, Host_Status.Capacity)
	testing.expect_value(t, extra.destroyed, 0) // the caller still owns it
	testing.expect_value(t, host_live_count(&r.host), 2)
}

@(test)
init_unwinds_at_every_allocation :: proc(t: ^testing.T) {
	succeeded := false
	for n in 0 ..< 96 {
		fa := Fail_At {
			target  = n,
			backing = context.allocator,
		}
		alloc := runtime.Allocator {
			procedure = fail_at_proc,
			data      = &fa,
		}
		f: Fake
		f.events = make([dynamic]strip.Event)
		h := new(Host)
		st := host_init(h, fake_env(&f), host_default_config(), alloc)
		if st == .Ok {
			// A live host refuses reinitialization and copies.
			testing.expect_value(t, host_init(h, fake_env(&f), host_default_config(), alloc), Host_Status.Closed)
			testing.expect(t, host_destroy(h))
			succeeded = true
		} else {
			testing.expect(t, h.owner == nil)
			testing.expect_value(t, len(h.recs), 0)
		}
		free(h)
		delete(f.events)
		if succeeded {
			break
		}
	}
	testing.expect(t, succeeded)
}

@(test)
tier_notifications_and_mounted_work_only :: proc(t: ^testing.T) {
	r := rig_new(t)
	if r == nil {
		return
	}
	defer rig_free(r)
	host_resize(&r.host, TEST_METRICS, 0)
	rig_seed(t, r, 8)
	a, _ := rig_draw(r, 0, 1)
	testing.expect_value(t, a, Attempt.Go)
	// Columns 0..2 intersect [0, 960); radius one adds column 3; the rest are offscreen.
	want := [8]Tier{.Active, .Active, .Active, .Overscan, .Offscreen, .Offscreen, .Offscreen, .Offscreen}
	mounted := [8]int{1, 1, 1, 1, 0, 0, 0, 0}
	// The overscan pane is mounted but its clip is empty.
	drawn := [8]int{1, 1, 1, 0, 0, 0, 0, 0}
	for i in 0 ..< 8 {
		p := &r.probes[i]
		testing.expect_value(t, probe_count(p, .Visibility), 1) // first Offscreen included
		for l in p.logs {
			if l.kind == .Visibility {
				testing.expect_value(t, l.tier, want[i])
			}
		}
		testing.expect_value(t, p.layouts, mounted[i])
		testing.expect_value(t, p.draws, drawn[i])
	}
	testing.expect_value(t, r.host.cnt.tier_events, 8)
	testing.expect_value(t, tc_pin_count(&r.host.cache), 6) // three visible panes, one label and one header each
	rig_finish(r, 1)
	testing.expect_value(t, tc_pin_count(&r.host.cache), 0)
	misses := r.host.cache.misses
	// An unchanged frame is silent: no tier notification, no layout call.
	host_damage(&r.host)
	a2, _ := rig_draw(r, 0, 2)
	testing.expect_value(t, a2, Attempt.Go)
	for i in 0 ..< 8 {
		testing.expect_value(t, probe_count(&r.probes[i], .Visibility), 1)
		testing.expect_value(t, r.probes[i].layouts, mounted[i])
		testing.expect_value(t, r.probes[i].draws, 2 * drawn[i])
	}
	testing.expect_value(t, r.host.cache.misses, misses) // warmed: only hits
	rig_finish(r, 2)
	testing.expect_value(t, tc_pin_count(&r.host.cache), 0)
}

@(test)
wheel_deadlines_on_the_fake_clock :: proc(t: ^testing.T) {
	r := rig_ready(t, 4)
	if r == nil {
		return
	}
	defer rig_free(r)
	w := Wheel_In {
		pos     = {10, 100},
		dx      = -100,
		precise = true,
	}
	arms0 := r.fake.arms
	_ = host_wheel(&r.host, w, 10)
	testing.expect(t, r.host.sched.has)
	testing.expect_value(t, r.host.sched.deadline, u64(160))
	testing.expect_value(t, r.fake.last_arm, u64(160))
	testing.expect_value(t, r.fake.arms, arms0 + 1)
	tok1 := r.host.sched.token
	_ = host_wheel(&r.host, w, 40)
	testing.expect_value(t, r.host.sched.deadline, u64(190)) // replaced from the new result
	testing.expect_value(t, r.fake.last_arm, u64(190))
	testing.expect_value(t, r.fake.arms, arms0 + 2)
	testing.expect_value(t, r.host.sched.token.instance, tok1.instance)
	testing.expect_value(t, r.host.sched.token.serial, tok1.serial + 1)
	// The superseded token is stale even when due.
	old := ctl.timer(&r.host.ctl, tok1, 160)
	testing.expect_value(t, old.status, ctl.Status.Stale)
	services := r.host.cnt.timer_services
	disp := r.fake.displays
	host_timer(&r.host, 160) // early: keeps the deadline and re-arms
	testing.expect(t, r.host.sched.has)
	testing.expect_value(t, r.host.sched.deadline, u64(190))
	host_timer(&r.host, 189)
	testing.expect(t, r.host.sched.has)
	testing.expect_value(t, r.fake.displays, disp) // a timer alone never requests paint
	cancels := r.fake.cancels
	host_timer(&r.host, 190) // due: exactly one settlement
	testing.expect(t, !r.host.sched.has)
	testing.expect_value(t, r.fake.cancels, cancels + 1)
	testing.expect_value(t, r.host.cnt.timer_services, services + 3)
	host_timer(&r.host, 190) // duplicate: nothing is pending
	testing.expect_value(t, r.host.cnt.timer_services, services + 3)
	testing.expect_value(t, r.fake.cancels, cancels + 1)
}

@(test)
terminal_wheel_commits_without_a_timer :: proc(t: ^testing.T) {
	r := rig_ready(t, 4)
	if r == nil {
		return
	}
	defer rig_free(r)
	_ = host_wheel(&r.host, Wheel_In{pos = {10, 100}, dx = -100, precise = true}, 10)
	testing.expect(t, r.host.sched.has)
	cancels := r.fake.cancels
	consumed := host_wheel(&r.host, Wheel_In{pos = {10, 100}, ended = true}, 20) // terminal zero
	testing.expect(t, consumed)
	testing.expect(t, !r.host.sched.has)
	testing.expect_value(t, r.fake.cancels, cancels + 1)
	host_timer(&r.host, 160) // the old wake finds nothing pending
	testing.expect_value(t, r.host.cnt.timer_services, 0)
}

@(test)
the_thirteen_chords_and_extra_modifiers :: proc(t: ^testing.T) {
	r := rig_ready(t, 4)
	if r == nil {
		return
	}
	defer rig_free(r)
	now := u64(1)
	key :: proc(r: ^Rig, code: u16, mods: Mods, now: ^u64) -> bool {
		now^ += 1
		return host_key(&r.host, Key_In{code = code, mods = mods}, now^)
	}
	cmd := Mods{.Command}
	testing.expect_value(t, host_command(&r.host, strip.cmd_focus_column(2), now), Host_Status.Ok)
	testing.expect(t, key(r, 4, cmd, &now)) // Cmd-H
	testing.expect_value(t, focus_column(r), u64(1))
	testing.expect(t, key(r, 123, cmd, &now)) // Cmd-Left
	testing.expect_value(t, focus_column(r), u64(0))
	testing.expect(t, key(r, 37, cmd, &now)) // Cmd-L
	testing.expect_value(t, focus_column(r), u64(1))
	testing.expect(t, key(r, 124, cmd, &now)) // Cmd-Right
	testing.expect_value(t, focus_column(r), u64(2))
	testing.expect(t, key(r, 40, cmd, &now)) // Cmd-K
	testing.expect(t, key(r, 38, cmd, &now)) // Cmd-J
	before, _ := ctl.snapshot(&r.host.ctl)
	testing.expect(t, key(r, 4, cmd + {.Shift}, &now)) // Shift-Cmd-H moves the column left
	testing.expect_value(t, focus_column(r), before.focus_column - 1)
	testing.expect(t, key(r, 37, cmd + {.Shift}, &now)) // Shift-Cmd-L moves it back
	testing.expect_value(t, focus_column(r), before.focus_column)
	testing.expect(t, key(r, 15, cmd, &now)) // Cmd-R
	testing.expect(t, key(r, 3, cmd, &now)) // Cmd-F
	testing.expect(t, key(r, 43, cmd, &now)) // Cmd-,
	testing.expect(t, key(r, 47, cmd, &now)) // Cmd-.
	testing.expect(t, key(r, 31, cmd, &now)) // Cmd-O
	s1, _ := ctl.snapshot(&r.host.ctl)
	testing.expect_value(t, s1.mode.kind, strip.Mode_Kind.Overview)
	testing.expect(t, key(r, 31, cmd, &now))
	s2, _ := ctl.snapshot(&r.host.ctl)
	testing.expect_value(t, s2.mode.kind, strip.Mode_Kind.Normal)
	// Exact modifiers only: none of these is a chord.
	testing.expect(t, !key(r, 4, {}, &now))
	testing.expect(t, !key(r, 4, cmd + {.Option}, &now))
	testing.expect(t, !key(r, 4, cmd + {.Control}, &now))
	testing.expect(t, !key(r, 40, cmd + {.Shift}, &now))
}

@(test)
key_and_text_reach_the_focused_child_once :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	p := &r.probes[0] // focused (column 0)
	before := probe_count(p, .Event)
	testing.expect(t, !host_key(&r.host, Key_In{code = 0, text = "a"}, 5))
	testing.expect_value(t, probe_count(p, .Event), before + 2) // one Key_Event then one Text_Event
	n := 0
	for l in p.logs[len(p.logs) - 2:] {
		if te, ok := l.event.(Text_Event); ok {
			testing.expect_value(t, te.text, "a")
			n += 1
		}
	}
	testing.expect_value(t, n, 1)
	// A consumed shortcut produces no text and no child event.
	before = probe_count(p, .Event)
	testing.expect(t, host_key(&r.host, Key_In{code = 37, mods = {.Command}, text = "l"}, 6))
	testing.expect_value(t, probe_count(p, .Event), before)
	// Command or function-key text is never committed text.
	other := &r.probes[1]
	b1 := probe_count(other, .Event)
	_ = host_key(&r.host, Key_In{code = 0, mods = {.Command}, text = "x"}, 7)
	_ = host_key(&r.host, Key_In{code = 0, text = "\uF700"}, 8)
	for l in other.logs[b1:] {
		_, is_text := l.event.(Text_Event)
		testing.expect(t, !is_text)
	}
}

@(test)
child_capture_binds_id_and_button :: proc(t: ^testing.T) {
	r := rig_ready(t, 4)
	if r == nil {
		return
	}
	defer rig_free(r)
	target := &r.probes[1]
	target.reply = Reply {
		handled = true,
		capture = .Acquire,
	}
	_ = host_pointer(&r.host, Pointer_In{phase = .Down, button = .Left, pos = {400, 100}, click_count = 1, token = 1}, 5)
	// A primary content click activated the different child before dispatching to it.
	testing.expect_value(t, focus_column(r), u64(1))
	evs := pointer_events(target)
	defer delete(evs)
	testing.expect_value(t, len(evs), 1)
	if len(evs) == 1 {
		testing.expect_value(t, evs[0].phase, Pointer_Phase.Down)
		testing.expect_value(t, evs[0].local, [2]f64{72, 76}) // (400,100) minus (328,24)
		testing.expect_value(t, evs[0].window, [2]f64{400, 100})
		testing.expect_value(t, evs[0].click_count, u32(1))
		testing.expect_value(t, evs[0].source, Source.Physical)
	}
	// Outside moves still reach the captured child, never a neighbor.
	_ = host_pointer(&r.host, Pointer_In{phase = .Move, button = .Left, pos = {900, 500}, any_button = true}, 6)
	// A different button's up is not this sequence.
	_ = host_pointer(&r.host, Pointer_In{phase = .Up, button = .Right, pos = {900, 500}}, 7)
	_ = host_pointer(&r.host, Pointer_In{phase = .Up, button = .Left, pos = {900, 500}}, 8)
	_ = host_pointer(&r.host, Pointer_In{phase = .Up, button = .Left, pos = {900, 500}}, 9) // no second up
	evs2 := pointer_events(target)
	defer delete(evs2)
	testing.expect_value(t, len(evs2), 3)
	if len(evs2) == 3 {
		testing.expect_value(t, evs2[1].phase, Pointer_Phase.Move)
		testing.expect_value(t, evs2[2].phase, Pointer_Phase.Up)
	}
	for i in 0 ..< 4 {
		if i != 1 {
			testing.expect_value(t, len(r.probes[i].logs) - probe_count(&r.probes[i], .Visibility) - probe_count(&r.probes[i], .Layout) - probe_count(&r.probes[i], .Draw) - probe_count(&r.probes[i], .Focus), 0)
		}
	}
}

@(test)
lost_buttons_resize_and_removal_cancel_the_child :: proc(t: ^testing.T) {
	r := rig_ready(t, 4)
	if r == nil {
		return
	}
	defer rig_free(r)
	target := &r.probes[1]
	target.reply = Reply {
		handled = true,
		capture = .Acquire,
	}
	cancels :: proc(p: ^Probe) -> int {
		n := 0
		for l in p.logs {
			if _, ok := l.event.(Cancel_Event); ok {
				n += 1
			}
		}
		return n
	}
	// 1. A move with no physical button recovers.
	_ = host_pointer(&r.host, Pointer_In{phase = .Down, button = .Left, pos = {400, 100}, click_count = 1, token = 1}, 5)
	_ = host_pointer(&r.host, Pointer_In{phase = .Move, pos = {410, 100}, any_button = false}, 6)
	testing.expect_value(t, cancels(target), 1)
	_ = host_pointer(&r.host, Pointer_In{phase = .Up, button = .Left, pos = {410, 100}}, 7) // no up without a down
	// Focus and resize invalidate the previous frame's hits.
	a2, _ := rig_draw(r, 7, 2)
	testing.expect_value(t, a2, Attempt.Go)
	rig_finish(r, 2)
	// 2. A size change during capture cancels exactly once.
	_ = host_pointer(&r.host, Pointer_In{phase = .Down, button = .Left, pos = {400, 100}, click_count = 1, token = 2}, 8)
	bigger := TEST_METRICS
	bigger.width = 1000
	bigger.pixel_w = 1000
	bigger.revision = 2
	host_resize(&r.host, bigger, 9)
	testing.expect_value(t, cancels(target), 2)
	// Focus and resize invalidate the previous frame's hits.
	a3, _ := rig_draw(r, 9, 3)
	testing.expect_value(t, a3, Attempt.Go)
	rig_finish(r, 3)
	// 3. Removal while captured: cancel, blur, then destroy once, in that order.
	_ = host_pointer(&r.host, Pointer_In{phase = .Down, button = .Left, pos = {400, 100}, click_count = 1, token = 3}, 10)
	start := len(target.logs)
	testing.expect_value(t, host_close_pane(&r.host, r.ids[1], 11), Host_Status.Ok)
	tail := target.logs[start:]
	testing.expect_value(t, tail[len(tail) - 1].kind, Probe_Kind.Destroy)
	saw_cancel, saw_blur := -1, -1
	for l, i in tail {
		if _, ok := l.event.(Cancel_Event); ok && l.kind == .Event {
			saw_cancel = i
		}
		if l.kind == .Focus && !l.active {
			saw_blur = i
		}
	}
	testing.expect(t, saw_cancel >= 0)
	testing.expect(t, saw_blur < 0 || saw_cancel < saw_blur)
	testing.expect_value(t, target.destroyed, 1)
}

@(test)
pan_trigger_replays_one_exact_synthetic_click :: proc(t: ^testing.T) {
	r := rig_ready(t, 4)
	if r == nil {
		return
	}
	defer rig_free(r)
	target := &r.probes[1]
	p := [2]f64{400, 100}
	_ = host_pointer(&r.host, Pointer_In{phase = .Down, button = .Right, pos = p, click_count = 1, token = 7}, 5)
	testing.expect(t, r.host.win_capture) // the controller asked for window capture
	_ = host_pointer(&r.host, Pointer_In{phase = .Up, button = .Right, pos = p, click_count = 1}, 6)
	testing.expect(t, !r.host.win_capture)
	testing.expect_value(t, r.host.cnt.replays, 1)
	evs := pointer_events(target)
	defer delete(evs)
	testing.expect_value(t, len(evs), 2)
	if len(evs) == 2 {
		testing.expect_value(t, evs[0].phase, Pointer_Phase.Down)
		testing.expect_value(t, evs[1].phase, Pointer_Phase.Up)
		for e in evs {
			testing.expect_value(t, e.button, ctl.Button.Right)
			testing.expect_value(t, e.source, Source.Synthetic)
			testing.expect_value(t, e.local, [2]f64{72, 76})
			testing.expect_value(t, e.window, p)
		}
	}
	testing.expect(t, !r.host.replay_has) // consumed once, never redelivered
	// Motion beyond the threshold turns the press into a pan: no replay.
	_ = host_pointer(&r.host, Pointer_In{phase = .Down, button = .Right, pos = p, token = 8}, 20)
	_ = host_pointer(&r.host, Pointer_In{phase = .Move, button = .Right, pos = {p[0] + 60, p[1]}, any_button = true}, 30)
	_ = host_pointer(&r.host, Pointer_In{phase = .Up, button = .Right, pos = {p[0] + 60, p[1]}}, 40)
	testing.expect_value(t, r.host.cnt.replays, 1)
	// Blur between down and up: deactivation settles once and nothing is replayed.
	_ = host_pointer(&r.host, Pointer_In{phase = .Down, button = .Right, pos = p, token = 9}, 50)
	host_focus(&r.host, false, 51)
	_ = host_pointer(&r.host, Pointer_In{phase = .Up, button = .Right, pos = p}, 52)
	testing.expect_value(t, r.host.cnt.replays, 1)
	testing.expect(t, !r.host.win_capture)
}

nested_probe :: proc(p: ^Probe, e: Event) {
	h := p.host
	// Every ordinary operation issued from inside a callback is rejected.
	_ = host_key(h, Key_In{code = 37, mods = {.Command}}, 100)
	_, st := host_add_pane(h, Registration{kind = .Custom, title = "n", width = strip.proportion(1, 3), user = p, ops = probe_ops()}, 100)
	p.seen_status = st // asserted by the test body, which owns the testing handle
	p.seen_ran = true
	_ = host_close_pane(h, 0, 100)
	p.seen_destroy = host_destroy(h) // reentrant teardown is refused and latches the close
	host_close(h) // latched, applied after the unwind
}

@(test)
nested_dispatch_is_rejected_and_close_is_latched :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	r.probes[0].on_event = nested_probe
	r.probes[0].reply = Reply{handled = true}
	panes := host_live_count(&r.host)
	_ = host_key(&r.host, Key_In{code = 0, text = "a"}, 5)
	testing.expect(t, r.probes[0].seen_ran)
	testing.expect_value(t, r.probes[0].seen_status, Host_Status.Busy)
	testing.expect(t, !r.probes[0].seen_destroy) // reentrant destroy is refused
	testing.expect_value(t, r.probes[0].destroyed, 0) // nothing was destroyed inside the callback
	testing.expect(t, r.host.cnt.nested_dropped >= 3)
	testing.expect_value(t, host_live_count(&r.host), panes) // nothing was added or removed
	testing.expect_value(t, focus_column(r), u64(0)) // the nested Cmd-L changed nothing
	testing.expect(t, r.host.lc.phase != .Live) // the latched close applied on unwind
}

@(test)
slots_defer_wake_once_and_conserve_obligations :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	// Hold both slots: two encoded, committed, uncompleted frames.
	host_damage(h)
	a1, i1 := rig_draw(r, 1, 2)
	testing.expect_value(t, a1, Attempt.Go)
	host_damage(h)
	a2, i2 := rig_draw(r, 2, 3)
	testing.expect_value(t, a2, Attempt.Go)
	testing.expect(t, i1 != i2)
	host_reconcile(h, 3)
	testing.expect_value(t, h.lc.created, h.lc.released + u64(lc_outstanding(&h.lc)))
	// Third attempt: no capacity, damage retained, no wake yet.
	host_damage(h)
	a3, _ := host_begin_attempt(h, 3, 4, TEST_METRICS)
	testing.expect_value(t, a3, Attempt.Defer)
	testing.expect(t, h.lc.deferred)
	before := r.fake.displays
	host_tick(h)
	testing.expect_value(t, r.fake.displays, before) // still no capacity
	// Complete out of order: slot of attempt 2 first.
	_ = host_complete(h, i2, h.lc.slots[i2].inc, true)
	host_tick(h)
	testing.expect_value(t, r.fake.displays, before + 1) // exactly one wake
	host_tick(h)
	testing.expect_value(t, r.fake.displays, before + 1)
	// A stale or duplicate completion cannot release another frame.
	testing.expect_value(t, host_complete(h, i2, 12345, true), Complete_Result.Ignored)
	_ = host_complete(h, i1, h.lc.slots[i1].inc, true)
	testing.expect_value(t, tc_pin_count(&h.cache), 0)
	ok, why := lc_invariants(&h.lc)
	testing.expect(t, ok, why)
	testing.expect_value(t, h.lc.created, h.lc.released)
}

@(test)
uncommitted_attempts_are_abandoned_and_retain_damage :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	host_damage(h)
	a, idx := rig_draw(r, 1, 5)
	testing.expect_value(t, a, Attempt.Go)
	testing.expect(t, h.slots[idx].live)
	host_reconcile(h, 4) // Gekko committed only up to sequence 4: this one never reached the GPU
	testing.expect_value(t, h.cnt.abandoned, 1)
	testing.expect(t, !h.slots[idx].live)
	testing.expect_value(t, h.lc.slots[idx].state, Slot_State.Free)
	testing.expect(t, h.lc.deferred) // the damage is retained for one wake
	testing.expect_value(t, tc_pin_count(&h.cache), 0)
	testing.expect_value(t, h.lc.created, h.lc.released)
}

@(test)
idle_host_requests_nothing :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	before := r.fake.displays
	arms := r.fake.arms
	for i in 0 ..< 2000 {
		host_tick(&r.host)
		host_timer(&r.host, u64(100 + i))
	}
	testing.expect_value(t, r.fake.displays, before)
	testing.expect_value(t, r.fake.arms, arms)
	testing.expect(t, !host_needs_service(&r.host))
}

@(test)
close_waits_for_outstanding_work_then_tears_down :: proc(t: ^testing.T) {
	r := rig_ready(t, 2)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	host_damage(h)
	a, idx := rig_draw(r, 1, 2)
	testing.expect_value(t, a, Attempt.Go)
	host_reconcile(h, 2)
	host_close(h)
	host_close(h) // repeated close is harmless
	testing.expect_value(t, h.lc.phase, Phase.Stopping)
	testing.expect(t, !host_destroy(h)) // a frame is still in flight: nothing is destroyed
	testing.expect_value(t, r.probes[0].destroyed, 0)
	// New input is refused while stopping.
	testing.expect(t, !host_key(h, Key_In{code = 37, mods = {.Command}}, 3))
	_ = host_complete(h, idx, h.lc.slots[idx].inc, true)
	testing.expect(t, host_destroy(h))
	testing.expect_value(t, r.probes[0].destroyed, 1)
	testing.expect_value(t, r.probes[1].destroyed, 1)
	// The same storage can be opened again with a fresh identity.
	old_epoch := h.lc.epoch
	st := host_init(h, fake_env(&r.fake), host_default_config())
	testing.expect_value(t, st, Host_Status.Ok)
	testing.expect(t, h.lc.epoch != old_epoch)
	testing.expect(t, h.lc.epoch > old_epoch)
}

@(test)
failed_close_timeout_pins_storage :: proc(t: ^testing.T) {
	r := rig_ready(t, 2)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	host_damage(h)
	_, _ = rig_draw(r, 1, 2)
	host_reconcile(h, 2)
	host_close(h)
	lc_timeout(&h.lc)
	testing.expect(t, h.lc.pinned)
	testing.expect(t, !host_destroy(h)) // never destroyed while a callback can still arrive
	testing.expect_value(t, r.probes[0].destroyed, 0)
	// Test cleanup only: the fake completion arrives after the simulated timeout.
	h.lc.pinned = false
	_ = host_complete(h, 0, h.lc.slots[0].inc, true)
	_ = host_complete(h, 1, h.lc.slots[1].inc, true)
}

@(test)
child_failure_fails_the_attempt_and_releases_the_slot :: proc(t: ^testing.T) {
	r := rig_ready(t, 3)
	if r == nil {
		return
	}
	defer rig_free(r)
	h := &r.host
	r.probes[2].fail_draw = true
	host_damage(h)
	a, _ := host_begin_attempt(h, 1, 2, TEST_METRICS)
	testing.expect_value(t, a, Attempt.Failed)
	testing.expect_value(t, lc_occupied(&h.lc), 0)
	testing.expect(t, h.lc.failed)
	testing.expect(t, !h.hits_ok) // an attempt that failed to publish leaves no fresh hits
	testing.expect(t, r.fake.closes >= 1)
	testing.expect_value(t, tc_pin_count(&h.cache), 0)
}

@(test)
layout_shortcuts_precede_physical_letters :: proc(t: ^testing.T) {
	r := rig_ready(t,3)
	if r == nil {return}
	defer rig_free(r)
	h := &r.host
	p := &r.probes[0]
	p.reply = Reply{handled=true}
	before := probe_count(p,.Event)
	// A remapped Copy on physical L belongs to the editor, not FocusRight.
	testing.expect(t,host_key(h,{code=37,mods={.Command},shortcut='c'},5))
	testing.expect_value(t,focus_column(r),u64(0))
	testing.expect_value(t,probe_count(p,.Event),before+1)
	// An explicitly unmapped layout cannot accidentally toggle Overview.
	testing.expect(t,host_key(h,{code=31,mods={.Command},shortcut=-1},6))
	snap,_ := ctl.snapshot(&h.ctl)
	testing.expect_value(t,snap.mode.kind,strip.Mode_Kind.Normal)
	testing.expect_value(t,probe_count(p,.Event),before+2)
	// Inverse mapping. A character on a non-strip key can move focus.
	testing.expect(t,host_key(h,{code=8,mods={.Command},shortcut='l'},7))
	testing.expect_value(t,focus_column(r),u64(1))
	testing.expect(t,host_key(h,{code=123,mods={.Command},shortcut=-1},8))
	testing.expect_value(t,focus_column(r),u64(0))
}

// Two panes stacked in one column with the first focused, mounted by one committed frame.
rig_stack :: proc(t: ^testing.T, kinds: [2]ctl.Pane_Kind, claims: [2]bool = {}) -> ^Rig {
	r := rig_new(t)
	if r == nil {
		return nil
	}
	h := &r.host
	host_resize(h, TEST_METRICS, 0)
	for kind, i in kinds {
		p := &r.probes[i]
		p.logs = make([dynamic]Probe_Log)
		id, st := host_add_pane(
			h,
			Registration{kind = kind, title = "t", width = strip.proportion(1, 3), user = p, ops = probe_ops(), claims_cmd_j = claims[i]},
			0,
		)
		testing.expect_value(t, st, Host_Status.Ok)
		r.ids[i] = id
	}
	testing.expect_value(t, host_command(h, strip.cmd_focus_column(0), 0), Host_Status.Ok)
	testing.expect_value(t, host_command(h, strip.cmd_consume_right_into_focused(), 0), Host_Status.Ok)
	// Stacking activates the pulled-in pane, so step back up to the first.
	testing.expect_value(t, host_command(h, strip.cmd_focus_pane_step(-1), 0), Host_Status.Ok)
	host_focus(h, true, 0)
	a, _ := rig_draw(r, 0, 1)
	testing.expect_value(t, a, Attempt.Go)
	rig_finish(r, 1)
	testing.expect(t, h.fchild_has && h.fchild == r.ids[0])
	return r
}

// Command-J leaves the strip only for a focused Code_Editor or Document_View pane in
// Normal mode.
@(test)
cmd_j_routes_to_code_editor_and_preserves_strip_elsewhere :: proc(t: ^testing.T) {
	cmd_j := Key_In{code = 38, mods = {.Command}}
	cmd_o := Key_In{code = 31, mods = {.Command}}
	{
		r := rig_stack(t, {.Code_Editor, .Custom})
		if r == nil {
			return
		}
		defer rig_free(r)
		h, code := &r.host, &r.probes[0]
		// The editor gets the chord and keeps focus even when it declines it.
		before := probe_count(code, .Event)
		testing.expect(t, !host_key(h, cmd_j, 1))
		testing.expect_value(t, probe_count(code, .Event), before + 1)
		testing.expect_value(t, h.fchild, r.ids[0])
		// Overview keeps the strip meaning.
		testing.expect(t, host_key(h, cmd_o, 2))
		before = probe_count(code, .Event)
		testing.expect(t, host_key(h, cmd_j, 3))
		testing.expect_value(t, probe_count(code, .Event), before)
		testing.expect(t, host_key(h, cmd_o, 4))
		testing.expect_value(t, h.fchild, r.ids[1])
	}
	{
		r := rig_stack(t, {.Document_View, .Custom})
		if r == nil {
			return
		}
		defer rig_free(r)
		h, document := &r.host, &r.probes[0]
		// A Document pane claims the chord like the editor does.
		before := probe_count(document, .Event)
		testing.expect(t, !host_key(h, cmd_j, 1))
		testing.expect_value(t, probe_count(document, .Event), before + 1)
		testing.expect_value(t, h.fchild, r.ids[0])
	}
	{
		r := rig_stack(t, {.Custom, .Code_Editor})
		if r == nil {
			return
		}
		defer rig_free(r)
		h, other, code := &r.host, &r.probes[0], &r.probes[1]
		before, code_before := probe_count(other, .Event), probe_count(code, .Event)
		testing.expect(t, host_key(h, cmd_j, 1))
		testing.expect_value(t, h.fchild, r.ids[1])
		testing.expect_value(t, probe_count(other, .Event), before)
		testing.expect_value(t, probe_count(code, .Event), code_before)
	}
	{
		r := rig_stack(t, {.Code_Editor, .Custom})
		if r == nil {
			return
		}
		defer rig_free(r)
		h, code := &r.host, &r.probes[0]
		ri := find_rec(h, r.ids[0])
		if !testing.expect(t, ri >= 0) {
			return
		}
		// An unmounted editor claims nothing, so the strip consumes the chord.
		h.recs[ri].tier = .Offscreen
		before := probe_count(code, .Event)
		testing.expect(t, host_key(h, cmd_j, 1))
		testing.expect_value(t, probe_count(code, .Event), before)
	}
	{
		r := rig_stack(t, {.Custom, .Custom}, {true, false})
		if r == nil {
			return
		}
		defer rig_free(r)
		h, claimer := &r.host, &r.probes[0]
		// A pane that claims the chord gets it and keeps focus even when it declines it.
		before := probe_count(claimer, .Event)
		testing.expect(t, !host_key(h, cmd_j, 1))
		testing.expect_value(t, probe_count(claimer, .Event), before + 1)
		testing.expect_value(t, h.fchild, r.ids[0])
		// In the overview the strip takes it.
		testing.expect(t, host_key(h, cmd_o, 2))
		before = probe_count(claimer, .Event)
		testing.expect(t, host_key(h, cmd_j, 3))
		testing.expect_value(t, probe_count(claimer, .Event), before)
		testing.expect(t, host_key(h, cmd_o, 4))
		testing.expect_value(t, h.fchild, r.ids[1])
		// So it does for a claimer that is off screen.
		testing.expect_value(t, host_command(h, strip.cmd_focus_pane_step(-1), 5), Host_Status.Ok)
		ri := find_rec(h, r.ids[0])
		if !testing.expect(t, ri >= 0 && h.fchild == r.ids[0]) {
			return
		}
		h.recs[ri].tier = .Offscreen
		before = probe_count(claimer, .Event)
		testing.expect(t, host_key(h, cmd_j, 6))
		testing.expect_value(t, probe_count(claimer, .Event), before)
	}
}
