#+build darwin
#+test
package metalview

// Core acceptance tests for the engine-backed styles migration (style_docs/design.md):
// revision headroom, stage identity, the one-advance phase bound, palette overrides,
// viewport decoration precedence, store-only freshness and allocation rollback. The
// fixtures share the real Metal harness (no native window); GPU readback of decorations
// is documented as not implemented in style_docs/tests.md.

import "core:mem"
import "core:testing"
import "../decor"
import "../document"
import "../editor"
import hl "../highlight"
import text "../../vendor/gekko/text"

// ---- pure precedence against an independent per-byte oracle ------------------------------

@(test)
test_styles_resolve_precedence_matches_byte_oracle :: proc(t: ^testing.T) {
	src := "abcdef"
	m: Display_Map
	if !testing.expect_value(t, display_map_init(&m, src, false), Display_Error.None) {return}
	defer display_map_destroy(&m)

	base := [4]f32{0, 0, 0, 1}
	red := [4]f32{1, 0, 0, 1}
	blue := [4]f32{0, 0, 1, 1}
	green := [4]f32{0, 1, 0, 1}
	kw, _ := palette_color(hl.TAG_KEYWORD)
	toks := []hl.Line_Token{{0, 3, hl.TAG_KEYWORD}}

	out := make([dynamic]text.Color_Run, context.temp_allocator)
	bounds := make([dynamic]int, context.temp_allocator)
	for has_line in 0 ..< 2 {
		for a1 in 0 ..< 6 {
			for b1 in a1 + 1 ..= 6 {
				for a2 in 0 ..< 6 {
					for b2 in a2 + 1 ..= 6 {
						marks := []Win_Mark {
							{from = uint(a1), to = uint(b1), color = red, opacity = f32(0.5)},
							{from = uint(a2), to = uint(b2), opacity = f32(0.5)},
						}
						// a later explicit color replaces earlier attenuation
						if a1 == a2 {
							marks[1].color = blue
						}
						line: Maybe(Win_Format)
						if has_line == 1 {
							line = Win_Format{line = 0, color = green}
						}
						rerr := syntax_resolve_runs(&m, src, toks, nil, base, marks, line, &bounds, &out)
						if !testing.expect_value(t, rerr, Run_Error.None) {return}
						testing.expect(t, syntax_runs_valid(out[:], len(src)))
						got := runs_coverage(out[:], len(src))
						for b in 0 ..< len(src) {
							ink := base
							if b < 3 {
								ink = kw
							}
							if has_line == 1 {
								ink = green
							}
							for mk in marks {
								if int(mk.from) <= b && b < int(mk.to) {
									if c, ok := mk.color.?; ok {
										ink = c
									}
									if o, ok := mk.opacity.?; ok {
										ink[3] = ink[3] * o
									}
								}
							}
							want := ink
							if ink == base {
								want = {}
							}
							if got[b] != want {
								testing.expectf(t, false, "byte %d of marks (%d,%d) (%d,%d) line %d: got %v want %v", b, a1, b1, a2, b2, has_line, got[b], want)
								return
							}
						}
					}
				}
			}
		}
	}
}

@(test)
test_styles_resolve_interior_marks_floor_and_rejects_bad_tokens :: proc(t: ^testing.T) {
	// "a界b": an interior mark byte floors to the scalar's display start; the collapsed
	// interval is dropped rather than slicing inside the scalar.
	src := "a界b"
	m: Display_Map
	if !testing.expect_value(t, display_map_init(&m, src, false), Display_Error.None) {return}
	defer display_map_destroy(&m)
	out := make([dynamic]text.Color_Run, context.temp_allocator)
	bounds := make([dynamic]int, context.temp_allocator)
	red := [4]f32{1, 0, 0, 1}
	marks := []Win_Mark{{from = 2, to = 3, color = red}} // both endpoints interior
	testing.expect_value(t, syntax_resolve_runs(&m, src, nil, nil, {0, 0, 0, 1}, marks, nil, &bounds, &out), Run_Error.None)
	testing.expect_value(t, len(out), 0)
	// a token with an interior endpoint is rejected even with marks present
	bad := []hl.Line_Token{{2, 3, hl.TAG_KEYWORD}}
	testing.expect_value(t, syntax_resolve_runs(&m, src, bad, nil, {0, 0, 0, 1}, marks, nil, &bounds, &out), Run_Error.Bad_Token)
	testing.expect_value(t, len(out), 0)
}

// ---- revision headroom ---------------------------------------------------------------------

