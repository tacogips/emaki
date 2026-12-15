#+test
package emaki_stream

import "core:testing"
import "core:unicode/utf8"
import document "../document"

edit :: document.Edit
sel :: document.Selection

new_stream :: proc(s: ^Stream, f: ^Fault) {
	stream_init(s, fault_make(f))
}

// ---------------------------------------------------------------------------
// Rust unit tests

@(test)
test_default_state :: proc(t: ^testing.T) {
	f: Fault
	s: Stream
	new_stream(&s, &f)
	defer stream_destroy(&s)
	testing.expect_value(t, stream_count(&s), 0)
	testing.expect_value(t, stream_next_id(&s), 0)
	testing.expect_value(t, stream_composer(&s), "")
	testing.expect_value(t, stream_selection(&s), sel{})
	_, has := stream_nav_index(&s)
	testing.expect(t, !has)
	testing.expect_value(t, stream_mode(&s), Mode.Insert)
	testing.expect(t, stream_is_well_formed(&s))
	testing.expect_value(t, f.allocs, 0)
}

@(test)
test_rust_stream_by_id_and_submit :: proc(t: ^testing.T) {
	f: Fault
	s: Stream
	new_stream(&s, &f)
	defer stream_destroy(&s)
	_, ok, err := stream_submit_composer(&s)
	testing.expect(t, !ok && err == .None)
	a, e1 := stream_start_stream(&s)
	b, e2 := stream_start_stream(&s)
	testing.expect(t, e1 == .None && e2 == .None && a == 0 && b == 1)
	stream_append_by_id(&s, a, "a")
	stream_append_by_id(&s, b, "other")
	stream_finish_by_id(&s, a)
	applied, _ := stream_append_by_id(&s, a, "b")
	testing.expect(t, !applied)
	applied, _ = stream_append_by_id(&s, 99, "x")
	testing.expect(t, !applied)
	v0, _ := stream_entry_at(&s, 0)
	v1, _ := stream_entry_at(&s, 1)
	testing.expect_value(t, v0.content, "a")
	testing.expect_value(t, v1.content, "other")
	stream_edit_composer(&s, edit{0, 0, "猫"}, document.selection_cursor(3))
	id, ok2, err2 := stream_submit_composer(&s)
	testing.expect(t, ok2 && err2 == .None && id == 2)
	v2, _ := stream_entry_at(&s, 2)
	testing.expect(t, v2.content == "猫" && v2.role == .User && !v2.streaming)
	testing.expect(t, stream_is_well_formed(&s))
}

@(test)
test_rust_well_formed_sequence :: proc(t: ^testing.T) {
	f: Fault
	s: Stream
	new_stream(&s, &f)
	defer stream_destroy(&s)
	m := model_init()
	defer model_destroy(&m)
	seed := u64(0x12345678)
	for step in 0 ..< 200 {
		next_xorshift(&seed)
		switch seed % 6 {
		case 0:
			stream_start_stream(&s)
			model_start(&m)
		case 1:
			stream_append_by_id(&s, seed % 20, "x")
			model_append(&m, seed % 20, "x")
		case 2:
			stream_finish_by_id(&s, seed % 20)
			model_finish(&m, seed % 20)
		case 3:
			stream_edit_composer(&s, edit{0, 0, "x"}, document.selection_cursor(1))
			model_edit(&m, edit{0, 0, "x"}, document.selection_cursor(1))
		case 4:
			stream_submit_composer(&s)
			model_submit(&m)
		case:
			stream_navigate_history(&s, uint(seed))
			model_nav(&m, uint(seed))
		}
		testing.expectf(t, stream_is_well_formed(&s), "step %d not well formed", step)
		if !model_matches(t, &s, &m, "xorshift") {
			return
		}
	}
}

