#+test
package pdf_source

import "core:testing"
import "core:unicode/utf8"
import page "../page"
import scalar "../../vendor/odin-pdf/scalar"

// UTF-16 units of a UTF-8 string, built independently of the production decoder.
units_of :: proc(s: string, allocator := context.allocator) -> []u16 {
	out := make([dynamic]u16, 0, len(s), allocator)
	for r in s {
		if r >= 0x10000 {
			v := u32(r) - 0x10000
			append(&out, u16(0xD800 + (v >> 10)), u16(0xDC00 + (v & 0x3FF)))
		} else {
			append(&out, u16(r))
		}
	}
	return out[:]
}

ranges_of :: proc(t: ^testing.T, text, query: string) -> [dynamic][2]int {
	units := units_of(text)
	defer delete(units)
	d, ok, res := utf16_decode(units, context.allocator)
	testing.expect(t, ok)
	testing.expect_value(t, res, page.Resource_Error.None)
	defer decoded_destroy(&d, context.allocator)
	found, mres := utf16_match_ranges(d, query, context.allocator)
	testing.expect_value(t, mres, page.Resource_Error.None)
	defer delete(found)
	out := make([dynamic][2]int)
	for f in found {
		append(&out, [2]int{f.start, f.end})
	}
	return out
}

@(test)
decode_builds_exact_boundaries :: proc(t: ^testing.T) {
	text := "aあ𠮷é\x00z"
	units := units_of(text)
	defer delete(units)
	d, ok, res := utf16_decode(units, context.allocator)
	defer decoded_destroy(&d, context.allocator)
	testing.expect(t, ok)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, d.text, text)
	scalars := utf8.rune_count_in_string(text)
	testing.expect_value(t, len(d.boundaries), scalars + 1)
	testing.expect_value(t, d.boundaries[0], Boundary{0, 0})
	last := d.boundaries[len(d.boundaries) - 1]
	testing.expect_value(t, last.byte, len(text))
	testing.expect_value(t, last.unit, len(units))
	// The supplementary scalar (third) occupies two units and four bytes.
	testing.expect_value(t, d.boundaries[3].unit - d.boundaries[2].unit, 2)
	testing.expect_value(t, d.boundaries[3].byte - d.boundaries[2].byte, 4)
	// Strictly increasing prefixes.
	for i in 1 ..< len(d.boundaries) {
		testing.expect(t, d.boundaries[i].byte > d.boundaries[i - 1].byte)
		testing.expect(t, d.boundaries[i].unit > d.boundaries[i - 1].unit)
	}
	index, found := boundary_of_unit(d.boundaries, 2)
	testing.expect(t, found && index == 2)
	_, found = boundary_of_unit(d.boundaries, 3) // inside the surrogate pair
	testing.expect(t, !found)
	_, found = boundary_of_byte(d.boundaries, 2) // inside a three-byte scalar
	testing.expect(t, !found)
}

@(test)
decode_rejects_isolated_surrogates :: proc(t: ^testing.T) {
	bad := [][]u16{{0xD800}, {0xDC00}, {0x61, 0xD800, 0x62}, {0xDC00, 0xD800}, {0xD800, 0xD800, 0xDC00}}
	for units in bad {
		counting: Counting
		allocator := counting_make(&counting, 0)
		_, ok, res := utf16_decode(units, allocator)
		testing.expect(t, !ok)
		testing.expect_value(t, res, page.Resource_Error.None)
		testing.expect_value(t, counting.count, 0)
		testing.expect_value(t, counting.live, 0)
	}
	empty, ok, res := utf16_decode(nil, context.allocator)
	defer decoded_destroy(&empty, context.allocator)
	testing.expect(t, ok)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, len(empty.text), 0)
	testing.expect_value(t, len(empty.boundaries), 1)
}

