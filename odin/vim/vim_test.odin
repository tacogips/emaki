#+test
package vim

// Deterministic acceptance tests for the controller. Rust provenance:
// crates/emaki-core/src/vim.rs tests and motions.rs at 6937479, extended with
// the design.md acceptance matrix. Run: odin test odin/vim -vet -out:"$(raven home --create)/vim-test"
//
// Every test builds a Host: a real document, a controller and a host selection.
// Host.press performs the documented host contract (Move sets the selection,
// Replace applies one edit then floors both endpoints independently), so a trace
// observes controller and host together. Leaks are caught by the test runner's
// tracking allocator because everything uses context.allocator.

import "core:testing"
import "../document"

Host :: struct {
	doc:        document.Document,
	ctl:        Controller,
	sel:        document.Selection,
	consumed:   bool,
	eff:        Effect, // borrowed: valid until the next press
	err:        Error,
	undo_count: int,
	redo_count: int,
	ex_count:   int,
}

host_init :: proc(t: ^testing.T, h: ^Host, text: string, anchor, head: uint, loc := #caller_location) {
	h^ = {}
	testing.expect_value(t, document.document_init(&h.doc, text), document.Error.None, loc = loc)
	testing.expect_value(t, controller_init(&h.ctl), Error.None, loc = loc)
	h.sel = document.Selection{anchor, head}
}

host_destroy :: proc(h: ^Host) {
	controller_destroy(&h.ctl)
	document.document_destroy(&h.doc)
	h^ = {}
}

host_clamp :: proc(h: ^Host, off: uint) -> uint {
	return document.document_clamp_char_boundary(&h.doc, off)
}

// press sends one key and applies the resulting effect like the editor would.
press :: proc(t: ^testing.T, h: ^Host, key: string, ctrl := false, loc := #caller_location) {
	h.consumed, h.eff, h.err = handle_key(&h.ctl, key, ctrl, &h.doc, h.sel)
	testing.expect_value(t, h.err, Error.None, loc = loc)
	switch h.eff.kind {
	case .None:
	case .Move:
		h.sel = document.Selection{host_clamp(h, h.eff.selection.anchor), host_clamp(h, h.eff.selection.head)}
	case .Replace:
		applied, aerr := document.document_apply_edit(&h.doc, document.Edit{h.eff.from, h.eff.to, h.eff.insert})
		testing.expect(t, applied, "host rejected a controller Replace", loc = loc)
		testing.expect_value(t, aerr, document.Error.None, loc = loc)
		h.sel = document.Selection{host_clamp(h, h.eff.next_sel.anchor), host_clamp(h, h.eff.next_sel.head)}
	case .Undo:
		h.undo_count += 1
	case .Redo:
		h.redo_count += 1
	case .Ex_Command:
		h.ex_count += 1
	}
}

keys :: proc(t: ^testing.T, h: ^Host, ks: ..string, loc := #caller_location) {
	for k in ks {
		press(t, h, k, false, loc)
	}
}

expect_text :: proc(t: ^testing.T, h: ^Host, want: string, loc := #caller_location) {
	testing.expect_value(t, document.document_text(&h.doc), want, loc = loc)
}

expect_sel :: proc(t: ^testing.T, h: ^Host, anchor, head: uint, loc := #caller_location) {
	testing.expect_value(t, h.sel.anchor, anchor, loc = loc)
	testing.expect_value(t, h.sel.head, head, loc = loc)
}

expect_mode :: proc(t: ^testing.T, h: ^Host, want: Mode, loc := #caller_location) {
	testing.expect_value(t, h.ctl.mode, want, loc = loc)
}

expect_pending :: proc(t: ^testing.T, h: ^Host, want: string, loc := #caller_location) {
	testing.expect_value(t, string(h.ctl.pending[:]), want, loc = loc)
}

expect_register :: proc(t: ^testing.T, h: ^Host, want: string, linewise: bool, loc := #caller_location) {
	testing.expect_value(t, string(h.ctl.register[:]), want, loc = loc)
	testing.expect_value(t, h.ctl.linewise, linewise, loc = loc)
}

expect_message :: proc(t: ^testing.T, h: ^Host, want: string, loc := #caller_location) {
	testing.expect(t, h.ctl.has_message, "expected a message", loc = loc)
	testing.expect_value(t, string(h.ctl.message[:]), want, loc = loc)
}

expect_no_message :: proc(t: ^testing.T, h: ^Host, loc := #caller_location) {
	testing.expect(t, !h.ctl.has_message, "expected no message", loc = loc)
	testing.expect_value(t, len(h.ctl.message), 0, loc = loc)
}

eff_none :: proc() -> Effect {
	return Effect{}
}

eff_move :: proc(anchor, head: uint) -> Effect {
	return Effect{kind = .Move, selection = document.Selection{anchor, head}}
}

