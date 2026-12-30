#+build darwin
#+test
package emaki_diagram_window

// The completion callback of a window frame is lent to Gekko, which attaches it only when it
// commits the frame. The production host_draw runs inside a real Gekko draw on the fake
// backend, encoding into a private offscreen command this test commits itself: whatever the
// host attached on its own then completes, and nothing else does. No window is created.

import "core:testing"
import NS "core:sys/darwin/Foundation"
import gpu "../../vendor/gekko/gpu"
import gputest "../../vendor/gekko/gputest"
import window "../../vendor/gekko/window"

Lent_Mode :: enum {
	Hold, // keep the lent block to ourselves: Gekko has not reached its commit
	Commit, // stand in for Gekko's commit, which attaches the lent block
	Defer, // Gekko abandons the frame and the window stays usable
	Reject, // the draw fails after the registration
	Occupied, // another block holds the frame, so the registration is refused
}

Lent :: struct {
	mode:       Lent_Mode,
	// lifetime: borrows of the rig's recording command, set for one frame cycle and cleared
	// when it returns.
	cmd:        ^gpu.Command,
	pass:       ^gpu.Pass,
	// Observations of the draw, kept for the assertions.
	occupied:   bool,
	drew:       bool,
	registered: bool,
	attached:   bool,
	deferred:   bool,
}

// Fixed storage of one test: the window holds its address as the draw user and the fake
// backend and latch must not move, so a rig is a local that is never copied.
Lent_Rig :: struct {
	fx:       gputest.Fixture,
	fake:     window.Fake,
	win:      window.Window,
	// lifetime: owned by the rig from a successful open until lent_down frees it.
	host:     ^Host,
	color:    gputest.Color,
	cmd:      gputest.Command,
	occupied: gpu.Latch, // lent only through the cycle of an Occupied frame
	lent:     Lent,
	// What lent_up acquired, so that lent_down releases exactly that.
	ready:    bool,
	faked:    bool,
	begun:    bool,
	colored:  bool,
}

LENT_METRICS :: window.Metrics{width = 320, height = 240, scale = 1, pixel_w = 320, pixel_h = 240, revision = 2}

lent_draw :: proc(w: ^window.Window, user: rawptr, f: window.Frame) -> bool {
	// lifetime: user is the test's rig, which outlives its window.
	r := (^Lent_Rig)(user)
	l := &r.lent
	frame := f
	frame.renderer, frame.command_buffer, frame.pass = gputest.renderer(&r.fx), l.cmd, l.pass
	// lifetime: the rig's latch owns this block; it is nil unless the frame is Occupied.
	other := gpu.latch_block(&r.occupied)
	if l.mode == .Occupied {
		l.occupied = window.on_frame_completion(w, other)
		if !l.occupied {return false}
	}
	l.drew = host_draw(w, r.host, frame)
	l.registered = w.frame_completion != nil && w.frame_completion != other
	switch l.mode {
	case .Hold, .Occupied:
	case .Commit:
		l.attached = gpu.on_complete(l.cmd, w.frame_completion)
	case .Defer:
		l.deferred = window.defer_frame(w)
	case .Reject:
		return false
	}
	return l.drew
}

// Acquires in order and records each step. With fail_at the fake refuses that window slot,
// which leaves a partly acquired window for lent_down to unwind.
lent_up :: proc(t: ^testing.T, r: ^Lent_Rig, fail_at: Maybe(window.Slot) = nil) -> bool {
	if st := gputest.init(&r.fx); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {return false}
	r.ready = true
	renderer := gputest.renderer(&r.fx)
	if !testing.expect(t, renderer != nil, "renderer") {return false}
	h, opened := host_make_open(SMOKE_FIXTURE, false)
	if !testing.expect(t, opened, "open") {return false}
	r.host = h
	if !testing.expectf(t, host_init_render(h, renderer), "render init: %s", diag_text(h)) {return false}
	host_resize(nil, h, LENT_METRICS)
	window.fake_init(&r.fake)
	r.faked = true
	r.fake.metrics = LENT_METRICS
	r.fake.complete_on_commit = 1 // the window's own barrier, which the fake reports itself
	slot, injected := fail_at.?
	if injected {
		r.fake.fail_acquire, r.fake.fail_slot = true, slot
	}
	cfg := window.Config{title = "lent", width = 320, height = 240, backend = &r.fake.b}
	// lifetime: the window borrows the rig, which outlives it: lent_down unwinds the window first.
	if !testing.expect(t, window.window_begin(&r.win, cfg, window.Hooks{draw = lent_draw}, rawptr(r), &r.fake.b)) {return false}
	r.begun = true
	for r.win.acquired != window.SLOTS_ALL && window.window_acquire_next(&r.win) {}
	if r.win.acquired != window.SLOTS_ALL {
		testing.expect(t, injected, "window acquisition")
		return false
	}
	if !testing.expect(t, window.window_enter_init(&r.win)) {return false}
	size := [2]int{LENT_METRICS.pixel_w, LENT_METRICS.pixel_h}
	if !testing.expect_value(t, gputest.make_color(&r.fx, &r.color, size, .Private), gputest.Status.Ok) {return false}
	r.colored = true
	return true
}

