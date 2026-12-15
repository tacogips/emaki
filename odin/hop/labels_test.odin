#+test
package hop

import "core:testing"
import "core:unicode/utf8"

@(test)
test_depth_matches_independent_for_every_count :: proc(t: ^testing.T) {
	for k in ([]uint{2, 3, 4, 26, 4096}) {
		for n in uint(1) ..= MAX_TARGETS {
			depth, total, err := label_layout(n, k)
			if !testing.expect_value(t, err, Error.None) {
				return
			}
			want := least_depth(n, k)
			if depth != want || total != n * want {
				testing.expectf(t, false, "k=%d n=%d depth %d want %d total %d", k, n, depth, want, total)
				return
			}
		}
	}
	// zero count generates nothing
	depth, total, err := label_layout(0, 26)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, depth, uint(0))
	testing.expect_value(t, total, uint(0))
}

@(test)
test_depth_bounds_at_default_and_binary_radix :: proc(t: ^testing.T) {
	testing.expect_value(t, label_depth(4096, 26), uint(3))
	testing.expect_value(t, label_depth(4096, 2), uint(12))
	testing.expect_value(t, label_depth(1, 26), uint(1))
	testing.expect_value(t, label_depth(26, 26), uint(1))
	testing.expect_value(t, label_depth(27, 26), uint(2))
	testing.expect_value(t, label_depth(676, 26), uint(2))
	testing.expect_value(t, label_depth(677, 26), uint(3))
	// four targets over keys "abc": aa, ab, ac, ba
	keys := runes_of("abc")
	defer delete(keys)
	depth, total, err := label_layout(4, 3)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, depth, uint(2))
	testing.expect_value(t, total, uint(8))
	want := []string{"aa", "ab", "ac", "ba"}
	for w, rank in want {
		code := make([]rune, int(depth))
		defer delete(code)
		label_encode(code, keys[:], uint(rank))
		wr := runes_of(w)
		defer delete(wr)
		for i in 0 ..< len(code) {
			testing.expect_value(t, code[i], wr[i])
		}
	}
}

// Independent rank decoding of every label, for every count at the binary and
// default radix (all ranks at every depth boundary, ends and middle elsewhere).
@(test)
test_labels_decode_to_their_rank_for_every_count :: proc(t: ^testing.T) {
	bin := runes_of("ab")
	defer delete(bin)
	dflt := runes_of(DEFAULT_KEYS)
	defer delete(dflt)
	for keys in ([][]rune{bin[:], dflt[:]}) {
		k := uint(len(keys))
		for n in uint(1) ..= MAX_TARGETS {
			depth, _, err := label_layout(n, k)
			if !testing.expect_value(t, err, Error.None) {
				return
			}
			code := make([]rune, int(depth))
			defer delete(code)
			boundary := n == MAX_TARGETS || label_depth(n + 1, k) != depth || label_depth(n - 1 if n > 1 else 1, k) != depth
			if boundary {
				seen := make(map[uint]bool)
				defer delete(seen)
				for rank in uint(0) ..< n {
					label_encode(code, keys, rank)
					got, ok := decode_label(code, keys)
					if !ok || got != rank {
						testing.expectf(t, false, "k=%d n=%d rank %d decoded %d ok=%v", k, n, rank, got, ok)
						return
					}
					seen[got] = true
				}
				testing.expect_value(t, uint(len(seen)), n)
			} else {
				for rank in ([]uint{0, n / 2, n - 1}) {
					label_encode(code, keys, rank)
					got, ok := decode_label(code, keys)
					if !ok || got != rank {
						testing.expectf(t, false, "k=%d n=%d rank %d decoded %d", k, n, rank, got)
						return
					}
				}
			}
		}
	}
}

