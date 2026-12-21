#+test
package hop

// The hop family of crates/emaki-core/tests/lean_oracle/hop_decor.rs. The Rust test replays 240
// seeded cases over the text "漢 word word ..." with 3 to 37 words, cursor at zero. Each case
// types no key, the first key of one label, the whole label, or the miss key "!". This test
// replays the same xorshift seed and the same case selection. Expectations are computed here
// without the production label code. Targets are the scalar offsets 2 + 5 * rank of the words
// after the cursor word. Labels follow the Odin scheme of fixed width codes over DEFAULT_KEYS
// in rank order. That scheme differs from Rust `assign_labels` once more than 26 targets exist,
// see tests/core_oracle/README.md. This bounded test therefore does not assert the Rust labels
// for those counts. The Rust label policy is asserted exactly by the second test of this file
// and by the pinned Rust session rows of tests/hop_oracle.

import "core:strings"
import "core:testing"
import "../document"

@(private = "file")
scalar_of :: proc(text: string, byte_off: uint) -> uint {
	n := uint(0)
	for _, i in text {
		if uint(i) >= byte_off {
			break
		}
		n += 1
	}
	return n
}

@(test)
test_lean_family_seeded_240_japanese_prefix :: proc(t: ^testing.T) {
	alphabet := [dynamic]rune{}
	defer delete(alphabet)
	for r in DEFAULT_KEYS {
		append(&alphabet, r)
	}
	k := uint(len(alphabet))
	testing.expect_value(t, k, uint(26))

	seed: u64 = 0x0123_4567_89ab_cdef
	saw_pending, saw_narrow, saw_jump, saw_miss, saw_two_deep := 0, 0, 0, 0, 0
	for i in 0 ..< 240 {
		seed ~= seed << 13
		seed ~= seed >> 7
		seed ~= seed << 17
		words := 3 + int(seed % 35)
		sb: strings.Builder
		strings.builder_init(&sb)
		defer strings.builder_destroy(&sb)
		strings.write_string(&sb, "漢")
		for _ in 0 ..< words {
			strings.write_string(&sb, " word")
		}
		text := strings.to_string(sb)

		doc: document.Document
		if !testing.expect_value(t, document.document_init(&doc, text), document.Error.None) {
			return
		}
		defer document.document_destroy(&doc)

		s: Session
		if !testing.expect_value(t, session_init(&s, DEFAULT_KEYS), Error.None) {
			return
		}
		defer session_destroy(&s)

		res, err := session_start(&s, &doc, .Word, default_scan(0), 1)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, res.kind, Result_Kind.Pending)
		n := uint(words)
		testing.expect_value(t, session_count(&s), n)
		depth := uint(1) if n <= k else uint(2)
		d, used := session_depth(&s)
		testing.expect_value(t, d, depth)
		testing.expect_value(t, used, uint(0))

		// Independent expected label and position of every rank.
		expect_code :: proc(rank, k, depth: uint, a: []rune) -> [2]rune {
			if depth == 1 {
				return {a[rank], 0}
			}
			return {a[rank / k], a[rank % k]}
		}
		for rank in 0 ..< n {
			tg, ok := session_target(&s, rank)
			testing.expect(t, ok, "target present")
			testing.expect_value(t, scalar_of(text, tg.byte), 2 + 5 * rank)
			code := session_code(&s, rank)
			want := expect_code(rank, k, depth, alphabet[:])
			testing.expect_value(t, uint(len(code)), depth)
			testing.expect_value(t, code[0], want[0])
			if depth == 2 {
				testing.expect_value(t, code[1], want[1])
				saw_two_deep += 1
			}
		}

		pick := uint((seed >> 8) % u64(n))
		want := expect_code(pick, k, depth, alphabet[:])
		tgt, _ := session_target(&s, pick)

		switch i % 4 {
		case 0:
			saw_pending += 1
			// No key typed, the session still offers every label.
			testing.expect_value(t, session_count(&s), n)
		case 1:
			r1, e1 := session_feed(&s, &doc, want[0], 1)
			testing.expect_value(t, e1, Error.None)
			if depth == 1 {
				testing.expect_value(t, r1.kind, Result_Kind.Jump)
				testing.expect_value(t, r1.byte, tgt.byte)
				saw_jump += 1
			} else {
				testing.expect_value(t, r1.kind, Result_Kind.Pending)
				lo := (pick / k) * k
				hi := min(n, lo + k)
				testing.expect_value(t, session_count(&s), hi - lo)
				for j in 0 ..< hi - lo {
					suf := session_suffix(&s, j)
					testing.expect_value(t, len(suf), 1)
					testing.expect_value(t, suf[0], alphabet[(lo + j) % k])
				}
				saw_narrow += 1
			}
		case 2:
			r1, _ := session_feed(&s, &doc, want[0], 1)
			final := r1
			if depth == 2 {
				testing.expect_value(t, r1.kind, Result_Kind.Pending)
				final, _ = session_feed(&s, &doc, want[1], 1)
			}
			testing.expect_value(t, final.kind, Result_Kind.Jump)
			testing.expect_value(t, final.byte, tgt.byte)
			testing.expect_value(t, session_active(&s), false)
			saw_jump += 1
		case:
			r1, _ := session_feed(&s, &doc, '!', 1)
			testing.expect_value(t, r1.kind, Result_Kind.Cancel)
			testing.expect_value(t, r1.reason, Cancel_Reason.Miss)
			testing.expect_value(t, session_active(&s), false)
			saw_miss += 1
		}
	}
	testing.expect_value(t, saw_pending, 60)
	testing.expect_value(t, saw_narrow + saw_jump, 120)
	testing.expect_value(t, saw_miss, 60)
	testing.expect(t, saw_two_deep > 0, "some seeded case exceeds the 26 key alphabet")
}

