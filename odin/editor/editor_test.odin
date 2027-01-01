#+test
package editor

// Acceptance tests for the engine. Rust provenance: crates/emaki-core/src/editor.rs
// at 6937479. Run: odin test odin/editor -out:"$(raven home --create)/editor-test"
// The Rust test highlight_status_and_catch_up_converge_after_offscreen_edit is
// BLOCKED on the unported highlighter: only its fixture is kept below and it is
// not counted as passing.

import "base:runtime"
import "core:log"
import "core:strings"
import "core:testing"
import "../document"
import "../document/edit_texts"
import "../heightmap"

// ---- helpers --------------------------------------------------------------

make_engine :: proc(t: ^testing.T, text: string, read_only := false, loc := #caller_location) -> Engine {
	e: Engine
	cfg := config_default()
	cfg.read_only = read_only
	err := engine_init(&e, text, cfg)
	testing.expect_value(t, err, Error.None, loc = loc)
	return e
}

nan32 :: proc() -> f32 {
	bits: u32 = 0x7FC00000
	return transmute(f32)bits
}

inf32 :: proc(negative: bool) -> f32 {
	bits: u32 = 0xFF800000 if negative else 0x7F800000
	return transmute(f32)bits
}

rows_of :: proc(e: ^Engine) -> uint {
	return heightmap.line_count(&e.hm)
}

sel :: proc(a, h: uint) -> document.Selection {
	return document.Selection{a, h}
}

expect_ok :: proc(t: ^testing.T, applied: bool, err: Error, loc := #caller_location) {
	testing.expect_value(t, err, Error.None, loc = loc)
	testing.expect(t, applied, "expected the operation to apply", loc = loc)
}

expect_rejected :: proc(t: ^testing.T, applied: bool, err: Error, loc := #caller_location) {
	testing.expect_value(t, err, Error.None, loc = loc)
	testing.expect(t, !applied, "expected a rejection", loc = loc)
}

// Every observable field the contract says a rejection must preserve.
Snap :: struct {
	text:      string,
	baseline:  string,
	sel:       document.Selection,
	comp:      Composition,
	pref:      uint,
	has_pref:  bool,
	rev:       u64,
	scroll:    f32,
	viewport:  f32,
	undo:      uint,
	redo:      uint,
	lines:     uint,
	read_only: bool,
}

snap_of :: proc(e: ^Engine) -> Snap {
	return Snap {
		text = strings.clone(engine_text(e), context.temp_allocator),
		baseline = strings.clone(e.clean_baseline, context.temp_allocator),
		sel = e.selection,
		comp = e.composition,
		pref = e.preferred_col,
		has_pref = e.has_preferred_col,
		rev = e.revision,
		scroll = e.scroll_top,
		viewport = e.viewport_height,
		undo = document.history_undo_depth(&e.history),
		redo = document.history_redo_depth(&e.history),
		lines = rows_of(e),
		read_only = e.read_only,
	}
}

// Deterministic allocator that fails every allocation after `limit` successes
// (limit < 0 disables injection).
Fail_Alloc :: struct {
	backing: runtime.Allocator,
	count:   int,
	limit:   int,
}

fail_alloc_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	f := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.count += 1
		if f.limit >= 0 && f.count > f.limit {
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_allocator :: proc(f: ^Fail_Alloc) -> runtime.Allocator {
	return runtime.Allocator{procedure = fail_alloc_proc, data = f}
}

// ---- Rust test: edit, undo, redo (Vim assertions deferred) ---------------

RUST_SAMPLE :: "fn main() {\n    println!(\"hi\");\n}\n"

@(test)
editor_engine_edit_undo_redo_and_vim :: proc(t: ^testing.T) {
	e := make_engine(t, RUST_SAMPLE)
	defer engine_destroy(&e)

	testing.expect(t, !engine_is_dirty(&e))
	testing.expect_value(t, rows_of(&e), uint(4))

	applied, err := engine_insert_text(&e, "// hello\n")
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), "// hello\nfn main() {\n    println!(\"hi\");\n}\n")
	testing.expect(t, engine_is_dirty(&e))
	testing.expect_value(t, rows_of(&e), uint(5))
	testing.expect_value(t, engine_selection(&e), sel(9, 9))
	testing.expect_value(t, engine_revision(&e), u64(1))

	applied, err = engine_undo(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), RUST_SAMPLE)
	testing.expect(t, !engine_is_dirty(&e))
	testing.expect_value(t, rows_of(&e), uint(4))
	testing.expect_value(t, engine_selection(&e), sel(0, 0))
	testing.expect_value(t, engine_revision(&e), u64(2))

	applied, err = engine_redo(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), "// hello\nfn main() {\n    println!(\"hi\");\n}\n")
	testing.expect(t, engine_is_dirty(&e))
	testing.expect_value(t, rows_of(&e), uint(5))
	testing.expect_value(t, engine_selection(&e), sel(9, 9))
	testing.expect_value(t, engine_revision(&e), u64(3))

	// DEFERRED (Vim, language): Block cursor, consumed `i` -> Bar, allows_text_input.
}

// Fixture of the blocked highlighter test; intentionally asserts nothing about
// highlighting.
@(test)
highlight_fixture_only_blocked_on_highlighter :: proc(t: ^testing.T) {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	for i in 0 ..< 7000 {
		if i > 0 {
			strings.write_byte(&b, '\n')
		}
		strings.write_string(&b, "let value = 1;")
	}
	e := make_engine(t, strings.to_string(b))
	defer engine_destroy(&e)
	testing.expect_value(t, rows_of(&e), uint(7000))
	applied, err := engine_insert_text(&e, "/*")
	expect_ok(t, applied, err)
	testing.expect_value(t, rows_of(&e), uint(7000))
}

