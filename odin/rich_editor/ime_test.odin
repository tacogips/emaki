#+build darwin
#+test
package rich_editor

// Real Gekko ime.Session through the production transaction path (the bridge_* procedures are
// the bodies of the AppKit wrappers). No window, no GUI and no synthetic replacement for the
// session: every native delivery below mutates a real session first and the bridge forwards
// the accepted change to the panel. Run at 1x and 2x: AppKit works in points at both scales.

import "base:intrinsics"
import "core:testing"
import ime "../../vendor/gekko/ime"
import rc "../rich_commands"
import rl "../rich_layout"

Screen_Test :: struct {
	ox, oy, h: f64,
}

to_screen_test :: proc(user: rawptr, r: rl.Rect) -> (ime.Rect, bool) {
	s := (^Screen_Test)(user)
	return ime.Rect{f64(r.x) + s.ox, s.h - f64(r.y + r.h) + s.oy, f64(r.w), f64(r.h)}, true
}

from_screen_test :: proc(user: rawptr, p: ime.Point) -> (rl.Point, bool) {
	s := (^Screen_Test)(user)
	return rl.Point{f32(p.x - s.ox), f32(s.h - (p.y - s.oy))}, true
}

session_text :: proc(b: ^Bridge) -> string {
	return ime.session_read(&b.session).text
}

agree :: proc(tt: ^testing.T, b: ^Bridge, what: string) {
	testing.expectf(tt, consistent(b), "%s: session and panel disagree", what)
	testing.expectf(tt, b.repairs == 0, "%s: unexpected repair", what)
	testing.expectf(tt, !b.dead, "%s: bridge died", what)
}

