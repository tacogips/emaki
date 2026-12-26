#+build darwin
#+test
package emaki_diagram_window

// The production hooks under Gekko's fake backend: no AppKit, no GPU, no window. The fake
// session is stepped by hand exactly as Gekko's own tests do.

import "base:intrinsics"
import "core:mem"
import "core:testing"
import gm "../../vendor/gekko/gpu"
import window "../../vendor/gekko/window"

production_hooks :: proc() -> window.Hooks {
	return window.Hooks {
		init = host_init,
		resize = host_resize,
		pointer = host_pointer,
		scroll = host_scroll,
		key = host_key,
		focus = host_focus,
		draw = host_draw,
		close = host_close,
	}
}

Session_Rig :: struct {
	fake: window.Fake,
	win:  window.Window,
	host: ^Host,
}

rig_up :: proc(t: ^testing.T, rig: ^Session_Rig) -> bool {
	window.fake_init(&rig.fake)
	h, ok := host_make_open(SMOKE_FIXTURE, false)
	if !testing.expect(t, ok, "open") {
		window.fake_destroy(&rig.fake)
		return false
	}
	rig.host = h
	h.close_wait_ns = 20_000_000 // 20 ms: tests must not wait seconds
	cfg := window.Config {
		title   = "test",
		width   = 800,
		height  = 600,
		backend = &rig.fake.b,
	}
	if !testing.expect(t, window.window_begin(&rig.win, cfg, production_hooks(), h, &rig.fake.b)) {
		return false
	}
	for rig.win.acquired != window.SLOTS_ALL && window.window_acquire_next(&rig.win) {}
	return testing.expect(t, window.window_enter_init(&rig.win), "init hook accepted")
}

// Closes and unwinds the stepped session (the close hook runs here). The host stays valid
// for inspection until rig_free.
rig_down :: proc(rig: ^Session_Rig) -> bool {
	if rig.win.phase == .Live {
		window.window_request_close(&rig.win)
	}
	window.window_unwind_begin(&rig.win)
	return window.window_cleanup(&rig.win)
}

rig_free :: proc(rig: ^Session_Rig) {
	host_free(rig.host)
	window.fake_destroy(&rig.fake)
}

@(test)
hooks_deliver_input_under_the_fake_backend :: proc(t: ^testing.T) {
	rig: Session_Rig
	if !rig_up(t, &rig) {
		return
	}
	h := rig.host
	testing.expect_value(t, rig.win.phase, window.Phase.Live)
	testing.expect(t, h.win == &rig.win)
	testing.expect_value(t, h.metrics.width, 800.0) // the resize hook ran with the fake metrics
	testing.expect(t, h.have_metrics)
	d1 := window.window_deliver_pointer(&rig.win, window.Pointer{kind = .Down, x = 90, y = 90, click_count = 1})
	d2 := window.window_deliver_pointer(&rig.win, window.Pointer{kind = .Drag, x = 210, y = 90})
	d3 := window.window_deliver_pointer(&rig.win, window.Pointer{kind = .Up, x = 210, y = 90, click_count = 1})
	testing.expect(t, d1 && d2 && d3)
	testing.expect_value(t, x_of(h, "box"), 160.0)
	consumed, delivered := window.window_deliver_key(&rig.win, window.Key{kind = .Down, key_code = window.KEY_Z, modifiers = {.Command}})
	testing.expect(t, consumed && delivered)
	testing.expect_value(t, x_of(h, "box"), 40.0)
	// A nil-event key without characters while a label draft is open is swallowed.
	consumed, delivered = window.window_deliver_key(&rig.win, window.Key{kind = .Down, key_code = 200})
	testing.expect(t, delivered && !consumed)
	testing.expect(t, window.window_deliver_focus(&rig.win, false))
	testing.expect(t, rig_down(&rig))
	testing.expect_value(t, h.lc.phase, Phase.Drained)
	testing.expect(t, h.win == nil, "the close hook released the borrowed window")
	rig_free(&rig)
}

// Puts one frame into a slot as host_draw does, without Metal.
fake_encode :: proc(t: ^testing.T, h: ^Host, seq: u32, commit: bool) -> int {
	d, idx := lc_begin_draw(&h.lc, seq, true)
	if !testing.expect_value(t, d, Draw_Decision.Go) {
		return -1
	}
	lc_prepared(&h.lc, true)
	testing.expect(t, lc_encoded(&h.lc, idx, true))
	hs := &h.slots[idx]
	hs.inc = h.lc.slots[idx].inc
	hs.used = true // occupied, with a latch still pending
	if commit {
		_ = lc_reconcile(&h.lc, seq)
	}
	return idx
}