lent_down :: proc(t: ^testing.T, r: ^Lent_Rig) {
	if r.begun {
		window.window_request_close(&r.win)
		window.window_unwind_begin(&r.win)
		testing.expect(t, window.window_cleanup(&r.win))
	}
	if r.colored {
		testing.expect_value(t, gputest.release_color(&r.color), gputest.Status.Ok)
	}
	if h := r.host; h != nil {
		// lent_frame has waited for or discarded every command, so what is still pending
		// after the drain was never attached and no callback of it can run.
		drain_slots(h)
		reconcile(h, 0)
		// A slot left occupied keeps its host: a callback must never outlive it.
		if testing.expect_value(t, lc_occupied(&h.lc), 0) {
			host_free(h)
			r.host = nil
		}
	}
	if r.faked {
		testing.expect_value(t, r.fake.counts[.Release], r.fake.counts[.Acquire])
		window.fake_destroy(&r.fake)
	}
	if r.ready {
		testing.expect_value(t, gputest.destroy(&r.fx), gputest.Status.Ok)
	}
}

// One Gekko frame cycle around host_draw, then our own commit of the offscreen command. With
// abort the test leaves after the cycle and before the commit.
lent_frame :: proc(t: ^testing.T, r: ^Lent_Rig, mode: Lent_Mode, abort := false) -> (outcome: window.Frame_Outcome, ok: bool) {
	size := [2]int{LENT_METRICS.pixel_w, LENT_METRICS.pixel_h}
	if !testing.expect_value(t, gputest.begin(&r.fx, &r.cmd, &r.color, size), gputest.Status.Ok) {return}
	submitted := false
	// Every exit before the commit discards the command, which frees the color for a retry.
	defer if !submitted {
		testing.expect_value(t, gputest.discard(&r.cmd), gputest.Status.Ok)
	}
	pass, pst := gputest.pass(&r.cmd, .Load)
	if !testing.expect_value(t, pst, gputest.Status.Ok) {return}
	cmd := gputest.handle(&r.cmd)
	if !testing.expect(t, cmd != nil, "command handle") {return}
	if mode == .Occupied && !testing.expect(t, gpu.latch_init(&r.occupied)) {return}
	// No command ever takes this block, and the window forgets it at disposition.
	defer gpu.latch_destroy(&r.occupied)
	r.lent = Lent{mode = mode, cmd = cmd, pass = pass}
	window.request_display(&r.win)
	{
		NS.scoped_autoreleasepool()
		outcome = window.window_frame_cycle(&r.win)
	}
	r.lent.cmd, r.lent.pass = nil, nil
	if abort {
		return outcome, true
	}
	if !testing.expect_value(t, gputest.commit(&r.cmd), gputest.Status.Ok) {return}
	submitted = true
	st := gputest.wait(&r.cmd)
	for st == .Pending {
		st = gputest.wait(&r.cmd)
	}
	ok = testing.expect_value(t, st, gputest.Status.Ok)
	testing.expect_value(t, gputest.close(&r.cmd), gputest.Status.Ok)
	return
}

@(test)
the_frame_callback_waits_for_gekkos_commit :: proc(t: ^testing.T) {
	r: Lent_Rig
	defer lent_down(t, &r)
	if !lent_up(t, &r) {return}
	outcome, ok := lent_frame(t, &r, .Hold)
	if !ok {return}
	h := r.host
	testing.expect_value(t, outcome, window.Frame_Outcome.Submitted)
	testing.expect(t, r.lent.drew && r.lent.registered, "the block is lent to Gekko")
	drain_slots(h)
	testing.expect_value(t, h.frames_ok, 0) // nothing was attached before commit
	testing.expect_value(t, lc_occupied(&h.lc), 1)
	reconcile(h, 0) // Gekko never committed it: the attempt is abandoned
	testing.expect_value(t, lc_occupied(&h.lc), 0)
}

