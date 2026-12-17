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
import "../heightmap"
import "../rich"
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

// A failed replacement of copied row geometry must retain both the old hit
// index and its ticket, including failure of the second allocation.
@(test)
row_install_allocation_failure_preserves_geometry :: proc(t: ^testing.T) {
	f := Faulty{inner = context.allocator}
	h: Host
	testing.expect_value(t, host_init(&h, Config{allocator = faulty_allocator(&f)}), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "ab"}).err, Error.None)
	old_stops := []Stop{{byte = 0, x = 0}, {byte = 2, x = 20}}
	old_rows := []Row{{y = 0, h = 10, start = 0, end = 2, stops = old_stops}}
	testing.expect_value(t, install_rows(&h, old_rows), Error.None)
	new_stops := []Stop{{byte = 0, x = 0}, {byte = 1, x = 20}, {byte = 2, x = 40}}
	new_rows := []Row{{y = 0, h = 10, start = 0, end = 2, stops = new_stops}}
	ticket, e := row_ticket(&h)
	testing.expect_value(t, e, Error.None)
	for ordinal in 1 ..= 2 {
		f.count, f.fail_at, f.hit, f.enabled = 0, ordinal, false, true
		err := install_rows_ticketed(&h, ticket, new_rows)
		f.enabled = false
		testing.expect_value(t, err, Error.Out_Of_Memory)
		testing.expect(t, f.hit)
		current, current_err := row_ticket(&h)
		testing.expect_value(t, current_err, Error.None)
		testing.expect_value(t, current, ticket)
		at, hit_err := hit(&h, 20, 5)
		testing.expect_value(t, hit_err, Error.None)
		testing.expect_value(t, at, uint(2))
	}
	testing.expect_value(t, install_rows_ticketed(&h, ticket, new_rows), Error.None)
	at, hit_err := hit(&h, 20, 5)
	testing.expect_value(t, hit_err, Error.None)
	testing.expect_value(t, at, uint(1))
}

