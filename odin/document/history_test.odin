#+test
package document

import "core:fmt"
import "core:mem"
import "core:testing"

@(private = "file")
cursor :: proc(p: uint) -> Selection {
	return selection_cursor(p)
}

// Pushes a fresh entry; the entry is consumed.
@(private = "file")
push_new :: proc(
	t: ^testing.T,
	h: ^History,
	a: mem.Allocator,
	before, after: string,
	bsel, asel: Selection,
	loc := #caller_location,
) {
	e := entry_new(t, a, before, after, bsel, asel, loc)
	err := history_push(h, &e)
	testing.expect_value(t, err, Error.None, loc = loc)
	testing.expect(t, !e.ready, "push consumes the entry", loc = loc)
}

@(private = "file")
push_charge :: proc(t: ^testing.T, h: ^History, a: mem.Allocator, bytes: uint, loc := #caller_location) {
	e: History_Entry
	err := entry_init_with_bytes(&e, "", "", cursor(0), cursor(0), bytes, a)
	testing.expect_value(t, err, Error.None, loc = loc)
	testing.expect_value(t, history_push(h, &e), Error.None, loc = loc)
}

// Total is the exact sum of both stacks (no saturation in these scenarios).
@(private = "file")
expect_total_consistent :: proc(t: ^testing.T, h: ^History, loc := #caller_location) {
	testing.expect_value(t, history_total_bytes(h), stack_bytes(h.done) + stack_bytes(h.undone), loc = loc)
	testing.expect(t, history_total_bytes(h) <= history_budget(h), "within budget", loc = loc)
}

// ---------------------------------------------------------------------------
// Rust unit test (history.rs) with its three charges 131, 133, 135.

@(test)
test_undo_redo_roundtrip_and_budget :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	h: History
	history_init(&h, 350, a)
	defer history_destroy(&h)

	push_new(t, &h, a, "a", "ab", cursor(1), cursor(2)) // 131
	push_new(t, &h, a, "ab", "abc", cursor(2), cursor(3)) // 133
	testing.expect(t, history_total_bytes(&h) <= history_budget(&h))
	testing.expect_value(t, history_total_bytes(&h), uint(264))

	want_e2 := entry_new(t, a, "ab", "abc", cursor(2), cursor(3))
	defer entry_destroy(&want_e2)
	u: History_Entry
	found, err := history_undo(&h, &u)
	testing.expect(t, found && err == .None)
	testing.expect(t, entry_equal(&u, &want_e2))
	entry_destroy(&u)
	testing.expect_value(t, history_total_bytes(&h), uint(264)) // moves preserve the total
	r: History_Entry
	found, err = history_redo(&h, &r)
	testing.expect(t, found && err == .None)
	testing.expect(t, entry_equal(&r, &want_e2))
	entry_destroy(&r)

	// Sum would be 131 + 133 + 135 = 399 (> 350): evict only the first.
	push_new(t, &h, a, "abc", "abcd", cursor(3), cursor(4)) // 135
	testing.expect_value(t, history_total_bytes(&h), uint(268))
	testing.expect_value(t, history_undo_depth(&h), uint(2))
	testing.expect(t, history_reduced(&h))
	expect_total_consistent(t, &h)
	v0, _ := history_undo_at(&h, 0)
	v1, _ := history_undo_at(&h, 1)
	testing.expect_value(t, v0.bytes, uint(133))
	testing.expect_value(t, v1.bytes, uint(135))

	history_reset(&h)
	testing.expect_value(t, history_undo_depth(&h), uint(0))
	testing.expect_value(t, history_redo_depth(&h), uint(0))
	testing.expect_value(t, history_total_bytes(&h), uint(0))
	testing.expect(t, !history_reduced(&h))
	testing.expect_value(t, history_budget(&h), uint(350))
}

// ---------------------------------------------------------------------------
// Entries

@(test)
test_entry_constructors :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	e: History_Entry
	testing.expect_value(t, entry_init(&e, "漢", "😀", cursor(3), selection_make(4, 0), a), Error.None)
	testing.expect_value(t, e.bytes, uint(128 + 3 + 4))
	testing.expect_value(t, e.after_sel, Selection{4, 0}) // direction preserved
	c: History_Entry
	testing.expect_value(t, entry_clone(&c, &e, a), Error.None)
	testing.expect(t, entry_equal(&e, &c))
	testing.expect(t, raw_data(e.before_doc) != raw_data(c.before_doc), "clone owns its text")
	entry_destroy(&e)
	testing.expect_value(t, c.before_doc, "漢") // clone survives the original
	testing.expect_value(t, c.bytes, uint(135))
	entry_destroy(&c)
	testing.expect(t, !c.ready)

	// Explicit charges, including zero, are kept (and cloned).
	z: History_Entry
	testing.expect_value(t, entry_init_with_bytes(&z, "a", "b", cursor(0), cursor(1), 0, a), Error.None)
	testing.expect_value(t, z.bytes, uint(0))
	zc: History_Entry
	testing.expect_value(t, entry_clone(&zc, &z, a), Error.None)
	testing.expect_value(t, zc.bytes, uint(0))
	entry_destroy(&z)
	entry_destroy(&zc)

	// Empty strings allocate nothing and the charge is the bare overhead.
	em: History_Entry
	testing.expect_value(t, entry_init(&em, "", "", cursor(0), cursor(0), a), Error.None)
	testing.expect_value(t, em.bytes, uint(128))
	entry_destroy(&em)

	// Malformed UTF-8 is rejected without ownership transfer.
	bad: History_Entry
	testing.expect_value(t, entry_init(&bad, "ok", "\xff", cursor(0), cursor(0), a), Error.Invalid_Utf8)
	testing.expect(t, !bad.ready)
	testing.expect_value(t, entry_init(&bad, "\xed\xa0\x80", "ok", cursor(0), cursor(0), a), Error.Invalid_Utf8)
	testing.expect(t, !bad.ready)
}

// ---------------------------------------------------------------------------
// Push, undo, redo

