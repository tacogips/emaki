#+test
package editor

// Round-2 hardening tests for the styles feature (style_docs/review.md F3, F4):
// a clone taken while the highlighter holds stale candidates and an unloaded
// cursor, batch lifetime across mutation and destroy, borrowed marker and
// history bytes as insertion text, stale index rejection and zero-width marks.
// New tests only; helpers come from styles_test.odin and editor_test.odin.

import "core:strings"
import "core:testing"
import "../decor"
import "../document"
import hl "../highlight"

// ---- F3: clone with stale candidates and an unloaded cursor -----------------

@(test)
style_clone_with_stale_and_unloaded_cursor :: proc(t: ^testing.T) {
	e := style_engine(t, style_big_text(7000), .Rust)
	far, ferr := engine_tokens_for_lines(&e, 6500, 6501)
	testing.expect_value(t, ferr, Error.None)
	hl.batch_destroy(&far)
	for _ in 0 ..< 8 {
		done, cerr := engine_catch_up_highlight(&e)
		testing.expect_value(t, cerr, Error.None)
		if done {
			break
		}
	}
	// A row-count-preserving edit on the first row demotes every later
	// checkpoint to a stale candidate and unloads the exact cursor.
	applied, err := engine_apply_edit(&e, document.Edit{0, 0, "x"}, document.selection_cursor(1), .Input_Type, true)
	expect_ok(t, applied, err)
	stale := hl.highlighter_stale_count(&e.lexer)
	testing.expect(t, stale > 0, "setup: the source holds stale candidates")
	testing.expect(t, !e.lexer.cursor_loaded, "setup: the source cursor is unloaded")

	c: Engine
	testing.expect_value(t, engine_clone(&c, &e), Error.None)
	testing.expect(t, c.lexer.ready && raw_data(c.lexer.cps) != raw_data(e.lexer.cps), "clone owns its checkpoints")
	testing.expect_value(t, hl.highlighter_stale_count(&c.lexer), stale)
	for i in 0 ..< stale {
		el, _, eok := hl.highlighter_stale_at(&e.lexer, i)
		cl, _, cok := hl.highlighter_stale_at(&c.lexer, i)
		testing.expect(t, eok && cok && el == cl, "stale candidate rows are cloned")
	}
	testing.expect(t, !c.lexer.cursor_loaded, "the clone's cursor is unloaded too")
	cline, _ := hl.highlighter_cursor(&c.lexer)
	eline, _ := hl.highlighter_cursor(&e.lexer)
	testing.expect_value(t, cline, eline)
	testing.expect_value(t, hl.highlighter_checkpoint_count(&c.lexer), hl.highlighter_checkpoint_count(&e.lexer))
	testing.expect_value(t, hl.highlighter_changed_through(&c.lexer), hl.highlighter_changed_through(&e.lexer))
	testing.expect_value(t, hl.highlighter_furthest(&c.lexer), hl.highlighter_furthest(&e.lexer))

	// Both engines converge to identical exact rows, including the far row
	// whose checkpoint came from a promoted stale candidate.
	for _ in 0 ..< 64 {
		d1, e1 := engine_catch_up_highlight(&e)
		d2, e2 := engine_catch_up_highlight(&c)
		testing.expect(t, d1 == d2 && e1 == .None && e2 == .None, "done sequences agree")
		if d1 {
			break
		}
	}
	b1, x1 := engine_tokens_for_lines(&e, 6500, 6501)
	b2, x2 := engine_tokens_for_lines(&c, 6500, 6501)
	testing.expect(t, x1 == .None && x2 == .None && !b1.approximate && style_batches_equal(&b1, &b2), "batches agree and are exact")
	hl.batch_destroy(&b1)
	hl.batch_destroy(&b2)

	// Independence: the original keeps working after the clone dies, and the
	// clone after the original dies.
	engine_destroy(&c)
	style_expect_exact(t, &e, 6500, 6501)
	c2: Engine
	testing.expect_value(t, engine_clone(&c2, &e), Error.None)
	engine_destroy(&e)
	style_expect_exact(t, &c2, 0, 2)
	engine_destroy(&c2)
}