@(test)
close_after_encode_before_submit_abandons_the_attempt :: proc(t: ^testing.T) {
	rig: Session_Rig
	if !rig_up(t, &rig) {
		return
	}
	h := rig.host
	idx := fake_encode(t, h, 1, false) // encoded; Gekko never commits it
	testing.expect(t, idx >= 0)
	testing.expect_value(t, h.lc.created, u64(1))
	testing.expect(t, rig_down(&rig))
	testing.expect_value(t, h.lc.phase, Phase.Drained)
	testing.expect_value(t, h.lc.released, u64(1))
	testing.expect(t, !h.leaked)
	rig_free(&rig)
}

@(test)
close_while_busy_waits_then_pins_and_a_late_completion_unpins :: proc(t: ^testing.T) {
	rig: Session_Rig
	if !rig_up(t, &rig) {
		return
	}
	h := rig.host
	idx := fake_encode(t, h, 1, true) // submitted: only its completion is outstanding
	testing.expect(t, idx >= 0)
	window.window_request_close(&rig.win)
	window.window_unwind_begin(&rig.win)
	_ = window.window_cleanup(&rig.win)
	// The bounded wait expired with an outstanding callback: failure recorded, storage pinned.
	testing.expect(t, h.leaked && h.failed)
	testing.expect(t, h.lc.pinned)
	testing.expect_value(t, h.lc.phase, Phase.Stopping)
	testing.expect(t, !lc_drain(&h.lc))
	testing.expect(t, !lc_teardown(&h.lc))
	// The completion finally arrives: it retires the last obligation exactly once.
	intrinsics.atomic_store_explicit(&h.slots[idx].latch.state, u32(gm.Latch_State.Completed), .Release)
	drain_slots(h)
	testing.expect_value(t, lc_occupied(&h.lc), 0)
	testing.expect_value(t, h.lc.created, h.lc.released)
	drain_slots(h) // a duplicate report finds a free slot and changes nothing
	testing.expect_value(t, h.lc.released, u64(1))
	h.leaked = false // the test now owns the memory again
	rig_free(&rig)
}

@(test)
repeated_close_and_input_after_close_are_inert :: proc(t: ^testing.T) {
	rig: Session_Rig
	if !rig_up(t, &rig) {
		return
	}
	h := rig.host
	window.window_request_close(&rig.win)
	window.window_request_close(&rig.win)
	gen := gen_of(h)
	_ = window.window_deliver_pointer(&rig.win, window.Pointer{kind = .Down, x = 90, y = 90, click_count = 1})
	testing.expect_value(t, gen_of(h), gen)
	testing.expect(t, rig_down(&rig))
	rig_free(&rig)
}

// A close that timed out pins the Host: host_free releases nothing until the owner has seen
// every obligation settle, and then releases it exactly once.
@(test)
host_free_keeps_a_pinned_host_until_it_retires :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	// The failing path abandons its allocations to the tracker, which is dropped with it.
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	h, ok := host_make_open(SMOKE_FIXTURE, false)
	if !testing.expect(t, ok, "open") {return}
	h.close_wait_ns = 2_000_000
	idx := fake_encode(t, h, 1, true)
	if idx < 0 {return}
	host_close(nil, h, {}, {})
	if !testing.expect(t, h.leaked && h.failed && h.lc.pinned, "the close timed out") {return}
	host_free(h)
	if !testing.expect(t, rawptr(h) in track.allocation_map, "a pinned Host is kept") {return}
	intrinsics.atomic_store_explicit(&h.slots[idx].latch.state, u32(gm.Latch_State.Completed), .Release)
	drain_slots(h)
	drain_slots(h) // a duplicate report finds a free slot
	testing.expect_value(t, lc_occupied(&h.lc), 0)
	testing.expect_value(t, h.lc.released, u64(1))
	testing.expect(t, rawptr(h) in track.allocation_map)
	h.leaked = false // every obligation settled: the owner releases it
	address := rawptr(h)
	host_free(h)
	testing.expect(t, address not_in track.allocation_map, "released once")
	testing.expect_value(t, len(track.bad_free_array), 0)
}