// ---- non-ASCII multiline replacement and history ownership ---------------

@(test)
multiline_replacement_history_ownership :: proc(t: ^testing.T) {
	e := make_engine(t, "a漢\n🙂z")
	defer engine_destroy(&e)
	testing.expect_value(t, document.document_len(&e.doc), uint(10))

	engine_set_selection(&e, sel(9, 1)) // reversed
	testing.expect_value(t, engine_selection(&e), sel(9, 1))
	engine_set_composition(&e, document.Range{1, 9}, true)

	applied, err := engine_insert_text(&e, "é\nQ\n")
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), "aé\nQ\nz")
	testing.expect_value(t, rows_of(&e), uint(3))
	testing.expect_value(t, engine_selection(&e), sel(6, 6))
	r, present := engine_composition(&e)
	testing.expect(t, present)
	testing.expect_value(t, r, document.Range{1, 6})
	testing.expect_value(t, engine_revision(&e), u64(1))

	entries, ok := edit_texts.stack(&e.history, engine_text(&e), true)
	defer edit_texts.destroy(entries)
	if !testing.expect(t, ok && len(entries) == 1) do return
	entry := entries[0]
	testing.expect_value(t, entry.before_doc, "a漢\n🙂z")
	testing.expect_value(t, entry.after_doc, "aé\nQ\nz")
	testing.expect_value(t, entry.before_sel, sel(9, 1))
	testing.expect_value(t, entry.after_sel, sel(6, 6))

	applied, err = engine_undo(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), "a漢\n🙂z")
	testing.expect_value(t, engine_selection(&e), sel(9, 1)) // direction restored
	testing.expect_value(t, rows_of(&e), uint(2))
	testing.expect(t, !engine_is_dirty(&e))
	r, present = engine_composition(&e)
	testing.expect(t, present) // restore leaves the (now stale) composition alone
	testing.expect_value(t, r, document.Range{1, 6})

	applied, err = engine_redo(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), "aé\nQ\nz")
	testing.expect_value(t, engine_selection(&e), sel(6, 6))
	testing.expect_value(t, engine_revision(&e), u64(3))
}

@(test)
interior_bytes_rejected_but_selection_retreats :: proc(t: ^testing.T) {
	e := make_engine(t, "a漢🙂")
	defer engine_destroy(&e)
	before := snap_of(&e)

	// 2 and 3 are interior bytes of 漢; 5 is interior to 🙂.
	for bad in ([]uint{2, 3, 5, 7}) {
		applied, err := engine_apply_edit(&e, document.Edit{bad, bad, "x"}, sel(0, 0), .Programmatic, true)
		expect_rejected(t, applied, err)
		applied, err = engine_apply_edit(&e, document.Edit{1, bad, "x"}, sel(0, 0), .Programmatic, true)
		expect_rejected(t, applied, err)
		testing.expect_value(t, snap_of(&e), before)
	}
	// Out of bounds and unordered.
	applied, err := engine_apply_edit(&e, document.Edit{0, 99, ""}, sel(0, 0), .Programmatic, true)
	expect_rejected(t, applied, err)
	applied, err = engine_apply_edit(&e, document.Edit{4, 1, ""}, sel(0, 0), .Programmatic, true)
	expect_rejected(t, applied, err)
	testing.expect_value(t, snap_of(&e), before)

	// Selection retreats each endpoint to a boundary independently.
	engine_set_selection(&e, sel(3, 6))
	testing.expect_value(t, engine_selection(&e), sel(1, 4))
	engine_set_selection(&e, sel(99, 2))
	testing.expect_value(t, engine_selection(&e), sel(8, 1))
	testing.expect_value(t, engine_revision(&e), u64(0))

	// An invalid insertion is an error, not a rejection.
	bad_utf8 := "\xff"
	applied, err = engine_apply_edit(&e, document.Edit{0, 0, bad_utf8}, sel(0, 0), .Programmatic, true)
	testing.expect(t, !applied)
	testing.expect_value(t, err, Error.Invalid_Utf8)
	testing.expect_value(t, engine_revision(&e), u64(0))
}

@(test)
isolated_trailing_lf_combining_and_boundary_deletes :: proc(t: ^testing.T) {
	e := make_engine(t, "é\n\n🙂\n")
	defer engine_destroy(&e)
	// "e" + U+0301 (2 bytes) is two scalars; LF, LF, 🙂 (4), LF.
	testing.expect_value(t, rows_of(&e), uint(4))
	engine_set_selection(&e, sel(3, 3))
	engine_move_left(&e, false) // before the combining mark, one scalar
	testing.expect_value(t, engine_selection(&e), sel(1, 1))

	// delete_backward at 0 and delete_forward at EOF are no-ops.
	engine_set_selection(&e, sel(0, 0))
	applied, err := engine_delete_backward(&e)
	expect_rejected(t, applied, err)
	engine_select_all(&e)
	engine_move_right(&e, false) // collapses to the high edge
	testing.expect_value(t, engine_selection(&e), sel(10, 10))
	applied, err = engine_delete_forward(&e)
	expect_rejected(t, applied, err)
	testing.expect_value(t, engine_revision(&e), u64(0))

	// Delete the 4-byte scalar both ways.
	engine_set_selection(&e, sel(5, 5))
	applied, err = engine_delete_forward(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), "é\n\n\n")
	testing.expect_value(t, engine_selection(&e), sel(5, 5))
	applied, err = engine_delete_backward(&e) // removes the LF before
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), "é\n\n")
	testing.expect_value(t, engine_selection(&e), sel(4, 4))

	// With a selection both helpers remove exactly the selection.
	engine_set_selection(&e, sel(4, 0))
	applied, err = engine_delete_backward(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), "\n")
	testing.expect_value(t, engine_selection(&e), sel(0, 0))
}

