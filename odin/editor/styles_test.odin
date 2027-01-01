#+test
package editor

// Style tests: decorations, palette, language and highlighting inside the real
// Engine (style_docs/design.md acceptance matrix). New tests only; the legacy
// test files are unchanged and their helpers (make_engine, Fail_Alloc, snap_of,
// expect_ok, sel) are reused. Run:
//   odin test odin/editor -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:"$(raven home --create)/editor-styles-test"

import "core:fmt"
import "core:strings"
import "core:testing"
import "../decor"
import "../document"
import hl "../highlight"
import "../vim"

// ---- helpers --------------------------------------------------------------

STYLE_TEXT :: "fn main() {\n    let s = \"héllo\"; /* open\n  still */ 1\n}\n// 漢字 😀\n"

style_engine :: proc(
	t: ^testing.T,
	text: string,
	lang: hl.Language_Id = .PlainText,
	vim_on := false,
	loc := #caller_location,
) -> Engine {
	e: Engine
	cfg := config_default()
	cfg.language = lang
	cfg.vim_enabled = vim_on
	testing.expect_value(t, engine_init(&e, text, cfg), Error.None, loc = loc)
	return e
}

// Canonical dump of every owner entry in traversal order (temp allocated).
style_dump :: proc(e: ^Engine, ids := true) -> string {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	s := engine_decor(e)
	if ids {
		fmt.sbprintf(&b, "u%d r%d|", s.uid, s.revision)
	}
	for i in 0 ..< decor.store_mark_count(s) {
		owner, m, _ := decor.store_mark_at(s, i)
		fmt.sbprintf(&b, "%s:%d-%d/%v;", owner, m.from, m.to, m.style.min_width)
	}
	fmt.sbprintf(&b, "|")
	for i in 0 ..< decor.store_line_format_count(s) {
		owner, f, _ := decor.store_line_format_at(s, i)
		text := ""
		if gm, ok := f.style.gutter_marker.?; ok {
			text = gm.text
		}
		fmt.sbprintf(&b, "%s@%d:%s;", owner, f.pos, text)
	}
	return strings.to_string(b)
}

style_tokens_equal :: proc(a, b: []hl.Line_Token) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i].from != b[i].from || a[i].to != b[i].to || a[i].tag != b[i].tag {
			return false
		}
	}
	return true
}

style_batches_equal :: proc(a, b: ^hl.Batch) -> bool {
	if a.first != b.first || a.approximate != b.approximate || len(a.offsets) != len(b.offsets) {
		return false
	}
	for i in 0 ..< len(a.offsets) {
		if a.offsets[i] != b.offsets[i] {
			return false
		}
	}
	return style_tokens_equal(a.tokens[:], b.tokens[:])
}

// Requests [from, to) and compares every row with an uncached sequential scan
// from the language start state.
style_expect_exact :: proc(t: ^testing.T, e: ^Engine, from, to: uint, loc := #caller_location) {
	batch, err := engine_tokens_for_lines(e, from, to)
	defer hl.batch_destroy(&batch)
	testing.expect_value(t, err, Error.None, loc = loc)
	testing.expect(t, !batch.approximate, "exact batch expected", loc = loc)
	n := document.document_line_count(&e.doc)
	first := min(from, n)
	last := clamp(to, first, n)
	testing.expect_value(t, batch.first, first, loc = loc)
	testing.expect_value(t, uint(len(batch.offsets)), last - first + 1, loc = loc)
	state := hl.start_state(e.language)
	for row in 0 ..< last {
		toks, next, terr := hl.tokenize_line(e.language, document.document_line_text(&e.doc, row), state)
		testing.expect_value(t, terr, hl.Error.None, loc = loc)
		hl.state_destroy(&state)
		state = next
		if row >= first {
			got := hl.batch_line(&batch, row - first)
			testing.expect(t, style_tokens_equal(got, toks[:]), "row tokens differ from sequential scan", loc = loc)
			for tok in got {
				abs_from, abs_to, aok := engine_line_token_range(e, row, tok)
				testing.expect(t, aok && abs_from <= abs_to && abs_to <= document.document_len(&e.doc), "absolute token range", loc = loc)
			}
		}
		hl.tokens_destroy(&toks)
	}
	hl.state_destroy(&state)
}

style_big_text :: proc(rows: int) -> string {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	for i in 0 ..< rows {
		if i > 0 {
			strings.write_byte(&b, '\n')
		}
		strings.write_string(&b, "let value = 1;")
	}
	return strings.to_string(b)
}

// ---- defaults, config and palette -----------------------------------------

@(test)
style_defaults_are_dormant :: proc(t: ^testing.T) {
	e := style_engine(t, "a\nb")
	defer engine_destroy(&e)
	testing.expect_value(t, engine_language(&e), hl.Language_Id.PlainText)
	testing.expect_value(t, engine_revision(&e), u64(0))
	testing.expect(t, e.decor_store.ready, "empty store is initialized")
	testing.expect_value(t, decor.store_owner_count_marks(engine_decor(&e)), 0)
	testing.expect_value(t, decor.store_revision(engine_decor(&e)), u64(0))
	testing.expect(t, !e.palette.ready, "fallback palette stays dormant")
	testing.expect(t, !e.lexer.ready, "highlighter stays dormant")
	testing.expect(t, !engine_highlight_is_approximate(&e))
	done, err := engine_catch_up_highlight(&e)
	testing.expect(t, done && err == .None, "dormant catch up is done")
	testing.expect(t, !e.lexer.ready, "catch up must not allocate a highlighter")
	// passive queries leave everything dormant
	_ = engine_decor(&e)
	_ = engine_decor_mut(&e)
	testing.expect(t, !e.palette.ready && !e.lexer.ready)
	testing.expect_value(t, engine_decor(&e), engine_decor_mut(&e))
}

