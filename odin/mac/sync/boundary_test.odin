#+test
package emaki_sync

// Boundary and differential tests for the offset arithmetic. The oracle here is a
// boundary table built from `for r in string` (no shared code with `byte_of_unit`), and
// the production path (`ime.resolve_range` over the session index table) is compared with
// it for every (location, length) pair of a small exhaustive corpus.

import "core:testing"
import "core:unicode/utf8"
import ime "../../../vendor/gekko/ime"
import text "../../../vendor/gekko/text"

Bound :: struct {
	unit: int,
	byte: int,
}

// All scalar boundaries of `s` as (utf16 unit, byte) pairs, including the end.
boundaries :: proc(s: string, allocator := context.temp_allocator) -> []Bound {
	out := make([dynamic]Bound, allocator)
	u := 0
	for r, i in s {
		append(&out, Bound{u, i})
		u += 2 if r > 0xFFFF else 1
	}
	append(&out, Bound{u, len(s)})
	return out[:]
}

oracle_byte :: proc(bs: []Bound, unit: int) -> (int, bool) {
	for b in bs {
		if b.unit == unit {
			return b.byte, true
		}
	}
	return 0, false
}

// Every string of up to 4 scalars over a mixed-width alphabet (1, 2, 3 and 4 byte
// scalars, a combining mark, a tab).
ALPHABET := [?]string{"a", "é", "猫", "😀", "́", "\t"}

each_corpus :: proc(f: proc(s: string, data: rawptr), data: rawptr) {
	n := len(ALPHABET)
	total := 1
	for _ in 0 ..< 4 {
		total *= n
	}
	buf: [32]u8
	for code in 0 ..< total {
		// code in base n gives exactly 4 digits; digits are skipped by a leading 'a' prefix
		// only through the alphabet, so shorter strings come from the prefixes below.
		c := code
		len_used := 0
		for _ in 0 ..< 4 {
			g := ALPHABET[c % n]
			c /= n
			copy(buf[len_used:], g)
			len_used += len(g)
		}
		full := string(buf[:len_used])
		// every scalar-aligned prefix of the 4-scalar string is also a corpus member
		i := 0
		for {
			f(full[:i], data)
			if i >= len(full) {
				break
			}
			_, w := utf8.decode_rune_in_string(full[i:])
			i += w
		}
	}
}

Diff_State :: struct {
	t:        ^testing.T,
	checked:  int,
	mismatch: int,
}

diff_scan :: proc(s: string, data: rawptr) {
	st := (^Diff_State)(data)
	bs := boundaries(s)
	defer free_all(context.temp_allocator)
	last := bs[len(bs) - 1].unit
	for u in -1 ..= last + 1 {
		wb, wok := oracle_byte(bs, u)
		gb, gok := byte_of_unit(s, u)
		st.checked += 1
		if wok != gok || (wok && wb != gb) {
			st.mismatch += 1
			testing.expectf(st.t, false, "byte_of_unit(%q,%d) = %d,%v want %d,%v", s, u, gb, gok, wb, wok)
			return
		}
		if gok {
			back, bok := unit_of_byte(s, gb)
			if !bok || back != u {
				st.mismatch += 1
				testing.expectf(st.t, false, "unit_of_byte(%q,%d) = %d,%v want %d", s, gb, back, bok, u)
				return
			}
		}
	}
	// bytes strictly inside a scalar are never accepted
	for b in 0 ..= len(s) {
		_, wok := unit_of_byte(s, b)
		is_bound := false
		for x in bs {
			if x.byte == b {
				is_bound = true
			}
		}
		if wok != is_bound {
			st.mismatch += 1
			testing.expectf(st.t, false, "unit_of_byte(%q,%d) ok=%v want %v", s, b, wok, is_bound)
			return
		}
	}
	_, nok := unit_of_byte(s, -1)
	_, hok := unit_of_byte(s, len(s) + 1)
	testing.expect(st.t, !nok && !hok)
}

