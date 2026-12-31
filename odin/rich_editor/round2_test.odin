#+build darwin
#+test
package rich_editor

// Round 2 regressions (review.md findings 1-8 and 11): allocator failure, validated native
// ranges, explicit replacement inside a mark, cross-line implicit marks, delivery accounting,
// adapter lifetime, clipboard and focus transitions, style validation and caret geometry.
// No window, no GUI. The sweeps fail the nth allocation after the setup, so they do not depend
// on the exact allocation ordinal of any one call; the test allocator reports leaks.

import "core:strings"
import "core:testing"
import "core:math"
import ime "../../vendor/gekko/ime"
import rc "../rich_commands"
import rich "../rich"
import rl "../rich_layout"
import window "../../vendor/gekko/window"

SWEEP_LIMIT :: 24

new_bridge :: proc(tt: ^testing.T, f: ^Fixture, sc: ^Screen_Test, b: ^Bridge, allocator := context.allocator) -> bool {
	screen := Screen{user = sc, to_screen = to_screen_test, from_screen = from_screen_test}
	return testing.expect_value(tt, bridge_init(b, &f.p, screen, allocator), Error.None)
}

// ---------------------------------------------------------------------------
// Finding 1: allocation failure never becomes an empty replacement

@(test)
paste_allocation_failure_keeps_document :: proc(tt: ^testing.T) {
	saw_failure := false
	for n in 1 ..= SWEEP_LIMIT {
		fs := Fail_State{backing = context.allocator}
		f: Fixture
		if !fixture_init(tt, &f, "abc", allocator = fail_allocator(&fs)) {return}
		set_sel(&f, 0, 3)
		clip := Memory_Clip{value = "XY", present = true, read_ok = true, write_ok = true}
		fs.fail_at = fs.count + n
		r := dispatch(&f.p, key("v", {.Command}), mem_clipboard(&clip))
		fs.fail_at = 0
		text := panel_text(&f)
		// The selection is replaced entirely or not at all: never deleted by an empty paste.
		testing.expectf(tt, text == "abc" || text == "XY", "n=%d: text %q", n, text)
		if r.err == .Allocation {
			saw_failure = true
			testing.expectf(tt, text == "abc", "n=%d: a failed allocation changed the document to %q", n, text)
		}
		if r.err == .None {
			testing.expectf(tt, text == "XY", "n=%d: successful paste left %q", n, text)
		}
		delete(clip.written)
		fixture_destroy(tt, &f)
	}
	testing.expect(tt, saw_failure, "the sweep must reach the paste copy")
}

@(test)
commit_allocation_failure_keeps_original :: proc(tt: ^testing.T) {
	saw_failure := false
	for n in 1 ..= SWEEP_LIMIT {
		fs := Fail_State{backing = context.allocator}
		f: Fixture
		if !fixture_init(tt, &f, "abc", allocator = fail_allocator(&fs)) {return}
		set_sel(&f, 3, 3)
		dispatch(&f.p, Event{kind = .Mark, text = "かな"})
		if !testing.expect(tt, marked_range(&f.p).present, "composing") {
			fixture_destroy(tt, &f)
			return
		}
		fs.fail_at = fs.count + n
		r := dispatch(&f.p, Event{kind = .Commit, text = "日本"})
		fs.fail_at = 0
		text := panel_text(&f)
		testing.expectf(tt, text == "abc" || text == "abc日本", "n=%d: text %q", n, text)
		testing.expectf(tt, !marked_range(&f.p).present, "n=%d: the preview must be gone on every path", n)
		if r.err == .Allocation {
			saw_failure = true
		}
		if r.err == .None {
			testing.expectf(tt, text == "abc日本", "n=%d: successful commit left %q", n, text)
		}
		fixture_destroy(tt, &f)
	}
	testing.expect(tt, saw_failure, "the sweep must reach the payload copy")
}