@(test)
test_undo_redo_order_and_transfer :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	h: History
	history_init(&h, 10_000, a)
	defer history_destroy(&h)

	// Empty attempts: absent result, no change.
	out: History_Entry
	found, err := history_undo(&h, &out)
	testing.expect(t, !found && err == .None && !out.ready)
	found, err = history_redo(&h, &out)
	testing.expect(t, !found && err == .None && !out.ready)

	push_new(t, &h, a, "", "a", cursor(0), cursor(1))
	push_new(t, &h, a, "a", "ab", cursor(1), cursor(2))
	push_new(t, &h, a, "ab", "abc", cursor(2), cursor(3))
	total := history_total_bytes(&h)
	testing.expect_value(t, total, uint(129 + 131 + 133))

	found, err = history_undo(&h, &out)
	testing.expect(t, found && err == .None)
	testing.expect_value(t, out.after_doc, "abc")
	testing.expect_value(t, out.before_sel, Selection{2, 2})
	entry_destroy(&out)
	found, err = history_undo(&h, &out)
	testing.expect(t, found && err == .None)
	testing.expect_value(t, out.after_doc, "ab")
	entry_destroy(&out)
	testing.expect_value(t, history_undo_depth(&h), uint(1))
	testing.expect_value(t, history_redo_depth(&h), uint(2))
	testing.expect_value(t, history_total_bytes(&h), total)

	// Redo returns the most recently undone entry first.
	found, err = history_redo(&h, &out)
	testing.expect(t, found && err == .None)
	testing.expect_value(t, out.after_doc, "ab")
	entry_destroy(&out)
	testing.expect_value(t, history_undo_depth(&h), uint(2))
	testing.expect_value(t, history_redo_depth(&h), uint(1))
	expect_total_consistent(t, &h)

	// Branch after undo: push clears redo and its charge, without `reduced`.
	push_new(t, &h, a, "ab", "xy", cursor(2), cursor(2))
	testing.expect_value(t, history_redo_depth(&h), uint(0))
	testing.expect_value(t, history_undo_depth(&h), uint(3))
	testing.expect_value(t, history_total_bytes(&h), uint(129 + 131 + 132))
	testing.expect(t, !history_reduced(&h))
	expect_total_consistent(t, &h)

	// Repeated moves never change the total, budget or reduced flag.
	before := history_total_bytes(&h)
	for _ in 0 ..< 3 {
		for _ in 0 ..< 4 {
			found, err = history_undo(&h, &out)
			if found {
				entry_destroy(&out)
			}
		}
		for _ in 0 ..< 4 {
			found, err = history_redo(&h, &out)
			if found {
				entry_destroy(&out)
			}
		}
		testing.expect_value(t, history_total_bytes(&h), before)
		testing.expect_value(t, history_undo_depth(&h) + history_redo_depth(&h), uint(3))
	}
}

@(test)
test_returned_entry_is_independent :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	h: History
	history_init(&h, 10_000, a)
	push_new(t, &h, a, "before", "after", cursor(6), cursor(5))
	out: History_Entry
	found, err := history_undo(&h, &out)
	testing.expect(t, found && err == .None)
	view, ok := history_redo_at(&h, 0)
	testing.expect(t, ok)
	testing.expect(t, raw_data(view.before_doc) != raw_data(out.before_doc), "result does not alias the stack")
	testing.expect(t, raw_data(view.after_doc) != raw_data(out.after_doc))
	testing.expect(t, entry_matches_view(&out, view))
	// The view type carries no ownership: its size excludes allocator and ready.
	testing.expect(t, size_of(History_Entry_View) < size_of(History_Entry))

	// The caller's entry outlives reset and destruction of the history.
	history_reset(&h)
	testing.expect_value(t, out.before_doc, "before")
	history_destroy(&h)
	testing.expect_value(t, out.after_doc, "after")
	entry_destroy(&out)
}

@(test)
test_stack_inspection_bounds :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	h: History
	history_init(&h, 10_000, a)
	defer history_destroy(&h)
	_, ok := history_undo_at(&h, 0)
	testing.expect(t, !ok)
	_, ok = history_redo_at(&h, 0)
	testing.expect(t, !ok)
	push_new(t, &h, a, "a", "b", cursor(0), cursor(1))
	v, ok2 := history_undo_at(&h, 0)
	testing.expect(t, ok2)
	testing.expect_value(t, v.before_doc, "a")
	_, ok = history_undo_at(&h, 1)
	testing.expect(t, !ok)
	_, ok = history_undo_at(&h, max(uint))
	testing.expect(t, !ok)
}

// ---------------------------------------------------------------------------
// Budget semantics

@(test)
test_budget_exact_zero_and_oversized :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	// Equal budget fits.
	exact: History
	history_init(&exact, 131, a)
	defer history_destroy(&exact)
	push_new(t, &exact, a, "a", "ab", cursor(1), cursor(2))
	testing.expect_value(t, history_undo_depth(&exact), uint(1))
	testing.expect_value(t, history_total_bytes(&exact), uint(131))
	testing.expect(t, !history_reduced(&exact))

	// One byte less: the entry is consumed and evicted at once.
	tight: History
	history_init(&tight, 130, a)
	defer history_destroy(&tight)
	push_new(t, &tight, a, "a", "ab", cursor(1), cursor(2))
	testing.expect_value(t, history_undo_depth(&tight), uint(0))
	testing.expect_value(t, history_total_bytes(&tight), uint(0))
	testing.expect(t, history_reduced(&tight))

	// Zero budget evicts everything, zero-charge entries included.
	zero: History
	history_init(&zero, 0, a)
	defer history_destroy(&zero)
	push_new(t, &zero, a, "", "", cursor(0), cursor(0))
	testing.expect_value(t, history_undo_depth(&zero), uint(0))
	testing.expect_value(t, history_total_bytes(&zero), uint(0))
	testing.expect(t, history_reduced(&zero))

	// Zero-charge entries fit a zero budget and are never evicted.
	zc: History
	history_init(&zc, 0, a)
	defer history_destroy(&zc)
	push_charge(t, &zc, a, 0)
	push_charge(t, &zc, a, 0)
	testing.expect_value(t, history_undo_depth(&zc), uint(2))
	testing.expect(t, !history_reduced(&zc))

	// A single oversized push discards the whole old history and itself.
	big: History
	history_init(&big, 265, a)
	defer history_destroy(&big)
	push_new(t, &big, a, "a", "ab", cursor(1), cursor(2)) // 131
	push_new(t, &big, a, "b", "bc", cursor(1), cursor(2)) // 131
	testing.expect_value(t, history_total_bytes(&big), uint(262))
	out: History_Entry
	found, _ := history_undo(&big, &out) // redo holds one entry too
	testing.expect(t, found)
	entry_destroy(&out)
	push_charge(t, &big, a, 266)
	testing.expect_value(t, history_undo_depth(&big), uint(0))
	testing.expect_value(t, history_redo_depth(&big), uint(0))
	testing.expect_value(t, history_total_bytes(&big), uint(0))
	testing.expect(t, history_reduced(&big))
}