@(test)
decode_requests_exact_storage :: proc(t: ^testing.T) {
	units := []u16{0x41, 0xd83d, 0xde00, 0x65e5, 0x672c}
	counting: Counting
	allocator := counting_make(&counting, 0)
	d, ok, res := utf16_decode(units, allocator)
	testing.expect(t, ok && res == .None)
	testing.expect_value(t, counting.count, 2)
	testing.expect_value(t, counting.requests[0], 5 * size_of(Boundary))
	testing.expect_value(t, counting.requests[1], 11)
	decoded_destroy(&d, allocator)
	testing.expect_value(t, counting.live, 0)
}

@(test)
decode_reports_allocation_failure :: proc(t: ^testing.T) {
	units := units_of("abc")
	defer delete(units)
	for fail_at in 1 ..= 2 {
		counting: Counting
		allocator := counting_make(&counting, fail_at)
		_, ok, res := utf16_decode(units, allocator)
		testing.expect(t, !ok)
		testing.expect_value(t, res, page.Resource_Error.Out_Of_Memory)
		testing.expect_value(t, counting.live, 0)
	}
}

@(test)
match_ranges_are_utf16_units_and_case_insensitive :: proc(t: ^testing.T) {
	got := ranges_of(t, "自然数と自然数", "自然数")
	defer delete(got)
	testing.expect_value(t, len(got), 2)
	testing.expect_value(t, got[0], [2]int{0, 3})
	testing.expect_value(t, got[1], [2]int{4, 7})

	// A non-BMP character before the match occupies two UTF-16 units.
	got2 := ranges_of(t, "\U00020BB7野 Lean", "lean")
	defer delete(got2)
	testing.expect_value(t, len(got2), 1)
	testing.expect_value(t, got2[0], [2]int{4, 8})

	got3 := ranges_of(t, "LEAN lean", "Lean")
	defer delete(got3)
	testing.expect_value(t, len(got3), 2)
	testing.expect_value(t, got3[0], [2]int{0, 4})
	testing.expect_value(t, got3[1], [2]int{5, 9})

	// Nonoverlapping: advance by the needle length on success.
	got4 := ranges_of(t, "aaaa", "aa")
	defer delete(got4)
	testing.expect_value(t, len(got4), 2)
	testing.expect_value(t, got4[0], [2]int{0, 2})
	testing.expect_value(t, got4[1], [2]int{2, 4})

	// A match that ends with a supplementary scalar.
	got5 := ranges_of(t, "ab\U00020BB7", "b\U00020BB7")
	defer delete(got5)
	testing.expect_value(t, len(got5), 1)
	testing.expect_value(t, got5[0], [2]int{1, 4})
}

@(test)
match_ranges_reject_empty_invalid_and_long_queries :: proc(t: ^testing.T) {
	for query in ([]string{"", "abcd", "\xff", "a\xc0"}) {
		got := ranges_of(t, "abc", query)
		defer delete(got)
		testing.expect_value(t, len(got), 0)
	}
	got := ranges_of(t, "", "a")
	defer delete(got)
	testing.expect_value(t, len(got), 0)
	// No normalization: precomposed and combining forms differ.
	got2 := ranges_of(t, "é", "é")
	defer delete(got2)
	testing.expect_value(t, len(got2), 0)
}

@(test)
match_ranges_fail_cleanly :: proc(t: ^testing.T) {
	units := units_of("Lean lean")
	defer delete(units)
	d, ok, res := utf16_decode(units, context.allocator)
	defer decoded_destroy(&d, context.allocator)
	testing.expect(t, ok && res == .None)
	for fail_at in 1 ..= 6 {
		counting: Counting
		allocator := counting_make(&counting, fail_at)
		found, mres := utf16_match_ranges(d, "lean", allocator)
		if counting.count >= fail_at {
			// The refused request was reached: no partial result may escape.
			testing.expect_value(t, mres, page.Resource_Error.Out_Of_Memory)
			testing.expect_value(t, len(found), 0)
		} else {
			testing.expect_value(t, mres, page.Resource_Error.None)
			testing.expect_value(t, len(found), 2)
			delete(found, allocator)
		}
		testing.expect_value(t, counting.live, 0)
	}
}

