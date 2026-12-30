#+build darwin
#+test
package main

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:testing"
import "../../../vendor/gekko/gputest"

@(test)
raw_csv_export_reports_refusal :: proc(t: ^testing.T) {
	base := test_root()
	if !testing.expect(t, base != "") {return}
	root, e := os.make_directory_temp(base, "raw-csv-*", context.temp_allocator)
	if !testing.expect(t, e == nil) {return}
	recs := []Pair_Record{
		{idx = 0, order = "AB", a = {cpu_ms = 1, gpu_ms = 2}, b = {cpu_ms = 3, gpu_ms = 4}, cpu_dp = 5, gpu_dp = 6},
		{idx = 1, order = "BA", a = {cpu_ms = 7, gpu_ms = 8}, b = {cpu_ms = 9, gpu_ms = 10}, cpu_dp = 11, gpu_dp = 12},
	}
	want := "pair,order,cpu_a_ms,cpu_b_ms,cpu_pct,gpu_a_ms,gpu_b_ms,gpu_pct\n" +
		"0,AB,1.000000,3.000000,5.0000,2.000000,4.000000,6.0000\n" +
		"1,BA,7.000000,9.000000,11.0000,8.000000,10.000000,12.0000\n"

	// Omitted output is optional and writes nothing.
	testing.expect(t, write_raw_csv("", 1, "case", recs))

	blocker := fmt.tprintf("%s/blocker", root)
	testing.expect(t, os.write_entire_file_from_string(blocker, "x") == nil)
	testing.expect(t, !write_raw_csv(fmt.tprintf("%s/sub", blocker), 1, "case", recs), "a file as parent was accepted")
	testing.expect(t, !write_raw_csv(blocker, 1, "case", recs), "a file as directory was accepted")

	blocked := fmt.tprintf("%s/blocked", root)
	testing.expect(t, os.make_directory(blocked) == nil)
	testing.expect(t, os.make_directory(fmt.tprintf("%s/case-2x.csv", blocked)) == nil)
	testing.expect(t, !write_raw_csv(blocked, 2, "case", recs), "a directory as destination was accepted")

	fresh := fmt.tprintf("%s/fresh", root)
	for factor in ([]int{1, 2}) { // a new directory, then the same existing one
		if !testing.expect(t, write_raw_csv(fresh, factor, "case", recs)) {continue}
		got, err := os.read_entire_file(fmt.tprintf("%s/case-%dx.csv", fresh, factor), context.temp_allocator)
		testing.expect(t, err == nil)
		testing.expect_value(t, string(got), want)
	}

	// Refuse each allocation of an export in turn: the path, the header and later growth.
	// A refused export fails and leaves the earlier file as it was; the retry is identical.
	many: [64]Pair_Record
	for &r, i in many {r = recs[i % 2]}
	grown := fmt.tprintf("%s/grown", root)
	if !testing.expect(t, write_raw_csv(grown, 1, "case", many[:])) {return}
	target := fmt.tprintf("%s/case-1x.csv", grown)
	full, ferr := os.read_entire_file(target, context.temp_allocator)
	if !testing.expect(t, ferr == nil) {return}
	refused := 0
	for n := 1; n < 100; n += 1 {
		if !testing.expect(t, os.write_entire_file_from_string(target, "earlier") == nil) {return}
		deny := Deny{backing = context.allocator, at = n}
		ok: bool
		{
			context.allocator = runtime.Allocator{procedure = deny_proc, data = &deny}
			ok = write_raw_csv(grown, 1, "case", many[:])
		}
		if !deny.denied {
			testing.expect(t, ok)
			break
		}
		refused += 1
		got, err := os.read_entire_file(target, context.temp_allocator)
		testing.expect(t, err == nil)
		testing.expectf(t, !ok, "refusal %d was reported as success", n)
		testing.expectf(t, string(got) == "earlier", "refusal %d published %d of %d bytes", n, len(got), len(full))
		if testing.expect(t, write_raw_csv(grown, 1, "case", many[:])) {
			got, err = os.read_entire_file(target, context.temp_allocator)
			testing.expect(t, err == nil && string(got) == string(full), "the retry differs")
		}
	}
	testing.expectf(t, refused >= 3, "only %d allocations were refused", refused)
}