// A failed initialization consumes its lifetime and leaves the handle reusable.
@(test)
failed_init_retires_lifetime :: proc(t: ^testing.T) {
	before: Host
	testing.expect_value(t, host_init(&before), Error.None)
	first := lifetime(&before)
	host_destroy(&before)

	f := Faulty{inner = context.allocator, fail_at = 1, enabled = true}
	h: Host
	testing.expect_value(t, host_init(&h, Config{allocator = faulty_allocator(&f)}), Error.Out_Of_Memory)
	testing.expect(t, f.hit)
	testing.expect_value(t, lifetime(&h), u64(0))
	f.enabled = false
	testing.expect_value(t, host_init(&h, Config{allocator = faulty_allocator(&f)}), Error.None)
	defer host_destroy(&h)
	// Other hosts may have minted IDs concurrently, so require a gap, not adjacency.
	testing.expect(t, lifetime(&h) > first && lifetime(&h) - first > 1)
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
run_scenario :: proc(t: ^testing.T, f: ^Faulty, map_a: runtime.Allocator, sink: ^Recorder) -> (out: Outcome) {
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

	step :: proc(f: ^Faulty, out: ^Outcome, h: ^Host, expected: string, had_text: bool, retry: proc(rawptr) -> Result, user: rawptr) {
		before, before_ok := snapshot(h)
		r := retry(user)
		if r.err == .None {
			return
		}
		// A failed replacement must leave the committed source and selection
		// intact, before the retry has a chance to hide a partial mutation.
		after, after_ok := snapshot(h)
		body, body_ok := text(h)
		if !before_ok || !after_ok || body_ok != had_text || (had_text && body != expected) ||
			after.source_epoch != before.source_epoch || after.version != before.version ||
			after.generation != before.generation || after.kind != before.kind ||
			after.selection != before.selection {
			out.retries_ok = false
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
	step(f, &out, &h, "", false, do_bind, &b1)
	focus_result := dispatch(&h, Focus(true))
	if focus_result.err != .None {
		out.retries_ok = false
	}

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
	// The retry must produce the actual UTF-16 length, not merely succeed.
	// Five Japanese scalars, one surrogate pair, LF, and five ASCII scalars.
	if ne != .None || n != 13 {
		out.retries_ok = false
	}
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
	step(f, &out, &h, SCENARIO_TEXT, true, do_bind, &b2)
	// Rich clone faults: a rich bind stages spans/blocks/elements through
	// the recoverable allocator before any DV commit.
	{
		rstore: rich.Rich_Store
		rich.store_init(&rstore)
		ritems := []rich.Rich_Element{{id = 7, pos = 1, display = .Block, media = rich.Image{src = "i"}, metrics = {width = 10, height = 10}}}
		testing.expect_value(t, rich.store_restore(&rstore, "a￼b", []rich.Rich_Span{{from = 0, to = 1, font_size = {true, 12}}}, []rich.Block_Entry{{line = 0, layout = {}}}, ritems), rich.Error.None)
		rb := Bind{&h, dv.Rich_Source{text = "a￼b", store = &rstore}}
		step(f, &out, &h, "one\ntwo", true, do_bind, &rb)
		rich.store_destroy(&rstore)
		body_now, _ := text(&h)
		if body_now != "a￼b" {
			out.retries_ok = false
		}
		// Restore the entries source for the publish step below.
		step(f, &out, &h, "a￼b", true, do_bind, &b2)
	}
	// Lasso faults: start/move/release allocate stroke state through the
	// recoverable allocator; each failure is retried from the same stroke.
	// No frame is published yet here, so release stays pending (never an
	// emitted selection the scenario would have to release).
	{
		do_lasso_start :: proc(user: rawptr) -> Result {
			return lasso_start((^Host)(user), {-10, -10})
		}
		do_lasso_move_a :: proc(user: rawptr) -> Result {
			return lasso_move((^Host)(user), {50, -10})
		}
		do_lasso_move_b :: proc(user: rawptr) -> Result {
			return lasso_move((^Host)(user), {50, 50})
		}
		do_lasso_release :: proc(user: rawptr) -> Result {
			return lasso_release((^Host)(user), {-10, 50})
		}
		step(f, &out, &h, "one\ntwo", true, do_lasso_start, &h)
		step(f, &out, &h, "one\ntwo", true, do_lasso_move_a, &h)
		step(f, &out, &h, "one\ntwo", true, do_lasso_move_b, &h)
		step(f, &out, &h, "one\ntwo", true, do_lasso_release, &h)
	}
	// Publication faults: configure/sample/stage/measure/publish each alloc
	// through the fault allocator; every failure is counted and retried.
	{
		if ce := configure(&h, {width = 400, height = 200, scale = 1}); ce != .None {
			out.failures += 1
			if ce == .Out_Of_Memory { out.oom += 1 }
			f.enabled = false
			if configure(&h, {width = 400, height = 200, scale = 1}) != .None { out.retries_ok = false }
			f.enabled = true
		}
		s1, se1 := sample(&h)
		if se1 != .None {
			out.failures += 1
			if se1 == .Out_Of_Memory { out.oom += 1 }
			f.enabled = false
			s1, se1 = sample(&h)
			f.enabled = true
			if se1 != .None { out.retries_ok = false }
		}
		stops_a := []Stop{{byte = 0, x = 0}, {byte = 3, x = 30}}
		stops_b := []Stop{{byte = 4, x = 0}, {byte = 7, x = 30}}
		prows := []Row{{y = 0, h = 10, start = 0, end = 3, stops = stops_a}, {y = 10, h = 10, start = 4, end = 7, stops = stops_b}}
		if ge := stage_rows(&h, s1, prows); ge != .None {
			out.failures += 1
			if ge == .Out_Of_Memory { out.oom += 1 }
			f.enabled = false
			if stage_rows(&h, s1, prows) != .None { out.retries_ok = false }
			f.enabled = true
		}
		updates := []heightmap.Text_Update{{line = 0, height = 10}, {line = 1, height = 10}}
		// The first measurement can change the height index. A fresh
		// ticket reuses the staged rows and remains subject to fault injection.
		for pass in 0 ..< 3 {
			again, me := measure(&h, s1, updates, true)
			if me != .None {
				out.failures += 1
				if me == .Out_Of_Memory { out.oom += 1 }
				f.enabled = false
				s1, se1 = sample(&h)
				if se1 != .None || stage_rows(&h, s1, prows) != .None {
					out.retries_ok = false
				}
				again, me = measure(&h, s1, updates, true)
				f.enabled = true
				if me != .None { out.retries_ok = false; break }
			}
			if !again { break }
			s1, se1 = sample(&h)
			if pass == 2 || se1 != .None { out.retries_ok = false; break }
		}
		// Publish: a consumed ticket needs a fresh sample on retry (the
		// measured index is reused cleanly).
		{
			tk, tkerr := sample(&h)
			if tkerr != .None { out.retries_ok = false }
			runs_a := []dv.Run{{from = 0, to = 3, box = {0, 0, 90, 10}}}
			runs_b := []dv.Run{{from = 4, to = 7, box = {0, 10, 90, 20}}}
			geo_rows := []dv.Layout_Row{
				{line = 0, from = 0, to = 3, box = {0, 0, 90, 10}, runs = runs_a},
				{line = 1, from = 4, to = 7, box = {0, 10, 90, 20}, runs = runs_b},
			}
			_, pe := publish(&h, tk, {viewport = {0, 0, 400, 200}, rows = geo_rows})
			if pe != .None {
				out.failures += 1
				if pe == .Out_Of_Memory { out.oom += 1 }
				f.enabled = false
				tk2, tk2err := sample(&h)
				if tk2err != .None {
					out.retries_ok = false
				} else if _, pe2 := publish(&h, tk2, {viewport = {0, 0, 400, 200}, rows = geo_rows}); pe2 != .None {
					out.retries_ok = false
				}
				f.enabled = true
			}
		}
	}

	before_refresh, before_refresh_ok := snapshot(&h)
	rr := refresh_entries(&h, entries[:], 1)
	if rr.err != .None {
		// A failed refresh must not partially commit its generation or selection.
		after_refresh, after_refresh_ok := snapshot(&h)
		body, body_ok := text(&h)
		if !before_refresh_ok || !after_refresh_ok || !body_ok || body != "one\ntwo" ||
			after_refresh.source_epoch != before_refresh.source_epoch ||
			after_refresh.version != before_refresh.version ||
			after_refresh.generation != before_refresh.generation ||
			after_refresh.kind != before_refresh.kind ||
			after_refresh.selection != before_refresh.selection {
			out.retries_ok = false
		}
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
	step(f, &out, &h, "one\ntwo", true, do_bind, &b3)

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
	base := run_scenario(t, &f, mem.tracking_allocator(&mtrack), &sink)
	total := f.count
	testing.expect_value(t, base.failures, 0)
	testing.expect(t, base.retries_ok)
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
		out := run_scenario(t, &ff, mem.tracking_allocator(&mt), &rec)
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
