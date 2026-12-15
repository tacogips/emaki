#+build darwin
#+test
package rich_layout

// Acceptance tests of the shaping and wrap cache required by
// odin/text_cache/design.md: complete CoreFoundation accounting, live
// re-initialisation, hard controls, reordered font fallback, the full
// preflight matrix, effective size and range handling, non-reshaping changes
// and caller storage that is freed after publication. Every cached frame is
// compared with the public uncached build.

import "core:math"
import "core:strings"
import "core:testing"
import dec "../decor"
import h "../highlight"
import r "../rich"

// ---------------------------------------------------------------------------
// Helpers

// parity builds both ways and expects the same error; when the build succeeds
// the two Views must be identical.
parity :: proc(tt: ^testing.T, rig: ^Rig, data: Content, options: Options, label: string) -> bool {
	cached_err := build_cached(&rig.cached_plan, &rig.cached, data, options)
	oracle_err := build(&rig.oracle_plan, &rig.oracle, data, options)
	if !testing.expect_value(tt, cached_err, oracle_err) {
		return false
	}
	if cached_err != .None {
		return true
	}
	return views_equal(tt, view(&rig.cached_plan), view(&rig.oracle_plan), label)
}

// expect_cf_balanced: every create and retain since `start` has a release.
expect_cf_balanced :: proc(tt: ^testing.T, start: Cf_Ledger, label: string, loc := #caller_location) {
	acquired, released := cf_ledger_balance(start, cf_ledger_snapshot())
	testing.expectf(tt, acquired == released, "%s: CF acquired %d, released %d", label, acquired, released, loc = loc)
	testing.expectf(tt, acquired > 0, "%s: the ledger saw no CoreFoundation activity", label, loc = loc)
}

// ---------------------------------------------------------------------------
// CoreFoundation ownership

cf_lifecycle :: proc(tt: ^testing.T, text: string, budget: u64) {
	rig: Rig
	if !rig_init(tt, &rig, budget) {
		return
	}
	defer rig_destroy(&rig)
	store: Corpus_Storage
	for width, index in ([?]i32{240, 88, 240, 600, 1, 240}) {
		testing.expect(tt, frame(tt, &rig, corpus_data(&store, text, uint(index)), test_options(width), "cf frame"))
	}
	testing.expect_value(tt, workspace_cache_clear(&rig.cached), Error.None)
	testing.expect(tt, frame(tt, &rig, corpus_data(&store, text), test_options(240), "cf after clear"))
}

cf_failure :: proc(tt: ^testing.T, ordinal: int) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	data := Content{text = "failure injection text that wraps at this width to produce several rows"}
	rig.store.calls = 0
	rig.store.fail_at = ordinal
	testing.expect(tt, frame(tt, &rig, data, test_options(110), "cf failure"))
	rig.store.fail_at = 0
	testing.expect(tt, frame(tt, &rig, data, test_options(110), "cf retry"))
}

@(test)
cf_creates_retains_and_releases_balance_on_every_lifecycle_path :: proc(tt: ^testing.T) {
	text := corpus_text()
	defer delete(text)
	// Populate, resize A/B/A, clear, repopulate, destroy.
	{
		start := cf_ledger_snapshot()
		cf_lifecycle(tt, text, 16 << 20)
		expect_cf_balanced(tt, start, "lifecycle")
	}
	// Constrained budgets: eviction, rejection and bypass all release handles.
	for budget in ([?]u64{0, 4 << 10, 24 << 10, 96 << 10}) {
		start := cf_ledger_snapshot()
		cf_lifecycle(tt, text, budget)
		expect_cf_balanced(tt, start, "budget")
	}
	// A cache-store allocation failure at each of the first ordinals.
	for ordinal in 1 ..= 40 {
		start := cf_ledger_snapshot()
		cf_failure(tt, ordinal)
		expect_cf_balanced(tt, start, "allocation failure")
	}
}

@(test)
cf_handles_are_held_while_the_workspace_lives_and_released_on_destroy :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	start := cf_ledger_snapshot()
	testing.expect(tt, frame(tt, &rig, Content{text = MEASURE_TEXT}, test_options(240), "populate"))
	live_acquired, live_released := cf_ledger_balance(start, cf_ledger_snapshot())
	testing.expect(tt, live_acquired > live_released, "the cache and the font tables retain native handles")
	workspace_destroy(&rig.cached)
	workspace_destroy(&rig.oracle)
	acquired, released := cf_ledger_balance(start, cf_ledger_snapshot())
	testing.expect_value(tt, released, acquired)
	plan_destroy(&rig.cached_plan)
	plan_destroy(&rig.oracle_plan)
	tally_destroy(&rig.store)
	tally_destroy(&rig.scratch)
	tally_destroy(&rig.oracle_scratch)
}

