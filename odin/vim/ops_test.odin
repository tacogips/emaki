#+test
package vim

// Operator, insert-entry, visual, paste, prompt, search and ownership tests.
// Harness (Host, press, keys, expect_*) lives in vim_test.odin.

import "base:runtime"
import "core:mem"
import "core:testing"
import "../document"

// ---------------------------------------------------------------------------
// Insert entry

@(test)
test_insert_entries :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "hello world\nsecond", 3, 3)
	defer host_destroy(&h)
	press(t, &h, "i")
	expect_mode(t, &h, .Insert)
	expect_effect(t, h.eff, eff_move(3, 3))
	press(t, &h, "escape")
	// a moves one scalar ahead, capped at the row end.
	h.sel = document.Selection{3, 3}
	press(t, &h, "a")
	expect_effect(t, h.eff, eff_move(4, 4))
	expect_mode(t, &h, .Insert)
	press(t, &h, "escape")
	h.sel = document.Selection{11, 11}
	press(t, &h, "a")
	expect_effect(t, h.eff, eff_move(11, 11))
	press(t, &h, "escape")
	// A appends at the row end; I goes to the indent.
	h.sel = document.Selection{3, 3}
	press(t, &h, "A")
	expect_effect(t, h.eff, eff_move(11, 11))
	press(t, &h, "escape")
	press(t, &h, "I")
	expect_effect(t, h.eff, eff_move(0, 0))
	press(t, &h, "escape")

	h2: Host
	host_init(t, &h2, "  \tfoo", 5, 5)
	defer host_destroy(&h2)
	press(t, &h2, "I")
	expect_effect(t, h2.eff, eff_move(3, 3))
	h3: Host
	host_init(t, &h3, "éa", 0, 0)
	defer host_destroy(&h3)
	press(t, &h3, "a")
	expect_effect(t, h3.eff, eff_move(2, 2))
	press(t, &h3, "escape") // from column 1, one scalar left
	expect_sel(t, &h3, 0, 0)
}

@(test)
test_open_lines :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "hello world\nsecond", 3, 3)
	defer host_destroy(&h)
	// o inserts LF at the row end and advances one byte.
	press(t, &h, "o")
	expect_effect(t, h.eff, eff_replace(11, 11, "\n", 12, 12))
	expect_text(t, &h, "hello world\n\nsecond")
	expect_mode(t, &h, .Insert)
	expect_sel(t, &h, 12, 12)
	// Escape on the empty row stays at column zero.
	press(t, &h, "escape")
	expect_sel(t, &h, 12, 12)
	expect_mode(t, &h, .Normal)
	// O inserts LF at the row start and stays there.
	h.sel = document.Selection{14, 14}
	press(t, &h, "O")
	expect_effect(t, h.eff, eff_replace(13, 13, "\n", 13, 13))
	testing.expect_value(t, h.eff.from, uint(13))
	testing.expect_value(t, h.eff.to, uint(13))
	testing.expect_value(t, h.eff.insert, "\n")
	testing.expect_value(t, h.eff.next_sel, document.Selection{13, 13})
	expect_text(t, &h, "hello world\n\n\nsecond")

	h2: Host
	host_init(t, &h2, "", 0, 0)
	defer host_destroy(&h2)
	press(t, &h2, "o")
	expect_text(t, &h2, "\n")
	expect_sel(t, &h2, 1, 1)
	press(t, &h2, "escape")
	press(t, &h2, "O")
	expect_text(t, &h2, "\n\n")
	expect_sel(t, &h2, 1, 1)
}

// ---------------------------------------------------------------------------
// dd, cc, yy

@(test)
test_line_operators :: proc(t: ^testing.T) {
	// First, middle and last rows.
	h: Host
	host_init(t, &h, "a\nb\nc", 0, 0)
	defer host_destroy(&h)
	keys(t, &h, "d", "d")
	expect_effect(t, h.eff, eff_replace(0, 2, "", 0, 0))
	expect_text(t, &h, "b\nc")
	expect_register(t, &h, "a", true)

	h2: Host
	host_init(t, &h2, "a\nb\nc", 2, 2)
	defer host_destroy(&h2)
	keys(t, &h2, "d", "d")
	expect_effect(t, h2.eff, eff_replace(2, 4, "", 2, 2))
	expect_text(t, &h2, "a\nc")
	expect_register(t, &h2, "b", true)

	// The last row consumes the preceding LF.
	h3: Host
	host_init(t, &h3, "a\nb\nc", 4, 4)
	defer host_destroy(&h3)
	keys(t, &h3, "d", "d")
	expect_effect(t, h3.eff, eff_replace(3, 5, "", 3, 3))
	expect_text(t, &h3, "a\nb")
	expect_sel(t, &h3, 3, 3)

	// Only row and empty documents still emit an (empty) Replace.
	h4: Host
	host_init(t, &h4, "abc", 1, 1)
	defer host_destroy(&h4)
	keys(t, &h4, "d", "d")
	expect_effect(t, h4.eff, eff_replace(0, 3, "", 0, 0))
	expect_text(t, &h4, "")
	keys(t, &h4, "d", "d")
	expect_effect(t, h4.eff, eff_replace(0, 0, "", 0, 0))
	expect_register(t, &h4, "", true)

	// Final empty row after LF.
	h5: Host
	host_init(t, &h5, "a\n", 2, 2)
	defer host_destroy(&h5)
	keys(t, &h5, "d", "d")
	expect_effect(t, h5.eff, eff_replace(1, 2, "", 1, 1))
	expect_text(t, &h5, "a")

	// Rust baseline: w reaches 6, dd at zero replaces [0, 11).
	h6: Host
	host_init(t, &h6, "alpha beta\ngamma delta", 0, 0)
	defer host_destroy(&h6)
	keys(t, &h6, "d", "d")
	expect_effect(t, h6.eff, eff_replace(0, 11, "", 0, 0))
}

@(test)
test_cc_and_yy :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "a\nbb\nc", 2, 2)
	defer host_destroy(&h)
	keys(t, &h, "c", "c")
	expect_effect(t, h.eff, eff_replace(2, 4, "", 2, 2))
	expect_text(t, &h, "a\n\nc") // separators are kept
	expect_mode(t, &h, .Insert)
	expect_register(t, &h, "bb", true)
	testing.expect(t, !h.ctl.has_message, "cc yanks silently")

	// cc on an empty row emits an empty span and enters Insert.
	h2: Host
	host_init(t, &h2, "a\n\nc", 2, 2)
	defer host_destroy(&h2)
	keys(t, &h2, "c", "c")
	expect_effect(t, h2.eff, eff_replace(2, 2, "", 2, 2))
	expect_mode(t, &h2, .Insert)
	expect_register(t, &h2, "", true)

	// cc on the last row keeps the preceding LF.
	h3: Host
	host_init(t, &h3, "a\nbc", 3, 3)
	defer host_destroy(&h3)
	keys(t, &h3, "c", "c")
	expect_effect(t, h3.eff, eff_replace(2, 4, "", 2, 2))
	expect_text(t, &h3, "a\n")

	// yy emits None and the exact message; it never touches the document.
	h4: Host
	host_init(t, &h4, "one\ntwo", 5, 5)
	defer host_destroy(&h4)
	keys(t, &h4, "y", "y")
	expect_effect(t, h4.eff, eff_none())
	expect_message(t, &h4, "1 line(s) yanked")
	expect_register(t, &h4, "two", true)
	expect_text(t, &h4, "one\ntwo")
	expect_mode(t, &h4, .Normal)
	expect_sel(t, &h4, 5, 5)
	// Empty final row.
	h5: Host
	host_init(t, &h5, "a\n", 2, 2)
	defer host_destroy(&h5)
	keys(t, &h5, "y", "y")
	expect_register(t, &h5, "", true)
	expect_message(t, &h5, "1 line(s) yanked")
	// Repeated yanks replace the register and the message.
	keys(t, &h5, "k", "y", "y")
	expect_register(t, &h5, "a", true)
}

