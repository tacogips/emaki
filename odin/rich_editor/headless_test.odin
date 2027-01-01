#+build darwin
#+test
package rich_editor

// Deterministic headless dispatch over a real CoreText layout: keys, clipboard, history,
// pointer, wheel, reveal, offsets and freshness. No window, no Metal device.

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import rc "../rich_commands"
import rl "../rich_layout"

@(test)
typing_undo_redo :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "") {return}
	defer fixture_destroy(tt, &f)
	r1 := dispatch(&f.p, key("a"))
	r2 := dispatch(&f.p, key("b"))
	testing.expect(tt, r1.handled && r1.changed && r2.changed, "typing changes the document once per key")
	testing.expect_value(tt, panel_text(&f), "ab")
	// History may coalesce adjacent typing, so undo until the text is empty (bounded).
	changed_by_undo := false
	for _ in 0 ..< 3 {
		r := dispatch(&f.p, key("z", {.Command}))
		changed_by_undo |= r.changed
	}
	testing.expect(tt, changed_by_undo, "undo changes")
	testing.expect_value(tt, panel_text(&f), "")
	changed_by_redo := false
	for _ in 0 ..< 3 {
		r := dispatch(&f.p, key("z", {.Command, .Shift}))
		changed_by_redo |= r.changed
	}
	testing.expect(tt, changed_by_redo, "redo changes")
	testing.expect_value(tt, panel_text(&f), "ab")
}

@(test)
unfocused_has_no_effect :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "abc", focused = false) {return}
	defer fixture_destroy(tt, &f)
	r := dispatch(&f.p, key("x"))
	testing.expect(tt, !r.handled && !r.changed, "unfocused key is ignored")
	r = dispatch(&f.p, Event{kind = .Mark, text = "に"})
	testing.expect(tt, !r.handled && !r.input_changed, "late native delivery is ignored")
	testing.expect_value(tt, panel_text(&f), "abc")
}

@(test)
shift_reversal_and_collapse :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "abcd") {return}
	defer fixture_destroy(tt, &f)
	dispatch(&f.p, key("end"))
	dispatch(&f.p, key("left", {.Shift}))
	dispatch(&f.p, key("left", {.Shift}))
	a, h := endpoints(&f)
	testing.expect_value(tt, a, 4)
	testing.expect_value(tt, h, 2) // reversed: head before anchor
	dispatch(&f.p, key("right", {.Shift}))
	a, h = endpoints(&f)
	testing.expect_value(tt, a, 4)
	testing.expect_value(tt, h, 3)
	dispatch(&f.p, key("left")) // collapses toward the movement
	a, h = endpoints(&f)
	testing.expect_value(tt, a, 3)
	testing.expect_value(tt, h, 3)
}

@(test)
preferred_column_and_limits :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "abcd\nx\nabcd") {return}
	defer fixture_destroy(tt, &f)
	set_sel(&f, 4, 4)
	dispatch(&f.p, key("down"))
	_, h := endpoints(&f)
	testing.expect_value(tt, h, 6) // end of the short line
	dispatch(&f.p, key("down"))
	_, h = endpoints(&f)
	testing.expect_value(tt, h, 11) // preferred column 4 is retained
	dispatch(&f.p, key("down")) // beyond the last line: document end
	_, h = endpoints(&f)
	testing.expect_value(tt, h, 11)
	dispatch(&f.p, key("home"))
	_, h = endpoints(&f)
	testing.expect_value(tt, h, 7)
	dispatch(&f.p, key("up"))
	dispatch(&f.p, key("up"))
	dispatch(&f.p, key("up")) // beyond the first line: document start
	_, h = endpoints(&f)
	testing.expect_value(tt, h, 0)
}

@(test)
emoji_deletion_and_boundaries :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "a😀日") {return}
	defer fixture_destroy(tt, &f)
	dispatch(&f.p, key("end"))
	dispatch(&f.p, key("backspace"))
	testing.expect_value(tt, panel_text(&f), "a😀")
	dispatch(&f.p, key("backspace"))
	testing.expect_value(tt, panel_text(&f), "a")
	r := dispatch(&f.p, key("home"))
	testing.expect(tt, r.handled, "home")
	r = dispatch(&f.p, key("backspace")) // a valid empty boundary cut
	testing.expect_value(tt, r.err, Error.None)
	testing.expect_value(tt, panel_text(&f), "a")
}

@(test)
readline_profile :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "foo bar_baz, qux\nnext") {return}
	defer fixture_destroy(tt, &f)
	set_sel(&f, 16, 16) // end of the first line
	dispatch(&f.p, key("w", {.Control})) // deletes the word "qux"
	testing.expect_value(tt, panel_text(&f), "foo bar_baz, \nnext")
	dispatch(&f.p, key("w", {.Control})) // skips whitespace, then the punctuation run
	testing.expect_value(tt, panel_text(&f), "foo bar_baz\nnext")
	dispatch(&f.p, key("u", {.Control})) // to the line start
	testing.expect_value(tt, panel_text(&f), "\nnext")
	set_sel(&f, 0, 0)
	dispatch(&f.p, key("k", {.Control})) // at line end: consumes the following LF
	testing.expect_value(tt, panel_text(&f), "next")
	dispatch(&f.p, key("e", {.Control}))
	_, h := endpoints(&f)
	testing.expect_value(tt, h, 4)
	dispatch(&f.p, key("a", {.Control, .Shift})) // Shift extends
	a, h2 := endpoints(&f)
	testing.expect_value(tt, a, 4)
	testing.expect_value(tt, h2, 0)
	// Control with Option is not a Readline binding: nothing inserts, nothing is handled.
	r := dispatch(&f.p, key("a", {.Control, .Option}))
	testing.expect(tt, !r.handled, "ctrl+alt passes through")
}

@(test)
unknown_shortcuts_pass_through :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "abc") {return}
	defer fixture_destroy(tt, &f)
	r := dispatch(&f.p, key("f", {.Command, .Shift}))
	testing.expect(tt, !r.handled, "Shift-Command-F has no rich action")
	r = dispatch(&f.p, key("q", {.Command}))
	testing.expect(tt, !r.handled, "unknown Command shortcut")
	r = dispatch(&f.p, key("enter", {.Command}))
	testing.expect(tt, r.handled && r.submitted && !r.changed, "Command-Enter submits")
	testing.expect_value(tt, panel_text(&f), "abc")
}

@(test)
clipboard_semantics :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "hello world") {return}
	defer fixture_destroy(tt, &f)
	m := Memory_Clip{write_ok = true, read_ok = true}
	defer delete(m.written)
	clip := mem_clipboard(&m)

	set_sel(&f, 6, 11)
	r := dispatch(&f.p, key("c", {.Command}), clip)
	testing.expect(tt, r.handled && !r.changed && r.err == .None, "copy")
	testing.expect_value(tt, m.written, "world")

	m.write_ok = false // failed cut: the external write fails, nothing is deleted
	r = dispatch(&f.p, key("x", {.Command}), clip)
	testing.expect_value(tt, r.err, Error.Clipboard)
	testing.expect_value(tt, panel_text(&f), "hello world")

	m.write_ok = true
	r = dispatch(&f.p, key("x", {.Command}), clip)
	testing.expect(tt, r.changed, "cut deletes after the write")
	testing.expect_value(tt, panel_text(&f), "hello ")

	m.present = false // text unavailable: nothing happens
	r = dispatch(&f.p, key("v", {.Command}), clip)
	testing.expect(tt, r.err == .None && !r.changed, "missing text does nothing")

	m.read_ok = false // failed access leaves commands unchanged
	r = dispatch(&f.p, key("v", {.Command}), clip)
	testing.expect_value(tt, r.err, Error.Clipboard)
	m.read_ok = true

	m.present = true
	m.value = "\xff\xfe" // invalid UTF-8
	r = dispatch(&f.p, key("v", {.Command}), clip)
	testing.expect_value(tt, r.err, Error.Clipboard)
	testing.expect_value(tt, panel_text(&f), "hello ")

	m.value = "日本"
	r = dispatch(&f.p, key("v", {.Command}), clip)
	testing.expect(tt, r.changed, "paste")
	testing.expect_value(tt, panel_text(&f), "hello 日本")

	set_sel(&f, 0, 5)
	m.value = "" // a present empty string is a deletion of the selection
	r = dispatch(&f.p, key("v", {.Command}), clip)
	testing.expect(tt, r.changed, "present empty paste replaces the selection")
	testing.expect_value(tt, panel_text(&f), " 日本")
}

