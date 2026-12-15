#+test
package lasso

import "core:math"
import "core:testing"

// Stroke fixture: samples (0,0) (100,0) and a final (100,100) bound the
// triangle y <= x, which contains the target box (60,10,70,20) and the media
// box (50,5,55,8). Revision 1 text is "One. Two." with the target span
// (0,1) -> "One."; revision 2 text is "Uno. Dos." with span (5,6) -> " Dos."
// (the preceding space is part of the sentence and is kept).
Fx :: struct {
	one, two: [1]Target,
	b1, b2:   [1]Block,
	media:    [1]Target,
}

fx_make :: proc() -> Fx {
	return Fx {
		one = {text_target(7, 0, 1, Box{60, 10, 70, 20})},
		two = {text_target(7, 5, 6, Box{60, 10, 70, 20})},
		b1 = {Block{7, "One. Two."}},
		b2 = {Block{7, "Uno. Dos."}},
		media = {media_target(40, Box{50, 5, 55, 8})},
	}
}

surf :: proc(frame_rev: u64, targets: []Target, snap_rev: u64, blocks: []Block) -> Surface {
	return Surface{frame = Frame{frame_rev, targets}, snapshot = Snapshot{snap_rev, blocks}}
}

expect_ev :: proc(t: ^testing.T, ev: Event, kind: Event_Kind, token: u64, reason: Cancel_Reason = .None, loc := #caller_location) {
	testing.expect_value(t, ev.kind, kind, loc)
	testing.expect_value(t, ev.token, token, loc)
	testing.expect_value(t, ev.reason, reason, loc)
}

expect_state :: proc(t: ^testing.T, c: ^Controller, phase: Phase, token: u64, points: int, ticks: u8, loc := #caller_location) {
	testing.expect_value(t, c.phase, phase, loc)
	testing.expect_value(t, c.token, token, loc)
	testing.expect_value(t, len(controller_points(c)), points, loc)
	testing.expect_value(t, c.ticks, ticks, loc)
}

// Draws (0,0) -> (100,0) and leaves the stroke in Drawing with two samples.
begin :: proc(t: ^testing.T, c: ^Controller, loc := #caller_location) {
	ev, err := controller_start(c, Point{0, 0}, nil)
	testing.expect_value(t, err, Error.None, loc)
	testing.expect_value(t, ev.kind, Event_Kind.None, loc)
	testing.expect_value(t, controller_move(c, Point{100, 0}), Error.None, loc)
}

@(test)
immediate_emit_once :: proc(t: ^testing.T) {
	fx := fx_make()
	c: Controller
	controller_init(&c, context.allocator)
	defer controller_destroy(&c)
	begin(t, &c)
	expect_state(t, &c, .Drawing, 1, 2, 0)
	ev, err := controller_release(&c, Point{100, 100}, surf(3, fx.one[:], 3, fx.b1[:]))
	defer selection_destroy(&ev.selection)
	testing.expect_value(t, err, Error.None)
	expect_ev(t, ev, .Emitted, 1)
	testing.expect_value(t, ev.selection.text, "One.")
	testing.expect_value(t, len(ev.selection.ranges), 1)
	testing.expect_value(t, ev.selection.crop, Box{60, 10, 70, 20})
	expect_state(t, &c, .Idle, 1, 0, 0)
	// Duplicate deliveries after the terminal event do nothing.
	ev2, err2 := controller_publish(&c, 1, surf(3, fx.one[:], 3, fx.b1[:]))
	testing.expect_value(t, err2, Error.None)
	expect_ev(t, ev2, .None, 0)
	ev3, err3 := controller_tick(&c, 1, surf(3, fx.one[:], 3, fx.b1[:]))
	testing.expect_value(t, err3, Error.None)
	expect_ev(t, ev3, .None, 0)
	ev4, err4 := controller_release(&c, Point{100, 100}, surf(3, fx.one[:], 3, fx.b1[:]))
	testing.expect_value(t, err4, Error.None)
	expect_ev(t, ev4, .None, 0)
	testing.expect(t, zero_selection(ev4.selection))
	// The token keeps counting after a terminal reset.
	_, serr := controller_start(&c, Point{1, 1}, nil)
	testing.expect_value(t, serr, Error.None)
	expect_state(t, &c, .Drawing, 2, 1, 0)
}