// ---------------------------------------------------------------------------
// dw, cw, yw, d$, c$, y$

@(test)
test_range_operators :: proc(t: ^testing.T) {
	// d$ at zero leaves c: $ lands on the last scalar and the upper end is excluded.
	h: Host
	host_init(t, &h, "abc", 0, 0)
	defer host_destroy(&h)
	keys(t, &h, "d", "$")
	expect_effect(t, h.eff, eff_replace(0, 2, "", 0, 0))
	expect_text(t, &h, "c")
	expect_register(t, &h, "ab", false)
	expect_mode(t, &h, .Normal)

	// dw deletes through the whitespace to the next word.
	h2: Host
	host_init(t, &h2, "one two", 0, 0)
	defer host_destroy(&h2)
	keys(t, &h2, "d", "w")
	expect_text(t, &h2, "two")
	expect_register(t, &h2, "one ", false)

	// cw enters Insert; c$ too.
	h3: Host
	host_init(t, &h3, "one two", 0, 0)
	defer host_destroy(&h3)
	keys(t, &h3, "c", "w")
	expect_text(t, &h3, "two")
	expect_mode(t, &h3, .Insert)
	h4: Host
	host_init(t, &h4, "one two", 4, 4)
	defer host_destroy(&h4)
	keys(t, &h4, "c", "$")
	expect_text(t, &h4, "one o")
	expect_mode(t, &h4, .Insert)

	// yw and y$ move to the lower bound and keep the text.
	h5: Host
	host_init(t, &h5, "one two", 1, 1)
	defer host_destroy(&h5)
	keys(t, &h5, "y", "w")
	expect_effect(t, h5.eff, eff_move(1, 1))
	expect_register(t, &h5, "ne ", false)
	expect_text(t, &h5, "one two")
	// y$ from the row end reaches back to the last scalar (lower bound).
	h6: Host
	host_init(t, &h6, "abc", 3, 3)
	defer host_destroy(&h6)
	keys(t, &h6, "y", "$")
	expect_effect(t, h6.eff, eff_move(2, 2))
	expect_register(t, &h6, "c", false)
	expect_sel(t, &h6, 2, 2)
	// d$ from the row end deletes the last scalar.
	h7: Host
	host_init(t, &h7, "abc", 3, 3)
	defer host_destroy(&h7)
	keys(t, &h7, "d", "$")
	expect_effect(t, h7.eff, eff_replace(2, 3, "", 2, 2))
	expect_text(t, &h7, "ab")

	// Empty ranges give None, keep the register and never enter Insert.
	h8: Host
	host_init(t, &h8, "ab", 2, 2)
	defer host_destroy(&h8)
	keys(t, &h8, "x") // nothing at the row end
	keys(t, &h8, "d", "w")
	expect_effect(t, h8.eff, eff_none())
	expect_register(t, &h8, "", false)
	keys(t, &h8, "c", "w")
	expect_effect(t, h8.eff, eff_none())
	expect_mode(t, &h8, .Normal)
	h9: Host
	host_init(t, &h9, "a\n\nb", 2, 2)
	defer host_destroy(&h9)
	keys(t, &h9, "y", "y") // sets a linewise register
	keys(t, &h9, "d", "$")
	expect_effect(t, h9.eff, eff_none())
	expect_register(t, &h9, "", true)

	// Across LF.
	h10: Host
	host_init(t, &h10, "ab\ncd", 1, 1)
	defer host_destroy(&h10)
	keys(t, &h10, "d", "w")
	expect_text(t, &h10, "acd")
	expect_register(t, &h10, "b\n", false)
	// Multibyte targets.
	h11: Host
	host_init(t, &h11, "é中 x", 0, 0)
	defer host_destroy(&h11)
	keys(t, &h11, "d", "w")
	expect_text(t, &h11, "x")
	expect_register(t, &h11, "é中 ", false)
}

// ---------------------------------------------------------------------------
// Visual modes

@(test)
test_visual_toggle_and_motions :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "abcd", 1, 1)
	defer host_destroy(&h)
	press(t, &h, "v")
	expect_mode(t, &h, .Visual)
	expect_effect(t, h.eff, eff_move(1, 1))
	testing.expect(t, h.ctl.has_anchor && h.ctl.anchor == 1, "anchor stored")
	press(t, &h, "l")
	expect_effect(t, h.eff, eff_move(1, 2))
	expect_sel(t, &h, 1, 2)
	// Same key toggles off at the head.
	press(t, &h, "v")
	expect_mode(t, &h, .Normal)
	expect_effect(t, h.eff, eff_move(2, 2))
	testing.expect(t, !h.ctl.has_anchor, "anchor cleared")

	// V selects the row (anchor stored at the head); v and V switch with reset.
	h2: Host
	host_init(t, &h2, "ab\ncd", 3, 3)
	defer host_destroy(&h2)
	press(t, &h2, "V")
	expect_mode(t, &h2, .Visual_Line)
	expect_effect(t, h2.eff, eff_move(3, 5))
	testing.expect_value(t, h2.ctl.anchor, uint(3))
	press(t, &h2, "v")
	expect_mode(t, &h2, .Visual)
	expect_effect(t, h2.eff, eff_move(5, 5))
	testing.expect_value(t, h2.ctl.anchor, uint(5))
	press(t, &h2, "V")
	expect_mode(t, &h2, .Visual_Line)
	press(t, &h2, "V")
	expect_mode(t, &h2, .Normal)
	expect_effect(t, h2.eff, eff_move(5, 5))

	// gg in visual extends from the anchor to line zero.
	h3: Host
	host_init(t, &h3, "ab\ncd", 4, 4)
	defer host_destroy(&h3)
	keys(t, &h3, "v", "g", "g")
	expect_effect(t, h3.eff, eff_move(4, 0))
	expect_sel(t, &h3, 4, 0)
	keys(t, &h3, "d")
	expect_text(t, &h3, "")

	// Ordinary commands fall through: i keeps the anchor outside Visual.
	h4: Host
	host_init(t, &h4, "abc", 1, 1)
	defer host_destroy(&h4)
	keys(t, &h4, "v", "i")
	expect_mode(t, &h4, .Insert)
	testing.expect(t, h4.ctl.has_anchor, "anchor retained by a fallthrough command")
	press(t, &h4, "escape")
	testing.expect(t, !h4.ctl.has_anchor, "escape clears it")
	// A prompt can open from Visual mode.
	keys(t, &h4, "v", ":")
	testing.expect(t, h4.ctl.prompt_active, "prompt while visual")
	expect_mode(t, &h4, .Visual)
}

