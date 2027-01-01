#+build darwin
#+test
package rich_layout

import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:testing"
import c "../rich_commands"
import dec "../decor"
import h "../highlight"
import r "../rich"

@(test)
edited_chains_match_whole_layout :: proc(tt: ^testing.T) {
	state := rand.create(182831)
	gen := rand.default_random_generator(&state)
	corpus := corpus_text()
	defer delete(corpus)
	fixtures := [?]string{
		corpus,
		"￼A￼\nend",
		"éx😀\na👨‍👩‍👧b",
		"\tleft\tmiddle\tright",
		BIDI_TEXT,
		"a ́b a ́b a ́b a ́b a ́b",
		"Size changes inside the line",
		"abc אבג 123\nسلام world",
		"alpha\n\tleft\tmiddle\nend",
		"big words here\nsmall words there",
		"color behind\nplain below",
		"😀 bold\nplain 😀",
	}
	workspace: Workspace
	if !testing.expect_value(tt, workspace_init(&workspace, context.allocator), Error.None) {return}
	defer workspace_destroy(&workspace)
	ran := 0
	widths := [?]i32{45, 180, 400}
	replacements := [?]string{"x", "", "😀", "\n", "ab", "界", " ", "\nx"}
	large, large_err := strings.repeat("012345 abc def\n", 600)
	if !testing.expect_value(tt, large_err, nil) {return}
	defer delete(large)
	for seq in 0 ..= 300 {
		long := seq == 300
		fixture := seq % len(fixtures)
		body, body_err := strings.concatenate({"top\nanchor\n", large if long else fixtures[fixture], "\nextra\nlast\n"})
		if !testing.expect_value(tt, body_err, nil) {return}
		defer delete(body)
		commands: c.Rich_Commands
		if !testing.expect_value(tt, c.init(&commands, body), c.Error.None) {return}
		defer c.destroy(&commands)
		options := test_options(widths[(seq/len(fixtures))%3])
		options.inputs.wrap = (seq / (len(fixtures)*3)) % 2 == 0
		formats := [1]dec.Resolved_Line_Format{{line = 2, style = {background = Color{1, 0.5, 0, 1}}}}
		if fixture == 10 || long {options.formats = formats[:]}
		if long {
			if !testing.expect_value(tt, r.set_block(&commands.store, 310, {align = .Center, space_before = 1.375}), r.Error.None) {return}
		}
		if fixture == 0 && !long {
			storage: Corpus_Storage
			rich_corpus := corpus_data(&storage, corpus)
			for span in rich_corpus.spans {
				shifted := span
				shifted.from += 11
				shifted.to += 11
				_, err := r.add_span(&commands.store, shifted, uint(len(body)))
				if !testing.expect_value(tt, err, r.Error.None) {return}
			}
			for block in rich_corpus.blocks {
				if !testing.expect_value(tt, r.set_block(&commands.store, block.line + 2, block.layout), r.Error.None) {return}
			}
		}
		if fixture == 6 || fixture == 9 {
			_, err := r.add_span(&commands.store, {from = 11, to = 15, font_size = {true, 24}}, uint(len(body)))
			if !testing.expect_value(tt, err, r.Error.None) {return}
		}
		if fixture == 11 {
			_, err := r.add_span(&commands.store, {from = 11, to = 11 + len("😀"), bold = {true, true}}, uint(len(body)))
			if !testing.expect_value(tt, err, r.Error.None) {return}
		}
		if fixture == 5 {
			if !testing.expect_value(tt, r.set_block(&commands.store, 2, {align = .Justify}), r.Error.None) {return}
		}
		edited: Plan
		defer plan_destroy(&edited)
		if !testing.expect_value(tt, build_commands(&edited, &workspace, &commands, options), Error.None) {return}
		for step in 0 ..< 8 {
			text := c.text(&commands)
			from := rand.int_max(len(text)+1, gen)
			for from < len(text) && text[from] & 0xc0 == 0x80 {from += 1}
			if long {
				from = int(edited.data.measures.lines[300+step].start)
				if step % 2 != 0 {from += strings.index_byte(text[from:], '\n')}
			}
			to := from
			if step % 2 != 0 && to < len(text) && !long {
				to += 1
				for to < len(text) && text[to] & 0xc0 == 0x80 {to += 1}
			}
			replacement := replacements[step]
			if to == from && replacement == "" {replacement = "x"}
			if text[from:to] == replacement {replacement = "q"}
			c.set_selection(&commands, {uint(from), uint(to)})
			applied, apply_err := c.insert(&commands, replacement)
			if !testing.expect(tt, applied && apply_err == .None) {return}
			if long && step % 3 == 1 {
				next := strings.index_byte(c.text(&commands)[from:], '\n')
				if !testing.expect(tt, next >= 0) {return}
				c.set_selection(&commands, {uint(from - 1), uint(from + next + 1)})
			} else if step % 3 == 1 {c.set_selection(&commands, {1, uint(len(c.text(&commands)))})}
			options.inputs.scroll_y = f32(step) * 3.25
			stamp := edited.revision
			invalidate(&edited)
			pending: Pending_Build
			defer pending_discard(&pending)
			stage_err := stage_edited_commands(&pending, &edited, stamp, &workspace, &commands, options)
			oracle: Plan
			oracle_work: Workspace
			if !testing.expect_value(tt, workspace_init(&oracle_work, context.allocator), Error.None) {return}
			defer workspace_destroy(&oracle_work)
			defer plan_destroy(&oracle)
			if !testing.expect_value(tt, build_commands(&oracle, &oracle_work, &commands, options), Error.None) {return}
			if stage_err == .Whole_Build {
				if !testing.expect_value(tt, build_commands(&edited, &workspace, &commands, options), Error.None) {return}
				continue
			}
			if !testing.expect_value(tt, stage_err, Error.None) {return}
			label := fmt.tprintf("sequence %d step %d", seq, step)
			if !views_equal(tt, pending_view(&pending), view(&oracle), label) {return}
			m, n := &pending.data.measures, &oracle.data.measures
			if !testing.expectf(tt, same(m.edit.starts[:], n.edit.starts[:]) && same(m.rows[:], n.rows[:]) &&
				same(m.stops[:], n.stops[:]) && same(m.lines[:], n.lines[:]) && same(m.bounds[:], n.bounds[:]), "%s: measurements differ", label) {return}
			if !testing.expect_value(tt, pending_commit(&pending, &edited), Error.None) {return}
			ran += 1
			if step == 7 {
				c.set_selection(&commands, {0, 0})
				options.inputs.scroll_y = 0.75
				a, b: Pending_Build
				defer pending_discard(&a)
				defer pending_discard(&b)
				invalidate(&edited)
				invalidate(&oracle)
				if !testing.expect_value(tt, stage_refreshed_commands(&a, &edited, edited.revision, &workspace, &commands, options), Error.None) ||
				   !testing.expect_value(tt, stage_refreshed_commands(&b, &oracle, oracle.revision, &oracle_work, &commands, options), Error.None) {return}
				if !views_equal(tt, pending_view(&a), pending_view(&b), label) {return}
			}
		}
	}
	fmt.printf("Differential edit stages: %d\n", ran)
	testing.expect(tt, ran >= 2000)
}