@(test)
test_differential_scan_vs_boundary_table :: proc(t: ^testing.T) {
	st := Diff_State{t = t}
	each_corpus(diff_scan, &st)
	testing.expect(t, st.checked > 10000, "corpus unexpectedly small")
	testing.expect_value(t, st.mismatch, 0)
}

diff_native :: proc(s: string, data: rawptr) {
	st := (^Diff_State)(data)
	tab: text.Index_Table
	if text.index_table_init(&tab, s) != text.Error.None {
		testing.expectf(st.t, false, "index table for %q", s)
		st.mismatch += 1
		return
	}
	defer text.index_table_destroy(&tab)
	bs := boundaries(s)
	defer free_all(context.temp_allocator)
	last := bs[len(bs) - 1].unit
	// a document with a prefix and a suffix around the line checks the base translation
	base := 3
	doc_len := base + len(s) + 2
	for loc in 0 ..= last + 1 {
		for n in 0 ..= last + 2 {
			lo_b, lo_ok := oracle_byte(bs, loc)
			hi_b, hi_ok := oracle_byte(bs, loc + n)
			from, to, err := doc_range_of_native(&tab, ime.Range{uint(loc), uint(n)}, base, len(s), doc_len)
			st.checked += 1
			want_ok := lo_ok && hi_ok
			if want_ok {
				if err != .None || int(from) != base + lo_b || int(to) != base + hi_b {
					st.mismatch += 1
					testing.expectf(st.t, false, "%q [%d,+%d): err %v from %d to %d want %d..%d", s, loc, n, err, from, to, base + lo_b, base + hi_b)
					return
				}
			} else if err != .Native {
				st.mismatch += 1
				testing.expectf(st.t, false, "%q [%d,+%d): err %v, want Native", s, loc, n, err)
				return
			}
		}
	}
}

@(test)
test_differential_index_table_vs_boundary_table :: proc(t: ^testing.T) {
	st := Diff_State{t = t}
	each_corpus(diff_native, &st)
	testing.expect(t, st.checked > 10000, "corpus unexpectedly small")
	testing.expect_value(t, st.mismatch, 0)
}

@(test)
test_malformed_bytes_are_refused_by_the_scan :: proc(t: ^testing.T) {
	bad := [?]string{"\xff", "a\x80", "\xe7\x8c", "\xf0\x9f\x98", "\xc0\xaf"}
	for s in bad {
		_, ok := byte_of_unit(s, len(s) + 1)
		testing.expectf(t, !ok, "%q over-request", s)
	}
	_, ok := byte_of_unit("\xff", 1)
	testing.expect(t, !ok)
	_, ok = byte_of_unit("a\x80", 2)
	testing.expect(t, !ok)
	_, ok = unit_of_byte("\xe7\x8c", 2)
	testing.expect(t, !ok)
	// the valid prefix before the damage is still translatable
	b, ok2 := byte_of_unit("a\x80", 1)
	testing.expect(t, ok2 && b == 1)
}

