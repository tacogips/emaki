#+test
package hop

// Historical Rust label policy through the production Session. Expectations come
// from an independent literal port of the pinned assign_labels (expand the last
// leaf) and from literal fixtures, never from rust_layout or rust_encode.

import "core:mem"
import "core:strings"
import "core:testing"
import "../document"

// The UTF-8 text of one key. Temp allocated.
key_string :: proc(r: rune) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_rune(&b, r)
	return strings.to_string(b)
}

// The pinned assign_labels, over one-scalar strings. Temp allocated.
ref_expand :: proc(n: int, keys: string) -> [dynamic]string {
	alphabet := runes_of(keys)
	defer delete(alphabet)
	labels := make([dynamic]string, context.temp_allocator)
	if n == 0 || len(alphabet) < 2 {
		return labels
	}
	for r in alphabet {
		append(&labels, key_string(r))
	}
	for len(labels) < n {
		last := pop(&labels)
		for r in alphabet {
			append(&labels, strings.concatenate({last, key_string(r)}, context.temp_allocator))
		}
	}
	resize(&labels, n)
	return labels
}

// n targets: n + 1 words so the head word at byte 0 is excluded. Rank r is byte 2(r+1).
words_text :: proc(words: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< words {
		strings.write_string(&b, "x ")
	}
	return strings.to_string(b)
}

rust_fixture :: proc(t: ^testing.T, f: ^Fixture, targets: int, policy: Label_Policy = .Rust, allocator := context.allocator) -> bool {
	f^ = {}
	if !testing.expect_value(t, session_init(&f.s, DEFAULT_KEYS, allocator, policy), Error.None) {
		return false
	}
	if document.document_init(&f.doc, words_text(targets + 1)) != .None {
		session_destroy(&f.s)
		testing.expect(t, false, "document_init")
		return false
	}
	return true
}

@(test)
test_rust_codes_match_pinned_expansion_over_counts :: proc(t: ^testing.T) {
	counts := make([dynamic]int)
	defer delete(counts)
	for n in 2 ..= 130 {
		append(&counts, n)
	}
	append(&counts, 675, 676, 677, 701, 702, 703, 1000, 4094, 4095, 4096)
	for n in counts {
		f: Fixture
		if !rust_fixture(t, &f, n) {return}
		res, err := session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, res.kind, Result_Kind.Pending)
		want := ref_expand(n, DEFAULT_KEYS)
		testing.expect_value(t, int(session_count(&f.s)), n)
		depth_max := 0
		total := 0
		for i in 0 ..< n {
			code := rune_string(session_code(&f.s, uint(i)))
			if code != want[i] {
				testing.expectf(t, false, "n %d rank %d got %s want %s", n, i, code, want[i])
				break
			}
			depth_max = max(depth_max, len(want[i]))
			total += len(want[i])
			tg, ok := session_target(&f.s, uint(i))
			testing.expect(t, ok)
			testing.expect_value(t, tg.byte, uint(2 * (i + 1)))
		}
		depth, used := session_depth(&f.s)
		testing.expect_value(t, int(depth), depth_max)
		testing.expect_value(t, used, uint(0))
		testing.expect_value(t, len(f.s.runes), total)
		testing.expect_value(t, len(f.s.offsets), n + 1)
		fixture_destroy(&f)
		free_all(context.temp_allocator)
	}
}

@(test)
test_rust_prefix_free_and_unique_for_small_counts :: proc(t: ^testing.T) {
	for n in 2 ..= 80 {
		f: Fixture
		if !rust_fixture(t, &f, n) {return}
		_, err := session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
		testing.expect_value(t, err, Error.None)
		for i in 0 ..< n {
			for j in 0 ..< n {
				if i == j {continue}
				a := session_code(&f.s, uint(i))
				b := session_code(&f.s, uint(j))
				prefix := len(a) <= len(b)
				if prefix {
					for x in 0 ..< len(a) {
						if a[x] != b[x] {
							prefix = false
							break
						}
					}
				}
				if prefix {
					testing.expectf(t, false, "n %d: %d is a prefix of %d", n, i, j)
				}
			}
		}
		fixture_destroy(&f)
		free_all(context.temp_allocator)
	}
}