@(test)
edited_stage_bounds_native_work_and_copy_growth :: proc(tt: ^testing.T) {
	body := [2048 * 21 - 1]u8{}
	for i in 0 ..< 2048 {copy(body[i*21:], "01234567890123456789\n")}
	commands: c.Rich_Commands
	if !testing.expect_value(tt, c.init(&commands, string(body[:])), c.Error.None) {return}
	defer c.destroy(&commands)
	plan: Plan
	defer plan_destroy(&plan)
	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, context.allocator), Error.None) {return}
	defer workspace_destroy(&work)
	options := test_options(540)
	formats := [2]dec.Resolved_Line_Format{
		{line = 1, style = {background = Color{1, 0.5, 0, 1}}},
		{line = 1024, style = {background = Color{0, 0.5, 0, 1}}},
	}
	options.formats = formats[:]
	if !testing.expect_value(tt, build_commands(&plan, &work, &commands, options), Error.None) {return}
	if !testing.expect_value(tt, work.audit_lines, 2048) {return}
	c.set_selection(&commands, {2, 25})
	refresh: Pending_Build
	defer pending_discard(&refresh)
	invalidate(&plan)
	if !testing.expect_value(tt, stage_refreshed_commands(&refresh, &plan, plan.revision, &work, &commands, options), Error.None) {return}
	records := raw_data(plan.data.measures.edit.starts[:])
	if !testing.expect_value(tt, pending_commit(&refresh, &plan), Error.None) {return}
	if !testing.expect(tt, raw_data(plan.data.measures.edit.starts[:]) == records) {return}

	start := uint(len(body) / 2 + 4)
	c.set_selection(&commands, {start, start})
	applied, err := c.insert(&commands, "x")
	if !testing.expect(tt, applied && err == .None) {return}
	invalidate(&plan)
	count_slab_growths = true
	defer count_slab_growths = false
	slab_growths, work.audit_lines = 0, 0
	pending: Pending_Build
	defer pending_discard(&pending)
	if !testing.expect_value(tt, stage_edited_commands(&pending, &plan, plan.revision, &work, &commands, options), Error.None) {return}
	fmt.printf("edited stage walked lines=%d slab growths=%d\n", work.audit_lines, slab_growths)
	testing.expect(tt, work.audit_lines > 0 && work.audit_lines <= 2)
	testing.expect_value(tt, slab_growths, 0)
	oracle: Plan
	defer plan_destroy(&oracle)
	if !testing.expect_value(tt, build_commands(&oracle, &work, &commands, options), Error.None) {return}
	if !testing.expect_value(tt, len(pending.data.offsets), len(oracle.data.offsets)) {return}
	for offset, row in pending.data.offsets {
		if !testing.expectf(tt, offset.fixed == oracle.data.offsets[row].fixed,
			"row %d background index: %d vs %d", row, offset.fixed, oracle.data.offsets[row].fixed) {return}
	}
}