@(test)
offset_queries :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "A😀日") {return}
	defer fixture_destroy(tt, &f)
	testing.expect_value(tt, length_utf16(&f.p), 4)
	set_sel(&f, 5, 1) // reversed selection stays directed
	sel := selected_range(&f.p)
	testing.expect_value(tt, sel.from, 1)
	testing.expect_value(tt, sel.to, 3)
	got, actual := text_for_range(&f.p, rc.UTF16_Range{2, 4}) // interior of the pair floors
	testing.expect_value(tt, got, "😀日")
	testing.expect_value(tt, actual, rc.UTF16_Range{1, 4})
	got, actual = text_for_range(&f.p, rc.UTF16_Range{3, 1}) // reversed end raised to start
	testing.expect_value(tt, got, "")
	got, actual = text_for_range(&f.p, rc.UTF16_Range{0, max(uint)})
	testing.expect_value(tt, got, "A😀日")
	testing.expect_value(tt, actual, rc.UTF16_Range{0, 4})
	bounds, ok := bounds_for_range(&f.p, rc.UTF16_Range{3, 1})
	testing.expect(tt, !ok, "reversed bounds are rejected")
	_ = bounds

	text := "A😀日"
	prefixes := scalar_prefix_bytes(text)
	for off in prefixes {
		testing.expect_value(tt, rc.byte_to_utf16(text, off), oracle_units(text, off))
		testing.expect_value(tt, rc.utf16_to_byte(text, oracle_units(text, off)), off)
	}
}

@(test)
native_range_checks :: proc(tt: ^testing.T) {
	text := "A😀日"
	_, err := checked_native_range(text, NOT_FOUND, 0)
	testing.expect_value(tt, err, Range_Error.Missing)
	_, err = checked_native_range(text, max(uint) - 1, 5)
	testing.expect_value(tt, err, Range_Error.Wrap)
	_, err = checked_native_range(text, 0, 5)
	testing.expect_value(tt, err, Range_Error.Bounds)
	_, err = checked_native_range(text, 2, 1) // inside the surrogate pair
	testing.expect_value(tt, err, Range_Error.Cut)
	r, e2 := checked_native_range(text, 1, 3)
	testing.expect_value(tt, e2, Range_Error.None)
	testing.expect_value(tt, r, rc.UTF16_Range{1, 4})
	testing.expect_value(tt, utf16_length(""), 0)
	testing.expect_value(tt, utf16_length("é"), 2) // combining text counts scalars
}

@(test)
projection_translation :: proc(tt: ^testing.T) {
	text := "first\n日本語 line😀\nlast"
	head := uint(len("first\n") + len("日本"))
	p := project(text, head)
	testing.expect_value(tt, projection_text(text, p), "日本語 line😀")
	local, ok := document_to_local(p, head)
	testing.expect(tt, ok, "head is inside")
	back, ok2 := local_to_document(p, local)
	testing.expect(tt, ok2 && back == head, "round trip")
	_, ok = document_to_local(p, 0)
	testing.expect(tt, !ok, "offsets outside the line are not representable")
	_, ok2 = local_to_document(p, uint(len(projection_text(text, p))) + 1)
	testing.expect(tt, !ok2, "overshoot is rejected")
}

@(test)
click_drag_and_release :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "hello world\nsecond line here") {return}
	defer fixture_destroy(tt, &f)
	p5, ok := point_of_units(&f, 5, 6)
	testing.expect(tt, ok, "unit 5 is visible")
	r := dispatch(&f.p, Event{kind = .Down, x = f64(p5.x), y = f64(p5.y)})
	testing.expect(tt, r.handled && r.selection_changed, "down selects")
	a, h := endpoints(&f)
	testing.expect(tt, a == h && a >= 5 && a <= 6, "ordinary click collapses")
	testing.expect(tt, state(&f.p).dragging, "capture after a hit")

	testing.expect_value(tt, layout(&f.p), Error.None) // the selection change made the plan stale
	p2, ok2 := point_of_units(&f, 15, 16)
	testing.expect(tt, ok2, "unit 15 is visible")
	if !ok2 {
		return
	}
	dispatch(&f.p, Event{kind = .Drag, x = f64(p2.x), y = f64(p2.y)})
	a2, h2 := endpoints(&f)
	testing.expect_value(tt, a2, a) // the anchor is retained
	testing.expect(tt, h2 > a2, "head follows the drag")

	before := h2
	dispatch(&f.p, Event{kind = .Drag, x = 5000, y = 5000}) // a miss changes nothing
	_, h3 := endpoints(&f)
	testing.expect_value(tt, h3, before)

	dispatch(&f.p, Event{kind = .Up, x = 5000, y = 5000}) // release outside always releases
	testing.expect(tt, !state(&f.p).dragging, "released")

	// Shift retains the old anchor.
	dispatch(&f.p, Event{kind = .Down, x = f64(p5.x), y = f64(p5.y), mods = {.Shift}})
	a4, _ := endpoints(&f)
	testing.expect_value(tt, a4, a)
}

@(test)
unfocused_down_requests_focus :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "hello", focused = false) {return}
	defer fixture_destroy(tt, &f)
	r := dispatch(&f.p, Event{kind = .Down, x = PANEL_X + 20, y = PANEL_Y + 5})
	testing.expect(tt, r.request_focus && r.handled, "an inside unfocused primary down requests focus")
	testing.expect(tt, !state(&f.p).dragging, "no capture before focus is granted")
	r = dispatch(&f.p, Event{kind = .Down, x = 5, y = 5})
	testing.expect(tt, !r.request_focus && !r.handled, "outside the panel nothing happens")
	r = dispatch(&f.p, Event{kind = .Scroll, x = PANEL_X + 20, y = PANEL_Y + 5, dy = 3, precise = true})
	testing.expect(tt, !r.request_focus, "scroll never steals focus")
}

@(test)
focus_loss_releases_capture_and_composition :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "ab") {return}
	defer fixture_destroy(tt, &f)
	set_sel(&f, 2, 2)
	r := dispatch(&f.p, Event{kind = .Mark, text = "に"})
	testing.expect(tt, r.err == .None && r.input_changed, "mark")
	testing.expect(tt, marked_range(&f.p).present, "composing")
	f.p.dragging = true
	res := configure(&f.p, test_viewport(1, false), f.style)
	testing.expect(tt, res.input_changed, "focus loss invalidates input")
	testing.expect(tt, !marked_range(&f.p).present, "composition ended")
	testing.expect(tt, !state(&f.p).dragging, "capture released")
	testing.expect_value(tt, panel_text(&f), "abに") // ended by unmarking, not by deleting
	r = dispatch(&f.p, Event{kind = .Commit, text = "x"})
	testing.expect(tt, !r.handled, "late delivery after blur is ignored")
}

@(test)
japanese_composition_one_history_edit :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "a😀b") {return}
	defer fixture_destroy(tt, &f)
	set_sel(&f, 5, 5) // after the emoji, before b
	before := state(&f.p).history
	dispatch(&f.p, Event{kind = .Mark, text = "に"})
	dispatch(&f.p, Event{kind = .Mark, text = "にほん", relative = rc.Optional_Range{true, rc.UTF16_Range{1, 2}}})
	testing.expect_value(tt, panel_text(&f), "a😀にほんb")
	testing.expect_value(tt, state(&f.p).history, before) // committed history untouched while composing
	sel := selected_range(&f.p)
	testing.expect_value(tt, sel, rc.UTF16_Range{4, 5}) // select within the marked text
	m := marked_range(&f.p)
	testing.expect(tt, m.present && m.value == rc.UTF16_Range{3, 6}, "marked range")

	r := dispatch(&f.p, Event{kind = .Commit, text = "日本"})
	testing.expect(tt, r.changed && r.err == .None, "commit")
	testing.expect_value(tt, panel_text(&f), "a😀日本b")
	testing.expect_value(tt, state(&f.p).history.undo, before.undo + 1) // one undoable edit
	testing.expect(tt, !marked_range(&f.p).present, "composition ended")

	dispatch(&f.p, key("z", {.Command}))
	testing.expect_value(tt, panel_text(&f), "a😀b")
	dispatch(&f.p, key("z", {.Command, .Shift}))
	testing.expect_value(tt, panel_text(&f), "a😀日本b")
}

@(test)
composition_cancel_and_unmark :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "xyz") {return}
	defer fixture_destroy(tt, &f)
	set_sel(&f, 3, 1) // reversed selection over "yz"
	dispatch(&f.p, Event{kind = .Mark, text = "か"})
	testing.expect_value(tt, panel_text(&f), "xか")
	r := dispatch(&f.p, Event{kind = .Cancel})
	testing.expect(tt, r.input_changed && r.changed, "cancel restores")
	testing.expect_value(tt, panel_text(&f), "xyz")
	a, h := endpoints(&f)
	testing.expect(tt, a == 3 && h == 1, "directed selection restored exactly")
	testing.expect_value(tt, state(&f.p).history.undo, 0) // no history, no redo loss

	r = dispatch(&f.p, Event{kind = .Cancel}) // inert without a mark
	testing.expect(tt, r.handled && !r.changed, "cancel without a mark is inert")

	dispatch(&f.p, Event{kind = .Mark, text = "か"})
	dispatch(&f.p, Event{kind = .Unmark})
	testing.expect_value(tt, panel_text(&f), "xか")
	testing.expect_value(tt, state(&f.p).history.undo, 1)

	// An empty mark accepts the deletion.
	set_sel(&f, 0, 1)
	dispatch(&f.p, Event{kind = .Mark, text = "q"})
	dispatch(&f.p, Event{kind = .Mark, text = ""})
	testing.expect_value(tt, panel_text(&f), "か")
	testing.expect(tt, !marked_range(&f.p).present, "ended")
}

