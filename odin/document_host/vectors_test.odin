#+test
package document_host

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

// Compares the production helpers with the vectors printed by proofs/Oracle.lean. check.py sets
// DOCUMENT_HOST_VECTORS. Without it the test fails; the gate also requires the "compared"
// marker with nonzero counts.

parse_u64s :: proc(fields: []string, out: []u64) -> bool {
	if len(fields) != len(out) {
		return false
	}
	for f, i in fields {
		n, ok := strconv.parse_u64(f)
		if !ok {
			return false
		}
		out[i] = n
	}
	return true
}

@(test)
lean_vectors_match_production_helpers :: proc(t: ^testing.T) {
	path := os.get_env("DOCUMENT_HOST_VECTORS", context.temp_allocator)
	defer free_all(context.temp_allocator)
	if len(path) == 0 {
		testing.fail_now(t, "DOCUMENT_HOST_VECTORS is not set; run through check.py")
	}
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil {
		testing.fail_now(t, "cannot read vectors")
	}
	defer delete(data)

	// The fixed text whose prefix units are [0,1,2,4,5,6,8].
	idx, ierr := index16_build("ab😀cd😀")
	testing.expect_value(t, ierr, Error.None)
	defer index16_destroy(&idx)

	n_checked, n_fit, n_stack, n_floor, bad: int
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if len(line) == 0 {
			continue
		}
		fields := strings.fields(line, context.temp_allocator)
		if len(fields) == 0 {
			bad += 1
			continue
		}
		switch fields[0] {
		case "checked":
			v: [5]u64
			if !parse_u64s(fields[1:], v[:]) {
				bad += 1
				continue
			}
			end, ok := checked_end(v[0], v[1], v[2])
			got := [2]u64{ok ? 1 : 0, end}
			if got != ([2]u64{v[3], v[4]}) {
				bad += 1
				fmt.eprintln("checked mismatch:", line)
			}
			n_checked += 1
		case "fit":
			v: [7]u64
			if !parse_u64s(fields[1:], v[:]) {
				bad += 1
				continue
			}
			fw, fh, ok := fit_slot(i64(v[0]), i64(v[1]), i64(v[2]), v[3] == 1)
			got := [3]u64{ok ? 1 : 0, u64(fw), u64(fh)}
			if got != ([3]u64{v[4], v[5], v[6]}) {
				bad += 1
				fmt.eprintln("fit mismatch:", line)
			}
			n_fit += 1
		case "stack":
			v: [5]u64
			if !parse_u64s(fields[1:], v[:]) {
				bad += 1
				continue
			}
			sum, ok := stack_step(i64(v[0]), i64(v[1]))
			got := [2]u64{ok ? 1 : 0, u64(sum)}
			if got != ([2]u64{v[3], v[4]}) {
				bad += 1
				fmt.eprintln("stack mismatch:", line)
			}
			n_stack += 1
		case "floor":
			v: [2]u64
			if !parse_u64s(fields[1:], v[:]) {
				bad += 1
				continue
			}
			if u64(floor_prefix(idx, v[0])) != v[1] {
				bad += 1
				fmt.eprintln("floor mismatch:", line)
			}
			n_floor += 1
		case:
			bad += 1
		}
	}
	testing.expect_value(t, bad, 0)
	testing.expect(t, n_checked > 70 && n_fit > 200 && n_stack > 15 && n_floor == 13)
	fmt.printfln(
		"document_host vectors: compared checked=%d fit=%d stack=%d floor=%d",
		n_checked,
		n_fit,
		n_stack,
		n_floor,
	)
}
