#+test
package document_view

import "core:testing"
import "../lasso"

// Allocation fault sweep for the controller storage that start, move and
// release grow inside the lasso controller (design: "allocation failure"). The
// view's allocator is the controller's allocator, so a Fault wrapper whose
// budget is lowered after the frame is published fails exactly the controller
// and extraction allocations: the first sample buffer (start), the growth at
// the ninth sample (move or release) and the selection built by release.
//
// For every budget and both growth sites each failure must be Out_Of_Memory,
// must leave the previous stroke state unchanged, and a retry with room must
// finish the very same gesture with exactly one Emitted event carrying media
// [42]. The harness fails the test on any leak or bad free.

// Perimeter samples of the square (-5,-5)..(30,30); the last sample closes it.
perimeter := [9]lasso.Point {
	{-5, -5}, {5, -5}, {15, -5}, {25, -5}, {30, -5}, {30, 5}, {30, 15}, {30, 25}, {30, 30},
}

@(private = "file")
Sweep_Count :: struct {
	start_oom, move_oom, release_oom: int,
}

@(private = "file")
restore :: proc(f: ^Fault) {
	f.budget = max(int)
	f.calls = 0
}

@(private = "file")
sweep_once :: proc(t: ^testing.T, budget, moves: int, c: ^Sweep_Count) {
	f := Fault {
		backing = context.allocator,
		budget  = max(int),
	}
	v: View
	testing.expect_value(t, init(&v, fault_allocator(&f)), Error.None)
	defer destroy(&v)
	_, serr := set_source(&v, ab_feed[:])
	testing.expect_value(t, serr, Error.None)
	l := live_of(&v, 1, 1)
	media := [1]Media{{id = 42, box = {0, 0, 10, 10}}}
	_, perr := publish(&v, l, Pass{live = l, media = media[:]})
	testing.expect_value(t, perr, Error.None)

	f.calls = 0
	f.budget = budget

	_, err := start(&v, perimeter[0], l)
	if err != .None {
		c.start_oom += 1
		testing.expect_value(t, err, Error.Out_Of_Memory)
		// the old (idle) state is untouched
		testing.expect_value(t, stroke(&v), Stroke{})
		restore(&f)
		_, err = start(&v, perimeter[0], l)
	}
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, stroke(&v), Stroke{phase = .Drawing, token = 1})

	for i in 1 ..= moves {
		merr := move(&v, perimeter[i])
		if merr != .None {
			c.move_oom += 1
			testing.expect_value(t, merr, Error.Out_Of_Memory)
			testing.expect_value(t, stroke(&v), Stroke{phase = .Drawing, token = 1})
			restore(&f)
			merr = move(&v, perimeter[i])
		}
		testing.expect_value(t, merr, Error.None)
	}

	last := perimeter[8]
	ev, rerr := release(&v, last, l)
	if rerr != .None {
		c.release_oom += 1
		testing.expect_value(t, rerr, Error.Out_Of_Memory)
		testing.expect_value(t, ev.kind, lasso.Event_Kind.None)
		// Drawing again with the samples as before: the endpoint is appended once
		testing.expect_value(t, stroke(&v), Stroke{phase = .Drawing, token = 1})
		restore(&f)
		ev, rerr = release(&v, last, l)
	}
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.Emitted)
	testing.expect_value(t, ev.token, u64(1))
	testing.expect_value(t, len(ev.selection.media), 1)
	if len(ev.selection.media) == 1 {
		testing.expect_value(t, ev.selection.media[0], u64(42))
	}
	testing.expect_value(t, len(ev.selection.ranges), 0)
	sel := ev.selection
	lasso.selection_destroy(&sel)
	testing.expect_value(t, stroke(&v), Stroke{phase = .Idle, token = 1})
}