@(test)
edited_stage_faults_keep_previous_publication :: proc(tt: ^testing.T) {
	edited_stage_faults(tt, false)
	edited_stage_faults(tt, true)
	edited_stage_faults(tt, false, previews = true)
}

edit_fault_fixture :: proc(tt: ^testing.T, commands: ^c.Rich_Commands, media: bool) -> bool {
	if media {return init_media_edit_fixture(tt, commands)}
	return testing.expect_value(tt, c.init(commands, "hello\nseveral words\nשלום abc 😀\nlast line"), c.Error.None)
}

edited_stage_faults :: proc(tt: ^testing.T, media: bool, previews := false) {
	state := Fail_State{backing = context.allocator}
	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, fail_allocator(&state)), Error.None) {return}
	defer workspace_destroy(&work)
	options := test_options(150)
	commands: c.Rich_Commands
	if !edit_fault_fixture(tt, &commands, media) {return}
	defer c.destroy(&commands)
	slots := [2]Line_Preview{{0, 24}, {uint(strings.index(c.text(&commands), "last line")), 40.5}}
	if previews {options.previews = slots[:]}
	plan: Plan
	defer plan_destroy(&plan)
	if !testing.expect_value(tt, build_with(&plan, &work, content(&commands), options, nil, capture = true), Error.None) {return}
	c.set_selection(&commands, {9, 9})
	applied, insert_err := c.insert(&commands, "界😀")
	if !testing.expect(tt, applied && insert_err == .None) {return}
	if previews {slots[1].at += len("界😀")}
	pending: Pending_Build
	defer pending_discard(&pending)
	stamp, old := plan.revision, view(&plan)
	invalidate(&plan)
	state.count = 0
	if !testing.expect_value(tt, stage_edited(&pending, &plan, stamp, &work, &commands, options, nil), Error.None) {return}
	pending_discard(&pending) // Prime scratch before measuring ordinal count.
	state.count = 0
	if !testing.expect_value(tt, stage_edited(&pending, &plan, stamp, &work, &commands, options, nil), Error.None) {return}
	reached := state.count
	pending_discard(&pending)
	for ordinal in 1 ..= reached {
		state.count, state.fail_at = 0, ordinal
		err := stage_edited(&pending, &plan, stamp, &work, &commands, options, nil)
		state.fail_at = 0
		if !testing.expectf(tt, err == .Out_Of_Memory, "allocation %d of %d returned %v", ordinal, reached, err) {return}
		if !testing.expect(tt, pending.source == nil && plan.revision == stamp && plan.invalidated &&
			raw_data(view(&plan).rows) == raw_data(old.rows)) {return}
	}
	// The retained owner remains usable with its original commands.
	previous: c.Rich_Commands
	if !edit_fault_fixture(tt, &previous, media) {return}
	defer c.destroy(&previous)
	if previews {slots[1].at -= len("界😀")}
	options.inputs.scroll_y = 7.5
	if !testing.expect_value(tt, stage_refreshed_commands(&pending, &plan, stamp, &work, &previous, options), Error.None) {return}
	testing.expect_value(tt, pending_commit(&pending, &plan), Error.None)
	fmt.printf("edited stage allocation fault ordinals (media=%v, previews=%v): %d\n", media, previews, reached)
}