@(test)
test_consumer_submit_semantics :: proc(t: ^testing.T) {
	f: Fault
	s: Stream
	new_stream(&s, &f)
	defer stream_destroy(&s)
	id, ok, err := stream_submit_text(&s, "hi")
	testing.expect(t, ok && err == .None && id == 0)
	v, _ := stream_entry_at(&s, 0)
	testing.expect(t, v.role == .User && v.content == "hi")
	testing.expect_value(t, stream_composer(&s), "")
	sid, _ := stream_start_stream(&s)
	testing.expect_value(t, sid, 1)
	stream_append_by_id(&s, sid, "a")
	stream_finish_by_id(&s, sid)
	stream_append_by_id(&s, sid, "b")
	stream_append_by_id(&s, 99, "ignored")
	v0, _ := stream_entry_at(&s, 0)
	v1, _ := stream_entry_at(&s, 1)
	testing.expect(t, v0.content == "hi" && v1.content == "a")

	// Empty external text is skipped even with a pending draft.
	stream_edit_composer(&s, edit{0, 0, "draft"}, document.selection_cursor(2))
	_, ok, err = stream_submit_text(&s, "")
	testing.expect(t, !ok && err == .None)
	testing.expect_value(t, stream_composer(&s), "draft")
	testing.expect_value(t, stream_selection(&s), sel{2, 2})

	// Non-empty text replaces the whole draft and submits it; whitespace kept.
	id, ok, err = stream_submit_text(&s, "  \t猫\n ")
	testing.expect(t, ok && err == .None && id == 2)
	v2, _ := stream_entry_at(&s, 2)
	testing.expect_value(t, v2.content, "  \t猫\n ")
	testing.expect_value(t, stream_composer(&s), "")
	testing.expect_value(t, stream_selection(&s), sel{})

	// Independent sessions and a snapshot that survives the original.
	other: Stream
	f2: Fault
	new_stream(&other, &f2)
	defer stream_destroy(&other)
	_, ok, _ = stream_submit_text(&other, "other")
	testing.expect(t, ok)
	o0, _ := stream_entry_at(&other, 0)
	testing.expect_value(t, o0.content, "other")
	v0, _ = stream_entry_at(&s, 0)
	testing.expect_value(t, v0.content, "hi")

	empty: Stream
	fe: Fault
	new_stream(&empty, &fe)
	defer stream_destroy(&empty)
	before: Stream
	testing.expect_value(t, stream_clone(&before, &empty), Error.None)
	defer stream_destroy(&before)
	_, ok, _ = stream_submit_text(&empty, "")
	testing.expect(t, !ok && stream_equal(&empty, &before))

	snap: Stream
	testing.expect_value(t, stream_snapshot(&snap, &s), Error.None)
	defer stream_destroy(&snap)
	testing.expect(t, stream_equal(&snap, &s))
	stream_append_by_id(&s, 1, "zz") // finished: no effect
	stream_edit_composer(&s, edit{0, 0, "z"}, sel{})
	sv, _ := stream_entry_at(&snap, 1)
	testing.expect_value(t, sv.content, "a")
	testing.expect_value(t, stream_composer(&snap), "")
}

@(test)
test_failed_submit_keeps_replaced_draft :: proc(t: ^testing.T) {
	f: Fault
	s: Stream
	new_stream(&s, &f)
	defer stream_destroy(&s)
	stream_edit_composer(&s, edit{0, 0, "old"}, sel{})
	// Fail the table allocation inside submit; the replace (allocation 0) succeeds.
	fault_reset(&f, 1)
	_, ok, err := stream_submit_text(&s, "new!")
	testing.expect(t, !ok && err == .Out_Of_Memory)
	testing.expect_value(t, stream_composer(&s), "new!")
	testing.expect_value(t, stream_selection(&s), sel{4, 4})
	testing.expect_value(t, stream_count(&s), 0)
	testing.expect_value(t, stream_next_id(&s), 0)
	fault_reset(&f, -1)
	id, ok2, err2 := stream_submit_composer(&s)
	testing.expect(t, ok2 && err2 == .None && id == 0)
}

// ---------------------------------------------------------------------------
// Stream oracle (stream_lasso.rs / runStream)

@(test)
test_stream_oracle_240 :: proc(t: ^testing.T) {
	scalars := [4]string{SC_A, SC_HAN, SC_EMOJI, SC_OBJ}
	seed := u64(0x0123456789abcdef)
	for i in 0 ..< 240 {
		next_xorshift(&seed)
		scalar := scalars[seed & 3]
		chunk := scalars[(seed >> 8) & 3]
		finish := (seed >> 16) & 1 == 1
		nav := uint((seed >> 24) % 5)
		empty := i % 7 == 0

		f: Fault
		s: Stream
		new_stream(&s, &f)
		defer stream_destroy(&s)

		_, ok, _ := stream_submit_composer(&s)
		testing.expect(t, !ok)
		if !empty {
			applied, err := stream_edit_composer(&s, edit{0, 0, scalar}, document.selection_cursor(uint(len(scalar))))
			testing.expect(t, applied && err == .None)
			testing.expect_value(t, stream_composer(&s), scalar)
			testing.expect_value(t, stream_selection(&s), sel{uint(len(scalar)), uint(len(scalar))})
		}
		_, ok, _ = stream_submit_composer(&s)
		testing.expect_value(t, ok, !empty)
		id, _ := stream_start_stream(&s)
		stream_append_by_id(&s, id, chunk)
		if finish {
			stream_finish_by_id(&s, id)
		}
		stream_append_by_id(&s, id, scalar)
		stream_append_by_id(&s, 999, "x")
		stream_navigate_history(&s, nav)

		// Independent expected row in runStream order.
		row := make([dynamic]uint, context.temp_allocator)
		count := uint(1 if empty else 2)
		append(&row, uint(count), count)
		if !empty {
			append(&row, 0, 1, 0, 1, uint(utf8.rune_at_pos(scalar, 0)))
		}
		content := chunk if finish else concat2(chunk, scalar)
		append(&row, count - 1, 2, 0 if finish else 1, uint(utf8.rune_count_in_string(content)))
		for r in content {
			append(&row, uint(r))
		}
		append(&row, 0, 0, 0, min(nav, count - 1) + 1, 1)

		got := make([dynamic]uint, context.temp_allocator)
		append(&got, uint(stream_next_id(&s)), stream_count(&s))
		for k in 0 ..< stream_count(&s) {
			v, _ := stream_entry_at(&s, k)
			role := uint(0 if v.role == .System else 1 if v.role == .User else 2)
			append(&got, uint(v.id), role, 1 if v.streaming else 0, uint(utf8.rune_count_in_string(v.content)))
			for r in v.content {
				append(&got, uint(r))
			}
		}
		sl := stream_selection(&s)
		ni, has := stream_nav_index(&s)
		append(&got, uint(utf8.rune_count_in_string(stream_composer(&s))), sl.anchor, sl.head, ni + 1 if has else 0)
		append(&got, 1 if stream_mode(&s) == .Normal else 0)
		ok2 := len(got) == len(row)
		for k in 0 ..< min(len(got), len(row)) {
			ok2 &&= got[k] == row[k]
		}
		testing.expectf(t, ok2, "case %d: got %v want %v", i, got[:], row[:])
	}
}

