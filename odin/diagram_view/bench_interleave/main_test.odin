#+build darwin
#+test
package main

import "core:fmt"
import "core:os"
import "core:testing"
import "../../../vendor/gekko/gputest"

@(test)
raw_csv_export_reports_refusal :: proc(t: ^testing.T) {
	root, e := os.make_directory_temp(".raven", "raw-csv-*", context.temp_allocator)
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
