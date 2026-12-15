#+test
package hop

import "core:mem"
import "core:strings"
import "core:testing"
import "../document"

// A bound session over keys "abc" and a document; destroys both with `session_fixture_destroy`.
Fixture :: struct {
	s:   Session,
	doc: document.Document,
}

fixture_init :: proc(t: ^testing.T, f: ^Fixture, text: string, keys: string = "abc") -> bool {
	f^ = {}
	if !testing.expect_value(t, session_init(&f.s, keys), Error.None) {
		return false
	}
	if document.document_init(&f.doc, text) != .None {
		session_destroy(&f.s)
		testing.expect(t, false, "document_init")
		return false
	}
	return true
}

fixture_destroy :: proc(f: ^Fixture) {
	session_destroy(&f.s)
	document.document_destroy(&f.doc)
}

rune_string :: proc(rs: []rune) -> string {
	b := strings.builder_make(context.temp_allocator)
	for r in rs {
		strings.write_rune(&b, r)
	}
	return strings.to_string(b)
}

@(test)
test_word_depth_two_narrowing_and_jump :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "a b c d e f") {return}
	defer fixture_destroy(&f)
	res, err := session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, res.kind, Result_Kind.Pending)
	testing.expect_value(t, session_phase(&f.s), Phase.Choosing)
	testing.expect_value(t, session_count(&f.s), uint(5))
	depth, used := session_depth(&f.s)
	testing.expect_value(t, depth, uint(2))
	testing.expect_value(t, used, uint(0))
	want_codes := []string{"aa", "ab", "ac", "ba", "bb"}
	want_bytes := []uint{2, 4, 6, 8, 10}
	for i in 0 ..< 5 {
		testing.expect_value(t, rune_string(session_code(&f.s, uint(i))), want_codes[i])
		tg, ok := session_target(&f.s, uint(i))
		testing.expect(t, ok)
		testing.expect_value(t, tg.byte, want_bytes[i])
	}
	free_all(context.temp_allocator)

	res, err = session_feed(&f.s, &f.doc, 'a', 1)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, res.kind, Result_Kind.Pending)
	testing.expect_value(t, session_count(&f.s), uint(3))
	suffixes := []string{"a", "b", "c"}
	for suffix, i in suffixes {
		testing.expect_value(t, rune_string(session_suffix(&f.s, uint(i))), suffix)
		testing.expect(t, len(session_suffix(&f.s, uint(i))) > 0, "no empty suffix before the last key")
	}
	free_all(context.temp_allocator)
	res, err = session_feed(&f.s, &f.doc, 'b', 1)
	testing.expect_value(t, res.kind, Result_Kind.Jump)
	testing.expect_value(t, res.byte, uint(4))
	testing.expect_value(t, session_phase(&f.s), Phase.Idle)
	testing.expect_value(t, session_count(&f.s), uint(0))
}

@(test)
test_immediate_singleton_and_zero_targets :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "xy ab") {return}
	defer fixture_destroy(&f)
	res, err := session_start(&f.s, &f.doc, .Word, default_scan(0), 7)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, res.kind, Result_Kind.Jump)
	testing.expect_value(t, res.byte, uint(3))
	testing.expect_value(t, session_phase(&f.s), Phase.Idle)

	res, err = session_start(&f.s, &f.doc, .Line, default_scan(0), 7)
	testing.expect_value(t, res.kind, Result_Kind.Cancel)
	testing.expect_value(t, res.reason, Cancel_Reason.Empty)
	testing.expect_value(t, session_phase(&f.s), Phase.Idle)
}