// ---------------------------------------------------------------------------
// Live re-initialisation

@(test)
reinitialising_a_live_workspace_is_rejected_without_leaking :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	data := Content{text = MEASURE_TEXT}
	testing.expect(tt, frame(tt, &rig, data, test_options(240), "populate"))
	stats := workspace_cache_stats(&rig.cached)
	store_live := rig.store.live_bytes
	scratch_live := rig.scratch.live_bytes
	ledger := cf_ledger_snapshot()
	err := workspace_init_with_cache(&rig.cached, A{tally_proc, &rig.scratch}, A{tally_proc, &rig.store}, 1 << 20)
	testing.expect_value(tt, err, Error.Invalid_Data)
	testing.expect_value(tt, workspace_cache_stats(&rig.cached), stats)
	testing.expect_value(tt, rig.store.live_bytes, store_live)
	testing.expect_value(tt, rig.scratch.live_bytes, scratch_live)
	testing.expect_value(tt, cf_ledger_snapshot(), ledger)
	// The retained entries still serve the next frame.
	typesetters := rig.cached.seg.probe.typesetter_create
	testing.expect(tt, frame(tt, &rig, data, test_options(240), "after rejected init"))
	testing.expect_value(tt, rig.cached.seg.probe.typesetter_create, typesetters)
	testing.expect(tt, workspace_cache_stats(&rig.cached).layout_hits > stats.layout_hits)
}

// ---------------------------------------------------------------------------
// Hard controls and font fallback

@(test)
hard_controls_are_replaced_identically_through_the_cache :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	// CR, VT, FF, NEL, LS and PS are hard controls; each is shaped as U+200B.
	text := "cr\rvt\x0bff\x0cnel\u0085ls ps end of the line that wraps around"
	for width, index in ([?]i32{400, 90, 400, 60, 90}) {
		data := Content {
			text      = text,
			selection = {anchor = 0, head = uint(index)},
		}
		testing.expect(tt, parity(tt, &rig, data, test_options(width), "hard controls"))
	}
	// The shape is reused: the replaced text is part of the entry, not the key.
	creates := rig.cached.seg.probe.typesetter_create
	testing.expect(tt, parity(tt, &rig, Content{text = text}, test_options(400), "hard controls warm"))
	testing.expect_value(tt, rig.cached.seg.probe.typesetter_create, creates)
	testing.expect(tt, workspace_cache_stats(&rig.cached).shape_hits > 0)
}

@(test)
reordered_segments_translate_cached_font_faces :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	latin := "Latin text only"
	japanese := "日本語のテキストと🙂絵文字"
	arabic := "مرحبا بالعالم"
	options := test_options(400)
	first, _ := strings.concatenate({latin, "\n", japanese, "\n", arabic})
	second, _ := strings.concatenate({arabic, "\n", japanese, "\n", latin})
	third, _ := strings.concatenate({japanese, "\n", latin})
	defer delete(first)
	defer delete(second)
	defer delete(third)
	testing.expect(tt, frame(tt, &rig, Content{text = first}, options, "cold order"))
	creates := rig.cached.seg.probe.typesetter_create
	hits := workspace_cache_stats(&rig.cached).shape_hits
	// The same shapes in another order meet different build-local face ids.
	testing.expect(tt, frame(tt, &rig, Content{text = second}, options, "reversed order"))
	testing.expect_value(tt, rig.cached.seg.probe.typesetter_create, creates)
	testing.expect(tt, workspace_cache_stats(&rig.cached).shape_hits >= hits + 3)
	testing.expect(tt, frame(tt, &rig, Content{text = third}, options, "dropped segment"))
	testing.expect_value(tt, rig.cached.seg.probe.typesetter_create, creates)
	testing.expect(tt, frame(tt, &rig, Content{text = first}, options, "restored order"))
	testing.expect_value(tt, rig.cached.seg.probe.typesetter_create, creates)
}

// ---------------------------------------------------------------------------
// Preflight matrix

with_palette :: proc(options: Options, palette: ^dec.Palette) -> Options {
	out := options
	out.palette = palette
	return out
}

