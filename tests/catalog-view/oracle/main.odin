#+test
#+build darwin
package main

// Native side of the Lean comparison. Reads the case lines check.py produced, calls the real
// public procedures window_slot, focus_step and nearest_offset of odin/catalog_view and prints
// one result line per case in the exact format of tests/catalog-view/proofs/Oracle.lean. It
// compares nothing itself. Staged by check.py under the Raven output directory with a checked alias to the
// checkout packages and only the leading test tag removed.
//
//   W START STOP ID LENGTH        S OFFSET | N
//   F START STOP COLS FOCUS DIR   S PAGE | N    (DIR 0 left, 1 right, 2 up, 3 down)
//   N S R D H M                   integer

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import cv "../../../odin/catalog_view"
import grid "../../../odin/page_catalog"

u64_of :: proc(s: string) -> (v: u64, ok: bool) {
	return strconv.parse_u64_of_base(s, 10)
}

i64_of :: proc(s: string) -> (v: i64, ok: bool) {
	return strconv.parse_i64_of_base(s, 10)
}

run_case :: proc(f: []string) -> (line: string, ok: bool) {
	switch f[0] {
	case "W":
		if len(f) != 5 {
			return "", false
		}
		start, a := u64_of(f[1])
		stop, b := u64_of(f[2])
		id, c := u64_of(f[3])
		length, d := u64_of(f[4])
		// The Odin parameters are narrower than the model: an operand beyond u32 can only be a
		// rejection case, which check.py never generates for start, stop or id.
		if !(a && b && c && d) || start > 0xFFFFFFFF || stop > 0xFFFFFFFF || id > 0xFFFFFFFF {
			return "", false
		}
		// A length beyond max(int) is not representable: window_slot rejects any length it cannot
		// index, so the answer is N without a narrowing cast (no wraparound through -1).
		off, sok := 0, false
		if length <= u64(max(int)) {
			off, sok = cv.window_slot(grid.Page_Range{u32(start), u32(stop)}, u32(id), int(length))
		}
		res := fmt.tprintf("S %d", off) if sok else "N"
		return fmt.tprintf("W %s %s %s %s = %s", f[1], f[2], f[3], f[4], res), true
	case "F":
		if len(f) != 6 {
			return "", false
		}
		start, a := u64_of(f[1])
		stop, b := u64_of(f[2])
		cols, c := u64_of(f[3])
		focus, d := u64_of(f[4])
		dir, e := u64_of(f[5])
		if !(a && b && c && d && e) || start > 0xFFFFFFFF || stop > 0xFFFFFFFF || cols > 0xFFFFFFFF || focus > 0xFFFFFFFF || dir > 3 {
			return "", false
		}
		// count = stop makes the document exactly [start, stop) whenever start <= stop and an
		// empty one at stop otherwise, like the model's rejection of a reversed span.
		doc := grid.document(1, u32(stop), grid.Page_Range{u32(start), u32(stop)})
		next, sok := cv.focus_step(doc, u32(cols), u32(focus), cv.Dir(dir))
		res := fmt.tprintf("S %d", next) if sok else "N"
		return fmt.tprintf("F %s %s %s %s %s = %s", f[1], f[2], f[3], f[4], f[5], res), true
	case "N":
		if len(f) != 6 {
			return "", false
		}
		s, a := i64_of(f[1])
		r, b := i64_of(f[2])
		d, c := i64_of(f[3])
		h, e := i64_of(f[4])
		m, g := i64_of(f[5])
		if !(a && b && c && e && g) || r < 0 {
			return "", false
		}
		got := cv.nearest_offset(f64(s), u64(r), f64(d), f64(h), f64(m))
		return fmt.tprintf("N %s %s %s %s %s = %d", f[1], f[2], f[3], f[4], f[5], i64(got)), true
	}
	return "", false
}

main :: proc() {
	if len(os.args) != 3 || os.args[1] != "run" {
		fmt.eprintln("usage: oracle run CASES")
		os.exit(2)
	}
	data, err := os.read_entire_file_from_path(os.args[2], context.allocator)
	if err != nil {
		fmt.eprintln("oracle: cannot read the cases")
		os.exit(2)
	}
	defer delete(data)
	text := string(data)
	done, bad := 0, 0
	for line in strings.split_lines_iterator(&text) {
		if len(line) == 0 {
			continue
		}
		fields := strings.fields(line)
		defer delete(fields)
		if len(fields) == 0 {
			continue
		}
		out, ok := run_case(fields)
		if ok {
			fmt.println(out)
			done += 1
		} else {
			bad += 1
			fmt.eprintfln("oracle: rejected line: %s", line)
		}
	}
	fmt.eprintfln("oracle: cases=%d bad=%d", done, bad)
	if bad != 0 || done == 0 {
		os.exit(1)
	}
}
