#+build darwin
#+test
package metalview

// Round 2 acceptance tests (style_docs/design.md acceptance matrix): engine-allocator
// OOM sweeps, overlay and marker rollback with committed-pixel comparison, edit and
// history sweeps against an independent per-byte oracle built from the actual store
// positions, the viewport index against a linear oracle, frame retirement under styles,
// hold preservation, scratch trimming and opacity clamping.

import "core:math"
import "core:mem"
import "core:slice"
import "core:testing"
import "../decor"
import "../document"
import "../editor"
import hl "../highlight"
import metal "../../vendor/gekko/metal"
import text "../../vendor/gekko/text"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

// ---- engine-allocator OOM ------------------------------------------------------------------

// Sweeps a failing allocator through the engine's lazy work (cold lexer, lazy fallback
// palette, token fetch, catch-up) and, separately, through the view's own allocations. A
// failed prepare must leave the committed frame alone and retry cleanly; nothing leaks.
@(test)
test_styles_engine_and_view_allocator_failures_roll_back :: proc(t: ^testing.T) {
	failed := [2]int{}
	for which in 0 ..< 2 {
		for n in 0 ..< 70 {
			te, tv: mem.Tracking_Allocator
			mem.tracking_allocator_init(&te, context.allocator)
			mem.tracking_allocator_init(&tv, context.allocator)
			fe := Failing{inner = mem.tracking_allocator(&te), countdown = -1}
			fv := Failing{inner = mem.tracking_allocator(&tv), countdown = -1}
			h: Harness
			src := "let a = 1;\n/* c */\nlet b = \"s\";\n"
			if !harness_init(t, &h, src, {}, failing_allocator(&fv), {}, failing_allocator(&fe)) {
				mem.tracking_allocator_destroy(&te)
				mem.tracking_allocator_destroy(&tv)
				return
			}
			_ = syntax_bind(&h.view, "m.rs")
			p := params_for(240, 100, 1)
			target := &fe if which == 0 else &fv

			// cold: nothing committed yet (lexer, palette and caches are all lazy)
			target.countdown = n
			cold := prepare(&h.view, p)
			target.countdown = -1
			if cold != .None {
				failed[which] += 1
				testing.expect(t, !h.view.committed, "a failed cold prepare commits nothing")
				testing.expect_value(t, h.view.stats.commits, 0)
				testing.expect_value(t, len(h.view.rows), 0)
				testing.expect_value(t, prepare(&h.view, p), Error.None)
			}
			commits := h.view.stats.commits
			rows0 := len(h.view.rows)

			// warm: a store change forces a fresh fetch, index and run resolution
			red := [4]f32{1, 0, 0, 1}
			marks := []decor.Mark{{from = 0, to = 3, style = decor.Mark_Style{color = red, background = red}}}
			_ = editor.engine_set_marks(&h.eng, "o", marks)
			target.countdown = n
			warm := prepare(&h.view, p)
			target.countdown = -1
			if warm != .None {
				failed[which] += 1
				testing.expect_value(t, h.view.stats.commits, commits)
				testing.expect_value(t, len(h.view.rows), rows0)
				testing.expect(t, usage_fits(h.view.usage, h.view.limits))
				testing.expect_value(t, prepare(&h.view, p), Error.None)
			}
			testing.expect(t, ht_has_color(row_entry(&h.view, 0).raster.runs, red))
			harness_destroy(&h)
			testing.expect_value(t, len(te.allocation_map), 0)
			testing.expect_value(t, len(te.bad_free_array), 0)
			testing.expect_value(t, len(tv.allocation_map), 0)
			testing.expect_value(t, len(tv.bad_free_array), 0)
			mem.tracking_allocator_destroy(&te)
			mem.tracking_allocator_destroy(&tv)
		}
	}
	testing.expect(t, failed[0] > 0, "the sweep faulted the engine allocator")
	testing.expect(t, failed[1] > 0, "the sweep faulted the view allocator")
}

@(private = "file")
ht_has_color :: proc(runs: []text.Color_Run, c: [4]f32) -> bool {
	for r in runs {
		if r.rgba == c {return true}
	}
	return false
}

