#+build darwin
#+test
package rich_editor

import "core:fmt"
import "core:math/rand"
import "core:testing"
import r "../rich"
import rc "../rich_commands"

@(test)
editor_random_events_match_whole_build :: proc(tt: ^testing.T) {
	line :: "あい😀日本 alpha beta gamma delta\nshort\n\n"
	body: [40 * len(line) - 1]u8
	for i in 0 ..< 40 {copy(body[i*len(line):], line)}
	state := rand.create(19019)
	gen := rand.default_random_generator(&state)
	defer force_whole_edit_layout = false
	marks := [?]string{"あ", "あい", "", "界😀", "x", "かな\nで", "é"}
	keys := [?]string{"left", "right", "up", "down", "backspace", "delete", "enter", "home", "end", "q", "tab"}
	total, edits := 0, 0
	for seq in 0 ..< 60 {
		edited, whole: Fixture
		if !fixture_init(tt, &edited, string(body[:])) {return}
		defer fixture_destroy(tt, &edited)
		if !fixture_init(tt, &whole, string(body[:])) {return}
		defer fixture_destroy(tt, &whole)
		// lifetime: the local fixtures own the panels for this sequence.
		panels := [2]^Panel{&edited.p, &whole.p}
		for step in 0 ..< 60 {
			event: Event
			units := uint(utf16_length(rc.text(&edited.p.cmds)))
			switch rand.int_max(16, gen) {
			case 0, 1:
				a := uint(rand.int_max(int(units) + 1, gen))
				b := a if rand.int_max(2, gen) == 0 else min(units, a + uint(rand.int_max(40, gen)))
				event = {kind = .Select, target = {true, {a, b}}}
			case 2, 3, 4, 5:
				event = {kind = .Mark, text = marks[rand.int_max(len(marks), gen)]}
				if rand.int_max(4, gen) == 0 {event.relative = {true, {0, 1}}}
			case 6:
				event = {kind = .Commit, text = marks[rand.int_max(len(marks), gen)]}
			case 7:
				event = {kind = .Unmark}
			case 8:
				event = {kind = .Cancel}
			case 9:
				event = {kind = .Insert, text = marks[rand.int_max(len(marks), gen)]}
				if seq % 5 == 0 && step % 3 == 0 {
					event = {kind = .Insert_Element, media = r.Image{"synthetic", ""}}
				}
			case 10, 11:
				event = {kind = .Key, key = keys[rand.int_max(len(keys), gen)]}
				if rand.int_max(4, gen) == 0 {event.mods = {.Shift}}
			case 12:
				event = {kind = .Key, key = "z", mods = {.Command} if rand.int_max(3, gen) != 0 else {.Command, .Shift}}
			case 13:
				styles := [?]rc.Inline_Style{.Bold, .Italic, .Underline, .Strike}
				event = {kind = .Toggle_Style, style = styles[rand.int_max(len(styles), gen)]}
			case 14:
				event = {kind = .Scroll, x = 30, y = 40, dy = f64(rand.int_max(9, gen)) - 4, precise = true}
			case 15:
				event = {kind = .Down if rand.int_max(2, gen) == 0 else .Up, x = PANEL_X + f64(rand.int_max(280, gen)), y = PANEL_Y + f64(rand.int_max(90, gen))}
			}
			skip_layout := rand.int_max(5, gen) == 0
			previous := edit_layout_count(&edited.p)
			results: [2]Result
			for p, i in panels {
				force_whole_edit_layout = i == 1
				results[i] = dispatch(p, event)
				if !skip_layout {
					if !testing.expectf(tt, layout(p) == .None, "seq %d step %d panel %d kind %v: layout failed", seq, step, i, event.kind) {return}
				}
			}
			label := fmt.tprintf("seq %d step %d kind %v key %q text %q", seq, step, event.kind, event.key, event.text)
			if !testing.expectf(tt, results[0] == results[1], "%s: results differ %v %v", label, results[0], results[1]) {return}
			if !testing.expectf(tt, rc.text(owner(&edited.p)) == rc.text(owner(&whole.p)) && marked_range(&edited.p) == marked_range(&whole.p) &&
				selected_range(&edited.p) == selected_range(&whole.p), "%s: state differs", label) {return}
			if skip_layout {continue}
			a, a_ok := view(&edited.p)
			b, b_ok := view(&whole.p)
			if !testing.expectf(tt, a_ok && b_ok, "%s: no view", label) {return}
			if !audit_view_equal(tt, a, b, faces_by_value = true) || !testing.expectf(tt, a.paint_reach == b.paint_reach && edited.p.scroll_y == whole.p.scroll_y, "%s: reach or scroll", label) {
				fmt.printf("FAILED %s\n", label)
				return
			}
			if mark := marked_range(&edited.p); mark.present {
				ra, ea, oka := bounds_for_range_ex(&edited.p, mark.value)
				rb, eb, okb := bounds_for_range_ex(&whole.p, mark.value)
				if !testing.expectf(tt, ra == rb && ea == eb && oka == okb, "%s: ime bounds", label) {return}
			}
			total += 1
			if edit_layout_count(&edited.p) > previous {edits += 1}
		}
		testing.expect_value(tt, edit_layout_count(&whole.p), u64(0))
	}
	fmt.printf("Editor differential: compared layouts=%d edit-path layouts=%d\n", total, edits)
	testing.expect(tt, edits > 500)
}
