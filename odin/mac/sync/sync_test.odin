#+test
package emaki_sync

import "core:mem"
import "core:testing"
import "core:unicode/utf8"
import "../../document"
import "../../editor"
import ime "../../../vendor/gekko/ime"
import text "../../../vendor/gekko/text"

// ---- fixture ------------------------------------------------------------------------

Failing :: struct {
	inner:     mem.Allocator,
	countdown: int, // negative: never fail
	failures:  int,
}

failing_allocator :: proc(f: ^Failing) -> mem.Allocator {
	return mem.Allocator{procedure = failing_proc, data = f}
}

failing_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	f := (^Failing)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.countdown == 0 {
			f.failures += 1
			return nil, .Out_Of_Memory
		}
		if f.countdown > 0 {
			f.countdown -= 1
		}
	}
	return f.inner.procedure(f.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

Fixture :: struct {
	eng:  editor.Engine,
	sess: ime.Session,
	s:    Sync,
	up:   bool,
}

fx_init :: proc(f: ^Fixture, src: string, anchor, head: uint, allocator := context.allocator) -> bool {
	f^ = {}
	if editor.engine_init(&f.eng, src, editor.config_default(), context.allocator) != .None {
		return false
	}
	editor.engine_set_selection(&f.eng, document.Selection{anchor, head})
	init(&f.s, &f.eng, &f.sess, nil, nil, allocator)
	if start(&f.s, {}) != .None {
		editor.engine_destroy(&f.eng)
		f^ = {}
		return false
	}
	f.up = true
	return true
}

fx_destroy :: proc(f: ^Fixture) {
	if !f.up {
		return
	}
	ime.session_destroy(&f.sess)
	destroy(&f.s)
	editor.engine_destroy(&f.eng)
	f^ = {}
}

doc_of :: proc(f: ^Fixture) -> string {
	return editor.engine_text(&f.eng)
}

// The session must always show exactly the engine's projection when idle.
synced :: proc(f: ^Fixture) -> bool {
	if composing(&f.s) {
		return true
	}
	p := project(&f.eng)
	v := ime.session_read(&f.sess)
	d := doc_of(f)
	return v.text == d[p.base:p.base + p.length] && v.sel_lo == p.sel_lo && v.sel_hi == p.sel_hi
}

// ---- offsets -----------------------------------------------------------------------

@(test)
test_unit_scan_example :: proc(t: ^testing.T) {
	line := "a😀猫"
	cases := [?]struct {
		units: int,
		bytes: int,
		ok:    bool,
	}{{0, 0, true}, {1, 1, true}, {2, 0, false}, {3, 5, true}, {4, 8, true}, {5, 0, false}, {-1, 0, false}}
	for c in cases {
		b, ok := byte_of_unit(line, c.units)
		testing.expectf(t, ok == c.ok, "units %d ok %v", c.units, ok)
		if c.ok {
			testing.expectf(t, b == c.bytes, "units %d bytes %d", c.units, b)
			u, uok := unit_of_byte(line, b)
			testing.expect(t, uok && u == c.units)
		}
	}
	_, mid := unit_of_byte(line, 2) // inside the 4-byte scalar
	testing.expect(t, !mid)
}

@(test)
test_native_range_with_base :: proc(t: ^testing.T) {
	doc := "é\na😀猫"
	line := doc[3:]
	tab: text.Index_Table
	testing.expect_value(t, text.index_table_init(&tab, line), text.Error.None)
	defer text.index_table_destroy(&tab)
	want := [?]uint{3, 4, 8, 11}
	units := [?]uint{0, 1, 3, 4}
	for u, i in units {
		from, to, err := doc_range_of_native(&tab, ime.Range{u, 0}, 3, len(line), len(doc))
		testing.expect_value(t, err, Range_Error.None)
		testing.expect_value(t, from, want[i])
		testing.expect_value(t, to, want[i])
		// every accepted unit agrees with the independent scalar scan
		b, ok := byte_of_unit(line, int(u))
		testing.expect(t, ok && uint(3 + b) == from)
	}
	_, _, err := doc_range_of_native(&tab, ime.Range{2, 0}, 3, len(line), len(doc))
	testing.expect_value(t, err, Range_Error.Native) // inside the pair
	_, _, err = doc_range_of_native(&tab, ime.MISSING, 3, len(line), len(doc))
	testing.expect_value(t, err, Range_Error.Missing)
	_, _, err = doc_range_of_native(&tab, ime.Range{ime.NOT_FOUND, 0}, 3, len(line), len(doc))
	testing.expect_value(t, err, Range_Error.Missing)
	_, _, err = doc_range_of_native(&tab, ime.Range{max(uint), 0}, 3, len(line), len(doc))
	testing.expect_value(t, err, Range_Error.Native)
	_, _, err = doc_range_of_native(&tab, ime.Range{1, max(uint)}, 3, len(line), len(doc))
	testing.expect_value(t, err, Range_Error.Native) // wrapping length
	_, _, err = doc_range_of_native(&tab, ime.Range{0, 5}, 3, len(line), len(doc))
	testing.expect_value(t, err, Range_Error.Native)
	// geometry: base beyond the document or a segment longer than the remainder
	_, _, err = doc_range_of_native(&tab, ime.Range{0, 1}, 4, len(line), len(doc))
	testing.expect_value(t, err, Range_Error.Geometry)
	_, _, err = doc_range_of_native(&tab, ime.Range{0, 1}, 12, len(line), len(doc))
	testing.expect_value(t, err, Range_Error.Geometry)
	// reversed local endpoints are never produced by a range, but the checked helper refuses
	_, _, err = local_to_doc(5, 3, 0, 8, 8)
	testing.expect_value(t, err, Range_Error.Geometry)
	_, _, err = local_to_doc(0, 1, max(int), 1, max(int))
	testing.expect_value(t, err, Range_Error.Geometry)
}

@(test)
test_scan_combining_tabs_and_empty :: proc(t: ^testing.T) {
	line := "é\tx" // combining mark: two scalars
	for u in 0 ..= utf8.rune_count(line) {
		b, ok := byte_of_unit(line, u)
		testing.expect(t, ok)
		back, bok := unit_of_byte(line, b)
		testing.expect(t, bok && back == u)
	}
	_, ok := byte_of_unit("", 0)
	testing.expect(t, ok)
	_, ok = byte_of_unit("", 1)
	testing.expect(t, !ok)
}

@(test)
test_segments :: proc(t: ^testing.T) {
	doc := "ab\r\ncd"
	// row 0 is "ab\r" [0,3)
	sb, se := segment_around(doc, 2, 0, 3)
	testing.expect_value(t, sb, 0)
	testing.expect_value(t, se, 2) // stops before a break at the caret
	sb, se = segment_around(doc, 3, 0, 3)
	testing.expect_value(t, sb, 3) // starts after the preceding break
	testing.expect_value(t, se, 3)
	iso := "a\rb"
	sb, se = segment_around(iso, 0, 0, 3)
	testing.expect_value(t, [2]int{sb, se}, [2]int{0, 1})
	sb, se = segment_around(iso, 1, 0, 3)
	testing.expect_value(t, [2]int{sb, se}, [2]int{0, 1})
	sb, se = segment_around(iso, 2, 0, 3)
	testing.expect_value(t, [2]int{sb, se}, [2]int{2, 3})
	// tabs stay literal; NEL and LS break
	mixed := "x\ty\u0085z"
	sb, se = segment_around(mixed, 1, 0, len(mixed))
	testing.expect_value(t, [2]int{sb, se}, [2]int{0, 3})
	// empty row
	sb, se = segment_around("", 0, 0, 0)
	testing.expect_value(t, [2]int{sb, se}, [2]int{0, 0})
}

@(test)
test_projection_ordinary_and_cross_row :: proc(t: ^testing.T) {
	f: Fixture
	if !testing.expect(t, fx_init(&f, "ab\ncd", 1, 4)) {
		return
	}
	defer fx_destroy(&f)
	p := project(&f.eng)
	// head 4 is in row 1 ("cd" at [3,5)); the anchor is outside, so the caret collapses
	testing.expect_value(t, [3]int{p.base, p.length, p.sel_lo}, [3]int{3, 2, 1})
	testing.expect_value(t, p.sel_hi, 1)
	testing.expect_value(t, f.eng.selection, document.Selection{1, 4}) // engine keeps both
	testing.expect(t, synced(&f))
	// the LF belongs to the row for a caret
	editor.engine_set_selection(&f.eng, document.Selection{2, 2})
	p = project(&f.eng)
	testing.expect_value(t, [3]int{p.base, p.length, p.sel_lo}, [3]int{0, 2, 2})
}

// ---- transactions ------------------------------------------------------------------

@(test)
test_mark_commit_undo_utf16_and_history :: proc(t: ^testing.T) {
	f: Fixture
	if !testing.expect(t, fx_init(&f, "a😀b", 1, 5)) {
		return
	}
	defer fx_destroy(&f)
	err, ok := native_mark(&f.s, "猫", ime.Range{1, 0}, ime.MISSING)
	testing.expect_value(t, err, ime.Error.None)
	testing.expect(t, ok)
	testing.expect_value(t, doc_of(&f), "a猫b")
	r, present := editor.engine_composition(&f.eng)
	testing.expect(t, present)
	testing.expect_value(t, r, document.Range{1, 4})
	testing.expect(t, f.s.rb.active)
	testing.expect_value(t, string(f.s.rb.orig), "a😀b")
	testing.expect_value(t, f.eng.revision, u64(1))
	testing.expect_value(t, document.history_undo_depth(&f.eng.history), uint(1))

	err, ok = native_insert(&f.s, "犬", ime.MISSING)
	testing.expect_value(t, err, ime.Error.None)
	testing.expect(t, ok)
	testing.expect_value(t, doc_of(&f), "a犬b")
	_, present = editor.engine_composition(&f.eng)
	testing.expect(t, !present)
	testing.expect(t, !f.s.rb.active)
	testing.expect_value(t, f.eng.revision, u64(2))
	testing.expect(t, synced(&f))

	applied, eerr := editor.engine_undo(&f.eng)
	testing.expect(t, applied && eerr == .None)
	testing.expect_value(t, doc_of(&f), "a猫b")
	testing.expect(t, after_restore(&f.s))
	_, present = editor.engine_composition(&f.eng)
	testing.expect(t, !present)
	testing.expect(t, synced(&f))
	testing.expect(t, !composing(&f.s))
}

@(test)
test_empty_mark_and_unmark :: proc(t: ^testing.T) {
	f: Fixture
	if !testing.expect(t, fx_init(&f, "abc", 1, 2)) {
		return
	}
	defer fx_destroy(&f)
	// an empty mark deletes the target and ends the composition
	err, ok := native_mark(&f.s, "", ime.MISSING, ime.MISSING)
	testing.expect(t, err == .None && ok)
	testing.expect_value(t, doc_of(&f), "ac")
	testing.expect(t, !composing(&f.s) && !f.s.rb.active)
	// unmark keeps bytes and clears metadata only
	err, ok = native_mark(&f.s, "ZZ", ime.MISSING, ime.MISSING)
	testing.expect(t, err == .None && ok)
	testing.expect_value(t, doc_of(&f), "aZZc")
	rev := f.eng.revision
	err, ok = native_unmark(&f.s)
	testing.expect(t, err == .None && ok)
	testing.expect_value(t, doc_of(&f), "aZZc")
	testing.expect_value(t, f.eng.revision, rev)
	_, present := editor.engine_composition(&f.eng)
	testing.expect(t, !present && !f.s.rb.active)
	testing.expect(t, synced(&f))
}

@(test)
test_explicit_range_wins_over_mark :: proc(t: ^testing.T) {
	f: Fixture
	if !testing.expect(t, fx_init(&f, "abcd", 1, 1)) {
		return
	}
	defer fx_destroy(&f)
	err, ok := native_mark(&f.s, "XY", ime.MISSING, ime.MISSING)
	testing.expect(t, err == .None && ok)
	testing.expect_value(t, doc_of(&f), "aXYbcd")
	// explicit retarget outside the mark: replace "cd" (units 4..6)
	err, ok = native_mark(&f.s, "Q", ime.MISSING, ime.Range{4, 2})
	testing.expect(t, err == .None && ok)
	testing.expect_value(t, doc_of(&f), "aXYbQ")
	testing.expect_value(t, f.s.rb.end, 5)
	// cancel restores the whole original span
	err, ok = native_cancel(&f.s)
	testing.expect(t, err == .None && ok)
	testing.expect_value(t, doc_of(&f), "abcd")
	testing.expect_value(t, f.eng.selection, document.Selection{1, 1})
	testing.expect(t, synced(&f))
}

@(test)
test_cross_row_replacement_removes_lf_once :: proc(t: ^testing.T) {
	f: Fixture
	if !testing.expect(t, fx_init(&f, "ab\ncd\nef", 1, 7)) {
		return
	}
	defer fx_destroy(&f)
	err, ok := native_insert(&f.s, "X", ime.MISSING)
	testing.expect(t, err == .None && ok)
	testing.expect_value(t, doc_of(&f), "aXf")
	testing.expect_value(t, f.eng.selection, document.Selection{2, 2})
	testing.expect_value(t, document.history_undo_depth(&f.eng.history), uint(1))
	testing.expect(t, synced(&f))
	// the reverse direction behaves the same
	fx_destroy(&f)
	if !testing.expect(t, fx_init(&f, "ab\ncd\nef", 7, 1)) {
		return
	}
	err, ok = native_insert(&f.s, "X", ime.MISSING)
	testing.expect(t, err == .None && ok)
	testing.expect_value(t, doc_of(&f), "aXf")
}

@(test)
test_cancel_across_reversed_rows :: proc(t: ^testing.T) {
	f: Fixture
	src := "ab\ncd\nef"
	if !testing.expect(t, fx_init(&f, src, 7, 1)) {
		return
	}
	defer fx_destroy(&f)
	err, ok := native_mark(&f.s, "X", ime.Range{1, 0}, ime.MISSING)
	testing.expect(t, err == .None && ok)
	testing.expect_value(t, doc_of(&f), "aXf")
	testing.expect(t, f.s.rb.active)
	testing.expect_value(t, string(f.s.rb.orig), src)
	err, ok = native_cancel(&f.s)
	testing.expect(t, err == .None && ok)
	testing.expect_value(t, doc_of(&f), src)
	testing.expect_value(t, f.eng.selection, document.Selection{7, 1})
	testing.expect(t, !f.s.rb.active)
	_, present := editor.engine_composition(&f.eng)
	testing.expect(t, !present)
	// the cancellation is a compensating edit: two entries, none discarded
	testing.expect_value(t, document.history_undo_depth(&f.eng.history), uint(2))
	testing.expect_value(t, document.history_redo_depth(&f.eng.history), uint(0))
	testing.expect(t, synced(&f))
}

@(test)
test_rejected_range_changes_neither_side :: proc(t: ^testing.T) {
	f: Fixture
	if !testing.expect(t, fx_init(&f, "a😀b", 0, 0)) {
		return
	}
	defer fx_destroy(&f)
	rev := f.eng.revision
	hooks := f.s.stats.hooks
	live := ime.session_read(&f.sess).text
	// unit 2 splits the surrogate pair
	err, ok := native_mark(&f.s, "x", ime.MISSING, ime.Range{2, 0})
	testing.expect_value(t, err, ime.Error.Invalid_Range)
	testing.expect(t, !ok)
	err, ok = native_insert(&f.s, "x", ime.Range{ime.NOT_FOUND - 1, 0})
	testing.expect_value(t, err, ime.Error.Invalid_Range)
	testing.expect_value(t, f.eng.revision, rev)
	testing.expect_value(t, f.s.stats.hooks, hooks)
	testing.expect_value(t, ime.session_read(&f.sess).text, live)
	testing.expect_value(t, doc_of(&f), "a😀b")
	testing.expect(t, !f.s.rb.active && f.s.stage.orig == nil)
	testing.expect_value(t, f.s.fault, Fault.None)
	testing.expect(t, synced(&f))
}

@(test)
test_stage_allocation_failure_is_not_a_range_error :: proc(t: ^testing.T) {
	fa := Failing {
		inner     = context.allocator,
		countdown = -1,
	}
	f: Fixture
	if !testing.expect(t, fx_init(&f, "abc", 1, 2, failing_allocator(&fa))) {
		return
	}
	defer fx_destroy(&f)
	fa.countdown = 0
	berr := begin_native(&f.s, .Mark, ime.MISSING)
	testing.expect_value(t, berr, Native_Error.Allocation)
	fa.countdown = -1
	testing.expect(t, !f.s.in_native)
	testing.expect_value(t, f.eng.revision, u64(0))
	testing.expect_value(t, doc_of(&f), "abc")
	testing.expect(t, f.s.stage.orig == nil && !f.s.rb.active)
	// the same input succeeds once memory returns
	err, ok := native_mark(&f.s, "Z", ime.MISSING, ime.MISSING)
	testing.expect(t, err == .None && ok)
	testing.expect_value(t, doc_of(&f), "aZc")
}

@(test)
test_engine_failure_latches_and_repairs :: proc(t: ^testing.T) {
	f: Fixture
	if !testing.expect(t, fx_init(&f, "abc", 1, 1)) {
		return
	}
	defer fx_destroy(&f)
	f.eng.revision = max(u64) // the engine refuses every edit with Overflow
	err, ok := native_insert(&f.s, "x", ime.MISSING)
	testing.expect_value(t, err, ime.Error.None) // the session itself accepted it
	testing.expect(t, !ok) // but the transaction is not reported as synchronized
	testing.expect_value(t, doc_of(&f), "abc")
	testing.expect_value(t, f.s.fault, Fault.None) // repaired
	testing.expect_value(t, f.s.stats.repairs, 1)
	testing.expect(t, !f.s.dead)
	testing.expect(t, synced(&f))
	testing.expect_value(t, ime.session_read(&f.sess).text, "abc")
}

@(test)
test_hook_outside_transaction_is_a_fault :: proc(t: ^testing.T) {
	f: Fixture
	if !testing.expect(t, fx_init(&f, "abc", 1, 1)) {
		return
	}
	defer fx_destroy(&f)
	// A mutation that bypasses the wrapper cannot reach the engine.
	testing.expect_value(t, ime.insert_text(&f.sess, "x", ime.MISSING), ime.Error.None)
	testing.expect_value(t, f.s.fault, Fault.Reentry)
	testing.expect_value(t, doc_of(&f), "abc")
	// the next transaction repairs the divergence before it dispatches
	err, ok := native_insert(&f.s, "y", ime.MISSING)
	testing.expect(t, err == .None && ok)
	testing.expect_value(t, doc_of(&f), "aybc")
	testing.expect(t, synced(&f))
}

@(test)
test_paste_replaces_ordered_selection_once :: proc(t: ^testing.T) {
	f: Fixture
	if !testing.expect(t, fx_init(&f, "ab", 2, 0)) {
		return
	}
	defer fx_destroy(&f)
	testing.expect_value(t, replace_selection(&f.s, "x\r\ny", .Input_Paste), Replace_Error.None)
	testing.expect_value(t, doc_of(&f), "x\r\ny")
	testing.expect_value(t, f.eng.selection, document.Selection{4, 4})
	testing.expect_value(t, document.history_undo_depth(&f.eng.history), uint(1))
	testing.expect(t, synced(&f))
	// the head is on row 1 after the LF
	testing.expect_value(t, ime.session_read(&f.sess).text, "y")
}

@(test)
test_selection_only_reproject_is_cheap :: proc(t: ^testing.T) {
	f: Fixture
	if !testing.expect(t, fx_init(&f, "abcdef", 0, 0)) {
		return
	}
	defer fx_destroy(&f)
	resets := f.s.stats.resets
	for i in 0 ..< 5 {
		editor.engine_set_selection(&f.eng, document.Selection{uint(i), uint(i + 1)})
		testing.expect(t, resync(&f.s))
	}
	testing.expect_value(t, f.s.stats.resets, resets) // no session rebuild
	testing.expect_value(t, f.s.stats.selects, 5)
	testing.expect(t, synced(&f))
}

Command_Count :: struct {
	n: int,
}

count_command_hook :: proc(user: rawptr, sel: rawptr) -> bool {
	c := (^Command_Count)((^Sync)(user).owner)
	c.n += 1
	return true
}

@(test)
test_native_command_escape_cancels_a_mark :: proc(t: ^testing.T) {
	f: Fixture
	if !testing.expect(t, fx_init(&f, "abc", 1, 2)) {
		return
	}
	defer fx_destroy(&f)
	err, ok := native_mark(&f.s, "ZZ", ime.MISSING, ime.MISSING)
	testing.expect(t, err == .None && ok)
	testing.expect_value(t, doc_of(&f), "aZZc")
	sel_token: int
	handled, cok := native_command(&f.s, rawptr(&sel_token), true)
	testing.expect(t, handled && cok, "Escape while composing is handled as a cancel")
	testing.expect_value(t, doc_of(&f), "abc")
	testing.expect(t, !composing(&f.s) && !f.s.rb.active)
	testing.expect(t, synced(&f))
}

@(test)
test_native_command_idle_escape_and_selector_forwarding :: proc(t: ^testing.T) {
	f: Fixture
	if !testing.expect(t, fx_init(&f, "abc", 1, 1)) {
		return
	}
	defer fx_destroy(&f)
	counter: Command_Count
	f.s.owner = &counter
	f.sess.hooks.command = count_command_hook
	sel_token: int
	rev := f.eng.revision
	// Idle Escape is not a cancel: it is forwarded like any other selector.
	handled, ok := native_command(&f.s, rawptr(&sel_token), true)
	testing.expect(t, handled && ok)
	testing.expect_value(t, counter.n, 1)
	handled, ok = native_command(&f.s, rawptr(&sel_token), false)
	testing.expect(t, handled && ok)
	testing.expect_value(t, counter.n, 2)
	// A nil selector is never forwarded.
	handled, ok = native_command(&f.s, nil, false)
	testing.expect(t, !handled)
	testing.expect_value(t, counter.n, 2)
	// Forwarding does not touch the document.
	testing.expect_value(t, f.eng.revision, rev)
	testing.expect_value(t, doc_of(&f), "abc")
	testing.expect(t, synced(&f))
}