@(test)
a_committed_frame_completes_once :: proc(t: ^testing.T) {
	r: Lent_Rig
	defer lent_down(t, &r)
	if !lent_up(t, &r) {return}
	_, ok := lent_frame(t, &r, .Commit)
	if !ok {return}
	h := r.host
	testing.expect(t, r.lent.attached, "the lent block attaches to the command")
	drain_slots(h)
	drain_slots(h)
	testing.expect_value(t, h.frames_ok, 1)
	testing.expect_value(t, h.frame_errors, 0)
	testing.expect(t, lc_occupied(&h.lc) == 0 && h.lc.released == 1)
}

@(test)
a_draw_that_fails_after_registering_attaches_nothing :: proc(t: ^testing.T) {
	r: Lent_Rig
	defer lent_down(t, &r)
	if !lent_up(t, &r) {return}
	outcome, ok := lent_frame(t, &r, .Reject)
	if !ok {return}
	h := r.host
	testing.expect_value(t, outcome, window.Frame_Outcome.Failed)
	testing.expect(t, r.lent.drew && r.lent.registered)
	drain_slots(h)
	testing.expect_value(t, h.frames_ok, 0)
	reconcile(h, 0)
	testing.expect(t, lc_occupied(&h.lc) == 0 && h.lc.released == 1)
}

@(test)
an_abandoned_slot_is_reused_and_completes :: proc(t: ^testing.T) {
	r: Lent_Rig
	defer lent_down(t, &r)
	if !lent_up(t, &r) {return}
	outcome, ok := lent_frame(t, &r, .Defer)
	if !ok {return}
	h := r.host
	testing.expect_value(t, outcome, window.Frame_Outcome.Skipped)
	testing.expect(t, r.lent.deferred, "Gekko accepts the deferral")
	reconcile(h, 0)
	testing.expect_value(t, lc_occupied(&h.lc), 0)
	if _, ok = lent_frame(t, &r, .Commit); !ok {return}
	testing.expect(t, r.lent.attached)
	drain_slots(h)
	testing.expect_value(t, h.frames_ok, 1)
	testing.expect(t, lc_occupied(&h.lc) == 0 && h.lc.released == 2)
}

@(test)
a_refused_registration_fails_the_draw_and_stays_abandonable :: proc(t: ^testing.T) {
	r: Lent_Rig
	defer lent_down(t, &r)
	if !lent_up(t, &r) {return}
	outcome, ok := lent_frame(t, &r, .Occupied)
	if !ok {return}
	h := r.host
	testing.expect_value(t, outcome, window.Frame_Outcome.Failed)
	testing.expect(t, r.lent.occupied && !r.lent.drew && !r.lent.registered && h.failed)
	drain_slots(h)
	testing.expect_value(t, h.frames_ok, 0)
	testing.expect_value(t, gpu.latch_state(&r.occupied), gpu.Latch_State.Pending)
	reconcile(h, 0)
	testing.expect(t, lc_occupied(&h.lc) == 0 && h.lc.released == 1)
}

@(test)
a_partly_acquired_window_rolls_back_and_a_retry_completes :: proc(t: ^testing.T) {
	failed: Lent_Rig
	testing.expect(t, !lent_up(t, &failed, window.Slot.Delegates))
	testing.expect(t, failed.win.acquired != {} && failed.win.acquired != window.SLOTS_ALL, "partly acquired")
	lent_down(t, &failed) // checks balanced releases and fixture destruction
	testing.expect(t, failed.host == nil)

	r: Lent_Rig
	defer lent_down(t, &r)
	if !lent_up(t, &r) {return}
	if _, ok := lent_frame(t, &r, .Commit); !ok {return}
	drain_slots(r.host)
	testing.expect_value(t, r.host.frames_ok, 1)
}

@(test)
an_exit_before_submission_discards_the_command_and_a_retry_completes :: proc(t: ^testing.T) {
	r: Lent_Rig
	defer lent_down(t, &r)
	if !lent_up(t, &r) {return}
	if _, ok := lent_frame(t, &r, .Hold, abort = true); !ok {return}
	h := r.host
	testing.expect(t, r.lent.drew && r.lent.registered)
	drain_slots(h)
	testing.expect_value(t, h.frames_ok, 0)
	testing.expect_value(t, lc_occupied(&h.lc), 1) // never submitted, so nothing was attached
	reconcile(h, 0)
	testing.expect(t, lc_occupied(&h.lc) == 0 && h.lc.released == 1)
	// The color is free again and the slot completes the next frame.
	if _, ok := lent_frame(t, &r, .Commit); !ok {return}
	drain_slots(h)
	testing.expect_value(t, h.frames_ok, 1)
	testing.expect(t, lc_occupied(&h.lc) == 0 && h.lc.released == 2)
}