@(test)
begin_native_allocation_failure_is_reported :: proc(tt: ^testing.T) {
	fs := Fail_State{backing = context.allocator}
	f: Fixture
	if !fixture_init(tt, &f, "abc") {return}
	defer fixture_destroy(tt, &f)
	sc := Screen_Test{h = 300}
	b: Bridge
	if !new_bridge(tt, &f, &sc, &b, fail_allocator(&fs)) {return}
	defer bridge_destroy(&b)
	set_sel(&f, 3, 3)
	testing.expect_value(tt, bridge_sync(&b), Error.None)
	// The payload copy is the first allocation of the delivery.
	fs.fail_at = fs.count + 1
	err, _ := bridge_mark(&b, "に", ime.Range{1, 0}, ime.MISSING)
	fs.fail_at = 0
	testing.expect_value(tt, err, ime.Error.Allocation)
	testing.expect_value(tt, panel_text(&f), "abc")
	testing.expect(tt, !marked_range(&f.p).present, "no composition")
	testing.expect(tt, !b.in_delivery, "the delivery never opened")
	testing.expect_value(tt, session_text(&b), "abc")
	// The bridge still works afterwards.
	err, _ = bridge_mark(&b, "に", ime.Range{1, 0}, ime.MISSING)
	testing.expect_value(tt, err, ime.Error.None)
	testing.expect_value(tt, panel_text(&f), "abcに")
	agree(tt, &b, "after recovery")
}

// ---------------------------------------------------------------------------
// Finding 5: a failed acceptance aborts the dependent action

Abort_Case :: enum {
	Undo,
	Paste,
	Cut,
	Strike,
	Down,
}

run_abort_sweep :: proc(tt: ^testing.T, which: Abort_Case) {
	saw_failure, saw_success := false, false
	for n in 0 ..= SWEEP_LIMIT { // n=0 is the control without an injected failure.
		fs := Fail_State{backing = context.allocator}
		f: Fixture
		if !fixture_init(tt, &f, "abc", allocator = fail_allocator(&fs)) {return}
		// A cut over a selected range must leave both the clipboard and the preview
		// alone when the preview cannot be committed.
		set_sel(&f, 0 if which == .Cut || which == .Strike else 3, 3)
		click: rl.Point // the glyph of 'a', measured while the layout is current
		if which == .Down {
			// set_sel invalidates the previous plan. Measure only after refreshing it.
			if !testing.expect_value(tt, layout(&f.p), Error.None) {
				fixture_destroy(tt, &f)
				return
			}
			pt, pok := point_of_units(&f, 0, 1)
			if !testing.expect(tt, pok, "glyph rectangle") {
				fixture_destroy(tt, &f)
				return
			}
			click = pt
		}
		dispatch(&f.p, Event{kind = .Mark, text = "かな"})
		if !testing.expect(tt, marked_range(&f.p).present, "composing") {
			fixture_destroy(tt, &f)
			return
		}
		clip := Memory_Clip{value = "XY", present = true, read_ok = true, write_ok = true}
		if n > 0 {fs.fail_at = fs.count + n}
		r: Result
		switch which {
		case .Undo:
			r = dispatch(&f.p, key("z", {.Command}))
		case .Paste:
			r = dispatch(&f.p, key("v", {.Command}), mem_clipboard(&clip))
		case .Cut:
			r = dispatch(&f.p, key("x", {.Command}), mem_clipboard(&clip))
		case .Strike:
			r = dispatch(&f.p, key("X", {.Command, .Shift}), mem_clipboard(&clip))
		case .Down:
			r = dispatch(&f.p, Event{kind = .Down, x = f64(click.x), y = f64(click.y)})
		}
		fs.fail_at = 0
		text := panel_text(&f)
		if r.err != .None {
			saw_failure = true
		} else {
			saw_success = true
		}
		switch which {
		case .Undo:
			testing.expectf(tt, r.err == .None && text == "abc" && state(&f.p).history.redo == 0 &&
				!marked_range(&f.p).present, "n=%d: undo must cancel only the live mark", n)
		case .Paste:
			// The paste is never applied at the pre-composition selection after a lost composition.
			testing.expectf(tt, text != "abcXY", "n=%d: paste applied after a failed acceptance", n)
			if r.err == .None {
				testing.expectf(tt, text == "abcかなXY", "n=%d: text %q", n, text)
			}
		case .Cut, .Strike:
			a, hd := endpoints(&f)
			testing.expectf(tt, clip.writes == 0, "n=%d: unexpected clipboard write", n)
			testing.expectf(tt, len(rc.spans(&f.p.cmds)) == 0, "n=%d: formatted a restored selection", n)
			if r.err != .None {
				testing.expectf(tt, rc.text(&f.p.cmds) == "abc" && text == "かな" && a == 6 && hd == 6, "n=%d: preview changed %q [%d,%d]", n, text, a, hd)
			} else {
				testing.expectf(tt, text == "かな" && a == 6 && hd == 6, "n=%d: commit %q [%d,%d]", n, text, a, hd)
			}
		case .Down:
			// The pointer never captures after a failed acceptance, and never moves the caret.
			if r.err != .None {
				testing.expectf(tt, !f.p.dragging, "n=%d: failed acceptance still started a drag", n)
				a, hd := endpoints(&f)
				testing.expectf(tt, !(a == 0 && hd == 0), "n=%d: failed acceptance still moved the caret to the click", n)
			} else {
				testing.expectf(tt, f.p.dragging, "n=%d: a clean down captures the pointer", n)
			}
		}
		if marked_range(&f.p).present {
			testing.expectf(tt, r.err != .None && rc.text(&f.p.cmds) == "abc", "n=%d: only a refused settlement keeps the mark", n)
			retry := dispatch(&f.p, Event{kind=.Unmark})
			testing.expectf(tt, retry.err == .None && !marked_range(&f.p).present, "n=%d: retry commits", n)
		}
		delete(clip.written)
		fixture_destroy(tt, &f)
	}
	testing.expect_value(tt, saw_failure, which != .Undo)
	testing.expect(tt, saw_success, "the sweep must also cover a successful acceptance")
}

