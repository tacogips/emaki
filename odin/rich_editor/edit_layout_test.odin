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
		if !testing.expect(tt, a_ok && b_ok) || !audit_view_equal(tt, a, b, faces_by_value = true) ||
		   !testing.expect_value(tt, a.paint_reach, b.paint_reach) {return}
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
editor_media_insert_uses_whole_build :: proc(tt: ^testing.T) {
	fixture: Fixture
	if !fixture_init(tt, &fixture, "hello world\nsecond line\nthird line") {return}
	defer fixture_destroy(tt, &fixture)
	p := &fixture.p // lifetime: the fixture owns the panel.
	media := Event{kind = .Insert_Element, media = r.Image{"a", "b"}}
	if !testing.expect_value(tt, dispatch(p, media).err, Error.None) ||
	   !testing.expect_value(tt, layout(p), Error.None) {return}
	testing.expect_value(tt, edit_layout_count(p), u64(0))
	frozen, ok := view(p)
	testing.expect(tt, ok)
	testing.expect_value(tt, len(frozen.media), 1)
}

@(test)
editor_text_edit_away_from_media_matches_whole_build :: proc(tt: ^testing.T) {
	body :: "hello world\nsecond line\nthird line"
	edited, whole: Fixture
	if !fixture_init(tt, &edited, body) {return}
	defer fixture_destroy(tt, &edited)
	if !fixture_init(tt, &whole, body) {return}
	defer fixture_destroy(tt, &whole)
	defer force_whole_edit_layout = false
	// lifetime: the local fixtures own both panels.
	panels := [?]^Panel{&edited.p, &whole.p}
	events := [?]Event{
		{kind = .Insert_Element, media = r.Image{"a", "b"}},
		{kind = .Select, target = {true, {17, 17}}},
		{kind = .Insert, text = "x"},
	}
	for event, step in events {
		for panel, i in panels {
			force_whole_edit_layout = i == 1
			if !testing.expect_value(tt, dispatch(panel, event).err, Error.None) ||
			   !testing.expect_value(tt, layout(panel), Error.None) {return}
		}
		a, a_ok := view(&edited.p)
		b, b_ok := view(&whole.p)
		if !testing.expect(tt, a_ok && b_ok) || !audit_view_equal(tt, a, b, faces_by_value = true) {return}
		if !testing.expect_value(tt, edit_layout_count(&edited.p), u64(1 if step == 2 else 0)) {return}
		testing.expect_value(tt, edit_layout_count(&whole.p), u64(0))
		testing.expect_value(tt, len(a.media), 1)
	}
}

@(test)
editor_direct_selection_uses_whole_build :: proc(tt: ^testing.T) {
	fixture: Fixture
	if !fixture_init(tt, &fixture, "alpha beta gamma\nsecond line\nthird line") {return}
	defer fixture_destroy(tt, &fixture)
	p := &fixture.p
	rc.set_selection(&p.cmds, {1, 5})
	if !testing.expect_value(tt, layout(p), Error.None) {return}
	frozen, ok := view(p)
	if !testing.expect(tt, ok) {return}
	testing.expect_value(tt, frozen.inputs.selection, {1, 5})
	testing.expect_value(tt, p.work.audit_editor_pass_lines[0], 3)

	events := [?]Event{
		{kind = .Key, key = "right"},
		{kind = .Select, target = {true, {0, 3}}},
	}
	for event in events {
		if !testing.expect_value(tt, dispatch(p, event).err, Error.None) ||
		   !testing.expect_value(tt, layout(p), Error.None) {return}
		testing.expect_value(tt, p.work.audit_editor_pass_lines[0], 0)
	}
}

@(test)
editor_composition_native_line_count :: proc(tt: ^testing.T) {
	line :: "alpha beta gamma\n"
	body: [2048 * len(line) - 1]u8
	for i in 0 ..< 2048 {copy(body[i*len(line):], line)}
	fixture: Fixture
	if !fixture_init(tt, &fixture, string(body[:])) {return}
	defer fixture_destroy(tt, &fixture)
	p := &fixture.p
	events := [?]Event{
		{kind = .Select, target = {true, {5, 5}}},
		{kind = .Mark, text = "あ"},
		{kind = .Mark, text = "あい"},
		{kind = .Commit, text = "あい"},
	}
	for event, i in events {
		if !testing.expect_value(tt, dispatch(p, event).err, Error.None) ||
		   !testing.expect_value(tt, layout(p), Error.None) {return}
		if i >= 2 {
			testing.expect_value(tt, p.work.audit_editor_pass_lines[0], 1)
			testing.expect(tt, p.work.audit_editor_pass_lines[1] <= 1)
		}
	}
}