with_formats :: proc(options: Options, formats: []dec.Resolved_Line_Format) -> Options {
	out := options
	out.formats = formats
	return out
}

with_marks :: proc(options: Options, marks: []dec.Mark) -> Options {
	out := options
	out.marks = marks
	return out
}

with_blocks :: proc(data: Content, blocks: []r.Block_Entry) -> Content {
	out := data
	out.blocks = blocks
	return out
}

with_elements :: proc(data: Content, elements: []r.Rich_Element) -> Content {
	out := data
	out.elements = elements
	return out
}

@(test)
non_finite_secondary_inputs_are_rejected_before_any_mutation :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	populated := Content{text = "stable text"}
	options := test_options(240)
	testing.expect(tt, frame(tt, &rig, populated, options, "populate"))
	before_stats := workspace_cache_stats(&rig.cached)
	before_rows := len(view(&rig.cached_plan).rows)
	probe_before := rig.cached.seg.probe
	calls_before := rig.scratch.calls
	store_before := rig.store.calls
	ledger_before := cf_ledger_snapshot()

	// The last of three lines is the bad one: nothing may be cached for the
	// lines before it.
	multi := "first line\nsecond line\nthird line"
	last_start := uint(len("first line\nsecond line\n"))

	for bad in ([?]f32{math.nan_f32(), math.inf_f32(1), math.inf_f32(-1)}) {
		palette_color: dec.Palette
		palette_color.cursor = dec.Rgba{bad, 0, 0, 1}
		palette_token: dec.Palette
		palette_token.tokens = make([dynamic]dec.Token_Entry, 0, 1)
		append(&palette_token.tokens, dec.Token_Entry{key = transmute([]u8)string("kw"), color = dec.Rgba{0, bad, 0, 1}})
		defer delete(palette_token.tokens)

		formats_opacity := [1]dec.Resolved_Line_Format{{line = 0, style = dec.Line_Format_Style{opacity = bad}}}
		formats_marker := [1]dec.Resolved_Line_Format {
			{line = 0, style = dec.Line_Format_Style{gutter_marker = dec.Gutter_Marker{text = "x", color = dec.Rgba{bad, 0, 0, 1}}}},
		}
		marks_opacity := [1]dec.Mark{{from = 0, to = 4, style = dec.Mark_Style{opacity = bad}}}
		marks_underline := [1]dec.Mark{{from = 0, to = 4, style = dec.Mark_Style{underline = dec.Underline{color = dec.Rgba{bad, 0, 0, 1}, thickness = 1}}}}
		blocks_space := [1]r.Block_Entry{{0, r.Block_Layout{space_before = bad}}}
		blocks_background := [1]r.Block_Entry{{0, r.Block_Layout{background = r.Opt(Color){true, Color{bad, 0, 0, 1}}}}}
		elements := [1]r.Rich_Element{{id = 1, pos = 0, metrics = r.Element_Metrics{width = bad, height = 1, ascent = 1}}}
		last_span := [1]r.Rich_Span{{from = last_start, to = last_start + 5, color = {true, Color{bad, 0, 0, 1}}}}
		last_data := Content {
			text  = multi,
			spans = last_span[:],
		}

		mutations := [?]struct {
			name:    string,
			options: Options,
			data:    Content,
		} {
			{"palette color", with_palette(options, &palette_color), populated},
			{"palette token", with_palette(options, &palette_token), populated},
			{"format opacity", with_formats(options, formats_opacity[:]), populated},
			{"format gutter marker", with_formats(options, formats_marker[:]), populated},
			{"mark opacity", with_marks(options, marks_opacity[:]), populated},
			{"mark underline", with_marks(options, marks_underline[:]), populated},
			{"block space", options, with_blocks(populated, blocks_space[:])},
			{"block background", options, with_blocks(populated, blocks_background[:])},
			{"element metrics", options, with_elements(populated, elements[:])},
			{"bad last segment", options, last_data},
		}
		for mutation in mutations {
			for cached in 0 ..< 2 {
				err: Error
				if cached == 1 {
					err = build_cached(&rig.cached_plan, &rig.cached, mutation.data, mutation.options)
				} else {
					err = build(&rig.cached_plan, &rig.cached, mutation.data, mutation.options)
				}
				testing.expectf(tt, err == .Invalid_Data, "%s: got %v", mutation.name, err)
			}
		}
	}
	testing.expect_value(tt, workspace_cache_stats(&rig.cached), before_stats)
	testing.expect_value(tt, len(view(&rig.cached_plan).rows), before_rows)
	testing.expect_value(tt, rig.cached.seg.probe, probe_before)
	testing.expect_value(tt, rig.scratch.calls, calls_before)
	testing.expect_value(tt, rig.store.calls, store_before)
	testing.expect_value(tt, cf_ledger_snapshot(), ledger_before)
}

