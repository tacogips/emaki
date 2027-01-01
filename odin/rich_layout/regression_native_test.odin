#+build darwin
#+test
package rich_layout

// Round 2 native regressions (headless CoreText, no window, painter or GPU):
// block and marker hit testing, cluster IME bounds, bidi geometry, RTL sized
// alignment, nil guards, font family fallback and the public content/commands
// path. Assertions are structural; absolute pixel values depend on the system
// fonts, so they relate measured quantities to each other instead.

import "core:testing"
import c "../rich_commands"
import d "../document"
import r "../rich"

block_element :: proc(id: u64, pos: uint, height: f32 = 20) -> r.Rich_Element {
	return r.Rich_Element{id = id, pos = pos, display = .Block, media = r.Image{"a", "b"}, metrics = {width = 100, height = height}}
}

// ---- Finding 3: block and marker hit positions --------------------------------

@(test)
adjacent_block_edges_are_hit_positions :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	elements := []r.Rich_Element{block_element(1, 0), block_element(2, 3)}
	data := Content {
		text     = "￼￼",
		elements = elements,
	}
	testing.expect_value(tt, build(&p, &w, data, test_options(400)), Error.None)
	frozen := view(&p)
	testing.expect_value(tt, len(frozen.rows), 2)
	if len(frozen.rows) != 2 {
		return
	}
	first := frozen.rows[0]
	// Both edges of the block are clickable, ordered by x; the IME stop of the
	// shared edge still belongs to the second block alone.
	testing.expect_value(tt, len(first.positions), 2)
	if len(first.positions) == 2 {
		testing.expect_value(tt, first.positions[0].offset, uint(0))
		testing.expect_value(tt, first.positions[1].offset, uint(3))
		testing.expect(tt, first.positions[0].x <= first.positions[1].x)
	}
	testing.expect_value(tt, len(first.ime.stops), 1)
	testing.expect_value(tt, len(frozen.rows[1].ime.stops), 2)
	right, right_ok := hit_test(&p, frozen.inputs, Point{395, 10})
	testing.expect(tt, right_ok)
	testing.expect_value(tt, right.position.offset, uint(3))
	testing.expect(tt, right.media.present && right.media.value == 1)
	left, left_ok := hit_test(&p, frozen.inputs, Point{5, 10})
	testing.expect(tt, left_ok)
	testing.expect_value(tt, left.position.offset, uint(0))
	index, index_ok := character_index_window(&p, frozen.inputs, Point{395, 10}, Point{})
	testing.expect(tt, index_ok)
	testing.expect_value(tt, index, uint(1))
}

@(test)
narrow_block_positions_stay_sorted :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	options := test_options(400)
	options.inputs.viewport = IRect{0, 0, 1, 300} // narrower than the 2 point caret stroke
	data := Content {
		text     = "￼",
		elements = []r.Rich_Element{block_element(1, 0)},
	}
	testing.expect_value(tt, build(&p, &w, data, options), Error.None)
	for row in view(&p).rows {
		for index in 1 ..< len(row.positions) {
			testing.expect(tt, row.positions[index - 1].x <= row.positions[index].x)
		}
		testing.expect_value(tt, len(row.positions), 2)
	}
}

@(test)
single_scalar_between_markers_is_hit_testable :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	data := Content {
		text     = "￼A￼",
		elements = []r.Rich_Element{block_element(1, 0), block_element(2, 4)},
	}
	testing.expect_value(tt, build(&p, &w, data, test_options(400)), Error.None)
	frozen := view(&p)
	testing.expect_value(tt, len(frozen.rows), 3)
	if len(frozen.rows) != 3 {
		return
	}
	text_row := frozen.rows[1]
	testing.expect(tt, !text_row.block.present)
	testing.expect(tt, len(text_row.positions) >= 1)
	hit, ok := hit_test(&p, frozen.inputs, Point{2, row_top(frozen, 1) + 5})
	testing.expect(tt, ok)
	testing.expect_value(tt, hit.row, uint(1))
	// Marker edges stay out of the IME stops of the text row.
	for stop in text_row.ime.stops {
		testing.expect(tt, stop.offset != 3 && stop.offset != 4)
	}
}