@(test)
style_palette_fallback_matches_decor :: proc(t: ^testing.T) {
	e := style_engine(t, "x")
	defer engine_destroy(&e)
	p, err := engine_palette(&e)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, p != nil && p.ready)
	ref: decor.Palette
	testing.expect_value(t, decor.palette_init_fallback(&ref), decor.Error.None)
	defer decor.palette_destroy(&ref)
	testing.expect_value(t, decor.palette_token_count(p), decor.palette_token_count(&ref))
	testing.expect_value(t, p.text, ref.text)
	testing.expect_value(t, p.background, ref.background)
	for d in decor.DEFAULT_TOKENS {
		c, ok := decor.palette_token_color(p, d.name)
		want, _ := decor.palette_token_color(&ref, d.name)
		testing.expect(t, ok && c == want, "default token color")
	}
	p2, err2 := engine_palette(&e)
	testing.expect_value(t, err2, Error.None)
	testing.expect(t, p2 == p, "materialized palette has a stable address")
}

@(test)
style_config_palette_is_copied :: proc(t: ^testing.T) {
	custom: decor.Palette
	testing.expect_value(t, decor.palette_init_default(&custom), decor.Error.None)
	testing.expect_value(t, decor.palette_set_token(&custom, "my-tag", decor.Rgba{0.1, 0.2, 0.3, 1}), decor.Error.None)
	testing.expect(t, decor.palette_remove_token(&custom, "keyword"))
	custom.text = decor.Rgba{1, 0, 0, 1}

	e: Engine
	cfg := config_default()
	cfg.palette = &custom
	testing.expect_value(t, engine_init(&e, "x", cfg), Error.None)
	defer engine_destroy(&e)
	testing.expect(t, e.palette.ready, "configured palette is cloned at init")

	// Mutate and destroy the caller's palette; the engine copy is independent.
	testing.expect_value(t, decor.palette_set_token(&custom, "my-tag", decor.Rgba{0.9, 0.9, 0.9, 1}), decor.Error.None)
	decor.palette_destroy(&custom)

	p, err := engine_palette(&e)
	testing.expect_value(t, err, Error.None)
	c, ok := decor.palette_token_color(p, "my-tag")
	testing.expect(t, ok && c == decor.Rgba{0.1, 0.2, 0.3, 1}, "custom tag survives caller mutation")
	_, has_kw := decor.palette_token_color(p, "keyword")
	testing.expect(t, !has_kw, "removed key stays removed")
	testing.expect_value(t, p.text, decor.Rgba{1, 0, 0, 1})
}

@(test)
style_config_rejects_bad_inputs :: proc(t: ^testing.T) {
	e: Engine
	cfg := config_default()
	unready: decor.Palette
	cfg.palette = &unready
	testing.expect_value(t, engine_init(&e, "x", cfg), Error.Invalid_Config)
	testing.expect(t, !e.ready)
	cfg.palette = nil
	cfg.language = hl.Language_Id(200)
	testing.expect_value(t, engine_init(&e, "x", cfg), Error.Invalid_Config)
	testing.expect(t, !e.ready)

	ok_e := style_engine(t, "x")
	defer engine_destroy(&ok_e)
	rev := engine_revision(&ok_e)
	testing.expect_value(t, engine_set_language(&ok_e, hl.Language_Id(99)), Error.Invalid_Config)
	testing.expect_value(t, engine_revision(&ok_e), rev)
	testing.expect_value(t, engine_language(&ok_e), hl.Language_Id.PlainText)
}

// ---- Rust fixture with Vim ------------------------------------------------

@(test)
style_rust_engine_and_vim :: proc(t: ^testing.T) {
	e: Engine
	cfg := config_default()
	cfg.language = .Rust
	cfg.vim_enabled = true
	testing.expect_value(t, engine_init(&e, RUST_SAMPLE, cfg), Error.None)
	defer engine_destroy(&e)
	testing.expect_value(t, engine_language(&e), hl.Language_Id.Rust)
	testing.expect(t, !engine_is_dirty(&e))
	testing.expect_value(t, engine_cursor_shape(&e), vim.Cursor_Shape.Block)

	consumed, _, _, verr := engine_handle_vim_key(&e, "i", false)
	testing.expect(t, consumed && verr == .None)
	testing.expect_value(t, engine_cursor_shape(&e), vim.Cursor_Shape.Bar)
	testing.expect(t, engine_allows_text_input(&e))

	applied, err := engine_insert_text(&e, "// hello\n")
	expect_ok(t, applied, err)
	testing.expect(t, engine_is_dirty(&e))
	testing.expect_value(t, rows_of(&e), uint(5))
	style_expect_exact(t, &e, 0, 5)
	{
		batch, berr := engine_tokens_for_lines(&e, 0, 1)
		defer hl.batch_destroy(&batch)
		testing.expect_value(t, berr, Error.None)
		row := hl.batch_line(&batch, 0)
		testing.expect(t, len(row) == 1 && row[0].tag == hl.TAG_COMMENT && row[0].from == 0 && row[0].to == 8, "comment token")
	}

	applied, err = engine_undo(&e)
	expect_ok(t, applied, err)
	testing.expect(t, !engine_is_dirty(&e))
	testing.expect_value(t, rows_of(&e), uint(4))
	style_expect_exact(t, &e, 0, 4)

	applied, err = engine_redo(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, rows_of(&e), uint(5))
	testing.expect_value(t, engine_revision(&e), u64(3)) // the i key does not bump; insert, undo, redo each bump
	style_expect_exact(t, &e, 0, 5)
}

// ---- Rust offscreen convergence --------------------------------------------

