#+build darwin
#+test
package metalview

// Round-2 regressions and acceptance-matrix coverage for incremental syntax color
// (syntax-docs/review.md findings 1, 2, 5 and 6). Added before the fixes: each of the two
// cache tests below fails against the reviewed implementation. No native window is made;
// the GPU tests need a Metal device and a private offscreen target.

import "core:math"
import "core:mem"
import "core:strings"
import "core:testing"
import "../document"
import "../editor"
import hl "../highlight"
import text "../../vendor/gekko/text"
import ui "../../vendor/gekko/ui"

// Resident rows' committed colors equal an uncached tokenization of `lang` folded from
// row zero (the independent oracle; shares nothing with the incremental highlighter).
expect_rows_match_lang :: proc(t: ^testing.T, hn: ^Harness, lang: hl.Language_Id, loc := #caller_location) -> bool {
	doc := editor.engine_doc(&hn.eng)
	state := hl.start_state(lang)
	defer hl.state_destroy(&state)
	all := true
	for r in 0 ..< document.document_line_count(doc) {
		src := document.document_line_text(doc, r)
		toks, next, err := hl.tokenize_line(lang, src, state)
		if !testing.expect_value(t, err, hl.Error.None, loc = loc) {return false}
		if e := row_entry(&hn.view, r); e != nil {
			out := make([dynamic]text.Color_Run, context.temp_allocator)
			pal, perr := editor.engine_palette(&hn.eng)
			testing.expect_value(t, perr, editor.Error.None, loc = loc)
			testing.expect_value(t, syntax_map_tokens(&e.dmap, entry_source(e), toks[:], hn.view.style.text, &out, pal), Run_Error.None, loc = loc)
			if !runs_equal(e.raster.runs, out[:]) {
				testing.expectf(t, false, "row %d colors differ from the full tokenization (%v)", r, lang, loc = loc)
				all = false
			}
		}
		hl.tokens_destroy(&toks)
		hl.state_destroy(&state)
		state = next
	}
	return all
}

// ---- finding 1: set_style and the base ink ----------------------------------------------

@(test)
test_syntax_set_style_base_ink_recolors_stored_runs :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "fn a() {}\nlet b = 1;\n") {return}
	defer harness_destroy(&h)
	testing.expect_value(t, syntax_bind(&h.view, "a.rs"), Error.None)
	p := params_for(240, 100, 1)
	kw, _ := palette_color(hl.TAG_KEYWORD)
	has_kw :: proc(e: ^Row_Entry, c: [4]f32) -> bool {
		for r in e.raster.runs {
			if r.rgba == c {return true}
		}
		return false
	}
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect(t, has_kw(row_entry(&h.view, 0), kw), "keyword run present with black ink")
	expect_rows_match_lang(t, &h, .Rust)

	// ink equal to the keyword color: keyword spans are gaps, not redundant runs
	st := style_default()
	st.text = kw
	testing.expect_value(t, set_style(&h.view, st), Error.None)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect(t, !has_kw(row_entry(&h.view, 0), kw), "base-colored spans leave gaps")
	expect_rows_match_lang(t, &h, .Rust)

	// back to black at an unchanged revision, window and font: runs must return
	testing.expect_value(t, set_style(&h.view, style_default()), Error.None)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect(t, has_kw(row_entry(&h.view, 0), kw), "keyword runs are recomputed, not reused stale")
	expect_rows_match_lang(t, &h, .Rust)
}

// ---- finding 2: all-or-nothing reuse ----------------------------------------------------