// ---- read-only matrix -----------------------------------------------------

@(test)
event_matrix_with_read_only_and_empty_edits :: proc(t: ^testing.T) {
	events := [6]document.User_Event{.Input_Type, .Input_Paste, .Delete_Backward, .Delete_Forward, .Selection, .Programmatic}
	for ro in ([]bool{false, true}) {
		for changed in ([]bool{false, true}) {
			for record in ([]bool{false, true}) {
				for ev in events {
					e := make_engine(t, "abc", ro)
					edit := document.Edit{1, 2, "XY"} if changed else document.Edit{1, 1, ""}
					before := snap_of(&e)
					applied, err := engine_apply_edit(&e, edit, sel(3, 1), ev, record)
					testing.expect_value(t, err, Error.None)
					denied := ro && changed && document.user_event_is_user_edit(ev)
					testing.expect_value(t, applied, !denied)
					after := snap_of(&e)
					if denied {
						testing.expect_value(t, after, before)
					} else {
						testing.expect_value(t, after.rev, before.rev + 1)
						testing.expect_value(t, after.redo, uint(0))
						pushed := uint(1) if (record && changed) else uint(0)
						testing.expect_value(t, after.undo, pushed)
						testing.expect_value(t, e.has_preferred_col, false)
						if changed {
							testing.expect_value(t, after.text, "aXYc")
							testing.expect_value(t, after.sel, sel(3, 1))
						} else {
							testing.expect_value(t, after.text, "abc")
							testing.expect_value(t, after.sel, sel(3, 1)) // empty edit still applies next selection
						}
					}
					engine_destroy(&e)
				}
			}
		}
	}
}

@(test)
undo_and_load_bypass_read_only :: proc(t: ^testing.T) {
	e := make_engine(t, "abc")
	defer engine_destroy(&e)
	applied, err := engine_insert_text(&e, "Z")
	expect_ok(t, applied, err)
	engine_set_read_only(&e, true)
	testing.expect_value(t, engine_revision(&e), u64(1)) // set_read_only does not bump
	applied, err = engine_insert_text(&e, "Q")
	expect_rejected(t, applied, err)
	applied, err = engine_undo(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), "abc")
	testing.expect_value(t, engine_set_doc(&e, "new"), Error.None)
	testing.expect_value(t, engine_text(&e), "new")
	// Selection stays allowed.
	engine_select_all(&e)
	testing.expect_value(t, engine_selected_text(&e), "new")
}

// ---- history ownership ----------------------------------------------------

@(test)
identical_replacement_records_and_stays_clean :: proc(t: ^testing.T) {
	e := make_engine(t, "abc")
	defer engine_destroy(&e)
	applied, err := engine_apply_edit(&e, document.Edit{1, 2, "b"}, sel(2, 2), .Programmatic, true)
	expect_ok(t, applied, err)
	testing.expect(t, !engine_is_dirty(&e))
	testing.expect_value(t, document.history_undo_depth(&e.history), uint(1))
	testing.expect_value(t, engine_revision(&e), u64(1))
}

@(test)
redo_survives_unrecorded_change_and_push_invalidates :: proc(t: ^testing.T) {
	e := make_engine(t, "abc")
	defer engine_destroy(&e)
	applied, err := engine_insert_text(&e, "1")
	expect_ok(t, applied, err)
	applied, err = engine_undo(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, document.history_redo_depth(&e.history), uint(1))

	// An unrecorded edit leaves redo intact (the live text no longer matches it).
	applied, err = engine_apply_edit(&e, document.Edit{0, 0, "u"}, sel(1, 1), .Programmatic, false)
	expect_ok(t, applied, err)
	testing.expect_value(t, document.history_redo_depth(&e.history), uint(1))
	testing.expect_value(t, document.history_undo_depth(&e.history), uint(0))

	// Redo restores the snapshot, not an inverse edit against unrelated text.
	applied, err = engine_redo(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), "1abc")

	// A recorded push clears redo.
	applied, err = engine_undo(&e)
	expect_ok(t, applied, err)
	applied, err = engine_apply_edit(&e, document.Edit{0, 0, "p"}, sel(1, 1), .Programmatic, true)
	expect_ok(t, applied, err)
	testing.expect_value(t, document.history_redo_depth(&e.history), uint(0))
	applied, err = engine_redo(&e)
	expect_rejected(t, applied, err)
}

