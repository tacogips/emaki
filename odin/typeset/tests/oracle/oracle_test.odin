#+test
package typeset

// Staged by check.py into a copy of the package together with oracle_path_test.odin, which
// defines VECTORS_PATH. Compares the production checked arithmetic with the vectors printed by
// proofs/Oracle.lean from the audited definitions (see its header for the line formats). The
// values include zero and the unsigned 64-bit maximum. Not part of the plain package tests.

import "core:os"
import "core:strings"
import "core:testing"

oracle_u64 :: proc(s: string) -> (v: u64, ok: bool) {
	if len(s) == 0 || len(s) > 20 {
		return 0, false
	}
	for c in transmute([]u8)s {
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

oracle_list :: proc(s: string) -> (out: [dynamic]u64, ok: bool) {
	if s == "-" {
		return out, true
	}
	for part in strings.split(s, ",", context.temp_allocator) {
		v, pok := oracle_u64(part)
		if !pok {
			return out, false
		}
		append(&out, v)
	}
	return out, true
}

// "x" is a rejection, otherwise a decimal.
oracle_opt :: proc(s: string) -> (v: u64, present: bool, ok: bool) {
	if s == "x" {
		return 0, false, true
	}
	n, nok := oracle_u64(s)
	return n, true, nok
}

oracle_args :: proc(f: []string, want: int) -> (a: [8]u64, ok: bool) {
	if len(f) != want + 2 || want > 8 {
		return a, false
	}
	for i in 0 ..< want {
		v, vok := oracle_u64(f[i + 1])
		if !vok {
			return a, false
		}
		a[i] = v
	}
	return a, true
}

// The repeated remaining capacity fold performed for every charge.
oracle_fold :: proc(cap, live: u64, ns: []u64) -> (u64, bool) {
	cur := live
	for n in ns {
		if !fits(cur, cap, n) {
			return 0, false
		}
		cur += n
	}
	return cur, true
}

@(test)
typeset_oracle :: proc(t: ^testing.T) {
	data, err := os.read_entire_file_from_path(VECTORS_PATH, context.allocator)
	if !testing.expect(t, err == nil, "vectors are readable") {
		return
	}
	defer delete(data)
	text := string(data)
	counts: map[string]int
	defer delete(counts)
	lines := 0
	bad := 0
	for line in strings.split_lines_iterator(&text) {
		if len(line) == 0 {
			continue
		}
		lines += 1
		f := strings.fields(line, context.temp_allocator)
		if len(f) < 2 {
			bad += 1
			continue
		}
		counts[strings.clone(f[0], context.temp_allocator)] += 1
		last := f[len(f) - 1]
		switch f[0] {
		case "fits":
			a, ok := oracle_args(f, 3)
			if !ok {
				bad += 1
				continue
			}
			if fits(a[0], a[1], a[2]) != (last == "1") {
				bad += 1
			}
		case "mul":
			a, aok := oracle_args(f, 3)
			want, present, wok := oracle_opt(last)
			if !aok || !wok {
				bad += 1
				continue
			}
			got, gok := mul_capped(a[0], a[1], a[2])
			if gok != present || (present && got != want) {
				bad += 1
			}
		case "scale":
			if len(f) != 3 {
				bad += 1
				continue
			}
			pt, ok := oracle_u64(f[1])
			want, present, wok := oracle_opt(last)
			if !ok || !wok {
				bad += 1
				continue
			}
			got, gok := scale_px(pt)
			if gok != present || (present && got != want) {
				bad += 1
			}
		case "dims":
			if len(f) != 4 {
				bad += 1
				continue
			}
			w, ok1 := oracle_u64(f[1])
			h, ok2 := oracle_u64(f[2])
			if !ok1 || !ok2 || dims_ok(w, h) != (last == "1") {
				bad += 1
			}
		case "raw":
			if len(f) != 5 {
				bad += 1
				continue
			}
			w, ok1 := oracle_u64(f[1])
			h, ok2 := oracle_u64(f[2])
			c, ok3 := oracle_u64(f[3])
			want, present, wok := oracle_opt(last)
			if !ok1 || !ok2 || !ok3 || !wok {
				bad += 1
				continue
			}
			got, gok := raw_size(w, h, c)
			if gok != present || (present && got != want) {
				bad += 1
			}
		case "alloc":
			if len(f) != 4 {
				bad += 1
				continue
			}
			l, ok1 := oracle_u64(f[1])
			r, ok2 := oracle_u64(f[2])
			if !ok1 || !ok2 || alloc_admit(l, r) != (last == "1") {
				bad += 1
			}
		case "axis":
			if len(f) != 5 {
				bad += 1
				continue
			}
			e, ok1 := oracle_u64(f[2])
			a, ok2 := oracle_u64(f[3])
			if !ok1 || !ok2 || axis_matches(f[1] == "1", e, a) != (last == "1") {
				bad += 1
			}
		case "fixedh":
			if len(f) != 4 {
				bad += 1
				continue
			}
			b, ok1 := oracle_u64(f[1])
			l, ok2 := oracle_u64(f[2])
			if !ok1 || !ok2 || use_fixed_height(b, l) != (last == "1") {
				bad += 1
			}
		case "page":
			a, ok := oracle_args(f, 6)
			if !ok {
				bad += 1
				continue
			}
			before := Totals {
				pages  = a[0],
				pixels = a[1],
				bytes  = a[2],
			}
			next, admitted := admit_page(before, a[3], a[4], a[5])
			if last == "x" {
				// A refusal leaves the totals unchanged.
				if admitted || next != before {
					bad += 1
				}
			} else {
				parts, pok := oracle_list(last)
				defer delete(parts)
				if !pok || len(parts) != 3 || !admitted || next.pages != parts[0] || next.pixels != parts[1] || next.bytes != parts[2] {
					bad += 1
				}
			}
		case "fold":
			if len(f) != 5 {
				bad += 1
				continue
			}
			cap, ok1 := oracle_u64(f[1])
			live, ok2 := oracle_u64(f[2])
			ns, ok3 := oracle_list(f[3])
			defer delete(ns)
			want, present, wok := oracle_opt(last)
			if !ok1 || !ok2 || !ok3 || !wok {
				bad += 1
				continue
			}
			got, gok := oracle_fold(cap, live, ns[:])
			if gok != present || (present && got != want) {
				bad += 1
			}
			// The same fold through the production allocation budget when it is the allocation cap.
			if cap == MAX_PROVIDER_ALLOC && live == 0 && len(ns) <= 4 {
				cur: u64
				all := true
				for n in ns {
					if !alloc_admit(cur, n) {
						all = false
						break
					}
					cur += n
				}
				if all != present {
					bad += 1
				}
			}
		case "ordinal":
			a, ok := oracle_args(f, 3)
			want, present, wok := oracle_opt(last)
			if !ok || !wok {
				bad += 1
				continue
			}
			got, gok := item_ordinal(a[0] == 1, a[1], a[2])
			if gok != present || (present && got != want) {
				bad += 1
			}
		case "usable", "wrap":
			a, ok := oracle_args(f, 2)
			want, present, wok := oracle_opt(last)
			if !ok || !wok {
				bad += 1
				continue
			}
			got: u64
			gok: bool
			if f[0] == "usable" {
				got, gok = usable_width(a[0], a[1])
			} else {
				got, gok = wrap_lines(a[0], a[1])
			}
			if gok != present || (present && got != want) {
				bad += 1
			}
		case "pageset":
			if len(f) != 4 {
				bad += 1
				continue
			}
			pages, p_ok := oracle_list(f[1])
			defer delete(pages)
			totals, t_ok := oracle_list(f[2])
			defer delete(totals)
			_, admitted := page_set(pages[:], totals[:])
			if !p_ok || !t_ok || admitted != (last == "1") do bad += 1
		case "rerun":
			a, ok := oracle_args(f, 2)
			if !ok || rerun_admitted(a[0], a[1]) != (last == "1") do bad += 1
		case "allow":
			a, ok := oracle_args(f, 3)
			expected, good := oracle_u64(last)
			if !ok || !good || allowance(a[0], a[1], a[2]) != expected do bad += 1
		case:
			bad += 1
		}
	}
	testing.expect_value(t, bad, 0)
	testing.expect_value(t, len(counts), 16)
	for family in ([]string{"fits", "mul", "scale", "dims", "raw", "alloc", "axis", "fixedh", "page", "fold", "ordinal", "usable", "wrap", "pageset", "rerun", "allow"}) {
		testing.expect(t, counts[family] >= 10, "enough vectors of each family")
	}
	total := 0
	for _, n in counts {
		total += n
	}
	testing.expect_value(t, total, lines)
}