// Overlay quads, marker labels and composition staged by a failing prepare never replace
// the committed frame: counts, quads, draws and the pixels of a re-encode stay identical.
@(test)
test_styles_overlay_allocation_failures_keep_committed_pixels :: proc(t: ^testing.T) {
	failed := 0
	for n in 0 ..< 140 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		f := Failing{inner = mem.tracking_allocator(&track), countdown = -1}
		h: Harness
		if !harness_init(t, &h, "hello world\nsecond row\nthird\n", {}, failing_allocator(&f)) {
			mem.tracking_allocator_destroy(&track)
			return
		}
		teal := [4]f32{0, 0.6, 0.6, 1}
		red := [4]f32{1, 0, 0, 1}
		fmts := []decor.Line_Format {
			{pos = 12, style = decor.Line_Format_Style{background = teal, bar_color = red, bar_width = f32(3), gutter_marker = decor.Gutter_Marker{text = "!", color = red}}},
		}
		marks := []decor.Mark{{from = 0, to = 5, style = decor.Mark_Style{background = red, underline = decor.Underline{color = red, thickness = 1}}}}
		_ = editor.engine_set_line_formats(&h.eng, "f", fmts)
		_ = editor.engine_set_marks(&h.eng, "m", marks)
		editor.engine_set_composition(&h.eng, document.Range{from = 6, to = 9}, true)
		p := params_for(240, 100, 1)
		if !testing.expect_value(t, prepare(&h.view, p), Error.None) {
			harness_destroy(&h)
			mem.tracking_allocator_destroy(&track)
			return
		}
		g0, l0, m0, f0 := overlay_quads(&h.view)
		snap := make([]metal.Quad, len(g0) + len(l0) + len(m0) + len(f0), context.temp_allocator)
		copy(snap, g0)
		copy(snap[len(g0):], l0)
		copy(snap[len(g0) + len(l0):], m0)
		copy(snap[len(g0) + len(l0) + len(m0):], f0)
		draws0, markers0, commits0 := len(h.view.draws), marker_count(&h.view), h.view.stats.commits
		before, bok := render(t, &h, p)

		// a store change adds an owner, a marker and a mark: the next prepare restages everything
		more := []decor.Mark{{from = 6, to = 11, style = decor.Mark_Style{background = teal}}}
		_ = editor.engine_set_marks(&h.eng, "n", more)
		fmts2 := []decor.Line_Format{{pos = 23, style = decor.Line_Format_Style{gutter_marker = decor.Gutter_Marker{text = "?", color = red}}}}
		_ = editor.engine_set_line_formats(&h.eng, "g", fmts2)
		f.countdown = n
		err := prepare(&h.view, p)
		f.countdown = -1
		if err != .None {
			failed += 1
			testing.expect_value(t, h.view.stats.commits, commits0)
			g1, l1, m1, f1 := overlay_quads(&h.view)
			if testing.expect_value(t, len(g1) + len(l1) + len(m1) + len(f1), len(snap)) {
				all := make([]metal.Quad, len(snap), context.temp_allocator)
				copy(all, g1)
				copy(all[len(g1):], l1)
				copy(all[len(g1) + len(l1):], m1)
				copy(all[len(g1) + len(l1) + len(m1):], f1)
				testing.expect(t, slice.equal(all, snap), "committed overlay quads unchanged")
			}
			testing.expect_value(t, len(h.view.draws), draws0)
			testing.expect_value(t, marker_count(&h.view), markers0)
			if bok {
				after, aok := render(t, &h, p)
				if aok {
					testing.expect(t, mem.compare(before.pixels, after.pixels) == 0, "committed pixels survive a failed prepare")
					image_destroy(&after)
				}
			}
			testing.expect_value(t, prepare(&h.view, p), Error.None) // retry succeeds
		}
		testing.expect_value(t, marker_count(&h.view), 2)
		if bok {image_destroy(&before)}
		harness_destroy(&h)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	testing.expect(t, failed > 0, "the sweep faulted at least one overlay prepare")
}

@(private = "file")
ht_submit :: proc(t: ^testing.T, h: ^Harness, tex: ^MTL.Texture) -> (tok: Frame_Token, err: Error, completed: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	rpd->colorAttachments()->object(0)->setTexture(tex)
	cmd := h.renderer.queue->commandBuffer()
	if !testing.expect(t, cmd != nil, "command buffer") {
		return {}, .Not_Ready, false
	}
	tok, err = encode(&h.view, cmd, rpd, tex)
	if err != .None {
		return tok, err, false
	}
	cmd->commit()
	cmd->waitUntilCompleted()
	return tok, .None, cmd->status() == .Completed
}

