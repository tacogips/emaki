#+build darwin
#+test
package rich_layout

// Unit tests for bounded long-paragraph layout:
// - Verified range arithmetic (Lean #eval vectors + edge cases)
// - UAX #9 paragraph bidi resolution & L1/L2 visual row ordering
// - Forced-seam differential parity vs whole-paragraph uncached shaping
//   (ligatures, SFNS 3-em-dash, combining, emoji ZWJ, CJK, tabs, controls,
//    styled runs, size fragments, justification, markers, long mixed bidi)
// - Oversized cluster reporting, native faults, cancellation before swap,
//   same-length edit invalidation, allocator fault sweeps and CF ledger balance

import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import r "../rich"

@(test)
long_text_range_contract_matches_lean_vectors :: proc(tt: ^testing.T) {
	// #eval windows [0,4,7,10,13,16] 7 16 0 => some [(0,7), (7,13), (13,16)]
	stops1 := []uint{0, 4, 7, 10, 13, 16}
	ws1, _, err1 := long_text_windows(stops1, 7, 16, 0, context.allocator)
	defer free_slice(ws1, context.allocator)
	testing.expect_value(tt, err1, Error.None)
	testing.expect_value(tt, len(ws1), 3)
	if len(ws1) == 3 {
		testing.expect_value(tt, ws1[0], R{0, 7})
		testing.expect_value(tt, ws1[1], R{7, 13})
		testing.expect_value(tt, ws1[2], R{13, 16})
	}

	// #eval windows [0,4,7] 3 7 0 => none (Oversized_Cluster at 0)
	stops2 := []uint{0, 4, 7}
	ws2, fail2, err2 := long_text_windows(stops2, 3, 7, 0, context.allocator)
	defer free_slice(ws2, context.allocator)
	testing.expect_value(tt, err2, Error.Oversized_Cluster)
	testing.expect_value(tt, fail2, uint(0))

	// #eval windows [0] 4 0 0 => some []
	stops3 := []uint{0}
	ws3, _, err3 := long_text_windows(stops3, 4, 0, 0, context.allocator)
	defer free_slice(ws3, context.allocator)
	testing.expect_value(tt, err3, Error.None)
	testing.expect_value(tt, len(ws3), 0)

	// #eval snap 3 [0,2,5,6] => 2
	testing.expect_value(tt, long_text_snap(3, []uint{0, 2, 5, 6}), uint(2))
	testing.expect_value(tt, long_text_snap(0, []uint{0, 2, 5, 6}), uint(0))
	testing.expect_value(tt, long_text_snap(5, []uint{0, 2, 5, 6}), uint(5))
	testing.expect_value(tt, long_text_snap(99, []uint{0, 2, 5, 6}), uint(6))

	// #eval relative (101,50) (108,53) => (7, 3)
	rel, rok := long_text_relative(Long_Offset{101, 50}, Long_Offset{108, 53})
	testing.expect(tt, rok)
	testing.expect_value(tt, rel, Long_Offset{7, 3})

	// #eval absolute (101,50) (7,3) => (108, 53)
	abs_off, aok := long_text_absolute(Long_Offset{101, 50}, Long_Offset{7, 3})
	testing.expect(tt, aok)
	testing.expect_value(tt, abs_off, Long_Offset{108, 53})

	// Underflow rejected by relative.
	_, bad_rel := long_text_relative(Long_Offset{10, 5}, Long_Offset{9, 5})
	testing.expect(tt, !bad_rel)

	// uniqueProjection strict co-order check.
	testing.expect(tt, long_text_unique_projection_valid([]uint{0, 4, 7}, []uint{0, 2, 3}))
	testing.expect(tt, !long_text_unique_projection_valid([]uint{0, 4, 4}, []uint{0, 2, 3}))
	testing.expect(tt, !long_text_unique_projection_valid([]uint{0, 4, 7}, []uint{0, 2, 2}))
}

