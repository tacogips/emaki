#+build darwin
#+test
package metalview

// Tests for incremental syntax color (syntax-docs/design.md). The mapping tests are
// pure and compare against an independent byte-wise oracle. The view tests use the
// shared Metal harness (no native window). The readback test needs a GPU.
//
// These depend on text.Color_Run and text.rasterize_styled from the concurrently
// implemented Gekko styled-text API ("$(raven home --create)/styled-contract/design.md").

import "core:math"
import "core:mem"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import "../decor"
import "../document"
import "../editor"
import hl "../highlight"
import text "../../vendor/gekko/text"

// ---- independent oracle ------------------------------------------------------------------

// Display offset of every source byte boundary, or -1 for interior bytes. Written
// without display.odin: explicit hard-break set, byte-wise accumulation.
oracle_boundaries :: proc(src: string, has_lf: bool) -> []int {
	off := make([]int, len(src) + 1, context.temp_allocator)
	for i in 0 ..< len(off) {
		off[i] = -1
	}
	off[0] = 0
	d, col, i := 0, 0, 0
	for i < len(src) {
		r, w := utf8.decode_rune_in_string(src[i:])
		hard := r == '\n' || r == '\r' || r == 0x0B || r == 0x0C || r == 0x85 || r == 0x2028 || r == 0x2029
		switch {
		case r == '\t':
			n := 4 - col % 4
			d += n
			col += n
		case hard && r == '\r' && has_lf && i + w == len(src):
		// omitted
		case hard:
			d += 3
			col += 1
		case:
			d += w
			col += 1
		}
		i += w
		off[i] = d
	}
	return off
}

// Per-display-byte color from tokens, oracle style (later token wins is irrelevant: disjoint).
oracle_coverage :: proc(off: []int, dlen: int, toks: []hl.Line_Token) -> [][4]f32 {
	cov := make([][4]f32, dlen, context.temp_allocator)
	for tk in toks {
		c, ok := palette_color(tk.tag)
		if !ok {
			continue
		}
		for b in off[tk.from] ..< off[tk.to] {
			cov[b] = c
		}
	}
	return cov
}

runs_coverage :: proc(runs: []text.Color_Run, dlen: int) -> [][4]f32 {
	cov := make([][4]f32, dlen, context.temp_allocator)
	for r in runs {
		for b in r.from ..< r.to {
			cov[b] = r.rgba
		}
	}
	return cov
}

// ---- palette ----------------------------------------------------------------------------

@(test)
test_syntax_palette_is_total_and_opaque :: proc(t: ^testing.T) {
	tags := []string {
		hl.TAG_COMMENT, hl.TAG_STRING, hl.TAG_NUMBER, hl.TAG_KEYWORD, hl.TAG_TYPE, hl.TAG_FUNCTION,
		hl.TAG_VARIABLE, hl.TAG_META, hl.TAG_PUNCTUATION, hl.TAG_OPERATOR, hl.TAG_HEADING,
		hl.TAG_JSON_PUNCT, hl.TAG_JSON_KEY, hl.TAG_JSON_STRING, hl.TAG_JSON_BOOL, hl.TAG_JSON_NULL,
		hl.TAG_JSON_NUMBER, hl.TAG_JSON_INVALID,
	}
	for tag in tags {
		c, ok := palette_color(tag)
		testing.expectf(t, ok, "tag %s has a color", tag)
		testing.expect_value(t, c[3], f32(1))
	}
	_, ok := palette_color("no-such-tag")
	testing.expect(t, !ok)
	kw, _ := palette_color(hl.TAG_KEYWORD)
	// The Metal table is retired: the defaults are the engine palette's.
	testing.expect_value(t, kw, [4]f32{f32(129) / 255, f32(161) / 255, f32(193) / 255, 1})
	bad, _ := palette_color(hl.TAG_JSON_INVALID)
	testing.expect_value(t, bad, [4]f32{f32(191) / 255, f32(97) / 255, f32(106) / 255, 1})
}