// ---- F4: batch lifetime ------------------------------------------------------

@(test)
style_batch_outlives_mutation_and_destroy :: proc(t: ^testing.T) {
	e := style_engine(t, STYLE_TEXT, .Rust)
	batch, err := engine_tokens_for_lines(&e, 0, 3)
	testing.expect_value(t, err, Error.None)
	n := len(batch.offsets)
	first_tokens: [dynamic]hl.Line_Token
	defer delete(first_tokens)
	append(&first_tokens, ..hl.batch_line(&batch, 0))
	testing.expect(t, len(first_tokens) > 0, "setup: the first row has tokens")

	applied, aerr := engine_apply_edit(&e, document.Edit{0, 2, "FUNCTION"}, document.selection_cursor(8), .Input_Type, true)
	expect_ok(t, applied, aerr)
	testing.expect_value(t, engine_set_language(&e, .PlainText), Error.None)
	engine_destroy(&e)

	testing.expect_value(t, len(batch.offsets), n)
	testing.expect(t, style_tokens_equal(hl.batch_line(&batch, 0), first_tokens[:]), "the batch is an independent copy")
	hl.batch_destroy(&batch)
}

// ---- F4: borrowed bytes as insertion text ------------------------------------

@(test)
style_borrowed_marker_text_and_redo_bytes_as_insert :: proc(t: ^testing.T) {
	e := style_engine(t, "abcdef")
	defer engine_destroy(&e)
	fm := []decor.Line_Format{{pos = 1, style = decor.Line_Format_Style{gutter_marker = decor.Gutter_Marker{"mk", {0, 0, 1, 1}}}}}
	testing.expect_value(t, engine_set_line_formats(&e, "key", fm), Error.None)
	store := engine_decor(&e)

	// The insertion borrows the gutter marker text stored inside the live store,
	// which the edit then remaps; the bytes must be read before anything moves.
	stored, found := decor.store_owner_formats(store, "key")
	testing.expect(t, found && len(stored) == 1)
	gm, has := stored[0].style.gutter_marker.?
	testing.expect(t, has)
	applied, err := engine_apply_edit(&e, document.Edit{0, 1, gm.text}, document.selection_cursor(2), .Input_Type, true)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), "mkbcdef")
	after, _ := decor.store_owner_formats(store, "key")
	post, phas := after[0].style.gutter_marker.?
	testing.expect(t, phas && post.text == "mk", "the stored marker text is intact")

	// Undo, then insert the redo entry's own bytes: the push clears the redo
	// stack the borrowed view points into.
	applied, err = engine_undo(&e)
	expect_ok(t, applied, err)
	view, vok := document.edit_history_redo_at(&e.history, 0)
	testing.expect(t, vok)
	expected := strings.concatenate({view.inserted, engine_text(&e)}, context.temp_allocator)
	applied, err = engine_apply_edit(&e, document.Edit{0, 0, view.inserted}, document.selection_cursor(0), .Input_Type, true)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), expected)
	testing.expect_value(t, document.history_redo_depth(&e.history), uint(0))
}

// ---- F4: stale decoration index ---------------------------------------------

@(test)
style_decor_index_is_stale_after_edit_and_load :: proc(t: ^testing.T) {
	e := style_engine(t, "abc\ndef")
	defer engine_destroy(&e)
	testing.expect_value(t, engine_set_marks(&e, "o", []decor.Mark{{from = 1, to = 3}}), Error.None)
	idx: decor.Decor_Index
	decor.index_init(&idx)
	defer decor.index_destroy(&idx)
	testing.expect_value(t, decor.index_prepare(&idx, engine_decor(&e), engine_doc(&e), engine_revision(&e)), decor.Error.None)
	testing.expect(t, decor.index_is_current(&idx, engine_decor(&e), engine_doc(&e), engine_revision(&e)))

	applied, err := engine_apply_edit(&e, document.Edit{0, 0, "z"}, document.selection_cursor(1), .Input_Type, true)
	expect_ok(t, applied, err)
	testing.expect(t, !decor.index_is_current(&idx, engine_decor(&e), engine_doc(&e), engine_revision(&e)), "an edit invalidates the index")
	testing.expect_value(t, decor.index_prepare(&idx, engine_decor(&e), engine_doc(&e), engine_revision(&e)), decor.Error.None)
	testing.expect(t, decor.index_is_current(&idx, engine_decor(&e), engine_doc(&e), engine_revision(&e)))

	// A load leaves the raw store untouched but advances the editor revision
	// (the document generation), so the old key no longer matches.
	rev_before := decor.store_revision(engine_decor(&e))
	testing.expect_value(t, engine_set_doc(&e, "a\nb"), Error.None)
	testing.expect_value(t, decor.store_revision(engine_decor(&e)), rev_before)
	testing.expect(t, !decor.index_is_current(&idx, engine_decor(&e), engine_doc(&e), engine_revision(&e)), "a load invalidates the index")
}