@(test)
test_reduced_is_sticky_until_reset :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	h: History
	history_init(&h, 140, a)
	defer history_destroy(&h)
	push_charge(t, &h, a, 100)
	push_charge(t, &h, a, 100) // evicts the first
	testing.expect(t, history_reduced(&h))
	out: History_Entry
	found, _ := history_undo(&h, &out)
	testing.expect(t, found)
	entry_destroy(&out)
	testing.expect(t, history_reduced(&h))
	found, _ = history_redo(&h, &out)
	testing.expect(t, found)
	entry_destroy(&out)
	push_charge(t, &h, a, 10)
	testing.expect(t, history_reduced(&h))
	history_reset(&h)
	testing.expect(t, !history_reduced(&h))
	testing.expect_value(t, history_budget(&h), uint(140))
	push_charge(t, &h, a, 10)
	testing.expect(t, !history_reduced(&h))
}

// Trim over a mixed, over-budget stack: oldest done first, then oldest undone;
// zero-charge removals still count; one compaction per stack.
@(test)
test_trim_mixed_stack :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	h: History
	history_init(&h, 1000, a)
	defer history_destroy(&h)
	push_charge(t, &h, a, 100) // A
	push_charge(t, &h, a, 0) // B
	push_charge(t, &h, a, 50) // C
	push_charge(t, &h, a, 200) // D
	out: History_Entry
	for _ in 0 ..< 2 { // undo D then C: done [A B], undone [D C]
		found, _ := history_undo(&h, &out)
		testing.expect(t, found)
		entry_destroy(&out)
	}
	testing.expect_value(t, history_undo_depth(&h), uint(2))
	testing.expect_value(t, history_redo_depth(&h), uint(2))
	testing.expect_value(t, history_total_bytes(&h), uint(350))

	h.budget = 350
	history_trim(&h)
	testing.expect(t, !history_reduced(&h), "exactly at budget changes nothing")

	h.budget = 300 // evict A (100): total 250
	history_trim(&h)
	testing.expect_value(t, history_undo_depth(&h), uint(1))
	testing.expect_value(t, history_redo_depth(&h), uint(2))
	testing.expect_value(t, history_total_bytes(&h), uint(250))
	testing.expect(t, history_reduced(&h))
	v, _ := history_undo_at(&h, 0)
	testing.expect_value(t, v.bytes, uint(0)) // B survives

	h.budget = 240 // evict B (0 charge, total stays 250), then D (200): total 50
	history_trim(&h)
	testing.expect_value(t, history_undo_depth(&h), uint(0))
	testing.expect_value(t, history_redo_depth(&h), uint(1))
	testing.expect_value(t, history_total_bytes(&h), uint(50))
	r, _ := history_redo_at(&h, 0)
	testing.expect_value(t, r.bytes, uint(50)) // C survives
	expect_total_consistent(t, &h)

	h.budget = 0
	history_trim(&h)
	testing.expect_value(t, history_redo_depth(&h), uint(0))
	testing.expect_value(t, history_total_bytes(&h), uint(0))
}

// Rust saturates: charges UINT_MAX and 1 at budget UINT_MAX leave the cached
// total saturated and skip eviction. The Lean Nat sum would exceed the budget.
@(test)
test_saturating_arithmetic :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	h: History
	history_init(&h, max(uint), a)
	defer history_destroy(&h)
	push_charge(t, &h, a, max(uint))
	push_charge(t, &h, a, 1)
	testing.expect_value(t, history_undo_depth(&h), uint(2))
	testing.expect_value(t, history_total_bytes(&h), max(uint))
	testing.expect(t, !history_reduced(&h))
	// Draining the saturated redo side subtracts saturatingly.
	out: History_Entry
	found, _ := history_undo(&h, &out)
	testing.expect(t, found)
	entry_destroy(&out)
	push_charge(t, &h, a, 5)
	testing.expect_value(t, history_redo_depth(&h), uint(0))
	testing.expect_value(t, history_total_bytes(&h), max(uint)) // MAX - 1 + 5 saturates
}

// ---------------------------------------------------------------------------
// Clone independence

@(test)
test_history_clone_is_independent :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	h: History
	history_init(&h, 400, a)
	defer history_destroy(&h)
	push_new(t, &h, a, "a", "ab", cursor(1), cursor(2))
	push_new(t, &h, a, "ab", "abc", selection_make(2, 0), cursor(3))
	out: History_Entry
	found, _ := history_undo(&h, &out)
	testing.expect(t, found)
	entry_destroy(&out)

	c: History
	testing.expect_value(t, history_clone(&c, &h, a), Error.None)
	defer history_destroy(&c)
	testing.expect(t, history_same(&h, &c))
	cv, _ := history_undo_at(&c, 0)
	hv, _ := history_undo_at(&h, 0)
	testing.expect(t, raw_data(cv.before_doc) != raw_data(hv.before_doc))

	history_reset(&h)
	testing.expect_value(t, history_undo_depth(&c), uint(1))
	testing.expect_value(t, history_redo_depth(&c), uint(1))
	testing.expect_value(t, history_total_bytes(&c), uint(264))
	cv, _ = history_undo_at(&c, 0)
	testing.expect_value(t, cv.after_doc, "ab")
}

// ---------------------------------------------------------------------------
// Live editor round trip (Lean EditorHistoryState.live_undo_redo_roundtrip)

Live :: struct {
	doc:  Document,
	sel:  Selection,
	hist: History,
}