// A window that mixes rows reusable from the stored frame with rows that need a rebuild
// (here: a gutter label appears) must be colored from ONE batch. Row 5000 is far beyond
// the first 2000-row budget and an opener sits at row 4000, so each request advances the
// exact prefix by 2000 rows: approximate, approximate, exact on the third.
@(test)
test_syntax_mixed_reuse_never_publishes_stale_approximate_rows :: proc(t: ^testing.T) {
	h: Harness
	src := strings.concatenate({rust_rows(4000), "/*\n", rust_rows(2999)}, context.temp_allocator)
	if !harness_init(t, &h, src) {return}
	defer harness_destroy(&h)
	testing.expect_value(t, syntax_bind(&h.view, "big.rs"), Error.None)
	p := params_for(240, 100, 1)

	// frame 1: gutter labels on, approximate
	editor.engine_scroll_to(&h.eng, f32(5000) * 20)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect(t, refinement_pending(&h.view))
	// frame 2: labels off, scrolled one row; new rows have no label, kept rows keep theirs
	h.eng.line_numbers = false
	editor.engine_scroll_to(&h.eng, f32(5001) * 20)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect(t, refinement_pending(&h.view))
	// frame 3: labels on again, same window, focus-only hold. Retained rows are reusable,
	// fresh ones are not, so a fetch happens and reaches exact.
	h.eng.line_numbers = true
	reused := h.view.syntax.stats.reused_frames
	syntax_hold_progress(&h.view)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect_value(t, h.view.syntax.stats.reused_frames, reused) // a fetch ran: not a reuse

	// Whatever the request reached, the committed rows are one consistent state: either
	// every row is exact (and refinement is off) or every row is still approximate.
	win := resident_rows(&h.view)
	cm, _ := palette_color(hl.TAG_COMMENT)
	exact_rows := 0
	for r in win.first ..< win.to {
		runs := row_entry(&h.view, r).raster.runs
		if len(runs) == 1 && runs[0].rgba == cm {
			exact_rows += 1
		}
	}
	if refinement_pending(&h.view) {
		testing.expect_value(t, exact_rows, 0)
	} else {
		testing.expect_value(t, exact_rows, int(window_count(win)))
		expect_rows_match_lang(t, &h, .Rust)
	}
}

// ---- finding 5: acceptance matrix -------------------------------------------------------

Edit_Script :: struct {
	path:   string,
	lang:   hl.Language_Id,
	src:    string,
	needle: string,
}

@(private = "file")
script_edit :: proc(t: ^testing.T, h: ^Harness, from, to: uint, ins: string, loc := #caller_location) -> bool {
	ok, err := editor.engine_apply_edit(&h.eng, document.Edit{from, to, ins}, document.selection_cursor(from + uint(len(ins))), .Input_Type, true)
	return testing.expect(t, ok && err == .None, "edit applied", loc = loc)
}

@(private = "file")
settle :: proc(t: ^testing.T, h: ^Harness, p: Prepare_Params, lang: hl.Language_Id, loc := #caller_location) -> bool {
	for _ in 0 ..< 12 {
		if !testing.expect_value(t, prepare(&h.view, p), Error.None, loc = loc) {return false}
		if !refinement_pending(&h.view) {break}
	}
	if !testing.expect(t, !refinement_pending(&h.view), "converged", loc = loc) {return false}
	return expect_rows_match_lang(t, h, lang, loc = loc)
}