@(test)
bidi_resolver_handles_isolates_digits_brackets_and_l2_reversal :: proc(tt: ^testing.T) {
	// Pure LTR fast path emits 1 level-0 run.
	ltr, err0 := bidi_resolve_paragraph("hello world 123 (abc)", context.allocator)
	defer bidi_paragraph_destroy(&ltr, context.allocator)
	testing.expect_value(tt, err0, Error.None)
	testing.expect_value(tt, ltr.base_level, u8(0))
	testing.expect(tt, !ltr.has_rtl)
	testing.expect_value(tt, len(ltr.runs), 1)

	// RTL paragraph with embedded European digits: "שלום 123 עולם"
	// Visual order left-to-right: "עולם", "123", "שלום" (levels 1, 2, 1 -> reversed at level 1).
	rtl_txt := "שלום 123 עולם"
	bp, err1 := bidi_resolve_paragraph(rtl_txt, context.allocator)
	defer bidi_paragraph_destroy(&bp, context.allocator)
	testing.expect_value(tt, err1, Error.None)
	testing.expect_value(tt, bp.base_level, u8(1))
	testing.expect(tt, bp.has_rtl)
	testing.expect(tt, len(bp.runs) >= 3)

	vis := make([dynamic]Bidi_Run, 0, 8, context.allocator)
	defer delete(vis)
	testing.expect(tt, bidi_row_visual_runs(rtl_txt, bp, 0, uint(len(rtl_txt)), &vis))
	testing.expect(tt, len(vis) >= 3)
	// First visual run is the logical tail ("עולם"), last visual run is logical head ("שלום").
	testing.expect(tt, vis[0].from > vis[len(vis) - 1].from)
	// Middle digits run has even level (2).
	found_even := false
	for vr in vis {
		if vr.level == 2 {
			found_even = true
		}
	}
	testing.expect(tt, found_even)

	// Isolate FSI/PDI keeps inner direction isolated from surrounding neutrals.
	iso_txt := "abc \u2067שלום 123\u2069 def"
	bp2, err2 := bidi_resolve_paragraph(iso_txt, context.allocator)
	defer bidi_paragraph_destroy(&bp2, context.allocator)
	testing.expect_value(tt, err2, Error.None)
	testing.expect_value(tt, bp2.base_level, u8(0))
	testing.expect(tt, bp2.has_rtl)
}

compare_long_to_whole :: proc(
	tt: ^testing.T,
	label: string,
	content_val: Content,
	opts: Options,
	target_payload: uint,
	max_req: uint,
	halo: uint,
) {
	NS.scoped_autoreleasepool()
	ledger_before := cf_ledger_snapshot()
	{
		ref_w, long_w: Workspace
		ref_p, long_p: Plan
		if !testing.expect_value(tt, workspace_init(&ref_w, context.allocator), Error.None) {
			return
		}
		defer workspace_destroy(&ref_w)
		defer plan_destroy(&ref_p)
		if !testing.expect_value(tt, workspace_init(&long_w, context.allocator), Error.None) {
			return
		}
		defer workspace_destroy(&long_w)
		defer plan_destroy(&long_p)

		workspace_set_long_config(&long_w, Long_Text_Config{
			force_long        = true,
			max_request_bytes = max_req,
			max_request_units = max_req,
			target_payload    = target_payload,
			halo_override     = halo,
		})

		if !testing.expectf(tt, build(&ref_p, &ref_w, content_val, opts) == .None, "%s: reference build failed", label) {
			return
		}
		lerr := build(&long_p, &long_w, content_val, opts)
		if !testing.expectf(tt, lerr == .None, "%s: long build failed with %v", label, lerr) {
			return
		}
		stats := workspace_long_stats(&long_w)
		testing.expectf(tt, stats.max_request_bytes <= max_req, "%s: request bytes %d > %d", label, stats.max_request_bytes, max_req)
		testing.expectf(tt, stats.max_request_units <= max_req, "%s: request units %d > %d", label, stats.max_request_units, max_req)

		rv := view(&ref_p)
		lv := view(&long_p)
		testing.expectf(tt, len(lv.rows) == len(rv.rows), "%s: row count want %d got %d", label, len(rv.rows), len(lv.rows))
		if len(lv.rows) != len(rv.rows) {
			return
		}
		for i in 0 ..< len(rv.rows) {
			a, b := rv.rows[i], lv.rows[i]
			testing.expectf(tt, a.visual.bytes == b.visual.bytes, "%s row %d bytes: want %v got %v", label, i, a.visual.bytes, b.visual.bytes)
			testing.expectf(tt, a.display == b.display, "%s row %d display: want %v got %v", label, i, a.display, b.display)
			testing.expectf(tt, abs(a.y - b.y) <= 0.01 && abs(a.height - b.height) <= 0.01, "%s row %d y/h mismatch", label, i)

			// Flatten glyphs in visual order and compare discrete glyph IDs, faces, spans and geometry within 0.01pt.
			rg := make([dynamic]Glyph, 0, 32, context.allocator)
			lg := make([dynamic]Glyph, 0, 32, context.allocator)
			defer delete(rg)
			defer delete(lg)
			for pc in a.pieces {
				for g in pc.glyphs {
					append(&rg, g)
				}
			}
			for pc in b.pieces {
				for g in pc.glyphs {
					append(&lg, g)
				}
			}
			testing.expectf(tt, len(lg) == len(rg), "%s row %d glyph count want %d got %d", label, i, len(rg), len(lg))
			for gi in 0 ..< min(len(rg), len(lg)) {
				g0, g1 := rg[gi], lg[gi]
				testing.expectf(tt, g0.id == g1.id && g0.bytes == g1.bytes && g0.display == g1.display,
					"%s row %d glyph %d discrete mismatch: want id=%d bytes=%v got id=%d bytes=%v",
					label, i, gi, g0.id, g0.bytes, g1.id, g1.bytes)
				testing.expectf(tt, rv.faces[g0.face].postscript_name == lv.faces[g1.face].postscript_name,
					"%s row %d glyph %d face mismatch: want %s got %s",
					label, i, gi, rv.faces[g0.face].postscript_name, lv.faces[g1.face].postscript_name)
				testing.expectf(tt, abs(g0.origin.x - g1.origin.x) <= 0.05 && abs(g0.advance.x - g1.advance.x) <= 0.01,
					"%s row %d glyph %d geom mismatch: want orig=%v adv=%v got orig=%v adv=%v",
					label, i, gi, g0.origin, g0.advance, g1.origin, g1.advance)
			}

			// Compare all legal caret offsets and UTF-16 units.
			testing.expectf(tt, len(b.positions) == len(a.positions), "%s row %d pos count want %d got %d", label, i, len(a.positions), len(b.positions))
			for pi in 0 ..< min(len(a.positions), len(b.positions)) {
				p0, p1 := a.positions[pi], b.positions[pi]
				testing.expectf(tt, p0.offset == p1.offset && p0.units == p1.units && abs(p0.x - p1.x) <= 0.05,
					"%s row %d pos %d mismatch: want %v got %v", label, i, pi, p0, p1)
			}
		}
	}
	acq, rel := cf_ledger_balance(ledger_before, cf_ledger_snapshot())
	testing.expectf(tt, acq == rel, "%s: CF ledger leak acq=%d rel=%d", label, acq, rel)
}