@(test)
explicit_mark_targets :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "ab") {return}
	defer fixture_destroy(tt, &f)
	set_sel(&f, 2, 2)
	dispatch(&f.p, Event{kind = .Mark, text = "かな"})
	// An explicit replacement inside the interval is applied to the preview: the mark covers
	// only the new text, as in a gekko/ime session.
	dispatch(&f.p, Event{kind = .Mark, text = "X", target = rc.Optional_Range{true, rc.UTF16_Range{3, 4}}})
	testing.expect_value(tt, panel_text(&f), "abかX")
	m := marked_range(&f.p)
	testing.expect(tt, m.present && m.value == rc.UTF16_Range{3, 4}, "mark covers the new text only")
	// A target beyond the interval ends the old composition first.
	dispatch(&f.p, Event{kind = .Mark, text = "Z", target = rc.Optional_Range{true, rc.UTF16_Range{0, 1}}})
	testing.expect_value(tt, panel_text(&f), "ZbかX")
	testing.expect_value(tt, state(&f.p).history.undo, 1) // the first composition was accepted
}

@(test)
wheel_scroll_and_reveal :: proc(tt: ^testing.T) {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	for i in 0 ..< 60 {
		strings.write_string(&b, "line\n")
		_ = i
	}
	f: Fixture
	if !fixture_init(tt, &f, strings.to_string(b)) {return}
	defer fixture_destroy(tt, &f)
	inside := [2]f64{PANEL_X + 20, PANEL_Y + 20}
	r := dispatch(&f.p, Event{kind = .Scroll, x = inside.x, y = inside.y, dy = -30, precise = true})
	testing.expect(tt, r.handled && r.redraw, "wheel scrolls")
	testing.expect_value(tt, state(&f.p).scroll_y, 30)
	r = dispatch(&f.p, Event{kind = .Scroll, x = inside.x, y = inside.y, dy = -2, precise = false}) // 2 lines of 20
	testing.expect_value(tt, state(&f.p).scroll_y, 70)
	dispatch(&f.p, Event{kind = .Scroll, x = inside.x, y = inside.y, dy = 1e9, precise = true})
	testing.expect_value(tt, state(&f.p).scroll_y, 0) // clamped to the top
	dispatch(&f.p, Event{kind = .Scroll, x = inside.x, y = inside.y, dy = -1e9, precise = true})
	maxy := state(&f.p).scroll_y
	testing.expect(tt, maxy > 0, "clamped to the maximum")
	dispatch(&f.p, Event{kind = .Scroll, x = 1, y = 1, dy = 50, precise = true}) // outside the panel
	testing.expect_value(tt, state(&f.p).scroll_y, maxy)

	// Editing reveals the head.
	dispatch(&f.p, Event{kind = .Scroll, x = inside.x, y = inside.y, dy = 1e9, precise = true})
	dispatch(&f.p, key("a", {.Command}))
	dispatch(&f.p, key("right")) // collapses at the end
	dispatch(&f.p, key("x"))
	testing.expect_value(tt, layout(&f.p), Error.None)
	testing.expect(tt, state(&f.p).scroll_y > 0, "the caret row is revealed")
	st := state(&f.p)
	testing.expect(tt, st.current, "layout is current after reveal")
}

@(test)
stale_geometry_misses :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "hello world") {return}
	defer fixture_destroy(tt, &f)
	_, ok := bounds_for_range(&f.p, rc.UTF16_Range{0, 1})
	testing.expect(tt, ok, "current layout answers")
	_, vok := view(&f.p)
	testing.expect(tt, vok, "view is current")

	check_miss :: proc(tt: ^testing.T, f: ^Fixture, what: string) {
		_, bok := bounds_for_range(&f.p, rc.UTF16_Range{0, 1})
		_, vok := view(&f.p)
		_, cok := character_index(&f.p, {PANEL_X + 5, PANEL_Y + 5})
		testing.expectf(tt, !bok && !vok && !cok, "%s: queries must miss before the rebuild", what)
		testing.expect_value(tt, layout(&f.p), Error.None)
		_, bok = bounds_for_range(&f.p, rc.UTF16_Range{0, 1})
		testing.expectf(tt, bok, "%s: queries answer after the rebuild", what)
	}

	dispatch(&f.p, key("right")) // selection change
	check_miss(tt, &f, "selection")
	dispatch(&f.p, Event{kind = .Align, align = .Center})
	check_miss(tt, &f, "alignment-only change")
	vp := test_viewport(1)
	vp.bounds.x += 3 // origin-only move
	configure(&f.p, vp, f.style)
	check_miss(tt, &f, "origin move")
	configure(&f.p, test_viewport(2), f.style) // scale swap
	check_miss(tt, &f, "scale swap")
	vp = test_viewport(2, true, 250, 90) // resize
	configure(&f.p, vp, f.style)
	check_miss(tt, &f, "resize")
	dispatch(&f.p, Event{kind = .Invalidate})
	check_miss(tt, &f, "media invalidation")
}

@(test)
caret_bounds_follow_origin_and_scale :: proc(tt: ^testing.T) {
	for scale in ([2]f64{1, 2}) {
		f: Fixture
		if !fixture_init(tt, &f, "abc", scale) {
			return
		}
		r, ok := bounds_for_range(&f.p, rc.UTF16_Range{0, 0})
		testing.expect(tt, ok, "caret bounds")
		testing.expect(tt, r.x >= f32(PANEL_X) && r.y >= f32(PANEL_Y), "window points include the panel offset")
		testing.expect(tt, r.y < f32(PANEL_Y + 100), "inside the panel")
		fixture_destroy(tt, &f)
	}
}

@(test)
frame_finished_semantics :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "abc") {return}
	defer fixture_destroy(tt, &f)
	gen := state(&f.p).generation
	testing.expect(tt, state(&f.p).dirty, "damage exists")
	dispatch(&f.p, key("x")) // newer damage
	newer := state(&f.p).generation
	testing.expect(tt, newer > gen, "generation advanced")
	testing.expect_value(tt, frame_finished(&f.p, gen, true), Error.Stale)
	testing.expect(tt, state(&f.p).dirty, "stale success does not clear newer damage")
	testing.expect_value(tt, frame_finished(&f.p, newer, false), Error.None)
	testing.expect(tt, state(&f.p).dirty, "failure retains damage")
	testing.expect_value(tt, frame_finished(&f.p, newer, true), Error.None)
	testing.expect(tt, !state(&f.p).dirty, "matching success clears damage")
	testing.expect_value(tt, frame_finished(&f.p, newer + 5, true), Error.Invalid)
}

@(test)
reentrant_and_closed :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "abc") {return}
	f.p.busy = 1 // as if inside a callback
	r := dispatch(&f.p, key("x"))
	testing.expect_value(tt, r.err, Error.Busy)
	testing.expect_value(tt, destroy(&f.p), Error.Busy)
	testing.expect_value(tt, layout(&f.p), Error.Busy)
	f.p.busy = 0
	fixture_destroy(tt, &f)
	r = dispatch(&f.p, key("x"))
	testing.expect_value(tt, r.err, Error.Closed)
}

@(test)
allocation_failure_is_clean :: proc(tt: ^testing.T) {
	// Fail the nth allocation across init, configure, layout and dispatch. Every outcome must
	// leave nothing allocated once the panel is destroyed (the test allocator tracks leaks).
	style, ok := test_style(tt)
	if !ok {
		return
	}
	for n in 1 ..= 60 {
		fs := Fail_State{backing = context.allocator, fail_at = n}
		p: Panel
		if init(&p, "a😀b\nline", nil, style, fail_allocator(&fs)) == .None {
			configure(&p, test_viewport(1), style)
			_ = layout(&p)
			dispatch(&p, key("x"))
			dispatch(&p, Event{kind = .Mark, text = "に"})
			_ = layout(&p)
			dispatch(&p, Event{kind = .Commit, text = "日"})
			_ = layout(&p)
			testing.expect_value(tt, destroy(&p), Error.None)
		}
	}
}

@(test)
repeated_lifecycle_is_leak_free :: proc(tt: ^testing.T) {
	for _ in 0 ..< 8 {
		f: Fixture
		if !fixture_init(tt, &f, "日本語 text\nmore") {
			return
		}
		dispatch(&f.p, key("x"))
		dispatch(&f.p, Event{kind = .Mark, text = "に"})
		dispatch(&f.p, Event{kind = .Unmark})
		_ = layout(&f.p)
		fixture_destroy(tt, &f)
	}
}