// ---- mapping ----------------------------------------------------------------------------

@(test)
test_syntax_map_design_example :: proc(t: ^testing.T) {
	// a<TAB>界<CR> followed by LF: pairs (0,0) (1,1) (2,4) (5,7) (6,7)
	src := "a\t界\r"
	m: Display_Map
	testing.expect_value(t, display_map_init(&m, src, true), Display_Error.None)
	defer display_map_destroy(&m)
	toks := []hl.Line_Token {
		{1, 2, hl.TAG_KEYWORD}, // the tab: three spaces
		{2, 5, hl.TAG_STRING}, // the CJK scalar
		{5, 6, hl.TAG_COMMENT}, // the omitted CR: no ink
	}
	out := make([dynamic]text.Color_Run, context.temp_allocator)
	base := [4]f32{0, 0, 0, 1}
	testing.expect_value(t, syntax_map_tokens(&m, src, toks, base, &out), Run_Error.None)
	kw, _ := palette_color(hl.TAG_KEYWORD)
	st, _ := palette_color(hl.TAG_STRING)
	if testing.expect_value(t, len(out), 2) {
		testing.expect_value(t, out[0], text.Color_Run{1, 4, kw})
		testing.expect_value(t, out[1], text.Color_Run{4, 7, st})
	}
	testing.expect(t, syntax_runs_valid(out[:], 7))
}

@(test)
test_syntax_map_drops_empty_default_and_merges :: proc(t: ^testing.T) {
	src := "ab cd"
	m: Display_Map
	testing.expect_value(t, display_map_init(&m, src, false), Display_Error.None)
	defer display_map_destroy(&m)
	out := make([dynamic]text.Color_Run, context.temp_allocator)
	kw, _ := palette_color(hl.TAG_KEYWORD)
	// fenced empty token, unknown tag, touching same-color tokens, a base-colored token
	toks := []hl.Line_Token {
		{0, 0, hl.TAG_META},
		{0, 1, "unknown"},
		{1, 2, hl.TAG_KEYWORD},
		{2, 3, hl.TAG_KEYWORD},
		{3, 4, hl.TAG_TYPE},
	}
	testing.expect_value(t, syntax_map_tokens(&m, src, toks, {0, 0, 0, 1}, &out), Run_Error.None)
	testing.expect_value(t, len(out), 2)
	testing.expect_value(t, out[0], text.Color_Run{1, 3, kw})
	// a token whose color equals the base ink leaves a gap
	out2 := make([dynamic]text.Color_Run, context.temp_allocator)
	testing.expect_value(t, syntax_map_tokens(&m, src, toks[2:3], kw, &out2), Run_Error.None)
	testing.expect_value(t, len(out2), 0)
}

@(test)
test_syntax_map_rejects_malformed_tokens :: proc(t: ^testing.T) {
	src := "a界b"
	m: Display_Map
	testing.expect_value(t, display_map_init(&m, src, false), Display_Error.None)
	defer display_map_destroy(&m)
	out := make([dynamic]text.Color_Run, context.temp_allocator)
	bad := [][]hl.Line_Token {
		{{2, 3, hl.TAG_KEYWORD}}, // interior byte
		{{1, 3, hl.TAG_KEYWORD}}, // interior end
		{{3, 1, hl.TAG_KEYWORD}}, // reversed
		{{0, 9, hl.TAG_KEYWORD}}, // past the end
		{{0, 2, "unknown"}}, // malformed even with an unknown tag
		{{1, 4, hl.TAG_KEYWORD}, {3, 5, hl.TAG_KEYWORD}}, // overlap
		{{4, 5, hl.TAG_KEYWORD}, {0, 1, hl.TAG_KEYWORD}}, // unordered
	}
	for toks, i in bad {
		testing.expectf(t, syntax_map_tokens(&m, src, toks, {0, 0, 0, 1}, &out) == .Bad_Token, "case %d rejected", i)
		testing.expect_value(t, len(out), 0)
	}
}