@(test)
trim_and_hash_helpers :: proc(t: ^testing.T) {
	trimmed, off := trim_with_offset(" \t　 自然数 \n")
	testing.expect_value(t, trimmed, "自然数")
	testing.expect_value(t, off, 6)
	trimmed, off = trim_with_offset("   ")
	testing.expect_value(t, len(trimmed), 0)
	// Independent FNV-1a 64 vectors.
	testing.expect_value(t, fnv1a_64(nil), u64(0xcbf29ce484222325))
	testing.expect_value(t, fnv1a_64([]u8{'a'}), u64(0xaf63dc4c8601ec8c))
	testing.expect_value(t, fnv1a_64(transmute([]u8)string("foobar")), u64(0x85944171f73967e8))
	testing.expect(t, fnv1a_64([]u8{1, 2, 3}) != fnv1a_64([]u8{1, 2, 4}))
}

@(test)
scalar_public_prefix_limits :: proc(t: ^testing.T) {
 units := []u16{0x41, 0xd83d, 0xde00, 0x65e5, 0x672c}
 expected := []u8{0x41, 0xf0, 0x9f, 0x98, 0x80, 0xe6, 0x97, 0xa5, 0xe6, 0x9c, 0xac}
 widths := []int{0, 1, 5, 8, 11}
 unit_counts := []int{0, 1, 3, 4, 5}
 for capacity in 0 ..= 12 {
  for budget in 0 ..= 12 {
   buf: [14]u8
   for &b in buf { b = 0xaa }
   state, status := scalar.take_utf8(units, .Strict, u64(budget), buf[1:1+capacity])
   index := 0
   for i in 0 ..< len(widths) {
    if widths[i] <= capacity && widths[i] <= budget { index = i }
   }
   testing.expect_value(t, state.bytes, widths[index])
   testing.expect_value(t, state.units, unit_counts[index])
   testing.expect_value(t, state.remaining, u64(budget - widths[index]))
   if index == 4 { testing.expect_value(t, status, scalar.Step_Status.Complete) } else { testing.expect_value(t, status, scalar.Step_Status.Cut) }
   for i in 0 ..< len(buf) {
    want: u8 = 0xaa
    if i > 0 && i <= widths[index] { want = expected[i-1] }
    testing.expect_value(t, buf[i], want)
   }
  }
 }
 for bad in ([][]u16{{0x41, 0xd800}, {0x41, 0xdc00}}) {
  buf: [1]u8
  state, status := scalar.take_utf8(bad, .Strict, 1, buf[:])
  testing.expect_value(t, state.units, 1)
  testing.expect_value(t, status, scalar.Step_Status.Invalid)
 }
}

@(test)
decode_independent_japanese_prefix :: proc(t: ^testing.T) {
 units := []u16{0x41, 0xd83d, 0xde00, 0x65e5, 0x672c}
 n, bytes, valid := utf16_scan(units)
 testing.expect(t, valid && n == 4 && bytes == 11)
 d, ok, res := utf16_decode(units, context.allocator)
 defer decoded_destroy(&d, context.allocator)
 testing.expect(t, ok && res == .None)
 testing.expect_value(t, d.text, "\x41\xf0\x9f\x98\x80\xe6\x97\xa5\xe6\x9c\xac")
 expected := []Boundary{{0,0}, {1,1}, {5,3}, {8,4}, {11,5}}
 for i in 0 ..< len(expected) { testing.expect_value(t, d.boundaries[i], expected[i]) }
 _, found := boundary_of_unit(d.boundaries, 2)
 testing.expect(t, !found)
 _, found = boundary_of_byte(d.boundaries, 3)
 testing.expect(t, !found)
 ranges, err := utf16_match_ranges(d, "日本", context.allocator)
 defer delete(ranges)
 testing.expect(t, err == .None && len(ranges) == 1)
 if len(ranges) == 1 { testing.expect_value(t, ranges[0], Unit_Range{3,5}) }
}