concat2 :: proc(a, b: string) -> string {
	buf := make([]u8, len(a) + len(b), context.temp_allocator)
	copy(buf, transmute([]u8)a)
	copy(buf[len(a):], transmute([]u8)b)
	return string(buf)
}

// ---------------------------------------------------------------------------
// Byte matrix

@(test)
test_edit_byte_matrix :: proc(t: ^testing.T) {
	texts := [?]string{"a漢😀b", "é́ \r\nx", "", "😀"}
	inserts := [?]string{"", "😀", "x", "\x00", "�", "é"}
	sels := [?]uint{0, 1, 3, 4, 8, 9, 10, 99, max(uint)}
	for text in texts {
		n := uint(len(text))
		b := boundaries_of(text)
		for from in 0 ..= n + 1 {
			for to in 0 ..= n + 1 {
				for ins in inserts {
					a_sel := sels[(from + to) % uint(len(sels))]
					h_sel := sels[(from * 3 + to + 1) % uint(len(sels))]
					f: Fault
					s: Stream
					new_stream(&s, &f)
					defer stream_destroy(&s)
					if n > 0 {
						_, e0 := stream_edit_composer(&s, edit{0, 0, text}, sel{})
						testing.expect_value(t, e0, Error.None)
					}
					before: Stream
					testing.expect_value(t, stream_clone(&before, &s), Error.None)
					defer stream_destroy(&before)
					want_ok := from <= to && to <= n && contains_uint(b[:], from) && contains_uint(b[:], to)
					applied, err := stream_edit_composer(&s, edit{from, to, ins}, sel{a_sel, h_sel})
					testing.expect_value(t, err, Error.None)
					testing.expectf(t, applied == want_ok, "%q [%d,%d) applied=%v", text, from, to, applied)
					if !want_ok {
						testing.expect(t, stream_equal(&s, &before)) // selection untouched too
						continue
					}
					want := concat2(concat2(text[:from], ins), text[to:])
					testing.expectf(t, stream_composer(&s) == want, "%q [%d,%d)+%q => %q want %q", text, from, to, ins, stream_composer(&s), want)
					l := uint(len(want))
					testing.expect_value(t, stream_selection(&s), sel{min(a_sel, l), min(h_sel, l)})
				}
			}
		}
	}
}

@(test)
test_design_example_boundaries :: proc(t: ^testing.T) {
	f: Fault
	s: Stream
	new_stream(&s, &f)
	defer stream_destroy(&s)
	stream_edit_composer(&s, edit{0, 0, "a漢😀b"}, sel{})
	b := boundaries_of(stream_composer(&s))
	testing.expect_value(t, len(b), 5)
	testing.expect(t, b[0] == 0 && b[1] == 1 && b[2] == 4 && b[3] == 8 && b[4] == 9)
	applied, _ := stream_edit_composer(&s, edit{1, 4, "😀"}, sel{99, 2})
	testing.expect(t, applied)
	testing.expect_value(t, len(stream_composer(&s)), 10)
	testing.expect_value(t, stream_selection(&s), sel{10, 2})
	applied, _ = stream_edit_composer(&s, edit{2, 2, "x"}, sel{0, 0})
	testing.expect(t, !applied)
	testing.expect_value(t, stream_selection(&s), sel{10, 2})
}

@(test)
test_malformed_bytes_atomic :: proc(t: ^testing.T) {
	bad := [?]string {
		"\x80",
		"\xBF",
		"\xC3",
		"\xE6\xBC",
		"\xF0\x9F\x98",
		"\xC0\x80",
		"\xE0\x80\x80",
		"\xED\xA0\x80",
		"\xF4\x90\x80\x80",
		"\xF8\x88\x80\x80\x80",
		"ok\xFF",
	}
	f: Fault
	s: Stream
	new_stream(&s, &f)
	defer stream_destroy(&s)
	stream_edit_composer(&s, edit{0, 0, "ab"}, sel{1, 1})
	id, _ := stream_start_stream(&s)
	stream_append_by_id(&s, id, "q")
	before: Stream
	testing.expect_value(t, stream_clone(&before, &s), Error.None)
	defer stream_destroy(&before)
	for b in bad {
		applied, err := stream_edit_composer(&s, edit{0, 0, b}, sel{0, 0})
		testing.expect(t, !applied && err == .Invalid_Utf8)
		testing.expect(t, stream_equal(&s, &before))
		applied, err = stream_append_by_id(&s, id, b)
		testing.expect(t, !applied && err == .Invalid_Utf8)
		testing.expect(t, stream_equal(&s, &before))
		// A stale target and a rejected edit still report the encoding error.
		applied, err = stream_append_by_id(&s, 99, b)
		testing.expect(t, !applied && err == .Invalid_Utf8)
		applied, err = stream_edit_composer(&s, edit{50, 1, b}, sel{})
		testing.expect(t, !applied && err == .Invalid_Utf8)
		testing.expect(t, stream_equal(&s, &before))
	}
	// NUL and U+FFFD are valid and stored verbatim.
	applied, err := stream_append_by_id(&s, id, "\x00�")
	testing.expect(t, applied && err == .None)
	v, _ := stream_entry_by_id(&s, id)
	testing.expect_value(t, v.content, "q\x00�")
}