eff_replace :: proc(from, to: uint, insert: string, next_anchor, next_head: uint) -> Effect {
	return Effect{kind = .Replace, from = from, to = to, insert = insert, next_sel = document.Selection{next_anchor, next_head}}
}

// expect_effect compares kind and the active payload only.
expect_effect :: proc(t: ^testing.T, got, want: Effect, loc := #caller_location) {
	testing.expect_value(t, got.kind, want.kind, loc = loc)
	if got.kind != want.kind {
		return
	}
	switch want.kind {
	case .None, .Undo, .Redo:
	case .Move:
		testing.expect_value(t, got.selection, want.selection, loc = loc)
	case .Replace:
		testing.expect_value(t, got.from, want.from, loc = loc)
		testing.expect_value(t, got.to, want.to, loc = loc)
		testing.expect_value(t, got.insert, want.insert, loc = loc)
		testing.expect_value(t, got.next_sel, want.next_sel, loc = loc)
	case .Ex_Command:
		testing.expect_value(t, got.name, want.name, loc = loc)
		testing.expect_value(t, got.args, want.args, loc = loc)
	}
}

// ---------------------------------------------------------------------------
// Lifecycle

@(test)
test_mode_tables :: proc(t: ^testing.T) {
	Row :: struct {
		m:     Mode,
		label: string,
		shape: Cursor_Shape,
		text:  bool,
	}
	rows := [?]Row {
		{.Normal, "NORMAL", .Block, false},
		{.Insert, "INSERT", .Bar, true},
		{.Replace, "REPLACE", .Underline, true},
		{.Visual, "VISUAL", .Block, false},
		{.Visual_Line, "V-LINE", .Block, false},
		{.Operator_Pending, "OP-PENDING", .Underline, false},
	}
	for r in rows {
		testing.expect_value(t, mode_label(r.m), r.label)
		testing.expect_value(t, mode_cursor_shape(r.m), r.shape)
		testing.expect_value(t, mode_allows_text_input(r.m), r.text)
	}
	testing.expect_value(t, prompt_prefix(.Ex), ':')
	testing.expect_value(t, prompt_prefix(.Search_Forward), '/')
	testing.expect_value(t, prompt_prefix(.Search_Backward), '?')
}

@(test)
test_initial_state :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "hello", 0, 0)
	defer host_destroy(&h)
	snap := snapshot(&h.ctl)
	testing.expect_value(t, snap.mode, Mode.Normal)
	testing.expect_value(t, snap.label, "NORMAL")
	testing.expect_value(t, snap.pending, "")
	testing.expect(t, !snap.has_prompt, "no prompt")
	testing.expect(t, !snap.has_message, "no message")
	testing.expect_value(t, snap.cursor_shape, Cursor_Shape.Block)
	testing.expect_value(t, mode(&h.ctl), Mode.Normal)
	testing.expect_value(t, cursor_shape(&h.ctl), Cursor_Shape.Block)
	testing.expect(t, !allows_text_input(&h.ctl), "normal mode blocks typing")
	expect_register(t, &h, "", false)
	testing.expect(t, !h.ctl.has_search && !h.ctl.has_anchor && h.ctl.count == 0, "options absent")
}

@(test)
test_rust_baseline_traces :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "hello world\nsecond line", 2, 2)
	defer host_destroy(&h)
	press(t, &h, "i")
	expect_mode(t, &h, .Insert)
	testing.expect_value(t, cursor_shape(&h.ctl), Cursor_Shape.Bar)
	press(t, &h, "escape")
	expect_mode(t, &h, .Normal)
	h.sel = document.Selection{0, 0}
	press(t, &h, "d")
	expect_mode(t, &h, .Operator_Pending)
	testing.expect_value(t, cursor_shape(&h.ctl), Cursor_Shape.Underline)
	blur(&h.ctl)
	expect_mode(t, &h, .Normal)
	tap_mode(&h.ctl)
	expect_mode(t, &h, .Insert)
	tap_mode(&h.ctl)
	expect_mode(t, &h, .Normal)

	h2: Host
	host_init(t, &h2, "alpha beta\ngamma delta", 0, 0)
	defer host_destroy(&h2)
	press(t, &h2, "w")
	expect_effect(t, h2.eff, eff_move(6, 6))
	h2.sel = document.Selection{0, 0}
	press(t, &h2, "d")
	press(t, &h2, "d")
	expect_text(t, &h2, "gamma delta")
}