@(test)
format_keys_preserve_directed_selection :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "a日本😀z") {return}
	defer fixture_destroy(tt, &f)
	last := uint(len("a日本😀"))
	set_sel(&f, last, 1)
	for ev in ([]Event{key("B", {.Command}), key("i", {.Command}), key("u", {.Command}), key("X", {.Command, .Shift})}) {
		result := dispatch(&f.p, ev)
		if !testing.expect(tt, result.handled && result.changed && result.redraw && result.err == .None) {return}
		a, h := endpoints(&f)
		testing.expect(tt, a == last && h == 1 && !result.selection_changed)
	}
	spans := rc.spans(&f.p.cmds)
	if !testing.expect_value(tt, len(spans), 4) {return}
	for span in spans {testing.expect(tt, span.from == 1 && span.to == last)}
	testing.expect(tt, spans[0].bold.value && spans[1].italic.value && spans[2].underline.value && spans[3].strike.value)
	testing.expect(tt, dispatch(&f.p, key("z", {.Command})).changed)
	testing.expect_value(tt, len(rc.spans(&f.p.cmds)), 3)
	set_sel(&f, 1, 1)
	empty := dispatch(&f.p, key("b", {.Command}))
	testing.expect(tt, empty.handled && !empty.changed)
	testing.expect(tt, dispatch(&f.p, key("z", {.Command, .Shift})).changed)
	testing.expect_value(tt, len(rc.spans(&f.p.cmds)), 4)
	for ev in ([]Event{key("b", {.Command, .Option}), key("i", {.Command, .Shift}), key("u", {.Command, .Control}), key("x", {.Command, .Shift, .Option})}) {
		testing.expect(tt, !dispatch(&f.p, ev).handled)
	}
	testing.expect_value(tt, panel_text(&f), "a日本😀z")
}

@(test)
source_save_respects_focus_and_composition :: proc(tt:^testing.T) {
	style,ok := test_style(tt)
	if !ok {return}
	p: Panel
	if !testing.expect_value(tt,init_source(&p,"本文",style),Error.None) {return}
	defer destroy(&p)
	save := key("s",{.Command})
	testing.expect(tt,!dispatch(&p,save).handled)
	testing.expect_value(tt,configure(&p,test_viewport(1),style).err,Error.None)
	for name in ([2]string{"s","enter"}) {
		r := dispatch(&p,key(name,{.Command}))
		testing.expect(tt,r.handled && r.submitted && !r.changed)
		testing.expect(tt,!dispatch(&p,key(name,{.Command,.Shift})).handled)
	}
	_ = dispatch(&p,key("a",{.Command}))
	for name in ([3]string{"b","i","u"}) {
		r := dispatch(&p,key(name,{.Command}))
		testing.expect(tt,r.handled && !r.changed && !r.submitted)
	}
	testing.expect(tt,len(rc.spans(&p.cmds)) == 0)
	for name in ([2]string{"s", "enter"}) {
		_ = dispatch(&p, key("a", {.Command}))
		word := "かな" if name == "s" else "かに"
		_ = dispatch(&p, {kind = .Mark, text = word, relative = {true, {0, 1}}})
		testing.expect(tt, marked_range(&p).present)
		r := dispatch(&p, key(name, {.Command}))
		testing.expect(tt, r.handled && r.submitted && r.changed && !marked_range(&p).present)
		testing.expect_value(tt, rc.text(&p.cmds), word)
		selection := rc.selection(&p.cmds)
		testing.expect(tt, selection.anchor == uint(len(word)) && selection.head == selection.anchor)
	}
	testing.expect(tt, dispatch(&p, save).submitted)
}

@(test)
rich_save_commits_composition :: proc(t: ^testing.T) {
	style, ok := test_style(t)
	if !ok {return}
	p: Panel
	if !testing.expect_value(t, init(&p, "本文", nil, style), Error.None) {return}
	defer destroy(&p)
	p.save_shortcut = true
	testing.expect_value(t, configure(&p, test_viewport(1), style).err, Error.None)
	_ = dispatch(&p, key("a", {.Command}))
	testing.expect(t, dispatch(&p, key("b", {.Command})).changed)
	testing.expect(t, len(rc.spans(&p.cmds)) > 0)
	for name in ([2]string{"s", "enter"}) {
		_ = dispatch(&p, key("a", {.Command}))
		word := "入力" if name == "s" else "保存"
		_ = dispatch(&p, {kind = .Mark, text = word, relative = {true, {0, 1}}})
		testing.expect(t, marked_range(&p).present)
		r := dispatch(&p, key(name, {.Command}))
		testing.expect(t, r.handled && r.submitted && r.changed && !marked_range(&p).present)
		testing.expect_value(t, rc.text(&p.cmds), word)
		selection := rc.selection(&p.cmds)
		testing.expect(t, selection.anchor == uint(len(word)) && selection.head == selection.anchor)
	}
	save := dispatch(&p, key("s", {.Command}))
	testing.expect(t, save.submitted && !save.changed && len(rc.spans(&p.cmds)) > 0)
}

// Fail the probe setup if a builder cannot store the entire fixture.
audit_write :: proc(tt: ^testing.T, b: ^strings.Builder, value: string) -> bool {
 n, err := strings.write_string(b, value)
 return testing.expect(tt, err == nil && n == len(value), "fixture write failed")
}



@(test)
audit_scroll_height_index :: proc(tt: ^testing.T) {
 b := strings.builder_make()
 defer strings.builder_destroy(&b)
 for i in 0 ..< 128 {
  if i > 0 && !audit_write(tt, &b, "\n") {return}
  if !audit_write(tt, &b, "line") {return}
 }
 f: Fixture
 if !fixture_init(tt, &f, strings.to_string(b)) {return}
 defer fixture_destroy(tt, &f)
 v, fresh := view(&f.p)
 testing.expect(tt, fresh)
 reference: f32
 for i in 0 ..< 64 {
  f.p.work.audit_height_visits += 1
  reference += rl.line_height(v, i)
 }
 expected, target: f32
 for i in 0 ..< rl.line_count(v) {
  testing.expect_value(tt, rl.line_top(v, i), expected)
  if i == 64 {target = expected}
  expected += rl.line_height(v, i)
 }
 testing.expect_value(tt, v.total_height, expected)
 testing.expect_value(tt, f.p.work.audit_height_visits, 64)
 testing.expect_value(tt, reference, target)
 f.p.work.audit_height_visits = 0
 f.p.work.audit_height_index_reads = 0
 testing.expect_value(tt, scroll_to_line(&f.p, 64), Error.None)
 testing.expect_value(tt, state(&f.p).scroll_y, target)
 testing.expect_value(tt, f.p.work.audit_height_visits, 0)
 testing.expect_value(tt, f.p.work.audit_height_index_reads, 1)
}

@(test)
audit_corrective_publication_is_atomic :: proc(tt: ^testing.T) {
 b := strings.builder_make()
 defer strings.builder_destroy(&b)
 for i in 0 ..< 64 {
  if i > 0 && !audit_write(tt, &b, "\n") {return}
  if !audit_write(tt, &b, "line") {return}
 }
 for case_index in 0 ..< 2 {
  cold := case_index == 1
  f: Fixture
  if !fixture_init(tt, &f, strings.to_string(b)) {return}
  dispatch(&f.p, key("a", {.Command}))
  testing.expect_value(tt, layout(&f.p), Error.None)
  before := f.p.plan.revision
  old_scroll := state(&f.p).scroll_y
  f.p.work.audit_passes, f.p.work.audit_bytes, f.p.work.audit_decodes, f.p.work.audit_tables = 0, 0, 0, 0
  if cold {
   invalidated := dispatch(&f.p, Event{kind = .Invalidate})
   testing.expect(tt, invalidated.handled)
   _, fresh := view(&f.p)
   testing.expect(tt, !fresh)
  }
  moved := dispatch(&f.p, key("right"))
  a, h := endpoints(&f)
  testing.expect(tt, moved.handled && a == uint(len(strings.to_string(b))) && h == a)
  _, fresh := view(&f.p)
  testing.expect(tt, !fresh)
  testing.expect_value(tt, layout(&f.p), Error.None)
  testing.expect(tt, state(&f.p).scroll_y > old_scroll)
  testing.expect_value(tt, f.p.plan.revision, before + 1)
  testing.expect_value(tt, f.p.work.audit_passes, 2)
  fmt.printf("correction cold=%v passes=%d copied=%d decoded=%d tables=%d\n", cold, f.p.work.audit_passes, f.p.work.audit_bytes, f.p.work.audit_decodes, f.p.work.audit_tables)
  if cold {
   testing.expect_value(tt, f.p.work.audit_bytes, len(strings.to_string(b)))
   testing.expect_value(tt, f.p.work.audit_decodes, len(strings.to_string(b)))
   testing.expect_value(tt, f.p.work.audit_tables, 2)
  } else {
   testing.expect_value(tt, f.p.work.audit_bytes, 0)
   testing.expect_value(tt, f.p.work.audit_decodes, 0)
   testing.expect_value(tt, f.p.work.audit_tables, 0)
  }
  fixture_destroy(tt, &f)
 }
}