@(test)
edited_chains_after_committed_refresh_match_whole :: proc(tt: ^testing.T) {
	state := rand.create(99173)
	gen := rand.default_random_generator(&state)
	fixtures := [?]string{
		"éx😀\na👨‍👩‍👧b",
		"\tleft\tmiddle\tright",
		BIDI_TEXT,
		"Size changes inside the line and some more words to wrap around the width",
		"abc אבג 123\nسلام world",
		"alpha\n\tleft\tmiddle\nend",
		"big words here\nsmall words there",
		"color behind\nplain below",
	}
	workspace: Workspace
	if !testing.expect_value(tt, workspace_init(&workspace, context.allocator), Error.None) {return}
	defer workspace_destroy(&workspace)
	ran, whole := 0, 0
	widths := [?]i32{45, 180, 400}
	replacements := [?]string{"x", "", "😀", "\n", "ab", "界", " ", "\nx"}
	palette: dec.Palette
	if !testing.expect_value(tt, dec.palette_init(&palette), dec.Error.None) {return}
	defer dec.palette_destroy(&palette)
	if !testing.expect_value(tt, dec.palette_set_token(&palette, "keyword", {0.2, 0.4, 0.6, 1}), dec.Error.None) {return}
	marks := [1]dec.Mark{{4, 6, {color = Color{0.6, 0.2, 0.3, 1}}}}
	tokens := [][]h.Line_Token{{{0, 3, "keyword"}}}
	for seq in 0 ..< 120 {
		fixture := seq % len(fixtures)
		body, body_err := strings.concatenate({"top\nanchor line with words\n", fixtures[fixture], "\nextra\nmore text here\nlast\n"})
		if !testing.expect_value(tt, body_err, nil) {return}
		defer delete(body)
		commands: c.Rich_Commands
		if !testing.expect_value(tt, c.init(&commands, body), c.Error.None) {return}
		defer c.destroy(&commands)
		options := test_options(widths[(seq/len(fixtures))%3])
		options.inputs.wrap = (seq / (len(fixtures)*3)) % 2 == 0
		formats := [2]dec.Resolved_Line_Format{{line = 1, style = {background = Color{1, 0.5, 0, 1}}}, {line = 4, style = {background = Color{0, 0.5, 0, 1}}}}
		options.formats, options.marks, options.tokens = formats[:], marks[:], tokens
		// lifetime: the test owns palette until after both plans are destroyed.
		options.palette = &palette
		_, serr := r.add_span(&commands.store, {from = 4, to = 9, highlight = {true, {1, 1, 0, 1}}}, uint(len(body)))
		if !testing.expect_value(tt, serr, r.Error.None) {return}
		_, serr = r.add_span(&commands.store, {from = uint(len(body)) - 12, to = uint(len(body)) - 3, highlight = {true, {0, 1, 1, 1}}, underline = {true, true}}, uint(len(body)))
		if !testing.expect_value(tt, serr, r.Error.None) {return}
		edited: Plan
		defer plan_destroy(&edited)
		if !testing.expect_value(tt, build_commands(&edited, &workspace, &commands, options), Error.None) {return}
		for step in 0 ..< 8 {
			label := fmt.tprintf("sequence %d step %d", seq, step)
			// A committed selection or scroll refresh first.
			{
				text := c.text(&commands)
				a := uint(rand.int_max(len(text)+1, gen))
				for int(a) < len(text) && text[a] & 0xc0 == 0x80 {a += 1}
				b := a
				if step % 4 != 3 {
					b = uint(rand.int_max(len(text)+1, gen))
					for int(b) < len(text) && text[b] & 0xc0 == 0x80 {b += 1}
				}
				c.set_selection(&commands, {a, b})
				options.inputs.scroll_y = f32(step) * 2.5
				pending: Pending_Build
				defer pending_discard(&pending)
				stamp := edited.revision
				invalidate(&edited)
				if !testing.expect_value(tt, stage_refreshed_commands(&pending, &edited, stamp, &workspace, &commands, options), Error.None) {return}
				if !testing.expect_value(tt, pending_commit(&pending, &edited), Error.None) {return}
				ow: Workspace
				if !testing.expect_value(tt, workspace_init(&ow, context.allocator), Error.None) {return}
				defer workspace_destroy(&ow)
				o: Plan
				defer plan_destroy(&o)
				if !testing.expect_value(tt, build_commands(&o, &ow, &commands, options), Error.None) {return}
				if !views_equal(tt, view(&edited), view(&o), label) {return}
				if !testing.expectf(tt, same(edited.data.measures.edit.starts[:], o.data.measures.edit.starts[:]), "%s: starts differ after refresh", label) {return}
			}
			text := c.text(&commands)
			sel := c.selection(&commands)
			from, to := max(7, int(min(sel.anchor, sel.head))), max(7, int(max(sel.anchor, sel.head)))
			if step % 2 == 0 {
				from = 7 + rand.int_max(len(text)-6, gen)
				for from < len(text) && text[from] & 0xc0 == 0x80 {from += 1}
				to = from
			}
			replacement := replacements[step]
			if to == from && replacement == "" {replacement = "x"}
			if text[from:to] == replacement {replacement = "q"}
			c.set_selection(&commands, {uint(from), uint(to)})
			applied, apply_err := c.insert(&commands, replacement)
			if !testing.expect(tt, applied && apply_err == .None) {return}
			if step % 3 == 1 {c.set_selection(&commands, {1, uint(len(c.text(&commands)))})}
			options.inputs.scroll_y = f32(step) * 3.25
			stamp := edited.revision
			invalidate(&edited)
			pending: Pending_Build
			defer pending_discard(&pending)
			stage_err := stage_edited_commands(&pending, &edited, stamp, &workspace, &commands, options)
			oracle: Plan
			oracle_work: Workspace
			if !testing.expect_value(tt, workspace_init(&oracle_work, context.allocator), Error.None) {return}
			defer workspace_destroy(&oracle_work)
			defer plan_destroy(&oracle)
			if !testing.expect_value(tt, build_commands(&oracle, &oracle_work, &commands, options), Error.None) {return}
			if stage_err == .Whole_Build {
				whole += 1
				if !testing.expect_value(tt, build_commands(&edited, &workspace, &commands, options), Error.None) {return}
				continue
			}
			if !testing.expectf(tt, stage_err == .None, "%s: stage %v", label, stage_err) {return}
			if !views_equal(tt, pending_view(&pending), view(&oracle), label) {return}
			m, n := &pending.data.measures, &oracle.data.measures
			if !testing.expectf(tt, same(m.edit.starts[:], n.edit.starts[:]) && same(m.rows[:], n.rows[:]) &&
				same(m.stops[:], n.stops[:]) && same(m.lines[:], n.lines[:]) && same(m.bounds[:], n.bounds[:]), "%s: measurements differ", label) {return}
			if !testing.expect_value(tt, pending_commit(&pending, &edited), Error.None) {return}
			ran += 1
		}
	}
	fmt.printf("Edit stages after committed refresh: %d whole: %d\n", ran, whole)
	testing.expect(tt, ran >= 600)
}