@(test)
forced_internal_seams_match_whole_paragraph_shaping :: proc(tt: ^testing.T) {
	// Sweep seam positions across ligatures, SFNS 3-em-dash, combining, emoji ZWJ,
	// CJK punctuation, tabs, styled runs, size fragments, justification and markers.
	cases := [?]struct{
		label: string,
		text:  string,
		wrap:  bool,
		width: i32,
		cap:   uint,
		max_r: uint,
		halo:  uint,
	}{
		{"ffi_ligature_seam", "office difficult baffle waffle shuffle ffi ffl fi fl", false, 800, 12, 128, 16},
		{"sfns_em_dash_ligatures", "\U00010400——————————————————", false, 800, 16, 128, 18},
		{"combining_and_cjk", "e\u0301x a\u0300\u0301\u0302b か\u3099 日本語の文章、テストです。「括弧」も含みます。", true, 220, 20, 128, 16},
		{"emoji_zwj_and_flags", "a 👍🏽 b 🇯🇵🇺🇸 c 👩‍💻 d 👨‍👩‍👧‍👦 e 𝒳𝒴𝒵", false, 800, 24, 160, 24},
		{"tabs_from_segment_col", "a\tb\tcd\tefg\thijk\tlmnop\tqr", false, 800, 10, 128, 12},
		{"hard_controls_embedded", "alpha\rbeta\vgamma\fdelta\u0085eps\u2028zeta\u2029eta", false, 800, 14, 128, 16},
		{"wrapped_latin_prose", "The quick brown fox jumps over the lazy dog and keeps running down the sunlit path.", true, 180, 24, 256, 24},
	}

	for c in cases {
		opts := test_options(c.width, c.wrap)
		opts.inputs.viewport = IRect{0, 0, 900, 600}
		compare_long_to_whole(tt, c.label, Content{text = c.text, selection = {2, 8}}, opts, c.cap, c.max_r, c.halo)
	}

	// Styled runs + size fragments + highlights + markers across internal seams.
	styled_text := "alpha bold italic large normal￼after marker text"
	spans := []r.Rich_Span{
		{from = 6, to = 17, bold = {true, true}, color = {true, Color{0.8, 0.1, 0.1, 1}}},
		{from = 11, to = 23, italic = {true, true}, font_size = {true, 22}},
		{from = 0, to = 10, highlight = {true, Color{1, 1, 0, 0.4}}},
	}
	elems := []r.Rich_Element{
		{id = 42, pos = 30, display = .Block, media = r.Image{"a", "b"}, metrics = {width = 120, height = 32}},
	}
	opts_s := test_options(260, true)
	opts_s.inputs.viewport = IRect{0, 0, 400, 600}
	compare_long_to_whole(tt, "styled_sized_markers", Content{text = styled_text, spans = spans, elements = elems}, opts_s, 14, 128, 16)

	// Justified paragraph across internal seams.
	just_text := "one two three four five six seven eight nine ten eleven twelve thirteen fourteen"
	blocks := []r.Block_Entry{{line = 0, layout = {align = .Justify}}}
	opts_j := test_options(160, true)
	opts_j.inputs.viewport = IRect{0, 0, 400, 600}
	compare_long_to_whole(tt, "justified_wrap", Content{text = just_text, blocks = blocks}, opts_j, 24, 256, 24)
}

