#+build darwin
#+test
package emaki_diagram_window

// Reentrancy, retained damage and the draw orchestration, tested headless.
//
// A nested callback is simulated by holding `busy` (what a mutation, prepare, encode or save
// does) and delivering the callback the way AppKit would from inside it, for example a
// synchronous display driven by a title update. Every test checks that nothing was applied
// behind the section's back, that the host flags stay in step with the controller and that the
// retained work is applied or woken exactly once when the section unwinds.

import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import input "../diagram_input"
import gm "../../vendor/gekko/gpu"
import window "../../vendor/gekko/window"

// Frame pointers are never dereferenced: every path exercised here returns before a Metal call.
fake_byte: u8

attach_fake_view :: proc(h: ^Host) -> window.Frame {
	h.renderer = (^gm.Renderer)(&fake_byte)
	h.up += {.View}
	return window.Frame {
		renderer = h.renderer,
		command_buffer = (^gm.Command)(&fake_byte),
		pass = (^gm.Pass)(&fake_byte),
		metrics = HEADLESS_METRICS,
		sequence = 1,
	}
}

// Removes the stand-in view so host_destroy does not tear down a view that never existed.
detach_fake_view :: proc(h: ^Host) {
	h.up -= {.View}
	h.renderer = nil
}

// Two committed frames occupy both slots until completions arrive.
fill_slots :: proc(h: ^Host) {
	for seq in u32(1) ..= u32(2) {
		_, idx := lc_begin_draw(&h.lc, seq, true)
		lc_prepared(&h.lc, true)
		_ = lc_encoded(&h.lc, idx, true)
	}
	_ = lc_reconcile(&h.lc, 2)
}

@(test)
nested_draw_retains_damage_and_wakes_on_unwind :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	f := attach_fake_view(h)
	defer detach_fake_view(h)

	h.busy = true
	defers0 := h.defers
	dropped0 := h.nested_dropped
	testing.expect(t, host_draw(nil, h, f), "the nested attempt is deferred, never failed")
	testing.expect_value(t, h.defers, defers0 + 1)
	testing.expect_value(t, h.nested_dropped, dropped0 + 1)
	testing.expect(t, h.lc.deferred && !h.lc.req, "the request is consumed and the damage retained")
	testing.expect(t, h.redraw_pending)
	testing.expect(t, timer_needed(h), "the service timer is the guaranteed fallback wake")
	testing.expect_value(t, lc_occupied(&h.lc), 0)
	testing.expect_value(t, h.lc.created, u64(0))
	testing.expect(t, !h.failed)
	expect_lc(t, h, "nested draw")

	reqs := h.display_requests
	host_leave(h)
	testing.expect(t, !h.busy && !h.redraw_pending)
	testing.expect(t, h.display_requests > reqs, "the unwind wakes the retained damage")
	testing.expect(t, h.lc.req && !h.lc.deferred)
	testing.expect_value(t, h.lc.wakes, u64(1))
	expect_lc(t, h, "woken")
}

@(test)
nested_draw_without_capacity_keeps_the_damage_for_the_tick :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	f := attach_fake_view(h)
	defer detach_fake_view(h)

	fill_slots(h)
	h.busy = true
	testing.expect(t, host_draw(nil, h, f))
	testing.expect(t, h.lc.deferred)
	reqs := h.display_requests
	host_leave(h)
	testing.expect_value(t, h.display_requests, reqs) // both slots are in flight: nothing to wake
	testing.expect(t, h.lc.deferred, "the damage stays retained")
	testing.expect(t, timer_needed(h))
	expect_lc(t, h, "saturated")
	// Capacity returns: one tick, one wake.
	_ = lc_complete(&h.lc, 0, h.lc.slots[0].inc, true)
	testing.expect(t, lc_tick(&h.lc))
	testing.expect(t, !lc_tick(&h.lc))
	testing.expect_value(t, h.lc.wakes, u64(1))
}