// An encode reserve failure returns no token and keeps the damage; retiring styled frames
// out of order, failing one, replacing the styled rows before completion and destroying
// after a drain never erases newer damage or replays the edit.
@(test)
test_styles_encode_reserve_failure_and_styled_frame_retirement :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	f := Failing{inner = mem.tracking_allocator(&track), countdown = -1}
	h: Harness
	if !harness_init(t, &h, "hello world\nsecond row\nthird\n", {}, failing_allocator(&f)) {return}
	red := [4]f32{1, 0, 0, 1}
	marks := []decor.Mark{{from = 0, to = 5, style = decor.Mark_Style{color = red, background = red}}}
	_ = editor.engine_set_marks(&h.eng, "m", marks)
	editor.engine_set_composition(&h.eng, document.Range{from = 6, to = 9}, true)
	p := params_for(240, 100, 1)
	if !testing.expect_value(t, prepare(&h.view, p), Error.None) {
		harness_destroy(&h)
		return
	}
	tex := make_target(&h, 240, 100)
	if !testing.expect(t, tex != nil) {
		harness_destroy(&h)
		return
	}

	// the quad reserve fails before anything is encoded: no token, damage retained
	f.countdown = 0
	_, eerr, _ := ht_submit(t, &h, tex)
	f.countdown = -1
	testing.expect_value(t, eerr, Error.Allocation)
	testing.expect_value(t, h.view.outstanding, 0)
	testing.expect_value(t, h.view.frame_serial, u64(0))
	testing.expect(t, h.view.present_dirty)

	// fill the pending limit
	toks: [3]Frame_Token
	for i in 0 ..< 3 {
		tok, err, done := ht_submit(t, &h, tex)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, done)
		toks[i] = tok
	}
	testing.expect_value(t, h.view.outstanding, 3)
	_, err4, _ := ht_submit(t, &h, tex)
	testing.expect_value(t, err4, Error.Too_Many_Pending)
	testing.expect_value(t, h.view.outstanding, 3)

	// replace the styled rows before any completion is reported (one edit, no replays)
	_, _ = set_selection(&h.view, document.selection_cursor(0))
	_, ierr := insert_text(&h.view, "zz")
	testing.expect_value(t, ierr, Error.None)
	rev := h.eng.revision
	testing.expect_value(t, prepare(&h.view, p), Error.None)

	// out-of-order retirement; one failed buffer; a late completion never cleans newer work
	frame_complete(&h.view, toks[1], true)
	frame_complete(&h.view, toks[2], false)
	frame_complete(&h.view, toks[0], true)
	testing.expect_value(t, h.view.outstanding, 0)
	testing.expect(t, h.view.present_dirty, "no stale token cleans the damage")
	testing.expect(t, needs_redraw(&h.view, p))
	testing.expect_value(t, h.eng.revision, rev) // retirement never replays the edit

	tok, err, done := ht_submit(t, &h, tex)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, done)
	frame_complete(&h.view, tok, true)
	testing.expect(t, !h.view.present_dirty, "the latest matching frame cleans the damage")
	testing.expect_value(t, h.view.outstanding, 0)

	// destroy with one frame still outstanding drains the queue first
	_, err5, _ := ht_submit(t, &h, tex)
	testing.expect_value(t, err5, Error.None)
	testing.expect_value(t, pending_frames(&h.view), 1)
	tex->release()
	harness_destroy(&h)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

// ---- edits and history against an independent oracle ---------------------------------------

// Per-byte ink of `row` from the store as it actually is now: base, then every mark's color
// in canonical (owner, list) order. ASCII rows without tabs keep display == source bytes.
@(private = "file")
ht_oracle :: proc(eng: ^editor.Engine, row: uint, base: [4]f32) -> []text.Color_Run {
	doc := editor.engine_doc(eng)
	rng := document.document_line_range(doc, row)
	n := int(rng.to - rng.from)
	ink := make([][4]f32, n, context.temp_allocator)
	for i in 0 ..< n {
		ink[i] = base
	}
	store := editor.engine_decor(eng)
	for owner in store.marks {
		for m in owner.marks {
			c, has := m.style.color.?
			if !has {
				continue
			}
			for b := max(m.from, rng.from); b < min(m.to, rng.to); b += 1 {
				ink[b - rng.from] = c
			}
		}
	}
	out := make([dynamic]text.Color_Run, context.temp_allocator)
	i := 0
	for i < n {
		if ink[i] == base {
			i += 1
			continue
		}
		j := i
		for j < n && ink[j] == ink[i] {
			j += 1
		}
		append(&out, text.Color_Run{from = i, to = j, rgba = ink[i]})
		i = j
	}
	return out[:]
}