@(test)
test_local_to_doc_boundaries :: proc(t: ^testing.T) {
	Case :: struct {
		lo, hi, base, seg, doc: int,
		err:                    Range_Error,
		from, to:               uint,
	}
	cases := [?]Case {
		{0, 0, 0, 0, 0, .None, 0, 0}, // empty document
		{0, 0, 5, 0, 5, .None, 5, 5}, // empty segment at the end
		{0, 3, 2, 3, 5, .None, 2, 5}, // segment reaches the document end
		{3, 3, 2, 3, 5, .None, 5, 5},
		{0, 4, 2, 3, 5, .Geometry, 0, 0}, // hi beyond segment
		{-1, 0, 2, 3, 5, .Geometry, 0, 0}, // negative lo
		{2, 1, 2, 3, 5, .Geometry, 0, 0}, // reversed
		{0, 0, 6, 0, 5, .Geometry, 0, 0}, // base beyond document
		{0, 0, 3, 3, 5, .Geometry, 0, 0}, // segment overruns document
		{0, 0, -1, 0, 5, .Geometry, 0, 0}, // negative base
		{0, 0, 0, -1, 5, .Geometry, 0, 0}, // negative segment
		{0, 0, 0, 0, -1, .Geometry, 0, 0}, // negative document
		{0, 1, max(int) - 1, 1, max(int), .None, uint(max(int) - 1), uint(max(int)) }, // top of range, no wrap
		{0, 1, max(int), 1, max(int), .Geometry, 0, 0}, // base + seg would wrap
	}
	for c, i in cases {
		from, to, err := local_to_doc(c.lo, c.hi, c.base, c.seg, c.doc)
		testing.expectf(t, err == c.err, "case %d err %v want %v", i, err, c.err)
		if c.err == .None {
			testing.expectf(t, from == c.from && to == c.to, "case %d %d..%d want %d..%d", i, from, to, c.from, c.to)
		} else {
			testing.expectf(t, from == 0 && to == 0, "case %d must not leak endpoints", i)
		}
	}
	testing.expect(t, geometry_ok(0, 0, 0))
	testing.expect(t, !geometry_ok(1, 0, 0))
	testing.expect(t, !geometry_ok(max(int), 1, max(int)))
}

// Brute-force segment oracle: the maximal break-free interval around `h`.
oracle_segment :: proc(doc: string, h: int) -> (sb, se: int) {
	sb, se = 0, len(doc)
	for r, i in doc {
		if !text.is_hard_break(r) {
			continue
		}
		w := utf8.rune_size(r)
		if i + w <= h && i + w > sb {
			sb = i + w
		}
		if i >= h && i < se {
			se = i
		}
	}
	return
}

@(test)
test_differential_segments :: proc(t: ^testing.T) {
	// hard breaks (CR, NEL, LS, PS, VT, FF) mixed with ordinary scalars
	parts := [?]string{"a", "猫", "\r", "\u0085", " ", " ", "\v", "\f", "😀", "\t"}
	n := len(parts)
	total := n * n * n * n
	checked := 0
	buf: [64]u8
	for code in 0 ..< total {
		c := code
		used := 0
		for _ in 0 ..< 4 {
			g := parts[c % n]
			c /= n
			copy(buf[used:], g)
			used += len(g)
		}
		doc := string(buf[:used])
		h := 0
		for {
			sb, se := segment_around(doc, h, 0, len(doc))
			wb, we := oracle_segment(doc, h)
			checked += 1
			if sb != wb || se != we {
				testing.expectf(t, false, "%q h=%d got [%d,%d) want [%d,%d)", doc, h, sb, se, wb, we)
				return
			}
			if h >= len(doc) {
				break
			}
			_, w := utf8.decode_rune_in_string(doc[h:])
			h += w
		}
	}
	testing.expect(t, checked > 10000)
}

@(test)
test_segment_alignment_and_clamping :: proc(t: ^testing.T) {
	doc := "a猫b"
	// h outside the row clamps into it
	sb, se := segment_around(doc, 100, 0, len(doc))
	testing.expect_value(t, [2]int{sb, se}, [2]int{0, len(doc)})
	sb, se = segment_around(doc, -5, 0, len(doc))
	testing.expect_value(t, [2]int{sb, se}, [2]int{0, len(doc)})
	// a row that excludes its neighbours bounds the segment
	sb, se = segment_around("x\ny\nz", 3, 2, 3)
	testing.expect_value(t, [2]int{sb, se}, [2]int{2, 3})
	// alignment helpers never split a scalar
	testing.expect_value(t, align_down(doc, 2, 0), 1) // inside 猫
	testing.expect_value(t, align_down(doc, 3, 0), 1)
	testing.expect_value(t, align_up(doc, 2, len(doc)), 4)
	testing.expect_value(t, align_up(doc, 1, len(doc)), 1)
	testing.expect_value(t, align_down(doc, 2, 1), 1) // lower bound wins
	testing.expect_value(t, align_up(doc, 3, 3), 3) // upper bound wins
}