@(test)
test_escape_forms :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "ab\ncd", 3, 3)
	defer host_destroy(&h)
	// Insert escape at column zero stays at column zero.
	press(t, &h, "i")
	press(t, &h, "escape")
	expect_effect(t, h.eff, eff_move(3, 3))
	testing.expect(t, h.consumed, "escape consumes")
	// Ctrl-[ is escape; from Normal it collapses to head.
	h.sel = document.Selection{0, 2}
	press(t, &h, "[", true)
	expect_effect(t, h.eff, eff_move(2, 2))
	testing.expect(t, h.consumed, "ctrl-[ consumes")

	// Multibyte end of row: one scalar left, clamped to the last scalar.
	h2: Host
	host_init(t, &h2, "aé", 3, 3)
	defer host_destroy(&h2)
	press(t, &h2, "i")
	press(t, &h2, "escape")
	expect_effect(t, h2.eff, eff_move(1, 1))
	// Empty row.
	h3: Host
	host_init(t, &h3, "a\n\nb", 2, 2)
	defer host_destroy(&h3)
	press(t, &h3, "i")
	press(t, &h3, "escape")
	expect_effect(t, h3.eff, eff_move(2, 2))
	// Insert escape moves left over one scalar on the same row.
	h4: Host
	host_init(t, &h4, "hello world", 2, 2)
	defer host_destroy(&h4)
	press(t, &h4, "i")
	press(t, &h4, "escape")
	expect_effect(t, h4.eff, eff_move(1, 1))
	// Escape wins over a prompt, pending prefixes and visual state.
	keys(t, &h4, "2", "d")
	press(t, &h4, "escape")
	expect_mode(t, &h4, .Normal)
	expect_pending(t, &h4, "")
	press(t, &h4, "v")
	press(t, &h4, ":")
	press(t, &h4, "escape")
	expect_mode(t, &h4, .Normal)
	testing.expect(t, !h4.ctl.prompt_active && !h4.ctl.has_anchor, "reset by escape")
}

@(test)
test_blur_tap_boundary :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "one\ntwo", 0, 0)
	defer host_destroy(&h)
	// Blur clears pending and count, leaves only operator-pending.
	keys(t, &h, "3", "d")
	blur(&h.ctl)
	expect_mode(t, &h, .Normal)
	expect_pending(t, &h, "")
	testing.expect_value(t, h.ctl.count, uint(0))
	blur(&h.ctl)
	expect_mode(t, &h, .Normal)
	// Blur keeps the visual anchor, mode and prompt.
	press(t, &h, "v")
	blur(&h.ctl)
	expect_mode(t, &h, .Visual)
	testing.expect(t, h.ctl.has_anchor, "anchor survives blur")
	press(t, &h, "escape")
	press(t, &h, ":")
	blur(&h.ctl)
	testing.expect(t, h.ctl.prompt_active, "prompt survives blur")
	// Tap during a prompt is identity.
	tap_mode(&h.ctl)
	testing.expect(t, h.ctl.prompt_active, "prompt survives tap")
	expect_mode(t, &h, .Normal)
	press(t, &h, "escape")
	// Tap twice toggles; tap from Visual enters Insert and drops the anchor.
	tap_mode(&h.ctl)
	expect_mode(t, &h, .Insert)
	testing.expect(t, allows_text_input(&h.ctl), "insert allows typing")
	tap_mode(&h.ctl)
	expect_mode(t, &h, .Normal)
	press(t, &h, "v")
	tap_mode(&h.ctl)
	expect_mode(t, &h, .Insert)
	testing.expect(t, !h.ctl.has_anchor, "tap resets anchor")
	// Tap resets pending too.
	handle_escape(&h.ctl)
	keys(t, &h, "2", "g")
	tap_mode(&h.ctl)
	expect_pending(t, &h, "")

	// A prompt blocks typing even in Insert mode.
	h.ctl.mode = .Insert
	h.ctl.prompt_active = true
	testing.expect(t, !allows_text_input(&h.ctl), "prompt blocks typing")
	h.ctl.prompt_active = false
}

@(test)
test_message_lifetime_and_retained_state :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "one\ntwo", 0, 0)
	defer host_destroy(&h)
	keys(t, &h, "y", "y")
	expect_message(t, &h, "1 line(s) yanked")
	// Escape and blur keep the message; the next command clears it.
	press(t, &h, "escape")
	expect_message(t, &h, "1 line(s) yanked")
	press(t, &h, "/")
	press(t, &h, "z")
	press(t, &h, "enter")
	expect_message(t, &h, "Pattern not found: z")
	keys(t, &h, "l")
	expect_no_message(t, &h)
	// Document boundary clears message, resets state, keeps register and search.
	keys(t, &h, "y", "y")
	handle_escape(&h.ctl)
	testing.expect(t, h.ctl.has_message, "escape keeps message")
	on_document_boundary(&h.ctl)
	expect_no_message(t, &h)
	expect_register(t, &h, "one", true)
	testing.expect(t, h.ctl.has_search, "search survives the boundary")
	// Insert/Replace pass everything through, unknown keys are consumed.
	press(t, &h, "R")
	testing.expect(t, h.consumed, "unknown key is consumed")
	expect_effect(t, h.eff, eff_none())
	press(t, &h, "i")
	press(t, &h, "x")
	testing.expect(t, !h.consumed, "insert passes keys through")
	expect_effect(t, h.eff, eff_none())
	h.ctl.mode = .Replace
	press(t, &h, "x")
	testing.expect(t, !h.consumed, "replace passes keys through")
	testing.expect(t, allows_text_input(&h.ctl), "replace allows typing")
	testing.expect_value(t, cursor_shape(&h.ctl), Cursor_Shape.Underline)
	press(t, &h, "escape")
	expect_mode(t, &h, .Normal)
}