@(test)
test_visual_operators_characterwise :: proc(t: ^testing.T) {
	Row :: struct {
		key:  string,
		text: string,
		mode: Mode,
		reg:  string,
	}
	rows := [?]Row{{"d", "ad", .Normal, "bc"}, {"x", "ad", .Normal, "bc"}, {"c", "ad", .Insert, "bc"}, {"y", "abcd", .Normal, "bc"}}
	for r in rows {
		h: Host
		host_init(t, &h, "abcd", 1, 1)
		keys(t, &h, "v", "l", r.key)
		expect_text(t, &h, r.text)
		expect_mode(t, &h, r.mode)
		expect_register(t, &h, r.reg, false)
		testing.expect(t, !h.ctl.has_anchor, "anchor cleared")
		testing.expect_value(t, len(h.ctl.pending), 0)
		if r.key == "y" {
			expect_effect(t, h.eff, eff_move(1, 1))
		} else {
			expect_effect(t, h.eff, eff_replace(1, 3, "", 1, 1))
		}
		host_destroy(&h)
	}
	// Reverse selection (head before the anchor) and multibyte scalars.
	h2: Host
	host_init(t, &h2, "abcd", 2, 2)
	defer host_destroy(&h2)
	keys(t, &h2, "v", "h", "d")
	expect_text(t, &h2, "ad")
	h3: Host
	host_init(t, &h3, "aéb", 1, 1)
	defer host_destroy(&h3)
	keys(t, &h3, "v", "d") // collapsed selection extends by one scalar
	expect_text(t, &h3, "ab")
	expect_register(t, &h3, "é", false)
	// At EOF the span is empty: None, mode still resets, register unchanged.
	h4: Host
	host_init(t, &h4, "ab", 2, 2)
	defer host_destroy(&h4)
	keys(t, &h4, "v", "d")
	expect_effect(t, h4.eff, eff_none())
	expect_mode(t, &h4, .Normal)
	expect_register(t, &h4, "", false)
	// Visual across LF and an empty row.
	h5: Host
	host_init(t, &h5, "a\n\nb", 1, 1)
	defer host_destroy(&h5)
	keys(t, &h5, "v", "j", "d")
	expect_text(t, &h5, "ab") // [1, 3) is both LFs
	expect_register(t, &h5, "\n\n", false)
}

@(test)
test_visual_line_operators :: proc(t: ^testing.T) {
	// V d consumes the following LF; the register is characterwise.
	h: Host
	host_init(t, &h, "ab\ncd\nef", 4, 4)
	defer host_destroy(&h)
	keys(t, &h, "V")
	expect_sel(t, &h, 3, 5)
	keys(t, &h, "d")
	expect_text(t, &h, "ab\nef")
	expect_register(t, &h, "cd\n", false)
	expect_mode(t, &h, .Normal)
	expect_sel(t, &h, 3, 3)

	// x acts as d; V j d spans two rows through the end.
	h2: Host
	host_init(t, &h2, "ab\ncd\nef", 4, 4)
	defer host_destroy(&h2)
	keys(t, &h2, "V", "j")
	expect_sel(t, &h2, 4, 7)
	keys(t, &h2, "x")
	expect_text(t, &h2, "ab\n")
	expect_register(t, &h2, "cd\nef", false)

	// Last row without LF removes just the row text.
	h3: Host
	host_init(t, &h3, "ab\ncd", 3, 3)
	defer host_destroy(&h3)
	keys(t, &h3, "V", "d")
	expect_text(t, &h3, "ab\n")
	expect_register(t, &h3, "cd", false)

	// V y keeps the text and moves to the row start; V c enters Insert.
	h4: Host
	host_init(t, &h4, "ab\ncd\nef", 4, 4)
	defer host_destroy(&h4)
	keys(t, &h4, "V", "y")
	expect_effect(t, h4.eff, eff_move(3, 3))
	expect_text(t, &h4, "ab\ncd\nef")
	expect_register(t, &h4, "cd\n", false)
	keys(t, &h4, "V", "c")
	expect_mode(t, &h4, .Insert)
	expect_text(t, &h4, "ab\nef")

	// An empty row selects nothing but its LF.
	h5: Host
	host_init(t, &h5, "a\n\nb", 2, 2)
	defer host_destroy(&h5)
	keys(t, &h5, "V", "d")
	expect_text(t, &h5, "a\nb")
	expect_register(t, &h5, "\n", false)
	// Empty document: V d is a no-op.
	h6: Host
	host_init(t, &h6, "", 0, 0)
	defer host_destroy(&h6)
	keys(t, &h6, "V", "d")
	expect_effect(t, h6.eff, eff_none())
	expect_mode(t, &h6, .Normal)
}

// ---------------------------------------------------------------------------
// x and p

@(test)
test_x_and_p :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "éa", 0, 0)
	defer host_destroy(&h)
	press(t, &h, "x")
	expect_effect(t, h.eff, eff_replace(0, 2, "", 0, 0))
	expect_text(t, &h, "a")
	expect_register(t, &h, "é", false)
	press(t, &h, "p")
	expect_effect(t, h.eff, eff_replace(1, 1, "é", 2, 2)) // raw cursor is the last inserted byte
	expect_text(t, &h, "aé")
	expect_sel(t, &h, 1, 1) // applied cursor floors to the scalar start
	// Repeated paste.
	press(t, &h, "p")
	expect_text(t, &h, "aéé")
	expect_effect(t, h.eff, eff_replace(3, 3, "é", 4, 4))
	expect_sel(t, &h, 3, 3)

	// Paste at the end of a row inserts at the head.
	h2: Host
	host_init(t, &h2, "ab", 0, 0)
	defer host_destroy(&h2)
	press(t, &h2, "x")
	h2.sel = document.Selection{1, 1}
	press(t, &h2, "$")
	press(t, &h2, "p")
	expect_text(t, &h2, "ba")
	h2.sel = document.Selection{2, 2}
	press(t, &h2, "p")
	expect_text(t, &h2, "baa")
	expect_effect(t, h2.eff, eff_replace(2, 2, "a", 2, 2))

	// Empty register: p is None.
	h3: Host
	host_init(t, &h3, "ab", 0, 0)
	defer host_destroy(&h3)
	press(t, &h3, "p")
	expect_effect(t, h3.eff, eff_none())
	testing.expect(t, h3.consumed, "p consumed")
	// x at the row end or on an empty row is None and keeps the register.
	press(t, &h3, "x")
	h3.sel = document.Selection{1, 1}
	press(t, &h3, "x")
	expect_effect(t, h3.eff, eff_none())
	expect_text(t, &h3, "b")
	expect_register(t, &h3, "a", false)
	h3.sel = document.Selection{0, 0}
	press(t, &h3, "x")
	expect_text(t, &h3, "")
	press(t, &h3, "x")
	expect_effect(t, h3.eff, eff_none())
	expect_register(t, &h3, "b", false)
	// Counts are ignored by x and p.
	h4: Host
	host_init(t, &h4, "abc", 0, 0)
	defer host_destroy(&h4)
	keys(t, &h4, "3", "x")
	expect_text(t, &h4, "bc")
	testing.expect_value(t, h4.ctl.count, uint(0))
	keys(t, &h4, "5", "p")
	expect_text(t, &h4, "bac")
}

