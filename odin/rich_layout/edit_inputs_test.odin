#+build darwin
#+test
package rich_layout

import "core:fmt"
import "core:slice"
import "core:testing"
import dec "../decor"
import h "../highlight"
import r "../rich"

@(test)
captured_line_starts_and_style_inputs :: proc(tt: ^testing.T) {
	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, context.allocator), Error.None) {return}
	defer workspace_destroy(&work)
	measured, plain: Plan
	defer plan_destroy(&measured)
	defer plan_destroy(&plain)
	corpus := corpus_text()
	defer delete(corpus)
	storage: Corpus_Storage
	fixtures := [?]Content{
		corpus_data(&storage, corpus),
		{text = "￼A￼", elements = []r.Rich_Element{block_element(1, 0), block_element(2, 4)}},
		{text = "éx😀\na👨‍👩‍👧b"},
		{text = "\tleft\tmiddle\tright", selection = {1, 10}},
		{text = BIDI_TEXT, selection = {2, 15}},
		{text = "a ́b a ́b a ́b a ́b a ́b", blocks = []r.Block_Entry{{line = 0, layout = {align = .Justify}}}},
		{text = "Size changes inside the line", spans = []r.Rich_Span{{from = 0, to = 4, font_size = {true, 24}}}},
	}
	key := [4]u8{'t', 'e', 's', 't'}
	palette: dec.Palette
	palette.tokens = make([dynamic]dec.Token_Entry, 0, 0, context.allocator)
	defer delete(palette.tokens)
	if !testing.expect(tt, push(&palette.tokens, dec.Token_Entry{key[:], {1, 0, 0, 1}})) {return}
	marker := [1]u8{'!'}
	formats := [1]dec.Resolved_Line_Format{{line = 0, style = {gutter_marker = dec.Gutter_Marker{string(marker[:]), {1, 1, 1, 1}}}}}
	marks := [1]dec.Mark{{0, 1, {background = Color{1, 0, 0, 1}}}}
	tokens := [1][]h.Line_Token{{{0, 1, "test"}}}
	for data in fixtures {
		for width in ([?]i32{45, 180, 400}) {
			options := test_options(width)
			options.palette, options.tokens, options.formats, options.marks = &palette, tokens[:], formats[:], marks[:]
			if !testing.expect_value(tt, build_with(&measured, &work, data, options, nil, capture = true), Error.None) ||
			   !testing.expect_value(tt, build(&plain, &work, data, options), Error.None) {return}
			if !views_equal(tt, view(&measured), view(&plain), fmt.tprintf("width %d", width)) {return}
			s := &measured.data
			e := &s.measures.edit
			testing.expect_value(tt, cap(plain.data.measures.edit.starts), 0)
			if !testing.expect_value(tt, e.enabled, edit_scope(data, options)) {return}
			if !testing.expect_value(tt, len(e.starts), len(s.heights) + 1) {return}
			for start, line in e.starts {
				rows, pieces, positions := 0, 0, 0
				for row in s.rows {
					if row.visual.line >= uint(line) {break}
					rows += 1
					pieces += len(row.pieces)
					positions += len(row.positions)
				}
				testing.expect_value(tt, start.rows, rows)
				testing.expect_value(tt, start.pieces, pieces)
				testing.expect_value(tt, start.positions, positions)
			}
			if !e.enabled {continue}
			testing.expect(tt, slice.equal(e.spans[:], data.spans) && slice.equal(e.blocks[:], data.blocks))
			testing.expect(tt, slice.equal(e.formats[:], options.formats) && slice.equal(e.marks[:], options.marks))
			testing.expect(tt, same_line_tokens(e, options.tokens, 0, 0))
			testing.expect(tt, same_edit_palette(e.palette, &palette))
			marker[0], key[0] = '?', 'z'
			testing.expect_value(tt, e.formats[0].style.gutter_marker.?.text, "!")
			testing.expect(tt, !same_edit_palette(e.palette, &palette))
			marker[0], key[0] = '!', 't'
		}
	}
}

@(test)
edit_input_capture_allocation_failures_preserve_plan :: proc(tt: ^testing.T) {
	state := Fail_State{backing = context.allocator}
	w: Workspace
	if !testing.expect_value(tt, workspace_init(&w, fail_allocator(&state)), Error.None) {return}
	defer workspace_destroy(&w)
	p: Plan
	defer plan_destroy(&p)
	data := Content{text = "first line 😀\nsecond line", spans = []r.Rich_Span{{from = 0, to = 5}}, blocks = []r.Block_Entry{{line = 1}}}
	options := test_options()
	options.formats = []dec.Resolved_Line_Format{{line = 1, style = {gutter_marker = dec.Gutter_Marker{text = "marker"}}}}
	options.marks = []dec.Mark{{0, 2, {}}}
	options.tokens = [][]h.Line_Token{{{0, 2, "keyword"}}}
	palette: dec.Palette
	if !testing.expect_value(tt, dec.palette_init(&palette), dec.Error.None) {return}
	defer dec.palette_destroy(&palette)
	options.palette = &palette
	if !testing.expect_value(tt, build_with(&p, &w, data, options, nil, capture = true), Error.None) {return}
	counts, stamp, before := w.whole_counts, p.revision, view(&p)
	starts := raw_data(p.data.measures.edit.starts[:])
	data.text = "first line 😀\nsecond line!"
	for ordinal in 1 ..= 4000 {
		state.count, state.fail_at = 0, ordinal
		err := build_with(&p, &w, data, options, nil, capture = true)
		state.fail_at = 0
		if err == .None {
			testing.expect(tt, state.count < ordinal)
			fmt.printf("edit input capture fault ordinals: %d\n", ordinal - 1)
			return
		}
		if !testing.expect_value(tt, err, Error.Out_Of_Memory) {return}
		testing.expect_value(tt, p.revision, stamp)
		testing.expect_value(tt, w.whole_counts, counts)
		testing.expect(tt, raw_data(view(&p).rows) == raw_data(before.rows) &&
			raw_data(p.data.measures.edit.starts[:]) == starts)
	}
	testing.expect(tt, false, "allocation sweep never reached success")
}