// Prepare the edited document, the normalized selection and the snapshot, push
// it, and only then publish live state; nothing fallible remains after the push.
@(private = "file")
live_apply :: proc(l: ^Live, a: mem.Allocator, edit: Edit, next_sel: Selection) -> bool {
	next: Document
	if document_clone(&next, &l.doc, a) != .None {
		return false
	}
	applied, err := document_apply_edit(&next, edit)
	if !applied || err != .None {
		document_destroy(&next)
		return false
	}
	entry: History_Entry
	if entry_init(&entry, document_text(&l.doc), document_text(&next), l.sel, next_sel, a) != .None {
		document_destroy(&next)
		return false
	}
	if history_push(&l.hist, &entry) != .None {
		entry_destroy(&entry)
		document_destroy(&next)
		return false
	}
	document_destroy(&l.doc)
	l.doc = next
	l.sel = next_sel
	return true
}

// Stage the replacement document from the stack top before the stack transfer.
@(private = "file")
live_move :: proc(l: ^Live, a: mem.Allocator, undo: bool) -> bool {
	depth := history_undo_depth(&l.hist) if undo else history_redo_depth(&l.hist)
	if depth == 0 {
		return false
	}
	top: History_Entry_View
	if undo {
		top, _ = history_undo_at(&l.hist, depth - 1)
	} else {
		top, _ = history_redo_at(&l.hist, depth - 1)
	}
	text := top.before_doc if undo else top.after_doc
	sel := top.before_sel if undo else top.after_sel
	staged: Document
	if document_init(&staged, text, a) != .None {
		return false
	}
	out: History_Entry
	transfer := history_undo if undo else history_redo
	found, err := transfer(&l.hist, &out)
	if !found || err != .None {
		document_destroy(&staged)
		return false
	}
	entry_destroy(&out)
	document_destroy(&l.doc)
	l.doc = staged
	l.sel = sel
	return true
}

@(test)
test_live_undo_redo_roundtrip :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	l: Live
	l.doc = doc_new(t, "a漢b", a)
	defer document_destroy(&l.doc)
	l.sel = selection_make(4, 1)
	history_init(&l.hist, 10_000, a)
	defer history_destroy(&l.hist)

	start_text := "a漢b"
	start_sel := l.sel
	testing.expect(t, live_apply(&l, a, edit_make(1, 4, "😀!"), selection_make(1, 5))) // replace 漢
	after_text := "a😀!b"
	testing.expect_value(t, document_text(&l.doc), after_text)
	testing.expect_value(t, l.sel, Selection{1, 5})
	testing.expect(t, live_apply(&l, a, edit_make(0, 0, "\n"), cursor(1)))
	testing.expect_value(t, document_text(&l.doc), "\na😀!b")
	testing.expect_value(t, document_line_count(&l.doc), uint(2))

	testing.expect(t, live_move(&l, a, true))
	testing.expect_value(t, document_text(&l.doc), after_text)
	testing.expect_value(t, l.sel, Selection{1, 5})
	testing.expect(t, live_move(&l, a, true))
	testing.expect_value(t, document_text(&l.doc), start_text)
	testing.expect_value(t, l.sel, start_sel)
	testing.expect(t, !live_move(&l, a, true), "nothing left to undo")
	testing.expect(t, live_move(&l, a, false))
	testing.expect_value(t, document_text(&l.doc), after_text)
	testing.expect_value(t, l.sel, Selection{1, 5})
	testing.expect(t, live_move(&l, a, false))
	testing.expect_value(t, document_text(&l.doc), "\na😀!b")
	testing.expect_value(t, l.sel, cursor(1))
	testing.expect(t, !live_move(&l, a, false))
	expect_total_consistent(t, &l.hist)

	// The emoji starts at byte 2 after the LF and 'a'. Byte 3 is inside it.
	depth := history_undo_depth(&l.hist)
	testing.expect(t, !live_apply(&l, a, edit_make(3, 3, "x"), cursor(0)))
	testing.expect_value(t, history_undo_depth(&l.hist), depth)
	testing.expect_value(t, document_text(&l.doc), "\na😀!b")
	testing.expect_value(t, l.sel, cursor(1))
}

// ---------------------------------------------------------------------------
// Lean oracle rows (tests/lean_oracle/history_heightmap.rs `history`, 220 rows).
// The reference is the Lean model: head-first lists, exact Nat sums, dropOldest.

@(private = "file")
Ref_History :: struct {
	done:    [16]uint, // head = most recent
	nd:      int,
	undone:  [16]uint, // head = most recently undone
	nu:      int,
	budget:  uint,
	reduced: bool,
}

@(private = "file")
ref_sum :: proc(xs: []uint) -> (s: uint) {
	for x in xs {
		s += x
	}
	return
}

@(private = "file")
ref_trim :: proc(r: ^Ref_History) {
	for ref_sum(r.done[:r.nd]) + ref_sum(r.undone[:r.nu]) > r.budget {
		if r.nd > 0 {
			r.nd -= 1 // dropOldest: the last element
		} else if r.nu > 0 {
			r.nu -= 1
		} else {
			break
		}
		r.reduced = true
	}
}

@(private = "file")
ref_push_front :: proc(xs: ^[16]uint, n: ^int, v: uint) {
	for i := n^; i > 0; i -= 1 {
		xs[i] = xs[i - 1]
	}
	xs[0] = v
	n^ += 1
}

@(private = "file")
ref_pop_front :: proc(xs: ^[16]uint, n: ^int) -> uint {
	v := xs[0]
	for i in 1 ..< n^ {
		xs[i - 1] = xs[i]
	}
	n^ -= 1
	return v
}

