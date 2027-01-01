#+build darwin
package main

// Compares the production helpers and anchors with vectors generated from the proved Lean
// definitions (proofs/Verified.lean, printed by proofs/Oracle.lean).
//
// Input lines, one per vector ("-" is the empty hex string):
//   step I N P S W            markup.step_width
//   budget USED CAP AMT 0|1   markup.admit
//   merge HAVE LAST AT 0|1    markup.piece_merges
//   lf HEX COUNT              markup.lf_count
//   split HEX,HEX,... TOTAL   sum of markup.lf_count over disjoint chunks
//   doc HEX LINE OFF          parse the document; its last block (the paragraph "Z") must carry
//                             the anchor line LINE and byte offset OFF
//   roman HEX VALUE           markup.roman_value
//   cont AN AE AV BN BE BV OK XN XV YN YV
//                             markup.list_continues (numbering, enclosure, value)
//   attr STATE BYTE NEXT      markup.attr_step, the complete table
// Any mismatch, malformed line or empty family fails (exit 1). Allocations are tracked and any
// leak or bad free fails.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import markup ".."

Counts :: struct {
	step, budget, merge, lf, split, doc, roman, cont, attr, pipe, bad: int,
}

fail :: proc(c: ^Counts, line: string, why: string) {
	c.bad += 1
	if c.bad <= 10 {
		fmt.eprintfln("oracle: MISMATCH (%s): %s", why, line)
	}
}

parse_ints :: proc(fields: []string, out: []int) -> bool {
	if len(fields) != len(out) {
		return false
	}
	for f, i in fields {
		v, ok := strconv.parse_int(f, 10)
		if !ok {
			return false
		}
		out[i] = v
	}
	return true
}

hex_bytes :: proc(s: string, allocator: runtime.Allocator) -> (out: string, ok: bool) {
	if s == "-" {
		return "", true
	}
	if len(s) % 2 != 0 {
		return "", false
	}
	buf := make([]u8, len(s) / 2, allocator)
	for i in 0 ..< len(buf) {
		v, vok := strconv.parse_u64(s[2 * i:2 * i + 2], 16)
		if !vok {
			delete(buf, allocator)
			return "", false
		}
		buf[i] = u8(v)
	}
	return string(buf), true
}