@(test)
style_rust_offscreen_convergence :: proc(t: ^testing.T) {
	e: Engine
	cfg := config_default()
	cfg.language = .Rust
	testing.expect_value(t, engine_init(&e, style_big_text(7000), cfg), Error.None)
	defer engine_destroy(&e)
	testing.expect(t, !engine_highlight_is_approximate(&e))
	applied, err := engine_apply_edit(&e, document.Edit{0, 0, "/*"}, document.selection_cursor(2), .Input_Type, true)
	expect_ok(t, applied, err)

	first, ferr := engine_tokens_for_lines(&e, 6500, 6501)
	testing.expect_value(t, ferr, Error.None)
	testing.expect(t, first.approximate && engine_highlight_is_approximate(&e), "far request is approximate")
	hl.batch_destroy(&first)

	done, derr := engine_catch_up_highlight(&e)
	testing.expect(t, !done && derr == .None, "first bounded advance is not done")
	steps := 1
	for !done && steps < 64 {
		done, derr = engine_catch_up_highlight(&e)
		testing.expect_value(t, derr, Error.None)
		steps += 1
	}
	testing.expect(t, done, "catch up converges within the remaining-distance bound")
	testing.expect(t, steps <= 5, "catch up is bounded by distance / budget")
	testing.expect(t, engine_highlight_is_approximate(&e), "catch up never clears approximation")

	style_expect_exact(t, &e, 6500, 6501)
	testing.expect(t, !engine_highlight_is_approximate(&e), "exact re-request publishes")

	// Warm checkpoints, then an edit during refinement.
	applied, err = engine_apply_edit(&e, document.Edit{0, 2, ""}, document.selection_cursor(0), .Input_Type, true)
	expect_ok(t, applied, err)
	probe, perr := engine_tokens_for_lines(&e, 6400, 6401)
	testing.expect_value(t, perr, Error.None)
	hl.batch_destroy(&probe)
	_, _ = engine_catch_up_highlight(&e)
	applied, err = engine_apply_edit(&e, document.Edit{0, 0, "/*"}, document.selection_cursor(2), .Input_Type, true)
	expect_ok(t, applied, err)
	for i in 0 ..< 16 {
		d, cerr := engine_catch_up_highlight(&e)
		testing.expect_value(t, cerr, Error.None)
		if d {
			break
		}
		testing.expect(t, i < 15, "catch up after edit converges")
	}
	style_expect_exact(t, &e, 6500, 6501)
}

// ---- Range and language -----------------------------------------------------

@(test)
style_ranges_and_unicode :: proc(t: ^testing.T) {
	texts := [?]string{"", "\n", "a\r\nb\t\"c\"\r\n", "漢 😀 é\n// x", "{\"k\": [1, {\"z\": null}]}\n[true,\nfalse]", "# h\n```\ncode\n```\nok"}
	langs := [?]hl.Language_Id{.PlainText, .Json, .Rust, .Markdown, .TypeScript}
	for text in texts {
		for lang in langs {
			e := style_engine(t, text, lang)
			n := document.document_line_count(&e.doc)
			style_expect_exact(t, &e, 0, n)
			style_expect_exact(t, &e, n, n + 5) // EOF: empty request keeps a sentinel
			style_expect_exact(t, &e, 3, 1) // reversed
			style_expect_exact(t, &e, 0, 1000) // oversized
			style_expect_exact(t, &e, 0, 1) // backward request after a forward one
			engine_destroy(&e)
		}
	}
	// Empty request: one sentinel offset.
	e := style_engine(t, "a\nb", .Rust)
	defer engine_destroy(&e)
	batch, err := engine_tokens_for_lines(&e, 1, 1)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(batch.offsets), 1)
	hl.batch_destroy(&batch)
}

@(test)
style_language_switch_and_reset :: proc(t: ^testing.T) {
	e := style_engine(t, "// c\nlet x = 1;\n", .Rust)
	defer engine_destroy(&e)
	applied, err := engine_insert_text(&e, "z")
	expect_ok(t, applied, err)
	tr := engine_transition(&e)
	style_expect_exact(t, &e, 0, 3)
	testing.expect(t, e.lexer.ready)
	rev := engine_revision(&e)

	// Same-ID assignment still resets and bumps once; the transition is kept.
	testing.expect_value(t, engine_set_language(&e, .Rust), Error.None)
	testing.expect_value(t, engine_revision(&e), rev + 1)
	testing.expect_value(t, engine_transition(&e), tr)
	testing.expect_value(t, hl.highlighter_furthest(&e.lexer), uint(0))
	testing.expect_value(t, hl.highlighter_checkpoint_count(&e.lexer), uint(1))

	testing.expect_value(t, engine_set_language(&e, .TypeScript), Error.None)
	testing.expect_value(t, engine_language(&e), hl.Language_Id.TypeScript)
	style_expect_exact(t, &e, 0, 3)

	// PlainText releases the highlighter; the next request re-creates it.
	testing.expect_value(t, engine_set_language(&e, .PlainText), Error.None)
	testing.expect(t, !e.lexer.ready, "plaintext assignment returns to dormant")
	style_expect_exact(t, &e, 0, 3)
	testing.expect(t, e.lexer.ready, "explicit plaintext request uses the common path")

	// Revision exhaustion refuses without changing anything.
	e.revision = max(u64)
	testing.expect_value(t, engine_set_language(&e, .Json), Error.Overflow)
	testing.expect_value(t, engine_language(&e), hl.Language_Id.PlainText)
}

// ---- Owners and mapping -----------------------------------------------------