@(test)
test_styles_path_load_and_bind_headroom :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "fn a() {}\n") {return}
	defer harness_destroy(&h)
	testing.expect_value(t, syntax_bind(&h.view, "a.rs"), Error.None)
	before_text := editor.engine_text(&h.eng)

	// M - 2: a path load consumes two increments and ends at M
	h.eng.revision = max(u64) - 2
	res, err := load_path(&h.view, "{}\n", "a.json")
	testing.expect_value(t, err, Error.None)
	testing.expect(t, res.revision_changed)
	testing.expect_value(t, h.eng.revision, max(u64))
	testing.expect_value(t, editor.engine_language(&h.eng), hl.Language_Id.Json)

	// M: both fail and nothing changes
	loaded := editor.engine_text(&h.eng)
	_, err = load_path(&h.view, "x", "a.rs")
	testing.expect_value(t, err, Error.Engine)
	testing.expect_value(t, h.view.last_engine, editor.Error.Overflow)
	testing.expect_value(t, syntax_bind(&h.view, "a.rs"), Error.Engine)
	testing.expect_value(t, editor.engine_language(&h.eng), hl.Language_Id.Json)
	testing.expect_value(t, editor.engine_text(&h.eng), loaded)
	testing.expect_value(t, h.eng.revision, max(u64))

	// M - 1: the path load fails unchanged, a direct bind still succeeds
	h.eng.revision = max(u64) - 1
	gen := h.view.syntax.binding_gen
	_, err = load_path(&h.view, "other", "a.rs")
	testing.expect_value(t, err, Error.Engine)
	testing.expect_value(t, h.eng.revision, max(u64) - 1)
	testing.expect_value(t, editor.engine_language(&h.eng), hl.Language_Id.Json)
	testing.expect_value(t, editor.engine_text(&h.eng), loaded)
	testing.expect_value(t, h.view.syntax.binding_gen, gen)
	testing.expect_value(t, syntax_bind(&h.view, "a.rs"), Error.None)
	testing.expect_value(t, h.eng.revision, max(u64))
	testing.expect_value(t, editor.engine_language(&h.eng), hl.Language_Id.Rust)
	_ = before_text
}

@(test)
test_styles_stale_or_reused_stage_changes_nothing :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "fn a() {}\n") {return}
	defer harness_destroy(&h)
	st, err := syntax_stage(&h.view, "a.json")
	testing.expect_value(t, err, Error.None)
	rev := h.eng.revision
	testing.expect_value(t, editor.engine_language(&h.eng), hl.Language_Id.PlainText) // staging is invisible

	// an engine change between stage and install makes the stage stale
	ok, eerr := editor.engine_insert_text(&h.eng, "x")
	testing.expect(t, ok && eerr == .None)
	rev2 := h.eng.revision
	syntax_install(&h.view, &st)
	testing.expect_value(t, h.eng.revision, rev2)
	testing.expect_value(t, editor.engine_language(&h.eng), hl.Language_Id.PlainText)
	testing.expect(t, rev2 > rev)

	// a fresh stage installs exactly once; reusing it is a no-op
	st2, err2 := syntax_stage(&h.view, "a.json")
	testing.expect_value(t, err2, Error.None)
	cp := st2
	syntax_install(&h.view, &st2)
	testing.expect_value(t, h.eng.revision, rev2 + 1)
	testing.expect_value(t, editor.engine_language(&h.eng), hl.Language_Id.Json)
	syntax_install(&h.view, &cp)
	testing.expect_value(t, h.eng.revision, rev2 + 1)
}

// ---- phase bound ----------------------------------------------------------------------------

@(test)
test_styles_phases_walk_catching_up_requery_exact :: proc(t: ^testing.T) {
	h: Harness
	prefix := rust_rows(4000)
	src := strings_concat3(prefix, "/*\n", rust_rows(2999))
	if !harness_init(t, &h, src) {return}
	defer harness_destroy(&h)
	testing.expect_value(t, syntax_bind(&h.view, "big.rs"), Error.None)
	editor.engine_scroll_to(&h.eng, f32(6500) * 20)
	p := params_for(240, 100, 1)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect_value(t, h.view.syntax.phase, Syntax_Phase.Catching_Up)
	testing.expect(t, h.view.syntax.refine)

	saw_requery := false
	st := &h.view.syntax.stats
	for n in 0 ..< 12 {
		if !refinement_pending(&h.view) {break}
		before := st.requests + st.catchups
		// a focus-only hold spends nothing and keeps the phase and colors
		if n == 1 {
			ph := h.view.syntax.phase
			syntax_hold_progress(&h.view)
			testing.expect_value(t, prepare(&h.view, p), Error.None)
			testing.expect_value(t, st.requests + st.catchups, before)
			testing.expect_value(t, h.view.syntax.phase, ph)
		}
		testing.expect_value(t, prepare(&h.view, p), Error.None)
		testing.expect(t, st.requests + st.catchups - before <= 1)
		if h.view.syntax.phase == .Requery {
			saw_requery = true
			testing.expect(t, h.view.syntax.refine, "refinement stays scheduled through requery")
			testing.expect(t, needs_redraw(&h.view, p))
		}
	}
	testing.expect(t, saw_requery)
	testing.expect_value(t, h.view.syntax.phase, Syntax_Phase.Exact)
	testing.expect(t, !refinement_pending(&h.view))

	// an exact frame retries with zero work
	reqs, cu := st.requests, st.catchups
	testing.expect_value(t, prepare(&h.view, params_for(240, 100, 2)), Error.None)
	testing.expect_value(t, st.requests, reqs)
	testing.expect_value(t, st.catchups, cu)
}

