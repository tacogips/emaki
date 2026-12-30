#+build darwin
#+test
package rich_layout

import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:testing"
import c "../rich_commands"
import dec "../decor"
import r "../rich"

edit_glyphs_equal :: proc(left, right: []Glyph, lhs, rhs: View) -> bool {
	if len(left) != len(right) {return false}
	for a, i in left {
		b := right[i]
		if a.face >= uint(len(lhs.faces)) || b.face >= uint(len(rhs.faces)) ||
		   lhs.faces[a.face] != rhs.faces[b.face] || lhs.details[a.face] != rhs.details[b.face] ||
		   lhs.face_ascents[a.face] != rhs.face_ascents[b.face] {return false}
		b.face = a.face
		if a != b {return false}
	}
	return true
}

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
	}
	workspace: Workspace
	if !testing.expect_value(tt, workspace_init(&workspace, context.allocator), Error.None) {return}
	defer workspace_destroy(&workspace)
	ran := 0
	widths := [?]i32{45, 180, 400}
	replacements := [?]string{"x", "", "😀", "\n", "ab", "界", " ", "\nx"}
	for seq in 0 ..< 300 {
		fixture := seq % len(fixtures)
		body, body_err := strings.concatenate({"top\nanchor\n", fixtures[fixture], "\nextra\nlast\n"})
		if !testing.expect_value(tt, body_err, nil) {return}
		defer delete(body)
		commands: c.Rich_Commands
		if !testing.expect_value(tt, c.init(&commands, body), c.Error.None) {return}
		defer c.destroy(&commands)
		options := test_options(widths[(seq/len(fixtures))%3])
		options.inputs.wrap = (seq / (len(fixtures)*3)) % 2 == 0
		formats := [1]dec.Resolved_Line_Format{{line = 2, style = {background = Color{1, 0.5, 0, 1}}}}
		if fixture == 10 {options.formats = formats[:]}
		if fixture == 0 {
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
			to := from
			if step % 2 != 0 && to < len(text) {
				to += 1
				for to < len(text) && text[to] & 0xc0 == 0x80 {to += 1}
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
				if !testing.expect_value(tt, build_commands(&edited, &workspace, &commands, options), Error.None) {return}
				continue
			}
			if !testing.expect_value(tt, stage_err, Error.None) {return}
			label := fmt.tprintf("sequence %d step %d", seq, step)
			if !views_equal(tt, pending_view(&pending), view(&oracle), label, faces_by_value = true) {return}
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
				if !views_equal(tt, pending_view(&a), pending_view(&b), label, faces_by_value = true) {return}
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
	if !testing.expect_value(tt, build_commands(&plan, &work, &commands, options), Error.None) {return}
	if !testing.expect_value(tt, work.audit_lines, 2048) {return}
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
}

@(test)
edited_stage_faults_keep_previous_publication :: proc(tt: ^testing.T) {
	state := Fail_State{backing = context.allocator}
	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, fail_allocator(&state)), Error.None) {return}
	defer workspace_destroy(&work)
	options := test_options(150)
	commands: c.Rich_Commands
	if !testing.expect_value(tt, c.init(&commands, "hello\nseveral words\nשלום abc 😀\nlast line"), c.Error.None) {return}
	defer c.destroy(&commands)
	plan: Plan
	defer plan_destroy(&plan)
	if !testing.expect_value(tt, build_with(&plan, &work, content(&commands), options, nil, capture = true), Error.None) {return}
	c.set_selection(&commands, {9, 9})
	applied, insert_err := c.insert(&commands, "界😀")
	if !testing.expect(tt, applied && insert_err == .None) {return}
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
	if !testing.expect_value(tt, c.init(&previous, old.text), c.Error.None) {return}
	defer c.destroy(&previous)
	options.inputs.scroll_y = 7.5
	if !testing.expect_value(tt, stage_refreshed_commands(&pending, &plan, stamp, &work, &previous, options), Error.None) {return}
	testing.expect_value(tt, pending_commit(&pending, &plan), Error.None)
	fmt.printf("edited stage allocation fault ordinals: %d\n", reached)
}