@(test)
test_ctrl_keys_and_undo :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "one\ntwo", 0, 0)
	defer host_destroy(&h)
	press(t, &h, "u")
	expect_effect(t, h.eff, Effect{kind = .Undo})
	testing.expect_value(t, h.undo_count, 1)
	keys(t, &h, "2", "g")
	// Other Ctrl keys pass through and keep the prefix.
	press(t, &h, "x", true)
	testing.expect(t, !h.consumed, "ctrl-x passes through")
	expect_pending(t, &h, "2g")
	// Normal-only Ctrl-r clears pending and count and emits Redo.
	press(t, &h, "r", true)
	testing.expect(t, h.consumed, "ctrl-r consumed")
	expect_effect(t, h.eff, Effect{kind = .Redo})
	expect_pending(t, &h, "")
	testing.expect_value(t, h.ctl.count, uint(0))
	testing.expect_value(t, h.redo_count, 1)
	// Ctrl-r is not redo in Visual mode.
	press(t, &h, "v")
	press(t, &h, "r", true)
	testing.expect(t, !h.consumed, "ctrl-r passes through in visual")
	expect_effect(t, h.eff, eff_none())
	// Ctrl with a digit does not start a count.
	press(t, &h, "escape")
	press(t, &h, "5", true)
	testing.expect(t, !h.consumed, "ctrl-5 passes through")
	testing.expect_value(t, h.ctl.count, uint(0))
	// Ctrl in a prompt appends nothing but is consumed.
	press(t, &h, ":")
	press(t, &h, "a", true)
	testing.expect(t, h.consumed, "prompt consumes ctrl keys")
	testing.expect_value(t, len(h.ctl.prompt_buf), 0)
	press(t, &h, "up")
	testing.expect_value(t, len(h.ctl.prompt_buf), 0)
}

@(test)
test_invalid_input_changes_nothing :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "aé\nb", 0, 0)
	defer host_destroy(&h)
	keys(t, &h, "2", "d")
	before := snapshot(&h.ctl)
	consumed, eff, err := handle_key(&h.ctl, "\xff", false, &h.doc, document.Selection{0, 0})
	testing.expect_value(t, err, Error.Invalid_Input)
	testing.expect(t, !consumed, "invalid key is not consumed")
	expect_effect(t, eff, eff_none())
	consumed, eff, err = handle_key(&h.ctl, "d", false, &h.doc, document.Selection{0, 2}) // inside é
	testing.expect_value(t, err, Error.Invalid_Input)
	consumed, eff, err = handle_key(&h.ctl, "d", false, &h.doc, document.Selection{0, 99}) // past EOF
	testing.expect_value(t, err, Error.Invalid_Input)
	after := snapshot(&h.ctl)
	testing.expect_value(t, after.pending, before.pending)
	testing.expect_value(t, after.mode, before.mode)
	testing.expect_value(t, h.ctl.count, uint(0))
}

// ---------------------------------------------------------------------------
// Counts and prefixes

@(test)
test_count_digits :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "abcdefghijklmnop", 0, 0)
	defer host_destroy(&h)
	// A bare 0 starts no count and is the row-start motion.
	h.sel = document.Selection{5, 5}
	press(t, &h, "0")
	expect_pending(t, &h, "")
	expect_sel(t, &h, 0, 0)
	// 10l moves ten scalars.
	keys(t, &h, "1", "0")
	expect_pending(t, &h, "10")
	testing.expect_value(t, h.ctl.count, uint(10))
	press(t, &h, "l")
	expect_sel(t, &h, 10, 10)
	expect_pending(t, &h, "")
	testing.expect_value(t, h.ctl.count, uint(0))
	// 9999, 10000 and 10001 saturate with the full display kept.
	keys(t, &h, "9", "9", "9", "9")
	testing.expect_value(t, h.ctl.count, uint(9999))
	press(t, &h, "escape")
	keys(t, &h, "1", "0", "0", "0", "0")
	testing.expect_value(t, h.ctl.count, uint(10000))
	press(t, &h, "1")
	testing.expect_value(t, h.ctl.count, uint(10000))
	expect_pending(t, &h, "100001")
	press(t, &h, "h")
	expect_sel(t, &h, 0, 0) // 10000 moves left, clamped at the row start
	// Thousands of nines never overflow and keep every digit.
	for _ in 0 ..< 5000 {
		press(t, &h, "9")
	}
	testing.expect_value(t, h.ctl.count, uint(10000))
	testing.expect_value(t, len(h.ctl.pending), 5000)
	press(t, &h, "l")
	expect_sel(t, &h, 15, 15)
	expect_pending(t, &h, "")
	// 0 continues an existing count.
	keys(t, &h, "2", "0")
	testing.expect_value(t, h.ctl.count, uint(20))
	press(t, &h, "escape")
	testing.expect_value(t, h.ctl.count, uint(0))
}

