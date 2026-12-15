package main

// Native side of the Rust and Lean comparisons. Reads case lines produced by
// check.py (outside every implementation), calls the real public procedures
// of odin/list_nav and prints `ID RESULT` per case, the same serialization the
// Rust executable and Oracle.lean use. Never compares anything itself: any
// disagreement is found by check.py from the three outputs.
//
// Case lines (single spaces):
//   K ID NAME MASK COMPOSING      MASK bits: shift 1, control 2, alt 4, platform 8
//   S ID CUR N FORWARD            CUR is - for nil
//   A ID QHEX SHOWNHEX SEL N      UTF-8 bytes in hex, . is the empty string
//   F ID MATCHES NONEMPTY SEL N
// Results: K one of P U D A; S, A, F a row index or - for no row.
// `compare bits` prints the width of int in bits.
//
// Malformed lines, a failed row result that is not (0, false) and a
// disagreement between the string and flag procedures exit with status 1.

import "core:fmt"
import "core:os"
import "core:strings"
import ln ".."

parse_int_exact :: proc(s: string) -> (v: int, ok: bool) {
	if len(s) == 0 {
		return 0, false
	}
	negative := s[0] == '-'
	digits := s
	if negative {
		digits = s[1:]
	}
	if len(digits) == 0 {
		return 0, false
	}
	acc := 0 // accumulated negatively so min(int) parses
	for i in 0 ..< len(digits) {
		c := digits[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		d := int(c - '0')
		if acc < (min(int) + d) / 10 {
			return 0, false
		}
		acc = acc * 10 - d
	}
	if negative {
		return acc, true
	}
	if acc == min(int) {
		return 0, false
	}
	return -acc, true
}

parse_selection :: proc(s: string) -> (sel: Maybe(int), ok: bool) {
	if s == "-" {
		return nil, true
	}
	v, vok := parse_int_exact(s)
	if !vok {
		return nil, false
	}
	return v, true
}

parse_bit :: proc(s: string) -> (v: bool, ok: bool) {
	switch s {
	case "0":
		return false, true
	case "1":
		return true, true
	}
	return false, false
}

hex_digit :: proc(c: u8) -> (v: u8, ok: bool) {
	switch {
	case c >= '0' && c <= '9':
		return c - '0', true
	case c >= 'a' && c <= 'f':
		return c - 'a' + 10, true
	}
	return 0, false
}

hex_decode :: proc(s: string) -> (out: []u8, ok: bool) {
	if s == "." {
		return nil, true
	}
	if len(s) % 2 != 0 {
		return nil, false
	}
	out = make([]u8, len(s) / 2)
	for i in 0 ..< len(out) {
		hi, hok := hex_digit(s[2 * i])
		lo, lok := hex_digit(s[2 * i + 1])
		if !hok || !lok {
			delete(out)
			return nil, false
		}
		out[i] = hi << 4 | lo
	}
	return out, true
}

key_from_name :: proc(name: string) -> ln.Key {
	switch name {
	case "up":
		return .Up
	case "down":
		return .Down
	case "enter":
		return .Enter
	}
	return .Other
}

command_text :: proc(c: ln.Command) -> string {
	switch c {
	case .Pass:
		return "P"
	case .Up:
		return "U"
	case .Down:
		return "D"
	case .Activate:
		return "A"
	}
	return "?"
}

result_text :: proc(index: int, ok: bool) -> string {
	if !ok {
		return "-"
	}
	return fmt.tprintf("%d", index)
}

// Prints one row result; a failed result must be exactly (0, false).
emit_row :: proc(id: string, index: int, ok: bool) -> bool {
	if ok {
		fmt.printfln("%s %d", id, index)
		return true
	}
	fmt.printfln("%s -", id)
	return index == 0
}

run_case :: proc(fields: []string) -> bool {
	switch fields[0] {
	case "K":
		if len(fields) != 5 {
			return false
		}
		mask, mok := parse_int_exact(fields[3])
		composing, cok := parse_bit(fields[4])
		if !mok || !cok || mask < 0 || mask > 15 {
			return false
		}
		modified := mask & 1 != 0 || mask & 2 != 0 || mask & 4 != 0 || mask & 8 != 0
		cmd := ln.list_key(key_from_name(fields[2]), modified, composing)
		fmt.printfln("%s %s", fields[1], command_text(cmd))
		return true
	case "S":
		if len(fields) != 5 {
			return false
		}
		cur, cur_ok := parse_selection(fields[2])
		n, n_ok := parse_int_exact(fields[3])
		forward, f_ok := parse_bit(fields[4])
		if !cur_ok || !n_ok || !f_ok {
			return false
		}
		index, ok := ln.step_index(cur, n, forward)
		return emit_row(fields[1], index, ok)
	case "A":
		if len(fields) != 6 {
			return false
		}
		q, q_ok := hex_decode(fields[2])
		defer delete(q)
		shown, s_ok := hex_decode(fields[3])
		defer delete(shown)
		sel, sel_ok := parse_selection(fields[4])
		n, n_ok := parse_int_exact(fields[5])
		if !q_ok || !s_ok || !sel_ok || !n_ok {
			return false
		}
		index, ok := ln.activation_target(string(q), string(shown), sel, n)
		fi, fok := ln.activation_target_flags(string(q) == string(shown), len(q) != 0, sel, n)
		if fi != index || fok != ok {
			fmt.eprintfln("compare: string and flag procedures disagree for %s string=%s flags=%s", fields[1],
				result_text(index, ok), result_text(fi, fok))
			return false
		}
		return emit_row(fields[1], index, ok)
	case "F":
		if len(fields) != 6 {
			return false
		}
		matches, m_ok := parse_bit(fields[2])
		nonempty, e_ok := parse_bit(fields[3])
		sel, sel_ok := parse_selection(fields[4])
		n, n_ok := parse_int_exact(fields[5])
		if !m_ok || !e_ok || !sel_ok || !n_ok {
			return false
		}
		index, ok := ln.activation_target_flags(matches, nonempty, sel, n)
		return emit_row(fields[1], index, ok)
	}
	return false
}

main :: proc() {
	if len(os.args) == 2 && os.args[1] == "bits" {
		fmt.println(8 * size_of(int))
		return
	}
	if len(os.args) != 3 || os.args[1] != "run" {
		fmt.eprintln("usage: compare bits | compare run CASES")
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
		if run_case(fields) {
			done += 1
		} else {
			bad += 1
			fmt.eprintfln("compare: rejected line: %s", line)
		}
	}
	fmt.eprintfln("compare: cases=%d bad=%d", done, bad)
	if bad != 0 || done == 0 {
		os.exit(1)
	}
}