// Every language through aligned and unaligned shifts, same-count multiline edits, two
// skipped revisions and an undo/redo restore: resolved runs always equal the uncached
// full tokenization from row zero.
@(test)
test_syntax_incremental_differential_all_languages :: proc(t: ^testing.T) {
	scripts := []Edit_Script {
		{"a.json", .Json, "{\n  \"a\": [1, true, null],\n  \"b\": {\"c\": \"x\"}\n}\n", "\"a\""},
		{"a.md", .Markdown, "# T\n```rust\nlet a = 1;\n```\ntext\n", "```rust\n"},
		{"a.ts", .TypeScript, "const a = `x\ny`;\nlet b = 1;\n/* c\n*/\nlet d = 2;\n", "`x\n"},
		{"a.rs", .Rust, "/* a\n/* b */\n*/\nlet c = 1;\nfn d() {}\n", "/* a\n"},
	}
	p := params_for(240, 400, 1)
	for sc in scripts {
		h: Harness
		if !harness_init(t, &h, sc.src) {return}
		if !testing.expect_value(t, syntax_bind(&h.view, sc.path), Error.None) || !settle(t, &h, p, sc.lang) {
			harness_destroy(&h)
			return
		}
		idx := uint(strings.index(sc.src, sc.needle))
		n := uint(len(sc.needle))
		ok := true
		// delete and restore the needle (multiline stack/fence/comment changes)
		ok = ok && script_edit(t, &h,idx, idx + n, "") && settle(t, &h, p, sc.lang)
		ok = ok && script_edit(t, &h,idx, idx, sc.needle) && settle(t, &h, p, sc.lang)
		// aligned shift at the top, then back
		ok = ok && script_edit(t, &h,0, 0, "\n") && settle(t, &h, p, sc.lang)
		ok = ok && script_edit(t, &h,0, 1, "") && settle(t, &h, p, sc.lang)
		// same line count: change one byte of the needle, then restore it
		first := sc.needle[:1]
		ok = ok && script_edit(t, &h,idx, idx + 1, "z") && settle(t, &h, p, sc.lang)
		ok = ok && script_edit(t, &h,idx, idx + 1, first) && settle(t, &h, p, sc.lang)
		// unaligned: two line breaks inside the needle's line, then removed
		ok = ok && script_edit(t, &h,idx + 1, idx + 1, "\n\n") && settle(t, &h, p, sc.lang)
		ok = ok && script_edit(t, &h,idx + 1, idx + 3, "") && settle(t, &h, p, sc.lang)
		// two skipped revisions between draws: the engine alone invalidates, colors match
		ok = ok && script_edit(t, &h,0, 0, "q") && script_edit(t, &h,0, 0, "q")
		ok = ok && settle(t, &h, p, sc.lang)
		// intervening restore: undo and redo still match the independent oracle
		_, _ = editor.engine_undo(&h.eng)
		ok = ok && settle(t, &h, p, sc.lang)
		_, _ = editor.engine_redo(&h.eng)
		ok = ok && settle(t, &h, p, sc.lang)
		testing.expect(t, ok, sc.path)
		harness_destroy(&h)
	}
}

// The 7,000-row convergence repeated after the opener is removed, with the per-request
// work bound (hits plus misses <= B + visible rows) and exactness after scroll-back.
@(test)
test_syntax_removed_opener_reconverges_within_the_work_bound :: proc(t: ^testing.T) {
	h: Harness
	prefix := rust_rows(4000)
	src := strings.concatenate({prefix, "/*\n", rust_rows(2999)}, context.temp_allocator)
	if !harness_init(t, &h, src) {return}
	defer harness_destroy(&h)
	testing.expect_value(t, syntax_bind(&h.view, "big.rs"), Error.None)
	p := params_for(240, 100, 1)
	editor.engine_scroll_to(&h.eng, f32(5000) * 20)

	bound := int(hl.DEFAULT_OPTIONS.max_lines_per_frame)
	converge :: proc(t: ^testing.T, h: ^Harness, p: Prepare_Params, bound: int) -> int {
		n := 0
		for {
			// the engine's single lazy lexer; its counters read zero before the first request
			lexer_work :: proc(h: ^Harness) -> int {
				if !h.eng.lexer.ready {
					return 0
				}
				return int(h.eng.lexer.lines_tokenized) + int(h.eng.lexer.cache_hits)
			}
			before := lexer_work(h)
			if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return -1}
			work := lexer_work(h) - before
			testing.expectf(t, work <= bound + int(window_count(resident_rows(&h.view))), "request work %d exceeds B+T", work)
			n += 1
			if !refinement_pending(&h.view) || n >= 8 {break}
		}
		return n
	}
	n := converge(t, &h, p, bound)
	testing.expect(t, n >= 2 && n <= 8, "first convergence is bounded and nontrivial")
	cm, _ := palette_color(hl.TAG_COMMENT)
	runs := row_entry(&h.view, 5000).raster.runs
	if testing.expect_value(t, len(runs), 1) {
		testing.expect_value(t, runs[0].rgba, cm)
	}

	// remove the opener ("/*\n" is exactly one row): the rows below become code again
	idx := uint(len(prefix))
	testing.expect(t, script_edit(t, &h,idx, idx + 3, ""))
	n = converge(t, &h, p, bound)
	testing.expect(t, n >= 1 && n <= 8, "second convergence is bounded")
	testing.expect(t, !refinement_pending(&h.view))
	testing.expect(t, expect_rows_match_lang(t, &h, .Rust))
	testing.expect(t, len(row_entry(&h.view, 5000).raster.runs) > 1, "the row is colored as code again")

	// scroll back to a row behind the cursor: exact immediately, no follow-up
	editor.engine_scroll_to(&h.eng, f32(100) * 20)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect(t, !refinement_pending(&h.view))
	editor.engine_scroll_to(&h.eng, f32(5000) * 20)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect(t, !refinement_pending(&h.view))
	testing.expect(t, usage_fits(h.view.usage, h.view.limits))
	testing.expect(t, len(h.view.rows) <= h.view.limits.max_rows, "bounded residency")
}

