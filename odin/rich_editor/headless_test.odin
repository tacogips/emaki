#+build darwin
#+test
package rich_editor

// Deterministic headless dispatch over a real CoreText layout: keys, clipboard, history,
// pointer, wheel, reveal, offsets and freshness. No window, no Metal device.

import "core:strings"
import "core:testing"
import rc "../rich_commands"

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
	_ = dispatch(&p,{kind=.Mark,text="かな"})
	for name in ([2]string{"s","enter"}) {
		r := dispatch(&p,key(name,{.Command}))
		testing.expect(tt,r.handled && !r.submitted && marked_range(&p).present)
	}
	testing.expect_value(tt,rc.text(&p.cmds),"本文")
	_ = dispatch(&p,key("escape"))
	testing.expect(tt,dispatch(&p,save).submitted)
}

@(test)
rich_save_keeps_formatting_and_blocks_composition :: proc(t:^testing.T) {
	style,ok := test_style(t)
	if !ok {return}
	p: Panel
	if !testing.expect_value(t,init(&p,"本文",nil,style),Error.None) {return}
	defer destroy(&p)
	p.save_shortcut = true
	testing.expect_value(t,configure(&p,test_viewport(1),style).err,Error.None)
	_ = dispatch(&p,key("a",{.Command}))
	testing.expect(t,dispatch(&p,key("b",{.Command})).changed)
	testing.expect(t,len(rc.spans(&p.cmds)) > 0)
	_ = dispatch(&p,{kind=.Mark,text="入力"})
	for name in ([2]string{"s","enter"}) {
		r := dispatch(&p,key(name,{.Command}))
		testing.expect(t,r.handled && !r.submitted && marked_range(&p).present)
	}
	_ = dispatch(&p,key("escape"))
	save := dispatch(&p,key("s",{.Command}))
	testing.expect(t,save.submitted && !save.changed && len(rc.spans(&p.cmds)) > 0)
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
 for h in v.heights[:64] {
  f.p.work.audit_height_visits += 1
  reference += h
 }
 expected, target: f32
 for h, i in v.heights {
  testing.expect_value(tt, v.line_offsets[i], expected)
  if i == 64 {target = expected}
  expected += h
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