expect_map_matches :: proc(
	t: ^testing.T,
	dm: ^Display_Map,
	src: string,
	offs: []int,
	total: int,
	toks: []hl.Line_Token,
	runs_out: ^[dynamic]text.Color_Run,
) {
	if !testing.expect_value(t, syntax_map_tokens(dm, src, toks, {0, 0, 0, 1}, runs_out), Run_Error.None) {return}
	testing.expectf(t, syntax_runs_valid(runs_out[:], total), "runs valid for %q %v", src, toks)
	want := oracle_coverage(offs, total, toks)
	got := runs_coverage(runs_out[:], total)
	same := true
	for i in 0 ..< total {
		if want[i] != got[i] {
			same = false
		}
	}
	testing.expectf(t, same, "coverage matches for %q %v", src, toks)
}

// Every pair and triple of boundaries on each fixture: runs expand to exactly the oracle's
// colored display bytes; runs are sorted, disjoint, nonempty and in bounds.
@(test)
test_syntax_map_matches_bytewise_oracle :: proc(t: ^testing.T) {
	Fixture :: struct {
		src:    string,
		has_lf: bool,
	}
	fixtures := []Fixture {
		{"", false}, {"", true}, {"abc", false}, {"a\tb\t\tc", false}, {"\t\t", true}, {"界x😀y", false},
		{"a\r", true}, {"a\r", false}, {"a\rb", true}, {"éx", false}, {"a\u000Bb c", false},
		{"שלום abc", false}, {"👨‍👩‍👧 ok", false}, {"\x00a\x00", false},
	}
	base := [4]f32{0, 0, 0, 1}
	for fx in fixtures {
		m: Display_Map
		if !testing.expect_value(t, display_map_init(&m, fx.src, fx.has_lf), Display_Error.None) {continue}
		off := oracle_boundaries(fx.src, fx.has_lf)
		dlen := off[len(fx.src)]
		testing.expect_value(t, dlen, len(m.pairs) > 0 ? m.pairs[len(m.pairs) - 1][1] : 0)
		bounds := make([dynamic]int, context.temp_allocator)
		for b in 0 ..= len(fx.src) {
			if off[b] >= 0 {
				append(&bounds, b)
			}
		}
		out := make([dynamic]text.Color_Run, context.temp_allocator)
		check := expect_map_matches
		for i in bounds {
			for j in bounds {
				if j < i {continue}
				single := []hl.Line_Token{{uint(i), uint(j), hl.TAG_KEYWORD}}
				check(t, &m, fx.src, off, dlen, single, &out)
				for k in bounds {
					if k < j {continue}
					pair := []hl.Line_Token{{uint(i), uint(j), hl.TAG_KEYWORD}, {uint(j), uint(k), hl.TAG_STRING}}
					check(t, &m, fx.src, off, dlen, pair, &out)
					gap := []hl.Line_Token{{uint(i), uint(j), hl.TAG_COMMENT}, {uint(k), uint(k), hl.TAG_META}}
					check(t, &m, fx.src, off, dlen, gap, &out)
				}
			}
		}
		_ = base
		display_map_destroy(&m)
	}
}

// ---- language binding -------------------------------------------------------------------

@(test)
test_syntax_bind_detects_language_by_path :: proc(t: ^testing.T) {
	Case :: struct {
		path: string,
		want: hl.Language_Id,
	}
	cases := []Case {
		{"src/Main.RS", .Rust}, {"a.jsonc", .Json}, {"README.md", .Markdown}, {"x.TSX", .TypeScript},
		{"notes.txt", .PlainText}, {"Makefile", .PlainText}, {"", .PlainText}, {"rs", .PlainText},
	}
	for c in cases {
		h: Harness
		if !harness_init(t, &h, "fn main() {}\n") {return}
		testing.expect_value(t, syntax_bind(&h.view, c.path), Error.None)
		testing.expectf(t, syntax_language(&h.view) == c.want, "%s selects %v", c.path, c.want)
		// Binding is dormant: the engine's lexer is created only on the first request.
		testing.expect(t, !h.eng.lexer.ready)
		testing.expect_value(t, editor.engine_language(&h.eng), c.want)
		testing.expect(t, !refinement_pending(&h.view))
		harness_destroy(&h)
	}
}