// Deny refuses the at-th allocation or growth of its backing allocator.
Deny :: struct {
	backing: runtime.Allocator,
	at, n:   int,
	denied:  bool,
}

deny_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	d := (^Deny)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		d.n += 1
		if d.n == d.at {
			d.denied = true
			return nil, .Out_Of_Memory
		}
	}
	return d.backing.procedure(d.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// Headless stand-in for the fixture and color calls. Events record the order of the run.
Double :: struct {
	refuse_a, refuse_b, refuse_close, refuse_make_b: bool,
	log:    [32]u8,
	n:      int,
	a, b:   ^gputest.Color,
	made:   int,
	result: int,
}

note :: proc(d: ^Double, event: u8) {
	if d.n < len(d.log) {
		d.log[d.n] = event
		d.n += 1
	}
}

double_ops :: proc(d: ^Double) -> Ops {
	return {
		user = d,
		open = proc(user: rawptr, _: ^gputest.Fixture) -> gputest.Status {
			note((^Double)(user), 'o')
			return .Ok
		},
		close = proc(user: rawptr, _: ^gputest.Fixture) -> gputest.Status {
			d := (^Double)(user)
			note(d, 'c')
			return .Pending if d.refuse_close else .Ok
		},
		acquire = proc(user: rawptr, _: ^gputest.Fixture, c: ^gputest.Color, _: [2]int) -> gputest.Status {
			d := (^Double)(user)
			d.made += 1
			if d.made % 2 == 1 {
				d.a = c
				note(d, 'A')
			} else {
				if d.refuse_make_b {return .Unavailable}
				d.b = c
				note(d, 'B')
			}
			return .Ok
		},
		release = proc(user: rawptr, c: ^gputest.Color) -> gputest.Status {
			d := (^Double)(user)
			is_a := c == d.a
			note(d, 'a' if is_a else 'b')
			return .Pending if (is_a && d.refuse_a) || (!is_a && d.refuse_b) else .Ok
		},
	}
}

// Drives the run's own scope code; only the native calls and the per scale work are replaced.
double_run :: proc(d: ^Double) -> (int, string) {
	Run :: struct {d: ^Double, ops: Ops}
	r := Run{d = d, ops = double_ops(d)}
	f: gputest.Fixture
	code := with_fixture(&r.ops, &f, &r, proc(data: rawptr, failed: ^bool) -> int {
		r := (^Run)(data)
		scales := [2]int{1, 2}
		return for_scales(&r.ops, nil, scales[:], failed, r.d, proc(data: rawptr, factor: int, ca, cb: ^gputest.Color) -> int {
			d := (^Double)(data)
			note(d, '0' + u8(factor))
			return d.result
		})
	})
	return code, string(d.log[:d.n])
}

@(test)
cleanup_refusals_fail_a_successful_run :: proc(t: ^testing.T) {
	ALL :: "oAB1baAB2bac"
	clean: Double
	code, log := double_run(&clean)
	testing.expect_value(t, code, 0)
	testing.expect_value(t, log, ALL)

	cases := [3]Double{{refuse_a = true}, {refuse_b = true}, {refuse_close = true}}
	for &d, i in cases {
		code, log = double_run(&d)
		testing.expectf(t, code == 1, "refusal %d exited %d", i, code)
		testing.expect_value(t, log, ALL)
	}

	// An earlier failure keeps its own code and still releases in order.
	early := Double{result = 2, refuse_a = true, refuse_close = true}
	code, log = double_run(&early)
	testing.expect_value(t, code, 2)
	testing.expect_value(t, log, "oAB1bac")

	partial := Double{refuse_make_b = true}
	code, log = double_run(&partial)
	testing.expect_value(t, code, 1)
	testing.expect_value(t, log, "oAac")
}

// Refuses the allocation whose ordinal is fail_at.
Refusing :: struct {
	backing:        runtime.Allocator,
	calls, fail_at: int,
}

refusing_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	f := (^Refusing)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.calls += 1
		if f.calls == f.fail_at {return nil, .Out_Of_Memory}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// pairs known AB/BA samples: pair i takes A = 10 and B = 11 + i, on both clocks.
fill_known :: proc(s: ^Samples, pairs: int) -> bool {
	for p in 0 ..< pairs {
		a := Sample{cpu_ms = 10, gpu_ms = 10}
		b := Sample{cpu_ms = 11 + f64(p), gpu_ms = 11 + f64(p)}
		if !samples_add(s, p, "AB" if p % 2 == 0 else "BA", a, b) {return false}
	}
	return true
}

@(test)
refused_sample_storage_and_statistics_fail_and_retry :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	// lifetime: the samples keep pointing at counting until samples_destroy below.
	counting := Refusing{backing = mem.tracking_allocator(&track)}
	allocator := runtime.Allocator{refusing_proc, &counting}
	PAIRS :: 5
	// The record store and every series are refused alone.
	storage := 1 + len(Series)
	for ordinal in 1 ..= storage {
		counting.calls, counting.fail_at = 0, ordinal
		s: Samples
		testing.expectf(t, !samples_init(&s, PAIRS, allocator), "storage %d was not refused", ordinal)
		testing.expect(t, s.recs == nil && len(track.allocation_map) == 0)
	}
	counting.calls, counting.fail_at = 0, 0
	s: Samples
	if !testing.expect(t, samples_init(&s, PAIRS, allocator)) {return}
	defer samples_destroy(&s)
	testing.expect_value(t, counting.calls, storage)
	testing.expect(t, fill_known(&s, PAIRS))
	testing.expect_value(t, counting.calls, storage) // inserting allocates nothing

	// Every scratch copy of the medians and the p95s is refused alone.
	scratch := len(Series) + 4
	live := len(track.allocation_map)
	for ordinal in 1 ..= scratch {
		counting.calls, counting.fail_at = 0, ordinal
		_, ok := summarize(&s, allocator)
		testing.expectf(t, !ok, "scratch %d was not refused", ordinal)
		testing.expect_value(t, len(track.allocation_map), live)
	}
	counting.calls, counting.fail_at = 0, 0
	stats, ok := summarize(&s, allocator)
	testing.expect(t, ok)
	testing.expect_value(t, counting.calls, scratch)
	testing.expect_value(t, len(track.allocation_map), live)
	// B = 11 ..= 15 against A = 10: 10, 20, 30, 40, 50 percent; AB holds the even pairs.
	testing.expect_value(t, stats.median[.Cpu_A], 10)
	testing.expect_value(t, stats.median[.Cpu_B], 13)
	testing.expect_value(t, stats.p95[.Cpu_B], 15)
	testing.expect_value(t, stats.median[.Cpu_Pct], 30)
	testing.expect_value(t, stats.median[.Cpu_Pct_AB], 30)
	testing.expect_value(t, stats.median[.Cpu_Pct_BA], 30)
	testing.expect_value(t, stats.median[.Gpu_Pct_AB], 30)
}

