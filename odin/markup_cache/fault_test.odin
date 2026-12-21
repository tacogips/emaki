#+test
package markup_cache

// Allocation-failure ordinal sweeps. Each run owns a tracking allocator wrapped
// by the fault-injecting Test_Alloc; setup is unarmed, so every ordinal of the
// operation under test is failed exactly once. Every run must return exactly
// Out_Of_Memory with a zero result, leave no registered operation, active
// flight or pin, free everything, and let a fresh call succeed.

import "core:mem"
import "core:testing"
import m "../markup"

Scenario :: enum {
	Cold_Page,
	Cold_Two_Pages,
	Hit,
	Rejected,
	Temporary,
	Text_Inline,
}

Report :: struct {
	first, second: Failure,
	count:         int,
	injected:      bool,
	zero_result:   bool,
	quiescent:     bool,
	leaks, bad:    int,
}

run_scenario :: proc(sc: Scenario, fail_at: int) -> (rep: Report) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta: Test_Alloc
	a := test_alloc(&ta, mem.tracking_allocator(&track))
	c: Cache
	if init(&c, a) != .None {
		rep.first = .Out_Of_Memory
		return
	}
	src := "$`x`" if sc == .Text_Inline else "a"
	format := m.Format.Djot if sc == .Text_Inline else m.Format.Typst
	d, _ := m.parse(src, a, format)
	png1 := [?]u8{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1}
	png2 := [?]u8{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 2, 2}
	two := [2]m.Page{{png = png1[:], width = 4, height = 3}, {png = png2[:], width = 5, height = 6}}
	h := Host {
		marker = 2,
		status = .Pages,
	}
	p := Provider {
		identity   = 1,
		generation = 1,
		data       = &h,
		typeset    = host_invoke,
	}
	#partial switch sc {
	case .Cold_Two_Pages:
		h.use_reply = true
		h.reply = m.Reply {
			status = .Pages,
			pages  = two[:],
		}
	case .Rejected:
		h.outcome = .Worker_Failed
	case .Temporary:
		h.outcome = .Temporary
	case .Text_Inline:
		h.status = .Text
		h.text = "formula"
		p.inline_math = host_invoke
	case .Hit:
		r0, f0 := render(&c, &d, 0, p)
		_ = f0
		m.result_destroy(&r0)
	}
	arm(&ta, fail_at)
	r, f := render(&c, &d, 0, p)
	rep.count, rep.injected = disarm(&ta)
	rep.first = f
	rep.zero_result = f == .None || r.storage == nil
	m.result_destroy(&r)
	r2, f2 := render(&c, &d, 0, p) // progress after every recoverable failure
	rep.second = f2
	m.result_destroy(&r2)
	st := c.state
	rep.quiescent = st.ops == 0 && st.active == nil && st.pins == 0
	m.destroy(&d)
	destroy(&c)
	rep.leaks = len(track.allocation_map)
	rep.bad = len(track.bad_free_array)
	return
}

sweep :: proc(t: ^testing.T, sc: Scenario) {
	base := run_scenario(sc, 0)
	testing.expect_value(t, base.first, Failure.None)
	testing.expect_value(t, base.second, Failure.None)
	testing.expect_value(t, base.leaks, 0)
	testing.expect_value(t, base.bad, 0)
	testing.expect(t, base.count > 0, "the operation allocates")
	for n in 1 ..= base.count {
		r := run_scenario(sc, n)
		testing.expect(t, r.injected, "the failure was injected")
		testing.expect_value(t, r.first, Failure.Out_Of_Memory)
		testing.expect(t, r.zero_result, "errors return a zero owner")
		testing.expect_value(t, r.second, Failure.None)
		testing.expect(t, r.quiescent, "no registered operation, flight or pin remains")
		testing.expect_value(t, r.leaks, 0)
		testing.expect_value(t, r.bad, 0)
	}
	past := run_scenario(sc, base.count + 1) // the ordinal after the last allocation
	testing.expect(t, !past.injected)
	testing.expect_value(t, past.first, Failure.None)
	testing.expect_value(t, past.leaks, 0)
}

@(test)
fault_sweep_cold_single_page :: proc(t: ^testing.T) {
	sweep(t, .Cold_Page)
}

@(test)
fault_sweep_cold_two_pages :: proc(t: ^testing.T) {
	sweep(t, .Cold_Two_Pages)
}

@(test)
fault_sweep_warm_hit :: proc(t: ^testing.T) {
	sweep(t, .Hit)
}

@(test)
fault_sweep_negative_fallback :: proc(t: ^testing.T) {
	sweep(t, .Rejected)
}