@(test)
test_syntax_plaintext_fast_path_does_no_syntax_work :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "let x = 1;\nfn f() {}\n") {return}
	defer harness_destroy(&h)
	testing.expect_value(t, syntax_bind(&h.view, ""), Error.None)
	p := params_for(240, 100, 1)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	s := h.view.syntax.stats
	testing.expect_value(t, s.requests, 0)
	testing.expect_value(t, s.mapped_rows, 0)
	testing.expect_value(t, h.view.stats.styled, 0)
	testing.expect(t, !h.view.syntax.refine)
	for r in resident_rows(&h.view).first ..< resident_rows(&h.view).to {
		e := row_entry(&h.view, r)
		testing.expect(t, len(e.raster.runs) == 0 && !e.raster.styled)
	}
}

@(test)
test_syntax_load_path_rebinds_and_failure_keeps_pairing :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "fn a() {}\n") {return}
	defer harness_destroy(&h)
	testing.expect_value(t, syntax_bind(&h.view, "a.rs"), Error.None)
	gen := h.view.syntax.binding_gen
	rev0 := h.eng.revision

	// identical bytes under another suffix
	res, err := load_path(&h.view, "fn a() {}\n", "a.json")
	testing.expect_value(t, err, Error.None)
	testing.expect(t, res.revision_changed)
	testing.expect_value(t, syntax_language(&h.view), hl.Language_Id.Json)
	testing.expect(t, h.view.syntax.binding_gen != gen)
	testing.expect_value(t, h.eng.revision, rev0 + 2) // document, then language
	testing.expect_value(t, editor.engine_language(&h.eng), hl.Language_Id.Json)

	// the same path again is a reload: reset, same language
	_, err = load_path(&h.view, "x", "a.json")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, syntax_language(&h.view), hl.Language_Id.Json)

	// a failed replacement preserves the previous language and document
	before := editor.engine_text(&h.eng)
	saved := h.eng.revision
	h.eng.revision = max(u64) // engine_set_doc refuses with Overflow
	_, err = load_path(&h.view, "other", "b.md")
	testing.expect_value(t, err, Error.Engine)
	testing.expect_value(t, syntax_language(&h.view), hl.Language_Id.Json)
	testing.expect_value(t, editor.engine_text(&h.eng), before)
	h.eng.revision = saved

	// switching to plaintext releases the lexer without scheduling anything
	_, err = load_path(&h.view, "plain", "notes.txt")
	testing.expect_value(t, err, Error.None)
	testing.expect(t, syntax_language(&h.view) == .PlainText && !h.eng.lexer.ready)
	testing.expect(t, !refinement_pending(&h.view))
}

// ---- synchronization --------------------------------------------------------------------

rust_rows :: proc(n: int, first: string = "") -> string {
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, first)
	for _ in 0 ..< n {
		strings.write_string(&sb, "let value = 1;\n")
	}
	return strings.to_string(sb)
}