@(test)
set_doc_mark_clean_and_undo_through_load :: proc(t: ^testing.T) {
	e := make_engine(t, "one\ntwo")
	defer engine_destroy(&e)
	applied, err := engine_insert_text(&e, "X")
	expect_ok(t, applied, err)
	engine_set_composition(&e, document.Range{0, 1}, true)
	engine_set_viewport_height(&e, 40)
	rev := engine_revision(&e)

	testing.expect_value(t, engine_set_doc(&e, "load\nme\nnow"), Error.None)
	testing.expect_value(t, engine_revision(&e), rev + 1)
	testing.expect_value(t, rows_of(&e), uint(3))
	testing.expect_value(t, engine_selection(&e), sel(0, 0))
	_, present := engine_composition(&e)
	testing.expect(t, !present)
	testing.expect_value(t, engine_scroll_top(&e), f32(0))
	testing.expect_value(t, engine_viewport_height(&e), f32(40))
	testing.expect(t, !engine_is_dirty(&e))
	testing.expect_value(t, document.history_undo_depth(&e.history), uint(1)) // stacks survive

	// Undo through a load restores the older snapshot (now dirty against the load).
	applied, err = engine_undo(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), "one\ntwo")
	testing.expect(t, engine_is_dirty(&e))

	// Equal text still bumps.
	rev = engine_revision(&e)
	testing.expect_value(t, engine_set_doc(&e, "one\ntwo"), Error.None)
	testing.expect_value(t, engine_revision(&e), rev + 1)

	// mark_clean replaces only the baseline.
	applied, err = engine_insert_text(&e, "m")
	expect_ok(t, applied, err)
	testing.expect(t, engine_is_dirty(&e))
	rev = engine_revision(&e)
	testing.expect_value(t, engine_mark_clean(&e), Error.None)
	testing.expect(t, !engine_is_dirty(&e))
	testing.expect_value(t, engine_revision(&e), rev)
	applied, err = engine_undo(&e)
	expect_ok(t, applied, err)
	testing.expect(t, engine_is_dirty(&e))
	applied, err = engine_redo(&e)
	expect_ok(t, applied, err)
	testing.expect(t, !engine_is_dirty(&e))
}

@(test)
oversized_entries_are_evicted_on_push :: proc(t: ^testing.T) {
	e := make_engine(t, "abc")
	defer engine_destroy(&e)
	e.history.budget = 100 // below the fixed charge of 128
	applied, err := engine_insert_text(&e, "x")
	expect_ok(t, applied, err)
	testing.expect_value(t, document.history_undo_depth(&e.history), uint(0))
	testing.expect(t, document.history_reduced(&e.history))
	applied, err = engine_undo(&e)
	expect_rejected(t, applied, err)
	testing.expect_value(t, engine_text(&e), "xabc")
}

@(test)
composition_mapping_overflow_rejects_without_change :: proc(t: ^testing.T) {
	e := make_engine(t, "xyz")
	defer engine_destroy(&e)
	engine_set_composition(&e, document.Range{0, max(uint)}, true)
	before := snap_of(&e)
	applied, err := engine_apply_edit(&e, document.Edit{0, 1, "abc"}, sel(0, 0), .Programmatic, true)
	testing.expect(t, !applied)
	testing.expect_value(t, err, Error.Overflow)
	testing.expect_value(t, snap_of(&e), before)
}

@(test)
revision_exhaustion_is_overflow_and_preserves_state :: proc(t: ^testing.T) {
	e := make_engine(t, "abc")
	defer engine_destroy(&e)
	applied, err := engine_insert_text(&e, "1")
	expect_ok(t, applied, err)
	e.revision = max(u64)
	before := snap_of(&e)
	applied, err = engine_insert_text(&e, "2")
	testing.expect(t, !applied)
	testing.expect_value(t, err, Error.Overflow)
	applied, err = engine_undo(&e)
	testing.expect(t, !applied)
	testing.expect_value(t, err, Error.Overflow)
	testing.expect_value(t, engine_set_doc(&e, "z"), Error.Overflow)
	testing.expect_value(t, snap_of(&e), before)
}

@(test)
caller_buffers_and_borrowed_insertions_are_safe :: proc(t: ^testing.T) {
	buf := []u8{'h', 'i'}
	e := make_engine(t, string(buf))
	defer engine_destroy(&e)
	buf[0] = 'X' // the engine owns its copy
	testing.expect_value(t, engine_text(&e), "hi")
	testing.expect_value(t, e.clean_baseline, "hi")

	ins := []u8{'a', 'b'}
	applied, err := engine_insert_text(&e, string(ins))
	expect_ok(t, applied, err)
	ins[0] = 'Z'
	testing.expect_value(t, engine_text(&e), "abhi")

	// Insert the engine's own selected text over itself (aliasing).
	engine_set_selection(&e, sel(1, 3))
	testing.expect_value(t, engine_selected_text(&e), "bh")
	applied, err = engine_insert_text(&e, engine_selected_text(&e))
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), "abhi")
	// Repeated restores keep working with independent entries.
	for _ in 0 ..< 3 {
		applied, err = engine_undo(&e)
		expect_ok(t, applied, err)
		applied, err = engine_redo(&e)
		expect_ok(t, applied, err)
	}
	testing.expect_value(t, engine_text(&e), "abhi")
}

@(test)
clones_are_independent_in_either_destruction_order :: proc(t: ^testing.T) {
	for order in 0 ..< 2 {
		a := make_engine(t, "a漢\nb")
		applied, err := engine_insert_text(&a, "Q")
		expect_ok(t, applied, err)
		b: Engine
		testing.expect_value(t, engine_clone(&b, &a), Error.None)
		testing.expect_value(t, snap_of(&b), snap_of(&a))
		applied, err = engine_insert_text(&b, "R")
		expect_ok(t, applied, err)
		testing.expect_value(t, engine_text(&a), "Qa漢\nb")
		testing.expect_value(t, engine_text(&b), "QRa漢\nb")
		if order == 0 {
			engine_destroy(&a)
			engine_destroy(&b)
		} else {
			engine_destroy(&b)
			engine_destroy(&a)
		}
	}
}