run_ime_case :: proc(tt: ^testing.T, scale: f64) {
	f: Fixture
	if !fixture_init(tt, &f, "first\na😀b", scale) {
		return
	}
	defer fixture_destroy(tt, &f)
	sc := Screen_Test{ox = 100, oy = 50, h = 300}
	b: Bridge
	if !testing.expect_value(tt, bridge_init(&b, &f.p, Screen{user = &sc, to_screen = to_screen_test, from_screen = from_screen_test}), Error.None) {
		return
	}
	defer testing.expect_value(tt, bridge_destroy(&b), Error.None)

	// A later line after the emoji: head after U+1F600, before b.
	set_sel(&f, 11, 11)
	testing.expect_value(tt, bridge_sync(&b), Error.None)
	testing.expect_value(tt, session_text(&b), "a😀b")
	hist0 := state(&f.p).history

	// Mark に, then にほん with the caret after ほ.
	err, r := bridge_mark(&b, "に", ime.Range{1, 0}, ime.MISSING)
	testing.expect_value(tt, err, ime.Error.None)
	testing.expect(tt, r.input_changed && r.err == .None, "mark reports input change")
	testing.expect_value(tt, panel_text(&f), "first\na😀にb")
	testing.expect_value(tt, session_text(&b), "a😀にb")
	testing.expect(tt, marked_range(&f.p).present, "composing")
	agree(tt, &b, "mark")

	err, r = bridge_mark(&b, "にほん", ime.Range{2, 0}, ime.MISSING)
	testing.expect_value(tt, err, ime.Error.None)
	testing.expect_value(tt, panel_text(&f), "first\na😀にほんb")
	m := marked_range(&f.p)
	// Document UTF-16: "first\n" is 6 units, a is 1, the emoji 2.
	testing.expect(tt, m.present && m.value == rc.UTF16_Range{9, 12}, "marked range in document units")
	testing.expect_value(tt, selected_range(&f.p), rc.UTF16_Range{11, 11})
	testing.expect_value(tt, state(&f.p).history, hist0) // composing leaves the committed history alone
	agree(tt, &b, "second mark")

	// Select within the marked text (selectedRange relative to the payload).
	err, r = bridge_mark(&b, "にほん", ime.Range{1, 1}, ime.MISSING)
	testing.expect_value(tt, err, ime.Error.None)
	testing.expect_value(tt, selected_range(&f.p), rc.UTF16_Range{10, 11})
	agree(tt, &b, "select within mark")

	// Caret bounds: panel offset and screen conversion agree with the panel's own query.
	testing.expect_value(tt, layout(&f.p), Error.None)
	v := ime.session_read(&b.session)
	lo := len("a😀")
	hi := lo + len("にほん")
	screen, hi_out, ok := bridge_caret(&b, v, lo, hi)
	testing.expect(tt, ok && hi_out == hi, "caret bounds for the marked span")
	want, wok := bounds_for_range(&f.p, m.value)
	testing.expect(tt, wok, "panel bounds")
	testing.expect_value(tt, screen.x, f64(want.x) + sc.ox)
	testing.expect_value(tt, screen.y, sc.h - f64(want.y + want.h) + sc.oy)
	testing.expect(tt, screen.x >= PANEL_X + sc.ox, "inside the panel offset")
	// The inverse hit maps the middle of the marked text back into the marked span.
	mid := rl.Point{want.x + want.w / 2, want.y + want.h / 2}
	pt := ime.Point{f64(mid.x) + sc.ox, sc.h - f64(mid.y) + sc.oy}
	local, hit_ok := bridge_hit(&b, v, pt)
	testing.expect(tt, hit_ok && local >= lo && local <= hi, "hit inside the marked span")

	// Commit 日本: one undoable edit.
	err, r = bridge_insert(&b, "日本", ime.MISSING)
	testing.expect_value(tt, err, ime.Error.None)
	testing.expect(tt, r.changed, "commit changes the document")
	testing.expect_value(tt, panel_text(&f), "first\na😀日本b")
	testing.expect_value(tt, session_text(&b), "a😀日本b")
	testing.expect(tt, !marked_range(&f.p).present, "composition ended")
	testing.expect_value(tt, state(&f.p).history.undo, hist0.undo + 1)
	agree(tt, &b, "commit")

	// Undo / redo through the panel, then reproject the session.
	dispatch(&f.p, key("z", {.Command}))
	testing.expect_value(tt, bridge_sync(&b), Error.None)
	testing.expect_value(tt, panel_text(&f), "first\na😀b")
	testing.expect_value(tt, session_text(&b), "a😀b")
	dispatch(&f.p, key("z", {.Command, .Shift}))
	testing.expect_value(tt, bridge_sync(&b), Error.None)
	testing.expect_value(tt, panel_text(&f), "first\na😀日本b")

	// Unmark keeps the text.
	set_sel(&f, 11, 11)
	bridge_sync(&b)
	bridge_mark(&b, "か", ime.Range{1, 0}, ime.MISSING)
	err, r = bridge_unmark(&b)
	testing.expect_value(tt, err, ime.Error.None)
	testing.expect_value(tt, panel_text(&f), "first\na😀か日本b")
	testing.expect(tt, !marked_range(&f.p).present, "unmark ends the composition")
	agree(tt, &b, "unmark")

	// Cancel restores the original, including a reversed, styled selection.
	set_sel(&f, 14, 11) // reversed over か日 (bytes 11..17 is か, 日)
	dispatch(&f.p, Event{kind = .Toggle_Style, style = .Bold})
	spans_before := len(rc.spans(&f.p.cmds))
	bridge_sync(&b)
	text_before := panel_text(&f)
	sel_a, sel_h := endpoints(&f)
	bridge_mark(&b, "x", ime.Range{1, 0}, ime.MISSING)
	testing.expect(tt, marked_range(&f.p).present, "composing over the selection")
	_, handled := bridge_do_command_pair(&b, true)
	testing.expect(tt, handled, "cancelOperation is handled")
	testing.expect_value(tt, panel_text(&f), text_before)
	a2, h2 := endpoints(&f)
	testing.expect(tt, a2 == sel_a && h2 == sel_h, "directed selection restored")
	testing.expect_value(tt, len(rc.spans(&f.p.cmds)), spans_before)
	agree(tt, &b, "cancel")

	// Blur ends the composition and rejects late native input.
	bridge_mark(&b, "z", ime.Range{1, 0}, ime.MISSING)
	res := configure(&f.p, test_viewport(scale, false), f.style)
	testing.expect(tt, res.input_changed, "blur invalidates input")
	testing.expect_value(tt, bridge_sync(&b), Error.None)
	err, _ = bridge_mark(&b, "q", ime.Range{1, 0}, ime.MISSING)
	testing.expect(tt, err != .None, "late mark after blur is rejected")
	err, _ = bridge_insert(&b, "q", ime.MISSING)
	testing.expect(tt, err != .None, "late commit after blur is rejected")
	testing.expect(tt, !marked_range(&f.p).present, "no composition after blur")
}