@(test)
test_rust_twenty_seven_targets_jump_and_narrow :: proc(t: ^testing.T) {
	// Literal fixture. j is the last key. At 27 the last two labels are ja and js.
	f: Fixture
	if !rust_fixture(t, &f, 27) {return}
	defer fixture_destroy(&f)
	_, err := session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, rune_string(session_code(&f.s, 0)), "a")
	testing.expect_value(t, rune_string(session_code(&f.s, 24)), "f")
	testing.expect_value(t, rune_string(session_code(&f.s, 25)), "ja")
	testing.expect_value(t, rune_string(session_code(&f.s, 26)), "js")
	free_all(context.temp_allocator)

	// a jumps at once to scalar 2, the first target
	res, ferr := session_feed(&f.s, &f.doc, 'a', 1)
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, res.kind, Result_Kind.Jump)
	testing.expect_value(t, res.byte, uint(2))
	testing.expect_value(t, session_phase(&f.s), Phase.Idle)

	// j narrows to the two long labels, with their suffixes a and s at 52 and 54
	_, err = session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	testing.expect_value(t, err, Error.None)
	res, ferr = session_feed(&f.s, &f.doc, 'j', 1)
	testing.expect_value(t, res.kind, Result_Kind.Pending)
	depth, used := session_depth(&f.s)
	testing.expect_value(t, depth, uint(2))
	testing.expect_value(t, used, uint(1))
	testing.expect_value(t, session_count(&f.s), uint(2))
	testing.expect_value(t, rune_string(session_suffix(&f.s, 0)), "a")
	testing.expect_value(t, rune_string(session_suffix(&f.s, 1)), "s")
	testing.expect_value(t, rune_string(session_code(&f.s, 0)), "ja")
	tg0, _ := session_target(&f.s, 0)
	tg1, _ := session_target(&f.s, 1)
	testing.expect_value(t, tg0.byte, uint(52))
	testing.expect_value(t, tg1.byte, uint(54))
	free_all(context.temp_allocator)
	res, ferr = session_feed(&f.s, &f.doc, 's', 1)
	testing.expect_value(t, res.kind, Result_Kind.Jump)
	testing.expect_value(t, res.byte, uint(54))

	_, err = session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	_, _ = session_feed(&f.s, &f.doc, 'j', 1)
	res, ferr = session_feed(&f.s, &f.doc, 'a', 1)
	testing.expect_value(t, res.kind, Result_Kind.Jump)
	testing.expect_value(t, res.byte, uint(52))

	// jd misses, and so does an unknown first key
	_, err = session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	_, _ = session_feed(&f.s, &f.doc, 'j', 1)
	res, ferr = session_feed(&f.s, &f.doc, 'd', 1)
	testing.expect_value(t, res.kind, Result_Kind.Cancel)
	testing.expect_value(t, res.reason, Cancel_Reason.Miss)
	testing.expect_value(t, session_phase(&f.s), Phase.Idle)
	testing.expect_value(t, session_count(&f.s), uint(0))
	testing.expect_value(t, len(f.s.runes), 0)
	testing.expect_value(t, len(f.s.offsets), 0)
	_, err = session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	res, ferr = session_feed(&f.s, &f.doc, '!', 1)
	testing.expect_value(t, res.reason, Cancel_Reason.Miss)
}

@(test)
test_rust_boundary_codes_at_26_27_51_52 :: proc(t: ^testing.T) {
	Case :: struct {
		n:    int,
		last: string,
	}
	cases := []Case{{26, "j"}, {27, "js"}, {51, "jj"}, {52, "jjs"}}
	for c in cases {
		f: Fixture
		if !rust_fixture(t, &f, c.n) {return}
		_, err := session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, rune_string(session_code(&f.s, uint(c.n - 1))), c.last)
		fixture_destroy(&f)
		free_all(context.temp_allocator)
	}
}

@(test)
test_rust_fifty_two_targets_traverse_leading_last_keys :: proc(t: ^testing.T) {
	f: Fixture
	if !rust_fixture(t, &f, 52) {return}
	defer fixture_destroy(&f)
	_, err := session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	testing.expect_value(t, err, Error.None)
	res, _ := session_feed(&f.s, &f.doc, 'j', 1)
	testing.expect_value(t, res.kind, Result_Kind.Pending)
	depth, used := session_depth(&f.s)
	testing.expect_value(t, depth, uint(3))
	testing.expect_value(t, used, uint(1))
	testing.expect_value(t, session_count(&f.s), uint(27))
	// live ranks [25, 52). Rank 25 is ja, so its suffix is a.
	testing.expect_value(t, rune_string(session_suffix(&f.s, 0)), "a")
	res, _ = session_feed(&f.s, &f.doc, 'j', 1)
	testing.expect_value(t, res.kind, Result_Kind.Pending)
	depth, used = session_depth(&f.s)
	testing.expect_value(t, used, uint(2))
	testing.expect_value(t, session_count(&f.s), uint(2))
	testing.expect_value(t, rune_string(session_suffix(&f.s, 0)), "a")
	testing.expect_value(t, rune_string(session_suffix(&f.s, 1)), "s")
	testing.expect_value(t, rune_string(session_code(&f.s, 1)), "jjs")
	res, _ = session_feed(&f.s, &f.doc, 's', 1)
	testing.expect_value(t, res.kind, Result_Kind.Jump)
	testing.expect_value(t, res.byte, uint(2 * 52))
}