@(test)
test_oracle_history_rows :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	seed: u64 = 0x0123_4567_89ab_cdef
	rows := 0
	for i in 0 ..< 220 {
		seed ~= seed << 13
		seed ~= seed >> 7
		seed ~= seed << 17
		budget := uint(0) if i == 0 else uint(seed % 500) + 1
		h: History
		history_init(&h, budget, a)
		ref := Ref_History {
			budget = budget,
		}
		for _ in 0 ..< 12 {
			seed ~= seed << 13
			seed ~= seed >> 7
			seed ~= seed << 17
			op: uint
			switch seed % 6 {
			case 0:
				op = 0
			case 1:
				op = 1
			case:
				op = 2 + uint((seed >> 8) % 178)
			}
			switch op {
			case 0:
				out: History_Entry
				found, err := history_undo(&h, &out)
				testing.expect_value(t, err, Error.None)
				testing.expect_value(t, found, ref.nd > 0)
				if found {
					entry_destroy(&out)
				}
				if ref.nd > 0 {
					ref_push_front(&ref.undone, &ref.nu, ref_pop_front(&ref.done, &ref.nd))
				}
			case 1:
				out: History_Entry
				found, err := history_redo(&h, &out)
				testing.expect_value(t, err, Error.None)
				testing.expect_value(t, found, ref.nu > 0)
				if found {
					entry_destroy(&out)
				}
				if ref.nu > 0 {
					ref_push_front(&ref.done, &ref.nd, ref_pop_front(&ref.undone, &ref.nu))
				}
			case:
				push_charge(t, &h, a, op)
				ref.nu = 0
				ref_push_front(&ref.done, &ref.nd, op)
				ref_trim(&ref)
			}
		}
		testing.expect_value(t, history_undo_depth(&h), uint(ref.nd))
		testing.expect_value(t, history_redo_depth(&h), uint(ref.nu))
		testing.expect_value(t, history_total_bytes(&h), ref_sum(ref.done[:ref.nd]) + ref_sum(ref.undone[:ref.nu]))
		testing.expect_value(t, history_reduced(&h), ref.reduced)
		// Orientation: this package's back of `done` is Lean's head.
		for k in 0 ..< ref.nd {
			v, ok := history_undo_at(&h, uint(ref.nd - 1 - k))
			testing.expect(t, ok)
			testing.expect_value(t, v.bytes, ref.done[k])
		}
		for k in 0 ..< ref.nu {
			v, ok := history_redo_at(&h, uint(ref.nu - 1 - k))
			testing.expect(t, ok)
			testing.expect_value(t, v.bytes, ref.undone[k])
		}
		history_destroy(&h)
		rows += 1
	}
	testing.expect_value(t, rows, 220)
}

// ---------------------------------------------------------------------------
// Allocation failure injection

@(private = "file")
build_two_one :: proc(t: ^testing.T, h: ^History, a: mem.Allocator, src_alloc: mem.Allocator) {
	// done [e1 e2], undone [e3]: built with plain pushes, then cloned so the
	// stacks have exact capacity and every later growth must allocate.
	plain: History
	history_init(&plain, 100_000, src_alloc)
	defer history_destroy(&plain)
	push_new(t, &plain, src_alloc, "a", "ab", cursor(1), selection_make(2, 1))
	push_new(t, &plain, src_alloc, "ab", "abc", cursor(2), cursor(3))
	push_new(t, &plain, src_alloc, "漢", "😀", selection_make(3, 0), cursor(4))
	out: History_Entry
	found, _ := history_undo(&plain, &out)
	testing.expect(t, found)
	entry_destroy(&out)
	testing.expect_value(t, history_clone(h, &plain, a), Error.None)
}

@(test)
test_push_failure_injection :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	ta := begin_track(&tr)
	defer end_track(t, &tr)
	fa: Fail_Alloc
	a := fail_alloc_make(&fa, ta)

	h: History
	build_two_one(t, &h, a, ta)
	defer history_destroy(&h)
	ref: History
	testing.expect_value(t, history_clone(&ref, &h, ta), Error.None)
	defer history_destroy(&ref)

	e := entry_new(t, ta, "x", "y", cursor(0), cursor(1))
	defer if e.ready {
		entry_destroy(&e)
	}
	succeeded := false
	for n in 1 ..= 6 {
		arm(&fa, n)
		err := history_push(&h, &e)
		if fa.failed {
			testing.expect_value(t, err, Error.Out_Of_Memory)
			testing.expect(t, e.ready, "caller keeps the entry on failure")
			testing.expect(t, history_same(&h, &ref), "failed push must not change the history")
		} else {
			testing.expect_value(t, err, Error.None)
			testing.expect(t, !e.ready)
			testing.expect_value(t, history_redo_depth(&h), uint(0))
			testing.expect_value(t, history_undo_depth(&h), uint(3))
			succeeded = true
			break
		}
	}
	testing.expect(t, succeeded)
}

@(test)
test_undo_redo_failure_injection :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	ta := begin_track(&tr)
	defer end_track(t, &tr)
	fa: Fail_Alloc
	a := fail_alloc_make(&fa, ta)

	for undo in ([2]bool{true, false}) {
		arm(&fa, 0) // fixture setup must not inherit the preceding injection
		h: History
		build_two_one(t, &h, a, ta)
		ref: History
		testing.expect_value(t, history_clone(&ref, &h, ta), Error.None)
		succeeded := false
		for n in 1 ..= 8 {
			arm(&fa, n)
			out: History_Entry
			found: bool
			err: Error
			if undo {
				found, err = history_undo(&h, &out)
			} else {
				found, err = history_redo(&h, &out)
			}
			if fa.failed {
				testing.expect(t, !found)
				testing.expect_value(t, err, Error.Out_Of_Memory)
				testing.expect(t, !out.ready, "no partial result")
				testing.expect(t, history_same(&h, &ref), "failed transfer must not change the history")
			} else {
				testing.expect(t, found && err == .None)
				testing.expect(t, out.ready)
				entry_destroy(&out)
				succeeded = true
				break
			}
		}
		testing.expect(t, succeeded)
		history_destroy(&h)
		history_destroy(&ref)
	}
}

@(test)
test_entry_and_clone_failure_injection :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	ta := begin_track(&tr)
	defer end_track(t, &tr)
	fa: Fail_Alloc
	a := fail_alloc_make(&fa, ta)

	succeeded := false
	for n in 1 ..= 6 {
		arm(&fa, n)
		e: History_Entry
		err := entry_init(&e, "abc", "defg", cursor(0), cursor(1), a)
		if fa.failed {
			testing.expect_value(t, err, Error.Out_Of_Memory)
			testing.expect(t, !e.ready, "no partial entry")
		} else {
			testing.expect_value(t, err, Error.None)
			entry_destroy(&e)
			succeeded = true
			break
		}
	}
	testing.expect(t, succeeded)

	src := entry_new(t, ta, "abc", "defg", cursor(0), cursor(1))
	defer entry_destroy(&src)
	succeeded = false
	for n in 1 ..= 6 {
		arm(&fa, n)
		c: History_Entry
		err := entry_clone(&c, &src, a)
		if fa.failed {
			testing.expect_value(t, err, Error.Out_Of_Memory)
			testing.expect(t, !c.ready)
		} else {
			testing.expect_value(t, err, Error.None)
			testing.expect(t, entry_equal(&c, &src))
			entry_destroy(&c)
			succeeded = true
			break
		}
	}
	testing.expect(t, succeeded)

	h: History
	build_two_one(t, &h, ta, ta)
	defer history_destroy(&h)
	succeeded = false
	for n in 1 ..= 20 {
		arm(&fa, n)
		c: History
		err := history_clone(&c, &h, a)
		if fa.failed {
			testing.expect_value(t, err, Error.Out_Of_Memory)
			testing.expect(t, !c.ready, "failed clone leaves a zeroed history")
		} else {
			testing.expect_value(t, err, Error.None)
			testing.expect(t, history_same(&c, &h))
			history_destroy(&c)
			succeeded = true
			break
		}
	}
	testing.expect(t, succeeded)
}