@(test)
test_syntax_engine_owns_invalidation_one_request_per_pass :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, rust_rows(80)) {return}
	defer harness_destroy(&h)
	testing.expect_value(t, syntax_bind(&h.view, "m.rs"), Error.None)
	p := params_for(240, 100, 1)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	s := &h.view.syntax.stats
	testing.expect_value(t, s.requests, 1)
	testing.expect_value(t, s.catchups, 0)

	// one edit whose first prepare FAILS after the fetch (the measure hook fires during
	// the scene build): the view owns no invalidation, so the retry fetches once more
	// against the same revision and the engine alone decides what to recompute
	editor.engine_set_selection(&h.eng, document.selection_cursor(0))
	ok, eerr := editor.engine_insert_text(&h.eng, "// c\n")
	testing.expect(t, ok && eerr == .None)
	_, _ = select_all(&h.view)
	h.view.hooks.fail_measure_at = 1
	testing.expect_value(t, prepare(&h.view, p), Error.Callback)
	h.view.hooks.fail_measure_at = 0
	testing.expect_value(t, s.requests, 2)

	// the retried prepare at the same revision costs one request, never a catch-up too
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect_value(t, s.requests, 3)
	testing.expect_value(t, s.catchups, 0)

	// several revisions between draws, undo and redo: exactly one fetch per prepare
	for _ in 0 ..< 2 {
		_, _ = editor.engine_insert_text(&h.eng, "x")
	}
	reqs := s.requests
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect_value(t, s.requests, reqs + 1)
	_, _ = editor.engine_undo(&h.eng)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect_value(t, s.requests, reqs + 2)
	_, _ = editor.engine_redo(&h.eng)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect_value(t, s.requests, reqs + 3)
	testing.expect_value(t, s.catchups, 0)
}

// Every resident row's committed colors equal an uncached tokenization folded from row 0.
expect_rows_match_full :: proc(t: ^testing.T, hn: ^Harness) {
	doc := editor.engine_doc(&hn.eng)
	state := hl.start_state(.Rust)
	defer hl.state_destroy(&state)
	for r in 0 ..< document.document_line_count(doc) {
		src := document.document_line_text(doc, r)
		toks, next, err := hl.tokenize_line(.Rust, src, state)
		if !testing.expect_value(t, err, hl.Error.None) {return}
		e := row_entry(&hn.view, r)
		if e != nil {
			out := make([dynamic]text.Color_Run, context.temp_allocator)
			pal, perr := editor.engine_palette(&hn.eng)
			testing.expect_value(t, perr, editor.Error.None)
			testing.expect_value(t, syntax_map_tokens(&e.dmap, entry_source(e), toks[:], hn.view.style.text, &out, pal), Run_Error.None)
			testing.expectf(t, runs_equal(e.raster.runs, out[:]), "row %d colors equal the full tokenization", r)
		}
		hl.tokens_destroy(&toks)
		hl.state_destroy(&state)
		state = next
	}
}

@(test)
test_syntax_incremental_colors_match_full_tokenization :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "/* open\nlet a = 1;\nfn b() {}\n*/\nlet c = 2;\n") {return}
	defer harness_destroy(&h)
	testing.expect_value(t, syntax_bind(&h.view, "m.rs"), Error.None)
	p := params_for(240, 100, 1)
	testing.expect_value(t, prepare(&h.view, p), Error.None)

	check_all := expect_rows_match_full
	check_all(t, &h)

	// delete the comment closer: rows below turn into comments
	closer := strings.index(editor.engine_text(&h.eng), "*/")
	applied, aerr := editor.engine_apply_edit(&h.eng, document.Edit{uint(closer), uint(closer + 2), ""}, document.selection_cursor(uint(closer)), .Delete_Forward, true)
	testing.expect(t, applied && aerr == .None, "closer deleted")
	for _ in 0 ..< 4 {
		if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
	}
	check_all(t, &h)
	// and insert it back
	applied, aerr = editor.engine_apply_edit(&h.eng, document.Edit{uint(closer), uint(closer), "*/"}, document.selection_cursor(uint(closer)), .Input_Type, true)
	testing.expect(t, applied && aerr == .None, "closer restored")
	for _ in 0 ..< 4 {
		if !testing.expect_value(t, prepare(&h.view, p), Error.None) {return}
	}
	check_all(t, &h)
}

// ---- bounded progress -------------------------------------------------------------------