@(test)
test_linewise_paste :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "one\ntwo", 0, 0)
	defer host_destroy(&h)
	keys(t, &h, "y", "y", "j", "p")
	expect_effect(t, h.eff, eff_replace(7, 7, "\none", 8, 8))
	expect_text(t, &h, "one\ntwo\none")
	expect_sel(t, &h, 8, 8)
	keys(t, &h, "p")
	expect_text(t, &h, "one\ntwo\none\none")

	// Every trailing LF of the register is stripped.
	h2: Host
	host_init(t, &h2, "a", 0, 0)
	defer host_destroy(&h2)
	buf, err := buf_from_string("x\n\n", context.allocator)
	testing.expect_value(t, err, Error.None)
	buf_replace(&h2.ctl.register, buf)
	h2.ctl.linewise = true
	press(t, &h2, "p")
	expect_effect(t, h2.eff, eff_replace(1, 1, "\nx", 2, 2))
	expect_text(t, &h2, "a\nx")
	// A register of only LFs still pastes the separator.
	buf2, err2 := buf_from_string("\n\n", context.allocator)
	testing.expect_value(t, err2, Error.None)
	buf_replace(&h2.ctl.register, buf2)
	press(t, &h2, "p")
	expect_text(t, &h2, "a\nx\n")
	expect_sel(t, &h2, 4, 4)
}

// ---------------------------------------------------------------------------
// Ex prompt

type_text :: proc(t: ^testing.T, h: ^Host, text: string, loc := #caller_location) {
	i := 0
	for i < len(text) {
		width := 1
		for i + width < len(text) && (text[i + width] & 0xC0) == 0x80 {
			width += 1
		}
		press(t, h, text[i:i + width], false, loc)
		i += width
	}
}

@(test)
test_ex_prompt_editing :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "a\nb\nc", 0, 0)
	defer host_destroy(&h)
	press(t, &h, ":")
	snap := snapshot(&h.ctl)
	testing.expect(t, snap.has_prompt, "prompt open")
	testing.expect_value(t, snap.prompt_kind, Prompt_Kind.Ex)
	testing.expect_value(t, prompt_prefix(snap.prompt_kind), ':')
	testing.expect(t, !allows_text_input(&h.ctl), "no typing while prompting")
	type_text(t, &h, "1é")
	testing.expect_value(t, snapshot(&h.ctl).prompt_text, "1é")
	// Backspace removes a whole scalar; the prompt stays open until empty.
	press(t, &h, "backspace")
	testing.expect_value(t, snapshot(&h.ctl).prompt_text, "1")
	press(t, &h, "backspace")
	testing.expect_value(t, snapshot(&h.ctl).prompt_text, "")
	testing.expect(t, h.ctl.prompt_active, "empty prompt stays open")
	press(t, &h, "backspace")
	testing.expect(t, !h.ctl.prompt_active, "backspace on empty closes")
	testing.expect(t, h.consumed, "consumed")
	expect_effect(t, h.eff, eff_none())
	// Ctrl keys and named keys are ignored but consumed.
	press(t, &h, ":")
	press(t, &h, "a", true)
	press(t, &h, "tab")
	press(t, &h, "left")
	testing.expect_value(t, len(h.ctl.prompt_buf), 0)
	testing.expect(t, h.consumed, "named keys consumed")
	// Empty submit closes with None; unmapped keys never reach the editor.
	press(t, &h, "enter")
	testing.expect(t, !h.ctl.prompt_active, "closed")
	expect_effect(t, h.eff, eff_none())
	// Digits typed in a prompt do not touch the count.
	press(t, &h, ":")
	press(t, &h, "5")
	testing.expect_value(t, h.ctl.count, uint(0))
	expect_pending(t, &h, "")
	press(t, &h, "escape")
}

@(test)
test_ex_prompt_line_numbers :: proc(t: ^testing.T) {
	Row :: struct {
		input:  string,
		offset: uint,
	}
	rows := [?]Row {
		{"0", 0},
		{"1", 0},
		{"2", 2},
		{"+2", 2},
		{"3", 4},
		{"99", 4},
		{" 2 ", 2},
		{"　2　", 2},
		{"18446744073709551615", 4},
	}
	for r in rows {
		h: Host
		host_init(t, &h, "a\nb\nc", 4, 4)
		press(t, &h, ":")
		type_text(t, &h, r.input)
		press(t, &h, "enter")
		testing.expect(t, !h.ctl.prompt_active, "closed by enter")
		expect_effect(t, h.eff, eff_move(r.offset, r.offset))
		expect_sel(t, &h, r.offset, r.offset)
		host_destroy(&h)
	}
}

@(test)
test_ex_prompt_commands :: proc(t: ^testing.T) {
	Row :: struct {
		input: string,
		name:  string,
		args:  string,
		none:  bool,
	}
	rows := [?]Row {
		{"w", "w", "", false},
		{"w  foo  bar ", "w", "foo  bar", false},
		{"  write\tout.txt  ", "write", "out.txt", false},
		{"18446744073709551616", "18446744073709551616", "", false}, // overflow falls through
		{"-1", "-1", "", false},
		{"1x", "1x", "", false},
		{"noh x", "noh", "x", false},
		{"   ", "", "", true},
		{"", "", "", true},
		{"　w　a b　", "w", "a b", false},
	}
	for r in rows {
		h: Host
		host_init(t, &h, "a\nb", 0, 0)
		press(t, &h, ":")
		type_text(t, &h, r.input)
		press(t, &h, "enter")
		if r.none {
			expect_effect(t, h.eff, eff_none())
		} else {
			testing.expect_value(t, h.eff.kind, Effect_Kind.Ex_Command)
			testing.expect_value(t, h.eff.name, r.name)
			testing.expect_value(t, h.eff.args, r.args)
		}
		testing.expect(t, h.consumed, "consumed")
		host_destroy(&h)
	}
	// noh and nohlsearch clear the last search.
	for cmd in ([?]string{"noh", "nohlsearch", "  noh  "}) {
		h: Host
		host_init(t, &h, "ab ab", 0, 0)
		keys(t, &h, "/")
		type_text(t, &h, "ab")
		press(t, &h, "enter")
		testing.expect(t, h.ctl.has_search, "search saved")
		press(t, &h, ":")
		type_text(t, &h, cmd)
		press(t, &h, "enter")
		expect_effect(t, h.eff, eff_none())
		testing.expect(t, !h.ctl.has_search, "search cleared")
		press(t, &h, "n")
		expect_effect(t, h.eff, eff_none())
		expect_no_message(t, &h)
		host_destroy(&h)
	}
	// Ex strings stay valid until the next key.
	h2: Host
	host_init(t, &h2, "a", 0, 0)
	defer host_destroy(&h2)
	press(t, &h2, ":")
	type_text(t, &h2, "set  wrap on")
	press(t, &h2, "enter")
	testing.expect_value(t, h2.eff.name, "set")
	testing.expect_value(t, h2.eff.args, "wrap on")
	testing.expect_value(t, h2.ex_count, 1)
}

// ---------------------------------------------------------------------------
// Search