@(test)
editor_composition_publication_matches_whole_build :: proc(tt: ^testing.T) {
	line :: "あい😀日本語界かな alpha beta gamma\n"
	body: [96 * len(line) - 1]u8
	for i in 0 ..< 96 {copy(body[i*len(line):], line)}
	edited, whole: Fixture
	if !fixture_init(tt, &edited, string(body[:])) {return}
	defer fixture_destroy(tt, &edited)
	if !fixture_init(tt, &whole, string(body[:])) {return}
	defer fixture_destroy(tt, &whole)
	defer force_whole_edit_layout = false
	events := [?]Event{
		{kind = .Select, target = {true, {910, 914}}},
		{kind = .Mark, text = "あ"},
		{kind = .Mark, text = "あ😀い", relative = {true, {1, 3}}},
		{kind = .Commit, text = "あ😀い"},
		{kind = .Mark, text = "い"},
		{kind = .Mark, text = "日本\n語"},
		{kind = .Cancel},
		{kind = .Mark, text = "界"},
		{kind = .Unmark},
		{kind = .Mark, text = "かな"},
		{kind = .Insert, text = "x"},
	}
	// lifetime: both panels borrow the local fixtures for this loop.
	panels := [2]^Panel{&edited.p, &whole.p}
	for event, index in events {
		for p, i in panels {
			force_whole_edit_layout = i == 1
			if !testing.expect_value(tt, dispatch(p, event).err, Error.None) ||
			   !testing.expect_value(tt, layout(p), Error.None) {return}
		}
		a, a_ok := view(&edited.p)
		b, b_ok := view(&whole.p)
		if !testing.expect(tt, a_ok && b_ok) || !audit_view_equal(tt, a, b) ||
		   !testing.expect(tt, a.paint_reach == b.paint_reach &&
			slice.equal(a.face_ascents, b.face_ascents) && edited.p.scroll_y == whole.p.scroll_y) ||
		   !testing.expect_value(tt, edit_layout_count(&edited.p), u64(index)) ||
		   !testing.expect_value(tt, edit_layout_count(&whole.p), u64(0)) {return}
		mark := marked_range(&edited.p)
		if !testing.expect_value(tt, mark, marked_range(&whole.p)) ||
		   !testing.expect_value(tt, selected_range(&edited.p), selected_range(&whole.p)) {return}
		if mark.present {
			ra, ea, oka := bounds_for_range_ex(&edited.p, mark.value)
			rb, eb, okb := bounds_for_range_ex(&whole.p, mark.value)
			if !testing.expect(tt, ra == rb && ea == eb && oka == okb) {return}
		}
	}
}

@(test)
editor_failed_composition_uses_whole_build :: proc(tt: ^testing.T) {
	state := Fail_State{backing = context.allocator}
	f: Fixture
	if !fixture_init(tt, &f, "one line\ntwo lines\nthree lines", allocator = fail_allocator(&state)) {return}
	defer fixture_destroy(tt, &f)
	p := &f.p
	if !testing.expect_value(tt, dispatch(p, Event{kind = .Mark, text = "かな"}).err, Error.None) ||
	   !testing.expect_value(tt, layout(p), Error.None) {return}
	before := edit_layout_count(p)
	state.fail_at = state.count + 1
	result := dispatch(p, Event{kind = .Commit, text = "かな"})
	state.fail_at = 0
	if !testing.expect_value(tt, result.err, Error.Allocation) ||
	   !testing.expect(tt, !marked_range(p).present && rc.text(&p.cmds) == "one line\ntwo lines\nthree lines") ||
	   !testing.expect(tt, !p.retained) ||
	   !testing.expect_value(tt, layout(p), Error.None) {return}
	testing.expect_value(tt, edit_layout_count(p), before)
	testing.expect_value(tt, p.work.audit_editor_pass_lines[0], 3)
}