@(test)
many_blocks_keep_one_row_each :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	count :: 300
	text := make([]u8, count * 3)
	defer delete(text)
	elements := make([]r.Rich_Element, count)
	defer delete(elements)
	for index in 0 ..< count {
		text[index * 3], text[index * 3 + 1], text[index * 3 + 2] = 0xEF, 0xBF, 0xBC
		elements[count - 1 - index] = block_element(u64(index + 1), uint(index * 3), 4) // registered out of order
	}
	testing.expect_value(tt, build(&p, &w, Content{text = string(text), elements = elements}, test_options(400)), Error.None)
	frozen := view(&p)
	testing.expect_value(tt, len(frozen.rows), count)
	for row, index in frozen.rows {
		testing.expect(tt, row.block.present && row.block.value == u64(index + 1))
	}
}

// ---- Finding 2: cluster IME bounds --------------------------------------------

@(test)
combining_and_zwj_interior_ime_queries_span_the_cluster :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)

	if !build_text(tt, &p, &w, "éx", test_options(400)) {
		return
	}
	live := view(&p).inputs
	whole, whole_ok := ime_bounds_window(&p, live, {0, 2}, Point{})
	lead, lead_ok := ime_bounds_window(&p, live, {0, 1}, Point{})
	accent, accent_ok := ime_bounds_window(&p, live, {1, 2}, Point{})
	testing.expect(tt, whole_ok && lead_ok && accent_ok)
	testing.expect(tt, whole.w > 0)
	testing.expect_value(tt, lead, whole)
	testing.expect_value(tt, accent, whole)
	// The interior scalar keeps its leading stop: an empty range is zero width.
	empty, empty_ok := ime_bounds_window(&p, live, {1, 1}, Point{})
	testing.expect(tt, empty_ok)
	testing.expect_value(tt, empty.w, f32(0))
	testing.expect_value(tt, empty.x, whole.x)

	if !build_text(tt, &p, &w, "a\U0001F468‍\U0001F469‍\U0001F467b", test_options(400)) {
		return
	}
	live = view(&p).inputs
	family, family_ok := ime_bounds_window(&p, live, {1, 9}, Point{})
	first, first_ok := ime_bounds_window(&p, live, {1, 3}, Point{})
	testing.expect(tt, family_ok && first_ok)
	testing.expect(tt, family.w > 0)
	testing.expect_value(tt, first, family)
}

// ---- Finding 1: bidi geometry -------------------------------------------------

BIDI_TEXT :: "abc שלום مرحبا def"

@(test)
bidi_runs_are_positive_and_disjoint :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	if !build_text(tt, &p, &w, BIDI_TEXT, test_options(400)) {
		return
	}
	for row in view(&p).rows {
		runs := row.visual.runs
		testing.expect(tt, len(runs) >= 3)
		for run, index in runs {
			testing.expect(tt, run.box.w >= 1)
			for other in runs[index + 1:] {
				disjoint := run.box.x + run.box.w <= other.box.x || other.box.x + other.box.w <= run.box.x
				testing.expect(tt, disjoint)
			}
		}
		// The Hebrew word is boxed by its own glyphs, not by Arabic carets.
		for run in runs {
			if run.bytes.from <= 4 && 4 < run.bytes.to {
				testing.expect(tt, run.bytes.to <= 12)
			}
		}
	}
}

@(test)
bidi_selection_backgrounds_match_row_selection :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	data := Content {
		text      = BIDI_TEXT,
		selection = d.Selection{2, 15},
	}
	testing.expect_value(tt, build(&p, &w, data, test_options(400)), Error.None)
	frozen := view(&p)
	cursor := 0
	for _, i in frozen.rows {
		for j in 0 ..< row_selection_count(frozen, i) {
			rect := row_selection_rect(frozen, i, j)
			testing.expect(tt, rect.w > 0)
			if cursor < len(frozen.backgrounds) {
				testing.expect_value(tt, frozen.backgrounds[cursor].rect, rect)
			}
			cursor += 1
		}
	}
	// Only the selection paints here: the two lists cannot diverge.
	testing.expect_value(tt, cursor, len(frozen.backgrounds))
	testing.expect(tt, cursor >= 2) // disjoint rectangles across the direction changes
}