// ---------------------------------------------------------------------------
// Effective sizes and ranges against the uncached oracle

@(test)
finite_extreme_sizes_and_nonpositive_line_heights_match_the_oracle :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	text := "tiny text then huge text and a normal tail that wraps around"
	for size in ([?]f32{0.1, 800, 16}) {
		spans := [2]r.Rich_Span {
			{from = 0, to = 4, font_size = {true, size}},
			{from = 10, to = 14, font_size = {true, size}},
		}
		data := Content {
			text  = text,
			spans = spans[:],
		}
		for _ in 0 ..< 2 { // cold, then warm
			testing.expect(tt, parity(tt, &rig, data, test_options(240), "span size"), "span size")
		}
		options := test_options(240)
		options.font.size = size
		testing.expect(tt, parity(tt, &rig, Content{text = text}, options, "base size"))
	}
	for line_height in ([?]f32{0, -5, 0.5, 20}) {
		options := with_font(test_options(240), 16, 400, line_height, 0)
		testing.expect(tt, parity(tt, &rig, Content{text = text}, options, "line height"))
		testing.expect(tt, parity(tt, &rig, Content{text = text}, options, "line height warm"))
	}
}

@(test)
reversed_empty_and_mid_scalar_ranges_match_the_oracle :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	// Bytes: é = 0..2, '-' = 2, ñ = 3..5, ' ' = 5, 日 = 6..9, 本 = 9..12.
	text := "é-ñ 日本語 😀 abc"
	ranges := [?]R{{6, 2}, {3, 3}, {1, 5}, {7, 8}, {0, 1000}, {1000, 1001}, {0, 0}}
	for range in ranges {
		spans := [1]r.Rich_Span{{from = range.from, to = range.to, bold = {true, true}, font_size = {true, 20}}}
		marks := [1]dec.Mark{{from = range.from, to = range.to, style = dec.Mark_Style{background = dec.Rgba{1, 0, 0, 1}}}}
		tokens := [1]h.Line_Token{{from = range.from, to = range.to, tag = "keyword"}}
		line_tokens := [1][]h.Line_Token{tokens[:]}
		options := test_options(240)
		options.marks = marks[:]
		options.tokens = line_tokens[:]
		for _ in 0 ..< 2 { // cold, then warm
			data := Content {
				text      = text,
				spans     = spans[:],
				marked    = Opt_Range{true, range},
				selection = {anchor = range.from, head = range.to},
			}
			testing.expect(tt, parity(tt, &rig, data, options, "ranges"), "ranges")
		}
	}
}

// ---------------------------------------------------------------------------
// Changes that must not reshape