@(test)
style_owner_mapping_semantics :: proc(t: ^testing.T) {
	e := style_engine(t, "abcdef\nghij")
	defer engine_destroy(&e)
	store := engine_decor(&e)
	uid := store.uid
	marks := []decor.Mark {
		{from = 2, to = 4},
		{from = 0, to = 6},
		{from = 3, to = 3, style = decor.Mark_Style{min_width = f32(2)}},
		{from = 2, to = 4}, // duplicate
	}
	// owners inserted in reverse byte order
	testing.expect_value(t, engine_set_marks(&e, "zz", marks), Error.None)
	testing.expect_value(t, engine_set_marks(&e, "", nil), Error.None) // empty owner key and list
	testing.expect_value(t, engine_set_marks(&e, "a", marks[:1]), Error.None)
	fmts := []decor.Line_Format {
		{pos = 0, style = decor.Line_Format_Style{gutter_marker = decor.Gutter_Marker{"▶", {1, 0, 0, 1}}}},
		{pos = 3},
		{pos = 5},
		{pos = 8},
	}
	testing.expect_value(t, engine_set_line_formats(&e, "f", fmts), Error.None)
	testing.expect_value(t, store.revision, u64(4))
	testing.expect_value(t, decor.store_owner_count_marks(store), 3)

	before_rev := engine_revision(&e)
	// Replace [1, 5) by "": interior marks vanish, min_width collapses, formats
	// strictly inside drop, touching ones survive.
	applied, err := engine_apply_edit(&e, document.Edit{1, 5, ""}, document.selection_cursor(1), .Input_Type, true)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_revision(&e), before_rev + 1)
	testing.expect_value(t, store.revision, u64(5)) // mapped exactly once
	testing.expect_value(t, store.uid, uid)
	testing.expect(t, store == engine_decor_mut(&e), "stable store address")

	zz, _ := decor.store_owner_marks(store, "zz")
	testing.expect_value(t, len(zz), 2)
	testing.expect_value(t, zz[0].from, uint(0))
	testing.expect_value(t, zz[0].to, uint(2))
	testing.expect_value(t, zz[1].from, uint(1)) // min_width collapse at mapped start
	testing.expect_value(t, zz[1].to, uint(1))
	a, _ := decor.store_owner_marks(store, "a")
	testing.expect_value(t, len(a), 0)
	empty_owner, found := decor.store_owner_marks(store, "")
	testing.expect(t, found && len(empty_owner) == 0, "empty owner survives")
	f, _ := decor.store_owner_formats(store, "f")
	testing.expect_value(t, len(f), 3) // pos 3 was strictly interior
	testing.expect_value(t, f[0].pos, uint(0))
	testing.expect_value(t, f[1].pos, uint(1)) // old 5 == edit.to
	testing.expect_value(t, f[2].pos, uint(4)) // old 8 -> 8 - 4
	gm, gok := f[0].style.gutter_marker.?
	testing.expect(t, gok && gm.text == "▶", "marker text owned by the store")

	// Resolved rows are independent of the store.
	rl, rerr := decor.store_resolve_line_formats(store, engine_doc(&e))
	testing.expect_value(t, rerr, decor.Error.None)
	defer decor.resolved_destroy(&rl)
	testing.expect_value(t, len(rl.rows), 3)
	testing.expect_value(t, engine_clear_line_formats(&e, "f"), Error.None)
	testing.expect_value(t, len(rl.rows), 3)

	// Ownerless store: edits do not touch the store revision.
	e2 := style_engine(t, "abc")
	defer engine_destroy(&e2)
	applied, err = engine_apply_edit(&e2, document.Edit{0, 0, "x"}, document.selection_cursor(1), .Input_Type, true)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_decor(&e2).revision, u64(0))
}

@(test)
style_edit_shapes_across_checkpoints :: proc(t: ^testing.T) {
	// 100 rows so deltas cross the default 32-row checkpoint boundaries.
	text := style_big_text(100)
	deltas := [?]struct {
		from, to: uint,
		ins:      string,
	}{{0, 0, "\n"}, {14, 15, ""}, {20, 20, "x\ny\nz"}, {30, 60, "q\n"}, {10, 10, ""}, {0, 14, "// c\n"}}
	for d, i in deltas {
		e := style_engine(t, text, .Rust)
		style_expect_exact(t, &e, 0, 100) // warm checkpoints
		testing.expect_value(t, engine_set_marks(&e, "o", []decor.Mark{{from = 5, to = 40}}), Error.None)
		applied, err := engine_apply_edit(&e, document.Edit{d.from, d.to, d.ins}, document.selection_cursor(d.from), .Input_Type, true)
		expect_ok(t, applied, err)
		tr := engine_transition(&e)
		testing.expect_value(t, tr.kind, Transition_Kind.Edit)
		testing.expect_value(t, hl.highlighter_changed_through(&e.lexer), tr.last_line)
		testing.expect_value(t, engine_decor(&e).revision, u64(2))
		style_expect_exact(t, &e, 0, document.document_line_count(&e.doc))
		_ = i
		engine_destroy(&e)
	}
}

// ---- All edit routes ---------------------------------------------------------

@(test)
style_vim_routes_map_once :: proc(t: ^testing.T) {
	e := style_engine(t, "abc\ndef", .PlainText, true)
	defer engine_destroy(&e)
	testing.expect_value(t, engine_set_marks(&e, "o", []decor.Mark{{from = 1, to = 3}}), Error.None)
	store := engine_decor(&e)
	testing.expect_value(t, store.revision, u64(1))

	// Motions do not touch styles.
	consumed, _, _, verr := engine_handle_vim_key(&e, "l", false)
	testing.expect(t, consumed && verr == .None)
	testing.expect_value(t, store.revision, u64(1))
	engine_set_selection(&e, sel(0, 0))

	consumed, _, _, verr = engine_handle_vim_key(&e, "x", false)
	testing.expect(t, consumed && verr == .None)
	testing.expect_value(t, engine_text(&e), "bc\ndef")
	m, _ := decor.store_owner_marks(store, "o")
	testing.expect(t, len(m) == 1 && m[0].from == 0 && m[0].to == 2, "x maps once")
	testing.expect_value(t, store.revision, u64(2))

	consumed, _, _, verr = engine_handle_vim_key(&e, "u", false)
	testing.expect(t, consumed && verr == .None)
	testing.expect_value(t, engine_text(&e), "abc\ndef")
	m, _ = decor.store_owner_marks(store, "o")
	testing.expect(t, len(m) == 1 && m[0].from == 0 && m[0].to == 2, "undo never infers an inverse edit")
	testing.expect_value(t, store.revision, u64(2))

	consumed, _, _, verr = engine_handle_vim_key(&e, "r", true)
	testing.expect(t, consumed && verr == .None)
	testing.expect_value(t, engine_text(&e), "bc\ndef")
	testing.expect_value(t, store.revision, u64(2))
}

