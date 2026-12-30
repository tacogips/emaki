#+build darwin
#+test
package rich_layout

import "core:fmt"
import "core:math/rand"
import "core:testing"
import dec "../decor"
import h "../highlight"
import r "../rich"
import c "../rich_commands"

@(test)
edited_composition_chains_match_whole_layout :: proc(tt: ^testing.T) {
	state := rand.create(190018)
	gen := rand.default_random_generator(&state)
	body :: "top words\nfirst typed line\nsecond typed line\nmore words\nlast line"
	payloads := [?]string{"あ", "あ😀い", "界", "é😀", "あ\nい"}
	options := test_options(170)
	options.marks = []dec.Mark{{0, 3, {color = Color{0.6, 0.2, 0.3, 1}}}}
	options.tokens = [][]h.Line_Token{{{4, 9, "keyword"}}}
	options.formats = []dec.Resolved_Line_Format{{line = 0, style = {background = Color{1, 0.5, 0, 1}}}}
	palette: dec.Palette
	if !testing.expect_value(tt, dec.palette_init(&palette), dec.Error.None) {return}
	defer dec.palette_destroy(&palette)
	if !testing.expect_value(tt, dec.palette_set_token(&palette, "keyword", {0.2, 0.4, 0.6, 1}), dec.Error.None) {return}
	// lifetime: the local palette outlives all plans and layout options.
	options.palette = &palette
	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, context.allocator), Error.None) {return}
	defer workspace_destroy(&work)
	for seq in 0 ..< 300 {
		committed, preview: c.Rich_Commands
		defer c.destroy(&committed)
		defer c.destroy(&preview)
		if !testing.expect_value(tt, c.init(&committed, body), c.Error.None) ||
		   !testing.expect_value(tt, c.init(&preview, body), c.Error.None) {return}
		// Both command owners start with the same decorations. The preview's
		// subsequent edits change only its own copy.
		// lifetime: committed and preview are the local command owners.
		for commands in ([2]^c.Rich_Commands{&committed, &preview}) {
			_, err := r.add_span(&commands.store, {from = 10, to = 14, highlight = {true, {1, 1, 0, 1}}}, uint(len(body)))
			if !testing.expect_value(tt, err, r.Error.None) {return}
		}
		plan: Plan
		defer plan_destroy(&plan)
		options.inputs.scroll_y = 0
		options.inputs.wrap = seq % 3 != 0
		if !testing.expect_value(tt, build_commands(&plan, &work, &committed, options), Error.None) {return}

		at := uint(15 + rand.int_max(10, gen))
		end := at + uint(rand.int_max(3, gen))
		target := c.Optional_Range{true, {at, end}}
		steps := 2 + rand.int_max(4, gen)
		payload := ""
		for step in 0 ..< steps {
			next := payloads[(seq + step) % len(payloads)]
			applied, err := c.replace_ime(&preview, target, next, .Mark)
			if !testing.expect(tt, applied && err == .None) {return}
			options.inputs.scroll_y = f32(step) * 4.25
			if !composition_stage_matches(tt, &plan, &work, &preview, options, fmt.tprintf("sequence %d mark %d", seq, step)) {return}
			payload, target = next, {}
		}
		if seq % 2 == 0 {
			// Unmark leaves text and revision identical. Commit to the other
			// command owner so its revision reflects only the final payload.
			applied, err := c.replace_ime(&committed, {true, {at, end}}, payload, .Commit)
			if !testing.expect(tt, applied && err == .None) {return}
		}
		if !composition_stage_matches(tt, &plan, &work, &committed, options, fmt.tprintf("sequence %d finish", seq)) {return}
		c.set_selection(&committed, {0, 3})
		options.inputs.scroll_y = 0
		stamp := plan.revision
		invalidate(&plan)
		refresh: Pending_Build
		defer pending_discard(&refresh)
		if !testing.expect_value(tt, stage_refreshed_commands(&refresh, &plan, stamp, &work, &committed, options), Error.None) ||
		   !testing.expect_value(tt, pending_commit(&refresh, &plan), Error.None) ||
		   !composition_plan_matches(tt, &plan.data, &committed, options, "selection refresh") {return}

		c.set_selection(&committed, {4, 4})
		applied, err := c.insert(&committed, "x")
		if !testing.expect(tt, applied && err == .None) ||
		   !composition_stage_matches(tt, &plan, &work, &committed, options, "direct edit") {return}
	}
}