@(test)
no_frame_waits_then_publish_emits :: proc(t: ^testing.T) {
	fx := fx_make()
	c: Controller
	controller_init(&c, context.allocator)
	defer controller_destroy(&c)
	begin(t, &c)
	ev, err := controller_release(&c, Point{100, 100}, Surface{})
	testing.expect_value(t, err, Error.None)
	expect_ev(t, ev, .None, 0)
	expect_state(t, &c, .Pending, 1, 3, 0)
	// Duplicate release is ignored; the endpoint is not appended twice.
	ev, err = controller_release(&c, Point{100, 100}, Surface{})
	expect_ev(t, ev, .None, 0)
	expect_state(t, &c, .Pending, 1, 3, 0)
	// A publish storm without a frame neither emits nor spends ticks.
	for _ in 0 ..< 5 {
		ev, err = controller_publish(&c, 1, Surface{})
		testing.expect_value(t, err, Error.None)
		expect_ev(t, ev, .None, 0)
	}
	expect_state(t, &c, .Pending, 1, 3, 0)
	// Snapshot only, frame only: still unavailable.
	_, _ = controller_publish(&c, 1, Surface{snapshot = Snapshot{1, fx.b1[:]}})
	_, _ = controller_publish(&c, 1, Surface{frame = Frame{1, fx.one[:]}})
	expect_state(t, &c, .Pending, 1, 3, 0)
	ev, err = controller_publish(&c, 1, surf(1, fx.one[:], 1, fx.b1[:]))
	defer selection_destroy(&ev.selection)
	testing.expect_value(t, err, Error.None)
	expect_ev(t, ev, .Emitted, 1)
	testing.expect_value(t, ev.selection.text, "One.")
	expect_state(t, &c, .Idle, 1, 0, 0)
}

// Revision zero is a real revision, not absence.
@(test)
revision_zero_is_present :: proc(t: ^testing.T) {
	fx := fx_make()
	c: Controller
	controller_init(&c, context.allocator)
	defer controller_destroy(&c)
	begin(t, &c)
	ev, err := controller_release(&c, Point{100, 100}, surf(0, fx.one[:], 0, fx.b1[:]))
	defer selection_destroy(&ev.selection)
	testing.expect_value(t, err, Error.None)
	expect_ev(t, ev, .Emitted, 1)
}

@(test)
tick_budget_and_publish_does_not_spend_it :: proc(t: ^testing.T) {
	fx := fx_make()
	c: Controller
	controller_init(&c, context.allocator)
	defer controller_destroy(&c)
	begin(t, &c)
	_, _ = controller_release(&c, Point{100, 100}, Surface{})
	ev, err := controller_tick(&c, 1, Surface{})
	testing.expect_value(t, err, Error.None)
	expect_ev(t, ev, .None, 0)
	expect_state(t, &c, .Pending, 1, 3, 1)
	// Publish between ticks keeps both the budget and the deadline.
	ev, _ = controller_publish(&c, 1, Surface{})
	expect_ev(t, ev, .None, 0)
	expect_state(t, &c, .Pending, 1, 3, 1)
	// The second miss cancels as stale layout.
	ev, err = controller_tick(&c, 1, Surface{})
	expect_ev(t, ev, .Cancelled, 1, .Stale_Layout)
	testing.expect(t, zero_selection(ev.selection))
	expect_state(t, &c, .Idle, 1, 0, 0)
	ev, _ = controller_tick(&c, 1, Surface{})
	expect_ev(t, ev, .None, 0)

	// First tick can succeed.
	begin(t, &c)
	_, _ = controller_release(&c, Point{100, 100}, Surface{})
	ev, err = controller_tick(&c, 2, surf(1, fx.one[:], 1, fx.b1[:]))
	expect_ev(t, ev, .Emitted, 2)
	selection_destroy(&ev.selection)
	expect_state(t, &c, .Idle, 2, 0, 0)

	// The last (second) tick can succeed.
	begin(t, &c)
	_, _ = controller_release(&c, Point{100, 100}, Surface{})
	_, _ = controller_tick(&c, 3, Surface{})
	ev, err = controller_tick(&c, 3, surf(1, fx.one[:], 1, fx.b1[:]))
	expect_ev(t, ev, .Emitted, 3)
	testing.expect_value(t, ev.selection.text, "One.")
	selection_destroy(&ev.selection)
	expect_state(t, &c, .Idle, 3, 0, 0)
}