@(test)
failed_acceptance_aborts_undo :: proc(tt: ^testing.T) {
	run_abort_sweep(tt, .Undo)
}

@(test)
failed_acceptance_aborts_paste :: proc(tt: ^testing.T) {
	run_abort_sweep(tt, .Paste)
}

@(test)
failed_acceptance_aborts_cut :: proc(tt: ^testing.T) {
	run_abort_sweep(tt, .Cut)
}

@(test)
failed_acceptance_aborts_strike :: proc(tt: ^testing.T) {
	run_abort_sweep(tt, .Strike)
}

@(test)
failed_acceptance_aborts_pointer_down :: proc(tt: ^testing.T) {
	run_abort_sweep(tt, .Down)
}

// ---------------------------------------------------------------------------
// Finding 3: an explicit replacement inside a mark

@(test)
bridge_explicit_mark_inside_active_mark :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "abc") {return}
	defer fixture_destroy(tt, &f)
	sc := Screen_Test{h = 300}
	b: Bridge
	if !new_bridge(tt, &f, &sc, &b) {return}
	defer bridge_destroy(&b)
	set_sel(&f, 3, 3)
	bridge_sync(&b)
	err, _ := bridge_mark(&b, "かな", ime.Range{2, 0}, ime.MISSING)
	testing.expect_value(tt, err, ime.Error.None)
	testing.expect_value(tt, panel_text(&f), "abcかな")
	// Replace only the last mark scalar (line units 4..5) with X.
	err, _ = bridge_mark(&b, "X", ime.Range{1, 0}, ime.Range{4, 1})
	testing.expect_value(tt, err, ime.Error.None)
	testing.expect_value(tt, panel_text(&f), "abcかX")
	m := marked_range(&f.p)
	testing.expect(tt, m.present && m.value == rc.UTF16_Range{4, 5}, "the mark covers only the new text")
	agree(tt, &b, "explicit mark inside the mark")
	// The whole interval is still one undoable edit on commit.
	hist0 := state(&f.p).history
	commit_err, r := bridge_insert(&b, "日", ime.MISSING)
	testing.expect_value(tt, commit_err, ime.Error.None)
	testing.expect(tt, r.changed, "commit changes the document")
	testing.expect_value(tt, state(&f.p).history.undo, hist0.undo + 1)
	testing.expect(tt, !marked_range(&f.p).present, "composition ended")
	agree(tt, &b, "commit after the explicit mark")
}

@(test)
bridge_empty_explicit_mark_ends_composition :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "abc") {return}
	defer fixture_destroy(tt, &f)
	sc := Screen_Test{h = 300}
	b: Bridge
	if !new_bridge(tt, &f, &sc, &b) {return}
	defer bridge_destroy(&b)
	set_sel(&f, 3, 3)
	bridge_sync(&b)
	bridge_mark(&b, "かな", ime.Range{2, 0}, ime.MISSING)
	// Gekko may refuse an empty mark; when it accepts one the composition must end and the
	// remaining text stays. Either way the session and the panel agree afterwards.
	err, _ := bridge_mark(&b, "", ime.Range{0, 0}, ime.Range{4, 1})
	if err == .None {
		testing.expect(tt, !marked_range(&f.p).present, "an empty replacement ends the composition")
		testing.expect_value(tt, panel_text(&f), "abcか")
	}
	testing.expectf(tt, consistent(&b) || b.repairs > 0, "session and panel agree (err %v)", err)
	testing.expect(tt, !b.dead, "bridge alive")
}