@(test)
test_count_with_motions :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "one two three four\nsecond\nthird\nfourth", 0, 0)
	defer host_destroy(&h)
	keys(t, &h, "3", "w")
	expect_sel(t, &h, 14, 14)
	keys(t, &h, "2", "b")
	expect_sel(t, &h, 4, 4)
	keys(t, &h, "2", "e")
	expect_sel(t, &h, 12, 12)
	h.sel = document.Selection{2, 2}
	keys(t, &h, "2", "j")
	expect_sel(t, &h, 28, 28) // "third" begins at 26; column 2
	keys(t, &h, "9", "k")
	expect_sel(t, &h, 2, 2)
	// Counted motions past the end stop at the last row / EOF.
	keys(t, &h, "9", "9", "j")
	expect_sel(t, &h, 34, 34) // "fourth" begins at 32; column 2
	keys(t, &h, "9", "w")
	expect_sel(t, &h, 38, 38) // EOF
}

@(test)
test_g_prefixes_and_counts :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "one\ntwo\nthree", 8, 8)
	defer host_destroy(&h)
	// gg, then 2gg (the count before g is dropped, so it targets line zero).
	keys(t, &h, "g")
	expect_pending(t, &h, "g")
	press(t, &h, "g")
	expect_sel(t, &h, 0, 0)
	expect_pending(t, &h, "")
	h.sel = document.Selection{8, 8}
	press(t, &h, "2")
	expect_pending(t, &h, "2")
	press(t, &h, "g")
	expect_pending(t, &h, "2g")
	testing.expect_value(t, h.ctl.count, uint(0))
	press(t, &h, "g")
	expect_sel(t, &h, 0, 0)
	expect_pending(t, &h, "")
	// G and 2G both go to the last line start.
	press(t, &h, "G")
	expect_sel(t, &h, 8, 8)
	h.sel = document.Selection{0, 0}
	keys(t, &h, "2", "G")
	expect_sel(t, &h, 8, 8)
	// gx consumes and clears.
	keys(t, &h, "g", "x")
	expect_pending(t, &h, "")
	expect_effect(t, h.eff, eff_none())
	testing.expect(t, h.consumed, "gx consumed")
	// A digit after g breaks the suffix test: g2g leaves g2g pending.
	keys(t, &h, "g", "2", "g")
	expect_pending(t, &h, "g2g")
	press(t, &h, "escape")
	// 2g then escape clears.
	keys(t, &h, "2", "g", "escape")
	expect_pending(t, &h, "")
	expect_mode(t, &h, .Normal)
	// A fresh gg after the escape goes to the first row.
	keys(t, &h, "g", "g")
	expect_sel(t, &h, 0, 0)
}

@(test)
test_operator_prefix_counts :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "one\ntwo\nthree", 0, 0)
	defer host_destroy(&h)
	// 2dd removes one line (the count is dropped when d starts).
	keys(t, &h, "2", "d")
	expect_pending(t, &h, "2d")
	expect_mode(t, &h, .Operator_Pending)
	press(t, &h, "d")
	expect_text(t, &h, "two\nthree")
	expect_pending(t, &h, "")
	expect_mode(t, &h, .Normal)
	// 2d0 cancels: 0 is not an operator target.
	keys(t, &h, "2", "d", "0")
	expect_text(t, &h, "two\nthree")
	expect_mode(t, &h, .Normal)
	expect_pending(t, &h, "")
	press(t, &h, "i")
	expect_mode(t, &h, .Insert)
	expect_pending(t, &h, "")
	press(t, &h, "escape")
	// d2d cancels: the pending operator byte is the digit.
	keys(t, &h, "d", "2", "d")
	expect_text(t, &h, "two\nthree")
	expect_mode(t, &h, .Normal)
	expect_pending(t, &h, "")
	// Invalid motions cancel and consume.
	keys(t, &h, "d", "q")
	expect_mode(t, &h, .Normal)
	testing.expect(t, h.consumed, "invalid operator motion is consumed")
	expect_effect(t, h.eff, eff_none())
	// Blur cancels a pending operator.
	keys(t, &h, "y")
	blur(&h.ctl)
	keys(t, &h, "d")
	expect_mode(t, &h, .Operator_Pending)
	press(t, &h, "escape")

	// c2w deletes without entering Insert (the operator byte is the digit).
	h2: Host
	host_init(t, &h2, "one two three", 0, 0)
	defer host_destroy(&h2)
	keys(t, &h2, "c", "2", "w")
	expect_text(t, &h2, "three")
	expect_mode(t, &h2, .Normal)
	expect_register(t, &h2, "one two ", false)
	// y2w deletes too: the operator byte is the digit '2', which is neither y nor c.
	h3: Host
	host_init(t, &h3, "one two three", 4, 4)
	defer host_destroy(&h3)
	keys(t, &h3, "y", "2", "w")
	expect_effect(t, h3.eff, eff_replace(4, 13, "", 4, 4))
	expect_text(t, &h3, "one ")
	expect_register(t, &h3, "two three", false)
	expect_mode(t, &h3, .Normal)
}