@(private = "file")
ht_verify_rows :: proc(t: ^testing.T, h: ^Harness, step: string) {
	w := h.view.win
	for r in w.first ..< w.to {
		e := row_entry(&h.view, r)
		if !testing.expectf(t, e != nil, "%s: row %d resident", step, r) {
			return
		}
		want := ht_oracle(&h.eng, r, h.view.style.text)
		testing.expectf(t, runs_equal(e.raster.runs, want), "%s: row %d runs %v want %v", step, r, e.raster.runs, want)
	}
}

@(test)
test_styles_edits_and_history_match_the_store_oracle :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "alpha beta\ngamma delta\nepsilon\n") {return}
	defer harness_destroy(&h)
	red := [4]f32{1, 0, 0, 1}
	green := [4]f32{0, 1, 0, 1}
	blue := [4]f32{0, 0, 1, 1}
	yellow := [4]f32{1, 1, 0, 1}
	x := []decor.Mark {
		{from = 0, to = 5, style = decor.Mark_Style{color = red}},
		{from = 6, to = 10, style = decor.Mark_Style{color = green}},
		{from = 11, to = 16, style = decor.Mark_Style{color = blue}},
		{from = 17, to = 22, style = decor.Mark_Style{color = red}},
	}
	a := []decor.Mark{{from = 3, to = 8, style = decor.Mark_Style{color = yellow}}}
	testing.expect_value(t, editor.engine_set_marks(&h.eng, "x", x), editor.Error.None)
	testing.expect_value(t, editor.engine_set_marks(&h.eng, "a", a), editor.Error.None)
	p := params_for(240, 100, 1)
	step :: proc(t: ^testing.T, h: ^Harness, p: Prepare_Params, name: string) {
		if testing.expect_value(t, prepare(&h.view, p), Error.None) {
			ht_verify_rows(t, h, name)
		}
	}
	step(t, &h, p, "initial")

	// direct insert, positive LF delta, negative LF delta
	_, _ = set_selection(&h.view, document.selection_cursor(2))
	_, _ = insert_text(&h.view, "ZZ")
	step(t, &h, p, "insert")
	_, _ = set_selection(&h.view, document.selection_cursor(12))
	_, _ = insert_text(&h.view, "\n")
	step(t, &h, p, "insert LF")
	_, _ = delete_backward(&h.view)
	step(t, &h, p, "delete LF")

	// replacement of equal length and an IME-style replacement under a composition
	_, _ = set_selection(&h.view, document.Selection{anchor = 5, head = 9})
	_, _ = insert_text(&h.view, "QQQQ")
	step(t, &h, p, "equal-length replacement")
	_, _ = set_selection(&h.view, document.Selection{anchor = 8, head = 10})
	editor.engine_set_composition(&h.eng, document.Range{from = 8, to = 10}, true)
	_, _ = insert_text(&h.view, "IME")
	editor.engine_set_composition(&h.eng, {}, false)
	step(t, &h, p, "composition replacement")

	// history, then several edits before one draw
	_, _ = undo(&h.view)
	_, _ = undo(&h.view)
	step(t, &h, p, "undo twice")
	_, _ = redo(&h.view)
	step(t, &h, p, "redo")
	_, _ = set_selection(&h.view, document.selection_cursor(0))
	_, _ = insert_text(&h.view, "A")
	_, _ = insert_text(&h.view, "B")
	step(t, &h, p, "two edits, one draw")

	// a shorter load keeps the raw owner data; rows clip it exactly like the oracle
	_, lerr := load(&h.view, "tiny\n")
	testing.expect_value(t, lerr, Error.None)
	step(t, &h, p, "shorter load")
	_, _ = undo(&h.view)
	step(t, &h, p, "undo after load")
}

// ---- viewport index against a linear oracle ------------------------------------------------