@(test)
audit_retained_selection_and_scroll :: proc(tt: ^testing.T) {
 for count in ([2]int{32, 2048}) {
  b := strings.builder_make()
  for i in 0 ..< count {
   if i > 0 && !audit_write(tt, &b, "\n") {strings.builder_destroy(&b); return}
   if !audit_write(tt, &b, "line") {strings.builder_destroy(&b); return}
  }
  f: Fixture
  if !fixture_init(tt, &f, strings.to_string(b)) {strings.builder_destroy(&b); return}
  length := uint(len(strings.to_string(b)))
  // The offset the previous event must have left, starting at the top.
  offset: f32
  for action in 0 ..< 4 {
   if action == 1 {
    select_stamp := f.p.plan.revision
    f.p.work.audit_bytes, f.p.work.audit_decodes, f.p.work.audit_lines, f.p.work.audit_passes, f.p.work.audit_tables = 0, 0, 0, 0, 0
    testing.expect(tt, dispatch(&f.p, key("a", {.Command})).handled)
    a, h := endpoints(&f)
    testing.expect(tt, a == 0 && h == uint(len(panel_text(&f))))
    _, select_fresh := view(&f.p)
    testing.expect(tt, !select_fresh)
    testing.expect_value(tt, layout(&f.p), Error.None)
    _, select_current := view(&f.p)
    testing.expect(tt, select_current)
    testing.expect_value(tt, f.p.plan.revision, select_stamp + 1)
    testing.expect_value(tt, state(&f.p).scroll_y, 2.5)
    offset = audit_matches_cold(tt, &f, 0, length, offset, false)
    fmt.printf("warm lines=%d action=select-all passes=%d copied=%d decoded=%d layouts=%d tables=%d\n", count, f.p.work.audit_passes, f.p.work.audit_bytes, f.p.work.audit_decodes, f.p.work.audit_lines, f.p.work.audit_tables)
    testing.expect_value(tt, f.p.work.audit_passes, 1)
    testing.expect_value(tt, f.p.work.audit_bytes, 0)
    testing.expect_value(tt, f.p.work.audit_decodes, 0)
    testing.expect_value(tt, f.p.work.audit_lines, 0)
    testing.expect_value(tt, f.p.work.audit_tables, 0)
   }
   if action == 3 {
    dispatch(&f.p, key("left"))
    testing.expect_value(tt, layout(&f.p), Error.None)
    offset = audit_matches_cold(tt, &f, length - 1, length - 1, offset, true)
   }
   _, before := endpoints(&f)
   stamp := f.p.plan.revision
   // lifetime: the frame owns its targets beyond the publication it read.
   held, held_present, held_err := plan_frame(&f.p)
   defer rl.frame_destroy(&held)
   testing.expect(tt, held_present && held_err == .None)
   // lifetime: an independent copy of the held targets, freed with this action.
   held_copy, held_copied := audit_copy_targets(held.targets, context.allocator)
   defer delete(held_copy)
   if !testing.expect(tt, held_copied) {
    fixture_destroy(tt, &f)
    strings.builder_destroy(&b)
    return
   }
   scroll := state(&f.p).scroll_y
   f.p.work.audit_bytes, f.p.work.audit_decodes, f.p.work.audit_lines, f.p.work.audit_passes, f.p.work.audit_tables = 0, 0, 0, 0, 0
   r: Result
   switch action {
   case 0: r = dispatch(&f.p, Event{kind = .Scroll, x = PANEL_X + 20, y = PANEL_Y + 20, dy = -2.5, precise = true})
   case 1: r = dispatch(&f.p, key("right"))
   case 2: r = dispatch(&f.p, key("left", {.Shift}))
   case 3: r = dispatch(&f.p, key("left"))
   }
   a, h := endpoints(&f)
   testing.expect(tt, r.handled)
   switch action {
   case 0: testing.expect_value(tt, state(&f.p).scroll_y, 2.5)
   case 1: testing.expect(tt, a == uint(len(panel_text(&f))) && h == a)
   case 2: testing.expect(tt, a > h)
   case 3: testing.expect(tt, before > 0 && a == before - 1 && h == a)
   }
   _, fresh := view(&f.p)
   testing.expect(tt, !fresh)
   _, revoked_text := line_text(&f.p, stamp, 0)
   testing.expect(tt, !revoked_text)
   testing.expect_value(tt, layout(&f.p), Error.None)
   testing.expect(tt, state(&f.p).current)
   testing.expect_value(tt, f.p.plan.revision, stamp + 1)
   _, old_text := line_text(&f.p, stamp, 0)
   testing.expect(tt, !old_text && slice.equal(held.targets, held_copy))
   if action == 2 || action == 3 {
    testing.expect_value(tt, state(&f.p).scroll_y, scroll)
    testing.expect_value(tt, f.p.work.audit_lines, 0)
   }
   if action == 1 {
    testing.expect_value(tt, f.p.work.audit_editor_pass_lines[0], 0)
    testing.expect(tt, f.p.work.audit_lines <= count)
   }
   if action == 1 {testing.expect(tt, state(&f.p).scroll_y > 2.5)}
   fmt.printf("warm lines=%d action=%d passes=%d copied=%d decoded=%d layouts=%d per-pass=%v tables=%d\n", count, action, f.p.work.audit_passes, f.p.work.audit_bytes, f.p.work.audit_decodes, f.p.work.audit_lines, f.p.work.audit_editor_pass_lines, f.p.work.audit_tables)
   testing.expect_value(tt, f.p.work.audit_passes, 2 if action == 1 else 1)
   switch action {
   case 0: offset = audit_matches_cold(tt, &f, 0, 0, offset + 2.5, false)
   case 1: offset = audit_matches_cold(tt, &f, length, length, offset, true)
   case 2: offset = audit_matches_cold(tt, &f, length, length - 1, offset, true)
   case 3: offset = audit_matches_cold(tt, &f, length - 2, length - 2, offset, true)
   }
   testing.expect_value(tt, f.p.work.audit_bytes, 0)
   testing.expect_value(tt, f.p.work.audit_decodes, 0)
   testing.expect_value(tt, f.p.work.audit_tables, 0)
  }
  fixture_destroy(tt, &f)
  strings.builder_destroy(&b)
 }
}

@(test)
audit_retained_cold_controls :: proc(tt: ^testing.T) {
 for case_index in 0 ..< 6 {
  f: Fixture
  if !fixture_init(tt, &f, "first line\nsecond line\nthird line") {return}
  stamp, rev := f.p.plan.revision, rc.revision(&f.p.cmds)
  f.p.work.audit_bytes, f.p.work.audit_decodes, f.p.work.audit_tables, f.p.work.audit_lines = 0, 0, 0, 0
  switch case_index {
  case 0: testing.expect(tt, dispatch(&f.p, Event{kind = .Insert, text = "x"}).changed)
  case 1:
   doc := `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"FIRST line\nsecond line\nthird line","spans":[],"blocks":[],"elements":[],"canvases":[]}`
   testing.expect_value(tt, load_document(&f.p, doc), Error.None)
   testing.expect_value(tt, rc.revision(&f.p.cmds), u64(0))
   testing.expect_value(tt, rev, u64(0))
  case 2: testing.expect_value(tt, configure(&f.p, test_viewport(1, width = 260), f.style).err, Error.None)
  case 3:
   testing.expect(tt, dispatch(&f.p, key("a", {.Command})).handled)
   testing.expect(tt, dispatch(&f.p, key("b", {.Command})).changed)
   testing.expect_value(tt, rc.revision(&f.p.cmds), rev)
  case 4: testing.expect(tt, dispatch(&f.p, Event{kind = .Mark, text = "abc"}).handled)
  case 5: testing.expect(tt, dispatch(&f.p, Event{kind = .Invalidate}).handled)
  }
  testing.expect(tt, dispatch(&f.p, key("right")).handled)
  a, h := endpoints(&f)
  expected := uint(1)
  if case_index == 0 {expected = 2}
  if case_index == 3 {expected = 33}
  if case_index == 4 {expected = 4}
  testing.expect(tt, a == expected && h == expected)
  _, stale := view(&f.p)
  testing.expect(tt, !stale)
  testing.expect_value(tt, layout(&f.p), Error.None)
  v, current := view(&f.p)
  testing.expect(tt, current && f.p.plan.revision == stamp + 1)
  expected_text := "first line\nsecond line\nthird line"
  switch case_index {
  case 0: expected_text = "xfirst line\nsecond line\nthird line"
  case 1: expected_text = "FIRST line\nsecond line\nthird line"
  case 4: expected_text = "abcfirst line\nsecond line\nthird line"
  }
  testing.expect_value(tt, v.text, expected_text)
  if case_index == 2 {testing.expect(tt, v.inputs.viewport.w == 260 && v.inputs.wrap_width == 260)}
  if case_index == 3 {
   pieces := 0
   for row in v.rows {for piece in row.pieces {pieces += 1; testing.expect_value(tt, piece.style.weight, f32(700))}}
   testing.expect(tt, pieces > 0)
  }
  if case_index == 4 {testing.expect(tt, !marked_range(&f.p).present && rc.text(&f.p.cmds) == expected_text)}
  fmt.printf("cold case=%d bytes=%d decodes=%d tables=%d\n", case_index, f.p.work.audit_bytes, f.p.work.audit_decodes, f.p.work.audit_tables)
  testing.expect(tt, f.p.work.audit_bytes > 0 && f.p.work.audit_decodes > 0 && f.p.work.audit_lines > 0)
  testing.expect_value(tt, f.p.work.audit_tables, 2)
  fixture_destroy(tt, &f)
 }
}