// Run keys are counted before they are allocated: a limit that holds the text and tables
// but not the runs rejects the frame, leaves nothing committed and leaks nothing.
@(test)
test_syntax_run_key_preflight_reports_over_budget :: proc(t: ^testing.T) {
	// Charge a single row with no trailing newline. With multiple rows,
	// earlier sprites can legitimately upload before a later row fails.
	src := "let value = 1;"
	p := params_for(240, 100, 1)
	plain: Harness
	if !harness_init(t, &plain, src) {return}
	testing.expect_value(t, prepare(&plain.view, p), Error.None)
	exact := plain.view.usage.display
	harness_destroy(&plain)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	lim := limits_default()
	lim.max_display_bytes = exact
	h: Harness
	if !harness_init(t, &h, src, lim, mem.tracking_allocator(&track)) {return}
	testing.expect_value(t, syntax_bind(&h.view, "m.rs"), Error.None)
	testing.expect_value(t, prepare(&h.view, p), Error.Over_Budget)
	testing.expect(t, !h.view.committed, "nothing was published")
	testing.expect_value(t, len(h.view.fresh), 0)
	testing.expect_value(t, h.view.stats.styled, 0)
	// the same limit still serves plaintext
	testing.expect_value(t, syntax_bind(&h.view, ""), Error.None)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect_value(t, h.view.usage.display, exact)
	harness_destroy(&h)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

// A scene failure after styled runs were staged restores the previous committed frame:
// same rows, runs, usage and sprites, no staged owner left, and the retry succeeds.
@(test)
test_syntax_scene_failure_after_staging_keeps_the_old_frame :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	h: Harness
	if !harness_init(t, &h, rust_rows(10), {}, mem.tracking_allocator(&track)) {return}
	testing.expect_value(t, syntax_bind(&h.view, "m.rs"), Error.None)
	p := params_for(240, 100, 1)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	old_rev := h.view.stamp.revision
	old_usage := h.view.usage
	old_runs := make([dynamic]text.Color_Run, context.temp_allocator)
	append(&old_runs, ..row_entry(&h.view, 0).raster.runs)
	old_entry := row_entry(&h.view, 0)
	old_w, old_h := old_entry.sprite.width, old_entry.sprite.height
	testing.expect(t, len(old_runs) > 0 && old_w > 0)

	editor.engine_set_selection(&h.eng, document.selection_cursor(0))
	ok, err := editor.engine_insert_text(&h.eng, "/* ")
	testing.expect(t, ok && err == .None)
	_, _ = select_all(&h.view)
	h.view.hooks.fail_measure_at = 1
	rollbacks := h.view.stats.rollbacks
	testing.expect_value(t, prepare(&h.view, p), Error.Callback)
	h.view.hooks.fail_measure_at = 0
	testing.expect(t, h.view.stats.rollbacks > rollbacks)
	testing.expect_value(t, h.view.stamp.revision, old_rev)
	testing.expect_value(t, h.view.usage, old_usage)
	testing.expect_value(t, len(h.view.fresh), 0)
	testing.expect_value(t, len(h.view.restaged), 0)
	testing.expect_value(t, len(h.view.stage_rows), 0)
	e0 := row_entry(&h.view, 0)
	testing.expect(t, runs_equal(e0.raster.runs, old_runs[:]), "committed run key intact")
	testing.expect(t, e0 == old_entry && e0.sprite.width == old_w && e0.sprite.height == old_h, "committed sprite intact")
	for e in h.view.rows {
		testing.expect(t, !e.has_next && len(e.next_raster.runs) == 0 && !e.label.has_next, "no staged owner survives")
	}

	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect(t, expect_rows_match_lang(t, &h, .Rust))
	harness_destroy(&h)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

// Equal resolved runs in different storage compare equal and reuse the sprite; changed
// runs stage a replacement that owns its own copy and is dropped by a rollback.
@(test)
test_syntax_identical_runs_in_other_storage_reuse_the_sprite :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "fn a() {}\n") {return}
	defer harness_destroy(&h)
	testing.expect_value(t, syntax_bind(&h.view, "a.rs"), Error.None)
	p := params_for(240, 100, 1)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	v := &h.view
	e := row_entry(v, 0)
	if !testing.expect(t, len(e.raster.runs) > 0) {return}
	other := make([]text.Color_Run, len(e.raster.runs), context.temp_allocator)
	copy(other, e.raster.runs)
	testing.expect(t, raw_data(other) != raw_data(e.raster.runs))
	uploaded := v.stats.uploaded
	testing.expect_value(t, entry_stage_raster(v, e, false, other), Error.None)
	testing.expect(t, !e.has_next, "equal contents in other storage need no new sprite")
	testing.expect_value(t, v.stats.uploaded, uploaded)

	changed := make([]text.Color_Run, len(other), context.temp_allocator)
	copy(changed, other)
	changed[0].rgba = {0.5, 0.5, 0.5, 1}
	append(&v.restaged, e)
	testing.expect_value(t, entry_stage_raster(v, e, false, changed), Error.None)
	testing.expect(t, e.has_next)
	testing.expect_value(t, v.stats.uploaded, uploaded + 1)
	testing.expect(t, raw_data(e.next_raster.runs) != raw_data(changed), "the key owns its copy")
	testing.expect(t, runs_equal(e.next_raster.runs, changed))
	old := e.raster.runs
	rollback_stage(v)
	testing.expect(t, !e.has_next && len(e.next_raster.runs) == 0)
	testing.expect(t, runs_equal(e.raster.runs, other) && raw_data(e.raster.runs) == raw_data(old))
}