// ---------------------------------------------------------------------------
// Isolation, navigation, stale ids

@(test)
test_interleaved_streams :: proc(t: ^testing.T) {
	f: Fault
	s: Stream
	new_stream(&s, &f)
	defer stream_destroy(&s)
	m := model_init()
	defer model_destroy(&m)

	a, _ := stream_start_stream(&s)
	model_start(&m)
	b, _ := stream_start_stream(&s)
	model_start(&m)
	testing.expect(t, a == 0 && b == 1)
	stream_append_by_id(&s, a, "A1")
	model_append(&m, a, "A1")
	stream_append_by_id(&s, b, "B1")
	model_append(&m, b, "B1")
	stream_edit_composer(&s, edit{0, 0, "user"}, document.selection_cursor(4))
	model_edit(&m, edit{0, 0, "user"}, document.selection_cursor(4))
	u, ok, _ := stream_submit_composer(&s)
	model_submit(&m)
	testing.expect(t, ok && u == 2)
	testing.expect(t, stream_navigate_history(&s, max(uint)))
	model_nav(&m, max(uint))
	idx, has := stream_nav_index(&s)
	testing.expect(t, has && idx == 2)
	// Submit and later growth keep the clamped navigation index.
	stream_edit_composer(&s, edit{0, 0, "z"}, sel{})
	model_edit(&m, edit{0, 0, "z"}, sel{})
	stream_submit_composer(&s)
	model_submit(&m)
	idx, has = stream_nav_index(&s)
	testing.expect(t, has && idx == 2 && stream_mode(&s) == .Normal)
	stream_append_by_id(&s, b, "B2")
	model_append(&m, b, "B2")
	stream_append_by_id(&s, u, "no") // user entries never stream
	stream_append_by_id(&s, a, "A2")
	model_append(&m, a, "A2")
	testing.expect(t, model_matches(t, &s, &m, "mid"))
	// Finish in reverse order, repeated finishes and late chunks.
	testing.expect(t, stream_finish_by_id(&s, b))
	testing.expect(t, stream_finish_by_id(&s, b))
	model_finish(&m, b)
	applied, _ := stream_append_by_id(&s, b, "late")
	testing.expect(t, !applied)
	stream_append_by_id(&s, a, "")
	testing.expect(t, stream_finish_by_id(&s, a))
	model_finish(&m, a)
	testing.expect(t, !stream_finish_by_id(&s, 77))
	testing.expect(t, !stream_finish_by_id(&s, max(u64)))
	// Future id: not yet allocated, then allocated.
	applied, _ = stream_append_by_id(&s, 4, "future")
	testing.expect(t, !applied)
	c, _ := stream_start_stream(&s)
	model_start(&m)
	testing.expect_value(t, c, 4)
	applied, _ = stream_append_by_id(&s, 4, "now")
	testing.expect(t, applied)
	model_append(&m, 4, "now")
	testing.expect(t, model_matches(t, &s, &m, "end"))
	va, _ := stream_entry_by_id(&s, a)
	vb, _ := stream_entry_by_id(&s, b)
	testing.expect(t, va.content == "A1A2" && vb.content == "B1B2" && !va.streaming && !vb.streaming)
}

@(test)
test_navigation_cases :: proc(t: ^testing.T) {
	f: Fault
	s: Stream
	new_stream(&s, &f)
	defer stream_destroy(&s)
	testing.expect(t, !stream_navigate_history(&s, 0))
	testing.expect(t, !stream_navigate_history(&s, max(uint)))
	_, has := stream_nav_index(&s)
	testing.expect(t, !has && stream_mode(&s) == .Insert)
	stream_start_stream(&s)
	stream_start_stream(&s)
	stream_start_stream(&s)
	stream_edit_composer(&s, edit{0, 0, "draft"}, sel{})
	for q in ([?]uint{0, 1, 2, 3, max(uint)}) {
		stream_set_mode(&s, .Visual)
		testing.expect(t, stream_navigate_history(&s, q))
		idx, h := stream_nav_index(&s)
		testing.expect(t, h && idx == min(q, 2))
		testing.expect_value(t, stream_mode(&s), Mode.Normal)
		testing.expect_value(t, stream_composer(&s), "draft") // never loaded into composer
	}
	stream_set_mode(&s, .Replace)
	stream_start_stream(&s) // growth keeps selected index and mode
	idx, h := stream_nav_index(&s)
	testing.expect(t, h && idx == 2 && stream_mode(&s) == .Replace)
}

// ---------------------------------------------------------------------------
// Randomized differential against the scan-based model