// A Pending stroke whose frame is published later: a hard extraction failure
// inside retry (a publication notification) or tick (a frame tick) must leave
// the stroke Pending with its samples and tick budget unchanged, deliver
// nothing, and a following call with room emits the selection exactly once.
@(private = "file")
pending_sweep_once :: proc(t: ^testing.T, budget: int, use_tick: bool, oom: ^int) {
	f := Fault {
		backing = context.allocator,
		budget  = max(int),
	}
	v: View
	testing.expect_value(t, init(&v, fault_allocator(&f)), Error.None)
	defer destroy(&v)
	_, serr := set_source(&v, ab_feed[:])
	testing.expect_value(t, serr, Error.None)

	// No frame exists yet: the release is Pending with nine samples.
	_, e0 := start(&v, perimeter[0], nil)
	testing.expect_value(t, e0, Error.None)
	for i in 1 ..= 7 {
		testing.expect_value(t, move(&v, perimeter[i]), Error.None)
	}
	rev, rerr := release(&v, perimeter[8], nil)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, rev.kind, lasso.Event_Kind.None)
	testing.expect_value(t, stroke(&v), Stroke{phase = .Pending, token = 1})

	ticks: u8
	if use_tick {
		tev, terr := tick(&v, 1, nil) // first miss spends one tick
		testing.expect_value(t, terr, Error.None)
		testing.expect_value(t, tev.kind, lasso.Event_Kind.None)
		ticks = 1
	}
	want := Stroke {
		phase = .Pending,
		token = 1,
		ticks = ticks,
	}
	testing.expect_value(t, stroke(&v), want)

	l := live_of(&v, 1, 1)
	media := [1]Media{{id = 42, box = {0, 0, 10, 10}}}
	_, perr := publish(&v, l, Pass{live = l, media = media[:]})
	testing.expect_value(t, perr, Error.None)

	f.calls = 0
	f.budget = budget
	ev: lasso.Event
	err: Error
	if use_tick {
		ev, err = tick(&v, 1, l)
	} else {
		ev, err = retry(&v, 1, l)
	}
	if err != .None {
		oom^ += 1
		testing.expect_value(t, err, Error.Out_Of_Memory)
		testing.expect_value(t, ev.kind, lasso.Event_Kind.None)
		testing.expect_value(t, stroke(&v), want)
		restore(&f)
		if use_tick {
			ev, err = tick(&v, 1, l)
		} else {
			ev, err = retry(&v, 1, l)
		}
	}
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.Emitted)
	testing.expect_value(t, ev.token, u64(1))
	testing.expect_value(t, len(ev.selection.media), 1)
	if len(ev.selection.media) == 1 {
		testing.expect_value(t, ev.selection.media[0], u64(42))
	}
	sel := ev.selection
	lasso.selection_destroy(&sel)
	testing.expect_value(t, stroke(&v), Stroke{phase = .Idle, token = 1})

	// exactly once: a further delivery for the same token is silent
	again, aerr := retry(&v, 1, l)
	testing.expect_value(t, aerr, Error.None)
	testing.expect_value(t, again.kind, lasso.Event_Kind.None)
}

@(test)
controller_pending_extraction_fault_sweep :: proc(t: ^testing.T) {
	retry_oom, tick_oom: int
	for budget in 0 ..< 8 {
		pending_sweep_once(t, budget, false, &retry_oom)
		pending_sweep_once(t, budget, true, &tick_oom)
	}
	testing.expect(t, retry_oom > 0, "the extraction inside retry was failed at least once")
	testing.expect(t, tick_oom > 0, "the extraction inside tick was failed at least once")
}

@(test)
controller_growth_and_extraction_fault_sweep :: proc(t: ^testing.T) {
	c: Sweep_Count
	// 7 moves: the release appends the ninth sample (growth inside release);
	// 8 moves: the growth happens inside move.
	for moves in ([2]int{7, 8}) {
		for budget in 0 ..< 14 {
			sweep_once(t, budget, moves, &c)
		}
	}
	testing.expect(t, c.start_oom > 0, "the start allocation was failed at least once")
	testing.expect(t, c.move_oom > 0, "the growth inside move was failed at least once")
	testing.expect(t, c.release_oom > 0, "the growth or extraction inside release was failed at least once")
}
