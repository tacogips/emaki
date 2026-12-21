#+test
package emaki_strip

// The two fixed cases that crates/emaki-core/tests/lean_oracle/strip.rs asserts apart from the
// oracle comparison. The expected values are the ones that Rust test hard codes. They are not
// read from this package. The random half of that Rust test (240 sequences of 32 raw operations
// including the unknown opcode 99) is covered by the 4480 compiled Rust transitions in
// tests/strip_oracle and by differential_test.odin. Odin commands are typed, so a raw opcode
// that selects no command has no counterpart.

import "core:testing"

@(test)
test_lean_family_overview_round_trip_then_focus_last_column :: proc(t: ^testing.T) {
	f: Fault
	s: Strip
	new_strip(&s, &f)
	defer release(&s)
	vw := u64(1200)
	for pane in u64(1) ..= 3 {
		must(t, &s, cmd_insert_column_after(pane, fixed_width(600)), vw)
	}
	must(t, &s, cmd_focus_column(0), vw)
	must(t, &s, cmd_toggle_overview(45), vw)
	snap, ok := snapshot(&s)
	testing.expect(t, ok, "snapshot")
	testing.expect_value(t, snap.mode.zoom_pct, u32(45))
	must(t, &s, cmd_toggle_overview(45), vw)
	snap, ok = snapshot(&s)
	testing.expect(t, ok, "snapshot")
	testing.expect_value(t, snap.mode.zoom_pct, u32(0))
	must(t, &s, cmd_focus_column(2), vw)
	snap, ok = snapshot(&s)
	testing.expect(t, ok, "snapshot")
	testing.expect_value(t, snap.focus_column, u64(2))
	testing.expect_value(t, snap.camera_x, u64(600))
	testing.expect_value(t, snap.columns, u64(3))
	// The visible window [600, 1800) shows columns 1 and 2 only.
	cursor, vok := visible_columns(&s, vw, snap.camera_x, snap.camera_x + vw)
	testing.expect(t, vok, "visible columns")
	first, more := cursor_next(&cursor)
	testing.expect(t, more && first.index == 1, "column 1 is visible")
	second, more2 := cursor_next(&cursor)
	testing.expect(t, more2 && second.index == 2, "column 2 is visible")
	_, more3 := cursor_next(&cursor)
	testing.expect(t, !more3, "no third visible column")
}

@(test)
test_lean_family_close_on_empty_then_insert_and_close_again :: proc(t: ^testing.T) {
	f: Fault
	s: Strip
	new_strip(&s, &f)
	defer release(&s)
	vw := u64(1200)
	// Closing an unknown pane on an empty strip succeeds as a no-op.
	must(t, &s, cmd_close_pane(1), vw)
	snap, _ := snapshot(&s)
	testing.expect_value(t, snap.columns, u64(0))
	must(t, &s, cmd_insert_column_after(1, fixed_width(100)), vw)
	snap, _ = snapshot(&s)
	testing.expect_value(t, snap.columns, u64(1))
	must(t, &s, cmd_close_pane(1), vw)
	snap, _ = snapshot(&s)
	testing.expect_value(t, snap.columns, u64(0))
	testing.expect_value(t, snap.focus_column, u64(0))
	testing.expect_value(t, snap.camera_x, u64(0))
	testing.expect(t, !snap.has_focus_pane, "no focused pane")
	cursor, vok := visible_columns(&s, vw, 0, vw)
	testing.expect(t, vok, "visible columns on an empty strip")
	_, more := cursor_next(&cursor)
	testing.expect(t, !more, "nothing visible")
}