// Headless form of the same rule (the interval is replaced by the final payload exactly once).
@(test)
explicit_mark_inside_tracks_new_text_only :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "ab") {return}
	defer fixture_destroy(tt, &f)
	set_sel(&f, 2, 2)
	dispatch(&f.p, Event{kind = .Mark, text = "かな"})
	dispatch(&f.p, Event{kind = .Mark, text = "X", target = rc.Optional_Range{true, rc.UTF16_Range{3, 4}}})
	m := marked_range(&f.p)
	testing.expect(tt, m.present && m.value == rc.UTF16_Range{3, 4}, "mark covers X only")
	hist0 := state(&f.p).history
	dispatch(&f.p, Event{kind = .Commit, text = "Y"})
	testing.expect_value(tt, panel_text(&f), "abかY")
	testing.expect_value(tt, state(&f.p).history.undo, hist0.undo + 1)
	dispatch(&f.p, key("z", {.Command}))
	testing.expect_value(tt, panel_text(&f), "ab")
}

// ---------------------------------------------------------------------------
// Finding 4: native range validation in the multiline path

@(test)
multiline_insert_validates_explicit_ranges :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "x\na😀b") {return}
	defer fixture_destroy(tt, &f)
	sc := Screen_Test{h = 300}
	b: Bridge
	if !new_bridge(tt, &f, &sc, &b) {return}
	defer bridge_destroy(&b)
	set_sel(&f, 8, 8)
	testing.expect_value(tt, bridge_sync(&b), Error.None)
	testing.expect_value(tt, session_text(&b), "a😀b")
	// Beyond the line, wrapping and in the middle of a surrogate pair.
	err, _ := bridge_insert(&b, "p\nq", ime.Range{9, 0})
	testing.expect_value(tt, err, ime.Error.Invalid_Range)
	err, _ = bridge_insert(&b, "p\nq", ime.Range{1, max(uint)})
	testing.expect_value(tt, err, ime.Error.Invalid_Range)
	err, _ = bridge_insert(&b, "p\nq", ime.Range{2, 0})
	testing.expect_value(tt, err, ime.Error.Invalid_Range)
	err, _ = bridge_insert(&b, "p\nq", ime.Range{0, 5})
	testing.expect_value(tt, err, ime.Error.Invalid_Range)
	testing.expect_value(tt, panel_text(&f), "x\na😀b")
	testing.expect(tt, !b.in_delivery, "no delivery left open")
	agree(tt, &b, "rejected ranges")
	// A valid range goes through the panel at the document offset of the projected line.
	err, _ = bridge_insert(&b, "p\nq", ime.Range{0, 0})
	testing.expect_value(tt, err, ime.Error.None)
	testing.expect_value(tt, panel_text(&f), "x\np\nqa😀b")
	agree(tt, &b, "valid multiline insert")
	// A valid replacement of the emoji (line units 2..4 of "qa😀b").
	set_sel(&f, uint(len("x\np\nqa😀b")), uint(len("x\np\nqa😀b")))
	bridge_sync(&b)
	err, _ = bridge_insert(&b, "m\nn", ime.Range{2, 2})
	testing.expect_value(tt, err, ime.Error.None)
	testing.expect_value(tt, panel_text(&f), "x\np\nqam\nnb")
}

@(test)
single_line_explicit_ranges_are_validated :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "a😀b") {return}
	defer fixture_destroy(tt, &f)
	sc := Screen_Test{h = 300}
	b: Bridge
	if !new_bridge(tt, &f, &sc, &b) {return}
	defer bridge_destroy(&b)
	set_sel(&f, 6, 6)
	bridge_sync(&b)
	for r in ([]ime.Range{{2, 0}, {9, 0}, {1, max(uint)}, {0, 99}}) {
		err, _ := bridge_mark(&b, "に", ime.Range{1, 0}, r)
		testing.expectf(tt, err == .Invalid_Range, "mark %v: %v", r, err)
		err, _ = bridge_insert(&b, "に", r)
		testing.expectf(tt, err == .Invalid_Range, "insert %v: %v", r, err)
	}
	testing.expect_value(tt, panel_text(&f), "a😀b")
	testing.expect(tt, !marked_range(&f.p).present, "nothing composes")
	agree(tt, &b, "rejected ranges")
}