@(test)
draw_orchestration_defers_suspends_skips_and_syncs_metrics :: proc(t: ^testing.T) {
	// No free slot: the damage is retained and the attempt deferred, never encoded.
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	f := attach_fake_view(h)
	defer detach_fake_view(h)
	fill_slots(h)
	f.sequence = 3
	defers0 := h.defers
	created0 := h.lc.created
	testing.expect(t, host_draw(nil, h, f))
	testing.expect_value(t, h.defers, defers0 + 1)
	testing.expect(t, h.lc.deferred && !h.lc.req)
	testing.expect_value(t, h.lc.created, created0)
	testing.expect(t, !h.failed && !h.busy, "the section was left")
	expect_lc(t, h, "no capacity")

	// The frame's metrics are synchronized before anything is reserved (scale only here).
	m := HEADLESS_METRICS
	m.scale, m.pixel_w, m.pixel_h, m.revision = 2, 800, 600, 9
	f.metrics, f.sequence = m, 4
	dsc0 := h.lc.dsc
	testing.expect(t, host_draw(nil, h, f))
	testing.expect(t, h.lc.dsc > dsc0, "a scale-only change invalidates")
	testing.expect_value(t, h.metrics.pixel_w, 800)
	expect_lc(t, h, "synchronized")

	// Zero extent suspends: no slot, no failure.
	z := open_or_fail(t, SMOKE_FIXTURE)
	if z == nil {return}
	defer host_free(z)
	zf := attach_fake_view(z)
	defer detach_fake_view(z)
	zf.metrics.width, zf.metrics.height, zf.metrics.revision = 0, 0, 5
	testing.expect(t, host_draw(nil, z, zf))
	testing.expect(t, z.lc.susp && !z.failed)
	testing.expect_value(t, lc_occupied(&z.lc), 0)
	expect_lc(t, z, "suspended")

	// A closing host skips quietly: it never latches a second failure.
	s := open_or_fail(t, SMOKE_FIXTURE)
	if s == nil {return}
	defer host_free(s)
	sf := attach_fake_view(s)
	defer detach_fake_view(s)
	lc_close(&s.lc)
	testing.expect(t, host_draw(nil, s, sf))
	testing.expect(t, !s.failed)
	testing.expect_value(t, s.lc.phase, Phase.Stopping)

	// A failed host refuses.
	s.failed = true
	testing.expect(t, !host_draw(nil, s, sf))
}

@(test)
request_issued_while_a_deferred_draw_unwinds_stays_retained_for_the_timer :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	// The draw returns through window.defer_frame, and a resize that arrived inside it is
	// applied by host_leave. Gekko folds the deferral into "waiting" only after the hook
	// returns, so the request that resize issues would be lost: it must stay as retained damage.
	h.busy = true
	h.draw_deferred = true
	m := HEADLESS_METRICS
	m.scale, m.pixel_w, m.pixel_h, m.revision = 2, 800, 600, 7
	host_resize(nil, h, m)
	host_leave(h)
	testing.expect(t, !h.draw_deferred && !h.busy)
	testing.expect_value(t, h.metrics.pixel_w, 800)
	testing.expect(t, h.lc.deferred && !h.lc.req, "the request became retained damage")
	testing.expect(t, !h.redraw_pending, "only the service tick owns the wake")
	testing.expect(t, timer_needed(h))
	expect_lc(t, h, "deferred unwind")
	// The tick wakes it exactly once.
	testing.expect(t, lc_tick(&h.lc))
	testing.expect(t, !lc_tick(&h.lc))
}

@(test)
deferred_resize_and_blur_do_not_consume_the_timer_wake :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	// Blur dispatches both Space_Up and Focus_Lost, each reentering host_leave.
	testing.expect(t, press(h, window.KEY_SPACE, {}, " "))
	h.busy = true
	h.draw_deferred = true
	m := HEADLESS_METRICS
	m.scale, m.pixel_w, m.pixel_h, m.revision = 2, 800, 600, 7
	host_resize(nil, h, m)
	host_focus(nil, h, false)
	host_leave(h)
	testing.expect(t, !h.busy && !h.draw_deferred && !h.focus_pending && !h.space)
	testing.expect(t, h.lc.deferred && !h.lc.req && timer_needed(h))
	testing.expect_value(t, h.lc.wakes, u64(0))
	testing.expect(t, lc_tick(&h.lc))
	testing.expect(t, !lc_tick(&h.lc))
	expect_lc(t, h, "deferred resize with nested focus dispatch")
}

@(test)
smoke_mode_ignores_native_pointer_scroll_and_keys :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	w := new(window.Window) // zero: no synthetic event is being delivered
	defer free(w)
	h.win = w
	h.mode = .Smoke
	defer h.win = nil

	gen0 := gen_of(h)
	rev0 := h.ctrl.overlay_rev
	cam0 := input.controller_camera(&h.ctrl)
	ptr(h, .Down, 90, 90)
	ptr(h, .Drag, 210, 90)
	ptr(h, .Up, 210, 90)
	testing.expect(t, !h.capture)
	host_scroll(nil, h, window.Scroll{x = 100, y = 100, dx = -20, dy = -30, precise = true})
	testing.expect(t, !press(h, window.KEY_A, {.Command}))
	testing.expect(t, !press(h, window.KEY_H))
	testing.expect_value(t, gen_of(h), gen0)
	testing.expect_value(t, h.ctrl.overlay_rev, rev0)
	testing.expect(t, input.controller_camera(&h.ctrl) == cam0)
	testing.expect_value(t, h.smoke.pointer_events, 0)
	testing.expect_value(t, x_of(h, "box"), 40.0)
}