// Selection-only redraws and scale changes: no token request and no reshape; a scale
// change restages styled sprites; plain rows never go through the styled path.
@(test)
test_syntax_selection_and_scale_changes_do_not_request_tokens :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, rust_rows(8)) {return}
	defer harness_destroy(&h)
	testing.expect_value(t, syntax_bind(&h.view, "m.rs"), Error.None)
	p := params_for(240, 100, 1)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	s := &h.view.syntax.stats
	v := &h.view
	reqs, up, styled, shaped, reused := s.requests, v.stats.uploaded, v.stats.styled, v.stats.shaped, s.reused_frames

	_, _ = select_all(v)
	testing.expect_value(t, prepare(v, p), Error.None)
	testing.expect_value(t, s.requests, reqs)
	testing.expect_value(t, v.stats.uploaded, up)
	testing.expect_value(t, v.stats.styled, styled)
	testing.expect_value(t, s.reused_frames, reused + 1)

	p2 := params_for(240, 100, 2)
	testing.expect_value(t, prepare(v, p2), Error.None)
	testing.expect_value(t, s.requests, reqs)
	testing.expect_value(t, v.stats.shaped, shaped)
	testing.expect(t, v.stats.uploaded > up, "a new scale restages sprites")
	testing.expect(t, v.stats.styled > styled, "styled rows restage as styled")
	testing.expect(t, expect_rows_match_lang(t, &h, .Rust))
}