@(test)
style_edit_routes_and_denials :: proc(t: ^testing.T) {
	e := style_engine(t, "ab\ncd", .Rust)
	defer engine_destroy(&e)
	style_expect_exact(t, &e, 0, 2)
	testing.expect_value(t, engine_set_marks(&e, "o", []decor.Mark{{from = 0, to = 5}}), Error.None)
	engine_set_read_only(&e, true)
	dump := style_dump(&e)
	before := snap_of(&e)
	applied, err := engine_apply_edit(&e, document.Edit{0, 0, "x"}, document.selection_cursor(1), .Input_Type, true)
	expect_rejected(t, applied, err)
	testing.expect_value(t, snap_of(&e), before)
	testing.expect_value(t, style_dump(&e), dump)
	// programmatic bypass maps and invalidates
	applied, err = engine_apply_edit(&e, document.Edit{0, 0, "x"}, document.selection_cursor(1), .Programmatic, false)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_decor(&e).revision, u64(2))
	// unrecorded, equal text and accepted empty replacement still map once
	applied, err = engine_apply_edit(&e, document.Edit{0, 1, "x"}, document.selection_cursor(1), .Programmatic, false)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_decor(&e).revision, u64(3))
	applied, err = engine_apply_edit(&e, document.Edit{1, 1, ""}, document.selection_cursor(1), .Programmatic, true)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_decor(&e).revision, u64(4))
	// invalid interior offset / malformed bytes: rejected before decor mapping
	dump = style_dump(&e)
	applied, err = engine_apply_edit(&e, document.Edit{0, 0, "\xff"}, document.selection_cursor(0), .Programmatic, true)
	testing.expect(t, !applied && err == .Invalid_Utf8)
	testing.expect_value(t, style_dump(&e), dump)
	e2 := style_engine(t, "é", .Rust)
	defer engine_destroy(&e2)
	testing.expect_value(t, engine_set_marks(&e2, "o", []decor.Mark{{from = 0, to = 2}}), Error.None)
	d2 := style_dump(&e2)
	applied, err = engine_apply_edit(&e2, document.Edit{1, 1, "x"}, document.selection_cursor(0), .Programmatic, true)
	testing.expect(t, !applied && err == .None, "interior byte rejected")
	testing.expect_value(t, style_dump(&e2), d2)
	// stale offsets from a reset map numerically; overflow is a clean error
	testing.expect_value(t, engine_set_doc(&e2, ""), Error.None)
	testing.expect_value(t, style_dump(&e2), d2) // raw owners retained across load
}

// ---- Reset, load and undo parity -------------------------------------------

@(test)
style_reset_load_undo_parity :: proc(t: ^testing.T) {
	e := style_engine(t, STYLE_TEXT, .Rust)
	defer engine_destroy(&e)
	style_expect_exact(t, &e, 2, 5)
	testing.expect_value(t, hl.highlighter_furthest(&e.lexer), uint(2))
	testing.expect_value(t, engine_set_marks(&e, "o", []decor.Mark{{from = 1, to = 60}}), Error.None) // beyond the new EOF later
	dump := style_dump(&e)

	testing.expect_value(t, engine_set_doc(&e, "x"), Error.None)
	testing.expect_value(t, style_dump(&e), dump) // raw owners and revision retained
	testing.expect_value(t, hl.highlighter_furthest(&e.lexer), uint(0))
	testing.expect_value(t, hl.highlighter_checkpoint_count(&e.lexer), uint(1))
	testing.expect_value(t, engine_transition(&e).kind, Transition_Kind.Reset)
	style_expect_exact(t, &e, 0, 1)

	// load of an equal document also resets
	testing.expect_value(t, engine_set_doc(&e, "x"), Error.None)
	testing.expect_value(t, hl.highlighter_furthest(&e.lexer), uint(0))

	applied, err := engine_insert_text(&e, "/* a\n")
	expect_ok(t, applied, err)
	style_expect_exact(t, &e, 1, 2)
	testing.expect_value(t, hl.highlighter_furthest(&e.lexer), uint(1))
	dump = style_dump(&e)
	applied, err = engine_undo(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, style_dump(&e), dump) // no remapping on restore
	testing.expect_value(t, hl.highlighter_furthest(&e.lexer), uint(0))
	style_expect_exact(t, &e, 0, 1)
	applied, err = engine_redo(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, style_dump(&e), dump)
	style_expect_exact(t, &e, 0, 2)

	// empty stacks and failed load do nothing
	e2 := style_engine(t, "q", .Rust)
	defer engine_destroy(&e2)
	style_expect_exact(t, &e2, 0, 1)
	applied, err = engine_undo(&e2)
	expect_rejected(t, applied, err)
	testing.expect_value(t, engine_set_doc(&e2, "\xff"), Error.Invalid_Utf8)
	testing.expect_value(t, hl.highlighter_checkpoint_count(&e2.lexer) >= 1, true)
}

// ---- Clone, aliasing and ownership ------------------------------------------

@(test)
style_clone_mid_refinement :: proc(t: ^testing.T) {
	e := style_engine(t, style_big_text(7000), .Rust)
	applied, err := engine_apply_edit(&e, document.Edit{0, 0, "/*"}, document.selection_cursor(2), .Input_Type, true)
	expect_ok(t, applied, err)
	_, _ = engine_palette(&e)
	testing.expect_value(t, engine_set_marks(&e, "o", []decor.Mark{{from = 1, to = 9}}), Error.None)
	far, ferr := engine_tokens_for_lines(&e, 6500, 6501)
	testing.expect_value(t, ferr, Error.None)
	hl.batch_destroy(&far)
	_, _ = engine_catch_up_highlight(&e)

	c: Engine
	testing.expect_value(t, engine_clone(&c, &e), Error.None)
	testing.expect(t, engine_highlight_is_approximate(&c), "approximate state is cloned")
	testing.expect(t, c.palette.ready && c.lexer.ready)
	testing.expect(t, engine_decor(&c) != engine_decor(&e) && engine_decor(&c).uid != engine_decor(&e).uid, "distinct store identity")
	testing.expect_value(t, style_dump(&c, false), style_dump(&e, false))
	cline, _ := hl.highlighter_cursor(&c.lexer)
	eline, _ := hl.highlighter_cursor(&e.lexer)
	testing.expect_value(t, cline, eline)
	testing.expect_value(t, hl.highlighter_furthest(&c.lexer), hl.highlighter_furthest(&e.lexer))
	testing.expect_value(t, hl.highlighter_checkpoint_count(&c.lexer), hl.highlighter_checkpoint_count(&e.lexer))

	// Same observable future in both engines.
	for _ in 0 ..< 8 {
		d1, e1 := engine_catch_up_highlight(&e)
		d2, e2 := engine_catch_up_highlight(&c)
		testing.expect(t, d1 == d2 && e1 == .None && e2 == .None, "done sequences agree")
		if d1 {
			break
		}
	}
	b1, x1 := engine_tokens_for_lines(&e, 6500, 6501)
	b2, x2 := engine_tokens_for_lines(&c, 6500, 6501)
	testing.expect(t, x1 == .None && x2 == .None && style_batches_equal(&b1, &b2), "batches agree")
	hl.batch_destroy(&b1)
	hl.batch_destroy(&b2)

	// Independent mutation, then destroy in the other order.
	testing.expect_value(t, engine_clear_marks(&c, "o"), Error.None)
	testing.expect_value(t, decor.store_owner_count_marks(engine_decor(&e)), 1)
	applied, err = engine_apply_edit(&e, document.Edit{0, 2, ""}, document.selection_cursor(0), .Input_Type, true)
	expect_ok(t, applied, err)
	testing.expect_value(t, document.document_text(&c.doc)[0:2], "/*")
	engine_destroy(&e)
	style_expect_exact(t, &c, 6500, 6501)
	engine_destroy(&c)
}