@(test)
moving_marks_and_shifted_origins_do_not_reshape :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	text := "alpha beta gamma delta epsilon zeta eta theta"
	options := test_options(400)
	// Mark endpoints split style runs, so run lengths are part of the shape
	// identity and moving an endpoint legitimately reshapes. Backgrounds are
	// recomputed every build and are not in the key: recolouring marks that
	// keep their ranges must not reshape.
	ranges := [?]R{{0, 5}, {6, 10}, {11, 16}, {20, 30}}
	marks: [4]dec.Mark
	for range, i in ranges {
		marks[i] = dec.Mark{from = range.from, to = range.to}
	}
	marked_options := options
	marked_options.marks = marks[:]
	for i in 0 ..< len(marks) {
		marks[i].style.background = dec.Rgba{0, 0.5, 1, 0.5}
	}
	testing.expect(tt, frame(tt, &rig, Content{text = text}, marked_options, "cold marks"))
	mark_creates := rig.cached.seg.probe.typesetter_create
	for step in 1 ..= 4 {
		for i in 0 ..< len(marks) {
			marks[i].style.background = dec.Rgba{f32(step) * 0.2, f32(i) * 0.2, 0.5, 0.5}
		}
		testing.expect(tt, frame(tt, &rig, Content{text = text}, marked_options, "recoloured mark"))
	}
	testing.expect_value(tt, rig.cached.seg.probe.typesetter_create, mark_creates)

	// Move one background between existing style boundaries. The visible
	// rectangles change but the exact sequence of run lengths stays fixed.
	spans: [4]r.Rich_Span
	for range, i in ranges {
		spans[i] = r.Rich_Span{from = range.from, to = range.to, bold = {true, true}}
	}
	styled := Content{text = text, spans = spans[:]}
	testing.expect(tt, frame(tt, &rig, styled, options, "fixed style boundaries"))
	split_creates := rig.cached.seg.probe.typesetter_create
	for range in ranges {
		moving := [1]dec.Mark{{from = range.from, to = range.to, style = dec.Mark_Style{background = dec.Rgba{0, 0.5, 1, 0.5}}}}
		testing.expect(tt, frame(tt, &rig, styled, with_marks(options, moving[:]), "moving background"))
		testing.expect_value(tt, rig.cached.seg.probe.typesetter_create, split_creates)
	}

	// Without marks (absolute ranges would split the shifted text differently).
	testing.expect(tt, frame(tt, &rig, Content{text = text}, options, "cold"))
	creates := rig.cached.seg.probe.typesetter_create

	// A line is prepended: the cached line keeps its text but its absolute
	// origin moves. Only the new line is shaped.
	shifted, _ := strings.concatenate({"prefix line\n", text})
	defer delete(shifted)
	testing.expect(tt, frame(tt, &rig, Content{text = shifted}, options, "shifted origin"))
	testing.expect_value(tt, rig.cached.seg.probe.typesetter_create, creates + 1)
	testing.expect(tt, frame(tt, &rig, Content{text = text}, options, "origin restored"))
	testing.expect_value(tt, rig.cached.seg.probe.typesetter_create, creates + 1)
}

// ---------------------------------------------------------------------------
// Caller storage

@(test)
caller_owned_family_runs_and_fragments_may_be_freed_after_publication :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	text := "bold words and sized words in one line of text"

	make_family :: proc() -> []u8 {
		name := make([]u8, 5)
		copy(name, "Menlo")
		return name
	}
	make_spans :: proc() -> []r.Rich_Span {
		spans := make([]r.Rich_Span, 2)
		spans[0] = r.Rich_Span {
			from = 0,
			to   = 4,
			bold = {true, true},
		}
		spans[1] = r.Rich_Span {
			from      = 11,
			to        = 16,
			font_size = {true, 22},
		}
		return spans
	}

	family := make_family()
	spans := make_spans()
	options := test_options(300)
	options.font.family.kind = .Named
	options.font.family.name = string(family)
	testing.expect(tt, frame(tt, &rig, Content{text = text, spans = spans}, options, "cold"))

	// Overwrite then free everything the cold frame was given.
	for index in 0 ..< len(family) {
		family[index] = 'Z'
	}
	spans[0], spans[1] = {}, {}
	delete(family)
	delete(spans)

	family = make_family()
	spans = make_spans()
	defer delete(family)
	defer delete(spans)
	options.font.family.name = string(family)
	creates := rig.cached.seg.probe.typesetter_create
	testing.expect(tt, frame(tt, &rig, Content{text = text, spans = spans}, options, "equal values, new allocations"))
	testing.expect_value(tt, rig.cached.seg.probe.typesetter_create, creates)
	testing.expect(tt, workspace_cache_stats(&rig.cached).shape_hits >= 1)
}

// The total-fit heuristic can choose different candidates across CoreText
// versions. Pin the proposed breaks here so the reject path always executes.
@(test)
total_fit_rejects_interior_grapheme_offsets :: proc(t: ^testing.T) {
	// "a " followed by U+0301 and "b". Byte 2 is a scalar boundary
	// inside the space's grapheme. Byte 3 is inside the combining scalar.
	ns: Native_Segment
	ns.lattice_bytes = make([dynamic]uint, 4)
	copy(ns.lattice_bytes[:], []uint{0, 1, 4, 5})
	defer delete(ns.lattice_bytes)
	for split in uint(1) ..= 4 {
		rows := [2]Total_Fit_Row{{bytes = {0, split}}, {bytes = {split, 5}}}
		ok := fit_rows_on_lattice(&ns, rows[:], 5)
		testing.expectf(t, ok == (split == 1 || split == 4), "total-fit boundary %d accepted=%v", split, ok)
	}
}