// Many tokens on one row: one body sprite and one body draw per row, valid runs.
@(test)
test_syntax_many_tokens_make_one_body_draw :: proc(t: ^testing.T) {
	line := strings.repeat("a+1;", 300, context.temp_allocator)
	h: Harness
	if !harness_init(t, &h, strings.concatenate({line, "\nfn b() {}\n"}, context.temp_allocator)) {return}
	defer harness_destroy(&h)
	testing.expect_value(t, syntax_bind(&h.view, "m.rs"), Error.None)
	p := params_for(240, 100, 1)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	e := row_entry(&h.view, 0)
	testing.expect(t, len(e.raster.runs) > 300, "hundreds of runs on one row")
	testing.expect(t, syntax_runs_valid(e.raster.runs, len(e.line.text)))
	for row in resident_rows(&h.view).first ..< resident_rows(&h.view).to {
		re := row_entry(&h.view, row)
		bodies := 0
		for d in h.view.draws {
			if d.sprite == &re.sprite {bodies += 1}
		}
		testing.expectf(t, bodies <= 1, "row %d has %d body draws", row, bodies)
	}
	testing.expect(t, len(h.view.draws) <= 2 * len(h.view.rows))
	testing.expect_value(t, h.view.stats.styled, 2)
}

// Colors change no metrics: shaped text, stops, advances, caret positions, display
// tables, draw placement and sprite sizes equal the plaintext view of the same bytes,
// across tabs, CRLF, combining marks, CJK, emoji and a blank row.
@(test)
test_syntax_color_leaves_geometry_identical_to_plaintext :: proc(t: ^testing.T) {
	src := "a\t界 fn b() {}\r\nlet 😀 = 1;\r\n\t// é\n\nfn é x\r\nlast"
	p := params_for(320, 160, 1)
	plain, col: Harness
	if !harness_init(t, &plain, src) {return}
	defer harness_destroy(&plain)
	if !harness_init(t, &col, src) {return}
	defer harness_destroy(&col)
	testing.expect_value(t, syntax_bind(&col.view, "a.rs"), Error.None)
	testing.expect_value(t, prepare(&plain.view, p), Error.None)
	testing.expect_value(t, prepare(&col.view, p), Error.None)
	testing.expect_value(t, resident_rows(&plain.view), resident_rows(&col.view))
	colored_rows := 0
	for r in resident_rows(&col.view).first ..< resident_rows(&col.view).to {
		pe, ce := row_entry(&plain.view, r), row_entry(&col.view, r)
		if len(ce.raster.runs) > 0 {colored_rows += 1}
		testing.expect_value(t, ce.line.text, pe.line.text)
		testing.expect_value(t, len(ce.line.stops), len(pe.line.stops))
		for i in 0 ..< min(len(ce.line.stops), len(pe.line.stops)) {
			testing.expect_value(t, ce.line.stops[i], pe.line.stops[i])
		}
		testing.expect_value(t, ce.line.metrics, pe.line.metrics)
		testing.expect_value(t, len(ce.dmap.pairs), len(pe.dmap.pairs))
		for i in 0 ..< min(len(ce.dmap.pairs), len(pe.dmap.pairs)) {
			testing.expect_value(t, ce.dmap.pairs[i], pe.dmap.pairs[i])
		}
		testing.expect_value(t, ce.sprite.width, pe.sprite.width)
		testing.expect_value(t, ce.sprite.height, pe.sprite.height)
		for i in 0 ..= len(ce.line.text) {
			a, aok := text.caret_at(&ce.line, i, .Primary)
			b, bok := text.caret_at(&pe.line, i, .Primary)
			testing.expect(t, aok == bok && a.x == b.x, "caret position unchanged")
		}
		// display<->source boundary lookups are identical objects of the same map
		for i in 0 ..= len(entry_source(ce)) {
			testing.expect_value(t, display_of_source(&ce.dmap, i), display_of_source(&pe.dmap, i))
		}
	}
	testing.expect(t, colored_rows >= 3, "the fixture colors several rows")
	testing.expect_value(t, len(col.view.draws), len(plain.view.draws))
	for i in 0 ..< min(len(col.view.draws), len(plain.view.draws)) {
		testing.expect_value(t, col.view.draws[i].baseline, plain.view.draws[i].baseline)
		testing.expect_value(t, col.view.draws[i].clip, plain.view.draws[i].clip)
	}
	testing.expect_value(t, col.view.content, plain.view.content)
	testing.expect_value(t, col.view.stamp.scroll, plain.view.stamp.scroll)
}

// ---- finding 6: the view never consumes Transition --------------------------------------