@(test)
fault_sweep_temporary_failure :: proc(t: ^testing.T) {
	sweep(t, .Temporary)
}

@(test)
fault_sweep_inline_text :: proc(t: ^testing.T) {
	sweep(t, .Text_Inline)
}

@(test)
fault_init_failure_leaves_a_zero_handle_and_retries :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta: Test_Alloc
	a := test_alloc(&ta, mem.tracking_allocator(&track))
	c: Cache
	arm(&ta, 1)
	testing.expect_value(t, init(&c, a), Failure.Out_Of_Memory)
	_, injected := disarm(&ta)
	testing.expect(t, injected)
	testing.expect(t, c.state == nil)
	testing.expect_value(t, init(&c, a), Failure.None)
	testing.expect_value(t, destroy(&c), Failure.None)
	testing.expect_value(t, len(track.allocation_map), 0)
}

// ---- threaded sweeps -----------------------------------------------------------

// The leader is parked in the host, the flight is invalidated, and only then
// is the allocator armed: every allocation of the stale leader's unwind (the
// dummy Unsupported result: header plus nonempty fallback buffer) is failed
// once. The transport error must survive each failure.
unwind_scenario :: proc(fail_at: int) -> (rep: Report) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta: Test_Alloc
	a := test_alloc(&ta, mem.tracking_allocator(&track))
	c: Cache
	if init(&c, a) != .None {
		rep.first = .Out_Of_Memory
		return
	}
	d, _ := m.parse("a", a, .Typst)
	h := Host {
		marker = 2,
		status = .Pages,
		park   = true,
	}
	leader := Job {
		c = &c,
		d = &d,
		p = prov(&h),
	}
	start(&leader)
	entered := host_entered(&h)
	if entered {
		_ = invalidate(&c)
		arm(&ta, fail_at)
		release(&h)
		_ = finished(&leader)
	}
	rep.count, rep.injected = disarm(&ta)
	if entered {
		rep.first = leader.failure
		rep.zero_result = leader.failure != .None
	} else {
		rep.first = .Busy
		release(&h)
	}
	join(&leader)
	h.park = false
	r2, f2 := render(&c, &d, 0, prov(&h)) // progress after the stale flight
	rep.second = f2
	m.result_destroy(&r2)
	st := c.state
	rep.quiescent = st.ops == 0 && st.active == nil && st.pins == 0
	m.destroy(&d)
	destroy(&c)
	rep.leaks = len(track.allocation_map)
	rep.bad = len(track.bad_free_array)
	return
}

@(test)
fault_sweep_stale_unwind_dummy :: proc(t: ^testing.T) {
	base := unwind_scenario(0)
	testing.expect_value(t, base.first, Failure.Cancelled)
	testing.expect_value(t, base.second, Failure.None)
	testing.expect_value(t, base.leaks, 0)
	testing.expect_value(t, base.bad, 0)
	testing.expect(t, base.count >= 1, "the stale unwind allocates")
	for n in 1 ..= base.count {
		r := unwind_scenario(n)
		testing.expect(t, r.injected, "the failure was injected")
		testing.expect_value(t, r.first, Failure.Cancelled)
		testing.expect(t, r.zero_result, "errors return a zero owner")
		testing.expect_value(t, r.second, Failure.None)
		testing.expect(t, r.quiescent, "no registered operation, flight or pin remains")
		testing.expect_value(t, r.leaks, 0)
		testing.expect_value(t, r.bad, 0)
	}
	past := unwind_scenario(base.count + 1) // the ordinal after the last allocation
	testing.expect(t, !past.injected)
	testing.expect_value(t, past.first, Failure.Cancelled)
	testing.expect_value(t, past.leaks, 0)
}