// One pair has no BA sample: that group is empty, not an error, and copies nothing.
@(test)
single_pair_has_an_empty_reverse_group :: proc(t: ^testing.T) {
	s: Samples
	if !testing.expect(t, samples_init(&s, 1)) {return}
	defer samples_destroy(&s)
	testing.expect(t, fill_known(&s, 1))
	counting := Refusing{backing = context.allocator}
	stats, ok := summarize(&s, {refusing_proc, &counting})
	testing.expect(t, ok)
	testing.expect_value(t, counting.calls, len(Series) - 2 + 4)
	testing.expect_value(t, stats.median[.Cpu_Pct_AB], 10)
	testing.expect(t, math.is_nan(stats.median[.Cpu_Pct_BA]) && math.is_nan(stats.median[.Gpu_Pct_BA]))
}

// The returned path belongs to the test's temporary allocator.
@(private = "file")
test_root :: proc() -> string {
	dir := os.get_env("RAVEN_OUTPUT_DIR", context.temp_allocator)
	if dir == "" {
		system, err := os.temp_directory(context.temp_allocator)
		if err != nil {return ""}
		dir = system
	}
	// Resolve links before handing the fixture to the no-follow file APIs.
	root, err := os.get_absolute_path(dir, context.temp_allocator)
	return "" if err != nil else root
}