@(test)
revision_mismatch_blocks_every_read :: proc(t: ^testing.T) {
	fx := fx_make()
	c: Controller
	controller_init(&c, context.allocator)
	defer controller_destroy(&c)
	begin(t, &c)
	// Frame revision 2 against snapshot revision 1: unavailable even though
	// every block exists. Stale bytes are never relabeled.
	ev, err := controller_release(&c, Point{100, 100}, surf(2, fx.two[:], 1, fx.b1[:]))
	testing.expect_value(t, err, Error.None)
	expect_ev(t, ev, .None, 0)
	expect_state(t, &c, .Pending, 1, 3, 0)
	// Media-only selections need the same agreement.
	ev, _ = controller_publish(&c, 1, surf(5, fx.media[:], 4, nil))
	expect_ev(t, ev, .None, 0)
	ev, _ = controller_publish(&c, 1, surf(4, fx.media[:], 5, nil))
	expect_ev(t, ev, .None, 0)
	// A newer but coherent pair is accepted and read from scratch.
	ev, err = controller_publish(&c, 1, surf(2, fx.two[:], 2, fx.b2[:]))
	defer selection_destroy(&ev.selection)
	testing.expect_value(t, err, Error.None)
	expect_ev(t, ev, .Emitted, 1)
	testing.expect_value(t, ev.selection.text, " Dos.")
	testing.expect_value(t, ev.selection.ranges[0], Text_Range{7, 4, 9})
}

@(test)
media_only_and_empty_emit_on_coherent_revisions :: proc(t: ^testing.T) {
	fx := fx_make()
	c: Controller
	controller_init(&c, context.allocator)
	defer controller_destroy(&c)
	begin(t, &c)
	ev, _ := controller_release(&c, Point{100, 100}, surf(8, fx.media[:], 8, nil))
	expect_ev(t, ev, .Emitted, 1)
	testing.expect_value(t, len(ev.selection.media), 1)
	testing.expect_value(t, ev.selection.text, "")
	selection_destroy(&ev.selection)
	// No hits is a complete empty selection, still gated by revisions.
	begin(t, &c)
	ev, _ = controller_release(&c, Point{100, 100}, surf(1, nil, 2, nil))
	expect_ev(t, ev, .None, 0)
	ev, _ = controller_publish(&c, 2, surf(2, nil, 2, nil))
	expect_ev(t, ev, .Emitted, 2)
	testing.expect(t, !ev.selection.has_crop)
	selection_destroy(&ev.selection)
}

@(test)
missing_block_retries_then_reads_changed_ranges :: proc(t: ^testing.T) {
	fx := fx_make()
	c: Controller
	controller_init(&c, context.allocator)
	defer controller_destroy(&c)
	begin(t, &c)
	// Hit block 7 is absent from the snapshot.
	ev, err := controller_release(&c, Point{100, 100}, surf(1, fx.one[:], 1, nil))
	testing.expect_value(t, err, Error.None)
	expect_ev(t, ev, .None, 0)
	expect_state(t, &c, .Pending, 1, 3, 0)
	ev, _ = controller_tick(&c, 1, surf(1, fx.one[:], 1, nil))
	expect_ev(t, ev, .None, 0)
	expect_state(t, &c, .Pending, 1, 3, 1)
	// The second block and range arrive changed; nothing from the first
	// attempt survives.
	ev, err = controller_tick(&c, 1, surf(2, fx.two[:], 2, fx.b2[:]))
	defer selection_destroy(&ev.selection)
	testing.expect_value(t, err, Error.None)
	expect_ev(t, ev, .Emitted, 1)
	testing.expect_value(t, ev.selection.text, " Dos.")
}

@(test)
escape_in_each_phase :: proc(t: ^testing.T) {
	fx := fx_make()
	c: Controller
	controller_init(&c, context.allocator)
	defer controller_destroy(&c)
	expect_ev(t, controller_escape(&c), .None, 0)
	begin(t, &c)
	expect_ev(t, controller_escape(&c), .Cancelled, 1, .Escape)
	expect_state(t, &c, .Idle, 1, 0, 0)
	expect_ev(t, controller_escape(&c), .None, 0)
	begin(t, &c)
	_, _ = controller_release(&c, Point{100, 100}, Surface{})
	expect_ev(t, controller_escape(&c), .Cancelled, 2, .Escape)
	expect_state(t, &c, .Idle, 2, 0, 0)
	// Delayed events of the escaped stroke cannot revive it.
	ev, _ := controller_publish(&c, 2, surf(1, fx.one[:], 1, fx.b1[:]))
	expect_ev(t, ev, .None, 0)
	ev, _ = controller_tick(&c, 2, surf(1, fx.one[:], 1, fx.b1[:]))
	expect_ev(t, ev, .None, 0)
	expect_state(t, &c, .Idle, 2, 0, 0)
}

