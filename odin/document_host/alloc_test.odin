#+test
package document_host

// Allocation fault sweep. A baseline run counts the recoverable allocations of one scenario
// (init, bind, UTF-16 index, selection, copy, entry refresh, replacement, destroy). Then every
// ordinal is failed in its own run. Each faulted run must reach the injected failure (the
// failing allocation is actually requested), tolerate it with a typed error or an unchanged
// result, retry from the actual state with the fault removed, finish with the expected document
// and leave no leak or bad free. The reliable map allocator is tracked separately.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:testing"

import dv "../document_view"
import "../stream"

Faulty :: struct {
	inner:   runtime.Allocator,
	count:   int, // allocation requests seen (alloc and resize)
	fail_at: int, // 1-based ordinal to fail, 0 never
	hit:     bool,
	enabled: bool,
}

faulty_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	f := (^Faulty)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.enabled {
			f.count += 1
			if f.count == f.fail_at {
				f.hit = true
				return nil, .Out_Of_Memory
			}
		}
	}
	return f.inner.procedure(f.inner.data, mode, size, alignment, old, old_size, loc)
}

faulty_allocator :: proc(f: ^Faulty) -> runtime.Allocator {
	return runtime.Allocator{procedure = faulty_proc, data = f}
}

Outcome :: struct {
	failures:  int, // operations that returned an error while the fault was armed
	oom:       int, // of those, Out_Of_Memory
	final_ok:  bool,
	text_ok:   bool,
	retries_ok: bool,
}

SCENARIO_TEXT :: "こんにちは😀\nWorld"

// run_scenario drives the operations; an operation that fails is retried once with the fault
// disarmed, so the end state is always the full scenario.
run_scenario :: proc(f: ^Faulty, map_a: runtime.Allocator, sink: ^Recorder) -> (out: Outcome) {
	h: Host
	out.retries_ok = true
	// Init is unarmed first only if it cannot fail; a faulted init is retried.
	cfg := Config{allocator = faulty_allocator(f), map_allocator = map_a, sink = {sink, record}}
	e := host_init(&h, cfg)
	if e != .None {
		out.failures += 1
		if e == .Out_Of_Memory {
			out.oom += 1
		}
		f.enabled = false
		if host_init(&h, cfg) != .None {
			return
		}
		f.enabled = true
	}
	defer host_destroy(&h)

	step :: proc(f: ^Faulty, out: ^Outcome, r: Result, retry: proc(rawptr) -> Result, user: rawptr) {
		if r.err == .None {
			return
		}
		out.failures += 1
		if r.err == .Out_Of_Memory {
			out.oom += 1
		}
		was := f.enabled
		f.enabled = false
		if retry(user).err != .None {
			out.retries_ok = false
		}
		f.enabled = was
	}

	Bind :: struct {
		h:    ^Host,
		src:  dv.Source,
	}
	do_bind :: proc(user: rawptr) -> Result {
		b := (^Bind)(user)
		return bind(b.h, b.src)
	}
	b1 := Bind{&h, dv.Text_Source{text = SCENARIO_TEXT}}
	step(f, &out, bind(&h, b1.src), do_bind, &b1)
	_ = dispatch(&h, Focus(true))

	// Builds the UTF-16 index, which allocates.
	n, ne := length16(&h)
	if ne != .None {
		out.failures += 1
		if ne == .Out_Of_Memory {
			out.oom += 1
		}
		was := f.enabled
		f.enabled = false
		n, ne = length16(&h)
		if ne != .None {
			out.retries_ok = false
		}
		f.enabled = was
	}
	_ = n
	sr := set_selection16(&h, {2, 3}, false)
	if sr.err != .None {
		out.failures += 1
		if sr.err == .Out_Of_Memory {
			out.oom += 1
		}
		was := f.enabled
		f.enabled = false
		if set_selection16(&h, {2, 3}, false).err != .None {
			out.retries_ok = false
		}
		f.enabled = was
	}
	copy_result := dispatch(&h, Key_Input{rune = 'c', cmd = true})
	if copy_result.err != .None || !copy_result.copied || sink.calls != 1 || recorded(sink) != "にちは" {
		out.retries_ok = false
	}

	entries := [2]stream.Entry_View{{id = 1, role = .User, content = "one"}, {id = 2, role = .Assistant, content = "two"}}
	b2 := Bind{&h, dv.Source(entries[:])}
	step(f, &out, bind(&h, b2.src), do_bind, &b2)
	rr := refresh_entries(&h, entries[:], 1)
	if rr.err != .None {
		out.failures += 1
		if rr.err == .Out_Of_Memory {
			out.oom += 1
		}
		was := f.enabled
		f.enabled = false
		if refresh_entries(&h, entries[:], 1).err != .None {
			out.retries_ok = false
		}
		f.enabled = was
	}
	b3 := Bind{&h, dv.Text_Source{text = "second 😀"}}
	step(f, &out, bind(&h, b3.src), do_bind, &b3)

	f.enabled = false
	body, ok := text(&h)
	out.text_ok = ok && body == "second 😀"
	out.final_ok = out.text_ok && out.retries_ok
	return
}