// Leader and attached follower race for the single injected failure after
// the host is released, so the victim is scheduling-dependent but the
// aggregate is not: each caller sees None or Out_Of_Memory, at least one
// sees Out_Of_Memory, a fresh call then succeeds, and nothing leaks.
joined_scenario :: proc(fail_at: int) -> (rep: Report) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta: Test_Alloc
	a := test_alloc(&ta, mem.tracking_allocator(&track))
	c: Cache
	if init(&c, a) != .None {
		rep.first = .Out_Of_Memory
		return
	}
	d, _ := m.parse("a", a, .Typst)
	h := Host {
		marker = 2,
		status = .Pages,
		park   = true,
	}
	leader := Job {
		c = &c,
		d = &d,
		p = prov(&h),
	}
	follower := Job {
		c = &c,
		d = &d,
		p = prov(&h),
	}
	start(&leader)
	attached := false
	if host_entered(&h) {
		start(&follower)
		attached = await(&c, pred_two_attached)
	}
	if attached {
		arm(&ta, fail_at)
		release(&h)
		_ = finished(&leader)
		_ = finished(&follower)
	}
	rep.count, rep.injected = disarm(&ta)
	if attached {
		rep.first = leader.failure
		rep.second = follower.failure
		rep.zero_result = true
	} else {
		rep.first = .Busy
		release(&h)
	}
	join(&leader)
	join(&follower)
	h.park = false
	r2, f2 := render(&c, &d, 0, prov(&h)) // progress after the injected failure
	m.result_destroy(&r2)
	st := c.state
	rep.quiescent = f2 == .None && st.ops == 0 && st.active == nil && st.pins == 0
	m.destroy(&d)
	destroy(&c)
	rep.leaks = len(track.allocation_map)
	rep.bad = len(track.bad_free_array)
	return
}

@(test)
fault_sweep_joined_copies :: proc(t: ^testing.T) {
	base := joined_scenario(0)
	testing.expect_value(t, base.first, Failure.None)
	testing.expect_value(t, base.second, Failure.None)
	testing.expect_value(t, base.leaks, 0)
	testing.expect_value(t, base.bad, 0)
	testing.expect(t, base.count >= 1, "the joined copies allocate")
	for n in 1 ..= base.count {
		r := joined_scenario(n)
		testing.expect(t, r.injected, "the failure was injected")
		testing.expect(t, r.zero_result, "both callers finished")
		testing.expect(
			t,
			(r.first == .None || r.first == .Out_Of_Memory) &&
			(r.second == .None || r.second == .Out_Of_Memory),
			"only success or Out_Of_Memory",
		)
		testing.expect(t, r.first == .Out_Of_Memory || r.second == .Out_Of_Memory, "the failure reached a caller")
		testing.expect(t, r.quiescent, "no registered operation, flight or pin remains")
		testing.expect_value(t, r.leaks, 0)
		testing.expect_value(t, r.bad, 0)
	}
	past := joined_scenario(base.count + 1) // the ordinal after the last allocation
	testing.expect(t, !past.injected)
	testing.expect_value(t, past.first, Failure.None)
	testing.expect_value(t, past.second, Failure.None)
	testing.expect_value(t, past.leaks, 0)
}

// A warm-hit copy parked inside the allocator (exact PNG size) must not hold
// the index or the allocator mutex: invalidation and an unrelated cold
// render on another key finish while it is parked, and the pinned hit then
// completes from the entry it pinned before the invalidation.
@(test)
parked_copy_does_not_block_unrelated_render :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	ta: Test_Alloc
	a := test_alloc(&ta, mem.tracking_allocator(&track))
	c: Cache
	if !testing.expect_value(t, init(&c, a), Failure.None) {return}
	da, _ := m.parse("a", a, .Typst)
	db, _ := m.parse("b", a, .Typst)
	h := Host {
		marker = 2,
		status = .Pages,
	}
	p := Provider{identity = 1, generation = 1, data = &h, typeset = host_invoke}
	r0, f0 := render(&c, &da, 0, p)
	testing.expect_value(t, f0, Failure.None)
	m.result_destroy(&r0)
	hit := Job {
		c = &c,
		d = &da,
		p = p,
	}
	defer {
		release_gate(&ta)
		join(&hit)
	}
	arm_gate(&ta, 9) // the exact PNG size of the warm copy
	start(&hit)
	if !testing.expect(t, await_gate(&ta), "warm copy parked in the allocator") {return}
	testing.expect_value(t, invalidate(&c), Failure.None)
	h.marker = 3
	rb, fb := render(&c, &db, 0, p)
	testing.expect_value(t, fb, Failure.None)
	mk, _ := marker_of(&rb)
	testing.expect_value(t, mk, u8(3))
	m.result_destroy(&rb)
	release_gate(&ta)
	testing.expect(t, finished(&hit), "pinned hit completes after the gate opens")
	join(&hit)
	testing.expect_value(t, hit.failure, Failure.None)
	testing.expect_value(t, hit.marker, u8(2))
	testing.expect_value(t, h.calls, 2) // prime plus unrelated cold render; hit made no host call
	st := c.state
	testing.expect(t, st.ops == 0 && st.active == nil && st.pins == 0, "quiescent after release")
	m.destroy(&da)
	m.destroy(&db)
	testing.expect_value(t, destroy(&c), Failure.None)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
