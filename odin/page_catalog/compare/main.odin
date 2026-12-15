package main

// Native side of the Lean comparison. Reads case lines produced by check.py
// (outside every implementation), calls the real public procedures of
// odin/page_catalog and prints `ID RESULT` per case, the same serialization
// proofs/Oracle.lean uses. It never compares anything itself: check.py finds
// any disagreement from the two outputs. This executable is not part of the
// production compiler inputs (it lives in its own entry directory).
//
// Case lines (single spaces, decimal numbers):
//   A ID COUNT START END INDEX          absolute_page            -> V | -
//   L ID COUNT START END PAGE           local_page               -> V | -
//   P ID COUNT START END COLS A B       pages_for_rows           -> LO HI | -
//   W ID COUNT START END COLS ROW       row_pages                -> LO HI | -
//   V ID COUNT START END COLS SCROLL H  visible_rows + pages at card 120, gap 0
//                                       (integral layout)        -> F L LO HI | -
//   N ID K                              to_norm(k/1024, (1024-k)/1024) -> X Y
// Usage: compare run CASES. A line it cannot parse is reported on stderr and
// the exit status is 1.

import "core:fmt"
import "core:os"
import "core:strings"
import pc ".."

parse_u64 :: proc(s: string) -> (v: u64, ok: bool) {
	if len(s) == 0 || len(s) > 20 {
		return 0, false
	}
	for c in transmute([]byte)s {
		if c < '0' || c > '9' {
			return 0, false
		}
		d := u64(c - '0')
		if v > (max(u64) - d) / 10 {
			return 0, false
		}
		v = v * 10 + d
	}
	return v, true
}

parse_i64 :: proc(s: string) -> (v: i64, ok: bool) {
	if len(s) > 1 && s[0] == '-' {
		u, uok := parse_u64(s[1:])
		if !uok || u > u64(max(i64)) {
			return 0, false
		}
		return -i64(u), true
	}
	u, uok := parse_u64(s)
	if !uok || u > u64(max(i64)) {
		return 0, false
	}
	return i64(u), true
}

parse_u32 :: proc(s: string) -> (v: u32, ok: bool) {
	u, uok := parse_u64(s)
	if !uok || u > u64(max(u32)) {
		return 0, false
	}
	return u32(u), true
}

doc_of :: proc(f: []string) -> (d: pc.Document, ok: bool) {
	count := parse_u32(f[0]) or_return
	start := parse_u32(f[1]) or_return
	end := parse_u32(f[2]) or_return
	return pc.document(1, count, pc.Page_Range{start, end}), true
}

run_case :: proc(t: []string) -> (row: string, ok: bool) {
	if len(t) < 2 {
		return "", false
	}
	id := t[1]
	switch t[0] {
	case "A":
		if len(t) != 6 {
			return "", false
		}
		d := doc_of(t[2:5]) or_return
		idx := parse_u64(t[5]) or_return
		v, vok := pc.absolute_page(d, idx)
		if !vok {
			return fmt.tprintf("%s -", id), true
		}
		return fmt.tprintf("%s %d", id, v), true
	case "L":
		if len(t) != 6 {
			return "", false
		}
		d := doc_of(t[2:5]) or_return
		page := parse_u32(t[5]) or_return
		v, vok := pc.local_page(d, page)
		if !vok {
			return fmt.tprintf("%s -", id), true
		}
		return fmt.tprintf("%s %d", id, v), true
	case "P":
		if len(t) != 8 {
			return "", false
		}
		d := doc_of(t[2:5]) or_return
		cols := parse_u32(t[5]) or_return
		a := parse_u32(t[6]) or_return
		b := parse_u32(t[7]) or_return
		r, rok := pc.pages_for_rows(d, cols, pc.Row_Span{a, b})
		if !rok {
			return fmt.tprintf("%s -", id), true
		}
		return fmt.tprintf("%s %d %d", id, r.start, r.end), true
	case "W":
		if len(t) != 7 {
			return "", false
		}
		d := doc_of(t[2:5]) or_return
		cols := parse_u32(t[5]) or_return
		row := parse_u32(t[6]) or_return
		r, rok := pc.row_pages(d, cols, row)
		if !rok {
			return fmt.tprintf("%s -", id), true
		}
		return fmt.tprintf("%s %d %d", id, r.start, r.end), true
	case "V":
		if len(t) != 8 {
			return "", false
		}
		d := doc_of(t[2:5]) or_return
		cols := parse_u32(t[5]) or_return
		scroll := parse_u64(t[6]) or_return
		height := parse_u64(t[7]) or_return
		l, lok := pc.layout(d, pc.Viewport{f64(cols) * 120, f64(height), f64(scroll)}, 120, 0, 1)
		if !lok {
			return fmt.tprintf("%s -", id), true
		}
		rows, rok := pc.visible_rows(l)
		pages, pok := pc.visible_pages(l)
		if !rok || !pok {
			return fmt.tprintf("%s -", id), true
		}
		return fmt.tprintf("%s %d %d %d %d", id, rows.first, rows.limit, pages.start, pages.end), true
	case "N":
		if len(t) != 3 {
			return "", false
		}
		k := parse_i64(t[2]) or_return
		x := f64(k) / 1024
		y := 1 - x
		p, pok := pc.to_norm(pc.Point{x, y})
		if !pok {
			return fmt.tprintf("%s -", id), true
		}
		return fmt.tprintf("%s %d %d", id, p.x, p.y), true
	}
	return "", false
}

main :: proc() {
	if len(os.args) != 3 || os.args[1] != "run" {
		fmt.eprintln("usage: compare run CASES")
		os.exit(2)
	}
	data, err := os.read_entire_file_from_path(os.args[2], context.allocator)
	if err != nil {
		fmt.eprintln("compare: cannot read the cases")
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
		row, ok := run_case(fields)
		if ok {
			fmt.println(row)
			done += 1
		} else {
			bad += 1
			fmt.eprintfln("compare: rejected line: %s", line)
		}
		free_all(context.temp_allocator)
	}
	fmt.eprintfln("compare: cases=%d bad=%d", done, bad)
	if bad != 0 || done == 0 {
		os.exit(1)
	}
}