@(test)
style_dormant_clone_stays_dormant :: proc(t: ^testing.T) {
	e := style_engine(t, "a\nb", .Json)
	defer engine_destroy(&e)
	c: Engine
	testing.expect_value(t, engine_clone(&c, &e), Error.None)
	defer engine_destroy(&c)
	testing.expect(t, !c.palette.ready && !c.lexer.ready)
	testing.expect_value(t, engine_language(&c), hl.Language_Id.Json)
	style_expect_exact(t, &c, 0, 2)
	testing.expect(t, !e.lexer.ready, "source is unaffected by the clone's request")
}

@(test)
style_json_clone_owns_nested_state :: proc(t: ^testing.T) {
	e := style_engine(t, "{\"a\": [1,\n{\"b\": [\n2,\n3]}]}\n", .Json)
	style_expect_exact(t, &e, 0, 2)
	c: Engine
	testing.expect_value(t, engine_clone(&c, &e), Error.None)
	engine_destroy(&e) // nested stacks must not be shared
	style_expect_exact(t, &c, 0, 6)
	engine_destroy(&c)
}

@(test)
style_aliased_inputs_are_safe :: proc(t: ^testing.T) {
	e := style_engine(t, "abcdef")
	defer engine_destroy(&e)
	fm := []decor.Line_Format{{pos = 1, style = decor.Line_Format_Style{gutter_marker = decor.Gutter_Marker{"mk", {0, 0, 1, 1}}}}}
	testing.expect_value(t, engine_set_line_formats(&e, "key", fm), Error.None)
	testing.expect_value(t, engine_set_marks(&e, "key", []decor.Mark{{from = 0, to = 2}}), Error.None)
	// Reuse the stored key, list and marker text as the new input.
	store := engine_decor(&e)
	stored_fm, _ := decor.store_owner_formats(store, "key")
	owner := string(store.formats[0].key)
	testing.expect_value(t, engine_set_line_formats(&e, owner, stored_fm), Error.None)
	f, _ := decor.store_owner_formats(store, "key")
	gm, ok := f[0].style.gutter_marker.?
	testing.expect(t, ok && gm.text == "mk")
	// Clearing with the stored key aliasing the owner.
	testing.expect_value(t, engine_clear_marks(&e, string(store.marks[0].key)), Error.None)
	testing.expect_value(t, decor.store_owner_count_marks(store), 0)
	// An insertion borrowed from the engine's own text.
	applied, err := engine_apply_edit(&e, document.Edit{6, 6, engine_text(&e)[0:3]}, document.selection_cursor(9), .Input_Type, true)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), "abcdefabc")
	// Undo then redo with borrowed history bytes.
	applied, err = engine_undo(&e)
	expect_ok(t, applied, err)
	applied, err = engine_redo(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_text(&e), "abcdefabc")
	// Self-load from the document and the baseline.
	testing.expect_value(t, engine_set_doc(&e, engine_text(&e)), Error.None)
	testing.expect_value(t, engine_set_doc(&e, engine_clean_baseline(&e)), Error.None)
}

// ---- Allocation failures -----------------------------------------------------

Style_Scenario :: enum {
	Init_Palette,
	Palette,
	Edit_Owners,
	Vim_Replace,
	Clone_Full,
	Cold_Request,
	Warm_Request,
	Output_Alloc,
	Catch_Up,
	Set_Doc,
	Undo,
	Set_Marks,
	Set_Formats,
}

// Content digest of the Vim controller's observable snapshot (temp allocated).
style_vim_digest :: proc(e: ^Engine) -> string {
	snap, present := engine_vim_snapshot(e)
	return fmt.tprintf("%v %v", present, snap)
}

style_populate :: proc(t: ^testing.T, e: ^Engine) {
	marks := []decor.Mark{{from = 0, to = 5}, {from = 3, to = 40}}
	testing.expect_value(t, engine_set_marks(e, "b", marks), Error.None)
	testing.expect_value(t, engine_set_marks(e, "a", marks[1:]), Error.None)
	fm := []decor.Line_Format{{pos = 0, style = decor.Line_Format_Style{gutter_marker = decor.Gutter_Marker{"x", {1, 0, 0, 1}}}}, {pos = 30}}
	testing.expect_value(t, engine_set_line_formats(e, "z", fm), Error.None)
}