// ---------------------------------------------------------------------------
// Row motions

@(test)
test_row_motions_h_l :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "ab\ncd", 1, 1)
	defer host_destroy(&h)
	press(t, &h, "l")
	expect_sel(t, &h, 1, 1) // stops on the last scalar
	press(t, &h, "h")
	expect_sel(t, &h, 0, 0)
	press(t, &h, "h")
	expect_sel(t, &h, 0, 0)
	// h never crosses a row; l never reaches LF.
	h.sel = document.Selection{3, 3}
	press(t, &h, "h")
	expect_sel(t, &h, 3, 3)
	h.sel = document.Selection{2, 2} // on the LF
	press(t, &h, "l")
	expect_sel(t, &h, 1, 1)
}

@(test)
test_row_motions_j_k :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "éa\nxyz\n\nb", 2, 2)
	defer host_destroy(&h)
	press(t, &h, "j")
	expect_sel(t, &h, 5, 5) // second row, scalar column 1
	press(t, &h, "j")
	expect_sel(t, &h, 8, 8) // empty row
	press(t, &h, "j")
	expect_sel(t, &h, 9, 9) // "b", column 0
	press(t, &h, "j")
	expect_sel(t, &h, 9, 9) // last row stays
	press(t, &h, "k")
	expect_sel(t, &h, 8, 8)
	press(t, &h, "k")
	expect_sel(t, &h, 4, 4) // no remembered preferred column
	press(t, &h, "k")
	expect_sel(t, &h, 0, 0)
	press(t, &h, "k")
	expect_sel(t, &h, 0, 0)
	// A short destination row clamps the column to its last scalar.
	h.sel = document.Selection{7, 7} // "xyz" column 3 is past the row; use the LF end
	press(t, &h, "j")
	expect_sel(t, &h, 8, 8)
}

@(test)
test_row_motions_zero_caret_dollar :: proc(t: ^testing.T) {
	h: Host
	// 0 goes to the start; ^ skips Unicode whitespace including to the row end.
	host_init(t, &h, "　  x\n  \nabc", 7, 7)
	defer host_destroy(&h)
	press(t, &h, "0")
	expect_sel(t, &h, 0, 0)
	press(t, &h, "^")
	expect_sel(t, &h, 6, 6) // 3 + 1 + 2 bytes of whitespace
	h.sel = document.Selection{9, 9}
	press(t, &h, "^")
	expect_sel(t, &h, 10, 10) // whitespace-only row: the row end (10 is the LF)
	h.sel = document.Selection{0, 0}
	// $ lands on the last scalar.
	h2: Host
	host_init(t, &h2, "aé\n\nab\r\ncd", 0, 0)
	defer host_destroy(&h2)
	press(t, &h2, "$")
	expect_sel(t, &h2, 1, 1)
	h2.sel = document.Selection{4, 4}
	press(t, &h2, "$")
	expect_sel(t, &h2, 4, 4) // empty row
	h2.sel = document.Selection{5, 5}
	press(t, &h2, "$")
	expect_sel(t, &h2, 7, 7) // CR is a scalar of the row: "ab\r" has last scalar CR
}