// Brute-force prefix freedom for small counts around k^d +- 1.
@(test)
test_labels_are_prefix_free_around_powers :: proc(t: ^testing.T) {
	keys := runes_of("abc")
	defer delete(keys)
	for n in ([]uint{2, 3, 4, 8, 9, 10, 26, 27, 28, 80, 81, 82, 243, 244}) {
		depth, total, err := label_layout(n, 3)
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		runes := make([]rune, int(total))
		defer delete(runes)
		for rank in uint(0) ..< n {
			label_encode(runes[int(rank * depth):int((rank + 1) * depth)], keys[:], rank)
		}
		for a in uint(0) ..< n {
			for b in uint(0) ..< n {
				if a == b {
					continue
				}
				ca := runes[int(a * depth):int((a + 1) * depth)]
				cb := runes[int(b * depth):int((b + 1) * depth)]
				same := true
				for i in 0 ..< int(depth) {
					if ca[i] != cb[i] {
						same = false
					}
				}
				if same {
					testing.expectf(t, false, "n=%d duplicate label ranks %d %d", n, a, b)
					return
				}
				// equal widths: a proper prefix is impossible; check the first `depth` runes differ
			}
		}
	}
}

@(test)
test_keys_validation :: proc(t: ^testing.T) {
	_, err := keys_validate("ab", context.allocator)
	testing.expect_value(t, err, Error.None)
	_, err = keys_validate("", context.allocator)
	testing.expect_value(t, err, Error.Bad_Config) // empty
	_, err = keys_validate("a", context.allocator)
	testing.expect_value(t, err, Error.Bad_Config) // single key
	_, err = keys_validate("abca", context.allocator)
	testing.expect_value(t, err, Error.Bad_Config) // duplicate
	_, err = keys_validate("a\xffb", context.allocator)
	testing.expect_value(t, err, Error.Bad_Config) // invalid UTF-8
	_, err = keys_validate("a\xc0\x80", context.allocator)
	testing.expect_value(t, err, Error.Bad_Config) // overlong
	_, err = keys_validate("\xed\xa0\x80b", context.allocator)
	testing.expect_value(t, err, Error.Bad_Config) // surrogate encoding
	n: int
	n, err = keys_validate("あいう", context.allocator)
	testing.expect(t, err == .None && n == 3, "multibyte keys")
	n, err = keys_validate("a�b", context.allocator)
	testing.expect(t, err == .None && n == 3, "literal U+FFFD is a valid key")
	_, err = keys_validate("a�b�", context.allocator)
	testing.expect_value(t, err, Error.Bad_Config) // duplicate U+FFFD

	s: Session
	testing.expect_value(t, session_init(&s, "aba"), Error.Bad_Config)
	testing.expect(t, !s.ready)
	testing.expect_value(t, session_init(&s, "x"), Error.Bad_Config)
	testing.expect_value(t, session_init(&s, "\xff\xfe"), Error.Bad_Config)
	testing.expect_value(t, session_init(&s, DEFAULT_KEYS), Error.None)
	testing.expect_value(t, session_radix(&s), 26)
	session_destroy(&s)
	testing.expect(t, !s.ready)
}

@(test)
test_default_keys_are_valid_and_distinct :: proc(t: ^testing.T) {
	n, err := keys_validate(DEFAULT_KEYS, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, n, 26)
}

// Keys beyond the radix limit: validated everywhere, only the first MAX_KEYS used.
@(test)
test_more_than_max_keys_truncates_to_the_radix_limit :: proc(t: ^testing.T) {
	keys := make([dynamic]rune)
	defer delete(keys)
	for i in 0 ..< 5000 {
		append(&keys, rune(0x4E00 + i))
	}
	text := make([dynamic]u8)
	defer delete(text)
	for r in keys {
		b, w := utf8.encode_rune(r)
		append(&text, ..b[:w])
	}
	s: Session
	testing.expect_value(t, session_init(&s, string(text[:])), Error.None)
	defer session_destroy(&s)
	testing.expect_value(t, session_radix(&s), MAX_KEYS)
	testing.expect_value(t, s.keys[MAX_KEYS - 1], rune(0x4E00 + MAX_KEYS - 1))
	// a duplicate beyond the radix limit is still rejected
	dup := make([dynamic]u8)
	defer delete(dup)
	append(&dup, ..text[:])
	b0, w0 := utf8.encode_rune(keys[0])
	append(&dup, ..b0[:w0])
	dup_session: Session
	testing.expect_value(t, session_init(&dup_session, string(dup[:])), Error.Bad_Config)
}