@(test)
edited_stage_places_only_changed_rows :: proc(tt: ^testing.T) {
	body := [2048 * 21 - 1]u8{}
	for i in 0 ..< 2048 {copy(body[i*21:], "01234567890123456789\n")}
	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, context.allocator), Error.None) {return}
	defer workspace_destroy(&work)
	options := test_options(540)
	formats := [2]dec.Resolved_Line_Format{
		{line = 1, style = {background = Color{1, 0.5, 0, 1}}},
		{line = 1024, style = {background = Color{0, 0.5, 0, 1}}},
	}
	options.formats = formats[:]
	for replacement, i in ([3]string{"x", "\n", "x"}) {
		commands: c.Rich_Commands
		if !testing.expect_value(tt, c.init(&commands, string(body[:])), c.Error.None) {return}
		defer c.destroy(&commands)
		plan, oracle: Plan
		defer plan_destroy(&plan)
		defer plan_destroy(&oracle)
		if !testing.expect_value(tt, build_commands(&plan, &work, &commands, options), Error.None) {return}
		start := uint(1023 * 21 + 9)
		c.set_selection(&commands, {start, start})
		applied, err := c.insert(&commands, replacement)
		if !testing.expect(tt, applied && err == .None) {return}
		if i == 2 {c.set_selection(&commands, {2, uint(len(c.text(&commands)))})}
		invalidate(&plan)
		pending: Pending_Build
		defer pending_discard(&pending)
		work.audit = {}
		if !testing.expect_value(tt, stage_edited_commands(&pending, &plan, plan.revision, &work, &commands, options), Error.None) {return}
		audit := work.audit
		fmt.printf("Edit case %d: rows=%d markers=%d shifted=%d validated=%d\n",
			i, audit.rows, audit.markers, audit.shifted_rows, audit.validated)
		if !testing.expect_value(tt, build_commands(&oracle, &work, &commands, options), Error.None) {return}
		if !views_equal(tt, pending_view(&pending), view(&oracle), fmt.tprintf("edit case %d", i)) {return}
		switch i {
		case 0:
			testing.expect_value(tt, audit.rows, 0)
			testing.expect_value(tt, audit.shifted_rows, 0)
			testing.expect(tt, audit.markers <= 3)
			testing.expect(tt, audit.validated > 0 && audit.validated <= 22)
		case 1:
			testing.expect(tt, audit.rows <= 3 && audit.markers <= 3)
			testing.expect(tt, audit.shifted_rows > 0 && audit.shifted_rows <= 1024)
		case 2:
			testing.expect_value(tt, audit.rows, 2047)
			testing.expect_value(tt, audit.markers, 2047)
		}
	}
}