@(test)
replacement_in_both_active_phases :: proc(t: ^testing.T) {
	fx := fx_make()
	c: Controller
	controller_init(&c, context.allocator)
	defer controller_destroy(&c)
	begin(t, &c)
	// Drawing is replaced silently.
	ev, err := controller_start(&c, Point{5, 5}, 9)
	testing.expect_value(t, err, Error.None)
	expect_ev(t, ev, .None, 0)
	expect_state(t, &c, .Drawing, 2, 1, 0)
	rev, has := c.start_revision.?
	testing.expect(t, has && rev == 9)
	// Pending is replaced with one stale-layout cancellation for the old
	// token while the new drawing is retained.
	_ = controller_move(&c, Point{100, 0})
	_, _ = controller_release(&c, Point{100, 100}, Surface{})
	expect_state(t, &c, .Pending, 2, 3, 0)
	ev, err = controller_start(&c, Point{0, 0}, nil)
	testing.expect_value(t, err, Error.None)
	expect_ev(t, ev, .Cancelled, 2, .Stale_Layout)
	expect_state(t, &c, .Drawing, 3, 1, 0)
	_, has = c.start_revision.?
	testing.expect(t, !has)
	// A late tick of the old token during the new Pending stroke is ignored
	// before it touches the inputs or the tick count.
	_ = controller_move(&c, Point{100, 0})
	_, _ = controller_release(&c, Point{100, 100}, Surface{})
	expect_state(t, &c, .Pending, 3, 3, 0)
	ev, _ = controller_tick(&c, 2, surf(1, fx.one[:], 1, fx.b1[:]))
	expect_ev(t, ev, .None, 0)
	ev, _ = controller_publish(&c, 2, surf(1, fx.one[:], 1, fx.b1[:]))
	expect_ev(t, ev, .None, 0)
	expect_state(t, &c, .Pending, 3, 3, 0)
	// A missing sample leaves the pending stroke alone.
	ev, err = controller_start(&c, nil, nil)
	expect_ev(t, ev, .None, 0)
	expect_state(t, &c, .Pending, 3, 3, 0)
}

@(test)
invalid_polygons_and_missing_samples :: proc(t: ^testing.T) {
	c: Controller
	controller_init(&c, context.allocator)
	defer controller_destroy(&c)
	// Missing bounds skip start and move.
	ev, err := controller_start(&c, nil, nil)
	testing.expect_value(t, err, Error.None)
	expect_ev(t, ev, .None, 0)
	expect_state(t, &c, .Idle, 0, 0, 0)
	testing.expect_value(t, controller_move(&c, Point{1, 1}), Error.None)
	expect_state(t, &c, .Idle, 0, 0, 0)
	// One sample, no release sample.
	_, _ = controller_start(&c, Point{0, 0}, nil)
	_ = controller_move(&c, nil)
	expect_state(t, &c, .Drawing, 1, 1, 0)
	ev, _ = controller_release(&c, nil, Surface{})
	expect_ev(t, ev, .Cancelled, 1, .Invalid_Polygon)
	expect_state(t, &c, .Idle, 1, 0, 0)
	// Two samples with a release sample reach three and wait.
	_, _ = controller_start(&c, Point{0, 0}, nil)
	ev, _ = controller_release(&c, Point{1, 0}, Surface{})
	expect_ev(t, ev, .Cancelled, 2, .Invalid_Polygon)
	_, _ = controller_start(&c, Point{0, 0}, nil)
	_ = controller_move(&c, Point{1, 0})
	ev, _ = controller_release(&c, Point{0, 1}, Surface{})
	expect_ev(t, ev, .None, 0)
	expect_state(t, &c, .Pending, 3, 3, 0)
	// Three samples with the release sample omitted still release.
	_ = controller_escape(&c)
	_, _ = controller_start(&c, Point{0, 0}, nil)
	_ = controller_move(&c, Point{1, 0})
	_ = controller_move(&c, Point{0, 1})
	ev, _ = controller_release(&c, nil, Surface{})
	expect_ev(t, ev, .None, 0)
	expect_state(t, &c, .Pending, 4, 3, 0)
	// A release while Idle is a duplicate and does nothing.
	_ = controller_escape(&c)
	ev, _ = controller_release(&c, Point{1, 1}, Surface{})
	expect_ev(t, ev, .None, 0)
}