// lifetime: the test owns the plan, workspace and commands across staging.
@(private = "file")
composition_stage_matches :: proc(tt: ^testing.T, plan: ^Plan, work: ^Workspace, commands: ^c.Rich_Commands,
	options: Options, label: string) -> bool {
	pending: Pending_Build
	defer pending_discard(&pending)
	stamp := plan.revision
	invalidate(plan)
	if !testing.expectf(tt, stage_edited_commands(&pending, plan, stamp, work, commands, options) == .None, "%s: edited stage", label) ||
	   !composition_plan_matches(tt, &pending.data, commands, options, label) {return false}
	return testing.expect_value(tt, pending_commit(&pending, plan), Error.None)
}

// lifetime: the caller keeps the compared plan data and commands alive.
@(private = "file")
composition_plan_matches :: proc(tt: ^testing.T, got: ^Plan_Data, commands: ^c.Rich_Commands, options: Options, label: string) -> bool {
	oracle_work: Workspace
	if !testing.expect_value(tt, workspace_init(&oracle_work, context.allocator), Error.None) {return false}
	defer workspace_destroy(&oracle_work)
	oracle: Plan
	defer plan_destroy(&oracle)
	if !testing.expect_value(tt, build_commands(&oracle, &oracle_work, commands, options), Error.None) {return false}
	return views_equal(tt, got.view, view(&oracle), label, faces_by_value = true) &&
		testing.expectf(tt, same(got.measures.edit.starts[:], oracle.data.measures.edit.starts[:]), "%s: line records", label)
}

@(test)
edited_composition_allocation_failures_keep_previous_publication :: proc(tt: ^testing.T) {
	for commit in ([2]bool{false, true}) {
		state := Fail_State{backing = context.allocator}
		work: Workspace
		if !testing.expect_value(tt, workspace_init(&work, fail_allocator(&state)), Error.None) {return}
		defer workspace_destroy(&work)
		commands: c.Rich_Commands
		if !testing.expect_value(tt, c.init(&commands, "one line\ntwo lines\nthree"), c.Error.None) {return}
		defer c.destroy(&commands)
		c.set_selection(&commands, {11, 11})
		applied, err := c.replace_ime(&commands, {}, "あ😀", .Mark)
		if !testing.expect(tt, applied && err == .None) {return}
		options := test_options(170)
		plan: Plan
		defer plan_destroy(&plan)
		if !testing.expect_value(tt, build_with(&plan, &work, content(&commands), options, nil, capture = true), Error.None) {return}
		if commit {
			c.unmark_text(&commands)
		} else {
			applied, err = c.replace_ime(&commands, {}, "い😀あ", .Mark)
			if !testing.expect(tt, applied && err == .None) {return}
		}
		stamp, before := plan.revision, view(&plan)
		mark, sel, text, revision := c.marked_text_range(&commands), c.selection(&commands), c.text(&commands), c.revision(&commands)
		invalidate(&plan)
		pending: Pending_Build
		defer pending_discard(&pending)
		if !testing.expect_value(tt, stage_edited(&pending, &plan, stamp, &work, &commands, options, nil), Error.None) {return}
		pending_discard(&pending)
		state.count = 0
		if !testing.expect_value(tt, stage_edited(&pending, &plan, stamp, &work, &commands, options, nil), Error.None) {return}
		reached := state.count
		pending_discard(&pending)
		for ordinal in 1 ..= reached {
			state.count, state.fail_at = 0, ordinal
			failed := stage_edited(&pending, &plan, stamp, &work, &commands, options, nil)
			state.fail_at = 0
			if !testing.expectf(tt, failed == .Out_Of_Memory, "commit %v allocation %d of %d: %v", commit, ordinal, reached, failed) ||
			   !testing.expect(tt, pending.source == nil && plan.revision == stamp && plan.invalidated &&
				raw_data(before.rows) == raw_data(view(&plan).rows) && mark == c.marked_text_range(&commands) &&
				sel == c.selection(&commands) && text == c.text(&commands) && revision == c.revision(&commands)) {return}
		}
		fmt.printf("composition stage faults commit=%v ordinals=%d\n", commit, reached)
	}
}
