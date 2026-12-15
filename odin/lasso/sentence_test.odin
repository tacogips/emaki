#+test
package lasso

import "core:testing"
import "core:unicode/utf8"

// Independent reference: the Rust algorithm over an explicit boundary list
// and a rune array. Written separately from sentence.odin.
ref_expand :: proc(text: string, from, to: uint, a := context.temp_allocator) -> (uint, uint) {
	bounds := make([dynamic]uint, a)
	chars := make([dynamic]rune, a)
	for r, i in text {
		append(&bounds, uint(i))
		append(&chars, r)
	}
	append(&bounds, uint(len(text)))
	index :: proc(b: []uint, offset: uint) -> int {
		best := 0
		for v, i in b {
			if v <= offset {
				best = i
			}
		}
		return best
	}
	f := index(bounds[:], from)
	t := max(index(bounds[:], to), f)
	term :: proc(r: rune) -> bool {
		return r == '.' || r == '!' || r == '?' || r == '。' || r == '！' || r == '？' || r == '\n'
	}
	start := f
	for start > 0 && !term(chars[start - 1]) {
		start -= 1
	}
	end := t
	if f < t {
		end = t - 1
	}
	for end < len(chars) {
		c := chars[end]
		end += 1
		if term(c) {
			break
		}
	}
	return bounds[start], bounds[max(end, t)]
}

@(test)
rust_sentence_cases :: proc(t: ^testing.T) {
	lo, hi := expand_sentence("One. Two.", 0, 4)
	testing.expect_value(t, [2]uint{lo, hi}, [2]uint{0, 4})
	lo, hi = expand_sentence("One. Two.", 6, 7)
	testing.expect_value(t, [2]uint{lo, hi}, [2]uint{4, 9}) // the leading space is kept
	s := "今日は。晴れ！😀?"
	lo, hi = expand_sentence(s, 12, 15)
	testing.expect_value(t, s[lo:hi], "晴れ！")
	testing.expect_value(t, [2]uint{lo, hi}, [2]uint{12, 21})
	lo, hi = expand_sentence(s, 21, 25)
	testing.expect_value(t, s[lo:hi], "😀?")
	testing.expect_value(t, [2]uint{lo, hi}, [2]uint{21, 26})
}

@(test)
edge_inputs :: proc(t: ^testing.T) {
	lo, hi := expand_sentence("", 0, 0)
	testing.expect_value(t, [2]uint{lo, hi}, [2]uint{0, 0})
	lo, hi = expand_sentence("", max(uint), max(uint))
	testing.expect_value(t, [2]uint{lo, hi}, [2]uint{0, 0})
	// EOF without a terminator: the left scan still finds the last sentence.
	lo, hi = expand_sentence("One. Two", 8, 8)
	testing.expect_value(t, [2]uint{lo, hi}, [2]uint{4, 8})
	lo, hi = expand_sentence("One. Two", max(uint), max(uint))
	testing.expect_value(t, [2]uint{lo, hi}, [2]uint{4, 8})
	// An empty position just after punctuation starts the next sentence.
	lo, hi = expand_sentence("One. Two.", 4, 4)
	testing.expect_value(t, [2]uint{lo, hi}, [2]uint{4, 9})
	// An exclusive end just after punctuation stays there.
	lo, hi = expand_sentence("One. Two.", 0, 4)
	testing.expect_value(t, hi, uint(4))
	// Reversed spans collapse at from, never swap.
	lo, hi = expand_sentence("One. Two.", 5, 2)
	testing.expect_value(t, [2]uint{lo, hi}, [2]uint{4, 9})
	// Interior offsets floor to the scalar start.
	lo, hi = expand_sentence("今日は。", 1, 2)
	testing.expect_value(t, [2]uint{lo, hi}, [2]uint{0, 12})
}