@(test)
test_differential_random :: proc(t: ^testing.T) {
	pieces := [?]string{"a", "漢", "😀", "￼", "", "ab\n", "\x00", "é"}
	f: Fault
	s: Stream
	new_stream(&s, &f)
	defer stream_destroy(&s)
	m := model_init()
	defer model_destroy(&m)
	seed := u64(0x9e3779b97f4a7c15)
	for step in 0 ..< 1500 {
		r := next_xorshift(&seed)
		p := pieces[(r >> 8) % u64(len(pieces))]
		id := (r >> 16) % (u64(len(m.entries)) + 3)
		clen := uint(len(m.composer))
		from := uint(r >> 24) % (clen + 2)
		to := uint(r >> 32) % (clen + 2)
		if (r >> 40) & 1 == 1 && from > to {
			from, to = to, from
		}
		nsel := sel{uint(r >> 44) % (clen + 6), uint(r >> 52) % (clen + 6)}
		switch r % 6 {
		case 0:
			_, err := stream_start_stream(&s)
			testing.expect_value(t, err, Error.None)
			model_start(&m)
		case 1:
			stream_append_by_id(&s, id, p)
			model_append(&m, id, p)
		case 2:
			stream_finish_by_id(&s, id)
			model_finish(&m, id)
		case 3:
			stream_edit_composer(&s, edit{from, to, p}, nsel)
			model_edit(&m, edit{from, to, p}, nsel)
		case 4:
			gid, ok, _ := stream_submit_composer(&s)
			mid, mok := model_submit(&m)
			testing.expect(t, ok == mok && gid == mid)
		case:
			stream_navigate_history(&s, uint(r >> 20))
			model_nav(&m, uint(r >> 20))
		}
		if !model_matches(t, &s, &m, "diff") {
			testing.expectf(t, false, "diverged at step %d", step)
			return
		}
	}
}

// ---------------------------------------------------------------------------
// Predicate fixtures and limits

@(test)
test_well_formed_predicate_fixtures :: proc(t: ^testing.T) {
	f: Fault
	s: Stream
	new_stream(&s, &f)
	defer stream_destroy(&s)
	testing.expect(t, stream_is_well_formed(&s))
	// Sparse, reordered, System and nonstandard flags are still well formed.
	push_raw(&s, 7, .System, true, "s")
	push_raw(&s, 2, .User, true, "u")
	push_raw(&s, 5, .Assistant, false, "")
	s.next_id = 8
	s.mode = .Operator_Pending
	testing.expect(t, stream_is_well_formed(&s))
	s.nav = 99 // invalid navigation is outside the predicate
	s.has_nav = true
	testing.expect(t, stream_is_well_formed(&s))
	// Too-large id.
	s.next_id = 7
	testing.expect(t, !stream_is_well_formed(&s))
	s.next_id = 8
	// Duplicate id (even non-adjacent).
	s.table[2].id = 7
	testing.expect(t, !stream_is_well_formed(&s))
	s.table[2].id = 5
	testing.expect(t, stream_is_well_formed(&s))
	// Selection endpoints beyond the composer, each independently.
	stream_edit_composer(&s, edit{0, 0, "ab"}, sel{})
	s.selection = {2, 2}
	testing.expect(t, stream_is_well_formed(&s))
	s.selection = {3, 0}
	testing.expect(t, !stream_is_well_formed(&s))
	s.selection = {0, 3}
	testing.expect(t, !stream_is_well_formed(&s))
	// Scalar alignment is not required.
	stream_edit_composer(&s, edit{0, 2, "漢"}, sel{1, 2})
	testing.expect(t, stream_is_well_formed(&s))
}

@(test)
test_checked_overflow_paths :: proc(t: ^testing.T) {
	f: Fault
	s: Stream
	new_stream(&s, &f)
	defer stream_destroy(&s)
	// Last representable successor, then Overflow before wrapping.
	s.next_id = max(u64) - 1
	id, err := stream_start_stream(&s)
	testing.expect(t, err == .None && id == max(u64) - 1 && s.next_id == max(u64))
	before: Stream
	testing.expect_value(t, stream_clone(&before, &s), Error.None)
	defer stream_destroy(&before)
	_, err = stream_start_stream(&s)
	testing.expect_value(t, err, Error.Overflow)
	testing.expect(t, stream_equal(&s, &before))
	stream_edit_composer(&s, edit{0, 0, "x"}, sel{})
	_, ok, err2 := stream_submit_composer(&s)
	testing.expect(t, !ok && err2 == .Overflow)
	testing.expect_value(t, stream_composer(&s), "x")
	testing.expect_value(t, stream_count(&s), 1)
	testing.expect_value(t, s.next_id, max(u64))

	// Injected byte limit: splice and append additions.
	s2: Stream
	f2: Fault
	new_stream(&s2, &f2)
	defer stream_destroy(&s2)
	s2.max_bytes = 6
	stream_edit_composer(&s2, edit{0, 0, "abcd"}, sel{})
	applied, e := stream_edit_composer(&s2, edit{0, 0, "xyz"}, sel{})
	testing.expect(t, !applied && e == .Overflow)
	applied, e = stream_edit_composer(&s2, edit{1, 4, "xyz"}, sel{}) // 4 - 3 + 3 = 4
	testing.expect(t, applied && e == .None)
	testing.expect_value(t, stream_composer(&s2), "axyz")
	sid, _ := stream_start_stream(&s2)
	applied, e = stream_append_by_id(&s2, sid, "1234567")
	testing.expect(t, !applied && e == .Overflow)
	applied, e = stream_append_by_id(&s2, sid, "123456") // exactly the limit
	testing.expect(t, applied && e == .None)
	applied, e = stream_append_by_id(&s2, sid, "7")
	testing.expect(t, !applied && e == .Overflow)
	v, _ := stream_entry_by_id(&s2, sid)
	testing.expect_value(t, v.content, "123456")
	testing.expect(t, len(s2.table[0].buf.data) <= 6) // rounding fell back under the limit

	// Entry-count limit.
	s3: Stream
	f3: Fault
	new_stream(&s3, &f3)
	defer stream_destroy(&s3)
	s3.max_entries = 2
	stream_start_stream(&s3)
	stream_start_stream(&s3)
	_, e = stream_start_stream(&s3)
	testing.expect_value(t, e, Error.Overflow)
	testing.expect_value(t, stream_count(&s3), 2)
	testing.expect_value(t, s3.next_id, 2)
}