// cancelOperation: through the bridge; the selector pointer is not consulted for cancel.
bridge_do_command_pair :: proc(b: ^Bridge, cancel: bool) -> (Result, bool) {
	sel := rawptr(intrinsics.objc_find_selector("cancelOperation:"))
	handled, r := bridge_do_command(b, sel, cancel)
	return r, handled
}

@(test)
japanese_ime_1x :: proc(tt: ^testing.T) {
	run_ime_case(tt, 1)
}

@(test)
japanese_ime_2x :: proc(tt: ^testing.T) {
	run_ime_case(tt, 2)
}

@(test)
marked_edge_caret_follows_scroll :: proc(tt: ^testing.T) {
	PREFIX :: "first\nsecond\n"
	MARKED_ROW :: 2
	f: Fixture
	if !fixture_init(tt, &f, PREFIX + "third\nfourth\nfifth\nsixth\nseventh") {return}
	defer fixture_destroy(tt, &f)

	// Hide the marked stop horizontally, forcing bridge_caret to use the edge.
	vp := test_viewport(1)
	vp.clip.x += 100
	vp.clip.width -= 100
	vp.clip.y += 32
	vp.clip.height -= 32
	if !testing.expect_value(tt, configure(&f.p, vp, f.style).err, Error.None) {return}
	// lifetime: sc outlives the bridge that borrows it for screen conversion.
	sc := Screen_Test{ox = 100, oy = 50, h = 300}
	b: Bridge
	if !new_bridge(tt, &f, &sc, &b) {return}
	defer testing.expect_value(tt, bridge_destroy(&b), Error.None)
	set_sel(&f, len(PREFIX), len(PREFIX))
	if !testing.expect_value(tt, bridge_sync(&b), Error.None) {return}
	err, marked := bridge_mark(&b, "に", {0, 0}, ime.MISSING)
	if !testing.expect_value(tt, err, ime.Error.None) ||
	   !testing.expect_value(tt, marked.err, Error.None) {return}
	v := ime.session_read(&b.session)
	if !testing.expect(tt, v.has_mark, "the collapsed request is at the start of the mark") {return}

	first_y: f64
	for i in 0 ..< 2 {
		scroll := dispatch(&f.p, Event{kind = .Scroll, x = PANEL_X + 110, y = PANEL_Y + 40, dy = -6.375, precise = true})
		if !testing.expect_value(tt, scroll.err, Error.None) ||
		   !testing.expect_value(tt, layout(&f.p), Error.None) {return}
		view := rl.view(&f.p.plan)
		testing.expect(tt, view.inputs.scroll_y > 0, "a scrolled layout was published")
		_, _, found := bounds_for_range_ex(&f.p, {len(PREFIX), len(PREFIX)})
		if !testing.expect(tt, !found, "regular bounds miss the hidden stop") {return}

		screen, actual, ok := bridge_caret(&b, v, v.mark_lo, v.mark_lo)
		if !testing.expect(tt, ok, "the marked edge caret answers the request") {return}
		testing.expect_value(tt, actual, v.mark_lo)
		rect := rl.row_ime_rect(view, MARKED_ROW)
		clip := f.p.text_clip
		y := f64(window_origin(&f.p).y + f32(rect.y))
		top := max(y, clip.y)
		bottom := min(y + f64(rect.h), clip.y + clip.height)
		testing.expect(tt, bottom > top, "the marked row still overlaps the clip")
		testing.expect_value(tt, screen.x, clip.x + sc.ox)
		testing.expect_value(tt, screen.y, sc.h - bottom + sc.oy)
		testing.expect_value(tt, screen.h, bottom - top)
		if i == 0 {
			first_y = screen.y
		} else {
			testing.expect(tt, screen.y != first_y, "the edge caret moved after the second scroll")
		}
	}
}