@(test)
whitespace_and_separators_are_preserved :: proc(t: ^testing.T) {
	s := "a\r\nb\t c"
	lo, hi := expand_sentence(s, 0, 1)
	testing.expect_value(t, s[lo:hi], "a\r\n")
	lo, hi = expand_sentence(s, 4, 5)
	testing.expect_value(t, s[lo:hi], "b\t c")
	// Full-width space and CR are not trimmed.
	s = "x。　a\r。"
	lo, hi = expand_sentence(s, 4, 5)
	testing.expect_value(t, s[lo:hi], "　a\r。")
	// Combining mark, emoji and embedded NUL: bytes, not graphemes.
	s = "é!\x00z?"
	lo, hi = expand_sentence(s, 0, 1)
	testing.expect_value(t, s[lo:hi], "é!")
	lo, hi = expand_sentence(s, 5, 6)
	testing.expect_value(t, s[lo:hi], "\x00z?")
	// Successive terminators each end a sentence.
	s = "a!!b"
	lo, hi = expand_sentence(s, 1, 2)
	testing.expect_value(t, s[lo:hi], "a!")
	lo, hi = expand_sentence(s, 2, 3)
	testing.expect_value(t, s[lo:hi], "!")
}

@(test)
malformed_utf8_returns_zero_pair :: proc(t: ^testing.T) {
	lo, hi := expand_sentence("ab\xff.cd", 1, 4)
	testing.expect_value(t, [2]uint{lo, hi}, [2]uint{0, 0})
	lo, hi = expand_sentence("\xe4\xbb", 0, 2) // truncated scalar
	testing.expect_value(t, [2]uint{lo, hi}, [2]uint{0, 0})
}

// Every byte pair, in range and beyond, against the independent reference,
// plus the structural invariant on boundaries and enclosure.
@(test)
all_byte_pairs_match_reference :: proc(t: ^testing.T) {
	texts := []string{"", "a", "One. Two.", "今日は。晴れ！😀?", "x\n\ny", "é.é", "😀😀", "..", "。！？"}
	for text in texts {
		n := uint(len(text))
		for from in 0 ..= n + 2 {
			for to in 0 ..= n + 2 {
				lo, hi := expand_sentence(text, from, to)
				rlo, rhi := ref_expand(text, from, to)
				if lo != rlo || hi != rhi {
					testing.expectf(t, false, "text %q from %d to %d: got (%d,%d) want (%d,%d)", text, from, to, lo, hi, rlo, rhi)
					return
				}
				on_boundary := proc(s: string, p: uint) -> bool {
					return p == uint(len(s)) || utf8.rune_start(s[p])
				}
				if !(lo <= hi && hi <= n && on_boundary(text, lo) && on_boundary(text, hi)) {
					testing.expectf(t, false, "text %q from %d to %d: bad bounds (%d,%d)", text, from, to, lo, hi)
					return
				}
				// The floored requested span stays inside the result.
				f := min(from, n)
				for f > 0 && f < n && !utf8.rune_start(text[f]) {
					f -= 1
				}
				if !(lo <= f && f <= hi) {
					testing.expectf(t, false, "text %q from %d: floor %d outside (%d,%d)", text, from, f, lo, hi)
					return
				}
			}
		}
	}
}

@(test)
long_adversarial_scans_are_linear_and_terminate :: proc(t: ^testing.T) {
	n := 1 << 20
	buf := make([]u8, n)
	defer delete(buf)
	for i in 0 ..< n {
		buf[i] = 'a'
	}
	s := string(buf)
	// Every allocator the scan could reach is counted and made to fail on
	// first use: expand_sentence and overlaps must touch neither.
	probe: Fail_State
	probe.fail_at = 1
	alloc, temp := context.allocator, context.temp_allocator
	fa := fail_allocator(&probe)
	context.allocator, context.temp_allocator = fa, fa
	lo, hi := expand_sentence(s, uint(n / 2), uint(n / 2 + 1))
	_ = overlaps([]Point{{0, 0}, {10, 0}, {0, 10}}, Box{1, 1, 2, 2})
	_, _ = expand_sentence("今日は。晴れ！\xff", 3, 3) // malformed input too
	context.allocator, context.temp_allocator = alloc, temp
	testing.expect_value(t, [2]uint{lo, hi}, [2]uint{0, uint(n)})
	// A long run of terminators: every position is its own sentence.
	for i in 0 ..< n {
		buf[i] = '.'
	}
	context.allocator, context.temp_allocator = fa, fa
	lo, hi = expand_sentence(s, uint(n / 2), uint(n / 2))
	context.allocator, context.temp_allocator = alloc, temp
	testing.expect_value(t, probe.count, 0)
	testing.expect_value(t, [2]uint{lo, hi}, [2]uint{uint(n / 2), uint(n / 2 + 1)})
}