@(test)
test_syntax_refinement_converges_without_edit_or_reshape :: proc(t: ^testing.T) {
	h: Harness
	// A distant window starts with the state at the end of the first
	// 2000-row budget. Put the opener beyond that frontier so refinement
	// must change the actual pixels, even with identical text on every row.
	prefix := rust_rows(4000)
	source := strings.concatenate({prefix, "/*\n", rust_rows(2999)}, context.temp_allocator)
	if !harness_init(t, &h, source) {return}
	defer harness_destroy(&h)
	testing.expect_value(t, syntax_bind(&h.view, "big.rs"), Error.None)
	editor.engine_scroll_to(&h.eng, f32(6500) * 20)
	p := params_for(240, 100, 1)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect(t, refinement_pending(&h.view), "a distant row is approximate first")
	testing.expect(t, needs_redraw(&h.view, p), "refinement alone requests another draw")
	shaped := h.view.stats.shaped
	first := h.view.syntax.stats.requests
	first_runs := len(row_entry(&h.view, 6500).raster.runs)
	testing.expect(t, first_runs > 1, "the default state colors the row as code")

	// a focus-only second pass reuses the colors and does not advance
	syntax_hold_progress(&h.view)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect_value(t, h.view.syntax.stats.requests, first)
	testing.expect(t, refinement_pending(&h.view))

	// Catch-up passes advance the engine's bounded target, then one requery publishes
	// exact rows. Every scheduled pass spends at most one engine advance.
	n := 0
	for refinement_pending(&h.view) && n < 10 {
		st := &h.view.syntax.stats
		before := st.requests + st.catchups
		testing.expect_value(t, prepare(&h.view, p), Error.None)
		testing.expectf(t, st.requests + st.catchups - before <= 1, "pass %d spent at most one advance", n)
		n += 1
	}
	testing.expect(t, !refinement_pending(&h.view))
	testing.expectf(t, n <= 8, "converged after %d follow-ups", n)
	testing.expect(t, h.view.syntax.stats.catchups >= 1, "approximate rows are refined by catch-up")
	testing.expect_value(t, h.view.stats.shaped, shaped) // recolor only, no reshape
	row := row_entry(&h.view, 6500)
	cm, _ := palette_color(hl.TAG_COMMENT)
	if testing.expect_value(t, len(row.raster.runs), 1) {
		testing.expect_value(t, row.raster.runs[0].rgba, cm)
	}

	// exact windows request nothing more, even for a pure geometry change
	reqs := h.view.syntax.stats.requests
	p2 := params_for(240, 100, 2)
	testing.expect_value(t, prepare(&h.view, p2), Error.None)
	testing.expect_value(t, h.view.syntax.stats.requests, reqs)
	testing.expect(t, !refinement_pending(&h.view))
}

@(test)
test_syntax_suspension_clears_refinement :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, rust_rows(6999, "/*\n")) {return}
	defer harness_destroy(&h)
	testing.expect_value(t, syntax_bind(&h.view, "big.rs"), Error.None)
	editor.engine_scroll_to(&h.eng, f32(6500) * 20)
	p := params_for(240, 100, 1)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect(t, refinement_pending(&h.view))
	zero := Prepare_Params{}
	testing.expect_value(t, prepare(&h.view, zero), Error.Suspended)
	testing.expect(t, !refinement_pending(&h.view), "no scheduling while suspended")
	// resume: refinement is recomputed, never reused from the stale approximate runs
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	testing.expect(t, h.view.syntax.stats.requests >= 2)
}

// ---- accounting and ownership -----------------------------------------------------------

@(test)
test_syntax_runs_are_accounted_and_released :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	h: Harness
	if !harness_init(t, &h, rust_rows(40), {}, mem.tracking_allocator(&track)) {return}
	testing.expect_value(t, syntax_bind(&h.view, "m.rs"), Error.None)
	p := params_for(240, 100, 1)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	total_runs := 0
	for r in resident_rows(&h.view).first ..< resident_rows(&h.view).to {
		e := row_entry(&h.view, r)
		total_runs += len(e.raster.runs)
		u := entry_usage(e)
		testing.expect(t, u.display >= len(e.raster.runs) * size_of(text.Color_Run) + len(e.line.text))
		testing.expect(t, syntax_runs_valid(e.raster.runs, len(e.line.text)))
	}
	testing.expect(t, total_runs > 0, "Rust rows have colored tokens")
	testing.expect(t, usage_fits(h.view.usage, h.view.limits))
	// plaintext rebinding restages without styled keys and releases the lexer
	_, lerr := load_path(&h.view, "let value = 1;\n", "a.txt")
	testing.expect_value(t, lerr, Error.None)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	for r in resident_rows(&h.view).first ..< resident_rows(&h.view).to {
		testing.expect_value(t, len(row_entry(&h.view, r).raster.runs), 0)
	}
	harness_destroy(&h)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