@(test)
invalid_config_and_text_leave_engine_zeroed :: proc(t: ^testing.T) {
	e: Engine
	cfg := config_default()
	cfg.line_height = 0
	testing.expect_value(t, engine_init(&e, "x", cfg), Error.Invalid_Config)
	testing.expect(t, !e.ready)
	cfg.line_height = nan32()
	testing.expect_value(t, engine_init(&e, "x", cfg), Error.Invalid_Config)
	testing.expect_value(t, engine_init(&e, "\xc3", config_default()), Error.Invalid_Utf8)
	testing.expect(t, !e.ready)
	d := config_default()
	testing.expect_value(t, d.line_height, f32(20))
	testing.expect_value(t, d.font_size, f32(13.5))
	testing.expect(t, d.line_numbers)
	testing.expect(t, !d.read_only)
}

@(test)
empty_document_has_one_row :: proc(t: ^testing.T) {
	e := make_engine(t, "")
	defer engine_destroy(&e)
	testing.expect_value(t, rows_of(&e), uint(1))
	from, to := engine_visible_lines(&e)
	testing.expect_value(t, from, uint(0))
	testing.expect_value(t, to, uint(1))
	testing.expect_value(t, engine_viewport_height(&e), f32(600))
}

// ---- movement -------------------------------------------------------------

@(test)
vertical_movement_keeps_preferred_column_across_short_row :: proc(t: ^testing.T) {
	e := make_engine(t, "abcdef\nx\nabcdef")
	defer engine_destroy(&e)
	engine_set_selection(&e, sel(5, 5))
	engine_move_down(&e, false)
	testing.expect_value(t, engine_selection(&e), sel(8, 8)) // end of the short row
	testing.expect(t, e.has_preferred_col)
	testing.expect_value(t, e.preferred_col, uint(5))
	engine_move_down(&e, false)
	testing.expect_value(t, engine_selection(&e), sel(14, 14))
	engine_move_down(&e, false) // past the last row: EOF
	testing.expect_value(t, engine_selection(&e), sel(15, 15))
	engine_move_up(&e, false)
	engine_move_up(&e, false)
	engine_move_up(&e, false) // first row then offset 0
	testing.expect_value(t, engine_selection(&e), sel(0, 0))
	engine_move_up(&e, true)
	testing.expect_value(t, engine_selection(&e), sel(0, 0))

	// Setting the selection or moving horizontally clears the preferred column.
	engine_set_selection(&e, sel(2, 2))
	testing.expect(t, !e.has_preferred_col)
	engine_move_line_end(&e, true)
	testing.expect_value(t, engine_selection(&e), sel(2, 6))
	engine_move_line_start(&e, false)
	testing.expect_value(t, engine_selection(&e), sel(0, 0))
}

@(test)
vertical_movement_counts_scalar_columns :: proc(t: ^testing.T) {
	e := make_engine(t, "é漢🙂\nabcd")
	defer engine_destroy(&e)
	engine_set_selection(&e, sel(9, 9)) // after the three scalars (2 + 3 + 4 bytes)
	engine_move_down(&e, false)
	testing.expect_value(t, engine_selection(&e), sel(13, 13)) // row 1 starts at 10, column 3
	engine_move_up(&e, false)
	testing.expect_value(t, engine_selection(&e), sel(9, 9))
}

@(test)
horizontal_collapse_toward_edges :: proc(t: ^testing.T) {
	e := make_engine(t, "abcdef")
	defer engine_destroy(&e)
	engine_set_selection(&e, sel(4, 1))
	engine_move_left(&e, false)
	testing.expect_value(t, engine_selection(&e), sel(1, 1))
	engine_set_selection(&e, sel(4, 1))
	engine_move_right(&e, false)
	testing.expect_value(t, engine_selection(&e), sel(4, 4))
	engine_set_selection(&e, sel(4, 1))
	engine_move_left(&e, true) // extends from the head, keeps the anchor
	testing.expect_value(t, engine_selection(&e), sel(4, 0))
}

// ---- layout ---------------------------------------------------------------

ten_rows :: proc() -> string {
	return "0\n1\n2\n3\n4\n5\n6\n7\n8\n9"
}

@(test)
viewport_updates_and_scroll_clamping :: proc(t: ^testing.T) {
	e := make_engine(t, ten_rows())
	defer engine_destroy(&e)
	for bad in ([]f32{0, -5, nan32(), inf32(false), inf32(true)}) {
		engine_set_viewport_height(&e, bad)
		testing.expect_value(t, engine_viewport_height(&e), f32(600))
	}
	engine_set_viewport_height(&e, 60)
	testing.expect_value(t, engine_viewport_height(&e), f32(60))
	engine_scroll_to(&e, 1000)
	testing.expect_value(t, engine_scroll_top(&e), f32(140)) // 200 - 60
	engine_scroll_to(&e, -5)
	testing.expect_value(t, engine_scroll_top(&e), f32(0))
	engine_scroll_by(&e, 30)
	testing.expect_value(t, engine_scroll_top(&e), f32(30))
	engine_scroll_by(&e, -100)
	testing.expect_value(t, engine_scroll_top(&e), f32(0))
	engine_scroll_to(&e, 140)
	engine_set_viewport_height(&e, 100) // reclamps: max is 100 now
	testing.expect_value(t, engine_scroll_top(&e), f32(100))
}