@(test)
test_row_motions_empty_documents_and_eof :: proc(t: ^testing.T) {
	h: Host
	host_init(t, &h, "", 0, 0)
	defer host_destroy(&h)
	for k in ([?]string{"h", "j", "k", "l", "0", "^", "$", "w", "b", "e", "G"}) {
		press(t, &h, k)
		expect_sel(t, &h, 0, 0)
		testing.expect(t, h.consumed, "motion consumed")
	}
	keys(t, &h, "g", "g")
	expect_sel(t, &h, 0, 0)
	// Two LFs make three empty rows.
	h2: Host
	host_init(t, &h2, "\n\n", 0, 0)
	defer host_destroy(&h2)
	press(t, &h2, "j")
	expect_sel(t, &h2, 1, 1)
	press(t, &h2, "G")
	expect_sel(t, &h2, 2, 2)
	press(t, &h2, "$")
	expect_sel(t, &h2, 2, 2)
	keys(t, &h2, "g", "g")
	expect_sel(t, &h2, 0, 0)
	// A trailing LF has a final empty row that G reaches.
	h3: Host
	host_init(t, &h3, "a\n", 0, 0)
	defer host_destroy(&h3)
	press(t, &h3, "G")
	expect_sel(t, &h3, 2, 2)
	// CRLF keeps CR in the row; w/b/e treat CR as whitespace.
	h4: Host
	host_init(t, &h4, "ab\r\ncd", 0, 0)
	defer host_destroy(&h4)
	press(t, &h4, "w")
	expect_sel(t, &h4, 4, 4)
	press(t, &h4, "b")
	expect_sel(t, &h4, 0, 0)
	press(t, &h4, "e")
	expect_sel(t, &h4, 1, 1)
}

@(test)
test_helper_arguments_at_the_limits :: proc(t: ^testing.T) {
	testing.expect_value(t, clamp_normal_col(max(uint), max(uint)), max(uint) - 1)
	testing.expect_value(t, clamp_normal_col(max(uint), 0), uint(0))
	testing.expect_value(t, clamp_normal_col(0, 0), uint(0))
	testing.expect_value(t, clamp_normal_col(3, 1), uint(0))
	testing.expect_value(t, clamp_normal_col(2, 10), uint(2))
	testing.expect_value(t, sat_add(max(uint), 1), max(uint))
	testing.expect_value(t, sat_add(max(uint) - 1, 1), max(uint))
	testing.expect_value(t, sat_sub(0, max(uint)), uint(0))
	testing.expect_value(t, sat_sub(5, 3), uint(2))
	// Word motions accept every uint: clamp to EOF and floor to a boundary.
	testing.expect_value(t, next_word_start("ab cd", max(uint)), uint(5))
	testing.expect_value(t, prev_word_start("ab cd", max(uint)), uint(3))
	testing.expect_value(t, next_word_end("ab cd", max(uint)), uint(5))
	testing.expect_value(t, next_word_start("é", 1), uint(2)) // mid-scalar floors to 0
	testing.expect_value(t, prev_word_start("", 0), uint(0))
	testing.expect_value(t, next_word_end("", 0), uint(0))
	testing.expect_value(t, floor_boundary("é", 1), uint(0))
	testing.expect_value(t, floor_boundary("é", max(uint)), uint(2))
	// Growth checks never overflow.
	testing.expect(t, growth_fits(10, 3, 3, 5, 100), "fits")
	testing.expect(t, growth_fits(10, 0, 10, 100, 100), "replaces everything")
	testing.expect(t, !growth_fits(10, 3, 3, 91, 100), "one byte too many")
	testing.expect(t, !growth_fits(10, 4, 3, 0, 100), "unordered span")
	testing.expect(t, !growth_fits(10, 3, 11, 0, 100), "span past EOF")
	testing.expect(t, !growth_fits(max(uint), 0, 0, max(uint), max(uint) - 1), "document beyond limit")
	testing.expect(t, growth_fits(max(uint), 0, max(uint), max(uint), max(uint)), "maximal replace")
	testing.expect(t, !growth_fits(5, 0, 0, max(uint), 100), "huge insertion")
}

// ---------------------------------------------------------------------------
// Word motions and Unicode classification

@(test)
test_word_motions_unicode_example :: proc(t: ^testing.T) {
	text := "é_中！🙂\nβ"
	testing.expect_value(t, next_word_start(text, 0), uint(6))
	testing.expect_value(t, next_word_start(text, 6), uint(14))
	testing.expect_value(t, next_word_start(text, 14), uint(16))
	testing.expect_value(t, prev_word_start(text, 14), uint(6))
	testing.expect_value(t, prev_word_start(text, 6), uint(0))
	testing.expect_value(t, prev_word_start(text, 16), uint(14))
	testing.expect_value(t, next_word_end(text, 0), uint(3))
	testing.expect_value(t, next_word_end(text, 3), uint(9))
	testing.expect_value(t, next_word_end(text, 9), uint(14))
	// End of text: no next run returns the original head.
	testing.expect_value(t, next_word_end(text, 14), uint(14))
	testing.expect_value(t, next_word_end(text, 16), uint(16))
	testing.expect_value(t, next_word_start(text, 16), uint(16))

	h: Host
	host_init(t, &h, text, 0, 0)
	defer host_destroy(&h)
	press(t, &h, "w")
	expect_sel(t, &h, 6, 6)
	press(t, &h, "w")
	expect_sel(t, &h, 14, 14)
	press(t, &h, "b")
	expect_sel(t, &h, 6, 6)
	h.sel = document.Selection{0, 0}
	keys(t, &h, "e", "e", "e")
	expect_sel(t, &h, 14, 14)
}

