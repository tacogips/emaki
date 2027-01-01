#+build darwin
#+test
package rich_layout

import "core:testing"
import document "../document"
import c "../rich_commands"
import r "../rich"

@(test)
edited_mixed_request_emoji_stays_local :: proc(tt: ^testing.T) {
	line :: "01234567890123456789\n"
	body: [2048 * len(line) - 1]u8
	for i in 0 ..< 2048 {copy(body[i*len(line):], line)}
	copy(body[:], "😀 bold")
	copy(body[len(line):], "plain 😀")
	commands: c.Rich_Commands
	if !testing.expect_value(tt, c.init(&commands, string(body[:])), c.Error.None) {return}
	defer c.destroy(&commands)
	_, err := r.add_span(&commands.store, {to = len("😀"), bold = {true, true}}, len(body))
	if !testing.expect_value(tt, err, r.Error.None) {return}
	check_face_edit(tt, &commands, {1024 * len(line) + 4, 1024 * len(line) + 4}, "x", local_lines = true)
}

@(test)
edited_face_table_drops_deleted_bold_line :: proc(tt: ^testing.T) {
	commands: c.Rich_Commands
	if !testing.expect_value(tt, c.init(&commands, "bold\nplain\nlast"), c.Error.None) {return}
	defer c.destroy(&commands)
	_, err := r.add_span(&commands.store, {to = len("bold"), bold = {true, true}}, len("bold\nplain\nlast"))
	if !testing.expect_value(tt, err, r.Error.None) {return}
	check_face_edit(tt, &commands, {0, len("bold\n")}, "")
}

// lifetime: the calling test owns commands until both plans are destroyed.
check_face_edit :: proc(tt: ^testing.T, commands: ^c.Rich_Commands, selection: document.Selection, replacement: string, local_lines := false) {
	work, cold: Workspace
	if !testing.expect_value(tt, workspace_init(&work, context.allocator), Error.None) {return}
	defer workspace_destroy(&work)
	if !testing.expect_value(tt, workspace_init(&cold, context.allocator), Error.None) {return}
	defer workspace_destroy(&cold)
	plan, oracle: Plan
	defer plan_destroy(&plan)
	defer plan_destroy(&oracle)
	options := test_options(540)
	if !testing.expect_value(tt, build_commands(&plan, &work, commands, options), Error.None) {return}
	c.set_selection(commands, selection)
	changed, err := c.insert(commands, replacement)
	if !testing.expect(tt, changed && err == .None) {return}
	invalidate(&plan)
	work.audit_lines = 0
	pending: Pending_Build
	defer pending_discard(&pending)
	if !testing.expect_value(tt, stage_edited_commands(&pending, &plan, plan.revision, &work, commands, options), Error.None) {return}
	if local_lines {
		testing.expect(tt, work.audit_lines > 0 && work.audit_lines <= 2)
		v := pending_view(&pending)
		shared_font := false
		for face, i in v.faces {
			for j in 0 ..< i {
				shared_font |= face == v.faces[j] && v.details[i].identity == v.details[j].identity &&
					v.details[i].origin.weight != v.details[j].origin.weight
			}
		}
		testing.expect(tt, shared_font, "both emoji requests retain the same resolved font")
	}
	if !testing.expect_value(tt, build_commands(&oracle, &cold, commands, options), Error.None) {return}
	if !views_equal(tt, pending_view(&pending), view(&oracle), "cold face table") {return}
	if !testing.expect_value(tt, build_commands(&oracle, &work, commands, options), Error.None) {return}
	views_equal(tt, pending_view(&pending), view(&oracle), "warm face table")
}
