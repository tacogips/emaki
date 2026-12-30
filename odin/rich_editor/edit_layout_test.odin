#+build darwin
#+test
package rich_editor

import "core:slice"
import "core:testing"
import r "../rich"
import rc "../rich_commands"

@(test)
editor_edit_publication_matches_whole_build :: proc(tt: ^testing.T) {
	line :: "alpha beta gamma\n"
	text: [300 * len(line)]u8
	for i in 0 ..< 300 {copy(text[i*len(line):], line)}
	edited, whole: Fixture
	if !fixture_init(tt, &edited, string(text[:])) {return}
	defer fixture_destroy(tt, &edited)
	if !fixture_init(tt, &whole, string(text[:])) {return}
	defer fixture_destroy(tt, &whole)
	defer force_whole_edit_layout = false
	events := [?]Event{
		{kind = .Select, target = {true, {1471, 1471}}},
		{kind = .Insert, text = "q"},
		{kind = .Key, key = "backspace"},
		{kind = .Key, key = "enter"},
		{kind = .Key, key = "backspace"},
	}
	for event, i in events {
		force_whole_edit_layout = false
		if !testing.expect_value(tt, dispatch(&edited.p, event).err, Error.None) ||
		   !testing.expect_value(tt, layout(&edited.p), Error.None) {return}
		force_whole_edit_layout = true
		if !testing.expect_value(tt, dispatch(&whole.p, event).err, Error.None) ||
		   !testing.expect_value(tt, layout(&whole.p), Error.None) {return}
		a, a_ok := view(&edited.p)
		b, b_ok := view(&whole.p)
		if !testing.expect(tt, a_ok && b_ok) || !audit_view_equal(tt, a, b) ||
		   !testing.expect(tt, a.paint_reach == b.paint_reach && slice.equal(a.face_ascents, b.face_ascents)) {return}
		testing.expect_value(tt, edit_layout_count(&edited.p), u64(i))
		testing.expect_value(tt, edit_layout_count(&whole.p), u64(0))
		if i == 1 {
			for lines in edited.p.work.audit_editor_pass_lines {testing.expect(tt, lines <= 2)}
		}
	}
}

@(test)
editor_direct_command_edits_use_the_whole_build :: proc(tt: ^testing.T) {
	body :: "alpha beta gamma\nsecond line\nthird line\nfourth line"
	direct, whole: Fixture
	if !fixture_init(tt, &direct, body) {return}
	defer fixture_destroy(tt, &direct)
	if !fixture_init(tt, &whole, body) {return}
	defer fixture_destroy(tt, &whole)
	defer force_whole_edit_layout = false
	if !testing.expect(tt, direct.p.retained) {return}
	before := edit_layout_count(&direct.p)
	steps := [?]proc(c: ^rc.Rich_Commands) -> (bool, rc.Error){
		proc(c: ^rc.Rich_Commands) -> (bool, rc.Error) {return rc.insert(c, "q")},
		rc.undo,
		rc.redo,
	}
	// lifetime: both panel pointers borrow their local fixtures.
	panels := [?]^Panel{&direct.p, &whole.p}
	for step in steps {
		for panel, i in panels {
			applied, err := step(&panel.cmds)
			force_whole_edit_layout = i == 1
			if !testing.expect(tt, applied && err == .None) ||
			   !testing.expect_value(tt, layout(panel), Error.None) {return}
		}
		a, a_ok := view(&direct.p)
		b, b_ok := view(&whole.p)
		if !testing.expect(tt, a_ok && b_ok) || !audit_view_equal(tt, a, b) ||
		   !testing.expect(tt, a.paint_reach == b.paint_reach && slice.equal(a.face_ascents, b.face_ascents)) {return}
		testing.expect_value(tt, edit_layout_count(&direct.p), before)
	}
	force_whole_edit_layout = false
	if !testing.expect_value(tt, dispatch(&direct.p, Event{kind = .Insert, text = "x"}).err, Error.None) ||
	   !testing.expect_value(tt, layout(&direct.p), Error.None) {return}
	testing.expect_value(tt, edit_layout_count(&direct.p), before + 1)
}

@(test)
editor_edits_with_media_use_the_whole_build :: proc(tt: ^testing.T) {
	fixture: Fixture
	if !fixture_init(tt, &fixture, "hello world\nsecond line\nthird line") {return}
	defer fixture_destroy(tt, &fixture)
	p := &fixture.p
	media := Event{kind = .Insert_Element, media = r.Image{"a", "b"}}
	if !testing.expect_value(tt, dispatch(p, media).err, Error.None) ||
	   !testing.expect_value(tt, layout(p), Error.None) {return}
	if !testing.expect_value(tt, dispatch(p, Event{kind = .Insert, text = "x"}).err, Error.None) ||
	   !testing.expect_value(tt, layout(p), Error.None) {return}
	testing.expect_value(tt, edit_layout_count(p), u64(0))
	frozen, ok := view(p)
	testing.expect(tt, ok)
	testing.expect_value(tt, len(frozen.media), 1)
}