@(test)
test_rust_every_sampled_rank_jumps_by_its_full_code :: proc(t: ^testing.T) {
	for n in ([]int{2, 26, 27, 52, 700, 4095, 4096}) {
		f: Fixture
		if !rust_fixture(t, &f, n) {return}
		want := ref_expand(n, DEFAULT_KEYS)
		step := 1 if n <= 60 else 37
		ranks := make([dynamic]int, context.temp_allocator)
		for r := 0; r < n; r += step {
			append(&ranks, r)
		}
		append(&ranks, n - 1, n - 2 if n > 2 else 0)
		for r in ranks {
			_, err := session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
			testing.expect_value(t, err, Error.None)
			code := runes_of(want[r])
			res: Result
			for x in 0 ..< len(code) {
				res, err = session_feed(&f.s, &f.doc, code[x], 1)
				testing.expect_value(t, err, Error.None)
				if x + 1 < len(code) {
					if !testing.expectf(t, res.kind == .Pending, "n %d rank %d premature %v at %d", n, r, res.kind, x) {
						break
					}
					testing.expect(t, session_count(&f.s) > 0)
					for i in 0 ..< session_count(&f.s) {
						testing.expect(t, len(session_suffix(&f.s, i)) > 0, "nonempty live suffix")
					}
				}
			}
			delete(code)
			testing.expect_value(t, res.kind, Result_Kind.Jump)
			testing.expect_value(t, res.byte, uint(2 * (r + 1)))
			testing.expect_value(t, session_phase(&f.s), Phase.Idle)
		}
		fixture_destroy(&f)
		free_all(context.temp_allocator)
	}
}

@(test)
test_rust_deepest_labels_exceed_bounded_depth_and_narrow_exactly :: proc(t: ^testing.T) {
	f: Fixture
	if !rust_fixture(t, &f, 4096) {return}
	defer fixture_destroy(&f)
	_, err := session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	testing.expect_value(t, err, Error.None)
	want := ref_expand(4096, DEFAULT_KEYS)
	depth, _ := session_depth(&f.s)
	testing.expect_value(t, depth, uint(164))
	testing.expect(t, depth > MAX_DEPTH)
	// independent total, b D (D - 1) / 2 + (n - L) D with b 25, D 164, L 4075
	testing.expect_value(t, len(f.s.runes), 25 * 164 * 163 / 2 + 21 * 164)
	for u in 0 ..< 163 {
		res, ferr := session_feed(&f.s, &f.doc, 'j', 1)
		testing.expect_value(t, ferr, Error.None)
		testing.expect_value(t, res.kind, Result_Kind.Pending)
		_, used := session_depth(&f.s)
		testing.expect_value(t, int(used), u + 1)
		if (u + 1) % 40 == 0 || u + 1 == 163 {
			live := 4096 - 25 * (u + 1)
			testing.expect_value(t, int(session_count(&f.s)), live)
			for i in 0 ..< live {
				rank := 25 * (u + 1) + i
				suffix := rune_string(session_suffix(&f.s, uint(i)))
				if suffix != want[rank][u + 1:] {
					testing.expectf(t, false, "u %d live %d suffix mismatch", u + 1, i)
					break
				}
				code := rune_string(session_code(&f.s, uint(i)))
				if code != want[rank] {
					testing.expectf(t, false, "u %d live %d code mismatch", u + 1, i)
					break
				}
			}
		}
	}
	// at the last depth z is a digit whose rank 4100 does not exist
	res, _ := session_feed(&f.s, &f.doc, 'j', 1)
	testing.expect_value(t, res.kind, Result_Kind.Cancel)
	testing.expect_value(t, res.reason, Cancel_Reason.Miss)

	// last code is 163 j and then v (index 20)
	_, err = session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	for _ in 0 ..< 163 {
		_, _ = session_feed(&f.s, &f.doc, 'j', 1)
	}
	res, _ = session_feed(&f.s, &f.doc, 'v', 1)
	testing.expect_value(t, res.kind, Result_Kind.Jump)
	testing.expect_value(t, res.byte, uint(2 * 4096))
}