@(test)
test_search_forward_and_repeat :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "foo bar foo baz foo", 0, 0)
	defer host_destroy(&h)
	press(t, &h, "/")
	testing.expect_value(t, prompt_prefix(h.ctl.prompt_kind), '/')
	type_text(t, &h, "foo")
	press(t, &h, "enter")
	expect_effect(t, h.eff, eff_move(8, 8)) // the search starts after the head scalar
	testing.expect(t, h.ctl.has_search && h.ctl.search_kind == .Search_Forward, "saved forward")
	testing.expect_value(t, string(h.ctl.search[:]), "foo")
	press(t, &h, "n")
	expect_sel(t, &h, 16, 16)
	press(t, &h, "n") // wraps
	expect_sel(t, &h, 0, 0)
	// N reverses without changing the saved direction.
	press(t, &h, "N")
	expect_sel(t, &h, 16, 16)
	testing.expect_value(t, h.ctl.search_kind, Prompt_Kind.Search_Forward)
	press(t, &h, "N")
	expect_sel(t, &h, 8, 8)
	press(t, &h, "n")
	expect_sel(t, &h, 16, 16)
}

@(test)
test_search_backward_and_literals :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "foo bar foo baz foo", 16, 16)
	defer host_destroy(&h)
	press(t, &h, "?")
	testing.expect_value(t, prompt_prefix(h.ctl.prompt_kind), '?')
	type_text(t, &h, "foo")
	press(t, &h, "enter")
	expect_sel(t, &h, 8, 8) // rfind in the prefix before the head
	press(t, &h, "n")
	expect_sel(t, &h, 0, 0)
	press(t, &h, "n") // wraps through the suffix from the head
	expect_sel(t, &h, 16, 16)
	press(t, &h, "N") // reverse of backward is forward
	expect_sel(t, &h, 0, 0)
	testing.expect_value(t, h.ctl.search_kind, Prompt_Kind.Search_Backward)

	// Queries are literal and untrimmed.
	h2: Host
	host_init(t, &h2, "foo bar", 0, 0)
	defer host_destroy(&h2)
	press(t, &h2, "/")
	type_text(t, &h2, "o ")
	press(t, &h2, "enter")
	expect_sel(t, &h2, 2, 2)
	testing.expect_value(t, string(h2.ctl.search[:]), "o ")
	// A match is not found across the split point.
	h3: Host
	host_init(t, &h3, "abab", 1, 1)
	defer host_destroy(&h3)
	press(t, &h3, "/")
	type_text(t, &h3, "ba")
	press(t, &h3, "enter")
	expect_effect(t, h3.eff, eff_none())
	expect_message(t, &h3, "Pattern not found: ba")
	h3.sel = document.Selection{2, 2}
	press(t, &h3, "?")
	type_text(t, &h3, "ba")
	press(t, &h3, "enter")
	expect_effect(t, h3.eff, eff_none())
}

@(test)
test_search_overlaps_misses_and_empty :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "aaaa", 0, 0)
	defer host_destroy(&h)
	press(t, &h, "/")
	type_text(t, &h, "aa")
	press(t, &h, "enter")
	expect_sel(t, &h, 1, 1)
	press(t, &h, "n")
	expect_sel(t, &h, 2, 2)
	press(t, &h, "n")
	expect_sel(t, &h, 0, 0) // wrapped; overlapping matches were all reachable

	// Not found: exact message, retained query, repeated misses.
	h2: Host
	host_init(t, &h2, "abc", 1, 1)
	defer host_destroy(&h2)
	press(t, &h2, "/")
	type_text(t, &h2, "zzz")
	press(t, &h2, "enter")
	expect_effect(t, h2.eff, eff_none())
	expect_message(t, &h2, "Pattern not found: zzz")
	expect_sel(t, &h2, 1, 1)
	press(t, &h2, "n")
	expect_message(t, &h2, "Pattern not found: zzz")
	press(t, &h2, "l")
	expect_no_message(t, &h2)
	testing.expect_value(t, string(h2.ctl.search[:]), "zzz")

	// Empty query replaces a prior search, emits None and no message.
	h3: Host
	host_init(t, &h3, "abc abc", 0, 0)
	defer host_destroy(&h3)
	press(t, &h3, "/")
	type_text(t, &h3, "bc")
	press(t, &h3, "enter")
	expect_sel(t, &h3, 1, 1)
	press(t, &h3, "/")
	press(t, &h3, "enter")
	expect_effect(t, h3.eff, eff_none())
	expect_no_message(t, &h3)
	testing.expect(t, h3.ctl.has_search, "empty query is retained")
	testing.expect_value(t, len(h3.ctl.search), 0)
	press(t, &h3, "n")
	expect_effect(t, h3.eff, eff_none())
	expect_no_message(t, &h3)

	// No previous search: n and N do nothing.
	h4: Host
	host_init(t, &h4, "abc", 0, 0)
	defer host_destroy(&h4)
	keys(t, &h4, "n")
	expect_effect(t, h4.eff, eff_none())
	keys(t, &h4, "N")
	expect_effect(t, h4.eff, eff_none())
	testing.expect(t, h4.consumed, "consumed")

	// Search results are collapsed Move requests even in Visual mode.
	h5: Host
	host_init(t, &h5, "abc abc", 0, 0)
	defer host_destroy(&h5)
	press(t, &h5, "v")
	press(t, &h5, "/")
	type_text(t, &h5, "c")
	press(t, &h5, "enter")
	expect_effect(t, h5.eff, eff_move(2, 2))
	expect_mode(t, &h5, .Visual)

	// search_find is exposed for direct checks.
	pos, found := search_find("héllo héllo", .Search_Forward, 0, "é")
	testing.expect(t, found)
	testing.expect_value(t, pos, uint(1))
	pos, found = search_find("héllo héllo", .Search_Forward, 1, "é")
	testing.expect(t, found)
	testing.expect_value(t, pos, uint(8))
	pos, found = search_find("héllo", .Search_Backward, 0, "llo")
	testing.expect(t, found)
	testing.expect_value(t, pos, uint(3))
	_, found = search_find("abc", .Search_Forward, 0, "")
	testing.expect(t, !found)
	_, found = search_find("abc", .Ex, 0, "a")
	testing.expect(t, !found)
}

// ---------------------------------------------------------------------------
// Ownership, allocation and limits

@(test)
test_clone_is_deep_and_independent :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "abc\ndef", 1, 1)
	defer host_destroy(&h)
	keys(t, &h, "y", "y", "/")
	type_text(t, &h, "e")
	press(t, &h, "enter")
	// Keep the earlier linewise register intact while entering a prompt.
	press(t, &h, ":")
	type_text(t, &h, "ab")
	keys(t, &h, "escape", "v", "3")

	clone: Controller
	testing.expect_value(t, controller_clone(&clone, &h.ctl), Error.None)
	defer controller_destroy(&clone)
	testing.expect_value(t, clone.mode, h.ctl.mode)
	testing.expect_value(t, string(clone.pending[:]), string(h.ctl.pending[:]))
	testing.expect_value(t, clone.count, h.ctl.count)
	testing.expect_value(t, clone.has_anchor, h.ctl.has_anchor)
	testing.expect_value(t, clone.anchor, h.ctl.anchor)
	testing.expect_value(t, string(clone.register[:]), "abc")
	testing.expect_value(t, clone.linewise, true)
	testing.expect_value(t, string(clone.search[:]), "e")
	testing.expect_value(t, clone.search_kind, Prompt_Kind.Search_Forward)
	testing.expect(t, raw_data(clone.register) != raw_data(h.ctl.register), "register storage is independent")
	// Mutating the original leaves the clone alone, and vice versa.
	on_document_boundary(&h.ctl)
	keys(t, &h, "d", "d")
	testing.expect_value(t, string(clone.register[:]), "abc")
	testing.expect_value(t, clone.mode, Mode.Visual)
	testing.expect_value(t, clone.count, uint(3))
	handle_escape(&clone)
	testing.expect_value(t, h.ctl.mode, Mode.Normal)
	testing.expect_value(t, string(clone.search[:]), "e")
	// A clone keeps working with a document.
	consumed, eff, err := handle_key(&clone, "p", false, &h.doc, document.Selection{0, 0})
	testing.expect(t, consumed)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, eff.kind, Effect_Kind.Replace)
}

