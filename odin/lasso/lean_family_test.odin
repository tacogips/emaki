#+test
package lasso

// The expand_block_hit half of the lasso family in crates/emaki-core/tests/lean_oracle/stream_lasso.rs.
// Rust drew 240 random offset pairs over the text below. Here all 28 ordered pairs of the seven
// scalar boundaries run once. Expected scalar spans were derived by hand from the sentence rule
// (terminators at scalars 1 and 4), not from the implementation. The second test replays the 240
// seeded iterations with the bitmask predicate in filter_hits_with and the same hand-derived
// sentence spans. Polygon overlap is checked against an independent clipping reference in
// differential_test.odin and against compiled Rust in tests/lasso_oracle.

import "core:testing"
import "core:unicode/utf8"

FAMILY_TEXT :: "猫。 a!😀"
// The scalar boundaries of FAMILY_TEXT in bytes.
FAMILY_BYTES := [7]uint{0, 3, 6, 7, 8, 9, 13}
// Scalar spans by boundary. The start depends on the first boundary alone. Terminators sit
// at scalars 1 and 4.
FAMILY_START := [7]int{0, 0, 2, 2, 2, 5, 5}
// End for a collapsed span (from == to) by the second boundary.
FAMILY_END_COLLAPSED := [7]int{2, 2, 5, 5, 5, 6, 6}
// End for a proper span (from < to) by the second boundary. Entry 0 is never used.
FAMILY_END_SPAN := [7]int{0, 2, 2, 5, 5, 5, 6}

check_family_span :: proc(t: ^testing.T, f, to: int) {
	lo, hi := expand_sentence(FAMILY_TEXT, FAMILY_BYTES[f], FAMILY_BYTES[to])
	want_end := FAMILY_END_COLLAPSED[to] if f == to else FAMILY_END_SPAN[to]
	// A constant cannot be sliced with variable indices.
	text: string = FAMILY_TEXT
	got_lo := utf8.rune_count_in_string(text[:lo])
	got_hi := utf8.rune_count_in_string(text[:hi])
	testing.expectf(t, got_lo == FAMILY_START[f] && got_hi == want_end, "from %d to %d got (%d, %d) want (%d, %d)", f, to, got_lo, got_hi, FAMILY_START[f], want_end)
}

@(test)
lean_family_sentence_expansion_over_every_boundary_pair :: proc(t: ^testing.T) {
	testing.expect_value(t, uint(len(FAMILY_TEXT)), uint(13))
	for f in 0 ..< 7 {
		for to in f ..< 7 {
			check_family_span(t, f, to)
		}
	}
}

Mask_Probe :: struct {
	mask:  u64,
	calls: int,
}

mask_overlap :: proc(_: []Point, box: Box, user: rawptr) -> bool {
	p := (^Mask_Probe)(user)
	p.calls += 1
	return p.mask & (1 << uint(box.x0)) != 0
}

@(test)
lean_family_filter_hits_with_over_seeded_cases :: proc(t: ^testing.T) {
	seed := u64(0x0123_4567_89ab_cdef)
	poly: [4]Point
	for i in 0 ..< 240 {
		seed ~= seed << 13
		seed ~= seed >> 7
		seed ~= seed << 17
		n := i % 5
		targets: [4]Target
		for &target, j in targets {
			box := Box{i32(j), 0, i32(j), 0}
			target = media_target(u64(j) + 10, box) if j % 2 == 0 else text_target(u64(j), 0, 1, box)
		}
		probe := Mask_Probe{mask = seed % 16}
		hits, err := filter_hits_with(poly[:n], targets[:], mask_overlap, &probe, context.allocator)
		defer delete(hits)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, probe.calls, 0 if n < 3 else 4)

		want_ids: [4]u64
		want_hits, want_media, got_media := 0, 0, 0
		for j in 0 ..< 4 {
			if n < 3 || probe.mask & (1 << uint(j)) == 0 {continue}
			want_hits += 1
			if j % 2 == 0 {
				want_ids[want_media] = u64(j) + 10
				want_media += 1
			}
		}
		testing.expect_value(t, len(hits), want_hits)
		for hit in hits {
			if hit.kind != .Media {continue}
			testing.expectf(t, got_media < want_media && hit.id == want_ids[got_media], "case %d media order", i)
			got_media += 1
		}
		testing.expect_value(t, got_media, want_media)

		a := int((seed >> 8) % len(FAMILY_BYTES))
		b := int((seed >> 16) % len(FAMILY_BYTES))
		check_family_span(t, min(a, b), max(a, b))
	}
}