@(test)
test_rust_feed_is_allocation_free_and_failures_publish_nothing :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	f: Fixture
	if !rust_fixture(t, &f, 300, .Rust, mem.tracking_allocator(&track)) {return}
	defer fixture_destroy(&f)
	_, err := session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	testing.expect_value(t, err, Error.None)
	before := track.total_allocation_count
	res, _ := session_feed(&f.s, &f.doc, 'j', 1)
	testing.expect_value(t, res.kind, Result_Kind.Pending)
	res, _ = session_feed(&f.s, &f.doc, 'j', 1)
	testing.expect_value(t, track.total_allocation_count, before)
	session_cancel(&f.s)
	// a restart reuses capacity
	before = track.total_allocation_count
	_, err = session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, track.total_allocation_count, before)
}

@(test)
test_rust_allocation_failure_sweep :: proc(t: ^testing.T) {
	fixed := Fixture{}
	if !rust_fixture(t, &fixed, 60) {return}
	defer fixture_destroy(&fixed)
	failed_at_least_once := false
	for budget in 0 ..< 12 {
		fl := Failing {
			inner     = context.allocator,
			countdown = -1,
		}
		s: Session
		if !testing.expect_value(t, session_init(&s, DEFAULT_KEYS, failing_allocator(&fl), .Rust), Error.None) {return}
		fl.countdown = budget
		res, err := session_start(&s, &fixed.doc, .Word, default_scan(0), 1)
		if err == .None {
			testing.expect_value(t, res.kind, Result_Kind.Pending)
			testing.expect_value(t, session_count(&s), uint(60))
		} else {
			failed_at_least_once = true
			testing.expect_value(t, err, Error.Allocation)
			testing.expect_value(t, session_phase(&s), Phase.Idle)
			testing.expect_value(t, session_count(&s), uint(0))
			testing.expect_value(t, len(s.runes), 0)
			testing.expect_value(t, len(s.offsets), 0)
		}
		fl.countdown = -1
		res, err = session_start(&s, &fixed.doc, .Word, default_scan(0), 1)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, session_count(&s), uint(60))
		session_destroy(&s)
	}
	testing.expect(t, failed_at_least_once, "the sweep must reach a failure")
}

@(test)
test_rust_policy_validation_and_bounded_default_unchanged :: proc(t: ^testing.T) {
	s: Session
	// Rust accepts any valid alphabet of two or more scalars
	for keys in ([]string{"abc", "zyxwvutsrqponmlkjihgfedcba"}) {
		testing.expect_value(t, session_init(&s, keys, context.allocator, .Rust), Error.None)
		testing.expect_value(t, s.policy, Label_Policy.Rust)
		session_destroy(&s)
	}
	testing.expect_value(t, session_init(&s, "aa", context.allocator, .Bounded), Error.Bad_Config)
	// an invalid alphabet fails the same way under both policies
	testing.expect_value(t, session_init(&s, "a", context.allocator, .Rust), Error.Bad_Config)
	testing.expect_value(t, session_init(&s, "", context.allocator, .Rust), Error.Bad_Config)
	testing.expect_value(t, session_init(&s, "aa", context.allocator, .Rust), Error.Bad_Config)
	testing.expect_value(t, session_init(&s, "\xffa", context.allocator, .Rust), Error.Bad_Config)
	testing.expect(t, !s.ready)
	testing.expect_value(t, session_init(nil, DEFAULT_KEYS, context.allocator, .Rust), Error.Bad_Input)

	// the default policy is still the fixed-depth one
	f: Fixture
	if !rust_fixture(t, &f, 27, .Bounded) {return}
	defer fixture_destroy(&f)
	_, err := session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, rune_string(session_code(&f.s, 0)), "aa")
	// plain base-26 digits of rank 26 are keys[1] then keys[0]
	testing.expect_value(t, rune_string(session_code(&f.s, 26)), "sa")
	res, _ := session_feed(&f.s, &f.doc, 'a', 1)
	testing.expect_value(t, res.kind, Result_Kind.Pending)
	_, used := session_depth(&f.s)
	testing.expect_value(t, used, uint(1))
}

