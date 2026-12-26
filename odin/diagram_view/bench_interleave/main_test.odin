#+build darwin
#+test
package main

import "core:fmt"
import "core:os"
import "core:testing"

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