// ---- F4: zero-width marks and Vim paste -------------------------------------

@(test)
style_min_width_zero_mark_survives_deletion :: proc(t: ^testing.T) {
	e := style_engine(t, "abcdef")
	defer engine_destroy(&e)
	keep := decor.Mark{from = 1, to = 3, style = decor.Mark_Style{min_width = f32(0)}}
	drop := decor.Mark{from = 1, to = 3}
	testing.expect_value(t, engine_set_marks(&e, "o", []decor.Mark{keep, drop}), Error.None)
	applied, err := engine_apply_edit(&e, document.Edit{0, 4, ""}, document.selection_cursor(0), .Input_Type, true)
	expect_ok(t, applied, err)
	ms, found := decor.store_owner_marks(engine_decor(&e), "o")
	testing.expect(t, found, "the owner key survives")
	testing.expect_value(t, len(ms), 1)
	if len(ms) == 1 {
		_, has := ms[0].style.min_width.?
		testing.expect(t, has && ms[0].from == 0 && ms[0].to == 0, "min_width 0 keeps the collapsed mark")
	}
}

@(test)
style_vim_paste_maps_once :: proc(t: ^testing.T) {
	e := style_engine(t, "abc\ndef", .PlainText, true)
	defer engine_destroy(&e)
	testing.expect_value(t, engine_set_marks(&e, "o", []decor.Mark{{from = 5, to = 7}}), Error.None)
	store := engine_decor(&e)
	engine_set_selection(&e, document.Selection{0, 0})
	consumed, _, _, verr := engine_handle_vim_key(&e, "x", false)
	testing.expect(t, consumed && verr == .None)
	testing.expect_value(t, engine_text(&e), "bc\ndef")
	rev := store.revision
	consumed, _, _, verr = engine_handle_vim_key(&e, "p", false)
	testing.expect(t, consumed && verr == .None)
	testing.expect_value(t, engine_text(&e), "bac\ndef")
	testing.expect_value(t, store.revision, rev + 1)
	ms, _ := decor.store_owner_marks(store, "o")
	testing.expect(t, len(ms) == 1 && ms[0].from == 5 && ms[0].to == 7, "paste maps the raw offsets exactly once")
}

// ---- F4: every palette field ------------------------------------------------

@(test)
style_clone_preserves_every_palette_field :: proc(t: ^testing.T) {
	e := style_engine(t, "a", .Rust)
	p, perr := engine_palette(&e)
	testing.expect_value(t, perr, Error.None)
	p.gutter = decor.Rgba{0.1, 0.2, 0.3, 0.4}
	p.cursor = decor.Rgba{0.5, 0.6, 0.7, 0.8}
	p.status_text = decor.Rgba{0.9, 0.8, 0.7, 0.6}
	c: Engine
	testing.expect_value(t, engine_clone(&c, &e), Error.None)
	engine_destroy(&e)
	q := &c.palette
	testing.expect(t, q.ready)
	testing.expect_value(t, q.gutter, decor.Rgba{0.1, 0.2, 0.3, 0.4})
	testing.expect_value(t, q.cursor, decor.Rgba{0.5, 0.6, 0.7, 0.8})
	testing.expect_value(t, q.status_text, decor.Rgba{0.9, 0.8, 0.7, 0.6})
	engine_destroy(&c)
}