@(test)
visible_rows_at_exact_edges :: proc(t: ^testing.T) {
	e := make_engine(t, ten_rows())
	defer engine_destroy(&e)
	engine_set_viewport_height(&e, 60)
	engine_scroll_to(&e, 30)
	from, to := engine_visible_lines(&e)
	testing.expect_value(t, from, uint(1))
	testing.expect_value(t, to, uint(5))

	// Exactly aligned: the heightmap includes the row starting at the bottom
	// edge, the clipped row list does not.
	engine_scroll_to(&e, 20)
	from, to = engine_visible_lines(&e)
	testing.expect_value(t, from, uint(1))
	testing.expect_value(t, to, uint(5))
	rows: [dynamic]Visible_Row
	defer delete(rows)
	engine_visible_rows(&e, &rows)
	testing.expect_value(t, len(rows), 3)
	if len(rows) == 3 {
		testing.expect_value(t, rows[0].index, uint(1))
		testing.expect_value(t, rows[0].text, "1")
		testing.expect_value(t, rows[0].top, f32(0))
		testing.expect_value(t, rows[2].index, uint(3))
		testing.expect_value(t, rows[2].top, f32(40))
		testing.expect_value(t, rows[2].range, document.Range{6, 7})
	}
}

@(test)
sparse_blocks_and_oversized_rows :: proc(t: ^testing.T) {
	e := make_engine(t, ten_rows())
	defer engine_destroy(&e)
	engine_set_viewport_height(&e, 60)
	heightmap.set_text_heights(engine_heightmap_mut(&e), []heightmap.Text_Update{{line = 1, height = 40}})
	rows: [dynamic]Visible_Row
	defer delete(rows)
	engine_visible_rows(&e, &rows)
	testing.expect_value(t, len(rows), 2)
	if len(rows) == 2 {
		testing.expect_value(t, rows[1].height, f32(40))
		testing.expect_value(t, rows[1].top, f32(20))
	}
	// set_text_heights replaces all overrides: row 0 becomes taller than the viewport.
	heightmap.set_text_heights(engine_heightmap_mut(&e), []heightmap.Text_Update{{line = 0, height = 100}})
	engine_set_selection(&e, sel(0, 0))
	engine_scroll_to(&e, 50)
	engine_scroll_to_caret(&e)
	testing.expect_value(t, engine_scroll_top(&e), f32(0)) // top above the viewport
	engine_scroll_to_caret(&e)
	testing.expect_value(t, engine_scroll_top(&e), f32(40)) // bottom 100 beyond the 60px viewport
	// Above-block spacing is excluded from the text band.
	heightmap.set_blocks(engine_heightmap_mut(&e), []heightmap.Block_Entry{{line = 5, above = 30, below = 10}})
	engine_set_selection(&e, sel(10, 10)) // row 5
	engine_scroll_to_caret(&e)
	top := heightmap.line_top(&e.hm, 5)
	bottom := top + heightmap.text_height(&e.hm, 5)
	testing.expect_value(t, engine_scroll_top(&e), bottom - 60)
	// Line-count sync retains surviving overrides by index.
	applied, err := engine_apply_edit(&e, document.Edit{12, 19, ""}, sel(0, 0), .Programmatic, false)
	expect_ok(t, applied, err)
	testing.expect_value(t, heightmap.text_height(&e.hm, 0), f32(100))
}

@(test)
raw_edit_leaves_stale_scroll_until_explicit_clamp :: proc(t: ^testing.T) {
	e := make_engine(t, ten_rows())
	defer engine_destroy(&e)
	engine_set_viewport_height(&e, 60)
	engine_scroll_to(&e, 140)
	applied, err := engine_apply_edit(&e, document.Edit{0, 19, "x"}, sel(1, 1), .Programmatic, false)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_scroll_top(&e), f32(140)) // not clamped by apply_edit
	from, to := engine_visible_lines(&e)
	testing.expect_value(t, from, uint(0))
	testing.expect_value(t, to, uint(1))
	engine_scroll_to_caret(&e) // explicit path
	testing.expect_value(t, engine_scroll_top(&e), f32(0))
}

@(test)
caret_reveal_after_insert_scrolls :: proc(t: ^testing.T) {
	e := make_engine(t, "")
	defer engine_destroy(&e)
	engine_set_viewport_height(&e, 40)
	for _ in 0 ..< 5 {
		applied, err := engine_insert_text(&e, "l\n")
		expect_ok(t, applied, err)
	}
	// 6 rows, caret on row 5: bottom 120, viewport 40.
	testing.expect_value(t, engine_scroll_top(&e), f32(80))
}

// ---- allocation failure injection ----------------------------------------

Scenario :: enum {
	Edit,
	Undo,
	Redo,
	Set_Doc,
	Mark_Clean,
	Clone,
}

