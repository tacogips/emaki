#+build darwin
#+test
package rich_editor

// Round 4 regressions (review-r3.md R3-2, R3-3, R3-4): empty cross-line implicit marks, the
// lifetime of the reseeded-composition flag, allocation failure while opening a delivery and the
// preferred column after an empty explicit mark. No window, no GUI.

import "core:testing"
import ime "../../vendor/gekko/ime"
import rc "../rich_commands"

// R3-2.1: an empty implicit mark over a cross-line selection is a deletion, not a divergence.
@(test)
empty_cross_line_implicit_mark_deletes_without_repair :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "ab\ncd") {return}
	defer fixture_destroy(tt, &f)
	sc := Screen_Test{h = 300}
	b: Bridge
	if !new_bridge(tt, &f, &sc, &b) {return}
	defer bridge_destroy(&b)
	set_sel(&f, 1, 4) // "b\nc"
	bridge_sync(&b)
	repairs0 := b.repairs
	err, _ := bridge_mark(&b, "", ime.Range{0, 0}, ime.MISSING)
	testing.expect_value(tt, err, ime.Error.None)
	testing.expect_value(tt, panel_text(&f), "ad")
	testing.expect(tt, !f.p.comp.active, "an empty mark composes nothing")
	testing.expect_value(tt, b.repairs, repairs0)
	testing.expect(tt, !b.cross_comp, "no reseeded composition remains")
	agree(tt, &b, "empty cross-line mark")
}

// R3-2.2: cross_comp is bound to the composition it was set for.
@(test)
cross_comp_does_not_outlive_its_composition :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "ab\ncd") {return}
	defer fixture_destroy(tt, &f)
	sc := Screen_Test{h = 300}
	b: Bridge
	if !new_bridge(tt, &f, &sc, &b) {return}
	defer bridge_destroy(&b)
	set_sel(&f, 1, 4)
	bridge_sync(&b)
	err, _ := bridge_mark(&b, "に", ime.Range{1, 0}, ime.MISSING)
	testing.expect_value(tt, err, ime.Error.None)
	testing.expect(tt, b.cross_comp, "the cross-line composition is flagged")
	testing.expect_value(tt, b.cross_serial, f.p.serial)

	// A non-native end of the composition (headless cancel) clears the flag on resync.
	dispatch(&f.p, Event{kind = .Cancel})
	testing.expect(tt, !f.p.comp.active, "composition ended outside the native path")
	testing.expect_value(tt, bridge_sync(&b), Error.None)
	testing.expect(tt, !b.cross_comp, "idle resync clears cross_comp")
	agree(tt, &b, "after headless cancel")

	// A different composition (new serial) never inherits the flag.
	err, _ = bridge_mark(&b, "に", ime.Range{1, 0}, ime.MISSING)
	testing.expect_value(tt, err, ime.Error.None)
	testing.expect(tt, f.p.comp.active, "composing again")
	b.cross_comp = true
	b.cross_serial = f.p.serial - 1 // stale: describes an earlier composition
	testing.expect_value(tt, bridge_sync(&b), Error.None)
	testing.expect(tt, !b.cross_comp, "a replaced composition drops the flag")
}

// R3-2.2: an explicit mark outside the cross-line interval replaces the composition; whatever
// the panel decides, the flag never refers to a different serial.
@(test)
cross_comp_follows_replacement_composition :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "ab\ncd") {return}
	defer fixture_destroy(tt, &f)
	sc := Screen_Test{h = 300}
	b: Bridge
	if !new_bridge(tt, &f, &sc, &b) {return}
	defer bridge_destroy(&b)
	set_sel(&f, 1, 4)
	bridge_sync(&b)
	err, _ := bridge_mark(&b, "に", ime.Range{1, 0}, ime.MISSING)
	testing.expect_value(tt, err, ime.Error.None)
	testing.expect(tt, b.cross_comp && f.p.comp.active, "start with a multiline replacement")
	err, _ = bridge_mark(&b, "x", ime.Range{1, 0}, ime.Range{0, 1}) // replace the initial a
	testing.expect_value(tt, err, ime.Error.None)
	testing.expect(tt, !b.cross_comp || b.cross_serial == f.p.serial, "flag is bound to the live composition")
	if f.p.comp.active {
		testing.expect(tt, !b.cross_comp, "a replacement composition is not cross-line")
	}
}

// R3-3 (allocation failure in native_begin, multiline wrap_insert clearing session.last) is
// covered through the real AppKit wrappers in window_test.odin: run_win_insert_paths and
// run_win_native_begin_allocation_failure send insertText: / setMarkedText: to a registered
// view bound to a Host. begin_native itself is covered by begin_native_allocation_failure_is_reported
// in round2_test.odin.

// R3-4: an explicit empty mark that moves the caret resets the preferred column.
@(test)
empty_explicit_mark_resets_preferred_column :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "abc\ndef") {return}
	defer fixture_destroy(tt, &f)
	set_sel(&f, 5, 5)
	f.p.has_pref = true
	r := dispatch(&f.p, Event{kind = .Mark, text = "", target = rc.Optional_Range{true, rc.UTF16_Range{1, 1}}})
	testing.expect_value(tt, r.err, Error.None)
	a, h := endpoints(&f)
	testing.expect(tt, a == 1 && h == 1, "caret moved to the target")
	testing.expect(tt, !f.p.has_pref, "the preferred column is reset")
}