@(test)
token_exhaustion_is_atomic :: proc(t: ^testing.T) {
	c: Controller
	controller_init(&c, context.allocator)
	defer controller_destroy(&c)
	c.token = max(u64)
	ev, err := controller_start(&c, Point{0, 0}, nil)
	testing.expect_value(t, err, Error.Overflow)
	expect_ev(t, ev, .None, 0)
	expect_state(t, &c, .Idle, max(u64), 0, 0)
	c.token = max(u64) - 1
	_, err = controller_start(&c, Point{3, 4}, nil)
	testing.expect_value(t, err, Error.None)
	expect_state(t, &c, .Drawing, max(u64), 1, 0)
	// The live stroke survives the failed replacement.
	_, err = controller_start(&c, Point{9, 9}, nil)
	testing.expect_value(t, err, Error.Overflow)
	expect_state(t, &c, .Drawing, max(u64), 1, 0)
	testing.expect_value(t, controller_points(&c)[0], Point{3, 4})
}

// A failed replacement of a Pending stroke returns no Stale_Layout event and
// leaves that stroke Pending, intact and still able to emit once.
@(test)
failed_replacement_of_pending_is_atomic :: proc(t: ^testing.T) {
	fx := fx_make()
	fs: Fail_State
	c: Controller
	controller_init(&c, fail_allocator(&fs))
	defer controller_destroy(&c)
	begin(t, &c)
	_, err := controller_release(&c, Point{100, 100}, Surface{})
	testing.expect_value(t, err, Error.None)
	expect_state(t, &c, .Pending, 1, 3, 0)
	_, _ = controller_tick(&c, 1, Surface{}) // ticks = 1

	// OOM while allocating the replacement buffer.
	fs.fail_at = fs.count + 1
	ev, serr := controller_start(&c, Point{7, 7}, nil)
	testing.expect_value(t, serr, Error.Out_Of_Memory)
	expect_ev(t, ev, .None, 0)
	expect_state(t, &c, .Pending, 1, 3, 1)
	testing.expect_value(t, controller_points(&c)[2], Point{100, 100})

	// Token exhaustion while Pending.
	c.token = max(u64)
	ev, serr = controller_start(&c, Point{7, 7}, nil)
	testing.expect_value(t, serr, Error.Overflow)
	expect_ev(t, ev, .None, 0)
	expect_state(t, &c, .Pending, max(u64), 3, 1)

	// The surviving stroke still completes exactly once, for its own token.
	c.token = 1
	ev, serr = controller_publish(&c, 1, surf(3, fx.one[:], 3, fx.b1[:]))
	testing.expect_value(t, serr, Error.None)
	expect_ev(t, ev, .Emitted, 1)
	selection_destroy(&ev.selection)
	ev, _ = controller_publish(&c, 1, surf(3, fx.one[:], 3, fx.b1[:]))
	expect_ev(t, ev, .None, 0)
	testing.expect_value(t, fs.live, 0)
}

// An emitted Selection owns its memory independently of the controller and
// of every input: destroying the controller first must not invalidate it.
@(test)
selection_outlives_controller_and_inputs :: proc(t: ^testing.T) {
	fs: Fail_State
	a := fail_allocator(&fs)
	text := make([]u8, 9)
	copy(text, "One. Two.")
	targets := []Target{text_target(7, 0, 1, Box{60, 10, 70, 20})}
	blocks := []Block{{7, string(text)}}
	c: Controller
	controller_init(&c, a)
	begin(t, &c)
	ev, err := controller_release(&c, Point{100, 100}, surf(1, targets, 1, blocks))
	testing.expect_value(t, err, Error.None)
	expect_ev(t, ev, .Emitted, 1)
	controller_destroy(&c)
	for i in 0 ..< len(text) {
		text[i] = 'X' // the source block is gone/overwritten
	}
	delete(text)
	testing.expect_value(t, ev.selection.text, "One.")
	testing.expect_value(t, len(ev.selection.ranges), 1)
	testing.expect_value(t, ev.selection.ranges[0], Text_Range{7, 0, 4})
	testing.expect_value(t, ev.selection.crop, Box{60, 10, 70, 20})
	testing.expect(t, fs.live > 0)
	selection_destroy(&ev.selection)
	testing.expect_value(t, fs.live, 0)
	selection_destroy(&ev.selection) // idempotent
	testing.expect_value(t, fs.live, 0)
}