// ---------------------------------------------------------------------------
// Finding 6: cross-line implicit marks

@(test)
cross_line_implicit_mark_commit_and_cancel :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "ab\ncd") {return}
	defer fixture_destroy(tt, &f)
	sc := Screen_Test{h = 300}
	b: Bridge
	if !new_bridge(tt, &f, &sc, &b) {return}
	defer bridge_destroy(&b)
	set_sel(&f, 1, 4) // "b\nc": the selection leaves the projected line
	bridge_sync(&b)
	hist0 := state(&f.p).history

	// Mark, then cancel: the original text and the directed selection return.
	err, _ := bridge_mark(&b, "に", ime.Range{1, 0}, ime.MISSING)
	testing.expect_value(tt, err, ime.Error.None)
	testing.expect_value(tt, panel_text(&f), "aにd")
	testing.expect(tt, marked_range(&f.p).present, "composing over the cross-line selection")
	agree(tt, &b, "cross-line mark")
	_, handled := bridge_do_command_pair(&b, true)
	testing.expect(tt, handled, "cancelOperation")
	testing.expect_value(tt, panel_text(&f), "ab\ncd")
	a, h := endpoints(&f)
	testing.expect(tt, a == 1 && h == 4, "the directed selection is preserved on cancel")
	testing.expect_value(tt, state(&f.p).history, hist0)
	agree(tt, &b, "cross-line cancel")

	// Mark, then commit: one undo entry; the session reprojects around the result.
	bridge_sync(&b)
	err, _ = bridge_mark(&b, "に", ime.Range{1, 0}, ime.MISSING)
	testing.expect_value(tt, err, ime.Error.None)
	err, _ = bridge_insert(&b, "日", ime.MISSING)
	testing.expect_value(tt, err, ime.Error.None)
	testing.expect_value(tt, panel_text(&f), "a日d")
	testing.expect_value(tt, state(&f.p).history.undo, hist0.undo + 1)
	testing.expect_value(tt, session_text(&b), "a日d")
	agree(tt, &b, "cross-line commit")
	dispatch(&f.p, key("z", {.Command}))
	testing.expect_value(tt, panel_text(&f), "ab\ncd")

	// A direct implicit commit over the selection reprojects instead of repairing.
	set_sel(&f, 1, 4)
	bridge_sync(&b)
	err, _ = bridge_insert(&b, "Z", ime.MISSING)
	testing.expect_value(tt, err, ime.Error.None)
	testing.expect_value(tt, panel_text(&f), "aZd")
	agree(tt, &b, "cross-line direct commit")
}

// ---------------------------------------------------------------------------
// Finding 2: once-per-delivery notification and invalidation

Counts :: struct {
	notified, invalidated: int,
	last:                  Result,
}

count_notify :: proc(user: rawptr, r: Result) {
	c := (^Counts)(user)
	c.notified += 1
	c.last = r
}

count_invalidate :: proc(user: rawptr) {
	(^Counts)(user).invalidated += 1
}

@(test)
native_deliveries_notify_and_invalidate_once :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "abc") {return}
	defer fixture_destroy(tt, &f)
	sc := Screen_Test{h = 300}
	b: Bridge
	if !new_bridge(tt, &f, &sc, &b) {return}
	defer bridge_destroy(&b)
	c: Counts
	b.user = &c
	b.notify = count_notify
	b.invalidate = count_invalidate
	set_sel(&f, 3, 3)
	bridge_sync(&b)

	bridge_mark(&b, "に", ime.Range{1, 0}, ime.MISSING)
	testing.expect_value(tt, c.notified, 1)
	testing.expect_value(tt, c.invalidated, 1)
	testing.expect(tt, c.last.input_changed, "the mark is reported")

	// Escape: cancelOperation: through doCommandBySelector: cancels the composition.
	_, handled := bridge_do_command_pair(&b, true)
	testing.expect(tt, handled, "cancelOperation is handled")
	testing.expect_value(tt, c.notified, 2)
	testing.expect_value(tt, c.invalidated, 2)
	testing.expect(tt, !marked_range(&f.p).present, "Escape cancels the composition")
	testing.expect_value(tt, panel_text(&f), "abc")

	// A rejected delivery notifies nobody.
	err, _ := bridge_mark(&b, "に", ime.Range{1, 0}, ime.Range{9, 0})
	testing.expect_value(tt, err, ime.Error.Invalid_Range)
	testing.expect_value(tt, c.notified, 2)
	testing.expect_value(tt, c.invalidated, 2)

	// A commit is exactly one more delivery.
	bridge_insert(&b, "x", ime.MISSING)
	testing.expect_value(tt, c.notified, 3)
	testing.expect_value(tt, c.invalidated, 3)
}