@(private = "file")
strings_concat3 :: proc(a, b, c: string) -> string {
	buf := make([]u8, len(a) + len(b) + len(c), context.temp_allocator)
	copy(buf, a)
	copy(buf[len(a):], b)
	copy(buf[len(a) + len(b):], c)
	return string(buf)
}

// ---- palette ----------------------------------------------------------------------------------

@(test)
test_styles_engine_palette_overrides_and_removed_tags :: proc(t: ^testing.T) {
	pal: decor.Palette
	if !testing.expect_value(t, decor.palette_init_default(&pal), decor.Error.None) {return}
	defer decor.palette_destroy(&pal)
	red := [4]f32{1, 0, 0, 1}
	testing.expect_value(t, decor.palette_set_token(&pal, hl.TAG_KEYWORD, red), decor.Error.None)
	testing.expect(t, decor.palette_remove_token(&pal, hl.TAG_NUMBER))
	cfg := editor.config_default()
	cfg.palette = &pal

	h: Harness
	if !harness_init(t, &h, "fn a() { 12 }\n", {}, context.allocator, cfg) {return}
	defer harness_destroy(&h)
	testing.expect_value(t, syntax_bind(&h.view, "a.rs"), Error.None)
	testing.expect_value(t, prepare(&h.view, params_for(240, 100, 1)), Error.None)
	runs := row_entry(&h.view, 0).raster.runs
	has_red, has_number := false, false
	nm, _ := palette_color(hl.TAG_NUMBER)
	for r in runs {
		if r.rgba == red {has_red = true}
		if r.rgba == nm {has_number = true}
	}
	testing.expect(t, has_red, "configured keyword override is used")
	testing.expect(t, !has_number, "a removed tag contributes no ink override")
}

// ---- decorations ---------------------------------------------------------------------------------

@(private = "file")
has_color :: proc(runs: []text.Color_Run, c: [4]f32) -> bool {
	for r in runs {
		if r.rgba == c {return true}
	}
	return false
}

@(test)
test_styles_marks_color_plaintext_and_store_only_changes :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "hello world\nsecond\n") {return}
	defer harness_destroy(&h)
	p := params_for(240, 100, 1)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect_value(t, len(row_entry(&h.view, 0).raster.runs), 0)
	testing.expect_value(t, h.view.syntax.stats.index_builds, 0) // empty store: no index

	green := [4]f32{0, 1, 0, 1}
	marks := []decor.Mark{{from = 0, to = 5, style = decor.Mark_Style{color = green}}}
	testing.expect_value(t, editor.engine_set_marks(&h.eng, "owner", marks), editor.Error.None)
	// a store-only change leaves the revision alone but must defeat every freshness check
	testing.expect(t, !geometry_fresh(&h.view, p))
	testing.expect(t, needs_redraw(&h.view, p))
	rev, shaped := h.eng.revision, h.view.stats.shaped
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect_value(t, h.eng.revision, rev)
	testing.expect_value(t, h.view.stats.shaped, shaped) // decoration-only change reuses shaped rows
	runs := row_entry(&h.view, 0).raster.runs
	if testing.expect_value(t, len(runs), 1) {
		testing.expect_value(t, runs[0], text.Color_Run{0, 5, green})
	}
	testing.expect_value(t, len(row_entry(&h.view, 1).raster.runs), 0)
	testing.expect_value(t, h.view.syntax.stats.index_builds, 1)

	// an unchanged store reuses the committed colors and the index
	reused := h.view.syntax.stats.reused_frames
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect_value(t, h.view.syntax.stats.reused_frames, reused + 1)
	testing.expect_value(t, h.view.syntax.stats.index_builds, 1)

	// clearing the owner removes the ink again
	testing.expect_value(t, editor.engine_clear_marks(&h.eng, "owner"), editor.Error.None)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect_value(t, len(row_entry(&h.view, 0).raster.runs), 0)
}

