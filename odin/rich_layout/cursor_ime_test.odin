#+build darwin
#+test
package rich_layout

import "core:testing"
import r "../rich"
import c "../rich_commands"

@(test)
batch29_cursor_shape_keeps_cold_ime_bounds :: proc(tt: ^testing.T) {
	body :: "￼"
	elements := [?]r.Rich_Element{
		{id = 9, pos = 0, display = .Block, media = r.Image{"frame", ""},
		 metrics = {width = 70, height = 32}},
	}
	last := uint(len(body))
	commands: c.Rich_Commands
	if !testing.expect_value(tt, c.init(&commands, body), c.Error.None) {return}
	defer c.destroy(&commands)
	if !testing.expect_value(tt, r.store_restore(&commands.store, body, nil, nil, elements[:]), r.Error.None) {return}
	c.set_selection(&commands, {last, last})
	data := content(&commands)
	options := test_options(100)
	options.cursor = .Bar
	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, context.allocator), Error.None) {return}
	defer workspace_destroy(&work)
	owner, cold: Plan
	defer plan_destroy(&owner)
	defer plan_destroy(&cold)
	if !testing.expect_value(tt, build_with(&owner, &work, data, options, nil, capture = true), Error.None) {return}
	expect_block_end_ime(tt, &owner, last)
	invalidate(&owner)
	options.cursor = .Block
	pending: Pending_Build
	defer pending_discard(&pending)
	if !testing.expect_value(tt, stage_refreshed_commands(&pending, &owner, owner.revision, &work, &commands, options), Error.None) ||
	   !testing.expect_value(tt, pending_commit(&pending, &owner), Error.None) ||
	   !testing.expect_value(tt, build_with(&cold, &work, data, options, nil, capture = true), Error.None) {return}
	expect_block_end_ime(tt, &owner, last)
	expect_block_end_ime(tt, &cold, last)
}

@(private = "file")
expect_block_end_ime :: proc(tt: ^testing.T, plan: ^Plan, last: uint) {
	inputs := view(plan).inputs
	bounds, byte_hit := revision_ime_bounds(plan, inputs, plan.revision, {last, last})
	window, unit_hit := ime_bounds_window(plan, inputs, {1, 1}, {10, 20})
	unit, point_hit := character_index_window(plan, inputs, {408, 20}, {10, 20})
	testing.expect(tt, byte_hit && unit_hit && point_hit)
	testing.expect_value(tt, bounds, IRect{398, 0, 0, 32})
	testing.expect_value(tt, window, Rect{408, 20, 0, 32})
	testing.expect_value(tt, unit, uint(1))
}
