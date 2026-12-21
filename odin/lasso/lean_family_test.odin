#+test
package lasso

// The expand_block_hit half of the lasso family in crates/emaki-core/tests/lean_oracle/stream_lasso.rs.
// Rust drew 240 random offset pairs over the text below. Here all 28 ordered pairs of the seven
// scalar boundaries run once. Expected scalar spans were derived by hand from the sentence rule
// (terminators at scalars 1 and 4), not from the implementation. The filter_hits_with half has no
// Odin counterpart because the polygon predicate is not injectable. Polygon overlap is checked
// against an independent clipping reference in differential_test.odin and against compiled Rust
// in tests/lasso_oracle.

import "core:testing"
import "core:unicode/utf8"

@(test)
lean_family_sentence_expansion_over_every_boundary_pair :: proc(t: ^testing.T) {
	text := "猫。 a!😀"
	bytes := [7]uint{0, 3, 6, 7, 8, 9, 13}
	testing.expect_value(t, uint(len(text)), uint(13))
	// start depends on the first boundary alone. Terminators sit at scalars 1 and 4.
	start := [7]int{0, 0, 2, 2, 2, 5, 5}
	// end for a collapsed span (from == to) by the second boundary.
	end_collapsed := [7]int{2, 2, 5, 5, 5, 6, 6}
	// end for a proper span (from < to) by the second boundary. Entry 0 is never used.
	end_span := [7]int{0, 2, 2, 5, 5, 5, 6}
	for f in 0 ..< 7 {
		for to in f ..< 7 {
			lo, hi := expand_sentence(text, bytes[f], bytes[to])
			want_end := end_collapsed[to] if f == to else end_span[to]
			got_lo := utf8.rune_count_in_string(text[:lo])
			got_hi := utf8.rune_count_in_string(text[:hi])
			testing.expectf(t, got_lo == start[f] && got_hi == want_end, "from %d to %d got (%d, %d) want (%d, %d)", f, to, got_lo, got_hi, start[f], want_end)
		}
	}
}
