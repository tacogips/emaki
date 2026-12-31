#+build darwin
#+test
package rich_layout

import "core:fmt"
import "core:math/rand"
import "core:testing"
import c "../rich_commands"
import r "../rich"

@(test)
edited_source_previews_match_whole_layout :: proc(tt: ^testing.T) {
	state := rand.create(902117)
	gen := rand.default_random_generator(&state)
	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, context.allocator), Error.None) {return}
	defer workspace_destroy(&work)
	replacements := [?]string{"x", "", "😀", "\n", "界", " ", "\nx"}
	prefix :: "😀 preview head\n"
	middle :: "words in the source\nmore source words"
	tail :: "\npreview tail אבג 😀\nend"
	for seq in 0 ..< 64 {
		commands: c.Rich_Commands
		if !testing.expect_value(tt, c.init(&commands, prefix + middle + tail), c.Error.None) {return}
		defer c.destroy(&commands)
		_, span_err := r.add_span(&commands.store, {to = len("😀"), bold = {true, true}}, uint(len(c.text(&commands))))
		if !testing.expect_value(tt, span_err, r.Error.None) {return}
		plan: Plan
		defer plan_destroy(&plan)
		slots := [2]Line_Preview{{0, 24}, {len(prefix + middle) + 1, 40.5}}
		options := test_options(130)
		options.previews = slots[:]
		if !testing.expect_value(tt, build_commands(&plan, &work, &commands, options), Error.None) {return}
		for step in 0 ..< 5 {
			before := c.text(&commands)
			end := len(before) - len(tail)
			from := len(prefix) + rand.int_max(end - len(prefix), gen)
			for from < end && before[from] & 0xc0 == 0x80 {from += 1}
			to := from
			if step % 2 == 1 && to < end {
				to += 1
				for to < end && before[to] & 0xc0 == 0x80 {to += 1}
			}
			text := replacements[(seq + step) % len(replacements)]
			if before[from:to] == text {text = "q"}
			c.set_selection(&commands, {uint(from), uint(to)})
			changed, err := c.insert(&commands, text)
			if !testing.expect(tt, changed && err == .None) {return}
			slots[1].at = uint(len(c.text(&commands)) - len(tail) + 1)
			options.inputs.scroll_y = f32(seq % 20) * 4.25
			invalidate(&plan)
			pending: Pending_Build
			defer pending_discard(&pending)
			label := fmt.tprintf("source preview sequence %d step %d", seq, step)
			stage_err := stage_edited_commands(&pending, &plan, plan.revision, &work, &commands, options)
			if !testing.expectf(tt, stage_err == .None, "%s: edit stage returned %v", label, stage_err) {return}
			cold: Plan
			defer plan_destroy(&cold)
			if !testing.expect_value(tt, build_commands(&cold, &work, &commands, options), Error.None) {return}
			if !views_equal(tt, pending_view(&pending), view(&cold), label) {return}
			cold_work: Workspace
			if !testing.expect_value(tt, workspace_init(&cold_work, context.allocator), Error.None) {return}
			defer workspace_destroy(&cold_work)
			if !testing.expect_value(tt, build_commands(&cold, &cold_work, &commands, options), Error.None) {return}
			if !views_equal(tt, pending_view(&pending), view(&cold), label) {return}
			a, b := &pending.data.measures, &cold.data.measures
			if !testing.expectf(tt, same(a.boxes[:], b.boxes[:]) && same(a.edit.starts[:], b.edit.starts[:]) &&
				same(a.lines[:], b.lines[:]) && same(a.row_glyphs[:], b.row_glyphs[:]),
				"%s: box, line or retained glyph measurements differ", label) {return}
			if !testing.expect_value(tt, pending_commit(&pending, &plan), Error.None) {return}
		}
	}
}

@(test)
changed_source_preview_requires_whole_layout :: proc(tt: ^testing.T) {
	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, context.allocator), Error.None) {return}
	defer workspace_destroy(&work)
	for reason in ([5]string{"insert", "remove", "resize", "move", "edit preview line"}) {
		commands: c.Rich_Commands
		if !testing.expect_value(tt, c.init(&commands, "top\nsource\npreview\nend"), c.Error.None) {return}
		defer c.destroy(&commands)
		plan: Plan
		defer plan_destroy(&plan)
		slots := [2]Line_Preview{{11, 24}, {0, 15}}
		options := test_options(130)
		options.previews = slots[:1]
		if !testing.expect_value(tt, build_commands(&plan, &work, &commands, options), Error.None) {return}
		position: uint = 5
		if reason == "edit preview line" {position = 12}
		c.set_selection(&commands, {position, position})
		changed, err := c.insert(&commands, "x")
		if !testing.expect(tt, changed && err == .None) {return}
		if position < slots[0].at {slots[0].at += 1}
		switch reason {
		case "insert": options.previews = []Line_Preview{slots[1], slots[0]}
		case "remove": options.previews = nil
		case "resize": slots[0].height += 1
		case "move": slots[0].at += 1
		}
		invalidate(&plan)
		pending: Pending_Build
		defer pending_discard(&pending)
		testing.expectf(tt, stage_edited_commands(&pending, &plan, plan.revision, &work, &commands, options) == .Whole_Build,
			"%s a preview needs a whole build", reason)
	}
}