@(test)
test_motions_do_not_allocate_on_large_documents :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	line := "word_é 中 .. next\n"
	rows := 20000
	text := make([]u8, len(line) * rows)
	defer delete(text)
	for r in 0 ..< rows {
		copy(text[r * len(line):], line)
	}
	h: Host
	host_init(t, &h, string(text), 0, 0)
	defer host_destroy(&h)
	// Re-home the controller on the tracking allocator.
	controller_destroy(&h.ctl)
	testing.expect_value(t, controller_init(&h.ctl, mem.tracking_allocator(&track)), Error.None)

	h.sel = document.Selection{uint(len(text) / 2), uint(len(text) / 2)}
	h.sel = document.Selection{host_clamp(&h, h.sel.anchor), host_clamp(&h, h.sel.head)}
	before := track.total_allocation_count
	for k in ([?]string{"w", "w", "e", "b", "b", "h", "l", "j", "k", "$", "0", "^", "G"}) {
		press(t, &h, k)
	}
	testing.expect_value(t, track.total_allocation_count, before)
	// Counted motions may grow the prefix buffer once. Repeated motions
	// with equally long prefixes must reuse it even on a large document.
	keys(t, &h, "9", "9", "escape")
	before = track.total_allocation_count
	keys(t, &h, "g", "g", "j", "w")
	keys(t, &h, "9", "9", "w")
	keys(t, &h, "5", "b")
	testing.expect_value(t, track.total_allocation_count, before)

	// A small yank allocates only the selected span, never the document.
	keys(t, &h, "x")
	testing.expect(t, track.current_memory_allocated < 64, "register holds one scalar")
	testing.expect_value(t, len(h.ctl.register), 1)
	press(t, &h, "p")
	testing.expect(t, track.current_memory_allocated < 64, "paste borrows the register")
	// Repeated prompt open/type/close cycles do not accumulate storage.
	for _ in 0 ..< 200 {
		press(t, &h, ":")
		type_text(t, &h, "abc")
		press(t, &h, "escape")
		keys(t, &h, "1", "2", "g")
		press(t, &h, "escape")
	}
	testing.expect(t, track.current_memory_allocated < 256, "no growth across resets")
	controller_destroy(&h.ctl)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	testing.expect_value(t, controller_init(&h.ctl), Error.None) // so host_destroy can run
}

Fail_Allocator :: struct {
	remaining: int,
	inner:     runtime.Allocator,
}

fail_allocator_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	fa := (^Fail_Allocator)(allocator_data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if fa.remaining <= 0 {
			return nil, .Out_Of_Memory
		}
		fa.remaining -= 1
	}
	return fa.inner.procedure(fa.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
test_allocation_failure_leaves_state_unchanged :: proc(t: ^testing.T) {
	fa := Fail_Allocator{1000, context.allocator}
	alloc := runtime.Allocator{fail_allocator_proc, &fa}

	doc: document.Document
	testing.expect_value(t, document.document_init(&doc, "abc\ndef"), document.Error.None)
	defer document.document_destroy(&doc)
	c: Controller
	testing.expect_value(t, controller_init(&c, alloc), Error.None)
	defer controller_destroy(&c)
	sel := document.Selection{0, 0}

	consumed, eff, err := handle_key(&c, "y", false, &doc, sel)
	testing.expect_value(t, err, Error.None)
	consumed, eff, err = handle_key(&c, "y", false, &doc, sel)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, c.has_message, "yank message")

	// Discard the spare capacity left by yy so each prefix must allocate.
	buf_reset(&c.pending, c.allocator)
	// With no allocation budget each fallible command reports Out_Of_Memory,
	// consumes nothing and changes nothing (the message survives too).
	fa.remaining = 0
	for k in ([?]string{"x", "y", "d", "c", "g", "1"}) {
		consumed, eff, err = handle_key(&c, k, false, &doc, sel)
		testing.expect_value(t, err, Error.Out_Of_Memory)
		testing.expect(t, !consumed, "failed key is not consumed")
		testing.expect_value(t, eff.kind, Effect_Kind.None)
		testing.expect_value(t, c.mode, Mode.Normal)
		testing.expect_value(t, len(c.pending), 0)
		testing.expect_value(t, c.count, uint(0))
		testing.expect(t, c.has_message, "message survives a failed command")
		testing.expect_value(t, string(c.message[:]), "1 line(s) yanked")
	}
	// Pure state events and non-allocating keys still work.
	consumed, eff, err = handle_key(&c, "l", false, &doc, sel)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, consumed)

	// A prompt that cannot grow keeps its text and stays open.
	fa.remaining = 1000
	consumed, eff, err = handle_key(&c, ":", false, &doc, sel)
	consumed, eff, err = handle_key(&c, "a", false, &doc, sel)
	testing.expect_value(t, string(c.prompt_buf[:]), "a")
	fa.remaining = 0
	consumed, eff, err = handle_key(&c, "b", false, &doc, sel)
	testing.expect_value(t, err, Error.Out_Of_Memory)
	testing.expect_value(t, string(c.prompt_buf[:]), "a")
	testing.expect(t, c.prompt_active, "prompt stays open")
	// A failed search submit keeps the prompt and the previous search.
	fa.remaining = 1000
	consumed, eff, err = handle_key(&c, "escape", false, &doc, sel)
	consumed, eff, err = handle_key(&c, "/", false, &doc, sel)
	consumed, eff, err = handle_key(&c, "z", false, &doc, sel)
	fa.remaining = 0
	consumed, eff, err = handle_key(&c, "enter", false, &doc, sel)
	testing.expect_value(t, err, Error.Out_Of_Memory)
	testing.expect(t, c.prompt_active, "failed submit keeps the prompt")
	testing.expect(t, !c.has_search, "search not committed")
	fa.remaining = 1000
	consumed, eff, err = handle_key(&c, "enter", false, &doc, sel)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, c.has_search && !c.prompt_active, "retry succeeds")
	testing.expect_value(t, string(c.message[:]), "Pattern not found: z")

	// Clone failure leaves the destination zeroed and leaks nothing.
	consumed, eff, err = handle_key(&c, "x", false, &doc, sel)
	consumed, eff, err = handle_key(&c, "2", false, &doc, sel)
	consumed, eff, err = handle_key(&c, "d", false, &doc, sel)
	testing.expect_value(t, err, Error.None)
	for budget in 0 ..< 3 {
		fa.remaining = budget
		dst: Controller
		cerr := controller_clone(&dst, &c, alloc)
		testing.expect_value(t, cerr, Error.Out_Of_Memory)
		testing.expect(t, !dst.ready, "failed clone stays uninitialized")
	}
	fa.remaining = 1000
	dst: Controller
	testing.expect_value(t, controller_clone(&dst, &c, alloc), Error.None)
	controller_destroy(&dst)
}