@(test)
test_rust_fixed_depth_alphabet_independent_of_policy_layout_examples :: proc(t: ^testing.T) {
	// Pure layout arithmetic for small and default radices.
	// With abc and four targets the labels are a, b, ca, cb.
	keys := []rune{'a', 'b', 'c'}
	depth, lead, total, err := rust_layout(4, 3)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, depth, uint(2))
	testing.expect_value(t, lead, uint(2))
	testing.expect_value(t, total, uint(6))
	want := []string{"a", "b", "ca", "cb"}
	for r in 0 ..< 4 {
		w := rust_code_len(uint(r), depth, lead, 2)
		out := make([]rune, int(w), context.temp_allocator)
		rust_encode(out, keys, uint(r), lead)
		testing.expect_value(t, rune_string(out), want[r])
	}
	free_all(context.temp_allocator)
	// Binary radix needs depth 4095 and quadratic storage, so it is only a bound check.
	d2, _, t2, e2 := rust_layout(4096, 2)
	testing.expect_value(t, e2, Error.None)
	testing.expect_value(t, d2, uint(4095))
	testing.expect_value(t, t2, uint(4095 * 4094 / 2 + 2 * 4095))
	// Default alphabet, independent arithmetic
	dd, ll, tt, ee := rust_layout(4096, 26)
	testing.expect_value(t, ee, Error.None)
	testing.expect_value(t, dd, uint(164))
	testing.expect_value(t, ll, uint(4075))
	testing.expect_value(t, tt, uint(337594))
	// out of range
	_, _, _, e3 := rust_layout(4097, 26)
	testing.expect_value(t, e3, Error.Overflow)
	_, _, _, e4 := rust_layout(10, 1)
	testing.expect_value(t, e4, Error.Overflow)
	_, _, z, e5 := rust_layout(0, 26)
	testing.expect_value(t, e5, Error.None)
	testing.expect_value(t, z, uint(0))
}

@(test)
test_rust_char_start_singleton_empty_stale_restart :: proc(t: ^testing.T) {
	f: Fixture
	if !rust_fixture(t, &f, 40) {return}
	defer fixture_destroy(&f)
	// Char start forwards the policy after its query
	res, err := session_start(&f.s, &f.doc, .Char, default_scan(0), 1)
	testing.expect_value(t, res.kind, Result_Kind.Pending)
	testing.expect_value(t, session_phase(&f.s), Phase.Await_Query)
	res, err = session_feed(&f.s, &f.doc, 'x', 1)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, session_phase(&f.s), Phase.Choosing)
	testing.expect_value(t, session_count(&f.s), uint(40))
	// 40 targets: 25 single keys, then the last key (j) leads each pair
	testing.expect_value(t, rune_string(session_code(&f.s, 24)), "f")
	testing.expect_value(t, rune_string(session_code(&f.s, 25)), "ja")
	testing.expect_value(t, rune_string(session_code(&f.s, 26)), "js")
	// replacement start
	res, err = session_feed(&f.s, &f.doc, 'j', 1)
	_, used := session_depth(&f.s)
	testing.expect_value(t, used, uint(1))
	_, err = session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	_, used = session_depth(&f.s)
	testing.expect_value(t, used, uint(0))
	testing.expect_value(t, session_count(&f.s), uint(40))
	// stale generation and invalid scalar clean up
	res, err = session_feed(&f.s, &f.doc, 'j', 2)
	testing.expect_value(t, res.reason, Cancel_Reason.Stale)
	testing.expect_value(t, len(f.s.runes), 0)
	_, err = session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	res, err = session_feed(&f.s, &f.doc, rune(0xD800), 1)
	testing.expect_value(t, res.reason, Cancel_Reason.Invalid_Input)
	res, err = session_feed(&f.s, &f.doc, 'a', 1)
	testing.expect_value(t, res.reason, Cancel_Reason.Idle)
	// zero and one target
	doc2: document.Document
	testing.expect_value(t, document.document_init(&doc2, "x x"), document.Error.None)
	defer document.document_destroy(&doc2)
	res, err = session_start(&f.s, &doc2, .Word, default_scan(0), 1)
	testing.expect_value(t, res.kind, Result_Kind.Jump)
	testing.expect_value(t, res.byte, uint(2))
	res, err = session_start(&f.s, &doc2, .Line, default_scan(0), 1)
	testing.expect_value(t, res.reason, Cancel_Reason.Empty)
	testing.expect_value(t, len(f.s.offsets), 0)
}