// A corrupt Transition descriptor cannot influence highlighting: the view neither reads
// nor synchronizes it, so the colors still equal the independent oracle.
@(test)
test_syntax_ignores_transition_descriptors :: proc(t: ^testing.T) {
	cases := []editor.Transition {
		{kind = .Edit, first_line = 0, last_line = 0, line_delta = min(int)},
		{kind = .Edit, first_line = 0, last_line = 0, line_delta = 5},
		{kind = .Edit, first_line = 3, last_line = 1, line_delta = 0},
		{kind = .Edit, first_line = 0, last_line = 1 << 40, line_delta = 0},
	}
	for c in cases {
		h: Harness
		if !harness_init(t, &h, rust_rows(6)) {return}
		testing.expect_value(t, syntax_bind(&h.view, "m.rs"), Error.None)
		p := params_for(240, 100, 1)
		testing.expect_value(t, prepare(&h.view, p), Error.None)
		ok, err := editor.engine_insert_text(&h.eng, "x")
		testing.expect(t, ok && err == .None)
		h.eng.transition = c // tampering is irrelevant to the view
		testing.expect_value(t, prepare(&h.view, p), Error.None)
		testing.expect(t, expect_rows_match_lang(t, &h, .Rust))
		harness_destroy(&h)
	}
}

// ---- real Metal readback ----------------------------------------------------------------

@(private = "file")
image_delta :: proc(a, b: Image, x0, y0, x1, y1: int) -> (bad, maxd, fx, fy: int) {
	fx, fy = -1, -1
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			pa, pb := px(a, x, y), px(b, x, y)
			for c in 0 ..< 4 {
				d := abs(pa[c] - pb[c])
				maxd = max(maxd, d)
				if d > 2 {
					if bad == 0 {fx, fy = x, y}
					bad += 1
					break
				}
			}
		}
	}
	return
}

// Selection, clip and gutter with syntax colors against uniform witnesses: select-all
// under the text, a viewport that clips the second row partway, fractional scales.
@(test)
test_gpu_syntax_selection_and_clip_match_witnesses :: proc(t: ^testing.T) {
	src := "fn   12\nfn   12"
	kwc, _ := palette_color(hl.TAG_KEYWORD)
	nmc, _ := palette_color(hl.TAG_NUMBER)
	scales := [2][2]f64{{1, 1}, {1.25, 1.5}}
	for sc in scales {
		p := params_for(160, 40, 1)
		p.pixels = {int(160 * sc.x), int(40 * sc.y)}
		p.viewport = ui.Rect{0, 0, 160, 30} // second row is clipped
		colored: Harness
		if !harness_init(t, &colored, src) {return}
		testing.expect_value(t, syntax_bind(&colored.view, "a.rs"), Error.None)
		_, _ = select_all(&colored.view)
		if !testing.expect_value(t, prepare(&colored.view, p), Error.None) {
			harness_destroy(&colored)
			return
		}
		img, ok := render(t, &colored, p)
		if !ok {
			harness_destroy(&colored)
			return
		}
		content := committed_content(&colored.view)
		split, _ := text.caret_at(row_line(&colored.view, 0), 3, .Primary)
		x_split := int(math.round((f64(content.left) + split.x) * sc.x))
		x0 := int(math.round(f64(content.left) * sc.x))
		ypx := int(math.floor(30 * sc.y))
		witnesses := [2][4]f32{kwc, nmc}
		spans := [2][2]int{{x0, x_split}, {x_split, p.pixels.x}}
		for w in 0 ..< 2 {
			ref: Harness
			if !harness_init(t, &ref, src) {break}
			st := style_default()
			st.text = witnesses[w]
			_ = set_style(&ref.view, st)
			_, _ = select_all(&ref.view)
			if prepare(&ref.view, p) == .None {
				if rimg, rok := render(t, &ref, p); rok {
					bad, maxd, fx, fy := image_delta(img, rimg, spans[w][0], 0, spans[w][1], ypx)
					testing.expectf(t, bad == 0, "scale %v witness %d: %d differ, max %d, first (%d,%d)", sc, w, bad, maxd, fx, fy)
					// gutter, outside the viewport and the unchanged background are independent of color
					gbad, gmax, _, _ := image_delta(img, rimg, 0, 0, x0, ypx)
					testing.expectf(t, gbad == 0, "scale %v gutter differs (%d, max %d)", sc, gbad, gmax)
					image_destroy(&rimg)
				}
			}
			harness_destroy(&ref)
		}
		image_destroy(&img)
		harness_destroy(&colored)
	}
}

