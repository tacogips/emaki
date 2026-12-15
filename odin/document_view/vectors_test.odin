#+test
package document_view

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

// Compares the private checked helpers with the vectors printed by
// proofs/Oracle.lean (check.py sets DOCUMENT_VIEW_VECTORS). Without the
// variable the test only reports that nothing was compared; the gate
// requires the "compared" marker with nonzero per-family counts.

parse_nums :: proc(fields: []string, out: []uint) -> bool {
	if len(fields) != len(out) {
		return false
	}
	for f, i in fields {
		n, ok := strconv.parse_u64(f)
		if !ok {
			return false
		}
		out[i] = uint(n)
	}
	return true
}

@(test)
lean_vectors_match_production_helpers :: proc(t: ^testing.T) {
	path := os.get_env("DOCUMENT_VIEW_VECTORS", context.temp_allocator)
	defer free_all(context.temp_allocator)
	if len(path) == 0 {
		fmt.println("document_view vectors: not provided")
		return
	}
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil {
		testing.fail_now(t, "cannot read vectors")
	}
	defer delete(data)
	n_extend, n_localize, n_anchor: int
	bad := 0
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if len(line) == 0 {
			continue
		}
		fields := strings.fields(line, context.temp_allocator)
		switch fields[0] {
		case "extend":
			v: [11]uint
			if !parse_nums(fields[1:], v[:]) {
				bad += 1
				continue
			}
			e, ok := extend_extent(v[0], v[1], v[2] == 1, v[3], v[4], v[5])
			got := [5]uint{ok ? 1 : 0, e.start, e.end, e.first, e.count}
			want := [5]uint{v[6], v[7], v[8], v[9], v[10]}
			if got != want {
				bad += 1
				fmt.eprintln("extend mismatch:", line)
			}
			n_extend += 1
		case "localize":
			v: [7]uint
			if !parse_nums(fields[1:], v[:]) {
				bad += 1
				continue
			}
			la, lb, ok := localize(v[0], v[1], v[2], v[3])
			got := [3]uint{ok ? 1 : 0, la, lb}
			want := [3]uint{v[4], v[5], v[6]}
			if got != want {
				bad += 1
				fmt.eprintln("localize mismatch:", line)
			}
			n_localize += 1
		case "anchor":
			v: [9]uint
			if !parse_nums(fields[1:], v[:]) {
				bad += 1
				continue
			}
			line_got, kind := decide_anchor_line(v[0] == 1, v[1] == 1, v[2], v[3], v[4], v[5], v[6])
			if uint(kind) != v[7] || line_got != v[8] {
				bad += 1
				fmt.eprintln("anchor mismatch:", line)
			}
			n_anchor += 1
		case:
			bad += 1
		}
	}
	testing.expect_value(t, bad, 0)
	testing.expect(t, n_extend > 800 && n_localize > 600 && n_anchor > 2000)
	fmt.printfln("document_view vectors: compared extend=%d localize=%d anchor=%d", n_extend, n_localize, n_anchor)
}