@(test)
allocation_fault_sweep_every_ordinal :: proc(t: ^testing.T) {
	// Baseline.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	mtrack: mem.Tracking_Allocator
	mem.tracking_allocator_init(&mtrack, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	defer mem.tracking_allocator_destroy(&mtrack)

	f := Faulty {
		inner   = mem.tracking_allocator(&track),
		enabled = true,
	}
	sink: Recorder
	base := run_scenario(&f, mem.tracking_allocator(&mtrack), &sink)
	total := f.count
	testing.expect_value(t, base.failures, 0)
	testing.expect(t, base.final_ok, "baseline reaches the final document")
	testing.expect(t, total > 8, "baseline performs a meaningful number of allocations")
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	testing.expect_value(t, len(mtrack.allocation_map), 0)
	testing.expect_value(t, sink.calls, 1)

	reached, with_error, oom_total := 0, 0, 0
	for k in 1 ..= total {
		tr: mem.Tracking_Allocator
		mem.tracking_allocator_init(&tr, context.allocator)
		mt: mem.Tracking_Allocator
		mem.tracking_allocator_init(&mt, context.allocator)
		ff := Faulty {
			inner   = mem.tracking_allocator(&tr),
			fail_at = k,
			enabled = true,
		}
		rec: Recorder
		out := run_scenario(&ff, mem.tracking_allocator(&mt), &rec)
		if ff.hit {
			reached += 1
		}
		if out.failures > 0 {
			with_error += 1
		}
		oom_total += out.oom
		testing.expectf(t, ff.hit, "ordinal %d was never requested", k)
		testing.expectf(t, out.oom > 0, "ordinal %d: injected out-of-memory was not surfaced", k)
		testing.expectf(t, out.final_ok, "ordinal %d: final document differs after retry", k)
		testing.expectf(t, len(tr.allocation_map) == 0, "ordinal %d leaked %d allocations", k, len(tr.allocation_map))
		testing.expectf(t, len(tr.bad_free_array) == 0, "ordinal %d bad frees", k)
		testing.expectf(t, len(mt.allocation_map) == 0, "ordinal %d leaked map allocations", k)
		testing.expectf(t, len(mt.bad_free_array) == 0, "ordinal %d map bad frees", k)
		testing.expectf(t, rec.calls == 1, "ordinal %d: expected one copy callback, got %d", k, rec.calls)
		mem.tracking_allocator_destroy(&tr)
		mem.tracking_allocator_destroy(&mt)
	}
	testing.expect_value(t, reached, total)
	testing.expect_value(t, with_error, total)
	testing.expect(t, oom_total >= total, "every injected failure surfaced as Out_Of_Memory")
	fmt.printfln("document_host allocation: baseline=%d reached=%d surfaced=%d oom=%d leaks=0 bad_frees=0", total, reached, with_error, oom_total)
}
