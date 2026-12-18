#+build darwin
#+test
package rich_layout

// Round 2 native regressions (headless CoreText, no window, painter or GPU):
// block and marker hit testing, cluster IME bounds, bidi geometry, RTL sized
// alignment, nil guards, font family fallback and the public content/commands
// path. Assertions are structural; absolute pixel values depend on the system
// fonts, so they relate measured quantities to each other instead.

import "core:strings"
import "core:testing"
import CF "core:sys/darwin/CoreFoundation"
import CT "core:sys/darwin/CoreText"
import c "../rich_commands"
import dec "../decor"
import d "../document"
import fc "../font_catalog"
import r "../rich"
import t "../typography"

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
	hit, ok := hit_test(&p, frozen.inputs, Point{2, text_row.y + 5})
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
			testing.expect(tt, run.rect.w >= 1)
			for other in runs[index + 1:] {
				disjoint := run.rect.x + run.rect.w <= other.rect.x || other.rect.x + other.rect.w <= run.rect.x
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
	for row in frozen.rows {
		for rect in row.selection {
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
	for run in row.visual.runs {
		if run.bytes.from <= 4 && 4 < run.bytes.to {
			hebrew, found = run.rect, true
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
	for run in row.visual.runs {
		if run.bytes.from <= 4 && 4 < run.bytes.to {
			hebrew, found_run = run.rect, true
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

// capture_faces builds once and returns the joined postscript names, the
// summed glyph advances and the glyph count of the shaped plan.
capture_faces :: proc(tt: ^testing.T, p: ^Plan, w: ^Workspace, data: Content, options: Options) -> (string, f32, int) {
	testing.expect_value(tt, build(p, w, data, options), Error.None)
	frozen := view(p)
	sb := strings.builder_make(0, 64, context.allocator)
	for face in frozen.faces {
		strings.write_string(&sb, face.postscript_name)
		strings.write_byte(&sb, '|')
	}
	advance: f32
	glyphs := 0
	for row in frozen.rows {
		for piece in row.pieces {
			for glyph in piece.glyphs {
				advance += glyph.advance.x
				glyphs += 1
			}
		}
	}
	return strings.to_string(sb), advance, glyphs
}

named_options :: proc(raw: string, size: f32 = 16) -> Options {
	options := test_options(400)
	options.font = t.Text_Style_Spec{size = size, weight = 400, line_height = 20}
	options.font.family = t.Font_Slot{kind = .Named, name = raw}
	return options
}

// Query CoreText directly, independently of the catalog resolver under test.
independent_family :: proc(candidates: []string) -> string {
	array := CT.FontManagerCopyAvailableFontFamilyNames()
	if array == nil { return "" }
	defer CF.Release(rawptr(array))
	for candidate in candidates {
		for i in 0 ..< int(CF.ArrayGetCount(array)) {
			item := CF.ArrayGetValueAtIndex(array, CF.Index(i))
			if item == nil || CF.GetTypeID(item) != CF.StringGetTypeID() { continue }
			length := CF.StringGetLength(CF.StringRef(item))
			buffer: [1024]u8
			used: CF.Index
			converted := CF.StringGetBytes(CF.StringRef(item), {0, length}, CF.StringEncoding(0x08000100), 0, false, raw_data(buffer[:]), CF.Index(len(buffer)), &used)
			if converted == length && string(buffer[:int(used)]) == candidate { return candidate }
		}
	}
	return ""
}

@(test)
family_fallback_shapes_the_verified_catalog_choice :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	refresh_before := catalog_refresh_count
	text := "Fallback abc 123"
	data := Content{text = text}
	menlo_faces, menlo_advance, menlo_glyphs := capture_faces(tt, &p, &w, data, named_options("Menlo"))
	defer delete(menlo_faces)
	testing.expect(tt, strings.contains(menlo_faces, "Menlo"), "Menlo faces")
	generation := fc.snapshot(&w.catalog).generation
	testing.expect(tt, generation > 0, "catalog refreshed once")

	missing_faces, missing_advance, missing_glyphs := capture_faces(tt, &p, &w, data, named_options("NoSuchFamilyForRichLayout, Menlo"))
	defer delete(missing_faces)
	testing.expect_value(tt, missing_faces, menlo_faces)
	testing.expect_value(tt, missing_advance, menlo_advance)
	testing.expect_value(tt, missing_glyphs, menlo_glyphs)

	first_faces, _, _ := capture_faces(tt, &p, &w, data, named_options("Menlo, Helvetica"))
	defer delete(first_faces)
	testing.expect_value(tt, first_faces, menlo_faces)

	system_faces, system_advance, _ := capture_faces(tt, &p, &w, data, test_options(400))
	defer delete(system_faces)
	testing.expect(tt, !strings.contains(system_faces, "Menlo"), "system faces differ")
	testing.expect(tt, system_advance != menlo_advance, "system advances differ")

	two_missing, _, _ := capture_faces(tt, &p, &w, data, named_options("NoSuchFamilyOne, NoSuchFamilyTwo"))
	defer delete(two_missing)
	testing.expect_value(tt, two_missing, system_faces)
	single_missing, _, _ := capture_faces(tt, &p, &w, data, named_options("NoSuchFamilyOne"))
	defer delete(single_missing)
	testing.expect_value(tt, single_missing, system_faces)

	// The reported counterexample: system-ui must stop the search before Menlo.
	sui_faces, sui_advance, _ := capture_faces(tt, &p, &w, data, named_options("system-ui, Menlo"))
	defer delete(sui_faces)
	testing.expect_value(tt, sui_faces, system_faces)
	testing.expect_value(tt, sui_advance, system_advance)

	// The other counterexample: monospace resolves to the first installed
	// mono candidate (discovered through an independent catalog), never a
	// literal family handed to CoreText.
	mono_name := independent_family([]string{"SF Mono", "Menlo", "JetBrains Mono", "Monaco", "Cascadia Mono", "Consolas", "Courier New"})
	testing.expect(tt, mono_name != "", "CoreText exposes a mono candidate")
	mono_faces, _, _ := capture_faces(tt, &p, &w, data, test_options(400))
	// Rebuild with the Mono slot explicitly (test_options is System).
	mono_options := test_options(400)
	mono_options.font.family = t.Font_Slot{kind = .Mono}
	mono_faces2, _, _ := capture_faces(tt, &p, &w, data, mono_options)
	defer delete(mono_faces)
	defer delete(mono_faces2)
	testing.expect_value(tt, mono_faces, system_faces)
	expected_faces, _, _ := capture_faces(tt, &p, &w, data, named_options(mono_name))
	defer delete(expected_faces)
	testing.expect_value(tt, mono_faces2, expected_faces)
	testing.expect(tt, mono_faces2 != system_faces, "monospace is not system")
	named_mono, _, _ := capture_faces(tt, &p, &w, data, named_options("monospace"))
	defer delete(named_mono)
	testing.expect_value(tt, named_mono, expected_faces)

	// No per-build enumeration: the publication generation never moved.
	testing.expect_value(tt, fc.snapshot(&w.catalog).generation, generation)
	testing.expect_value(tt, catalog_refresh_count - refresh_before, u64(1))
}

@(test)
catalog_selection_reaches_shaped_lines_with_traits_sizes_and_tracking :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	text := "Traits abc 123"
	plain_faces, plain_advance, _ := capture_faces(tt, &p, &w, Content{text = text}, named_options("Menlo", 13))
	defer delete(plain_faces)
	testing.expect(tt, strings.contains(plain_faces, "Menlo"), "plain Menlo")

	tracked := named_options("Menlo", 13)
	tracked.font.tracking = 1.5
	tracked.font.italic = true
	tracked_faces, tracked_advance, _ := capture_faces(tt, &p, &w, Content{text = text}, tracked)
	defer delete(tracked_faces)
	testing.expect(tt, strings.contains(tracked_faces, "Italic"), "italic face")
	testing.expect(tt, tracked_advance != plain_advance, "tracking changes advances")
	for face in view(&p).faces {
		testing.expect_value(tt, face.size, f32(13))
	}

	span := []r.Rich_Span{{from = 0, to = 6, bold = {true, true}, font_size = {true, 23.5}}}
	bold_faces, _, _ := capture_faces(tt, &p, &w, Content{text = text, spans = span}, named_options("Menlo", 13))
	defer delete(bold_faces)
	testing.expect(tt, strings.contains(bold_faces, "Bold"), "bold face")
	saw_base, saw_large := false, false
	for face in view(&p).faces {
		saw_base = saw_base || face.size == 13
		saw_large = saw_large || face.size == 23.5
	}
	testing.expect(tt, saw_base && saw_large, "mixed sizes reach faces")

	japanese_faces, _, japanese_glyphs := capture_faces(tt, &p, &w, Content{text = "ABC日本語XYZ"}, named_options("Menlo", 13))
	defer delete(japanese_faces)
	testing.expect(tt, japanese_glyphs > 0, "japanese glyphs")
	testing.expect(tt, strings.contains(japanese_faces, "Menlo"), "Latin base remains Menlo")
}

@(test)
catalog_weight_boundary_and_empty_named :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	data := Content{text = "Weight boundary"}
	low := named_options("Menlo", 13)
	low.font.weight = 599
	low_faces, _, _ := capture_faces(tt, &p, &w, data, low)
	defer delete(low_faces)
	testing.expect(tt, !strings.contains(low_faces, "Bold"))
	high := low
	high.font.weight = 600
	high_faces, _, _ := capture_faces(tt, &p, &w, data, high)
	defer delete(high_faces)
	testing.expect(tt, strings.contains(high_faces, "Bold"))
	low.font.weight = 50
	clamped_low, _, _ := capture_faces(tt, &p, &w, data, low)
	defer delete(clamped_low)
	testing.expect_value(tt, clamped_low, low_faces)
	high.font.weight = 950
	clamped_high, _, _ := capture_faces(tt, &p, &w, data, high)
	defer delete(clamped_high)
	testing.expect_value(tt, clamped_high, high_faces)
	empty_faces, _, _ := capture_faces(tt, &p, &w, data, named_options("", 13))
	defer delete(empty_faces)
	system := test_options(400)
	system.font.size = 13
	system_faces, _, _ := capture_faces(tt, &p, &w, data, system)
	defer delete(system_faces)
	testing.expect_value(tt, empty_faces, system_faces)
}

@(test)
catalog_shaping_releases_native_objects :: proc(tt: ^testing.T) {
	before := cf_ledger_snapshot()
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	faces, _, glyphs := capture_faces(tt, &p, &w, Content{text = "ABC日本語"}, named_options("NoSuchFamilyForRichLayout, Menlo", 13))
	testing.expect(tt, glyphs > 0)
	delete(faces)
	plan_destroy(&p)
	workspace_destroy(&w)
	acquired, released := cf_ledger_balance(before, cf_ledger_snapshot())
	testing.expect(tt, acquired > 0)
	testing.expect_value(tt, released, acquired)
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
	testing.expect_value(tt, c.init(&editor, "alpha beta"), c.Error.None)
	defer c.destroy(&editor)

	borrowed := content(&editor)
	testing.expect_value(tt, borrowed.text, "alpha beta")
	testing.expect_value(tt, borrowed.revision, c.revision(&editor))
	testing.expect(tt, !borrowed.marked.present)

	testing.expect_value(tt, build_commands(&p, &w, &editor, test_options(400)), Error.None)
	first := view(&p)
	testing.expect_value(tt, first.text, "alpha beta")
	testing.expect_value(tt, first.inputs.doc_version, c.revision(&editor))
	// The frozen plan reads no editor state: edit, then query the old plan.
	changed, err := c.replace_ime(&editor, {}, "変換", .Mark)
	testing.expect(tt, changed && err == .None)
	testing.expect_value(tt, view(&p).text, "alpha beta")
	stale_live := first.inputs
	testing.expect(tt, is_current(&p, stale_live))
	live := content(&editor)
	testing.expect(tt, live.marked.present)
	testing.expect_value(tt, build_commands(&p, &w, &editor, test_options(400)), Error.None)
	testing.expect(tt, view(&p).inputs.marked.present)
	testing.expect(tt, !is_current(&p, stale_live))
	marked_rects := 0
	for row in view(&p).rows {
		marked_rects += len(row.marked)
	}
	testing.expect(tt, marked_rects >= 1)
}

// Compare the actual frozen glyphs and their mapped faces, not just totals.
expect_catalog_plans_equal :: proc(tt: ^testing.T, a, b: ^Plan) {
    av, bv := view(a), view(b)
    testing.expect_value(tt, len(av.faces), len(bv.faces))
    testing.expect_value(tt, len(av.rows), len(bv.rows))
    testing.expect_value(tt, len(av.heights), len(bv.heights))
    if len(av.faces) != len(bv.faces) || len(av.rows) != len(bv.rows) || len(av.heights) != len(bv.heights) { return }
    for face, i in av.faces {
        testing.expect_value(tt, face.postscript_name, bv.faces[i].postscript_name)
        testing.expect_value(tt, face.size, bv.faces[i].size)
    }
    for height, i in av.heights { testing.expect_value(tt, height, bv.heights[i]) }
    for row, i in av.rows {
        other := bv.rows[i]
        testing.expect_value(tt, row.y, other.y)
        testing.expect_value(tt, row.height, other.height)
        testing.expect_value(tt, row.baseline, other.baseline)
        testing.expect_value(tt, row.origin_x, other.origin_x)
        testing.expect_value(tt, len(row.pieces), len(other.pieces))
        if len(row.pieces) != len(other.pieces) { continue }
        for piece, j in row.pieces {
            op := other.pieces[j]
            testing.expect_value(tt, len(piece.glyphs), len(op.glyphs))
            if len(piece.glyphs) != len(op.glyphs) { continue }
            for glyph, k in piece.glyphs {
                og := op.glyphs[k]
                testing.expect_value(tt, glyph.id, og.id)
                testing.expect_value(tt, glyph.face, og.face)
                testing.expect_value(tt, glyph.advance, og.advance)
                testing.expect_value(tt, glyph.origin, og.origin)
            }
        }
    }
}

@(test)
catalog_cache_refresh_keeps_plan_snapshot :: proc(tt: ^testing.T) {
    state := Fail_State{backing = context.allocator}
    w: Workspace
    cached, uncached, refreshed: Plan
    testing.expect_value(tt, workspace_init(&w, fail_allocator(&state)), Error.None)
    defer workspace_destroy(&w)
    defer plan_destroy(&cached)
    defer plan_destroy(&uncached)
    defer plan_destroy(&refreshed)
    editor: c.Rich_Commands
    testing.expect_value(tt, c.init(&editor, "Cache ABC日本語 123"), c.Error.None)
    defer c.destroy(&editor)
    options := named_options("Menlo", 13)
    options.inputs.font_key = 7
    start := catalog_refresh_count
    testing.expect_value(tt, build_commands(&cached, &w, &editor, options), Error.None)
    cold := workspace_cache_stats(&w)
    testing.expect(tt, cold.visible > 0)
    testing.expect_value(tt, build_commands(&cached, &w, &editor, options), Error.None)
    warm := workspace_cache_stats(&w)
    testing.expect(tt, warm.shape_hits > cold.shape_hits && warm.layout_hits > cold.layout_hits)
    testing.expect_value(tt, build(&uncached, &w, content(&editor), options), Error.None)
    expect_catalog_plans_equal(tt, &cached, &uncached)
    changed := view(&cached).inputs
    changed.font_key += 1
    testing.expect(tt, !is_current(&cached, changed))
    snap := fc.snapshot(&w.catalog)
    testing.expect_value(tt, workspace_cache_clear(&w), Error.None)
    testing.expect_value(tt, workspace_cache_stats(&w).visible, 0)
    testing.expect_value(tt, fc.snapshot(&w.catalog), snap)
    testing.expect_value(tt, catalog_refresh_count - start, u64(1))
    testing.expect_value(tt, build_commands(&refreshed, &w, &editor, options), Error.None)
    testing.expect_value(tt, workspace_refresh_fonts(&w), Error.None)
    testing.expect_value(tt, catalog_refresh_count - start, u64(2))
    testing.expect_value(tt, workspace_cache_stats(&w).visible, 0)
    expect_catalog_plans_equal(tt, &cached, &uncached)
    before := workspace_cache_stats(&w)
    testing.expect_value(tt, build_commands(&refreshed, &w, &editor, options), Error.None)
    testing.expect(tt, workspace_cache_stats(&w).shape_misses > before.shape_misses)
    expect_catalog_plans_equal(tt, &cached, &refreshed)
    testing.expect_value(tt, build_commands(&refreshed, &w, &editor, options), Error.None)
    warm = workspace_cache_stats(&w)
    snap = fc.snapshot(&w.catalog)
    state.count = 0
    state.fail_at = 1
    testing.expect_value(tt, workspace_refresh_fonts(&w), Error.Out_Of_Memory)
    state.fail_at = 0
    testing.expect_value(tt, fc.snapshot(&w.catalog), snap)
    testing.expect_value(tt, workspace_cache_stats(&w).visible, warm.visible)
    expect_catalog_plans_equal(tt, &cached, &refreshed)
    testing.expect_value(tt, build_commands(&refreshed, &w, &editor, options), Error.None)
    testing.expect(tt, workspace_cache_stats(&w).shape_hits > warm.shape_hits)
    testing.expect_value(tt, workspace_refresh_fonts(nil), Error.Invalid_Data)
    unready: Workspace
    testing.expect_value(tt, workspace_refresh_fonts(&unready), Error.Invalid_Data)
}

@(test)
catalog_preflight_does_not_refresh :: proc(tt: ^testing.T) {
    w: Workspace
    p: Plan
    testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
    defer workspace_destroy(&w)
    defer plan_destroy(&p)
    start := catalog_refresh_count
    testing.expect_value(tt, build(&p, &w, Content{text = "system"}, test_options()), Error.None)
    invalid := named_options("Menlo")
    invalid.font.size = 4097
    testing.expect_value(tt, build(&p, &w, Content{text = "x"}, invalid), Error.Invalid_Data)
    invalid = named_options("Menlo")
    invalid.font.line_height = transmute(f32)u32(0x7fc00000)
    testing.expect_value(tt, build(&p, &w, Content{text = "x"}, invalid), Error.Invalid_Data)
    invalid = named_options("Menlo\x00bad")
    testing.expect_value(tt, build(&p, &w, Content{text = "x"}, invalid), Error.Invalid_Data)
    invalid = named_options("\xff")
    testing.expect_value(tt, build(&p, &w, Content{text = "x"}, invalid), Error.Invalid_Utf8)
    invalid = named_options("Menlo")
    invalid.font.family.kind = transmute(t.Font_Kind)u8(255)
    testing.expect_value(tt, build(&p, &w, Content{text = "x"}, invalid), Error.Invalid_Data)
    testing.expect_value(tt, catalog_refresh_count, start)
    testing.expect(tt, !fc.snapshot(&w.catalog).ready)
    testing.expect_value(tt, fc.snapshot(&w.catalog).generation, u64(0))
}

@(test)
catalog_native_fonts_verify_family_and_size :: proc(tt: ^testing.T) {
    before := cf_ledger_snapshot()
    w: Workspace
    testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
    testing.expect_value(tt, native_fonts_init(&w.fonts, named_options("Menlo", 13).font, w.allocator, &w.catalog), Error.None)
    nf := &w.fonts
    if nf.base != nil {
        testing.expect_value(tt, f32(ct_font_size(nf.base)), f32(13))
        testing.expect_value(tt, verify_native_family(nf, nf.base), Error.None)
        testing.expect_value(tt, verify_native_name(nf, "Georgia"), Error.Native)
        sized, err := font_for(nf, 23.5, true, true)
        testing.expect_value(tt, err, Error.None)
        if sized != nil {
            testing.expect_value(tt, f32(ct_font_size(sized)), f32(23.5))
            testing.expect_value(tt, verify_native_family(nf, sized), Error.None)
        }
        other := create_base_font("Georgia", 13)
        testing.expect(tt, other != nil)
        if other != nil {
            testing.expect_value(tt, verify_native_family(nf, other), Error.Native)
            cf_release(other)
        }
    }
    workspace_destroy(&w)
    acquired, released := cf_ledger_balance(before, cf_ledger_snapshot())
    testing.expect(tt, acquired > 0)
    testing.expect_value(tt, acquired, released)
}

@(test)
catalog_generic_slots_and_false_style_overrides :: proc(tt: ^testing.T) {
    w: Workspace
    p: Plan
    testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
    defer workspace_destroy(&w)
    defer plan_destroy(&p)
    text := "Override faces"
    sans_candidates := [4]string{"Helvetica Neue", "Inter", "Arial", "Segoe UI"}
    serif_candidates := [4]string{"Georgia", "New York", "Times New Roman", "Palatino"}
    for kind in ([?]t.Font_Kind{.Sans, .Serif}) {
        candidates := sans_candidates[:]
        if kind == .Serif { candidates = serif_candidates[:] }
        expected := independent_family(candidates)
        testing.expect(tt, expected != "", "CoreText exposes a generic candidate")
        options := test_options()
        options.font.family.kind = kind
        faces, advance, glyphs := capture_faces(tt, &p, &w, Content{text = text}, options)
        expected_faces, expected_advance, expected_glyphs := capture_faces(tt, &p, &w, Content{text = text}, named_options(expected))
        testing.expect(tt, glyphs > 0)
        testing.expect_value(tt, faces, expected_faces)
        testing.expect_value(tt, advance, expected_advance)
        testing.expect_value(tt, glyphs, expected_glyphs)
        delete(faces)
        delete(expected_faces)
    }
    plain, _, _ := capture_faces(tt, &p, &w, Content{text = text}, named_options("Menlo", 13))
    defer delete(plain)
    options := named_options("Menlo", 13)
    options.font.weight = 700
    options.font.italic = true
    styled, _, _ := capture_faces(tt, &p, &w, Content{text = text}, options)
    defer delete(styled)
    testing.expect(tt, strings.contains(styled, "Bold") && strings.contains(styled, "Italic"))
    spans := []r.Rich_Span{{from = 0, to = uint(len(text)), bold = {true, false}, italic = {true, false}}}
    reset, _, _ := capture_faces(tt, &p, &w, Content{text = text, spans = spans}, options)
    defer delete(reset)
    testing.expect_value(tt, reset, plain)
    spans[0].bold = {true, true}
    spans[0].italic = {true, true}
    span_styled, _, _ := capture_faces(tt, &p, &w, Content{text = text, spans = spans}, named_options("Menlo", 13))
    defer delete(span_styled)
    testing.expect_value(tt, span_styled, styled)

    formats := []dec.Resolved_Line_Format{{line = 0, style = {weight = dec.Font_Weight.Normal, font_style = dec.Font_Style.Normal}}}
    line_options := options
    line_options.formats = formats
    line_reset, _, _ := capture_faces(tt, &p, &w, Content{text = text}, line_options)
    defer delete(line_reset)
    testing.expect_value(tt, line_reset, plain)
    marks := []dec.Mark{{from = 0, to = uint(len(text)), style = {weight = dec.Font_Weight.Normal, font_style = dec.Font_Style.Normal}}}
    mark_options := options
    mark_options.marks = marks
    mark_reset, _, _ := capture_faces(tt, &p, &w, Content{text = text}, mark_options)
    defer delete(mark_reset)
    testing.expect_value(tt, mark_reset, plain)

    formats[0].style.weight = dec.Font_Weight.Bold
    formats[0].style.font_style = dec.Font_Style.Italic
    line_options = named_options("Menlo", 13)
    line_options.formats = formats
    line_styled, _, _ := capture_faces(tt, &p, &w, Content{text = text}, line_options)
    defer delete(line_styled)
    testing.expect_value(tt, line_styled, styled)
    marks[0].style.weight = dec.Font_Weight.Bold
    marks[0].style.font_style = dec.Font_Style.Italic
    mark_options = named_options("Menlo", 13)
    mark_options.marks = marks
    mark_styled, _, _ := capture_faces(tt, &p, &w, Content{text = text}, mark_options)
    defer delete(mark_styled)
    testing.expect_value(tt, mark_styled, styled)
}

@(test)
catalog_list_build_allocation_failures_preserve_plan :: proc(tt: ^testing.T) {
    before := cf_ledger_snapshot()
    state := Fail_State{backing = context.allocator}
    w: Workspace
    p, reference: Plan
    testing.expect_value(tt, workspace_init(&w, fail_allocator(&state)), Error.None)
    options := named_options("Missing family, Menlo")
    data := Content{text = "List-bearing layout 日本"}
    previous := Content{text = "Previous plan ABC"}
    testing.expect_value(tt, build(&p, &w, data, options), Error.None)
    testing.expect_value(tt, build(&reference, &w, previous, options), Error.None)
    testing.expect_value(tt, build(&p, &w, previous, options), Error.None)
    state.count = 0
    testing.expect_value(tt, build(&p, &w, data, options), Error.None)
    total := state.count
    testing.expect(tt, total > 0)
    snapshot := fc.snapshot(&w.catalog)
    failures := 0
    for ordinal in 1 ..= total {
        testing.expect_value(tt, build(&p, &w, previous, options), Error.None)
        state.count = 0
        state.fail_at = ordinal
        err := build(&p, &w, data, options)
        state.fail_at = 0
        testing.expect(tt, err == .None || err == .Out_Of_Memory)
        if err == .Out_Of_Memory {
            failures += 1
            testing.expect_value(tt, view(&p).text, previous.text)
            expect_catalog_plans_equal(tt, &p, &reference)
        } else {
            testing.expect_value(tt, view(&p).text, data.text)
        }
        testing.expect_value(tt, fc.snapshot(&w.catalog), snapshot)
    }
    testing.expect(tt, failures > 0)
    testing.expect_value(tt, build(&p, &w, data, options), Error.None)
    plan_destroy(&reference)
    plan_destroy(&p)
    workspace_destroy(&w)
    acquired, released := cf_ledger_balance(before, cf_ledger_snapshot())
    testing.expect_value(tt, released, acquired)
}

// Each attempt starts with a fresh catalog and an independently owned prior
// plan. Native ledger checks include destruction of both successful and failed
// attempts, so objects retained by the workspace are accounted for as well.
@(test)
catalog_cold_list_allocation_sweep_balances_native_objects :: proc(tt: ^testing.T) {
    options := named_options("Missing family, Menlo")
    data := Content{text = "Cold list ABC日本"}
    probe_state := Fail_State{backing = context.allocator}
    probe: Workspace
    probe_plan: Plan
    testing.expect_value(tt, workspace_init(&probe, fail_allocator(&probe_state)), Error.None)
    testing.expect_value(tt, build(&probe_plan, &probe, Content{text = "previous"}, test_options()), Error.None)
    probe_state.count = 0
    testing.expect_value(tt, build(&probe_plan, &probe, data, options), Error.None)
    total := probe_state.count
    plan_destroy(&probe_plan)
    workspace_destroy(&probe)
    testing.expect(tt, total > 0)
    failures := 0
    for ordinal in 1 ..= total {
        before := cf_ledger_snapshot()
        state := Fail_State{backing = context.allocator}
        w: Workspace
        p: Plan
        testing.expect_value(tt, workspace_init(&w, fail_allocator(&state)), Error.None)
        testing.expect_value(tt, build(&p, &w, Content{text = "previous"}, test_options()), Error.None)
        state.count = 0
        state.fail_at = ordinal
        err := build(&p, &w, data, options)
        state.fail_at = 0
        testing.expect(tt, err == .None || err == .Out_Of_Memory)
        if err == .Out_Of_Memory {
            failures += 1
            testing.expect_value(tt, view(&p).text, "previous")
        }
        testing.expect_value(tt, build(&p, &w, data, options), Error.None)
        testing.expect_value(tt, view(&p).text, data.text)
        plan_destroy(&p)
        workspace_destroy(&w)
        acquired, released := cf_ledger_balance(before, cf_ledger_snapshot())
        testing.expect_value(tt, released, acquired)
    }
    testing.expect(tt, failures > 0)
}

@(test)
catalog_refresh_allocation_sweep_preserves_publication :: proc(tt: ^testing.T) {
    state := Fail_State{backing = context.allocator}
    w: Workspace
    p: Plan
    editor: c.Rich_Commands
    before := cf_ledger_snapshot()
    testing.expect_value(tt, workspace_init(&w, fail_allocator(&state)), Error.None)
    testing.expect_value(tt, c.init(&editor, "Refresh ABC日本"), c.Error.None)
    options := named_options("Menlo")
    testing.expect_value(tt, build_commands(&p, &w, &editor, options), Error.None)
    state.count = 0
    testing.expect_value(tt, workspace_refresh_fonts(&w), Error.None)
    total := state.count
    testing.expect(tt, total > 0)
    failures := 0
    for ordinal in 1 ..= total {
        testing.expect_value(tt, build_commands(&p, &w, &editor, options), Error.None)
        snapshot := fc.snapshot(&w.catalog)
        cache := workspace_cache_stats(&w)
        state.count = 0
        state.fail_at = ordinal
        err := workspace_refresh_fonts(&w)
        state.fail_at = 0
        testing.expect_value(tt, err, Error.Out_Of_Memory)
        if err == .Out_Of_Memory {
            failures += 1
            testing.expect_value(tt, fc.snapshot(&w.catalog), snapshot)
            testing.expect_value(tt, workspace_cache_stats(&w).visible, cache.visible)
            testing.expect_value(tt, view(&p).text, "Refresh ABC日本")
        }
    }
    testing.expect(tt, failures > 0)
    testing.expect_value(tt, workspace_refresh_fonts(&w), Error.None)
    testing.expect_value(tt, build_commands(&p, &w, &editor, options), Error.None)
    plan_destroy(&p)
    c.destroy(&editor)
    workspace_destroy(&w)
    acquired, released := cf_ledger_balance(before, cf_ledger_snapshot())
    testing.expect_value(tt, released, acquired)
}