test_syntax_allocation_failures_leave_the_previous_frame :: proc(t: ^testing.T) {
	injected, failed_prepares := 0, 0
	for n in 0 ..< 60 {
		f := Failing {
			inner     = context.allocator,
			countdown = -1,
		}
		h: Harness
		if !harness_init(t, &h, rust_rows(10), {}, failing_allocator(&f)) {return}
		if syntax_bind(&h.view, "m.rs") != .None {
			harness_destroy(&h)
			continue
		}
		p := params_for(240, 100, 1)
		if !testing.expect_value(t, prepare(&h.view, p), Error.None) {
			harness_destroy(&h)
			return
		}
		runs_before := len(row_entry(&h.view, 0).raster.runs)
		_, _ = editor.engine_insert_text(&h.eng, "/* ")
		f.countdown = n
		err := prepare(&h.view, p)
		f.countdown = -1
		injected += f.failures
		if err != .None {
			failed_prepares += 1
			// the old frame is intact and usable
			testing.expect_value(t, len(row_entry(&h.view, 0).raster.runs), runs_before)
			testing.expect(t, usage_fits(h.view.usage, h.view.limits))
			testing.expect_value(t, prepare(&h.view, p), Error.None) // retry succeeds
		}
		// The engine alone invalidated at the edit; the view holds no lexer to leak or desync.
		testing.expect_value(t, h.view.syntax.stats.catchups, 0)
		harness_destroy(&h)
	}
	testing.expect(t, injected > 0 && failed_prepares > 0, "the sweep injected at least one failing prepare")
}

// ---- real Metal readback ----------------------------------------------------------------

// A styled Rust row against uniform whole-line witnesses in the palette colors: the left
// part ("fn") is compared with a plaintext view inked in the keyword color, the right
// part ("12") with one inked in the number color. Needs GPU access.
@(test)
test_gpu_syntax_colors_match_uniform_witnesses :: proc(t: ^testing.T) {
	src := "fn   12"
	kwc, _ := palette_color(hl.TAG_KEYWORD)
	nmc, _ := palette_color(hl.TAG_NUMBER)
	// 1x, 2x and fractional independent axis scales (200x60 pixels for a 160x40 target)
	scales := [3][2]f64{{1, 1}, {2, 2}, {1.25, 1.5}}
	for sc in scales {
		p := params_for(160, 40, 1)
		p.pixels = {int(160 * sc.x), int(40 * sc.y)}
		rowpx := int(math.ceil(20 * sc.y))
		colored: Harness
		if !harness_init(t, &colored, src) {return}
		testing.expect_value(t, syntax_bind(&colored.view, "a.rs"), Error.None)
		if !testing.expect_value(t, prepare(&colored.view, p), Error.None) {
			harness_destroy(&colored)
			return
		}
		testing.expect(t, len(row_entry(&colored.view, 0).raster.runs) == 2)
		img, ok := render(t, &colored, p)
		if !ok {
			harness_destroy(&colored)
			return
		}
		line := row_line(&colored.view, 0)
		// Split in the middle of the three ink-free spaces (byte 3), never at the left edge
		// of "12", so sidebearing or antialias bleed cannot cross the boundary.
		split, _ := text.caret_at(line, 3, .Primary)
		content := committed_content(&colored.view)
		x_split := int(math.round((f64(content.left) + split.x) * sc.x))
		x0 := int(math.round(f64(content.left) * sc.x))
		x1 := p.pixels.x

		witnesses := [2][4]f32{kwc, nmc}
		spans := [2][2]int{{x0, x_split}, {x_split, x1}}
		for w in 0 ..< 2 {
			ref: Harness
			if !harness_init(t, &ref, src) {break}
			st := style_default()
			st.text = witnesses[w]
			_ = set_style(&ref.view, st)
			if prepare(&ref.view, p) == .None {
				if rimg, rok := render(t, &ref, p); rok {
					bad, maxd := 0, 0
					for y in 0 ..< rowpx {
						for x in spans[w][0] ..< spans[w][1] {
							a, b := px(img, x, y), px(rimg, x, y)
							for c in 0 ..< 4 {
								d := abs(a[c] - b[c])
								maxd = max(maxd, d)
								if d > 2 {
									bad += 1
									break
								}
							}
						}
					}
					testing.expectf(t, bad == 0, "scale %v witness %d: %d pixels differ (max delta %d)", sc, w, bad, maxd)
					testing.expect(t, region_has_ink(img, spans[w][0], 0, spans[w][1], rowpx), "colored region has ink")
					image_destroy(&rimg)
				}
			}
			harness_destroy(&ref)
		}
		image_destroy(&img)
		harness_destroy(&colored)
	}
}