@(test)
test_word_classes_and_marks :: proc(t: ^testing.T) {
	// A combining acute accent (Mn, not Alphabetic) is its own non-word class,
	// so it ends a word run; U+0345 (Other_Alphabetic) continues one.
	acute := "éx y"
	testing.expect_value(t, next_word_start(acute, 0), uint(1))
	testing.expect_value(t, next_word_start(acute, 1), uint(3))
	testing.expect_value(t, next_word_end(acute, 0), uint(1))
	alpha_mark := "aͅb c"
	testing.expect_value(t, next_word_start(alpha_mark, 0), uint(5))
	// Underscore and digits join words; punctuation is another class.
	testing.expect_value(t, next_word_start("a_1.b", 0), uint(3))
	testing.expect_value(t, next_word_start("a_1.b", 3), uint(4))
	testing.expect_value(t, next_word_start("  ab", 0), uint(2))
	testing.expect_value(t, next_word_end("  ab", 0), uint(3))
	testing.expect_value(t, prev_word_start("ab  ", 4), uint(0))
	testing.expect_value(t, prev_word_start("   ", 3), uint(0))
	// Non-ASCII numeric and alphabetic properties follow Rust.
	numerics := [?]rune{'²', '½', '٣', 'ⅷ', '〇', '中', 'é', 'β', 'ª', 'ͅ', 'ั'}
	for r in numerics {
		testing.expect(t, is_alphanumeric(r), "alphabetic or numeric")
		testing.expect(t, is_word_char(r), "word character")
	}
	non_words := [?]rune{'→', '·', '！', '́', '\U0001F642', '.', '-', '​', '×'}
	for r in non_words {
		testing.expect(t, !is_word_char(r), "not a word character")
	}
	testing.expect(t, is_word_char('ⸯ'), "U+2E2F is alphabetic in the pinned Rust toolchain")
	testing.expect(t, is_word_char('_'), "underscore")
	// Unicode spaces are whitespace; zero-width space and U+180E are not.
	spaces := [?]rune{'\t', '\n', '\r', ' ', '\u0085', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', ' ', '　'}
	for r in spaces {
		testing.expect(t, is_white_space(r), "white space")
	}
	for r in ([?]rune{'​', '᠎', '\uFEFF', 'a', '\u0000'}) {
		testing.expect(t, !is_white_space(r), "not white space")
	}
	alphabetic, numeric := unicode_table_counts()
	testing.expect(t, alphabetic > 700 && numeric > 100, "unicode tables are populated")
	// Whitespace-only and exhausted runs.
	testing.expect_value(t, next_word_start("a b", 2), uint(3))
	testing.expect_value(t, next_word_end("a b", 2), uint(2))
	testing.expect_value(t, next_word_start("　　x", 0), uint(6))
}

@(test)
test_text_helpers :: proc(t: ^testing.T) {
	testing.expect_value(t, scalar_count(""), uint(0))
	testing.expect_value(t, scalar_count("aé中🙂"), uint(4))
	testing.expect_value(t, scalar_count("é"), uint(2))
	testing.expect_value(t, trim_white_space("　 a b  \n"), "a b")
	testing.expect_value(t, trim_white_space(" 　 "), "")
	testing.expect_value(t, trim_white_space(""), "")
	Parse :: struct {
		s:  string,
		v:  uint,
		ok: bool,
	}
	rows := [?]Parse {
		{"0", 0, true},
		{"7", 7, true},
		{"+2", 2, true},
		{"007", 7, true},
		{"18446744073709551615", max(uint), true},
		{"18446744073709551616", 0, false},
		{"99999999999999999999999", 0, false},
		{"", 0, false},
		{"+", 0, false},
		{"-0", 0, false},
		{"-1", 0, false},
		{"1 ", 0, false},
		{"٣", 0, false},
		{"1_0", 0, false},
		{"++1", 0, false},
	}
	for r in rows {
		v, ok := parse_usize(r.s)
		testing.expect_value(t, ok, r.ok)
		testing.expect_value(t, v, r.v)
	}
	name, args := split_ex_command("w  foo  bar")
	testing.expect_value(t, name, "w")
	testing.expect_value(t, args, "foo  bar")
	name, args = split_ex_command("w　foo 　")
	testing.expect_value(t, name, "w")
	testing.expect_value(t, args, "foo")
	name, args = split_ex_command("write")
	testing.expect_value(t, name, "write")
	testing.expect_value(t, args, "")
	name, args = split_ex_command("")
	testing.expect_value(t, name, "")
}