// ---------------------------------------------------------------------------
// Ownership guards (review findings 1 and 3). The fatal traps themselves run in
// a separate process (odin/document/guards, check.py step "guards"); here we
// check that the guards do not reject legitimate reuse.

@(test)
test_reinit_after_destroy_and_after_failed_init :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	// Destroy zeroes the owner, so it may be initialized again.
	d: Document
	testing.expect_value(t, document_init(&d, "x", a), Error.None)
	document_destroy(&d)
	testing.expect_value(t, document_init(&d, "y", a), Error.None)
	defer document_destroy(&d)

	// A failed init leaves the destination zeroed and reusable.
	bad: Document
	testing.expect_value(t, document_init(&bad, "\xff", a), Error.Invalid_Utf8)
	testing.expect(t, !bad.ready)
	testing.expect_value(t, document_init(&bad, "ok", a), Error.None)
	defer document_destroy(&bad)

	e: History_Entry
	testing.expect_value(t, entry_init(&e, "\xff", "", cursor(0), cursor(0), a), Error.Invalid_Utf8)
	testing.expect(t, !e.ready)
	testing.expect_value(t, entry_init(&e, "a", "b", cursor(0), cursor(1), a), Error.None)
	c: History_Entry
	testing.expect_value(t, entry_clone(&c, &e, a), Error.None)
	entry_destroy(&c)
	testing.expect_value(t, entry_clone(&c, &e, a), Error.None) // zeroed again after destroy
	entry_destroy(&c)
	entry_destroy(&e)

	h: History
	history_init(&h, 10, a)
	history_destroy(&h)
	history_init(&h, 20, a)
	testing.expect_value(t, history_budget(&h), uint(20))
	history_destroy(&h)
}

@(test)
test_history_default_budget :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	h: History
	history_init(&h, allocator = a)
	defer history_destroy(&h)
	testing.expect_value(t, history_budget(&h), DEFAULT_HISTORY_BYTES)
	testing.expect_value(t, DEFAULT_HISTORY_BYTES, uint(33_554_432))
}

@(test)
test_view_does_not_own_storage :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	h: History
	history_init(&h, 10_000, a)
	defer history_destroy(&h)
	push_new(t, &h, a, "a", "b", cursor(0), cursor(1))
	v, ok := history_undo_at(&h, 0)
	testing.expect(t, ok)
	// The view aliases the retained strings (borrowed, not copied) ...
	testing.expect(t, raw_data(v.before_doc) == raw_data(h.done[0].before_doc))
	// ... and an owned entry built from it is an independent copy.
	e: History_Entry
	testing.expect_value(t, entry_init(&e, v.before_doc, v.after_doc, v.before_sel, v.after_sel, a), Error.None)
	defer entry_destroy(&e)
	testing.expect(t, raw_data(e.before_doc) != raw_data(v.before_doc))
	testing.expect(t, entry_matches_view(&e, v))
}

@(test)
test_projection_retains_and_detaches :: proc(t: ^testing.T) {
 tr: mem.Tracking_Allocator
 a := begin_track(&tr)
 defer end_track(t, &tr)
 for destroy_base_first in ([2]bool{false, true}) {
  h: History
  build_two_one(t, &h, a, a)
  p: History
  testing.expect_value(t, history_clone_projection(&p, &h, a), Error.None)
  testing.expect(t, history_same(&h, &p))
  hv, _ := history_undo_at(&h, 1)
  pv, _ := history_undo_at(&p, 1)
  testing.expect(t, raw_data(hv.before_doc) == raw_data(pv.before_doc))
  out: History_Entry
  found, err := history_undo(&p, &out)
  testing.expect(t, found && err == .None)
  testing.expect(t, raw_data(out.before_doc) != raw_data(hv.before_doc), "returned entry must be independent")
  if destroy_base_first {
   history_destroy(&h)
   testing.expect_value(t, out.before_doc, "ab")
   entry_destroy(&out)
   history_destroy(&p)
  } else {
   entry_destroy(&out)
   history_destroy(&p)
   testing.expect_value(t, hv.before_doc, "ab")
   history_destroy(&h)
  }
 }
}

@(test)
test_projection_failure_and_overflow :: proc(t: ^testing.T) {
 tr: mem.Tracking_Allocator
 ta := begin_track(&tr)
 defer end_track(t, &tr)
 fa: Fail_Alloc
 a := fail_alloc_make(&fa, ta)
 h: History
 build_two_one(t, &h, ta, ta)
 defer history_destroy(&h)
 for n in 1 ..= 3 {
  arm(&fa, n)
  p: History
  err := history_clone_projection(&p, &h, a)
  if fa.failed {
   testing.expect_value(t, err, Error.Out_Of_Memory)
   testing.expect(t, !p.ready)
  } else {
   testing.expect_value(t, err, Error.None)
   history_destroy(&p)
  }
  testing.expect_value(t, h.done[0].payload.refs, uint(1))
  testing.expect_value(t, h.undone[0].payload.refs, uint(1))
 }
 h.undone[0].payload.refs = max(uint)
 p: History
 testing.expect_value(t, history_clone_projection(&p, &h, ta), Error.Overflow)
 testing.expect(t, !p.ready)
 testing.expect_value(t, h.done[0].payload.refs, uint(1))
 h.undone[0].payload.refs = 1
}