run_scenario :: proc(t: ^testing.T, sc: Scenario) {
	failures := 0
	succeeded := false
	for limit in 0 ..< 60 {
		fa := Fail_Alloc {
			backing = context.allocator,
			limit   = -1,
		}
		e: Engine
		err := engine_init(&e, "a漢\n🙂z", config_default(), fail_allocator(&fa), context.allocator)
		testing.expect_value(t, err, Error.None)
		applied, aerr := engine_insert_text(&e, "é\n")
		expect_ok(t, applied, aerr)
		if sc == .Redo || sc == .Undo {
			applied, aerr = engine_undo(&e)
			expect_ok(t, applied, aerr)
			if sc == .Undo {
				applied, aerr = engine_redo(&e)
				expect_ok(t, applied, aerr)
			}
		}
		before := snap_of(&e)
		borrow := raw_data(document.document_text(engine_doc(&e)))

		fa.count = 0
		fa.limit = limit
		ok := false
		oerr: Error
		clone: Engine
		switch sc {
		case .Edit:
			ok, oerr = engine_apply_edit(&e, document.Edit{0, 2, "QQ\n日本語\n🙂\nlonger than the old buffer"}, sel(2, 0), .Input_Type, true)
		case .Undo:
			ok, oerr = engine_undo(&e)
		case .Redo:
			ok, oerr = engine_redo(&e)
		case .Set_Doc:
			oerr = engine_set_doc(&e, "load\ning\na much larger document\n日本語\n")
			ok = oerr == .None
		case .Mark_Clean:
			oerr = engine_mark_clean(&e)
			ok = oerr == .None
		case .Clone:
			oerr = engine_clone(&clone, &e, fail_allocator(&fa), context.allocator)
			ok = oerr == .None
		}
		fa.limit = -1

		if oerr == .None && ok {
			succeeded = true
			// Both destinations were visited during setup. Their text, row and
			// history capacity is still reserved for this reverse splice.
			if sc == .Undo || sc == .Redo {
				testing.expect_value(t, limit, 0)
				testing.expect_value(t, fa.count, 0)
				after := snap_of(&e)
				testing.expect_value(t, after.text, "a漢\n🙂z" if sc == .Undo else "é\na漢\n🙂z")
				testing.expect_value(t, after.sel, document.selection_cursor(0 if sc == .Undo else 3))
				testing.expect_value(t, after.undo, uint(0 if sc == .Undo else 1))
				testing.expect_value(t, after.redo, uint(1 if sc == .Undo else 0))
				testing.expect_value(t, after.rev, before.rev + 1)
			}
			if sc == .Clone {
				testing.expect_value(t, snap_of(&clone), before)
				engine_destroy(&clone)
			}
			engine_destroy(&e)
			break
		}
		failures += 1
		testing.expect_value(t, oerr, Error.Out_Of_Memory)
		testing.expect(t, raw_data(document.document_text(engine_doc(&e))) == borrow, "failed transaction invalidated borrowed text")
		testing.expect_value(t, snap_of(&e), before) // rollback: nothing observable changed
		testing.expect(t, !clone.ready, "failed clone must leave the destination zeroed")
		engine_destroy(&e)
	}
	testing.expect(t, succeeded, "the operation never succeeded within the sweep")
	if sc != .Undo && sc != .Redo {
		testing.expect(t, failures > 0, "no allocation failure was exercised")
	}
}

@(test)
failure_injection_edit :: proc(t: ^testing.T) {
	run_scenario(t, .Edit)
}

@(test)
failure_injection_undo :: proc(t: ^testing.T) {
	run_scenario(t, .Undo)
}

@(test)
failure_injection_redo :: proc(t: ^testing.T) {
	run_scenario(t, .Redo)
}

@(test)
failure_injection_set_doc :: proc(t: ^testing.T) {
	run_scenario(t, .Set_Doc)
}

@(test)
failure_injection_mark_clean :: proc(t: ^testing.T) {
	run_scenario(t, .Mark_Clean)
}

@(test)
failure_injection_clone :: proc(t: ^testing.T) {
	run_scenario(t, .Clone)
}

@(test)
failure_injection_init :: proc(t: ^testing.T) {
	failures := 0
	succeeded := false
	for limit in 0 ..< 8 {
		fa := Fail_Alloc {
			backing = context.allocator,
			limit   = limit,
		}
		e: Engine
		err := engine_init(&e, "a\nb", config_default(), fail_allocator(&fa), context.allocator)
		if err == .None {
			engine_destroy(&e)
			succeeded = true
			break
		}
		testing.expect_value(t, err, Error.Out_Of_Memory)
		testing.expect(t, !e.ready)
		failures += 1
	}
	testing.expect(t, failures > 0 && succeeded)
}

// ---- history entries that would be evicted at once ------------------------

@(private = "file")
expect_history_equal :: proc(t: ^testing.T, got: ^document.Edit_History, live: string, want: ^document.History, loc := #caller_location) {
	testing.expect_value(t, document.history_total_bytes(got), document.history_total_bytes(want), loc = loc)
	testing.expect_value(t, document.history_reduced(got), document.history_reduced(want), loc = loc)
	for undo in ([2]bool{true, false}) {
		entries, ok := edit_texts.stack(got, live, undo)
		defer edit_texts.destroy(entries)
		depth := document.history_undo_depth(want) if undo else document.history_redo_depth(want)
		if !testing.expect(t, ok && uint(len(entries)) == depth, loc = loc) do continue
		at := document.history_undo_at if undo else document.history_redo_at
		for g, i in entries {
			w, found := at(want, uint(i))
			testing.expect(t, found && g == w, loc = loc)
		}
	}
}

// Forwards to the backing allocator and counts the requests of the edit under test.
@(private = "file")
Edit_Requests :: struct {
	backing: runtime.Allocator,
	watch:   bool,
	staging: int, // the staged document and its line index
	history: int, // every other request
}

