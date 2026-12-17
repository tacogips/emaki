#+test
package markup_cache

// Staged by check.py into a copy of the package together with oracle_path_test.odin, which
// defines VECTORS_PATH. Compares the production planner, charge fold and FIFO updates with the
// vectors printed by proofs/Oracle.lean from the audited definitions (see its header for the
// line formats). Not part of the plain package tests: it needs the generated vector file.

import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

oracle_ints :: proc(s: string) -> (out: [dynamic]int, ok: bool) {
	if s == "-" {
		return out, true
	}
	for part in strings.split(s, ",", context.temp_allocator) {
		v, pok := strconv.parse_int(part, 10)
		if !pok {
			return out, false
		}
		append(&out, v)
	}
	return out, true
}

oracle_queue :: proc(st: ^State) -> [dynamic]int {
	q: [dynamic]int
	for i in 0 ..< st.count {
		append(&q, st.fifo[(st.head + i) % MAX_ENTRIES].charge)
	}
	return q
}

oracle_equal :: proc(a, b: []int) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(test)
cache_oracle :: proc(t: ^testing.T) {
	data, err := os.read_entire_file_from_path(VECTORS_PATH, context.allocator)
	if !testing.expect(t, err == nil, "vectors are readable") {
		return
	}
	defer delete(data)
	text := string(data)
	lines := 0
	plans := 0
	folds := 0
	rejected := 0
	accepted := 0
	bad := 0
	for line in strings.split_lines_iterator(&text) {
		if len(line) == 0 {
			continue
		}
		lines += 1
		f := strings.fields(line, context.temp_allocator)
		if f[0] == "fold" {
			folds += 1
			if len(f) != 4 {
				bad += 1
				continue
			}
			limit, lok := strconv.parse_int(f[1], 10)
			lens, qok := oracle_ints(f[2])
			defer delete(lens)
			if !lok || !qok {
				bad += 1
				continue
			}
			sum, ok := charge_of(lens[:], limit)
			if f[3] == "x" {
				if ok {
					bad += 1
				}
			} else {
				want, wok := strconv.parse_int(f[3], 10)
				if !wok || !ok || sum != want {
					bad += 1
				}
			}
			continue
		}
		if f[0] != "plan" || len(f) != 10 {
			bad += 1
			continue
		}
		plans += 1
		count, c1 := strconv.parse_int(f[1], 10)
		entry, c2 := strconv.parse_int(f[2], 10)
		total, c3 := strconv.parse_int(f[3], 10)
		used, c4 := strconv.parse_int(f[4], 10)
		charge, c5 := strconv.parse_int(f[5], 10)
		cs, c6 := oracle_ints(f[6])
		defer delete(cs)
		want_q, c7 := oracle_ints(f[8])
		defer delete(want_q)
		if !(c1 && c2 && c3 && c4 && c5 && c6 && c7) {
			bad += 1
			continue
		}
		l := Limits {
			count = count,
			entry = entry,
			total = total,
		}
		got := plan_admit(l, cs[:], used, charge)
		if f[7] == "x" {
			rejected += 1
			if got.ok {
				bad += 1
			}
		} else {
			accepted += 1
			k, kok := strconv.parse_int(f[7], 10)
			if !kok || !got.ok || got.drops != k {
				bad += 1
				continue
			}
		}
		// The real FIFO update on a queue built from the same charges.
		st := new(State)
		st.limits = l
		g: Garbage
		built := true
		for c in cs {
			e := new(Entry)
			e.charge = c
			if admit(st, &g, e) {
				continue
			}
			entry_free(context.allocator, e)
			built = false
			break
		}
		initial := oracle_queue(st)
		// Incremental admission may evict entries from an invalid input queue.
		// Only compare the transition when the reconstructed state is exact.
		if built && oracle_equal(initial[:], cs[:]) && st.bytes == used {
			before := oracle_queue(st)
			cand := new(Entry)
			cand.charge = charge
			admitted := admit(st, &g, cand)
			after := oracle_queue(st)
			if f[7] == "x" {
				if admitted || !oracle_equal(before[:], after[:]) {
					bad += 1 // a rejection must leave the queue unchanged
				}
				if !admitted {
					entry_free(context.allocator, cand)
				}
			} else {
				bytes, bok := strconv.parse_int(f[9], 10)
				if !admitted || !bok || !oracle_equal(after[:], want_q[:]) || st.count != len(want_q) || st.bytes != bytes {
					bad += 1
				}
				if !admitted {
					entry_free(context.allocator, cand)
				}
			}
			delete(before)
			delete(after)
		} else if f[7] != "x" {
			bad += 1 // an accepted vector always has a buildable consistent queue
		}
		delete(initial)
		dispose(context.allocator, &g)
		detach_all(st, &g)
		dispose(context.allocator, &g)
		free(st)
	}
	testing.expect_value(t, bad, 0)
	testing.expect(t, plans >= 50 && folds >= 20, "enough vectors of each family")
	testing.expect(t, accepted > 0 && rejected > 0, "both accepted and rejected plans occur")
	testing.expect_value(t, plans + folds, lines)
}
