#+build darwin
package main

// Compares the production predicates with decisions generated from the proved Lean definitions
// (proofs/Verified.lean) and the hash with an independent implementation (check.py).
//
// Input lines, one per vector:
//   fits COUNT CAPACITY RETAINED LIMIT CHARGE OK
//   pix WIDTH HEIGHT STRIDE LEN OK BYTES
//   hash HEXTEXT SIZE R G B A SX SY HASH   (text and IEEE bit patterns in hex, f64 size and
//        scales, f32 colors; the expected hash decimal; "-" stands for empty text)
//
// `fits_budget` and `checked_pixel_bytes` are the very procedures admission planning and native
// creation call. Any mismatch, malformed line or empty family fails (exit 1).

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import sc ".."

Counts :: struct {
	fits, pix, hash, bad: int,
}

fail :: proc(c: ^Counts, line: string, why: string) {
	c.bad += 1
	if c.bad <= 10 {
		fmt.eprintfln("oracle: MISMATCH (%s): %s", why, line)
	}
}

ints :: proc(fields: []string, out: []int) -> bool {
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

hex_bytes :: proc(s: string, allocator := context.allocator) -> (out: []u8, ok: bool) {
	if len(s)%2 != 0 {
		return nil, false
	}
	out = make([]u8, len(s) / 2, allocator)
	for i in 0 ..< len(out) {
		v, vok := strconv.parse_u64(s[2 * i:2 * i + 2], 16)
		if !vok {
			delete(out, allocator)
			return nil, false
		}
		out[i] = u8(v)
	}
	return out, true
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
	c: Counts
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if len(line) == 0 {
			continue
		}
		fields := strings.fields(line)
		defer delete(fields)
		if len(fields) == 0 {
			continue
		}
		switch fields[0] {
		case "fits":
			v: [6]int
			if !ints(fields[1:], v[:]) {
				fail(&c, line, "malformed")
				continue
			}
			got := sc.fits_budget(v[0], v[1], v[2], v[3], v[4])
			if got != (v[5] == 1) {
				fail(&c, line, fmt.tprintf("fits_budget returned %v", got))
			}
			c.fits += 1
		case "pix":
			v: [6]int
			if !ints(fields[1:], v[:]) {
				fail(&c, line, "malformed")
				continue
			}
			bytes, ok := sc.checked_pixel_bytes(v[0], v[1], v[2], v[3])
			if ok != (v[4] == 1) || bytes != v[5] {
				fail(&c, line, fmt.tprintf("checked_pixel_bytes returned %d, %v", bytes, ok))
			}
			c.pix += 1
		case "hash":
			if len(fields) != 10 {
				fail(&c, line, "malformed")
				continue
			}
			raw, hok := hex_bytes(fields[1] if fields[1] != "-" else "")
			defer delete(raw)
			bits: [7]u64
			good := hok
			for i in 0 ..< 7 {
				b, bok := strconv.parse_u64(fields[2 + i], 16)
				bits[i] = b
				good &&= bok
			}
			want, wok := strconv.parse_u64(fields[9], 10)
			if !good || !wok {
				fail(&c, line, "malformed")
				continue
			}
			key := sc.Key {
				text  = string(raw),
				size  = transmute(f64)bits[0],
				rgba  = {transmute(f32)u32(bits[1]), transmute(f32)u32(bits[2]), transmute(f32)u32(bits[3]), transmute(f32)u32(bits[4])},
				scale = {transmute(f64)bits[5], transmute(f64)bits[6]},
			}
			got := sc.key_hash(key)
			if got != want {
				fail(&c, line, fmt.tprintf("key_hash returned %d", got))
			}
			c.hash += 1
		case:
			fail(&c, line, "unknown family")
		}
	}
	fmt.printfln("oracle: fits=%d pix=%d hash=%d bad=%d", c.fits, c.pix, c.hash, c.bad)
	if c.bad != 0 || c.fits == 0 || c.pix == 0 || c.hash == 0 {
		os.exit(1)
	}
}