@(test)
test_grow_capacity_helper :: proc(t: ^testing.T) {
	c, ok := grow_capacity(0, 1, 100, 16)
	testing.expect(t, ok && c == 16)
	c, ok = grow_capacity(16, 17, 100, 16)
	testing.expect(t, ok && c == 32)
	c, ok = grow_capacity(60, 61, 100, 16) // doubling 120 > limit -> exact need
	testing.expect(t, ok && c == 61)
	c, ok = grow_capacity(60, 100, 100, 16)
	testing.expect(t, ok && c == 100)
	_, ok = grow_capacity(60, 101, 100, 16)
	testing.expect(t, !ok)
	c, ok = grow_capacity(max(int) / 2 + 1, max(int), max(int), 16) // doubling would wrap
	testing.expect(t, ok && c == max(int))
	_, ok = grow_capacity(0, -1, max(int), 16)
	testing.expect(t, !ok)
	c, ok = grow_capacity(5, 3, 100, 1)
	testing.expect(t, ok && c == 10)
}

// ---------------------------------------------------------------------------
// Aliasing and ownership

@(test)
test_aliasing_inputs :: proc(t: ^testing.T) {
	f: Fault
	s: Stream
	new_stream(&s, &f)
	defer stream_destroy(&s)
	// Composer edits whose insertion is a view of the composer itself.
	stream_edit_composer(&s, edit{0, 0, "a漢b"}, sel{})
	view := stream_composer(&s)
	applied, _ := stream_edit_composer(&s, edit{1, 4, view[1:4]}, sel{}) // replace by itself
	testing.expect(t, applied)
	testing.expect_value(t, stream_composer(&s), "a漢b")
	view = stream_composer(&s)
	stream_edit_composer(&s, edit{0, 1, view[1:]}, sel{}) // insertion overlaps removed + kept
	testing.expect_value(t, stream_composer(&s), "漢b漢b")
	view = stream_composer(&s)
	stream_edit_composer(&s, edit{0, uint(len(view)), view}, sel{}) // whole replacement by self
	testing.expect_value(t, stream_composer(&s), "漢b漢b")

	// Self-append, with and without growth, and substrings.
	id, _ := stream_start_stream(&s)
	stream_append_by_id(&s, id, "abcd")
	for round in 0 ..< 12 {
		e, _ := stream_entry_by_id(&s, id)
		cur := e.content
		spare := len(s.table[0].buf.data) - len(cur)
		which := round % 3
		src := cur if which == 0 else cur[1:3] if which == 1 else cur[len(cur) - 1:]
		want := concat2(cur, src)
		ok, err := stream_append_by_id(&s, id, src)
		testing.expect(t, ok && err == .None)
		e2, _ := stream_entry_by_id(&s, id)
		testing.expectf(t, e2.content == want, "round %d spare %d: %q != %q", round, spare, e2.content, want)
		if round > 7 {
			break
		}
	}

	// Cross-entry input and caller buffer mutation after the call.
	other, _ := stream_start_stream(&s)
	e0, _ := stream_entry_by_id(&s, id)
	stream_append_by_id(&s, other, e0.content[:3])
	buf := [4]u8{'x', 'y', 'z', 'w'}
	stream_append_by_id(&s, other, string(buf[:]))
	buf[0] = '!'
	vo, _ := stream_entry_by_id(&s, other)
	testing.expect(t, vo.content[3:] == "xyzw")
	stream_edit_composer(&s, edit{0, 0, string(buf[:])}, sel{})
	buf[1] = '?'
	testing.expect(t, stream_composer(&s)[:4] == "!yzw")
}