@(test)
test_styles_window_copies_match_a_linear_oracle :: proc(t: ^testing.T) {
	h: Harness
	b := make([dynamic]u8, context.temp_allocator)
	for i in 0 ..< 30 {
		append(&b, 'r', u8('0' + i / 10), u8('0' + i % 10), '\n')
	}
	if !harness_init(t, &h, string(b[:])) {return}
	defer harness_destroy(&h)
	doc_len := uint(len(b))
	yellow := [4]f32{1, 1, 0, 1}
	// 25 owners inserted in reverse order, with duplicate ranges, width-bearing points
	// (including EOF), non-bearing zero-length marks and many offscreen marks
	for k := 24; k >= 0; k -= 1 {
		name := [3]u8{'o', u8('0' + k / 10), u8('0' + k % 10)}
		ms := make([dynamic]decor.Mark, context.temp_allocator)
		for i in 0 ..< 3 {
			from := uint((k * 7 + i * 13) % 110)
			to := min(from + 1 + uint((i * 5) % 9), doc_len)
			append(&ms, decor.Mark{from = from, to = to, style = decor.Mark_Style{background = yellow}})
			append(&ms, decor.Mark{from = from, to = to, style = decor.Mark_Style{background = yellow}}) // duplicate
		}
		append(&ms, decor.Mark{from = uint((k * 11) % 120), to = uint((k * 11) % 120), style = decor.Mark_Style{background = yellow, min_width = f32(4)}})
		append(&ms, decor.Mark{from = uint((k * 3) % 120), to = uint((k * 3) % 120), style = decor.Mark_Style{background = yellow}}) // not width-bearing
		if k % 5 == 0 {
			append(&ms, decor.Mark{from = doc_len, to = doc_len, style = decor.Mark_Style{background = yellow, min_width = f32(2)}}) // EOF point
		}
		testing.expect_value(t, editor.engine_set_marks(&h.eng, string(name[:]), ms[:]), editor.Error.None)
	}
	p := params_for(240, 100, 1)
	check :: proc(t: ^testing.T, h: ^Harness, doc_len: uint, label: string) {
		s := &h.view.syntax
		eng := &h.eng
		doc := editor.engine_doc(eng)
		w := h.view.win
		lo := document.document_line_range(doc, w.first).from
		hi := document.document_line_range(doc, w.to - 1).to
		final := w.to >= document.document_line_count(doc)
		phi := hi + 1
		if !final {
			phi = document.document_line_range(doc, w.to).from
		}
		// linear oracle over every stored mark, in canonical (owner, list) order
		want := make([dynamic]uint, context.temp_allocator)
		spans := make([dynamic]decor.Mark, context.temp_allocator)
		ord: uint
		for owner in eng.decor_store.marks {
			for m in owner.marks {
				if m.from < m.to {
					l, hh := min(lo, doc_len), min(hi, doc_len)
					if l < hh && m.from < hh && m.to > l {
						append(&want, ord)
						append(&spans, m)
					}
				} else if m.style.min_width != nil {
					if mw, _ := m.style.min_width.?; mw > 0 {
						in_window := m.from >= lo && m.from < min(phi, doc_len)
						at_eof := final && m.from == doc_len
						if (in_window || at_eof) && m.from <= doc_len {
							append(&want, ord)
							append(&spans, m)
						}
					}
				}
				ord += 1
			}
		}
		if !testing.expectf(t, len(s.marks) == len(want), "%s: %d window marks, oracle %d", label, len(s.marks), len(want)) {
			return
		}
		for m, i in s.marks {
			testing.expectf(t, m.ordinal == want[i], "%s: ordinal %d want %d", label, m.ordinal, want[i])
			testing.expect(t, m.from == spans[i].from && m.to == spans[i].to)
		}
		// per-row buckets: a superset of the marks touching each row's bytes, in ordinal order
		for i in 0 ..< int(window_count(w)) {
			rng := document.document_line_range(doc, w.first + uint(i))
			bucket := s.row_idx[s.row_start[i]:s.row_start[i + 1]]
			for k in 1 ..< len(bucket) {
				testing.expect(t, s.marks[bucket[k - 1]].ordinal < s.marks[bucket[k]].ordinal, "bucket in ordinal order")
			}
			for m, mi in s.marks {
				touches: bool
				if m.from == m.to {
					touches = m.from >= rng.from && m.from <= rng.to
				} else {
					touches = m.from < rng.to && m.to > rng.from
				}
				in_bucket := slice.contains(bucket, mi)
				if touches {
					testing.expectf(t, in_bucket, "%s: row %d is missing mark %d", label, i, m.ordinal)
				}
				if in_bucket {
					testing.expectf(t, m.from <= rng.to && (m.from == m.to || m.to > rng.from), "%s: stray mark in row %d", label, i)
				}
			}
		}
	}
	if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
	check(t, &h, doc_len, "top")
	builds := h.view.syntax.stats.index_builds
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect_value(t, h.view.syntax.stats.index_builds, builds) // an unchanged key reuses the index
	check(t, &h, doc_len, "top again")

	editor.engine_scroll_to(&h.eng, 1e6) // the final window reports EOF points
	if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
	check(t, &h, doc_len, "bottom")
	eof := 0
	for m in h.view.syntax.marks {
		if m.from == doc_len && m.to == doc_len {eof += 1}
	}
	testing.expect_value(t, eof, 5)
}