@(test)
test_shared_pop_storage_rollback :: proc(t: ^testing.T) {
 tr: mem.Tracking_Allocator
 ta := begin_track(&tr)
 defer end_track(t, &tr)
 for undo in ([2]bool{true, false}) {
  coverage: [8]bool
  for n in 1 ..= 8 {
   fa: Fail_Alloc
   a := fail_alloc_make(&fa, ta)
   base: History
   build_two_one(t, &base, ta, ta)
   p: History
   testing.expect_value(t, history_clone_projection(&p, &base, a), Error.None)
   ref: History
   testing.expect_value(t, history_clone(&ref, &p, ta), Error.None)
   // lifetime: p owns both stack buffers until its destruction.
   src := &p.done if undo else &p.undone
   dst := &p.undone if undo else &p.done
   if !testing.expect(t, len(src^) > 0 && len(dst^) == cap(dst^) && len(base.done) == len(p.done) && len(base.undone) == len(p.undone), "fixture stacks") {
    history_destroy(&ref); history_destroy(&p); history_destroy(&base)
    continue
   }
   if !testing.expect(t, src^[len(src^)-1].payload != nil && len(ref.done) == len(p.done) && len(ref.undone) == len(p.undone), "fixture payload and snapshot") {
    history_destroy(&ref); history_destroy(&p); history_destroy(&base)
    continue
   }
   testing.expect_value(t, src^[len(src^)-1].payload.refs, uint(2))
   src_ptr, dst_ptr := raw_data(src^), raw_data(dst^)
   src_cap, dst_cap := cap(src^), cap(dst^)
   src_len, dst_len := len(src^), len(dst^)
   // lifetime: base retains the original payload across this operation.
   original := src^[src_len-1].payload
   testing.expect(t, len(original.before_doc) > 0 && len(original.after_doc) > 0)
   arm(&fa, n)
   out: History_Entry
   found: bool
   err: Error
   if undo {found, err = history_undo(&p, &out)} else {found, err = history_redo(&p, &out)}
   site := "opposite clone" if n <= 3 else ("detachment" if n <= 6 else ("reserve" if n == 7 else "success"))
   fmt.printf("undo=%v fault=%d calls=%d site=%s failed=%v found=%v error=%v\n", undo, n, fa.calls, site, fa.failed, found, err)
   coverage[n-1] = (fa.failed && fa.calls == n && !found && err == .Out_Of_Memory) if n <= 7 else (!fa.failed && fa.calls == 7 && found && err == .None)
   if fa.failed {
    testing.expect(t, !found && err == .Out_Of_Memory && !out.ready)
    testing.expect(t, out.payload == nil && out.allocator.procedure == nil && out.allocator.data == nil && out.before_doc == "" && out.after_doc == "" && out.before_sel == (Selection{}) && out.after_sel == (Selection{}) && out.bytes == 0, "failure returns a zero entry")
    testing.expect(t, history_same(&p, &ref))
    testing.expect(t, raw_data(src^) == src_ptr && raw_data(dst^) == dst_ptr, "failed transfer preserves backing addresses")
    testing.expect(t, cap(src^) == src_cap && cap(dst^) == dst_cap, "failed transfer preserves capacities")
    testing.expect(t, len(src^) == src_len && len(dst^) == dst_len)
    for entry, i in p.done {
     testing.expect(t, i < len(base.done) && entry.payload != nil && entry.payload == base.done[i].payload && entry.payload.refs == 2)
    }
    for entry, i in p.undone {
     testing.expect(t, i < len(base.undone) && entry.payload != nil && entry.payload == base.undone[i].payload && entry.payload.refs == 2)
    }
    arm(&fa, 0)
    if undo {found, err = history_undo(&p, &out)} else {found, err = history_redo(&p, &out)}
    testing.expect(t, found && err == .None)
   } else {
    testing.expect(t, found && err == .None)
   }
   testing.expect(t, found && err == .None && out.ready && out.payload != nil, "successful transfer owns a payload")
   if out.ready && out.payload != nil && len(src^) == src_len-1 && len(dst^) == dst_len + 1 && dst^[dst_len].payload != nil {
    opposite := dst^[len(dst^)-1]
    snapshot_src := &ref.done if undo else &ref.undone
    snapshot_dst := &ref.undone if undo else &ref.done
    expected := &snapshot_src^[src_len-1]
    testing.expect(t, entry_equal(&out, expected) && entry_equal(&opposite, expected))
    testing.expect(t, len(src^) == src_len-1 && p.budget == ref.budget && p.total == ref.total && p.reduced == ref.reduced)
    base_src := &base.done if undo else &base.undone
    base_dst := &base.undone if undo else &base.done
    for i in 0 ..< src_len-1 {
     testing.expect(t, entry_equal(&src^[i], &snapshot_src^[i]) && src^[i].payload != nil && src^[i].payload == base_src^[i].payload && src^[i].payload.refs == 2)
    }
    for i in 0 ..< dst_len {
     testing.expect(t, entry_equal(&dst^[i], &snapshot_dst^[i]) && dst^[i].payload != nil && dst^[i].payload == base_dst^[i].payload && dst^[i].payload.refs == 2)
    }
    testing.expect_value(t, original.refs, uint(1))
    testing.expect(t, out.payload != original && opposite.payload != original && out.payload != opposite.payload)
    testing.expect(t, raw_data(out.before_doc) != raw_data(original.before_doc) && raw_data(out.before_doc) != raw_data(opposite.before_doc))
    testing.expect(t, raw_data(out.after_doc) != raw_data(original.after_doc) && raw_data(out.after_doc) != raw_data(opposite.after_doc))
    testing.expect(t, raw_data(opposite.before_doc) != raw_data(original.before_doc) && raw_data(opposite.after_doc) != raw_data(original.after_doc))
    if n % 2 == 0 {
     history_destroy(&base)
     history_destroy(&p)
    } else {
     history_destroy(&p)
     history_destroy(&base)
    }
    testing.expect(t, out.before_doc == expected.before_doc && out.after_doc == expected.after_doc)
    entry_destroy(&out)
   } else {
    testing.expect(t, false, "successful transfer has valid stacks and payloads")
    entry_destroy(&out)
    history_destroy(&p)
    history_destroy(&base)
   }
   history_destroy(&ref)
  }
  for covered, i in coverage {
   testing.expectf(t, covered, "undo=%v fault=%d was not covered", undo, i+1)
  }
 }
}