style_run_scenario :: proc(t: ^testing.T, sc: Style_Scenario) {
	failures := 0
	succeeded := false
	for limit in 0 ..< 4000 {
		fa := Fail_Alloc {
			backing = context.allocator,
			limit   = -1,
		}
		out_fa := Fail_Alloc {
			backing = context.allocator,
			limit   = -1,
		}
		e: Engine
		cfg := config_default()
		cfg.language = .Rust
		cfg.vim_enabled = sc == .Vim_Replace
		custom: decor.Palette
		if sc == .Init_Palette {
			testing.expect_value(t, decor.palette_init_default(&custom), decor.Error.None)
			cfg.palette = &custom
		}
		if sc == .Init_Palette {
			fa.limit = limit
		}
		text := STYLE_TEXT
		if sc == .Catch_Up {
			text = style_big_text(2100) // far enough that one request stays approximate
		}
		ierr := engine_init(&e, text, cfg, fail_allocator(&fa), context.allocator)
		fa.limit = -1
		if sc == .Init_Palette {
			decor.palette_destroy(&custom)
			if ierr != .None {
				failures += 1
				testing.expect_value(t, ierr, Error.Out_Of_Memory)
				testing.expect(t, !e.ready && !e.decor_store.ready && !e.palette.ready, "init failure leaves a zeroed engine")
				// Retry without failure injection succeeds from the zeroed value.
				retry_cfg := config_default()
				retry_cfg.language = .Rust
				testing.expect_value(t, engine_init(&e, text, retry_cfg), Error.None)
				engine_destroy(&e)
				continue
			}
			testing.expect(t, e.palette.ready)
			succeeded = true
			engine_destroy(&e)
			break
		}
		testing.expect_value(t, ierr, Error.None)
		style_populate(t, &e)
		applied: bool
		aerr: Error
		if sc == .Undo || sc == .Vim_Replace {
			applied, aerr = engine_insert_text(&e, "// pre\n")
			expect_ok(t, applied, aerr)
		}
		if sc == .Undo {
			applied, aerr = engine_undo(&e)
			expect_ok(t, applied, aerr)
			applied, aerr = engine_redo(&e)
			expect_ok(t, applied, aerr)
		}
		if sc == .Edit_Owners || sc == .Warm_Request || sc == .Clone_Full || sc == .Undo || sc == .Set_Doc {
			warm, werr := engine_tokens_for_lines(&e, 0, 3)
			testing.expect_value(t, werr, Error.None)
			hl.batch_destroy(&warm)
		}
		if sc == .Catch_Up {
			far, ferr := engine_tokens_for_lines(&e, 2050, 2051)
			testing.expect_value(t, ferr, Error.None)
			testing.expect(t, far.approximate, "setup request must be approximate")
			hl.batch_destroy(&far)
		}
		if sc == .Clone_Full {
			_, perr := engine_palette(&e)
			testing.expect_value(t, perr, Error.None)
		}
		before := snap_of(&e)
		dump := style_dump(&e)
		trans_before := engine_transition(&e)
		vim_before := style_vim_digest(&e)
		catch_done := true
		new_fm := []decor.Line_Format{{pos = 0, style = decor.Line_Format_Style{gutter_marker = decor.Gutter_Marker{"nm", {1, 0, 0, 1}}}}, {pos = 7}}
		marks_ptr: rawptr
		if ms, mfound := decor.store_owner_marks(engine_decor(&e), "b"); mfound {
			marks_ptr = raw_data(ms)
		}
		text_ptr := raw_data(document.document_text(&e.doc))
		lexer_ready := e.lexer.ready
		lexer_furthest := e.lexer.furthest

		fa.count = 0
		fa.limit = -1 if sc == .Output_Alloc else limit // the output allocator is separate
		out_fa.limit = limit if sc == .Output_Alloc else -1
		op_ok := false
		oerr: Error
		clone: Engine
		batch: hl.Batch
		switch sc {
		case .Init_Palette:
			unreachable()
		case .Palette:
			p, perr := engine_palette(&e)
			oerr = perr
			op_ok = perr == .None && p != nil
			if !op_ok {
				testing.expect(t, p == nil, "failed materialization returns nil")
			}
		case .Edit_Owners:
			applied, oerr = engine_apply_edit(&e, document.Edit{2, 20, "ZZ\n\n"}, document.selection_cursor(3), .Input_Type, true)
			op_ok = applied
		case .Vim_Replace:
			engine_set_selection(&e, sel(0, 0))
			before = snap_of(&e)
			dump = style_dump(&e)
			trans_before = engine_transition(&e)
			vim_before = style_vim_digest(&e)
			consumed: bool
			consumed, _, _, oerr = engine_handle_vim_key(&e, "x", false)
			op_ok = consumed && oerr == .None
		case .Clone_Full:
			oerr = engine_clone(&clone, &e, fail_allocator(&fa), context.allocator)
			op_ok = oerr == .None
		case .Cold_Request:
			batch, oerr = engine_tokens_for_lines(&e, 0, 5)
			op_ok = oerr == .None
		case .Warm_Request:
			batch, oerr = engine_tokens_for_lines(&e, 1, 5)
			op_ok = oerr == .None
		case .Output_Alloc:
			batch, oerr = engine_tokens_for_lines(&e, 0, 5, fail_allocator(&out_fa))
			op_ok = oerr == .None
		case .Catch_Up:
			catch_done, oerr = engine_catch_up_highlight(&e)
			op_ok = oerr == .None
		case .Set_Doc:
			oerr = engine_set_doc(&e, "load\ning\nlarger document\n日本語\n")
			op_ok = oerr == .None
		case .Undo:
			applied, oerr = engine_undo(&e)
			op_ok = applied
		case .Set_Marks:
			oerr = engine_set_marks(&e, "n", []decor.Mark{{from = 0, to = 3}, {from = 4, to = 9}})
			op_ok = oerr == .None
		case .Set_Formats:
			oerr = engine_set_line_formats(&e, "n", new_fm)
			op_ok = oerr == .None
		}
		fa.limit = -1
		out_fa.limit = -1

		if op_ok && oerr == .None {
			succeeded = true
			if sc == .Undo {
				testing.expect_value(t, limit, 0)
				testing.expect_value(t, fa.count, 0)
				testing.expect_value(t, engine_text(&e), text)
				testing.expect_value(t, style_dump(&e), dump)
				testing.expect_value(t, document.history_redo_depth(&e.history), uint(1))
				testing.expect_value(t, engine_transition(&e).kind, Transition_Kind.Reset)
			}
			if sc == .Clone_Full {
				testing.expect_value(t, style_dump(&clone, false), style_dump(&e, false))
				engine_destroy(&clone)
			}
			hl.batch_destroy(&batch)
			engine_destroy(&e)
			break
		}
		failures += 1
		testing.expect_value(t, oerr, Error.Out_Of_Memory)
		testing.expect(t, !clone.ready && !clone.decor_store.ready && !clone.lexer.ready && !clone.palette.ready, "failed clone is zeroed")
		testing.expect(t, batch.offsets == nil && batch.tokens == nil, "failed batch is zero")
		testing.expect_value(t, snap_of(&e), before)
		testing.expect_value(t, style_dump(&e), dump)
		testing.expect_value(t, engine_transition(&e), trans_before)
		testing.expect_value(t, style_vim_digest(&e), vim_before)
		if sc == .Catch_Up {
			testing.expect(t, !catch_done, "a failed catch up never reports done")
		}
		testing.expect(t, raw_data(document.document_text(&e.doc)) == text_ptr, "text borrow survives failure")
		if ms, mfound := decor.store_owner_marks(engine_decor(&e), "b"); mfound {
			testing.expect(t, raw_data(ms) == marks_ptr, "decoration borrow survives failure")
		}
		if sc == .Palette {
			testing.expect(t, !e.palette.ready, "failed palette stays dormant")
		}
		if sc == .Cold_Request {
			testing.expect(t, !e.lexer.ready, "failed first request leaves the highlighter dormant")
		}
		if sc != .Cold_Request && sc != .Palette {
			testing.expect_value(t, e.lexer.ready, lexer_ready)
			if lexer_ready && sc != .Warm_Request && sc != .Output_Alloc && sc != .Catch_Up {
				testing.expect_value(t, e.lexer.furthest, lexer_furthest)
			}
		}
		// A retry with the failure disabled succeeds.
		switch sc {
		case .Edit_Owners:
			applied, oerr = engine_apply_edit(&e, document.Edit{2, 20, "ZZ\n\n"}, document.selection_cursor(3), .Input_Type, true)
			expect_ok(t, applied, oerr)
		case .Cold_Request, .Warm_Request, .Output_Alloc:
			style_expect_exact(t, &e, 0, 5)
		case .Palette:
			_, oerr = engine_palette(&e)
			testing.expect_value(t, oerr, Error.None)
		case .Set_Doc:
			testing.expect_value(t, engine_set_doc(&e, "load"), Error.None)
		case .Vim_Replace:
			retry_consumed: bool
			retry_consumed, _, _, oerr = engine_handle_vim_key(&e, "x", false)
			testing.expect(t, retry_consumed && oerr == .None, "retry consumes the key")
		case .Clone_Full:
			retry: Engine
			oerr = engine_clone(&retry, &e)
			testing.expect_value(t, oerr, Error.None)
			testing.expect_value(t, style_dump(&retry, false), style_dump(&e, false))
			engine_destroy(&retry)
		case .Catch_Up:
			for _ in 0 ..< 64 {
				done, derr := engine_catch_up_highlight(&e)
				testing.expect_value(t, derr, Error.None)
				if done {
					break
				}
			}
			style_expect_exact(t, &e, 2050, 2051)
		case .Undo:
			applied, oerr = engine_undo(&e)
			expect_ok(t, applied, oerr)
		case .Set_Marks:
			testing.expect_value(t, engine_set_marks(&e, "n", []decor.Mark{{from = 0, to = 3}}), Error.None)
		case .Set_Formats:
			testing.expect_value(t, engine_set_line_formats(&e, "n", new_fm), Error.None)
		case .Init_Palette:
		}
		engine_destroy(&e)
	}
	testing.expect(t, succeeded, "the operation never succeeded within the sweep")
	if sc != .Undo {
		testing.expect(t, failures > 0, "no allocation failure was exercised")
	}
}

