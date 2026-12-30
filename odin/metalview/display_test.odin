#+build darwin
#+test
package metalview

// Display-map tests: tabs, UTF-8, the CRLF omission and the hard-break replacement
// policy. Pure CPU; no GPU or fonts.
// Run: odin test odin/metalview -out:"$(raven home --create)/metalview-test"

import "core:testing"

@(private = "file")
build :: proc(t: ^testing.T, m: ^Display_Map, src: string, has_lf: bool) -> bool {
	err := display_map_init(m, src, has_lf)
	return testing.expectf(t, err == .None, "display_map_init(%q): %v", src, err)
}

@(test)
test_tabs_keep_utf8_offsets :: proc(t: ^testing.T) {
	// 猫(3) 😀(4) TAB 犬(3) TAB X: tab at column 2 -> 2 spaces, tab at column 5 -> 3.
	src := "猫😀\t犬\tX"
	m: Display_Map
	if !build(t, &m, src, false) {return}
	defer display_map_destroy(&m)
	testing.expect_value(t, m.display, "猫😀  犬   X")
	testing.expect(t, !m.identity)
	testing.expect_value(t, display_of_source(&m, 8), 9) // after the first tab
	testing.expect_value(t, source_of_display(&m, 8), 7) // inside the tab: floor to its start
	testing.expect_value(t, source_of_display(&m, 9), 8)
	testing.expect_value(t, display_of_source(&m, 0), 0)
	testing.expect_value(t, display_of_source(&m, len(src)), len(m.display))
	testing.expect_value(t, source_of_display(&m, len(m.display)), len(src))
	// First pair is (0,0) and both columns never decrease.
	testing.expect_value(t, m.pairs[0], [2]int{0, 0})
	for i in 1 ..< len(m.pairs) {
		testing.expect(t, m.pairs[i][0] > m.pairs[i - 1][0] && m.pairs[i][1] >= m.pairs[i - 1][1])
	}
	// An interior source byte floors to the scalar before it.
	testing.expect_value(t, display_of_source(&m, 1), 0)
	testing.expect_value(t, display_of_source(&m, 5), 3)
}

@(test)
test_identity_and_empty :: proc(t: ^testing.T) {
	m: Display_Map
	if !build(t, &m, "plain", false) {return}
	testing.expect(t, m.identity)
	testing.expect_value(t, m.display, "plain")
	display_map_destroy(&m)

	if !build(t, &m, "", false) {return}
	testing.expect(t, m.identity)
	testing.expect_value(t, len(m.pairs), 1)
	testing.expect_value(t, display_of_source(&m, 0), 0)
	testing.expect_value(t, source_of_display(&m, 99), 0)
	display_map_destroy(&m)
}

@(test)
test_crlf_cr_is_zero_width_and_earliest :: proc(t: ^testing.T) {
	// Row text of "ab\r\n" is "ab\r" and the row has an LF.
	m: Display_Map
	if !build(t, &m, "ab\r", true) {return}
	testing.expect_value(t, m.display, "ab")
	testing.expect(t, !m.identity, "omitted CR must not look like identity")
	testing.expect_value(t, display_of_source(&m, 3), 2)
	testing.expect_value(t, display_of_source(&m, 2), 2)
	// The coincident end maps to the EARLIEST source boundary, before the CR.
	testing.expect_value(t, source_of_display(&m, 2), 2)
	testing.expect_value(t, source_of_display(&m, 100), 2)
	display_map_destroy(&m)

	if !build(t, &m, "\r", true) { // "\r\n"
		return
	}
	testing.expect_value(t, m.display, "")
	testing.expect_value(t, source_of_display(&m, 0), 0)
	testing.expect_value(t, display_of_source(&m, 1), 0)
	display_map_destroy(&m)

	if !build(t, &m, "\t\r", true) { // "\t\r\n"
		return
	}
	testing.expect_value(t, m.display, "    ")
	testing.expect_value(t, source_of_display(&m, 4), 1)
	testing.expect_value(t, display_of_source(&m, 2), 4)
	display_map_destroy(&m)
}

@(test)
test_isolated_cr_and_other_breaks_are_replaced :: proc(t: ^testing.T) {
	// Isolated CR (no LF after the row) and CR in the middle are visible replacements.
	m: Display_Map
	if !build(t, &m, "ab\r", false) {return}
	testing.expect_value(t, m.display, "ab�")
	testing.expect_value(t, display_of_source(&m, 3), 5)
	testing.expect_value(t, source_of_display(&m, 5), 3)
	display_map_destroy(&m)

	if !build(t, &m, "a\rb", true) {return} // CR not last: replaced even with an LF
	testing.expect_value(t, m.display, "a�b")
	display_map_destroy(&m)

	for br in ([]string{"\v", "\f", "\u0085", " ", " ", "\n"}) {
		src := br
		if !build(t, &m, src, false) {return}
		testing.expect_value(t, m.display, "�")
		testing.expect_value(t, len(m.pairs), 2)
		testing.expect_value(t, m.pairs[1], [2]int{len(src), 3})
		testing.expect_value(t, source_of_display(&m, 3), len(src))
		display_map_destroy(&m)
	}
}

@(test)
test_tab_stops_follow_columns :: proc(t: ^testing.T) {
	m: Display_Map
	if !build(t, &m, "a\tb\t\tc", false) {return}
	defer display_map_destroy(&m)
	// a(col1) TAB->3 spaces (col4) b(col5) TAB->3 (col8) TAB->4 (col12) c
	testing.expect_value(t, m.display, "a   b       c")
	testing.expect_value(t, len(m.display), 1 + 3 + 1 + 3 + 4 + 1)
}

@(test)
test_invalid_utf8_rejected :: proc(t: ^testing.T) {
	m: Display_Map
	bad := "a\xffb"
	err := display_map_init(&m, bad, false)
	testing.expect_value(t, err, Display_Error.Invalid_UTF8)
	testing.expect_value(t, len(m.pairs), 0)
	testing.expect_value(t, m.display, "")
	trunc := "\xe3\x81"
	testing.expect_value(t, display_map_init(&m, trunc, false), Display_Error.Invalid_UTF8)
}

@(test)
test_scalar_boundary :: proc(t: ^testing.T) {
	s := "a猫"
	testing.expect(t, is_scalar_boundary(s, 0))
	testing.expect(t, is_scalar_boundary(s, 1))
	testing.expect(t, !is_scalar_boundary(s, 2))
	testing.expect(t, !is_scalar_boundary(s, 3))
	testing.expect(t, is_scalar_boundary(s, 4))
	testing.expect(t, !is_scalar_boundary(s, 5))
	testing.expect(t, !is_scalar_boundary(s, -1))
	testing.expect(t, is_scalar_boundary("", 0))
}
