#+build darwin
#+test
package rich_layout

import "core:fmt"
import "core:math/rand"
import "core:testing"
import r "../rich"
import c "../rich_commands"

MEDIA_EDIT_TEXT :: "before alpha beta\n￼picture alpha\nbetween gamma delta\n￼￼attachments omega\nafter eta theta"

init_media_edit_fixture :: proc(tt: ^testing.T, commands: ^c.Rich_Commands) -> bool {
	items := [?]r.Rich_Element{
		{id = 1, pos = len("before alpha beta\n"), display = .Block,
			media = r.Image{"one", ""}, metrics = {width = 60, height = 24}},
		{id = 2, pos = len("before alpha beta\n￼picture alpha\nbetween gamma delta\n"), display = .Block,
			media = r.Image{"two", ""}, metrics = {width = 70, height = 29}},
		{id = 3, pos = len("before alpha beta\n￼picture alpha\nbetween gamma delta\n￼"), display = .Block,
			media = r.Video{src = "local fixture"}, metrics = {width = 64, height = 31}},
	}
	if !testing.expect_value(tt, c.init(commands, MEDIA_EDIT_TEXT), c.Error.None) {return false}
	if !testing.expect_value(tt, r.store_restore(&commands.store, MEDIA_EDIT_TEXT, nil, nil, items[:]), r.Error.None) {
		c.destroy(commands)
		return false
	}
	return true
}

@(test)
edited_media_matches_whole_after_refresh_and_composition :: proc(tt: ^testing.T) {
	random := rand.create(20320)
	gen := rand.default_random_generator(&random)
	replacements := [?]string{"x", "界", "word", "\nz"}
	marked := [?]string{"あ", "あい", "あい"}
	steps := 0
	for sequence in 0 ..< 60 {
		commands: c.Rich_Commands
		if !init_media_edit_fixture(tt, &commands) {return}
		defer c.destroy(&commands)
		// lifetime: commands.store owns playback, and edits may retire its address.
		playback := r.playback_mut(&commands.store, 3)
		if !testing.expect(tt, playback != nil) {return}
		r.loaded(playback, 2100, 24)
		_ = r.seek(playback, 860)
		r.play(playback)
		playing := r.playback_view(playback)
		plan, cold: Plan
		defer plan_destroy(&plan)
		defer plan_destroy(&cold)
		work, oracle: Workspace
		if !testing.expect_value(tt, workspace_init(&work, context.allocator), Error.None) {return}
		defer workspace_destroy(&work)
		if !testing.expect_value(tt, workspace_init(&oracle, context.allocator), Error.None) {return}
		defer workspace_destroy(&oracle)
		options := test_options(175)
		if !testing.expect_value(tt, build_commands(&plan, &work, &commands, options), Error.None) {return}
		for event in 0 ..< 8 {
			pending: Pending_Build
			defer pending_discard(&pending)
			if event % 4 <= 1 {
				text_len := len(c.text(&commands))
				from := uint(rand.int_max(text_len, gen))
				c.set_selection(&commands, {from, min(from + uint(rand.int_max(18, gen)), uint(text_len))})
				options.inputs.scroll_y = f32(rand.int_max(90, gen)) + 0.25
				invalidate(&plan)
				if !testing.expect_value(tt, stage_refreshed_commands(&pending, &plan, plan.revision, &work, &commands, options), Error.None) ||
				   !testing.expect_value(tt, pending_commit(&pending, &plan), Error.None) {return}
			}

			if !c.marked_text_range(&commands).present {
				elements := c.elements(&commands)
				refs := plan.data.measures.lines[:]
				first := edit_line_at(refs, elements[0].pos)
				second := edit_line_at(refs, elements[1].pos)
				lines := [3]int{first - 1, second - 1, second + 1}
				start := refs[lines[(sequence + event) % len(lines)]].start
				c.set_selection(&commands, {start, start})
			}
			applied: bool
			err: c.Error
			if i := event % 4; i == 0 {
				applied, err = c.insert(&commands, replacements[rand.int_max(len(replacements), gen)])
			} else {
				mode := c.IME_Mode.Commit if i == 3 else c.IME_Mode.Mark
				applied, err = c.replace_ime(&commands, {}, marked[i-1], mode)
			}
			if !testing.expect(tt, applied && err == .None) {return}
			invalidate(&plan)
			if !testing.expectf(tt, stage_edited_commands(&pending, &plan, plan.revision, &work, &commands, options) == .None,
				"sequence %d event %d must stage an edit", sequence, event) ||
			   !testing.expect_value(tt, pending_commit(&pending, &plan), Error.None) ||
			   !testing.expect_value(tt, build_with(&cold, &oracle, content(&commands), options, nil, capture = true), Error.None) {return}
			label := fmt.tprintf("media sequence %d event %d", sequence, event)
			if !views_equal(tt, view(&plan), view(&cold), label, faces_by_value = true) ||
			   !testing.expectf(tt, same(plan.data.measures.boxes[:], cold.data.measures.boxes[:]), "%s: boxes differ", label) {
				return
			}
			for box in view(&cold).media {
				point := Point{f32(box.rect.x) + f32(box.rect.w) / 2, f32(box.rect.y) + f32(box.rect.h) / 2}
				a, a_ok := hit_test(&plan, view(&plan).inputs, point)
				b, b_ok := hit_test(&cold, view(&cold).inputs, point)
				if !testing.expectf(tt, a == b && a_ok == b_ok, "%s: media hit differs", label) {return}
			}
			left, left_ok, left_err := plan_frame(&plan, view(&plan).inputs, context.allocator)
			defer frame_destroy(&left)
			right, right_ok, right_err := plan_frame(&cold, view(&cold).inputs, context.allocator)
			defer frame_destroy(&right)
			if !testing.expectf(tt, left_ok && right_ok && left_err == .None && right_err == .None &&
				same(left.targets, right.targets), "%s: media frame targets differ", label) {return}
			// lifetime: the current command store owns the freshly borrowed playback.
			current := r.playback_mut(&commands.store, 3)
			if !testing.expect(tt, current != nil) ||
			   !testing.expect_value(tt, r.playback_view(current), playing) {return}
			steps += 1
		}
	}
	fmt.printf("Media edits compared to whole builds: %d\n", steps)
	testing.expect_value(tt, steps, 480)
}