// Failing every allocation once, retrying the same call, must yield the
// same final selection as the clean run, with nothing left alive.
retry_scenario :: proc(t: ^testing.T, fs: ^Fail_State, pending_first: bool, loc := #caller_location) -> (errors: int) {
	fx := fx_make()
	a := fail_allocator(fs)
	c: Controller
	controller_init(&c, a)
	defer controller_destroy(&c)
	good := surf(1, fx.one[:], 1, fx.b1[:])
	for {
		_, err := controller_start(&c, Point{0, 0}, nil)
		if err == .None {
			break
		}
		testing.expect_value(t, err, Error.Out_Of_Memory, loc)
		testing.expect_value(t, c.phase, Phase.Idle, loc)
		errors += 1
	}
	for y in 0 ..< 12 {
		for {
			before := len(controller_points(&c))
			err := controller_move(&c, Point{100, i32(y)})
			if err == .None {
				break
			}
			testing.expect_value(t, err, Error.Out_Of_Memory, loc)
			testing.expect_value(t, len(controller_points(&c)), before, loc) // atomic growth
			errors += 1
		}
	}
	release_surface := Surface{} if pending_first else good
	ev: Event
	for {
		before := len(controller_points(&c))
		err: Error
		ev, err = controller_release(&c, Point{100, 100}, release_surface)
		if err == .None {
			break
		}
		testing.expect_value(t, err, Error.Out_Of_Memory, loc)
		testing.expect_value(t, c.phase, Phase.Drawing, loc)
		testing.expect_value(t, len(controller_points(&c)), before, loc) // endpoint appended exactly once on retry
		errors += 1
	}
	if pending_first {
		testing.expect_value(t, ev.kind, Event_Kind.None, loc)
		testing.expect_value(t, c.phase, Phase.Pending, loc)
		for {
			err: Error
			ev, err = controller_publish(&c, 1, good)
			if err == .None {
				break
			}
			testing.expect_value(t, err, Error.Out_Of_Memory, loc)
			testing.expect_value(t, c.phase, Phase.Pending, loc)
			testing.expect_value(t, c.ticks, u8(0), loc)
			errors += 1
		}
	}
	testing.expect_value(t, ev.kind, Event_Kind.Emitted, loc)
	testing.expect_value(t, ev.selection.text, "One.", loc)
	selection_destroy(&ev.selection)
	return errors
}

@(test)
every_allocation_failure_retries_cleanly :: proc(t: ^testing.T) {
	modes := [2]bool{false, true}
	for pending_first in modes {
		probe: Fail_State
		testing.expect_value(t, retry_scenario(t, &probe, pending_first), 0)
		testing.expect_value(t, probe.live, 0)
		total := probe.count
		testing.expect(t, total >= 6)
		for fail in 1 ..= total {
			s: Fail_State
			s.fail_at = fail
			testing.expect_value(t, retry_scenario(t, &s, pending_first), 1)
			testing.expect_value(t, s.live, 0)
		}
	}
}