// ---------------------------------------------------------------------------
// Eviction cost and behaviour after the oldest entries have gone

// The sequence number of an entry travels in its selection.
@(private = "file")
push_numbered :: proc(t: ^testing.T, h: ^History, a: mem.Allocator, number: uint, bytes: uint = 10) {
	e: History_Entry
	testing.expect_value(t, entry_init_with_bytes(&e, "before", "after", cursor(number), cursor(number), bytes, a), Error.None)
	testing.expect_value(t, history_push(h, &e), Error.None)
}

@(private = "file")
expect_numbers :: proc(t: ^testing.T, h: ^History, done_from, done_count, redo_count: uint, loc := #caller_location) {
	testing.expect_value(t, history_undo_depth(h), done_count, loc = loc)
	testing.expect_value(t, history_redo_depth(h), redo_count, loc = loc)
	for i in 0 ..< done_count {
		v, ok := history_undo_at(h, i)
		testing.expect(t, ok && v.after_sel.head == done_from + i && v.after_doc == "after", loc = loc)
	}
	for i in 0 ..< redo_count {
		// The redo stack is oldest first: its back is the next one after the newest done.
		v, ok := history_redo_at(h, i)
		testing.expect(t, ok && v.after_sel.head == done_from + done_count + redo_count - 1 - i, loc = loc)
	}
	_, past := history_undo_at(h, done_count)
	testing.expect(t, !past, loc = loc)
	testing.expect_value(t, history_total_bytes(h), 10 * (done_count + redo_count), loc = loc)
}

@(test)
eviction_relocations_stay_linear :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	for n in ([]uint{64, 128, 256}) {
		h: History
		history_init(&h, 10 * n, a)
		defer history_destroy(&h)
		history_relocated = 0
		for i in 0 ..< 5 * n {
			push_numbered(t, &h, a, i)
		}
		testing.expectf(t, history_relocated <= int(8 * 5 * n), "capacity %d: %d records moved by %d pushes", n, history_relocated, 5 * n)
		expect_numbers(t, &h, 4 * n, n, 0)
	}
}

@(test)
evicted_front_keeps_views_clones_and_pops :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	for extra in uint(0) ..< 12 {
		h: History
		history_init(&h, 50, a)
		defer history_destroy(&h)
		for i in 0 ..< 5 + extra {
			push_numbered(t, &h, a, i)
		}
		expect_numbers(t, &h, extra, 5, 0)
		for _ in 0 ..< 2 {
			out: History_Entry
			found, err := history_undo(&h, &out)
			testing.expect(t, found && err == .None)
			entry_destroy(&out)
		}
		expect_numbers(t, &h, extra, 3, 2)
		deep, projection: History
		testing.expect_value(t, history_clone(&deep, &h, a), Error.None)
		testing.expect_value(t, history_clone_projection(&projection, &h, a), Error.None)
		expect_numbers(t, &deep, extra, 3, 2)
		expect_numbers(t, &projection, extra, 3, 2)
		// A pop of a shared payload detaches it and leaves the other holder intact.
		out: History_Entry
		found, err := history_undo(&projection, &out)
		testing.expect(t, found && err == .None && out.after_sel.head == extra + 2)
		entry_destroy(&out)
		expect_numbers(t, &projection, extra, 2, 3)
		expect_numbers(t, &h, extra, 3, 2)
		history_destroy(&projection)
		history_destroy(&deep)
		// A smaller budget evicts the done front, then the redo front.
		h.budget = 10
		history_trim(&h)
		testing.expect_value(t, history_undo_depth(&h), uint(0))
		testing.expect_value(t, history_redo_depth(&h), uint(1))
		last, ok := history_redo_at(&h, 0)
		testing.expect(t, ok && last.after_sel.head == extra + 3)
		redone: History_Entry
		found, err = history_redo(&h, &redone)
		testing.expect(t, found && err == .None && redone.after_sel.head == extra + 3)
		entry_destroy(&redone)
		testing.expect_value(t, history_undo_depth(&h), uint(1))
		history_reset(&h)
		testing.expect(t, history_total_bytes(&h) == 0 && !history_reduced(&h) && history_undo_depth(&h) == 0)
		push_numbered(t, &h, a, 0)
		expect_numbers(t, &h, 0, 1, 0)
	}
}

// The preflight agrees with an ordinary push for every mix of charges, saturation included.
@(test)
preflight_agrees_with_push :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	values := [?]uint{0, 1, 10, max(uint) / 2, max(uint) - 1, max(uint)}
	evicted, kept := 0, 0
	for budget in values {
		for first in values {
			for second in values {
				for charge in values {
					for undo in ([2]bool{false, true}) {
						h: History
						history_init(&h, max(uint), a)
						defer history_destroy(&h)
						push_numbered(t, &h, a, 1, first)
						push_numbered(t, &h, a, 2, second)
						if undo {
							out: History_Entry
							_, err := history_undo(&h, &out)
							testing.expect_value(t, err, Error.None)
							entry_destroy(&out)
						}
						h.budget = budget
						pushed: History
						testing.expect_value(t, history_clone(&pushed, &h, a), Error.None)
						defer history_destroy(&pushed)
						push_numbered(t, &pushed, a, 3, charge)
						depth := history_undo_depth(&pushed)
						retained := false
						if depth > 0 {
							v, _ := history_undo_at(&pushed, depth - 1)
							retained = v.after_sel.head == 3
						}
						would := history_push_would_evict(&h, charge)
						if !testing.expectf(t, would == !retained, "budget %d stacks %d %d charge %d undo %v", budget, first, second, charge, undo) {return}
						if !would {
							kept += 1
							continue
						}
						evicted += 1
						history_push_evicted(&h, charge)
						testing.expect_value(t, history_total_bytes(&h), history_total_bytes(&pushed))
						testing.expect_value(t, history_reduced(&h), history_reduced(&pushed))
						testing.expect_value(t, history_undo_depth(&h), depth)
						testing.expect_value(t, history_redo_depth(&h), history_redo_depth(&pushed))
					}
				}
			}
		}
	}
	testing.expect(t, evicted > 0 && kept > 0)
}