// Counts the token batch allocations still live and refuses decoration allocations on demand.
Batch_Watch :: struct {
	inner:  mem.Allocator,
	live:   map[rawptr]bool,
	made:   int,
	freed:  int,
	refuse: bool,
}

batch_watch_proc :: proc(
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
	w := (^Batch_Watch)(data)
	if w.refuse && strings.contains(loc.file_path, "/odin/decor/") {
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			return nil, .Out_Of_Memory
		}
	}
	#partial switch mode {
	case .Free:
		if old_memory in w.live {
			delete_key(&w.live, old_memory)
			w.freed += 1
		}
	}
	out, err := w.inner.procedure(w.inner.data, mode, size, alignment, old_memory, old_size, loc)
	if err != nil {
		return out, err
	}
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		if raw_data(out) != nil && strings.contains(loc.file_path, "/odin/highlight/") {
			w.live[raw_data(out)] = true
			w.made += 1
		}
	case .Resize, .Resize_Non_Zeroed:
		// A grown batch buffer keeps its identity at its new address.
		if old_memory in w.live {
			delete_key(&w.live, old_memory)
			w.live[raw_data(out)] = true
		}
	}
	return out, err
}

@(test)
test_syntax_decoration_failure_returns_an_empty_pass :: proc(t: ^testing.T) {
	w := Batch_Watch {
		inner = context.allocator,
		live  = make(map[rawptr]bool),
	}
	defer delete(w.live)
	h: Harness
	if !harness_init(t, &h, rust_rows(8), {}, mem.Allocator{procedure = batch_watch_proc, data = &w}) {return}
	defer harness_destroy(&h)
	testing.expect_value(t, syntax_bind(&h.view, "m.rs"), Error.None)
	marks := []decor.Mark{{from = 0, to = 2, style = decor.Mark_Style{color = [4]f32{1, 0, 0, 1}}}}
	testing.expect_value(t, editor.engine_set_marks(&h.eng, "m", marks), editor.Error.None)

	requests := h.view.syntax.stats.requests
	held := len(w.live)
	made := w.made
	w.refuse = true
	pass, err := syntax_begin(&h.view, Window{0, 4}, 4, false, false)
	testing.expect_value(t, err, Error.Allocation)
	testing.expect_value(t, h.view.syntax.stats.requests, requests + 1)
	testing.expect(t, w.made > made, "the fetch allocated a batch before decoration failed")
	testing.expect(t, !pass.has_b, "a failed pass owns no batch")
	testing.expect_value(t, len(w.live), held)
	testing.expect_value(t, w.made - made, w.freed)

	w.refuse = false
	pass, err = syntax_begin(&h.view, Window{0, 4}, 4, false, false)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, pass.has_b, "the retry owns its batch")
	syntax_pass_destroy(&pass)
	testing.expect_value(t, len(w.live), held)
}