// Independent copies of three retained tables, all or none.
@(private = "file")
audit_copy_three :: proc(x: []$X, y: []$Y, z: []$Z, a: runtime.Allocator) -> ([]X, []Y, []Z, bool) {
 xs, xerr := slice.clone(x, a)
 if xerr != nil {return nil, nil, nil, false}
 ys, yerr := slice.clone(y, a)
 if yerr != nil {
  delete(xs, a)
  return nil, nil, nil, false
 }
 zs, zerr := slice.clone(z, a)
 if zerr != nil {
  delete(xs, a)
  delete(ys, a)
  return nil, nil, nil, false
 }
 return xs, ys, zs, true
}

// An independent copy of held frame targets, or nothing.
@(private = "file")
audit_copy_targets :: proc(x: []$T, a: runtime.Allocator) -> ([]T, bool) {
 xs, err := slice.clone(x, a)
 if err != nil {return nil, false}
 return xs, true
}

// Each refused clone reports failure and holds nothing; the retry copies all.
@(test)
audit_copies_unwind_each_refused_clone :: proc(tt: ^testing.T) {
 x, y, z := [3]int{1, 2, 3}, [2]f32{4, 5}, [1]u8{6}
 for ordinal in 1 ..= 3 {
  // lifetime: fs outlives every copy taken through it.
  fs := Fail_State{backing = context.allocator, fail_at = ordinal}
  a := fail_allocator(&fs)
  xs, ys, zs, ok := audit_copy_three(x[:], y[:], z[:], a)
  testing.expectf(tt, !ok && xs == nil && ys == nil && zs == nil, "refused clone %d was accepted", ordinal)
  fs.fail_at = 0
  xs, ys, zs, ok = audit_copy_three(x[:], y[:], z[:], a)
  testing.expect(tt, ok && slice.equal(xs, x[:]) && slice.equal(ys, y[:]) && slice.equal(zs, z[:]))
  delete(xs, a)
  delete(ys, a)
  delete(zs, a)
 }
 f: Fixture
 if !fixture_init(tt, &f, "first line\nsecond line") {return}
 defer fixture_destroy(tt, &f)
 // lifetime: the frame owns its targets until the deferred destroy.
 held, present, err := plan_frame(&f.p)
 defer rl.frame_destroy(&held)
 if !testing.expect(tt, present && err == .None && len(held.targets) > 0) {return}
 // lifetime: baseline is built without the copy under test and freed here.
 baseline, berr := make([]rl.Target, len(held.targets))
 defer delete(baseline)
 if !testing.expect(tt, berr == nil) {return}
 copy(baseline, held.targets)
 revision, storage := held.revision, raw_data(held.targets)
 // lifetime: fs outlives every copy taken through it.
 fs := Fail_State{backing = context.allocator, fail_at = 1}
 a := fail_allocator(&fs)
 refused, ok := audit_copy_targets(held.targets, a)
 testing.expect(tt, fs.count == 1 && fs.refused.line != 0)
 testing.expect(tt, !ok && refused == nil, "a refused held copy was accepted")
 testing.expect(tt, held.revision == revision && raw_data(held.targets) == storage && slice.equal(held.targets, baseline))
 fs.fail_at = 0
 retried, retried_ok := audit_copy_targets(held.targets, a)
 defer delete(retried, a)
 testing.expect(tt, retried_ok && slice.equal(retried, baseline) && raw_data(retried) != storage)
}

// Every required allocation and resize of both passes of a correcting Right
// reveal fails in turn. The first pass stages, is discarded and moves the
// scroll of the same owner before the second.
@(test)
audit_retained_failure_retry :: proc(tt: ^testing.T) {
 b := strings.builder_make()
 defer strings.builder_destroy(&b)
 for i in 0 ..< 64 {
  if i > 0 && !audit_write(tt, &b, "\n") {return}
  if !audit_write(tt, &b, "line") {return}
 }
 text := strings.to_string(b)
 length := uint(len(text))
 total := 0
 reached: [2]int
 for n := 0; n <= total; n += 1 {
  // lifetime: builder owns the independent expected text through fixture teardown.
  // lifetime: fs owns allocator state until the fixture is destroyed.
  fs := Fail_State{backing = context.allocator}
  f: Fixture
  if !fixture_init(tt, &f, text, allocator = fail_allocator(&fs)) {return}
  defer fixture_destroy(tt, &f)
  dispatch(&f.p, key("a", {.Command}))
  if !testing.expect_value(tt, layout(&f.p), Error.None) {return}
  // lifetime: f owns the panel and o owns callback state until observer detach.
  o := Observer_Test{panel = &f.p}
  observer := Media_Observer{user = &o, invalidated = observer_invalidated, layout = observer_layout}
  testing.expect_value(tt, attach_media_observer(&f.p, observer), Error.None)
  defer testing.expect_value(tt, detach_media_observer(&f.p, &o), Error.None)
  stamp := f.p.plan.revision
  callbacks := o.layouts
  scroll := state(&f.p).scroll_y
  // lifetime: the snapshot plan owns an independent copy of the old contents,
  // built outside fault counting and released with this ordinal.
  w: rl.Workspace
  snapshot: rl.Plan
  if !testing.expect_value(tt, rl.workspace_init(&w, context.allocator), rl.Error.None) {return}
  defer rl.workspace_destroy(&w)
  defer rl.plan_destroy(&snapshot)
  if !testing.expect_value(tt, rl.build(&snapshot, &w, rl.content(owner(&f.p)), build_options(&f.p)), rl.Error.None) {return}
  data := &f.p.plan.data
  // lifetime: independent copies of the retained measurements, freed below.
  rows, stops, lines, copied := audit_copy_three(data.measures.rows[:], data.measures.stops[:], data.measures.lines[:], context.allocator)
  if !testing.expect(tt, copied) {return}
  defer {delete(rows); delete(stops); delete(lines)}
  addresses := [?]rawptr{raw_data(data.view.text), raw_data(data.rows), raw_data(data.glyphs), raw_data(data.positions),
   raw_data(data.scalar_bytes), raw_data(data.measures.rows), raw_data(data.measures.stops), raw_data(data.measures.lines)}
  dispatch(&f.p, key("right"))
  f.p.work.audit_passes = 0
  counted := fs.count
  fs.fail_at = 0 if n == 0 else fs.count + n
  err := layout(&f.p)
  fs.fail_at = 0
  if n == 0 {
   // Calibration: the successful reveal takes two passes.
   if !testing.expect_value(tt, err, Error.None) {return}
   testing.expect_value(tt, f.p.work.audit_passes, 2)
   total = fs.count - counted
   testing.expect(tt, total > 0)
   continue
  }
  if !testing.expectf(tt, err == .Allocation, "allocation %d of %d returned %v", n, total, err) {return}
  pass := f.p.work.audit_passes
  if !testing.expect(tt, pass == 1 || pass == 2) {return}
  reached[pass - 1] += 1
  if pass == 2 {testing.expect(tt, state(&f.p).scroll_y > scroll, "the first pass moved the scroll")}
  testing.expect_value(tt, o.layouts, callbacks)
  testing.expect_value(tt, f.p.plan.revision, stamp)
  testing.expect(tt, addresses == [?]rawptr{raw_data(data.view.text), raw_data(data.rows), raw_data(data.glyphs), raw_data(data.positions),
   raw_data(data.scalar_bytes), raw_data(data.measures.rows), raw_data(data.measures.stops), raw_data(data.measures.lines)})
  testing.expect(tt, data.measures.complete && slice.equal(data.measures.rows[:], rows) && slice.equal(data.measures.stops[:], stops) && slice.equal(data.measures.lines[:], lines))
  if !audit_view_equal(tt, rl.view(&f.p.plan), rl.view(&snapshot)) {return}
  _, fresh := view(&f.p)
  testing.expect(tt, !fresh)
  _, line_ok := line_text(&f.p, stamp, 0)
  testing.expect(tt, !line_ok)
  _, frame_ok, frame_err := plan_frame(&f.p)
  testing.expect(tt, !frame_ok && frame_err == .None)
  _, ime_ok := bounds_for_range(&f.p, {})
  testing.expect(tt, !ime_ok)
  f.p.work.audit_bytes, f.p.work.audit_decodes, f.p.work.audit_tables = 0, 0, 0
  testing.expect_value(tt, layout(&f.p), Error.None)
  testing.expect(tt, f.p.work.audit_bytes > 0 && f.p.work.audit_decodes > 0 && f.p.work.audit_tables == 2)
  testing.expect_value(tt, f.p.plan.revision, stamp + 1)
  testing.expect_value(tt, o.layouts, callbacks + 1)
  _, old_ok := line_text(&f.p, stamp, 0)
  testing.expect(tt, !old_ok)
  offset := audit_matches_cold(tt, &f, length, length, scroll, true)
  dispatch(&f.p, key("left"))
  f.p.work.audit_bytes, f.p.work.audit_decodes, f.p.work.audit_tables, f.p.work.audit_lines = 0, 0, 0, 0
  testing.expect_value(tt, layout(&f.p), Error.None)
  testing.expect(tt, f.p.work.audit_bytes == 0 && f.p.work.audit_decodes == 0 && f.p.work.audit_tables == 0 && f.p.work.audit_lines == 0)
  audit_matches_cold(tt, &f, length - 1, length - 1, offset, true)
 }
 fmt.printf("retained faults: reached=%v of %d, each rejected\n", reached, total)
 testing.expect(tt, reached[0] > 0 && reached[1] > 0 && reached[0] + reached[1] == total, "allocation failures must reach both retained passes")
}