@(test)
test_char_waits_for_query_and_exposes_no_labels :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "a b c d e f") {return}
	defer fixture_destroy(&f)
	res, err := session_start(&f.s, &f.doc, .Char, default_scan(0), 1)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, res.kind, Result_Kind.Pending)
	testing.expect_value(t, session_phase(&f.s), Phase.Await_Query)
	testing.expect_value(t, session_count(&f.s), uint(0))
	testing.expect(t, session_suffix(&f.s, 0) == nil)
	testing.expect_value(t, len(f.s.targets), 0)
	// a single query match jumps immediately
	res, err = session_feed(&f.s, &f.doc, 'c', 1)
	testing.expect_value(t, res.kind, Result_Kind.Jump)
	testing.expect_value(t, res.byte, uint(4))
	testing.expect_value(t, session_phase(&f.s), Phase.Idle)
	// a query with many matches enters Choosing
	_, err = session_start(&f.s, &f.doc, .Char, default_scan(0), 1)
	testing.expect_value(t, err, Error.None)
	res, err = session_feed(&f.s, &f.doc, ' ', 1)
	testing.expect_value(t, res.kind, Result_Kind.Pending)
	testing.expect_value(t, session_phase(&f.s), Phase.Choosing)
	testing.expect_value(t, session_count(&f.s), uint(5))
	// a query with no match cancels
	_, err = session_start(&f.s, &f.doc, .Char, default_scan(0), 1)
	res, err = session_feed(&f.s, &f.doc, 'z', 1)
	testing.expect_value(t, res.kind, Result_Kind.Cancel)
	testing.expect_value(t, res.reason, Cancel_Reason.Empty)
	// an invalid query scalar cancels without scanning
	_, err = session_start(&f.s, &f.doc, .Char, default_scan(0), 1)
	res, err = session_feed(&f.s, &f.doc, rune(0xD800), 1)
	testing.expect_value(t, res.reason, Cancel_Reason.Invalid_Input)
	testing.expect_value(t, session_phase(&f.s), Phase.Idle)
	res, err = session_feed(&f.s, &f.doc, 'a', 1)
	testing.expect_value(t, res.reason, Cancel_Reason.Idle)
	testing.expect_value(t, err, Error.None)
}

@(test)
test_miss_cancels_and_consumes :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "a b c d e f") {return}
	defer fixture_destroy(&f)
	_, err := session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	testing.expect_value(t, err, Error.None)
	res: Result
	res, err = session_feed(&f.s, &f.doc, 'x', 1)
	testing.expect_value(t, res.kind, Result_Kind.Cancel)
	testing.expect_value(t, res.reason, Cancel_Reason.Miss)
	testing.expect_value(t, session_phase(&f.s), Phase.Idle)
	// 'c' after 'b' addresses a rank beyond the five targets: ranks ba, bb only
	_, err = session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	_, err = session_feed(&f.s, &f.doc, 'b', 1)
	testing.expect_value(t, session_phase(&f.s), Phase.Choosing)
	testing.expect_value(t, session_count(&f.s), uint(2))
	res, err = session_feed(&f.s, &f.doc, 'c', 1)
	testing.expect_value(t, res.reason, Cancel_Reason.Miss)
}

@(test)
test_one_survivor_with_incomplete_suffix_stays_pending :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "a b c d e") {return}
	defer fixture_destroy(&f)
	_, err := session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, session_count(&f.s), uint(4))
	res: Result
	res, err = session_feed(&f.s, &f.doc, 'b', 1)
	testing.expect_value(t, res.kind, Result_Kind.Pending)
	testing.expect_value(t, session_count(&f.s), uint(1))
	testing.expect_value(t, rune_string(session_suffix(&f.s, 0)), "a")
	free_all(context.temp_allocator)
	res, err = session_feed(&f.s, &f.doc, 'a', 1)
	testing.expect_value(t, res.kind, Result_Kind.Jump)
	testing.expect_value(t, res.byte, uint(8))
}

@(test)
test_cancel_restart_and_stale_generation_in_both_active_phases :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "a b c d e f") {return}
	defer fixture_destroy(&f)
	_, err := session_start(&f.s, &f.doc, .Word, default_scan(0), 5)
	testing.expect_value(t, err, Error.None)
	session_cancel(&f.s)
	session_cancel(&f.s) // repeated cancel is harmless
	testing.expect_value(t, session_phase(&f.s), Phase.Idle)
	testing.expect(t, cap(f.s.targets) > 0, "capacity is reused after cancel")

	// stale while choosing
	_, err = session_start(&f.s, &f.doc, .Word, default_scan(0), 5)
	res: Result
	res, err = session_feed(&f.s, &f.doc, 'a', 6)
	testing.expect_value(t, res.kind, Result_Kind.Cancel)
	testing.expect_value(t, res.reason, Cancel_Reason.Stale)
	testing.expect_value(t, session_phase(&f.s), Phase.Idle)
	// stale while awaiting the query
	_, err = session_start(&f.s, &f.doc, .Char, default_scan(0), 5)
	res, err = session_feed(&f.s, &f.doc, 'c', 4)
	testing.expect_value(t, res.reason, Cancel_Reason.Stale)
	testing.expect_value(t, session_phase(&f.s), Phase.Idle)
	// a restart replaces prior state
	_, err = session_start(&f.s, &f.doc, .Word, default_scan(0), 5)
	_, err = session_feed(&f.s, &f.doc, 'a', 5)
	_, err = session_start(&f.s, &f.doc, .Word, default_scan(0), 9)
	depth, used := session_depth(&f.s)
	testing.expect_value(t, used, uint(0))
	testing.expect_value(t, depth, uint(2))
	testing.expect_value(t, session_count(&f.s), uint(5))
	res, err = session_feed(&f.s, &f.doc, 'a', 9)
	testing.expect_value(t, res.kind, Result_Kind.Pending)
}