@(test)
hard_errors_preserve_pending_and_tick_budget :: proc(t: ^testing.T) {
	fx := fx_make()
	fs: Fail_State
	c: Controller
	controller_init(&c, fail_allocator(&fs))
	defer controller_destroy(&c)
	good := surf(1, fx.one[:], 1, fx.b1[:])
	begin(t, &c)
	// A release failing inside extraction restores Drawing with 2 samples.
	fs.fail_at = fs.count + 1
	ev, err := controller_release(&c, Point{100, 100}, good)
	testing.expect_value(t, err, Error.Out_Of_Memory)
	expect_ev(t, ev, .None, 0)
	expect_state(t, &c, .Drawing, 1, 2, 0)
	// Retrying appends the endpoint exactly once.
	ev, err = controller_release(&c, Point{100, 100}, Surface{})
	expect_state(t, &c, .Pending, 1, 3, 0)
	ev, _ = controller_tick(&c, 1, Surface{})
	expect_state(t, &c, .Pending, 1, 3, 1)
	// A hard error on the final tick neither cancels nor spends the budget.
	fs.fail_at = fs.count + 1
	ev, err = controller_tick(&c, 1, good)
	testing.expect_value(t, err, Error.Out_Of_Memory)
	expect_ev(t, ev, .None, 0)
	expect_state(t, &c, .Pending, 1, 3, 1)
	fs.fail_at = fs.count + 1
	ev, err = controller_publish(&c, 1, good)
	testing.expect_value(t, err, Error.Out_Of_Memory)
	expect_state(t, &c, .Pending, 1, 3, 1)
	ev, err = controller_tick(&c, 1, good)
	testing.expect_value(t, err, Error.None)
	expect_ev(t, ev, .Emitted, 1)
	selection_destroy(&ev.selection)
	// A failed replacement leaves the old stroke usable.
	begin(t, &c)
	fs.fail_at = fs.count + 1
	_, err = controller_start(&c, Point{7, 7}, nil)
	testing.expect_value(t, err, Error.Out_Of_Memory)
	expect_state(t, &c, .Drawing, 2, 2, 0)
	// Growth failure keeps the existing samples.
	for _ in 0 ..< 6 {
		_ = controller_move(&c, Point{1, 1})
	}
	expect_state(t, &c, .Drawing, 2, 8, 0)
	fs.fail_at = fs.count + 1
	testing.expect_value(t, controller_move(&c, Point{2, 2}), Error.Out_Of_Memory)
	expect_state(t, &c, .Drawing, 2, 8, 0)
	testing.expect_value(t, controller_move(&c, Point{2, 2}), Error.None)
	expect_state(t, &c, .Drawing, 2, 9, 0)
}

@(test)
destroy_live_controller_releases_without_event :: proc(t: ^testing.T) {
	fs: Fail_State
	{
		c: Controller
		controller_init(&c, fail_allocator(&fs))
		begin(t, &c)
		controller_destroy(&c)
		testing.expect_value(t, c.phase, Phase.Idle)
		testing.expect_value(t, c.token, u64(0))
	}
	{
		c: Controller
		controller_init(&c, fail_allocator(&fs))
		begin(t, &c)
		_, _ = controller_release(&c, Point{100, 100}, Surface{})
		testing.expect_value(t, c.phase, Phase.Pending)
		controller_destroy(&c)
	}
	testing.expect_value(t, fs.live, 0)
}

@(test)
window_points_round_half_away_and_saturate :: proc(t: ^testing.T) {
	p, ok := local_point_from_window(10.5, -10.5, 0, 0)
	testing.expect(t, ok)
	testing.expect_value(t, p, Point{11, -11})
	p, ok = local_point_from_window(0.5, -0.5, 0, 0)
	testing.expect_value(t, p, Point{1, -1})
	p, ok = local_point_from_window(2.5, -2.5, 0, 0)
	testing.expect_value(t, p, Point{3, -3})
	p, ok = local_point_from_window(2.49, -2.49, 0, 0)
	testing.expect_value(t, p, Point{2, -2})
	// The classic floor(x + 0.5) trap: just below one half rounds down.
	p, ok = local_point_from_window(0.49999999999999994, -0.49999999999999994, 0, 0)
	testing.expect_value(t, p, Point{0, 0})
	// The bounds origin is subtracted before rounding; outside points stay.
	p, ok = local_point_from_window(100.25, 40.75, 120.5, 10.5)
	testing.expect_value(t, p, Point{-20, 30}) // -20.25 -> -20, 30.25 -> 30
	p, ok = local_point_from_window(-1e18, 1e18, 0, 0)
	testing.expect(t, ok)
	testing.expect_value(t, p, Point{min(i32), max(i32)})
	_, ok = local_point_from_window(math.nan_f64(), 0, 0, 0)
	testing.expect(t, !ok)
	_, ok = local_point_from_window(0, math.inf_f64(1), 0, 0)
	testing.expect(t, !ok)
	_, ok = local_point_from_window(0, 0, math.inf_f64(-1), 0)
	testing.expect(t, !ok)
	// Integers widen before subtracting.
	testing.expect_value(t, local_point_from_integers(i64(min(i32)), 5, i64(max(i32)), 2), Point{min(i32), 3})
	testing.expect_value(t, local_point_from_integers(max(i64), min(i64), min(i64), max(i64)), Point{max(i32), min(i32)})
}