// Binds a custom Rust alphabet to a document with n targets.
custom_fixture :: proc(t: ^testing.T, f: ^Fixture, keys: string, n: int) -> bool {
	f^ = {}
	if !testing.expect_value(t, session_init(&f.s, keys, context.allocator, .Rust), Error.None) {
		return false
	}
	if document.document_init(&f.doc, words_text(n + 1)) != .None {
		session_destroy(&f.s)
		testing.expect(t, false, "document_init")
		return false
	}
	return true
}

// Every label of a custom alphabet against the pinned expansion, then each rank is
// typed key by key through the production reducer.
check_custom_alphabet :: proc(t: ^testing.T, keys: string, n: int) {
	f: Fixture
	if !custom_fixture(t, &f, keys, n) {return}
	defer fixture_destroy(&f)
	defer free_all(context.temp_allocator)
	want := ref_expand(n, keys)
	_, err := session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	testing.expect_value(t, err, Error.None)
	if !testing.expect_value(t, int(session_count(&f.s)), n) {return}
	for i in 0 ..< n {
		code := rune_string(session_code(&f.s, uint(i)))
		testing.expectf(t, code == want[i], "%s n %d rank %d got %s want %s", keys, n, i, code, want[i])
		for j in 0 ..< n {
			testing.expectf(t, i == j || !strings.has_prefix(want[j], code), "%s n %d: %d is a prefix of %d", keys, n, i, j)
		}
	}
	for r in 0 ..< n {
		_, err = session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
		testing.expect_value(t, err, Error.None)
		code := runes_of(want[r])
		defer delete(code)
		for key, x in code {
			res, ferr := session_feed(&f.s, &f.doc, key, 1)
			testing.expect_value(t, ferr, Error.None)
			if x + 1 == len(code) {
				testing.expect_value(t, res.kind, Result_Kind.Jump)
				testing.expect_value(t, res.byte, uint(2 * (r + 1)))
				continue
			}
			testing.expect_value(t, res.kind, Result_Kind.Pending)
			typed := strings.builder_make(context.temp_allocator)
			for pressed in code[:x + 1] {
				strings.write_rune(&typed, pressed)
			}
			prefix := strings.to_string(typed)
			live := 0
			for label in want {
				if !strings.has_prefix(label, prefix) {continue}
				testing.expect_value(t, rune_string(session_suffix(&f.s, uint(live))), label[len(prefix):])
				live += 1
			}
			testing.expect_value(t, int(session_count(&f.s)), live)
		}
	}
	_, err = session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	res, _ := session_feed(&f.s, &f.doc, '!', 1)
	testing.expect_value(t, res.kind, Result_Kind.Cancel)
	testing.expect_value(t, res.reason, Cancel_Reason.Miss)
	testing.expect_value(t, len(f.s.runes), 0)
}

@(test)
test_rust_custom_abc_alphabet :: proc(t: ^testing.T) {
	// Literal fixture from the pinned rule. Four targets are a, b, ca, cb.
	f: Fixture
	if !custom_fixture(t, &f, "abc", 4) {return}
	defer fixture_destroy(&f)
	_, err := session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	testing.expect_value(t, err, Error.None)
	for want, i in ([]string{"a", "b", "ca", "cb"}) {
		testing.expect_value(t, rune_string(session_code(&f.s, uint(i))), want)
	}
	res, _ := session_feed(&f.s, &f.doc, 'c', 1)
	testing.expect_value(t, res.kind, Result_Kind.Pending)
	testing.expect_value(t, rune_string(session_suffix(&f.s, 0)), "a")
	testing.expect_value(t, rune_string(session_suffix(&f.s, 1)), "b")
	res, _ = session_feed(&f.s, &f.doc, 'c', 1)
	testing.expect_value(t, res.reason, Cancel_Reason.Miss)
	free_all(context.temp_allocator)
	for n in 2 ..= 20 {
		check_custom_alphabet(t, "abc", n)
	}
}

@(test)
test_rust_custom_binary_alphabet :: proc(t: ^testing.T) {
	for n in 2 ..= 20 {
		check_custom_alphabet(t, "ab", n)
	}
}

@(test)
test_rust_custom_unicode_alphabets :: proc(t: ^testing.T) {
	for keys in ([]string{"あいう", "αβ", "a漢😀"}) {
		for n in ([]int{2, 3, 4, 9, 17}) {
			check_custom_alphabet(t, keys, n)
		}
	}
}