@(test)
style_failure_init_palette :: proc(t: ^testing.T) {
	style_run_scenario(t, .Init_Palette)
}

@(test)
style_failure_palette :: proc(t: ^testing.T) {
	style_run_scenario(t, .Palette)
}

@(test)
style_failure_edit_owners :: proc(t: ^testing.T) {
	style_run_scenario(t, .Edit_Owners)
}

@(test)
style_failure_vim_replace :: proc(t: ^testing.T) {
	style_run_scenario(t, .Vim_Replace)
}

@(test)
style_failure_clone_full :: proc(t: ^testing.T) {
	style_run_scenario(t, .Clone_Full)
}

@(test)
style_failure_cold_request :: proc(t: ^testing.T) {
	style_run_scenario(t, .Cold_Request)
}

@(test)
style_failure_warm_request :: proc(t: ^testing.T) {
	style_run_scenario(t, .Warm_Request)
}

@(test)
style_failure_output_alloc :: proc(t: ^testing.T) {
	style_run_scenario(t, .Output_Alloc)
}

@(test)
style_failure_catch_up :: proc(t: ^testing.T) {
	style_run_scenario(t, .Catch_Up)
}

@(test)
style_failure_set_doc :: proc(t: ^testing.T) {
	style_run_scenario(t, .Set_Doc)
}

@(test)
style_failure_undo :: proc(t: ^testing.T) {
	style_run_scenario(t, .Undo)
}

@(test)
style_failure_set_marks :: proc(t: ^testing.T) {
	style_run_scenario(t, .Set_Marks)
}

@(test)
style_failure_set_formats :: proc(t: ^testing.T) {
	style_run_scenario(t, .Set_Formats)
}

// Overflow of the store revision refuses the edit before anything is published.
@(test)
style_store_revision_overflow_is_atomic :: proc(t: ^testing.T) {
	e := style_engine(t, "abc", .Rust)
	defer engine_destroy(&e)
	testing.expect_value(t, engine_set_marks(&e, "o", []decor.Mark{{from = 0, to = 2}}), Error.None)
	engine_decor_mut(&e).revision = max(u64)
	before := snap_of(&e)
	dump := style_dump(&e)
	applied, err := engine_apply_edit(&e, document.Edit{0, 0, "x"}, document.selection_cursor(1), .Input_Type, true)
	testing.expect(t, !applied && err == .Overflow)
	testing.expect_value(t, snap_of(&e), before)
	testing.expect_value(t, style_dump(&e), dump)
}