@(test)
native_divergence_repairs_from_authority :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "abc") {
		return
	}
	defer fixture_destroy(tt, &f)
	sc := Screen_Test{ox = 0, oy = 0, h = 300}
	b: Bridge
	if !testing.expect_value(tt, bridge_init(&b, &f.p, Screen{user = &sc, to_screen = to_screen_test, from_screen = from_screen_test}), Error.None) {
		return
	}
	defer bridge_destroy(&b)
	set_sel(&f, 3, 3)
	bridge_sync(&b)
	bridge_mark(&b, "に", ime.Range{1, 0}, ime.MISSING)
	// Corrupt the agreement: the panel loses its composition behind the session's back.
	discard_preview(&f.p)
	testing.expect(tt, !consistent(&b), "divergence is detected")
	b.quiet = false
	b.acc = {}
	repair(&b)
	testing.expect(tt, !b.dead, "repair from the authoritative state succeeds")
	testing.expect_value(tt, session_text(&b), "abc")
	testing.expect(tt, consistent(&b), "agreement restored")
}

@(test)
multiline_commit_routes_through_panel :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "ab") {
		return
	}
	defer fixture_destroy(tt, &f)
	sc := Screen_Test{h = 300}
	b: Bridge
	if !testing.expect_value(tt, bridge_init(&b, &f.p, Screen{user = &sc, to_screen = to_screen_test, from_screen = from_screen_test}), Error.None) {
		return
	}
	defer bridge_destroy(&b)
	set_sel(&f, 1, 1)
	bridge_sync(&b)
	err, _ := bridge_insert(&b, "x\ny", ime.MISSING)
	testing.expect_value(tt, err, ime.Error.None)
	testing.expect_value(tt, panel_text(&f), "ax\nyb")
	testing.expect_value(tt, session_text(&b), "yb") // reprojected around the new head
	testing.expect(tt, consistent(&b), "agreement")
}

@(test)
selector_edits_are_queued_until_delivery_ends :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "abc") {
		return
	}
	defer fixture_destroy(tt, &f)
	sc := Screen_Test{h = 300}
	b: Bridge
	if !testing.expect_value(tt, bridge_init(&b, &f.p, Screen{user = &sc, to_screen = to_screen_test, from_screen = from_screen_test}), Error.None) {
		return
	}
	defer bridge_destroy(&b)
	ev, ok := selector_event("moveToBeginningOfLine:")
	testing.expect(tt, ok && ev.key == "home", "selector mapping")
	_, ok = selector_event("noSuchSelector:")
	testing.expect(tt, !ok, "unknown selectors are not handled")
	set_sel(&f, 3, 3)
	testing.expect_value(tt, bridge_sync(&b), Error.None)
	// Queue while a delivery is open: nothing runs until end_native.
	b.in_delivery = true
	append(&b.queue, Event{kind = .Key, key = "backspace"})
	testing.expect_value(tt, panel_text(&f), "abc")
	r := end_native(&b)
	testing.expect_value(tt, r.err, Error.None)
	testing.expect_value(tt, panel_text(&f), "ab")
	testing.expect(tt, !b.in_delivery, "delivery closed")
}

@(test)
select_all_keeps_mark :: proc(t: ^testing.T) {
	for native in ([2]bool{false, true}) {
		f: Fixture
		if !fixture_init(t, &f, "本文") {return}
		defer fixture_destroy(t, &f)
		b: Bridge
		// lifetime: f owns the panel through bridge_destroy.
		if !testing.expect_value(t, bridge_init(&b, &f.p, {}), Error.None) {return}
		defer testing.expect_value(t, bridge_destroy(&b), Error.None)
		history := state(&f.p).history
		err, _ := bridge_mark(&b, "かな", {0, 1}, ime.MISSING)
		if !testing.expect_value(t, err, ime.Error.None) {return}
		if !testing.expect(t, marked_range(&f.p).present) {return}
		selection := selected_range(&f.p)
		if native {
			handled, result := bridge_do_command(&b, rawptr(intrinsics.objc_find_selector("selectAll:")), false)
			testing.expect(t, handled && !result.changed)
		} else {
			result := dispatch(&f.p, key("a", {.Command}))
			testing.expect(t, result.handled && !result.changed)
		}
		testing.expect(t, marked_range(&f.p).present)
		testing.expect_value(t, rc.text(&f.p.cmds), "本文")
		testing.expect_value(t, state(&f.p).history, history)
		testing.expect_value(t, selected_range(&f.p), selection)
	}
}