@(test)
test_growth_overflow_is_reported_by_replace_commands :: proc(t: ^testing.T) {
	// The controller refuses to request growth past document.MAX_TEXT_LEN. A
	// document that large cannot be built here, so the arithmetic is exercised
	// through growth_fits with the real limit and maximal operands.
	limit := document.MAX_TEXT_LEN
	testing.expect(t, growth_fits(limit, 0, 0, 0, limit), "exactly at the limit with no growth")
	testing.expect(t, !growth_fits(limit, 0, 0, 1, limit), "one byte past the limit")
	testing.expect(t, growth_fits(limit, 0, 1, 1, limit), "replacement of equal length")
	testing.expect(t, !growth_fits(limit, 0, 1, 2, limit), "replacement that grows")
	testing.expect(t, !growth_fits(limit + 1, 0, 0, 0, limit), "document already too large")
	testing.expect(t, growth_fits(0, 0, 0, limit, limit), "fill an empty document")
	testing.expect(t, !growth_fits(0, 0, 0, limit + 1, limit), "insert longer than the limit")
	testing.expect(t, !growth_fits(max(uint), max(uint), max(uint), max(uint), max(uint) - 1), "maximal operands")
}

// ---------------------------------------------------------------------------
// Review follow-up: host edits, transient buffers, document replacement, NUL, OOM

// A real external edit shrinks the document under a live visual anchor. The
// controller is not told: the raw anchor stays stale, Move forwards it raw, the
// host floors it, and visual operators use only the host selection.
@(test)
test_stale_visual_anchor_after_external_edit :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "aaaa", 0, 0)
	defer host_destroy(&h)
	keys(t, &h, "l", "l", "l", "v")
	expect_mode(t, &h, .Visual)
	testing.expect(t, h.ctl.has_anchor, "visual mode carries an anchor")
	testing.expect_value(t, h.ctl.anchor, uint(3))

	applied, aerr := document.document_apply_edit(&h.doc, document.Edit{0, 4, ""})
	testing.expect(t, applied, "external edit applies")
	testing.expect_value(t, aerr, document.Error.None)
	h.sel = document.Selection{0, 0}
	expect_text(t, &h, "")
	testing.expect_value(t, h.ctl.anchor, uint(3)) // untouched by the host edit
	testing.expect(t, h.ctl.has_anchor, "anchor survives a host edit")

	press(t, &h, "l")
	expect_effect(t, h.eff, eff_move(3, 0)) // raw stale anchor forwarded
	expect_sel(t, &h, 0, 0) // the host floors it
	testing.expect_value(t, h.ctl.anchor, uint(3))
	press(t, &h, "d") // empty selection over empty text: nothing to delete
	expect_effect(t, h.eff, eff_none())
	expect_mode(t, &h, .Normal)
	testing.expect(t, !h.ctl.has_anchor, "operator clears the anchor")
	expect_register(t, &h, "", false)

	// A partial shrink: the operator reads the host selection, never the anchor.
	h2: Host
	host_init(t, &h2, "abcdef", 0, 0)
	defer host_destroy(&h2)
	keys(t, &h2, "l", "l", "l", "l", "l", "v")
	testing.expect_value(t, h2.ctl.anchor, uint(5))
	applied, aerr = document.document_apply_edit(&h2.doc, document.Edit{2, 6, ""})
	testing.expect(t, applied, "external edit applies")
	testing.expect_value(t, aerr, document.Error.None)
	h2.sel = document.Selection{1, 1}
	press(t, &h2, "d")
	expect_effect(t, h2.eff, eff_replace(1, 2, "", 1, 1))
	expect_text(t, &h2, "a")
	expect_register(t, &h2, "b", false)
	testing.expect(t, !h2.ctl.has_anchor, "operator clears the anchor")
}

// press_transient sends a key from a heap buffer that is poisoned and freed at
// once: the controller must have copied everything it keeps.
press_transient :: proc(t: ^testing.T, h: ^Host, key: string, loc := #caller_location) {
	buf := make([]u8, len(key))
	copy(buf, key)
	press(t, h, string(buf), false, loc)
	for i in 0 ..< len(buf) {
		buf[i] = 0xFF
	}
	delete(buf)
}

@(test)
test_transient_key_buffers_are_copied :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "aé中é", 0, 0)
	defer host_destroy(&h)
	press_transient(t, &h, "/")
	press_transient(t, &h, "é")
	testing.expect_value(t, string(h.ctl.prompt_buf[:]), "é")
	press_transient(t, &h, "enter")
	expect_sel(t, &h, 1, 1)
	testing.expect_value(t, string(h.ctl.search[:]), "é")
	press_transient(t, &h, "n")
	expect_sel(t, &h, 6, 6)

	press_transient(t, &h, "y")
	press_transient(t, &h, "y")
	expect_register(t, &h, "aé中é", true)
	expect_message(t, &h, "1 line(s) yanked")

	for k in ([?]string{":", "w", "q", " ", "é"}) {
		press_transient(t, &h, k)
	}
	testing.expect_value(t, string(h.ctl.prompt_buf[:]), "wq é")
	press_transient(t, &h, "enter")
	expect_effect(t, h.eff, Effect{kind = .Ex_Command, name = "wq", args = "é"})
	testing.expect_value(t, string(h.ctl.search[:]), "é")
	expect_register(t, &h, "aé中é", true)
}

// The register is controller-owned: it survives destroying the document it came
// from and pastes into an unrelated Document.
@(test)
test_register_survives_document_replacement :: proc(t: ^testing.T) {
	c: Controller
	testing.expect_value(t, controller_init(&c), Error.None)
	defer controller_destroy(&c)

	// dw, then paste into a new document.
	doc_a: document.Document
	testing.expect_value(t, document.document_init(&doc_a, "foo bar\nbaz"), document.Error.None)
	_, _, err := handle_key(&c, "d", false, &doc_a, document.Selection{0, 0})
	testing.expect_value(t, err, Error.None)
	_, eff, err2 := handle_key(&c, "w", false, &doc_a, document.Selection{0, 0})
	testing.expect_value(t, err2, Error.None)
	expect_effect(t, eff, eff_replace(0, 4, "", 0, 0))
	document.document_destroy(&doc_a)
	doc_b: document.Document
	testing.expect_value(t, document.document_init(&doc_b, "xyz"), document.Error.None)
	defer document.document_destroy(&doc_b)
	consumed, eff3, err3 := handle_key(&c, "p", false, &doc_b, document.Selection{1, 1})
	testing.expect(t, consumed, "p consumed")
	testing.expect_value(t, err3, Error.None)
	expect_effect(t, eff3, eff_replace(2, 2, "foo ", 5, 5))
	applied, aerr := document.document_apply_edit(&doc_b, document.Edit{eff3.from, eff3.to, eff3.insert})
	testing.expect(t, applied, "paste applies to the new document")
	testing.expect_value(t, aerr, document.Error.None)
	testing.expect_value(t, document.document_text(&doc_b), "xyfoo z")

	// yy, then a linewise paste into another new document.
	doc_c: document.Document
	testing.expect_value(t, document.document_init(&doc_c, "abc\ndef"), document.Error.None)
	_, _, err = handle_key(&c, "y", false, &doc_c, document.Selection{0, 0})
	testing.expect_value(t, err, Error.None)
	_, _, err = handle_key(&c, "y", false, &doc_c, document.Selection{0, 0})
	testing.expect_value(t, err, Error.None)
	document.document_destroy(&doc_c)
	doc_d: document.Document
	testing.expect_value(t, document.document_init(&doc_d, "q"), document.Error.None)
	defer document.document_destroy(&doc_d)
	_, eff, err = handle_key(&c, "p", false, &doc_d, document.Selection{0, 0})
	testing.expect_value(t, err, Error.None)
	expect_effect(t, eff, eff_replace(1, 1, "\nabc", 2, 2))

	// x, then a characterwise paste into a third document.
	doc_e: document.Document
	testing.expect_value(t, document.document_init(&doc_e, "éa"), document.Error.None)
	_, eff, err = handle_key(&c, "x", false, &doc_e, document.Selection{0, 0})
	testing.expect_value(t, err, Error.None)
	expect_effect(t, eff, eff_replace(0, 2, "", 0, 0))
	document.document_destroy(&doc_e)
	doc_f: document.Document
	testing.expect_value(t, document.document_init(&doc_f, "b"), document.Error.None)
	defer document.document_destroy(&doc_f)
	_, eff, err = handle_key(&c, "p", false, &doc_f, document.Selection{0, 0})
	testing.expect_value(t, err, Error.None)
	expect_effect(t, eff, eff_replace(1, 1, "é", 2, 2))
}