@(test)
nested_resize_is_coalesced_and_applied_once_on_unwind :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	dsc0, demand0 := h.lc.dsc, h.lc.demand
	vp0 := h.ctrl.viewport
	h.busy = true
	m1 := HEADLESS_METRICS
	m1.width, m1.pixel_w, m1.revision = 500, 500, 2
	m2 := m1
	m2.width, m2.pixel_w, m2.revision = 640, 640, 3
	host_resize(nil, h, m1)
	host_resize(nil, h, m2)
	testing.expect_value(t, h.lc.dsc, dsc0)
	testing.expect_value(t, h.lc.demand, demand0)
	testing.expect_value(t, h.ctrl.viewport, vp0)
	testing.expect_value(t, h.metrics.width, HEADLESS_METRICS.width)
	testing.expect_value(t, h.resize_coalesced, 2)
	testing.expect(t, h.has_pending_resize)
	host_leave(h)
	testing.expect(t, !h.has_pending_resize && !h.busy)
	testing.expect_value(t, h.lc.dsc, dsc0 + 1) // two samples, one descriptor change
	testing.expect_value(t, h.lc.demand, demand0 + 1)
	testing.expect_value(t, h.metrics.width, 640.0)
	testing.expect_value(t, h.ctrl.viewport, [2]f64{640, HEADLESS_METRICS.height})
	expect_lc(t, h, "coalesced resize")
}

@(test)
nested_pointer_events_keep_host_flags_in_step_with_the_controller :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	ptr(h, .Down, 90, 90)
	testing.expect(t, h.capture && h.ctrl.drag.kind != .None)
	token := h.token
	h.busy = true
	ptr(h, .Drag, 150, 90)
	ptr(h, .Up, 150, 90) // dropped before capture is cleared
	testing.expect(t, h.capture, "a dropped release must not strand the controller's gesture")
	testing.expect(t, h.ctrl.drag.kind != .None)
	testing.expect_value(t, h.token, token)
	ptr(h, .Down, 90, 90, 2) // a dropped double click must not set swallow
	testing.expect(t, !h.swallow)
	h.busy = false
	ptr(h, .Up, 150, 90)
	testing.expect(t, !h.capture && h.ctrl.drag.kind == .None)
	expect_lc(t, h, "nested pointer")
}

@(test)
nested_keys_neither_latch_space_nor_change_tools :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	idx0 := h.shape_idx
	h.busy = true
	testing.expect(t, !press(h, window.KEY_SPACE, {}, " "), "a nested key is not consumed")
	testing.expect(t, !h.space && !h.ctrl.space_held)
	testing.expect(t, !press(h, window.KEY_3))
	host_set_tool(h, .Insert)
	host_cycle_shape(h, 1)
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Select)
	testing.expect_value(t, h.shape_idx, idx0)
	testing.expect(t, !host_run_plan(h, command_plan(.Space_Down, false)))
	testing.expect(t, !h.space)
	h.busy = false

	// A Space release missed while busy cannot leave pan mode latched.
	testing.expect(t, press(h, window.KEY_SPACE, {}, " "))
	testing.expect(t, h.space && h.ctrl.space_held)
	h.busy = true
	testing.expect(t, !press(h, window.KEY_SPACE, {}, "", .Up))
	testing.expect(t, h.space_up_pending)
	host_leave(h)
	testing.expect(t, !h.space && !h.ctrl.space_held && !h.space_up_pending)
	expect_lc(t, h, "nested keys")
}

@(test)
nested_focus_loss_cancels_the_gesture_on_unwind :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	ptr(h, .Down, 90, 90)
	testing.expect(t, h.capture)
	h.busy = true
	host_focus(nil, h, false)
	testing.expect(t, h.capture && h.focus_pending, "the host flags stay in step until the unwind")
	host_leave(h)
	testing.expect(t, !h.capture && !h.focus_pending && h.ctrl.drag.kind == .None)
	expect_lc(t, h, "nested blur")
}

@(test)
nested_save_and_title_are_postponed :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	h.busy = true
	host_save(h)
	testing.expect_value(t, h.io_calls, 0)
	testing.expect(t, !h.lc.saving, "a nested save is never granted")
	set_status(h, "x") // AppKit's setTitle: must not run while the host is held
	testing.expect(t, h.title_dirty)
	host_leave(h)
	testing.expect(t, !h.title_dirty && !h.busy)
}

@(test)
status_truncation_keeps_whole_scalars :: proc(t: ^testing.T) {
	h, h_err := host_make(false)
	assert(h_err == nil)
	defer host_free(h)
	sb := strings.builder_make(context.temp_allocator)
	strings.write_byte(&sb, 'a')
	for _ in 0 ..< 49 {
		strings.write_string(&sb, "é") // the 96-byte cut falls inside the 48th scalar
	}
	set_status(h, strings.to_string(sb))
	testing.expect(t, h.status_len <= len(h.status))
	testing.expect(t, utf8.valid_string(string(h.status[:h.status_len])))
	testing.expect_value(t, h.status_len, 95)
}

@(test)
epochs_are_nonzero_and_strictly_increasing :: proc(t: ^testing.T) {
	a, aok := fresh_epoch()
	b, bok := fresh_epoch()
	testing.expect(t, aok && bok && a != 0 && b > a)
}