// A panel destroyed while its retained plan is revoked releases it once.
@(test)
audit_retained_destroy_while_revoked :: proc(tt: ^testing.T) {
 f: Fixture
 if !fixture_init(tt, &f, "first\nsecond") {return}
 testing.expect(tt, dispatch(&f.p, key("right")).handled)
 _, fresh := view(&f.p)
 testing.expect(tt, !fresh)
 fixture_destroy(tt, &f)
}

@(test)
audit_retained_preview_and_pointer :: proc(tt: ^testing.T) {
 Bindings :: struct {slots: [1]rl.Line_Preview, calls: int}
 resolve :: proc(user: rawptr, text: string) -> []rl.Line_Preview {
  bindings := (^Bindings)(user)
  bindings.calls += 1
  if len(text) == 0 {return nil}
  bindings.slots[0] = {at = 0, height = 16 if bindings.calls == 1 else 32}
  return bindings.slots[:]
 }
 fs := Fail_State{backing = context.allocator}
 style, ok := test_style(tt)
 if !ok {return}
 bindings: Bindings
 p: Panel
 // lifetime: bindings and fs outlive p and its resolver and allocator.
 if !testing.expect_value(tt, init_source(&p, "preview\nline", style, fail_allocator(&fs), {&bindings, resolve}), Error.None) {return}
 defer destroy(&p)
 testing.expect_value(tt, configure(&p, test_viewport(1), style).err, Error.None)
 testing.expect_value(tt, layout(&p), Error.None)
 testing.expect_value(tt, bindings.calls, 1)
 initial, initial_ok := view(&p)
 testing.expect(tt, initial_ok && rl.line_count(initial) == 2 && rl.line_height(initial, 0) == rl.line_height(initial, 1) + 16)
 p.work.audit_passes, p.work.audit_bytes, p.work.audit_decodes, p.work.audit_tables = 0, 0, 0, 0
 testing.expect(tt, dispatch(&p, key("right")).handled)
 testing.expect_value(tt, layout(&p), Error.None)
 testing.expect(tt, bindings.calls == 1 && p.work.audit_passes == 1 && p.work.audit_bytes == 0 && p.work.audit_decodes == 0 && p.work.audit_tables == 0)
 dispatch(&p, Event{kind = .Insert, text = "x"})
 p.work.audit_bytes, p.work.audit_decodes, p.work.audit_tables = 0, 0, 0
 fs.fail_at = fs.count + 1
 before_failure_calls := bindings.calls
 testing.expect(tt, layout(&p) != .None)
 testing.expect(tt, bindings.calls > before_failure_calls)
 fs.fail_at = 0
 calls := bindings.calls
 dispatch(&p, key("right"))
 p.work.audit_bytes, p.work.audit_decodes, p.work.audit_tables = 0, 0, 0
 testing.expect_value(tt, layout(&p), Error.None)
 testing.expect(tt, bindings.calls > calls && p.work.audit_bytes > 0 && p.work.audit_decodes > 0 && p.work.audit_tables == 2)
 rebound, rebound_ok := view(&p)
 testing.expect(tt, rebound_ok && rebound.text == "pxreview\nline" && rl.line_count(rebound) == 2 && rl.line_height(rebound, 0) == rl.line_height(rebound, 1) + 32)
 for published in 0 ..< 2 {
  before_text := rc.text(&p.cmds)
  selection := rc.selection(&p.cmds)
  expected := strings.builder_make()
  if !audit_write(tt, &expected, before_text[:int(selection.head)]) || !audit_write(tt, &expected, "abc") || !audit_write(tt, &expected, before_text[int(selection.head):]) {strings.builder_destroy(&expected); return}
  testing.expect(tt, dispatch(&p, Event{kind = .Mark, text = "abc"}).handled)
  testing.expect(tt, marked_range(&p).present && rc.text(owner(&p)) == strings.to_string(expected))
  if published == 1 {testing.expect_value(tt, layout(&p), Error.None); testing.expect(tt, p.retained)}
  stamp := p.plan.revision
  p.work.audit_passes, p.work.audit_bytes, p.work.audit_decodes, p.work.audit_tables = 0, 0, 0, 0
  down := dispatch(&p, Event{kind = .Down, x = PANEL_X + 20, y = PANEL_Y + 20})
  testing.expect(tt, down.handled && down.err == .None && !marked_range(&p).present)
  testing.expect_value(tt, rc.text(&p.cmds), strings.to_string(expected))
  testing.expect(tt, p.plan.revision == stamp + 1 && p.work.audit_passes == 1 && p.work.audit_bytes > 0 && p.work.audit_decodes > 0 && p.work.audit_tables == 2)
  fmt.printf("pointer published=%d dispatch stamp=%d passes=%d bytes=%d decodes=%d tables=%d\n", published, p.plan.revision, p.work.audit_passes, p.work.audit_bytes, p.work.audit_decodes, p.work.audit_tables)
  _, fresh := view(&p)
  testing.expect(tt, !fresh)
  testing.expect_value(tt, layout(&p), Error.None)
  v, current := view(&p)
  testing.expect(tt, current && v.text == strings.to_string(expected) && !marked_range(&p).present)
  testing.expect(tt, p.plan.revision == stamp + 2 && p.work.audit_passes == 2 && p.work.audit_tables == 4)
  fmt.printf("pointer published=%d final stamp=%d passes=%d bytes=%d decodes=%d tables=%d\n", published, p.plan.revision, p.work.audit_passes, p.work.audit_bytes, p.work.audit_decodes, p.work.audit_tables)
  strings.builder_destroy(&expected)
 }
}

@(test)
audit_retained_stamp_limit :: proc(tt: ^testing.T) {
 f: Fixture
 if !fixture_init(tt, &f, "stamp limit") {return}
 defer fixture_destroy(tt, &f)
 f.p.plan.revision = max(u64) - 1
 f.p.retained_stamp = f.p.plan.revision
 dispatch(&f.p, key("right"))
 testing.expect_value(tt, layout(&f.p), Error.None)
 testing.expect_value(tt, f.p.plan.revision, max(u64))
 dispatch(&f.p, key("left"))
 testing.expect_value(tt, layout(&f.p), Error.Overflow)
 testing.expect_value(tt, f.p.plan.revision, max(u64))
 _, fresh := view(&f.p)
 testing.expect(tt, !fresh)
}

@(test)
audit_retained_programmatic_scroll :: proc(tt: ^testing.T) {
 b := strings.builder_make()
 defer strings.builder_destroy(&b)
 for i in 0 ..< 64 {
  if i > 0 && !audit_write(tt, &b, "\n") {return}
  if !audit_write(tt, &b, "line") {return}
 }
 f: Fixture
 if !fixture_init(tt, &f, strings.to_string(b)) {return}
 defer fixture_destroy(tt, &f)
 f.p.work.audit_bytes, f.p.work.audit_decodes, f.p.work.audit_tables, f.p.work.audit_passes = 0, 0, 0, 0
 testing.expect_value(tt, scroll_to_offset(&f.p, 2.5), Error.None)
 testing.expect_value(tt, state(&f.p).scroll_y, 2.5)
 _, fresh := view(&f.p)
 testing.expect(tt, !fresh)
 testing.expect_value(tt, layout(&f.p), Error.None)
 testing.expect(tt, state(&f.p).current && f.p.work.audit_passes == 1)
 testing.expect(tt, f.p.work.audit_bytes == 0 && f.p.work.audit_decodes == 0 && f.p.work.audit_tables == 0)
}