// The same 240 seeded cases through the Rust label policy. Expected labels and the
// narrowed sets come from the independent port of the pinned assign_labels and
// feed_char (ref_expand and string filtering), not from production label code.
// Above 26 targets this differs from the fixed width test above on purpose.
@(test)
test_lean_family_seeded_240_japanese_prefix_rust_labels :: proc(t: ^testing.T) {
	seed: u64 = 0x0123_4567_89ab_cdef
	saw_long, saw_long_jump, saw_short_prefix, saw_narrow, saw_miss, saw_pending := 0, 0, 0, 0, 0, 0
	for i in 0 ..< 240 {
		seed ~= seed << 13
		seed ~= seed >> 7
		seed ~= seed << 17
		words := 3 + int(seed % 35)
		sb: strings.Builder
		strings.builder_init(&sb)
		defer strings.builder_destroy(&sb)
		strings.write_string(&sb, "漢")
		for _ in 0 ..< words {
			strings.write_string(&sb, " word")
		}
		text := strings.to_string(sb)
		doc: document.Document
		if !testing.expect_value(t, document.document_init(&doc, text), document.Error.None) {
			return
		}
		defer document.document_destroy(&doc)
		s: Session
		if !testing.expect_value(t, session_init(&s, DEFAULT_KEYS, context.allocator, .Rust), Error.None) {
			return
		}
		defer session_destroy(&s)

		res, err := session_start(&s, &doc, .Word, default_scan(0), 1)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, res.kind, Result_Kind.Pending)
		n := uint(words)
		testing.expect_value(t, session_count(&s), n)
		want := ref_expand(words, DEFAULT_KEYS)
		for rank in 0 ..< n {
			tg, ok := session_target(&s, rank)
			testing.expect(t, ok, "target present")
			testing.expect_value(t, scalar_of(text, tg.byte), 2 + 5 * rank)
			testing.expect_value(t, tg.byte, 4 + 5 * rank)
			testing.expect_value(t, rune_string(session_code(&s, rank)), want[rank])
		}
		pick := int((seed >> 8) % u64(n))
		label := want[pick]
		switch i % 4 {
		case 0:
			saw_pending += 1
			testing.expect_value(t, session_count(&s), n)
		case 1:
			r1, e1 := session_feed(&s, &doc, rune(label[0]), 1)
			testing.expect_value(t, e1, Error.None)
			if len(label) == 1 {
				// the short prefix case: a one key label jumps at once
				testing.expect_value(t, r1.kind, Result_Kind.Jump)
				testing.expect_value(t, r1.byte, uint(4 + 5 * pick))
				saw_short_prefix += 1
			} else {
				testing.expect_value(t, r1.kind, Result_Kind.Pending)
				live := make([dynamic]int, context.temp_allocator)
				for l, r in want {
					if l[0] == label[0] {
						append(&live, r)
					}
				}
				testing.expect_value(t, int(session_count(&s)), len(live))
				for r, j in live {
					testing.expect_value(t, rune_string(session_suffix(&s, uint(j))), want[r][1:])
					tg, _ := session_target(&s, uint(j))
					testing.expect_value(t, tg.byte, uint(4 + 5 * r))
				}
				saw_narrow += 1
			}
		case 2:
			final: Result
			for ch in label {
				final, _ = session_feed(&s, &doc, ch, 1)
			}
			testing.expect_value(t, final.kind, Result_Kind.Jump)
			testing.expect_value(t, final.byte, uint(4 + 5 * pick))
			testing.expect_value(t, session_active(&s), false)
			if words > 26 {
				saw_long += 1
				if len(label) > 1 {
					saw_long_jump += 1
				}
			}
		case:
			r1, _ := session_feed(&s, &doc, '!', 1)
			testing.expect_value(t, r1.kind, Result_Kind.Cancel)
			testing.expect_value(t, r1.reason, Cancel_Reason.Miss)
			testing.expect_value(t, session_active(&s), false)
			saw_miss += 1
		}
		free_all(context.temp_allocator)
	}
	testing.expect_value(t, saw_pending, 60)
	testing.expect_value(t, saw_miss, 60)
	testing.expect_value(t, saw_narrow + saw_short_prefix, 60)
	testing.expect(t, saw_narrow > 0 && saw_short_prefix > 0, "both prefix outcomes occur")
	testing.expect(t, saw_long > 0 && saw_long_jump > 0, "some seed jumps a multi key label above 26 targets")
}