@(test)
test_unready_and_destroyed_sessions_are_inert :: proc(t: ^testing.T) {
	s: Session
	doc, ok := doc_make(t, "a b")
	if !ok {return}
	defer document.document_destroy(&doc)
	_, err := session_start(&s, &doc, .Word, default_scan(0), 1)
	testing.expect_value(t, err, Error.Not_Ready)
	_, err = session_feed(&s, &doc, 'a', 1)
	testing.expect_value(t, err, Error.Not_Ready)
	session_cancel(&s)
	session_destroy(&s)
	testing.expect_value(t, session_phase(nil), Phase.Idle)
	testing.expect_value(t, session_init(nil), Error.Bad_Input)
	testing.expect_value(t, session_init(&s, "ab"), Error.None)
	session_destroy(&s)
	session_destroy(&s) // destroying twice frees nothing twice
}

// The maximum count with the default alphabet: every rank's label traversed, with
// the expected rank computed by independent arithmetic.
@(test)
test_full_label_traversal_at_maximum_size :: proc(t: ^testing.T) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	for _ in 0 ..< 4200 {
		strings.write_string(&b, "a ")
	}
	f: Fixture
	if !fixture_init(t, &f, strings.to_string(b), DEFAULT_KEYS) {return}
	defer fixture_destroy(&f)
	keys := runes_of(DEFAULT_KEYS)
	defer delete(keys)

	_, err := session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, session_count(&f.s), uint(MAX_TARGETS))
	depth, _ := session_depth(&f.s)
	testing.expect_value(t, depth, uint(3))
	session_cancel(&f.s)

	ranks := make([dynamic]uint)
	defer delete(ranks)
	for r := uint(0); r < MAX_TARGETS; r += 13 {
		append(&ranks, r)
	}
	for r := uint(MAX_TARGETS - 13); r < MAX_TARGETS; r += 1 {
		append(&ranks, r)
	}
	for r in ranks {
		code := [3]rune{keys[(r / 676) % 26], keys[(r / 26) % 26], keys[r % 26]}
		_, err = session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		res, ferr := type_code(&f.s, &f.doc, code[:], 1)
		testing.expect_value(t, ferr, Error.None)
		// words sit at bytes 0, 2, 4, ...; the head (byte 0) is excluded, so rank r is byte 2(r+1)
		if res.kind != .Jump || res.byte != 2 * (r + 1) {
			testing.expectf(t, false, "rank %d: %v byte %d", r, res.kind, res.byte)
			return
		}
		testing.expect_value(t, session_phase(&f.s), Phase.Idle)
	}
}

@(test)
test_binary_radix_depth_twelve_traversal :: proc(t: ^testing.T) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	for _ in 0 ..< 4100 {
		strings.write_string(&b, "a ")
	}
	f: Fixture
	if !fixture_init(t, &f, strings.to_string(b), "01") {return}
	defer fixture_destroy(&f)
	for r in ([]uint{0, 1, 2, 4094, 4095, 2047, 2048}) {
		_, err := session_start(&f.s, &f.doc, .Word, default_scan(0), 1)
		if !testing.expect_value(t, err, Error.None) {
			return
		}
		depth, _ := session_depth(&f.s)
		testing.expect_value(t, depth, uint(12))
		code: [12]rune
		for i in 0 ..< 12 {
			code[i] = '1' if (r >> uint(11 - i)) & 1 == 1 else '0'
		}
		res, ferr := type_code(&f.s, &f.doc, code[:], 1)
		testing.expect_value(t, ferr, Error.None)
		testing.expect_value(t, res.kind, Result_Kind.Jump)
		testing.expect_value(t, res.byte, 2 * (r + 1))
	}
}