@(test)
test_stable_entries_and_amortized_cost :: proc(t: ^testing.T) {
	f: Fault
	s: Stream
	new_stream(&s, &f)
	defer stream_destroy(&s)
	// Large unrelated history.
	for i in 0 ..< 500 {
		id, _ := stream_start_stream(&s)
		stream_append_by_id(&s, id, "history-bytes-0123456789")
		_ = i
	}
	target, _ := stream_start_stream(&s)
	before_ptrs := make([]^Entry, s.count, context.temp_allocator)
	before_data := make([]rawptr, s.count, context.temp_allocator)
	for i in 0 ..< s.count {
		before_ptrs[i] = s.table[i]
		before_data[i] = rawptr(raw_data(s.table[i].buf.data))
	}
	// Table relocation keeps entry addresses.
	for _ in 0 ..< 2000 {
		stream_start_stream(&s)
	}
	for i in 0 ..< len(before_ptrs) {
		testing.expect(t, s.table[i] == before_ptrs[i] && rawptr(raw_data(s.table[i].buf.data)) == before_data[i])
	}
	// Doubling runs of tiny appends: allocations are logarithmic, copied bytes linear.
	for total in ([?]int{1000, 2000, 4000, 8000, 16000, 32000, 64000}) {
		sub: Stream
		fs: Fault
		new_stream(&sub, &fs)
		defer stream_destroy(&sub)
		for _ in 0 ..< 50 {
			stream_start_stream(&sub) // unrelated history
		}
		id, _ := stream_start_stream(&sub)
		fault_reset(&fs, -1)
		for _ in 0 ..< total {
			stream_append_by_id(&sub, id, "x")
		}
		log2 := 0
		for v := total + 1; v > 1; v >>= 1 {
			log2 += 1
		}
		testing.expectf(t, fs.allocs <= log2 + 2, "total %d: %d allocations > %d", total, fs.allocs, log2 + 2)
		// Total bytes ever allocated for the buffer is O(total): at most ~4x.
		testing.expectf(t, fs.bytes_req <= 4 * total + 64, "total %d: requested %d", total, fs.bytes_req)
		v, _ := stream_entry_by_id(&sub, id)
		testing.expect_value(t, len(v.content), total)
	}
	_ = target
}

@(test)
test_clone_equality_and_independence :: proc(t: ^testing.T) {
	f: Fault
	s: Stream
	new_stream(&s, &f)
	a, _ := stream_start_stream(&s)
	stream_append_by_id(&s, a, "hello")
	stream_edit_composer(&s, edit{0, 0, "u"}, sel{})
	stream_submit_composer(&s)
	stream_edit_composer(&s, edit{0, 0, "draft漢"}, sel{2, 9})
	stream_navigate_history(&s, 0)

	fc: Fault
	c: Stream
	testing.expect_value(t, stream_clone(&c, &s, fault_make(&fc)), Error.None)
	defer stream_destroy(&c)
	testing.expect(t, stream_equal(&s, &c))
	testing.expect(t, raw_data(c.composer.data) != raw_data(s.composer.data))
	sv, _ := stream_entry_at(&s, 0)
	cv, _ := stream_entry_at(&c, 0)
	testing.expect(t, raw_data(sv.content) != raw_data(cv.content))
	// Equality is capacity-independent and option-tag aware.
	stream_append_by_id(&s, a, "!")
	testing.expect(t, !stream_equal(&s, &c))
	stream_destroy(&s) // original destroyed first
	testing.expect_value(t, f.live, 0)
	cv, _ = stream_entry_at(&c, 0)
	testing.expect_value(t, cv.content, "hello")
	testing.expect_value(t, stream_composer(&c), "draft漢")
	idx, has := stream_nav_index(&c)
	testing.expect(t, has && idx == 0)
	// nav present at 0 differs from absent.
	d: Stream
	fd: Fault
	testing.expect_value(t, stream_clone(&d, &c, fault_make(&fd)), Error.None)
	defer stream_destroy(&d)
	testing.expect(t, stream_equal(&c, &d))
	d.has_nav = false
	testing.expect(t, !stream_equal(&c, &d))
	d.has_nav = true
	d.nav = 1
	testing.expect(t, !stream_equal(&c, &d))
}

@(test)
test_composer_to_document :: proc(t: ^testing.T) {
	f: Fault
	s: Stream
	new_stream(&s, &f)
	defer stream_destroy(&s)
	stream_edit_composer(&s, edit{0, 0, "a\n漢"}, sel{})
	doc: document.Document
	testing.expect_value(t, stream_composer_to_document(&s, &doc), document.Error.None)
	defer document.document_destroy(&doc)
	testing.expect_value(t, document.document_text(&doc), "a\n漢")
	testing.expect_value(t, document.document_line_count(&doc), 2)
}

@(test)
test_destroy_zeroed_is_noop :: proc(t: ^testing.T) {
	s: Stream
	stream_destroy(&s)
	testing.expect(t, !s.ready)
}

// ---------------------------------------------------------------------------
// Fault injection: every allocation in turn

Fault_Op :: proc(s: ^Stream) -> Error