// ---- hold, scratch and opacity -------------------------------------------------------------

@(test)
test_styles_failed_prepare_keeps_the_focus_hold :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	f := Failing{inner = mem.tracking_allocator(&track), countdown = -1}
	h: Harness
	if !harness_init(t, &h, "fn a() {}\n", {}, failing_allocator(&f)) {return}
	defer harness_destroy(&h)
	_ = syntax_bind(&h.view, "a.rs")
	p := params_for(240, 100, 1)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	syntax_hold_progress(&h.view)
	_, _ = insert_text(&h.view, "x") // new revision: the next prepare must allocate (new rows, fetch)
	f.countdown = 0
	err := prepare(&h.view, p)
	f.countdown = -1
	testing.expect(t, err != .None)
	testing.expect(t, h.view.syntax.hold, "a failed prepare keeps the hold for the retry")
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect(t, !h.view.syntax.hold, "a committed pass consumes the hold")
}

@(test)
test_styles_decoration_scratch_is_trimmed_after_a_big_window :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "abcdef\nsecond\n") {return}
	defer harness_destroy(&h)
	red := [4]f32{1, 0, 0, 1}
	big := make([]decor.Mark, 5000, context.temp_allocator)
	for i in 0 ..< len(big) {
		big[i] = decor.Mark{from = 0, to = 1, style = decor.Mark_Style{color = red}}
	}
	testing.expect_value(t, editor.engine_set_marks(&h.eng, "big", big), editor.Error.None)
	p := params_for(240, 100, 1)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	s := &h.view.syntax
	testing.expect(t, cap(s.hit_ords) <= SCRATCH_TRIM_ELEMS, "transient hit scratch released")
	testing.expect(t, cap(s.row_marks) <= SCRATCH_TRIM_ELEMS, "row scratch released")
	testing.expect(t, cap(s.bounds) <= SCRATCH_TRIM_ELEMS, "bounds scratch released")
	testing.expect(t, cap(s.marks) >= 5000, "the committed copies stay for reuse")
	testing.expect_value(t, editor.engine_clear_marks(&h.eng, "big"), editor.Error.None)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect(t, cap(s.marks) <= SCRATCH_TRIM_ELEMS, "committed copies shrink once the window is small")
	testing.expect(t, cap(s.row_idx) <= SCRATCH_TRIM_ELEMS)
}

@(test)
test_styles_opacity_clamps_and_nonfinite_is_ignored :: proc(t: ^testing.T) {
	src := "abc"
	m: Display_Map
	if !testing.expect_value(t, display_map_init(&m, src, false), Display_Error.None) {return}
	defer display_map_destroy(&m)
	base := [4]f32{0, 0, 0, 1}
	red := [4]f32{1, 0, 0, 1}
	out := make([dynamic]text.Color_Run, context.temp_allocator)
	bounds := make([dynamic]int, context.temp_allocator)
	Case :: struct {
		o:    f32,
		want: [4]f32,
	}
	cases := [?]Case {
		{2, {1, 0, 0, 1}}, // clamped to 1 like rgba_mul_alpha and Rust mul_alpha
		{-1, {1, 0, 0, 0}}, // clamped to 0: transparent, still a run
		{0.25, {1, 0, 0, 0.25}},
		{math.nan_f32(), red}, // non-finite factors are ignored
		{math.inf_f32(1), red},
	}
	for c in cases {
		marks := []Win_Mark{{from = 0, to = 3, color = red, opacity = c.o}}
		rerr := syntax_resolve_runs(&m, src, []hl.Line_Token{}, nil, base, marks, nil, &bounds, &out)
		testing.expect_value(t, rerr, Run_Error.None)
		if testing.expectf(t, len(out) == 1, "opacity %v yields one run", c.o) {
			testing.expect_value(t, out[0].rgba, c.want)
		}
		// the line opacity clamps the same way
		line := Win_Format{line = 0, color = red, opacity = c.o}
		rerr = syntax_resolve_runs(&m, src, []hl.Line_Token{}, nil, base, nil, line, &bounds, &out)
		testing.expect_value(t, rerr, Run_Error.None)
		if testing.expect_value(t, len(out), 1) {
			testing.expect_value(t, out[0].rgba, c.want)
		}
	}
}