@(test)
bidi_highlight_stays_on_its_own_run :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	spans := []r.Rich_Span{{from = 4, to = 12, highlight = r.Opt(r.Rgba){true, r.Rgba{1, 1, 0, 1}}}}
	data := Content {
		text  = BIDI_TEXT,
		spans = spans,
	}
	testing.expect_value(tt, build(&p, &w, data, test_options(400)), Error.None)
	frozen := view(&p)
	testing.expect(tt, len(frozen.rows) >= 1 && len(frozen.rows[0].visual.runs) >= 3)
	if len(frozen.rows) == 0 {
		return
	}
	row := frozen.rows[0]
	hebrew: IRect
	found := false
	for run, i in row.visual.runs {
		if run.bytes.from <= 4 && 4 < run.bytes.to {
			hebrew, found = row_run_rect(frozen, 0, i), true
		}
	}
	testing.expect(tt, found)
	highlights := 0
	for background in frozen.backgrounds {
		if background.color == (Color{1, 1, 0, 1}) {
			highlights += 1
			testing.expect(tt, background.rect.w > 0)
			// Within the Hebrew run (the integer run box floors both edges).
			testing.expect(tt, background.rect.x >= f32(hebrew.x) - 2)
			testing.expect(tt, background.rect.x + background.rect.w <= f32(hebrew.x + hebrew.w) + 2)
		}
	}
	testing.expect(tt, highlights >= 1)
}

@(test)
bidi_ime_glyph_never_spans_unrelated_runs :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	if !build_text(tt, &p, &w, BIDI_TEXT, test_options(400)) {
		return
	}
	row := view(&p).rows[0]
	hebrew: IRect
	found_run := false
	for run, i in row.visual.runs {
		if run.bytes.from <= 4 && 4 < run.bytes.to {
			hebrew, found_run = row_run_rect(view(&p), 0, i), true
		}
	}
	testing.expect(tt, found_run)
	found_glyph := false
	for glyph in row.ime.glyphs {
		if glyph.bytes == (R{4, 6}) {
			found_glyph = true
			testing.expect(tt, glyph.x1 > glyph.x0)
			testing.expect(tt, glyph.x0 >= hebrew.x - 1)
			testing.expect(tt, glyph.x1 <= hebrew.x + hebrew.w + 1)
		}
	}
	testing.expect(tt, found_glyph)
}

@(test)
rtl_sized_row_aligns_by_its_logical_width :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	text := "שלום"
	data := Content {
		text   = text,
		blocks = []r.Block_Entry{{line = 0, layout = {align = .Center}}},
		spans  = []r.Rich_Span{{from = 0, to = uint(len(text)), font_size = r.Opt(f32){true, 24}}},
	}
	testing.expect_value(tt, build(&p, &w, data, test_options(400)), Error.None)
	frozen := view(&p)
	testing.expect(tt, len(frozen.rows) >= 1)
	if len(frozen.rows) == 0 {
		return
	}
	row := frozen.rows[0]
	advance: f32
	for piece in row.pieces {
		for glyph in piece.glyphs {
			advance += glyph.advance.x
		}
	}
	testing.expect(tt, advance > 0 && advance < 400)
	expected := (f32(400) - advance) / 2
	testing.expect(tt, abs(row.origin_x - expected) < 0.05)
	testing.expect(tt, row.origin_x < 199) // the broken width of 0 gave exactly 200
}

// ---- Finding 6: native error classification -----------------------------------

@(test)
build_failures_are_only_out_of_memory :: proc(tt: ^testing.T) {
	state := Fail_State {
		backing = context.allocator,
	}
	allocator := fail_allocator(&state)
	w: Workspace
	testing.expect_value(tt, workspace_init(&w, allocator), Error.None)
	defer workspace_destroy(&w)
	p: Plan
	defer plan_destroy(&p)
	// Count the allocations of one successful build, then fail each in turn.
	state.count = 0
	testing.expect_value(tt, build(&p, &w, Content{text = "fáce"}, test_options(400)), Error.None)
	total := state.count
	testing.expect(tt, total > 0)
	for fail_at in 1 ..= total {
		state.count = 0
		state.fail_at = fail_at
		err := build(&p, &w, Content{text = "fáce"}, test_options(400))
		state.fail_at = 0
		testing.expect(tt, err == .None || err == .Out_Of_Memory)
	}
}