fault_sweep :: proc(t: ^testing.T, name: string, setup: proc(s: ^Stream), op: Fault_Op, expect_allocs_min: int, loc := #caller_location) {
	k := 0
	for {
		f: Fault
		s: Stream
		new_stream(&s, &f)
		setup(&s)
		before: Stream
		fb: Fault
		testing.expect_value(t, stream_clone(&before, &s, fault_make(&fb)), Error.None, loc = loc)
		live_before := f.live
		view_before := stream_composer(&s)
		ptr_before := raw_data(view_before)
		fault_reset(&f, k)
		err := op(&s)
		if err == .None {
			// First success: the sweep covered every allocation point.
			testing.expectf(t, f.calls == k, "%s: success after %d failures but %d alloc attempts", name, k, f.calls, loc = loc)
			testing.expectf(t, k >= expect_allocs_min, "%s: only %d allocation points", name, k, loc = loc)
			stream_destroy(&s)
			testing.expectf(t, f.live == 0, "%s: %d live allocations after destroy", name, f.live, loc = loc)
			stream_destroy(&before)
			break
		}
		testing.expectf(t, err == .Out_Of_Memory, "%s k=%d: err %v", name, k, err, loc = loc)
		testing.expectf(t, stream_equal(&s, &before), "%s k=%d: state changed", name, k, loc = loc)
		testing.expectf(t, f.live == live_before, "%s k=%d: live %d != %d", name, k, f.live, live_before, loc = loc)
		testing.expectf(t, raw_data(stream_composer(&s)) == ptr_before && stream_composer(&s) == view_before, "%s k=%d: borrow moved", name, k, loc = loc)
		// Retry succeeds.
		fault_reset(&f, -1)
		testing.expectf(t, op(&s) == .None, "%s k=%d: retry failed", name, k, loc = loc)
		stream_destroy(&s)
		testing.expectf(t, f.live == 0, "%s k=%d: leak after retry", name, k, loc = loc)
		stream_destroy(&before)
		k += 1
		if k > 64 {
			testing.expectf(t, false, "%s: sweep did not terminate", name, loc = loc)
			break
		}
	}
}

setup_rich :: proc(s: ^Stream) {
	stream_edit_composer(s, edit{0, 0, "draft漢"}, sel{1, 2})
	for i in 0 ..< 9 {
		id, _ := stream_start_stream(s)
		stream_append_by_id(s, id, "payload-of-some-length")
		if i % 2 == 0 {
			stream_finish_by_id(s, id)
		}
	}
	stream_navigate_history(s, 3)
}

setup_empty :: proc(s: ^Stream) {}

setup_fresh_full_table :: proc(s: ^Stream) {
	for _ in 0 ..< MIN_SLOTS {
		stream_start_stream(s) // table exactly full: next push must relocate
	}
	stream_edit_composer(s, edit{0, 0, "pending"}, sel{})
}

@(test)
test_fault_edit :: proc(t: ^testing.T) {
	fault_sweep(t, "edit", setup_rich, proc(s: ^Stream) -> Error {
		_, err := stream_edit_composer(s, edit{1, 3, "XYZ😀"}, sel{3, 99})
		return err
	}, 1)
}

@(test)
test_fault_edit_self_alias :: proc(t: ^testing.T) {
	fault_sweep(t, "edit-alias", setup_rich, proc(s: ^Stream) -> Error {
		v := stream_composer(s)
		_, err := stream_edit_composer(s, edit{0, 1, v[1:]}, sel{})
		return err
	}, 1)
}

@(test)
test_fault_submit :: proc(t: ^testing.T) {
	fault_sweep(t, "submit", setup_rich, proc(s: ^Stream) -> Error {
		_, _, err := stream_submit_composer(s)
		return err
	}, 1)
	fault_sweep(t, "submit-full-table", setup_fresh_full_table, proc(s: ^Stream) -> Error {
		_, _, err := stream_submit_composer(s)
		return err
	}, 2) // table relocation and the entry
}

@(test)
test_fault_start :: proc(t: ^testing.T) {
	fault_sweep(t, "start", setup_rich, proc(s: ^Stream) -> Error {
		_, err := stream_start_stream(s)
		return err
	}, 1)
	fault_sweep(t, "start-empty", setup_empty, proc(s: ^Stream) -> Error {
		_, err := stream_start_stream(s)
		return err
	}, 2)
}

setup_growing_append :: proc(s: ^Stream) {
	id, _ := stream_start_stream(s)
	stream_append_by_id(s, id, "0123456789abcdef") // buffer exactly full
	stream_edit_composer(s, edit{0, 0, "keep"}, sel{})
}

@(test)
test_fault_append :: proc(t: ^testing.T) {
	fault_sweep(t, "append-grow", setup_growing_append, proc(s: ^Stream) -> Error {
		v, _ := stream_entry_by_id(s, 0)
		_, err := stream_append_by_id(s, 0, v.content[2:6]) // alias of the entry itself
		return err
	}, 1)
}

@(test)
test_fault_clone :: proc(t: ^testing.T) {
	f: Fault
	s: Stream
	new_stream(&s, &f)
	defer stream_destroy(&s)
	setup_rich(&s)
	k := 0
	for {
		fc: Fault
		dst: Stream
		a := fault_make(&fc)
		fault_reset(&fc, k)
		err := stream_clone(&dst, &s, a)
		if err == .None {
			testing.expect(t, stream_equal(&s, &dst))
			stream_destroy(&dst)
			testing.expect_value(t, fc.live, 0)
			break
		}
		testing.expect_value(t, err, Error.Out_Of_Memory)
		testing.expect(t, !dst.ready)
		testing.expectf(t, fc.live == 0, "clone k=%d leaked %d", k, fc.live)
		k += 1
		if k > 100 {
			testing.expect(t, false, "clone sweep did not terminate")
			break
		}
	}
	testing.expect(t, k >= 10)
}

@(test)
test_fault_init_allocates_nothing :: proc(t: ^testing.T) {
	f: Fault
	a := fault_make(&f)
	fault_reset(&f, 0)
	s: Stream
	stream_init(&s, a)
	testing.expect_value(t, f.calls, 0)
	stream_destroy(&s)
	testing.expect_value(t, f.live, 0)
}