@(test)
test_styles_line_format_color_and_opacity_apply_last :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "one\ntwo\nthree\n") {return}
	defer harness_destroy(&h)
	teal := [4]f32{0, 0.5, 0.5, 1}
	fmts := []decor.Line_Format {
		{pos = 4, style = decor.Line_Format_Style{color = teal, opacity = f32(0.5)}}, // row 1
		{pos = 4, style = decor.Line_Format_Style{color = [4]f32{1, 0, 0, 1}}}, // later duplicate never fills gaps
	}
	testing.expect_value(t, editor.engine_set_line_formats(&h.eng, "fmt", fmts), editor.Error.None)
	testing.expect_value(t, prepare(&h.view, params_for(240, 100, 1)), Error.None)
	testing.expect_value(t, len(row_entry(&h.view, 0).raster.runs), 0)
	runs := row_entry(&h.view, 1).raster.runs
	if testing.expect_value(t, len(runs), 1) {
		testing.expect_value(t, runs[0].rgba, [4]f32{0, 0.5, 0.5, 0.5})
	}
	testing.expect_value(t, len(row_entry(&h.view, 2).raster.runs), 0)
}

@(test)
test_styles_composition_change_marks_geometry_stale :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "abc\n") {return}
	defer harness_destroy(&h)
	p := params_for(240, 100, 1)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect(t, geometry_fresh(&h.view, p))
	editor.engine_set_composition(&h.eng, document.Range{from = 0, to = 2}, true)
	testing.expect(t, !geometry_fresh(&h.view, p), "composition movement without a text edit repaints")
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect(t, geometry_fresh(&h.view, p))
	editor.engine_set_composition(&h.eng, {}, false)
	testing.expect(t, !geometry_fresh(&h.view, p), "clearing composition repaints")
}

@(test)
test_styles_external_language_change_is_observed :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "{\"a\": 1}\n") {return}
	defer harness_destroy(&h)
	p := params_for(240, 100, 1)
	testing.expect_value(t, syntax_bind(&h.view, "a.rs"), Error.None)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect_value(t, editor.engine_set_language(&h.eng, .Json), editor.Error.None)
	testing.expect_value(t, syntax_language(&h.view), hl.Language_Id.Json)
	testing.expect(t, needs_redraw(&h.view, p))
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	kn, _ := palette_color(hl.TAG_JSON_KEY)
	testing.expect(t, has_color(row_entry(&h.view, 0).raster.runs, kn), "JSON key ink after an engine-side change")
	// back to plaintext through the engine: ink disappears without a view call
	testing.expect_value(t, editor.engine_set_language(&h.eng, .PlainText), editor.Error.None)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect_value(t, len(row_entry(&h.view, 0).raster.runs), 0)
	testing.expect(t, !refinement_pending(&h.view))
}

// ---- allocation rollback --------------------------------------------------------------------------

@(test)
test_styles_decoration_allocation_failures_keep_the_old_frame :: proc(t: ^testing.T) {
	failed_prepares := 0
	for n in 0 ..< 80 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		f := Failing {
			inner     = mem.tracking_allocator(&track),
			countdown = -1,
		}
		h: Harness
		if !harness_init(t, &h, "let a = 1;\nlet b = 2;\n", {}, failing_allocator(&f)) {
			mem.tracking_allocator_destroy(&track)
			return
		}
		_ = syntax_bind(&h.view, "m.rs")
		p := params_for(240, 100, 1)
		if !testing.expect_value(t, prepare(&h.view, p), Error.None) {
			harness_destroy(&h)
			mem.tracking_allocator_destroy(&track)
			return
		}
		before := len(row_entry(&h.view, 0).raster.runs)
		red := [4]f32{1, 0, 0, 1}
		marks := []decor.Mark{{from = 0, to = 3, style = decor.Mark_Style{color = red}}}
		_ = editor.engine_set_marks(&h.eng, "o", marks)
		f.countdown = n
		err := prepare(&h.view, p)
		f.countdown = -1
		if err != .None {
			failed_prepares += 1
			testing.expect_value(t, len(row_entry(&h.view, 0).raster.runs), before)
			testing.expect(t, usage_fits(h.view.usage, h.view.limits))
			testing.expect_value(t, prepare(&h.view, p), Error.None) // retry succeeds
		}
		testing.expect(t, has_color(row_entry(&h.view, 0).raster.runs, red))
		harness_destroy(&h)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	testing.expect(t, failed_prepares > 0, "the sweep injected at least one failing prepare")
}