// Embedded NUL is an ordinary one-byte scalar in search queries, registers,
// prompt arguments and messages.
@(test)
test_embedded_nul_in_search_register_and_ex :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "xa\x00b\x00c", 0, 0)
	defer host_destroy(&h)
	keys(t, &h, "/", "a", "\x00", "b")
	testing.expect_value(t, string(h.ctl.prompt_buf[:]), "a\x00b")
	press(t, &h, "enter")
	expect_sel(t, &h, 1, 1)
	testing.expect_value(t, string(h.ctl.search[:]), "a\x00b")
	testing.expect(t, h.ctl.has_search, "search committed")

	press(t, &h, "l") // onto the NUL scalar
	expect_sel(t, &h, 2, 2)
	press(t, &h, "x")
	expect_effect(t, h.eff, eff_replace(2, 3, "", 2, 2))
	expect_register(t, &h, "\x00", false)
	expect_text(t, &h, "xab\x00c")
	press(t, &h, "p")
	expect_effect(t, h.eff, eff_replace(3, 3, "\x00", 3, 3))
	expect_text(t, &h, "xab\x00\x00c")

	keys(t, &h, ":", "w", " ", "\x00")
	press(t, &h, "enter")
	expect_effect(t, h.eff, Effect{kind = .Ex_Command, name = "w", args = "\x00"})

	keys(t, &h, "/", "\x00", "z", "enter")
	expect_message(t, &h, "Pattern not found: \x00z")
	testing.expect_value(t, string(h.ctl.search[:]), "\x00z")
}

controller_equal :: proc(a, b: ^Controller) -> bool {
	ok := a.mode == b.mode && a.count == b.count && string(a.pending[:]) == string(b.pending[:])
	ok = ok && a.prompt_active == b.prompt_active && a.prompt_kind == b.prompt_kind
	ok = ok && string(a.prompt_buf[:]) == string(b.prompt_buf[:])
	ok = ok && a.has_message == b.has_message && string(a.message[:]) == string(b.message[:])
	ok = ok && a.has_anchor == b.has_anchor && a.anchor == b.anchor
	ok = ok && string(a.register[:]) == string(b.register[:]) && a.linewise == b.linewise
	ok = ok && a.has_search == b.has_search && a.search_kind == b.search_kind
	ok = ok && string(a.search[:]) == string(b.search[:])
	return ok
}

// oom_probe runs `setup` with an unlimited budget, snapshots the controller, then
// sends `op_key` with budgets 0, 1, 2, ...: every failing budget must report
// Out_Of_Memory, consume nothing, emit no effect and leave all state equal to the
// snapshot; the first budget that succeeds ends the probe. At least one budget
// must fail (the operation has to allocate) and one must succeed.
oom_probe :: proc(
	t: ^testing.T,
	text: string,
	setup: []string,
	op_key: string,
	loc := #caller_location,
) {
	saw_oom := false
	done := false
	for budget in 0 ..< 32 {
		fa := Fail_Allocator{1000, context.allocator}
		alloc := runtime.Allocator{fail_allocator_proc, &fa}
		doc: document.Document
		testing.expect_value(t, document.document_init(&doc, text), document.Error.None, loc = loc)
		c: Controller
		testing.expect_value(t, controller_init(&c, alloc), Error.None, loc = loc)
		sel := document.Selection{0, 0}
		for k in setup {
			_, seff, serr := handle_key(&c, k, false, &doc, sel)
			testing.expect_value(t, serr, Error.None, loc = loc)
			if seff.kind == .Move {
				sel = document.Selection {
					document.document_clamp_char_boundary(&doc, seff.selection.anchor),
					document.document_clamp_char_boundary(&doc, seff.selection.head),
				}
			}
		}
		before: Controller
		testing.expect_value(t, controller_clone(&before, &c), Error.None, loc = loc)
		fa.remaining = budget
		consumed, eff, err := handle_key(&c, op_key, false, &doc, sel)
		fa.remaining = 1000
		if err == .Out_Of_Memory {
			saw_oom = true
			testing.expect(t, !consumed, "failed key is not consumed", loc = loc)
			testing.expect_value(t, eff.kind, Effect_Kind.None, loc = loc)
			testing.expect(t, controller_equal(&c, &before), "failed key changed controller state", loc = loc)
		} else {
			testing.expect_value(t, err, Error.None, loc = loc)
			testing.expect(t, consumed, "key consumed once it succeeds", loc = loc)
			done = true
		}
		controller_destroy(&before)
		controller_destroy(&c)
		document.document_destroy(&doc)
		if done {
			break
		}
	}
	testing.expect(t, saw_oom, "the operation must allocate (budget 0 fails)", loc = loc)
	testing.expect(t, done, "the operation succeeds with a small budget", loc = loc)
}

@(test)
test_allocation_failure_is_atomic_for_operators_paste_and_search_miss :: proc(t: ^testing.T) {
	oom_probe(t, "abc\ndef", []string{"y"}, "y") // yy
	oom_probe(t, "abc\ndef", []string{"d"}, "d") // dd
	oom_probe(t, "abc\ndef", []string{"c"}, "c") // cc
	oom_probe(t, "foo bar", []string{"d"}, "w") // dw
	oom_probe(t, "foo bar", []string{"y"}, "w") // yw
	oom_probe(t, "foo bar", []string{"c"}, "w") // cw
	oom_probe(t, "foo bar", []string{"v", "l"}, "d") // visual characterwise d
	oom_probe(t, "foo bar", []string{"V"}, "y") // visual line y
	oom_probe(t, "abc\ndef", []string{"y", "y"}, "p") // linewise paste
	oom_probe(t, "abc\ndef", []string{"/", "z", "enter"}, "n") // n miss message
	oom_probe(t, "abc\ndef", []string{"/", "z", "enter"}, "N") // N miss message
}