@(test)
audit_equal_style_rebinds_snapshots :: proc(tt: ^testing.T) {
 for field in 0 ..< 2 {
  for moved in 0 ..< 2 {
   // lifetime: these arrays own both style names until after panel destruction.
   a := [9]byte{'H','e','l','v','e','t','i','c','a'}
   b := a
   style, ok := test_style(tt)
   if !ok {return}
   if field == 0 {style.font.family.name = string(a[:])} else {style.gutter.family = string(a[:])}
   f: Fixture
   f.style = style
   if !testing.expect_value(tt, init(&f.p, "short text", nil, style), Error.None) {return}
   testing.expect_value(tt, configure(&f.p, test_viewport(1), style).err, Error.None)
   testing.expect_value(tt, layout(&f.p), Error.None)
   if moved == 1 {testing.expect(tt, dispatch(&f.p, key("right")).handled)}
   stamp, gen := f.p.plan.revision, f.p.generation
   replacement := style
   if field == 0 {replacement.font.family.name = string(b[:])} else {replacement.gutter.family = string(b[:])}
   r := configure(&f.p, test_viewport(1), replacement)
   testing.expect(tt, r.err == .None && !r.redraw && !r.input_changed)
   testing.expect(tt, f.p.generation == gen && f.p.plan.revision == stamp)
   for i in 0 ..< len(a) {a[i] = 'x'}
   if field == 0 {
    if f.p.built {testing.expect(tt, raw_data(f.p.built_vp.style.font.family.name) == raw_data(b[:]))}
    if f.p.retained {testing.expect(tt, raw_data(f.p.retained_vp.style.font.family.name) == raw_data(b[:]))}
   } else {
    if f.p.built {testing.expect(tt, raw_data(f.p.built_vp.style.gutter.family) == raw_data(b[:]))}
    if f.p.retained {testing.expect(tt, raw_data(f.p.retained_vp.style.gutter.family) == raw_data(b[:]))}
   }
   _, fresh := view(&f.p)
   testing.expect(tt, fresh == (moved == 0))
   f.p.work.audit_passes, f.p.work.audit_bytes, f.p.work.audit_decodes, f.p.work.audit_tables = 0, 0, 0, 0
   testing.expect_value(tt, layout(&f.p), Error.None)
   testing.expect(tt, state(&f.p).current && f.p.plan.revision == stamp + u64(moved))
   testing.expect(tt, f.p.work.audit_passes == moved && f.p.work.audit_bytes == 0 && f.p.work.audit_decodes == 0 && f.p.work.audit_tables == 0)
   if moved == 1 {a1, h1 := endpoints(&f); testing.expect(tt, a1 == 1 && h1 == 1)}
   fixture_destroy(tt, &f)
  }
 }
}

@(test)
audit_full_update_probe :: proc(tt: ^testing.T) {
 for count in ([2]int{32, 2048}) {
  b := strings.builder_make()
  for i in 0 ..< count {
   if i > 0 && !audit_write(tt, &b, "\n") {strings.builder_destroy(&b); return}
   if !audit_write(tt, &b, "line") {strings.builder_destroy(&b); return}
  }
  f: Fixture
  if fixture_init(tt, &f, strings.to_string(b)) {
   f.p.work.audit_bytes, f.p.work.audit_decodes, f.p.work.audit_lines, f.p.work.audit_passes, f.p.work.audit_tables = 0, 0, 0, 0, 0
   r := dispatch(&f.p, Event{kind = .Scroll, x = PANEL_X + 20, y = PANEL_Y + 20, dy = -2.5, precise = true})
   testing.expect(tt, r.handled && state(&f.p).scroll_y == 2.5)
   _, fresh := view(&f.p)
   testing.expect(tt, !fresh)
   testing.expect_value(tt, layout(&f.p), Error.None)
   fmt.printf("lines=%d passes=%d copied=%d decoded=%d layouts=%d tables=%d\n", count, f.p.work.audit_passes, f.p.work.audit_bytes, f.p.work.audit_decodes, f.p.work.audit_lines, f.p.work.audit_tables)
   testing.expect_value(tt, f.p.work.audit_bytes, 0)
   testing.expect_value(tt, f.p.work.audit_decodes, 0)
   testing.expect_value(tt, f.p.work.audit_lines, 0)
   testing.expect_value(tt, f.p.work.audit_tables, 0)
   testing.expect_value(tt, f.p.work.audit_passes, 1)
   // A directed selection and its collapse exercise reveal and correction.
   dispatch(&f.p, key("a", {.Command}))
   a, h := endpoints(&f)
   testing.expect(tt, a == 0 && h == uint(len(panel_text(&f))))
   testing.expect_value(tt, layout(&f.p), Error.None)
   testing.expect_value(tt, state(&f.p).scroll_y, 2.5)
   f.p.work.audit_bytes, f.p.work.audit_decodes, f.p.work.audit_lines, f.p.work.audit_passes, f.p.work.audit_tables = 0, 0, 0, 0, 0
   r = dispatch(&f.p, key("right"))
   a, h = endpoints(&f)
   testing.expect(tt, r.handled && a == uint(len(panel_text(&f))) && h == a)
   _, fresh = view(&f.p)
   testing.expect(tt, !fresh)
   testing.expect_value(tt, layout(&f.p), Error.None)
   testing.expect(tt, state(&f.p).current && state(&f.p).scroll_y > 2.5)
   testing.expect_value(tt, f.p.work.audit_passes, 2)
   fmt.printf("collapse lines=%d passes=%d copied=%d decoded=%d layouts=%d tables=%d\n", count, f.p.work.audit_passes, f.p.work.audit_bytes, f.p.work.audit_decodes, f.p.work.audit_lines, f.p.work.audit_tables)
   testing.expect_value(tt, f.p.work.audit_bytes, 0)
   testing.expect_value(tt, f.p.work.audit_decodes, 0)
   testing.expect_value(tt, f.p.work.audit_lines, 0)
   testing.expect_value(tt, f.p.work.audit_tables, 0)
   f.p.work.audit_bytes, f.p.work.audit_decodes, f.p.work.audit_lines, f.p.work.audit_passes, f.p.work.audit_tables = 0, 0, 0, 0, 0
   r = dispatch(&f.p, key("left", {.Shift}))
   a, h = endpoints(&f)
   testing.expect(tt, r.handled && a > h, "selection is reversed")
   testing.expect_value(tt, layout(&f.p), Error.None)
   testing.expect(tt, state(&f.p).current)
   fmt.printf("reverse lines=%d passes=%d copied=%d decoded=%d layouts=%d tables=%d\n", count, f.p.work.audit_passes, f.p.work.audit_bytes, f.p.work.audit_decodes, f.p.work.audit_lines, f.p.work.audit_tables)
   testing.expect_value(tt, f.p.work.audit_bytes, 0)
   testing.expect_value(tt, f.p.work.audit_decodes, 0)
   testing.expect_value(tt, f.p.work.audit_lines, 0)
   testing.expect_value(tt, f.p.work.audit_tables, 0)
   // Collapse the reversed selection outside the measurement, then move a caret.
   dispatch(&f.p, key("left"))
   testing.expect_value(tt, layout(&f.p), Error.None)
   a, h = endpoints(&f)
   testing.expect(tt, a == h && h > 0)
   before := h
   f.p.work.audit_bytes, f.p.work.audit_decodes, f.p.work.audit_lines, f.p.work.audit_passes, f.p.work.audit_tables = 0, 0, 0, 0, 0
   r = dispatch(&f.p, key("left"))
   a, h = endpoints(&f)
   testing.expect(tt, r.handled && a == before - 1 && h == a)
   _, fresh = view(&f.p)
   testing.expect(tt, !fresh)
   testing.expect_value(tt, layout(&f.p), Error.None)
   testing.expect(tt, state(&f.p).current)
   fmt.printf("caret lines=%d passes=%d copied=%d decoded=%d layouts=%d tables=%d\n", count, f.p.work.audit_passes, f.p.work.audit_bytes, f.p.work.audit_decodes, f.p.work.audit_lines, f.p.work.audit_tables)
   testing.expect_value(tt, f.p.work.audit_bytes, 0)
   testing.expect_value(tt, f.p.work.audit_decodes, 0)
   testing.expect_value(tt, f.p.work.audit_lines, 0)
   testing.expect_value(tt, f.p.work.audit_tables, 0)
   fixture_destroy(tt, &f)
  }
  strings.builder_destroy(&b)
 }
}
