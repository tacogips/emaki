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