@(test)
long_mixed_bidi_crossing_internal_cuts :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	ledger_before := cf_ledger_snapshot()
	{
		w: Workspace
		p: Plan
		testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
		defer workspace_destroy(&w)
		defer plan_destroy(&p)

		// Long mixed-direction string crossing multiple internal cuts:
		// Hebrew + Arabic joining + digits + isolates + neutral runs + Latin.
		b := strings.builder_make(context.allocator)
		defer strings.builder_destroy(&b)
		for _ in 0 ..< 6 {
			strings.write_string(&b, "abc שלום 123 مرحبا بالعالم (456) \u2067עברית 789\u2069 --- def ")
		}
		txt := strings.to_string(b)
		workspace_set_long_config(&w, Long_Text_Config{
			force_long        = true,
			max_request_bytes = 128,
			max_request_units = 128,
			target_payload    = 36,
			halo_override     = 16,
		})
		opts := test_options(240, true)
		opts.inputs.viewport = IRect{0, 0, 600, 800}
		err := build(&p, &w, Content{text = txt, selection = {4, 30}}, opts)
		testing.expect_value(tt, err, Error.None)
		v := view(&p)
		testing.expect(tt, len(v.rows) > 2)
		found_rtl := false
		found_secondary := false
		for row in v.rows {
			for pc in row.pieces {
				if pc.rtl {
					found_rtl = true
				}
			}
			for pos in row.positions {
				if pos.secondary {
					found_secondary = true
				}
				testing.expect(tt, pos.offset <= uint(len(txt)))
			}
		}
		testing.expect(tt, found_rtl)
		testing.expect(tt, found_secondary)
		testing.expect(tt, workspace_long_stats(&w).max_request_bytes <= 128)
	}
	acq, rel := cf_ledger_balance(ledger_before, cf_ledger_snapshot())
	testing.expect_value(tt, acq, rel)
}