// Readback before and after convergence and after a reload to plaintext. The approximate
// frame is presented and completed first (a late completion must not clear refinement);
// the converged frame must equal a plaintext view inked in the exact comment color.
@(test)
test_gpu_syntax_convergence_and_reload_readback :: proc(t: ^testing.T) {
	src := strings.concatenate({rust_rows(4000), "/*\n", rust_rows(2999)}, context.temp_allocator)
	p := params_for(240, 100, 1)
	cmc, _ := palette_color(hl.TAG_COMMENT)

	colored: Harness
	if !harness_init(t, &colored, src) {return}
	defer harness_destroy(&colored)
	testing.expect_value(t, syntax_bind(&colored.view, "big.rs"), Error.None)
	editor.engine_scroll_to(&colored.eng, f32(5000) * 20)
	if !testing.expect_value(t, prepare(&colored.view, p), Error.None) {return}
	testing.expect(t, refinement_pending(&colored.view))
	approx, ok := render(t, &colored, p)
	if !ok {return}
	defer image_destroy(&approx)
	testing.expect(t, refinement_pending(&colored.view), "a completed frame does not clear refinement")

	for _ in 0 ..< 12 {
		if !refinement_pending(&colored.view) {break}
		if !testing.expect_value(t, prepare(&colored.view, p), Error.None) {return}
	}
	testing.expect(t, !refinement_pending(&colored.view))
	exact, ok2 := render(t, &colored, p)
	if !ok2 {return}
	defer image_destroy(&exact)

	witness: Harness
	if !harness_init(t, &witness, src) {return}
	defer harness_destroy(&witness)
	st := style_default()
	st.text = cmc
	_ = set_style(&witness.view, st)
	editor.engine_scroll_to(&witness.eng, f32(5000) * 20)
	if !testing.expect_value(t, prepare(&witness.view, p), Error.None) {return}
	wimg, ok3 := render(t, &witness, p)
	if !ok3 {return}
	defer image_destroy(&wimg)

	bad, maxd, fx, fy := image_delta(exact, wimg, 0, 0, p.pixels.x, p.pixels.y)
	testing.expectf(t, bad == 0, "converged frame differs from the comment witness: %d, max %d, first (%d,%d)", bad, maxd, fx, fy)
	rbad, _, _, _ := image_delta(approx, wimg, 0, 0, p.pixels.x, p.pixels.y)
	testing.expect(t, rbad > 0, "approximate pixels were recolored by refinement")
	testing.expect(t, region_has_ink(exact, 0, 0, p.pixels.x, p.pixels.y))

	// reload under a plaintext suffix: colors are gone, equal to a fresh plaintext view
	body := "plain row\nsecond row\n"
	_, lerr := load_path(&colored.view, body, "notes.txt")
	testing.expect_value(t, lerr, Error.None)
	editor.engine_scroll_to(&colored.eng, 0)
	if !testing.expect_value(t, prepare(&colored.view, p), Error.None) {return}
	reloaded, ok4 := render(t, &colored, p)
	if !ok4 {return}
	defer image_destroy(&reloaded)
	fresh: Harness
	if !harness_init(t, &fresh, body) {return}
	defer harness_destroy(&fresh)
	if !testing.expect_value(t, prepare(&fresh.view, p), Error.None) {return}
	fimg, ok5 := render(t, &fresh, p)
	if !ok5 {return}
	defer image_destroy(&fimg)
	lbad, lmax, lx, ly := image_delta(reloaded, fimg, 0, 0, p.pixels.x, p.pixels.y)
	testing.expectf(t, lbad == 0, "reloaded plaintext differs: %d, max %d, first (%d,%d)", lbad, lmax, lx, ly)
}