@(test)
family_fallback_picks_the_first_resolvable_name :: proc(tt: ^testing.T) {
	picked, err := pick_family([]string{"NoSuchFamilyForRichLayout", "Menlo"}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, picked, 1)
	first, first_err := pick_family([]string{"Menlo", "Helvetica"}, context.allocator)
	testing.expect_value(tt, first_err, Error.None)
	testing.expect_value(tt, first, 0)
	none, none_err := pick_family([]string{"NoSuchFamilyOne", "NoSuchFamilyTwo"}, context.allocator)
	testing.expect_value(tt, none_err, Error.None)
	testing.expect_value(tt, none, 0)
	single, single_err := pick_family([]string{"NoSuchFamilyOne"}, context.allocator)
	testing.expect_value(tt, single_err, Error.None)
	testing.expect_value(tt, single, 0)
}

// ---- Finding 10: nil guards ---------------------------------------------------

@(test)
nil_arguments_are_rejected_not_dereferenced :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	testing.expect_value(tt, workspace_init(nil, context.allocator), Error.Invalid_Data)
	testing.expect_value(tt, build(nil, &w, Content{text = "x"}, test_options()), Error.Invalid_Data)
	testing.expect_value(tt, build(&p, nil, Content{text = "x"}, test_options()), Error.Invalid_Data)
	testing.expect_value(tt, build_commands(&p, &w, nil, test_options()), Error.Invalid_Data)
	empty := content(nil)
	testing.expect_value(tt, len(empty.text), 0)
	plan_destroy(nil)
	workspace_destroy(nil)
	testing.expect_value(tt, len(view(nil).rows), 0)
	testing.expect(tt, !is_current(nil, Inputs{}))
	testing.expect(tt, wrap_metrics_changed(nil, 0, 0))
	_, hit := hit_test(nil, Inputs{}, Point{})
	testing.expect(tt, !hit)
}

// ---- real rich_commands content ------------------------------------------------

@(test)
commands_content_and_build_follow_edits_and_undo :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	editor: c.Rich_Commands
	testing.expect_value(tt, c.init(&editor, "日本 alpha beta"), c.Error.None)
	defer c.destroy(&editor)

	borrowed := content(&editor)
	testing.expect_value(tt, borrowed.text, "日本 alpha beta")
	testing.expect_value(tt, borrowed.revision, c.revision(&editor))
	testing.expect(tt, !borrowed.marked.present)

	testing.expect_value(tt, build_commands(&p, &w, &editor, test_options(400)), Error.None)
	first := view(&p)
	testing.expect_value(tt, first.text, "日本 alpha beta")
	testing.expect_value(tt, first.inputs.doc_version, c.revision(&editor))
	// The frozen plan reads no editor state: edit, then query the old plan.
	c.set_selection(&editor, {len("日本 "), len("日本 ")})
	changed, err := c.replace_ime(&editor, {}, "変換", .Mark)
	testing.expect(tt, changed && err == .None)
	testing.expect_value(tt, view(&p).text, "日本 alpha beta")
	stale_live := first.inputs
	testing.expect(tt, is_current(&p, stale_live))
	live := content(&editor)
	testing.expect(tt, live.marked.present)
	testing.expect_value(tt, live.marked.value, R{len("日本 "), len("日本 変換")})
	testing.expect_value(tt, build_commands(&p, &w, &editor, test_options(400)), Error.None)
	testing.expect(tt, view(&p).inputs.marked.present)
	testing.expect(tt, !is_current(&p, stale_live))
	marked_rects := 0
	for row in view(&p).rows {
		marked_rects += len(row.marked_local)
	}
	testing.expect(tt, marked_rects >= 1)
}