main :: proc() {
	if len(os.args) != 2 {
		fmt.eprintln("usage: oracle VECTORS")
		os.exit(2)
	}
	data, err := os.read_entire_file_from_path(os.args[1], context.allocator)
	if err != nil {
		fmt.eprintln("oracle: cannot read the vectors")
		os.exit(2)
	}
	defer delete(data)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	alloc := mem.tracking_allocator(&track)

	c: Counts
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if len(line) == 0 {
			continue
		}
		fields := strings.fields(line, context.temp_allocator)
		switch fields[0] {
		case "pipe":
			if len(fields) != 3 {
				fail(&c, line, "malformed")
			} else if row, decoded := hex_bytes(fields[1], alloc); decoded {
				cuts, ae := make([]int, len(row), context.temp_allocator)
				if ae != nil {
					fail(&c, line, "allocation")
				} else {
					n, ok := markup.pipe_cuts(row, cuts)
					if fields[2] == "-" {
						ok &&= n == 0
					} else {
						expected := strings.split(fields[2], ",", context.temp_allocator)
						ok &&= len(expected) == n
						for field, i in expected[:min(n, len(expected))] {
							value, valid := strconv.parse_int(field, 10)
							ok &&= valid && cuts[i] == value
						}
					}
					if !ok {fail(&c, line, "pipe_cuts")}
				}
				delete(row, alloc)
			} else {
				fail(&c, line, "malformed")
			}
			c.pipe += 1
		case "step":
			v: [5]int
			if !parse_ints(fields[1:], v[:]) {
				fail(&c, line, "malformed")
			} else if markup.step_width(v[0], v[1], v[2], v[3]) != v[4] {
				fail(&c, line, "step_width")
			}
			c.step += 1
		case "budget":
			v: [4]int
			if !parse_ints(fields[1:], v[:]) || v[3] < 0 || v[3] > 1 {
				fail(&c, line, "malformed")
			} else if markup.admit(v[0], v[1], v[2]) != (v[3] == 1) {
				fail(&c, line, "admit")
			}
			c.budget += 1
		case "merge":
			v: [4]int
			if !parse_ints(fields[1:], v[:]) || v[0] < 0 || v[0] > 1 || v[3] < 0 || v[3] > 1 {
				fail(&c, line, "malformed")
			} else if markup.piece_merges(v[0] == 1, v[1], v[2]) != (v[3] == 1) {
				fail(&c, line, "piece_merges")
			}
			c.merge += 1
		case "lf":
			if len(fields) != 3 {
				fail(&c, line, "malformed")
			} else {
				s, ok := hex_bytes(fields[1], alloc)
				n, nok := strconv.parse_int(fields[2], 10)
				if !ok || !nok {
					fail(&c, line, "malformed")
				} else if markup.lf_count(s) != n {
					fail(&c, line, "lf_count")
				}
				delete(s, alloc)
			}
			c.lf += 1
		case "split":
			if len(fields) != 3 {
				fail(&c, line, "malformed")
			} else {
				total, tok := strconv.parse_int(fields[2], 10)
				sum := 0
				good := tok
				for part in strings.split(fields[1], ",", context.temp_allocator) {
					s, ok := hex_bytes(part, alloc)
					if !ok {
						good = false
					}
					sum += markup.lf_count(s)
					delete(s, alloc)
				}
				if !good {
					fail(&c, line, "malformed")
				} else if sum != total {
					fail(&c, line, "split total")
				}
			}
			c.split += 1
		case "doc":
			if len(fields) != 4 {
				fail(&c, line, "malformed")
			} else {
				s, ok := hex_bytes(fields[1], alloc)
				ln, lok := strconv.parse_int(fields[2], 10)
				off, ook := strconv.parse_int(fields[3], 10)
				if !ok || !lok || !ook {
					fail(&c, line, "malformed")
				} else {
					d, perr := markup.parse(s, alloc)
					if perr != .None {
						fail(&c, line, "parse error")
					} else {
						bs := markup.blocks(&d)
						if len(bs) == 0 {
							fail(&c, line, "no blocks")
						} else {
							last := bs[len(bs) - 1]
							if last.at.line != ln || last.at.bytes.lo != off {
								fail(&c, line, "anchor")
							}
						}
						markup.destroy(&d)
					}
				}
				delete(s, alloc)
			}
			c.doc += 1
		case "attr":
			v: [3]int
			if !parse_ints(fields[1:], v[:]) || v[0] < 0 || v[0] >= len(markup.Attr_State) || v[1] < 0 || v[1] > 255 {
				fail(&c, line, "malformed")
			} else if int(markup.attr_step(markup.Attr_State(v[0]), u8(v[1]))) != v[2] {
				fail(&c, line, "attr_step")
			}
			c.attr += 1
		case "roman":
			if len(fields) != 3 {
				fail(&c, line, "malformed")
			} else {
				s, ok := hex_bytes(fields[1], alloc)
				n, nok := strconv.parse_u64(fields[2], 10)
				if !ok || !nok {
					fail(&c, line, "malformed")
				} else if markup.roman_value(s) != n {
					fail(&c, line, "roman_value")
				}
				delete(s, alloc)
			}
			c.roman += 1
		case "cont":
			v: [11]int
			valid := parse_ints(fields[1:], v[:])
			if valid {
				for x in v {
					valid &&= x >= 0
				}
				valid &&= v[0] <= 4 && v[3] <= 4 && v[1] <= 2 && v[4] <= 2 && v[6] <= 1
			}
			if !valid {
				fail(&c, line, "malformed")
			} else {
				prev := markup.Ordinal{markup.Numbering(v[0]), markup.Enclosure(v[1]), u64(v[2])}
				next := markup.Ordinal{markup.Numbering(v[3]), markup.Enclosure(v[4]), u64(v[5])}
				a, b, ok := markup.list_continues(prev, next)
				got: [5]int
				if ok {
					got = {1, int(a.numbering), int(a.value), int(b.numbering), int(b.value)}
				}
				if got != {v[6], v[7], v[8], v[9], v[10]} {
					fail(&c, line, "list_continues")
				}
			}
			c.cont += 1
		case:
			fail(&c, line, "unknown family")
		}
		free_all(context.temp_allocator)
	}

	leaks := len(track.allocation_map)
	bads := len(track.bad_free_array)
	mem.tracking_allocator_destroy(&track)
	if leaks != 0 || bads != 0 {
		fmt.eprintfln("oracle: leaks=%d bad_frees=%d", leaks, bads)
		c.bad += leaks + bads
	}
	if c.step == 0 || c.budget == 0 || c.merge == 0 || c.lf == 0 || c.split == 0 || c.doc == 0 || c.roman == 0 || c.cont == 0 || c.pipe == 0 || c.attr != len(markup.Attr_State) * 256 {
		fmt.eprintln("oracle: an expected vector family is empty")
		os.exit(1)
	}
	fmt.printfln(
		"oracle: step=%d budget=%d merge=%d lf=%d split=%d doc=%d roman=%d cont=%d attr=%d pipe=%d bad=%d",
		c.step, c.budget, c.merge, c.lf, c.split, c.doc, c.roman, c.cont, c.attr, c.pipe, c.bad,
	)
	if c.bad != 0 {
		os.exit(1)
	}
}