// ---------------------------------------------------------------------------
// Finding 5: adapter lifetime

dummy_viewport :: proc(user: rawptr, metrics: window.Metrics, active: bool) -> Viewport {
	return {}
}

@(test)
destroy_and_second_run_are_refused_while_adapter_is_active :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "abc") {return}
	defer fixture_destroy(tt, &f)
	f.p.adapters = 1 // what run_window holds for the whole run
	testing.expect_value(tt, destroy(&f.p), Error.Busy)
	testing.expect(tt, f.p.ready, "the panel survives a refused destroy")
	_, err := run_window(&f.p, window.Config{}, Client{viewport = dummy_viewport})
	testing.expect_value(tt, err, Error.Busy)
	testing.expect_value(tt, f.p.adapters, 1) // a refused second run does not unpin
	f.p.adapters = 0
	testing.expect_value(tt, panel_text(&f), "abc")
}

// ---------------------------------------------------------------------------
// Finding 8: spurious invalidation

@(test)
clipboard_failure_does_not_invalidate_layout :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "abc") {return}
	defer fixture_destroy(tt, &f)
	set_sel(&f, 0, 2)
	testing.expect_value(tt, layout(&f.p), Error.None)
	testing.expect(tt, state(&f.p).current, "layout is current")
	gen := state(&f.p).generation

	failing := Memory_Clip{read_ok = false, write_ok = false}
	r := dispatch(&f.p, key("v", {.Command}), mem_clipboard(&failing))
	testing.expect_value(tt, r.err, Error.Clipboard)
	r = dispatch(&f.p, key("c", {.Command}), mem_clipboard(&failing))
	testing.expect_value(tt, r.err, Error.Clipboard)
	r = dispatch(&f.p, key("x", {.Command}), mem_clipboard(&failing))
	testing.expect_value(tt, r.err, Error.Clipboard)
	testing.expect_value(tt, panel_text(&f), "abc") // cut deletes only after a successful write
	testing.expect(tt, state(&f.p).current, "an error alone keeps the layout current")
	testing.expect_value(tt, state(&f.p).generation, gen)
}

@(test)
lose_focus_reports_selection_only_when_endpoints_move :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "abc") {return}
	defer fixture_destroy(tt, &f)
	set_sel(&f, 2, 1)
	res := configure(&f.p, test_viewport(1, false), f.style)
	testing.expect_value(tt, res.err, Error.None)
	testing.expect(tt, res.input_changed, "blur invalidates native input")
	testing.expect(tt, !res.selection_changed, "unchanged endpoints are not a selection change")
	a, h := endpoints(&f)
	testing.expect(tt, a == 2 && h == 1, "direction survives blur")

	// With a composition the accepted preview may move the caret: that one is reported.
	res = configure(&f.p, test_viewport(1, true), f.style)
	testing.expect_value(tt, res.err, Error.None)
	set_sel(&f, 3, 3)
	dispatch(&f.p, Event{kind = .Mark, text = "に"})
	res = configure(&f.p, test_viewport(1, false), f.style)
	testing.expect_value(tt, res.err, Error.None)
	testing.expect(tt, !marked_range(&f.p).present, "blur ends the composition")
	testing.expect_value(tt, panel_text(&f), "abcに")
	a, h = endpoints(&f)
	testing.expect(tt, a == h && h == uint(len("abcに")), "the caret follows the accepted text")
}

@(test)
insert_element_clears_the_preferred_column :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "abcd\nx") {return}
	defer fixture_destroy(tt, &f)
	set_sel(&f, 4, 4)
	dispatch(&f.p, key("down"))
	testing.expect(tt, f.p.has_pref, "a vertical move records the column")
	dispatch(&f.p, Event{kind = .Insert_Element, media = rich.Custom{"k", "p"}})
	testing.expect(tt, !f.p.has_pref, "an inserted element clears the preferred column")
}