@(test)
oversized_cluster_and_fault_atomicity_preserve_prior_plan :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	ledger_before := cf_ledger_snapshot()
	{
		scratch: Tally
		sa := tally_init(&scratch)
		defer tally_destroy(&scratch)

		w: Workspace
		p: Plan
		testing.expect_value(tt, workspace_init_with_cache(&w, sa, sa, 4 << 20), Error.None)
		defer workspace_destroy(&w)
		defer plan_destroy(&p)

		opts := test_options(200, false)
		opts.inputs.viewport = IRect{0, 0, 400, 120}

		// Commit an initial live plan.
		prior_txt := "prior stable long-text plan content"
		workspace_set_long_config(&w, Long_Text_Config{force_long = true, max_request_bytes = 64, max_request_units = 64, target_payload = 16, halo_override = 8})
		testing.expect_value(tt, build_with(&p, &w, Content{text = prior_txt, revision = 1}, opts, &w.cache), Error.None)
		prior_rows_ptr := raw_data(view(&p).rows)
		prior_text_ptr := raw_data(view(&p).text)
		testing.expect_value(tt, workspace_long_stats(&w).cold_index_builds, u64(1))

		// Warm viewport-only move hits immutable index (zero cold index rebuilds, zero caret_boundaries!).
		before_cb := w.seg.probe.caret_boundaries
		opts_moved := opts
		opts_moved.inputs.scroll_x = 10.0
		testing.expect_value(tt, build_with(&p, &w, Content{text = prior_txt, revision = 1}, opts_moved, &w.cache), Error.None)
		testing.expect_value(tt, workspace_long_stats(&w).warm_index_hits, u64(1))
		testing.expect_value(tt, w.seg.probe.caret_boundaries, before_cb)
		prior_rows_ptr = raw_data(view(&p).rows)
		prior_text_ptr = raw_data(view(&p).text)

		// Same-length edit (even with same revision!) invalidates via exact text equality.
		edited_same_len := "prior stable long-text plan contenX"
		testing.expect_value(tt, len(edited_same_len), len(prior_txt))
		testing.expect_value(tt, build_with(&p, &w, Content{text = edited_same_len, revision = 1}, opts_moved, &w.cache), Error.None)
		testing.expect_value(tt, workspace_long_stats(&w).cold_index_builds, u64(1))
		testing.expect_value(tt, workspace_long_stats(&w).warm_index_hits, u64(0))
		prior_rows_ptr = raw_data(view(&p).rows)
		prior_text_ptr = raw_data(view(&p).text)

		// Indivisible oversized cluster (emoji ZWJ family 25 bytes > max_request_bytes = 12) returns Oversized_Cluster with source range.
		zwj := "a👨‍👩‍👧‍👦b"
		workspace_set_long_config(&w, Long_Text_Config{force_long = true, max_request_bytes = 12, max_request_units = 12, target_payload = 8, halo_override = 2})
		oerr := build_with(&p, &w, Content{text = zwj, revision = 2}, opts, &w.cache)
		testing.expect_value(tt, oerr, Error.Oversized_Cluster)
		ost := workspace_long_stats(&w)
		testing.expect_value(tt, ost.oversized_range, R{1, uint(len(zwj) - 1)})
		// Prior plan and borrows untouched!
		testing.expect_value(tt, view(&p).text, edited_same_len)
		testing.expect_value(tt, raw_data(view(&p).rows), prior_rows_ptr)
		testing.expect_value(tt, raw_data(view(&p).text), prior_text_ptr)

		// Native fault at request 1 and cancel before swap both preserve prior plan & borrows.
		workspace_set_long_config(&w, Long_Text_Config{force_long = true, max_request_bytes = 64, max_request_units = 64, target_payload = 16, halo_override = 4, fault = .Native_At_Request, fault_at = 1})
		testing.expect_value(tt, build_with(&p, &w, Content{text = "new candidate text here", revision = 3}, opts, &w.cache), Error.Native)
		testing.expect_value(tt, raw_data(view(&p).rows), prior_rows_ptr)
		testing.expect_value(tt, raw_data(view(&p).text), prior_text_ptr)

		workspace_set_long_config(&w, Long_Text_Config{force_long = true, max_request_bytes = 64, max_request_units = 64, target_payload = 16, halo_override = 4, fault = .Cancel_Before_Swap})
		testing.expect_value(tt, build_with(&p, &w, Content{text = "new candidate text here", revision = 3}, opts, &w.cache), Error.Native)
		testing.expect_value(tt, raw_data(view(&p).rows), prior_rows_ptr)
		testing.expect_value(tt, raw_data(view(&p).text), prior_text_ptr)

		// Allocator fault sweep on long build: every fault preserves prior plan and cleans up completely.
		workspace_set_long_config(&w, Long_Text_Config{force_long = true, max_request_bytes = 64, max_request_units = 64, target_payload = 16, halo_override = 4})
		succeeded := false
		for fail_at in 1 ..= 300 {
			scratch.calls = 0
			scratch.fail_at = fail_at
			ferr := build_with(&p, &w, Content{text = "retry target alpha beta gamma", revision = 4}, opts, &w.cache)
			scratch.fail_at = 0
			if ferr == .None {
				succeeded = true
				break
			}
			testing.expect_value(tt, ferr, Error.Out_Of_Memory)
			testing.expect_value(tt, raw_data(view(&p).rows), prior_rows_ptr)
			testing.expect_value(tt, raw_data(view(&p).text), prior_text_ptr)
		}
		testing.expect(tt, succeeded)

		plan_destroy(&p)
		workspace_destroy(&w)
		testing.expect_value(tt, scratch.live_bytes, 0)
	}
	acq, rel := cf_ledger_balance(ledger_before, cf_ledger_snapshot())
	testing.expect_value(tt, acq, rel)
}