@(test)
edited_selection_stops_at_logical_line_edges :: proc(tt: ^testing.T) {
	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, context.allocator), Error.None) {return}
	defer workspace_destroy(&work)
	options := test_options(540)
	formats := [?]dec.Resolved_Line_Format{{line = 4, style = {gutter_marker = {text = "-", color = {1, 1, 1, 1}}}}}
	options.formats = formats[:]
	base := Content{text = "zero\none\ntwo\nthree\n- four\nfive\nsix\n"}
	plan, oracle: Plan
	defer plan_destroy(&plan)
	defer plan_destroy(&oracle)
	if !testing.expect_value(tt, build_with(&plan, &work, base, options, nil, capture = true), Error.None) {return}
	invalidate(&plan)
	next := base
	next.text = "ZERO\none\ntwo\nthree\n- four\nfive\nsix\n"
	cases := [?]struct {anchor, head: uint, rows: int}{
		{6, 18, 3}, // stop at LF
		{6, 19, 3}, // stop at the list line's start
		{19, 6, 3}, // same line range in reverse
		{27, uint(len(next.text)), 2}, // selection to EOF excludes the trailing empty line
		{18, 18, 1}, // caret at LF belongs to the preceding line
		{19, 19, 1}, // caret at a line start belongs to that line
		{uint(len(next.text)), uint(len(next.text)), 1}, // caret at EOF owns the empty line
	}
	for entry in cases {
		next.selection = {entry.anchor, entry.head}
		pending: Pending_Build
		defer pending_discard(&pending)
		work.audit = {}
		if !testing.expect_value(tt, stage_edited_content(&pending, &plan, plan.revision, &work, next, options, nil), Error.None) {return}
		visits := work.audit.rows
		if !testing.expect_value(tt, build_with(&oracle, &work, next, options, nil), Error.None) {return}
		if !views_equal(tt, pending_view(&pending), view(&oracle), fmt.tprintf("selection %v", next.selection)) {return}
		fmt.printf("Selection %v visits %d rows (want %d)\n", next.selection, visits, entry.rows)
		testing.expect_value(tt, visits, entry.rows)
	}
}

@(test)
edited_stage_refuses_invalid_utf8 :: proc(tt: ^testing.T) {
	const_body :: "first\nmiddle\nlast"
	state := Fail_State{backing = context.allocator}
	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, fail_allocator(&state)), Error.None) {return}
	defer workspace_destroy(&work)
	plan: Plan
	defer plan_destroy(&plan)
	options := test_options()
	if !testing.expect_value(tt, build_with(&plan, &work, Content{text = const_body}, options, nil, capture = true), Error.None) {return}
	old_rows := raw_data(view(&plan).rows)
	stamp := plan.revision
	invalidate(&plan)
	pending: Pending_Build
	defer pending_discard(&pending)
	bad := Content{text = "first\nmid\xffdle\nlast"}
	// The UTF-8 error must precede staging allocation, even when a later
	// text shaper would also reject the malformed bytes.
	state.count, state.fail_at = 0, 1
	err := stage_edited_content(&pending, &plan, stamp, &work, bad, options, nil)
	state.fail_at = 0
	testing.expect_value(tt, err, Error.Invalid_Utf8)
	testing.expect_value(tt, state.count, 0)
	testing.expect(tt, pending.source == nil && plan.revision == stamp && raw_data(view(&plan).rows) == old_rows)
}