// ---------------------------------------------------------------------------
// Finding 7: validated style and geometry

@(test)
non_finite_style_and_geometry_are_rejected :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "abc") {return}
	defer fixture_destroy(tt, &f)
	nan := f32(math.nan_f32())
	gen := state(&f.p).generation
	bad := f.style
	bad.foreground = {nan, 0, 0, 1}
	testing.expect_value(tt, configure(&f.p, test_viewport(1), bad).err, Error.Invalid)
	bad = f.style
	bad.caret = {0, 0, 0, nan}
	testing.expect_value(tt, configure(&f.p, test_viewport(1), bad).err, Error.Invalid)
	bad = f.style
	bad.composition = {0, nan, 0, 1}
	testing.expect_value(tt, configure(&f.p, test_viewport(1), bad).err, Error.Invalid)
	bad = f.style
	bad.gutter.size = nan
	testing.expect_value(tt, configure(&f.p, test_viewport(1), bad).err, Error.Invalid)
	bad = f.style
	bad.gutter.line_height = math.inf_f32(1)
	testing.expect_value(tt, configure(&f.p, test_viewport(1), bad).err, Error.Invalid)
	bad = f.style
	bad.gutter.background = {0, 0, nan, 1}
	testing.expect_value(tt, configure(&f.p, test_viewport(1), bad).err, Error.Invalid)
	bad = f.style
	bad.gutter.foreground = {0, 0, 0, math.inf_f32(-1)}
	testing.expect_value(tt, configure(&f.p, test_viewport(1), bad).err, Error.Invalid)

	vp := test_viewport(1)
	vp.bounds.x = math.nan_f64()
	testing.expect_value(tt, configure(&f.p, vp, f.style).err, Error.Invalid)
	vp = test_viewport(1)
	vp.bounds.x = 1e300
	testing.expect_value(tt, configure(&f.p, vp, f.style).err, Error.Invalid)
	vp = test_viewport(1)
	vp.bounds.y = -1e300
	testing.expect_value(tt, configure(&f.p, vp, f.style).err, Error.Invalid)
	vp = test_viewport(1)
	vp.bounds.width = 1e300
	testing.expect_value(tt, configure(&f.p, vp, f.style).err, Error.Invalid)
	vp = test_viewport(1)
	vp.clip.y = math.inf_f64(1)
	testing.expect_value(tt, configure(&f.p, vp, f.style).err, Error.Invalid)

	// Invalid input changes nothing: the layout stays current and the panel stays usable.
	testing.expect_value(tt, state(&f.p).generation, gen)
	testing.expect_value(tt, layout(&f.p), Error.None)
	testing.expect(tt, state(&f.p).current, "still current")
	testing.expect(tt, dispatch(&f.p, key("x")).changed, "still editable")
}

// ---------------------------------------------------------------------------
// Finding 7: a wrapped caret request reports the endpoint its fragment covers

@(test)
wrapped_caret_reports_covered_endpoint :: proc(tt: ^testing.T) {
	sb := strings.builder_make()
	defer strings.builder_destroy(&sb)
	for _ in 0 ..< 60 {
		strings.write_string(&sb, "word ")
	}
	long := strings.to_string(sb)
	for scale in ([]f64{1, 2}) {
		f: Fixture
		if !fixture_init(tt, &f, long, scale) {return}
		sc := Screen_Test{ox = 100, oy = 50, h = 300}
		b: Bridge
		if !new_bridge(tt, &f, &sc, &b) {
			fixture_destroy(tt, &f)
			return
		}
		set_sel(&f, 0, 0)
		bridge_sync(&b)
		testing.expect_value(tt, layout(&f.p), Error.None)
		v := ime.session_read(&b.session)
		n := len(v.text)
		_, hi_out, ok := bridge_caret(&b, v, 0, n)
		testing.expectf(tt, ok, "scale %v: caret bounds", scale)
		testing.expectf(tt, hi_out > 0 && hi_out < n, "scale %v: the first row ends at %d, not %d", scale, hi_out, n)
		// A request inside one row reports exactly the requested end.
		_, hi_row, ok2 := bridge_caret(&b, v, 0, 4)
		testing.expect(tt, ok2 && hi_row == 4, "single-row span is reported as asked")
		bridge_destroy(&b)
		fixture_destroy(tt, &f)
	}
}