@(private = "file")
edit_requests_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int,
	loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	r := (^Edit_Requests)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if r.watch {
			switch loc.procedure {
			case "document_room_stage":
				r.staging += 1
			case:
				r.history += 1
			}
		}
	}
	return r.backing.procedure(r.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// Over budget by any amount no snapshot is made; the result is that of an ordinary push.
@(test)
edits_past_the_history_budget_copy_no_snapshots :: proc(t: ^testing.T) {
	body := strings.repeat("x", 1000, context.temp_allocator)
	for step in 0 ..< 4 {
		for with_redo in ([2]bool{false, true}) {
			// lifetime: this iteration owns `requests`; the engine and its history use it until
			// engine_destroy, which is deferred later and so runs first.
			requests := Edit_Requests{backing = context.allocator}
			e: Engine
			err := engine_init(&e, body, config_default(), {edit_requests_proc, &requests})
			if !testing.expect_value(t, err, Error.None) {return}
			defer engine_destroy(&e)
			history := engine_history(&e)
			if with_redo {
				for _ in 0 ..< 2 {
					applied, ierr := engine_insert_text(&e, "")
					_ = applied
					testing.expect_value(t, ierr, Error.None)
					applied, ierr = engine_insert_text(&e, "a")
					expect_ok(t, applied, ierr)
				}
				applied, uerr := engine_undo(&e)
				expect_ok(t, applied, uerr)
				applied, uerr = engine_delete_backward(&e)
				expect_ok(t, applied, uerr)
				applied, uerr = engine_undo(&e)
				expect_ok(t, applied, uerr)
				testing.expect(t, document.history_redo_depth(history) > 0)
			}
			engine_set_selection(&e, sel(0, 0))
			before := strings.clone(engine_text(&e), context.temp_allocator)
			after := strings.concatenate({"yz", before}, context.temp_allocator)
			entry: document.History_Entry
			testing.expect_value(t, document.entry_init_with_bytes(&entry, before, after, sel(0, 0), sel(2, 2), 130), document.Error.None)
			charge := entry.bytes
			budgets := [4]uint{0, charge - 2, charge - 1, charge}
			budget := budgets[step]
			history.budget = budget
			reference: document.History
			document.history_init(&reference, budget)
			defer document.history_destroy(&reference)
			older, valid := edit_texts.stack(history, before, true)
			defer edit_texts.destroy(older)
			if !testing.expect(t, valid) do return
			for view in older {
				copy_entry: document.History_Entry
				testing.expect_value(t, document.entry_init_with_bytes(&copy_entry, view.before_doc, view.after_doc, view.before_sel, view.after_sel, view.bytes), document.Error.None)
				testing.expect_value(t, document.history_push(&reference, &copy_entry), document.Error.None)
				document.entry_destroy(&copy_entry)
			}
			testing.expect_value(t, document.history_push(&reference, &entry), document.Error.None)

			document.history_snapshot_bytes = 0
			revision := engine_revision(&e)
			requests.watch = true
			applied, ierr := engine_insert_text(&e, "yz")
			requests.watch = false
			expect_ok(t, applied, ierr)
			testing.expect_value(t, engine_text(&e), after)
			testing.expect_value(t, engine_selection(&e), sel(2, 2))
			testing.expect_value(t, engine_revision(&e), revision + 1)
			testing.expect_value(t, requests.staging, 1 if !with_redo else 0)
			copied := 0 if charge > budget else 2
			testing.expectf(t, document.history_snapshot_bytes == copied, "budget %d charge %d: %d snapshot bytes, want %d", budget, charge, document.history_snapshot_bytes, copied)
			testing.expectf(t, (requests.history > 0) == (charge <= budget), "budget %d charge %d redo %v: %d history requests", budget, charge, with_redo, requests.history)
			log.infof("budget %d charge %d redo %v: staging %d history %d copied %d", budget, charge, with_redo, requests.staging, requests.history, document.history_snapshot_bytes)
			expect_history_equal(t, history, engine_text(&e), &reference)
		}
	}
}

// A refused line map is Out_Of_Memory and a zero engine, at every map allocation,
// and every owner acquired before the map is released once.
@(test)
engine_init_refuses_each_map_allocation :: proc(t: ^testing.T) {
	for vim_on in ([?]bool{false, true}) {
		cfg := config_default()
		cfg.vim_enabled = vim_on
		count := 0
		for n := 0; n <= count; n += 1 {
			// limit refuses every allocation after the first n-1; -1 refuses none.
			map_fault := Fail_Alloc{backing = context.allocator, limit = n - 1}
			e: Engine
			err := engine_init(&e, "one\ntwo\nthree", cfg, context.allocator, fail_allocator(&map_fault))
			if n == 0 {
				testing.expect_value(t, err, Error.None)
				testing.expect_value(t, heightmap.line_count(&e.hm), uint(3))
				testing.expect_value(t, heightmap.revision(&e.hm), u64(0))
				count = map_fault.count
				testing.expect(t, count > 0)
				engine_destroy(&e)
				continue
			}
			testing.expectf(t, err == .Out_Of_Memory && !e.ready, "vim=%v map allocation %d: %v", vim_on, n, err)
			testing.expect(t, raw_data(e.clean_baseline) == nil && !e.hm.ready && e.allocator.procedure == nil)
			map_fault.limit = -1
			testing.expect_value(t, engine_init(&e, "one\ntwo\nthree", cfg, context.allocator, fail_allocator(&map_fault)), Error.None)
			engine_destroy(&e)
		}
	}
}