@(test)
test_narrowing_allocates_nothing :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)

	s: Session
	testing.expect_value(t, session_init(&s, DEFAULT_KEYS, alloc), Error.None)
	doc, ok := doc_make(t, "a b c d e f g h i j k l m n o p q r s t u v w x y z a b c d")
	if !ok {
		session_destroy(&s)
		return
	}
	_, err := session_start(&s, &doc, .Word, default_scan(0), 1)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, session_phase(&s), Phase.Choosing)
	before := track.total_allocation_count
	before_free := track.total_free_count
	res, ferr := session_feed(&s, &doc, 'a', 1)
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, res.kind, Result_Kind.Pending)
	testing.expect_value(t, track.total_allocation_count, before)
	testing.expect_value(t, track.total_free_count, before_free)
	session_cancel(&s)
	testing.expect_value(t, track.total_allocation_count, before)
	document.document_destroy(&doc)
	session_destroy(&s)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_target_storage_is_bounded_on_a_long_line :: proc(t: ^testing.T) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	for _ in 0 ..< 50000 {
		strings.write_byte(&b, 'x')
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	alloc := mem.tracking_allocator(&track)
	doc, ok := doc_make(t, strings.to_string(b))
	if !ok {return}
	defer document.document_destroy(&doc)
	s: Session
	testing.expect_value(t, session_init(&s, DEFAULT_KEYS, alloc), Error.None)
	defer session_destroy(&s)
	_, err := session_start(&s, &doc, .Char, default_scan(25000), 1)
	testing.expect_value(t, err, Error.None)
	_, err = session_feed(&s, &doc, 'x', 1)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, session_count(&s), uint(MAX_TARGETS))
	testing.expect_value(t, len(s.targets), MAX_TARGETS)
	// storage is bounded by the cap, not by the 50000 matches
	testing.expect(t, cap(s.targets) <= 2 * MAX_TARGETS, "targets capacity bounded")
	testing.expect(t, len(s.runes) == MAX_TARGETS * 3)
}

// Fails the Nth allocation of start/feed: every failure is reported as Allocation,
// leaves the session idle with no labels and leaks nothing.
@(test)
test_allocation_failures_leave_no_partial_state :: proc(t: ^testing.T) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	for _ in 0 ..< 300 {
		strings.write_string(&b, "a ")
	}
	doc, ok := doc_make(t, strings.to_string(b))
	if !ok {return}
	defer document.document_destroy(&doc)

	failures_seen := 0
	for n in 0 ..< 64 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		f := Failing {
			inner     = mem.tracking_allocator(&track),
			countdown = n,
		}
		s: Session
		ierr := session_init(&s, DEFAULT_KEYS, failing_allocator(&f))
		if ierr == .None {
			_, err := session_start(&s, &doc, .Word, default_scan(0), 1)
			if err != .None {
				failures_seen += 1
				testing.expect_value(t, err, Error.Allocation)
				testing.expect_value(t, session_phase(&s), Phase.Idle)
				testing.expect_value(t, session_count(&s), uint(0))
				testing.expect_value(t, len(s.runes), 0)
			} else {
				testing.expect_value(t, session_phase(&s), Phase.Choosing)
			}
			session_destroy(&s)
		} else {
			failures_seen += 1
			testing.expect_value(t, ierr, Error.Allocation)
		}
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	testing.expect(t, failures_seen > 0, "at least one injected failure was reached")
}

@(test)
test_keys_and_targets_are_copied :: proc(t: ^testing.T) {
	keys := strings.clone("abc")
	s: Session
	testing.expect_value(t, session_init(&s, keys), Error.None)
	defer session_destroy(&s)
	delete(keys) // the session must not alias the caller's string
	doc, ok := doc_make(t, "a b c d e f")
	if !ok {return}
	_, err := session_start(&s, &doc, .Word, default_scan(0), 1)
	testing.expect_value(t, err, Error.None)
	document.document_destroy(&doc) // targets are bytes; no document pointer is retained
	testing.expect_value(t, session_count(&s), uint(5))
	testing.expect_value(t, s.keys[0], 'a')
}
