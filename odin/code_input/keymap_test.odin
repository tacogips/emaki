#+test
package emaki_code_input

import "core:testing"
import "../document"
import ed "../editor"

READLINE_CASES := [11]struct {key: string, kind: Edit_Command_Kind} {
	{"a", .Home}, {"e", .End}, {"f", .Right}, {"b", .Left}, {"p", .Up}, {"n", .Down},
	{"h", .Backspace}, {"d", .Delete}, {"k", .Kill_To_Line_End}, {"u", .Kill_To_Line_Start},
	{"w", .Delete_Word_Backward},
}

@(test)
readline_keys_respect_profile_and_vim :: proc(t: ^testing.T) {
	ctrl := Key_Mods{ctrl = true}
	for c in READLINE_CASES {
		for vim in ([2]bool{false, true}) {
			got, ok := map_keystroke(c.key, ctrl, vim, true)
			testing.expectf(t, ok && got.kind == c.kind, "readline %s vim %v gave %v", c.key, vim, got.kind)
		}
		_, basic := map_keystroke_with_profile(c.key, ctrl, false, true, .Basic)
		_, no_text := map_keystroke(c.key, ctrl, false, false)
		_, with_alt := map_keystroke(c.key, {ctrl = true, alt = true}, false, true)
		testing.expectf(t, !basic && !no_text && !with_alt, "%s mapped outside readline", c.key)
		modal, ok := map_keystroke(c.key, ctrl, true, false)
		testing.expect(t, ok && modal.kind == .Vim_Key && modal.key == c.key && modal.ctrl)
	}
	extend, ok := map_keystroke("E", {ctrl = true, shift = true}, false, true)
	testing.expect(t, ok && extend.kind == .End && extend.extend)
}

@(test)
command_chords :: proc(t: ^testing.T) {
	cases := []struct {key: string, shift: bool, kind: Edit_Command_Kind} {
		{"f", true, .Format}, {"a", false, .Select_All}, {"z", true, .Redo}, {"z", false, .Undo},
		{"c", false, .Copy}, {"x", false, .Cut}, {"v", false, .Paste},
	}
	for c in cases {
		got, ok := key_down_command(c.key, {cmd = true, shift = c.shift}, false, true)
		testing.expectf(t, ok && got.kind == c.kind, "command %s gave %v", c.key, got.kind)
	}
	for key in ([]string{"f", "j", "q", "left", "猫"}) {
		_, ok := map_keystroke(key, {cmd = true}, false, true)
		testing.expectf(t, !ok, "command %s was mapped", key)
	}
}

// Negative control of the invariant. No printable key yields a key-down command.
@(test)
printable_keys_defer_to_ime :: proc(t: ^testing.T) {
	for key in ([]string{"a", "Z", "[", " ", "é", "猫", "😀"}) {
		for vim in ([2]bool{false, true}) {
			for shift in ([2]bool{false, true}) {
				got, ok := key_down_command(key, {shift = shift}, vim, true)
				testing.expectf(t, !ok, "printable %q returned %v", key, got.kind)
			}
		}
		direct, mapped := map_keystroke(key, {}, false, true)
		testing.expect(t, mapped && direct.kind == .Insert && direct.text == key)
	}
	enter, ok := key_down_command("enter", {}, false, true)
	testing.expect(t, ok && enter.kind == .Insert && enter.text == "\n")
	tab, tab_ok := key_down_command("tab", {}, false, true)
	testing.expect(t, tab_ok && tab.text == "\t")
	for key in ([]string{"", "ab", "\x01", "\x7f", "\xff"}) {
		_, mapped := map_keystroke(key, {}, false, true)
		testing.expectf(t, !mapped, "%q is not a printable key", key)
	}
}

@(test)
escape_routes :: proc(t: ^testing.T) {
	_, plain := key_down_command("escape", {}, false, true)
	testing.expect(t, !plain)
	for allows in ([2]bool{false, true}) {
		esc, ok := key_down_command("escape", {}, true, allows)
		testing.expect(t, ok && esc.kind == .Vim_Key && esc.key == "escape" && !esc.ctrl)
		bracket, bracket_ok := key_down_command("[", {ctrl = true}, true, allows)
		testing.expect(t, bracket_ok && bracket.kind == .Vim_Key && bracket.key == "escape")
	}
	_, command := key_down_command("escape", {cmd = true}, true, true)
	testing.expect(t, !command)
}

@(private)
engine :: proc(t: ^testing.T, e: ^ed.Engine, text: string) -> bool {
	return testing.expect_value(t, ed.engine_init(e, text, ed.config_default()), ed.Error.None)
}

@(private)
Board :: struct {
	data:          [64]u8,
	n, reads, writes: int,
	reject:        bool,
}

@(private)
board_clipboard :: proc(b: ^Board) -> Clipboard {
	return {
		user = b,
		read = proc(user: rawptr) -> (string, bool, bool) {
			b := (^Board)(user)
			b.reads += 1
			return string(b.data[:b.n]), true, !b.reject
		},
		write = proc(user: rawptr, value: string) -> bool {
			b := (^Board)(user)
			b.writes += 1
			if b.reject || len(value) > len(b.data) {return false}
			b.n = copy(b.data[:], value)
			return true
		},
	}
}

@(test)
read_only_blocks_every_mutation :: proc(t: ^testing.T) {
	e: ed.Engine
	if !engine(t, &e, "ab cd\nef") {return}
	defer ed.engine_destroy(&e)
	_, err := ed.engine_insert_text(&e, "x")
	testing.expect_value(t, err, ed.Error.None)
	ed.engine_set_selection(&e, {1, 4})
	ed.engine_set_read_only(&e, true)
	board := Board{}
	board.n = copy(board.data[:], "paste")
	rev := ed.engine_revision(&e)
	for kind in Edit_Command_Kind {
		if !is_mutating(kind) {continue}
		changed, aerr := apply_command_with_clipboard(&e, {kind = kind, text = "q"}, board_clipboard(&board))
		testing.expectf(t, !changed && aerr == .None, "%v edited a read-only document", kind)
		changed, aerr = apply_command(&e, {kind = kind, text = "q"})
		testing.expect(t, !changed && aerr == .None)
	}
	testing.expect_value(t, ed.engine_text(&e), "xab cd\nef")
	testing.expect_value(t, ed.engine_revision(&e), rev)
	testing.expect_value(t, ed.engine_selection(&e), document.Selection{1, 4})
	testing.expect(t, board.reads == 0 && board.writes == 0)
	// Copy and navigation stay available.
	_, _ = apply_command_with_clipboard(&e, {kind = .Copy}, board_clipboard(&board))
	testing.expect_value(t, string(board.data[:board.n]), "ab ")
	moved, _ := apply_command(&e, {kind = .End})
	testing.expect(t, moved)
	testing.expect_value(t, ed.engine_selection(&e), document.Selection{6, 6})
}

@(test)
readline_kills_are_single_undo_entries :: proc(t: ^testing.T) {
	e: ed.Engine
	if !engine(t, &e, "こんにちは 世界") {return}
	defer ed.engine_destroy(&e)
	ed.engine_set_selection(&e, {uint(len("こん")), uint(len("こん"))})
	for c in ([]struct {kind: Edit_Command_Kind, want: string} {
		{.Kill_To_Line_Start, "にちは 世界"}, {.Kill_To_Line_End, ""},
	}) {
		changed, err := apply_command(&e, {kind = c.kind})
		testing.expect(t, changed && err == .None)
		testing.expect_value(t, ed.engine_text(&e), c.want)
	}
	changed, _ := apply_command(&e, {kind = .Delete_Word_Backward})
	testing.expect(t, !changed)
	_, _ = apply_command(&e, {kind = .Undo})
	testing.expect_value(t, ed.engine_text(&e), "にちは 世界")
	_, _ = apply_command(&e, {kind = .Undo})
	testing.expect_value(t, ed.engine_text(&e), "こんにちは 世界")
}

@(test)
clipboard_transactions_are_atomic :: proc(t: ^testing.T) {
	e: ed.Engine
	if !engine(t, &e, "a😀 b") {return}
	defer ed.engine_destroy(&e)
	board := Board{reject = true}
	ed.engine_set_selection(&e, {1, 5})
	changed, _ := apply_command_with_clipboard(&e, {kind = .Cut}, board_clipboard(&board))
	testing.expect(t, !changed)
	testing.expect_value(t, ed.engine_text(&e), "a😀 b")
	board.reject = false
	changed, _ = apply_command_with_clipboard(&e, {kind = .Cut}, board_clipboard(&board))
	testing.expect(t, changed)
	testing.expect_value(t, ed.engine_text(&e), "a b")
	ed.engine_set_selection(&e, {3, 3})
	changed, _ = apply_command_with_clipboard(&e, {kind = .Paste}, board_clipboard(&board))
	testing.expect(t, changed)
	testing.expect_value(t, ed.engine_text(&e), "a b😀")
	_, _ = apply_command(&e, {kind = .Undo})
	testing.expect_value(t, ed.engine_text(&e), "a b")
}

@(test)
format_preserves_malformed_json :: proc(t: ^testing.T) {
	cfg := ed.config_default()
	cfg.language = .Json
	e: ed.Engine
	if !testing.expect_value(t, ed.engine_init(&e, "[1,]", cfg), ed.Error.None) {return}
	defer ed.engine_destroy(&e)
	rev := ed.engine_revision(&e)
	changed, diag, err := format_engine(&e)
	testing.expect(t, !changed && err == .None && diag.status == .Invalid_Json)
	testing.expect_value(t, ed.engine_text(&e), "[1,]")
	testing.expect_value(t, ed.engine_revision(&e), rev)
}

@(test)
utf16_snaps_and_clamps :: proc(t: ^testing.T) {
	text := "a😀b"
	testing.expect_value(t, utf16_to_byte(text, 3), 5)
	testing.expect_value(t, utf16_to_byte(text, 2), 1)
	testing.expect_value(t, byte_to_utf16(text, 3), 1)
	testing.expect_value(t, utf16_to_byte(text, 20), uint(len(text)))
	testing.expect_value(t, byte_to_utf16(text, 99), 4)
	testing.expect_value(t, bytes_range_to_utf16(text, {1, 5}), Utf16_Range{1, 3})
	testing.expect_value(t, utf16_range_to_bytes("日本", {1, 2}), Byte_Range{3, 6})
}

@(test)
ime_ranges_mark_commit_and_undo :: proc(t: ^testing.T) {
	e: ed.Engine
	if !engine(t, &e, "a😀b") {return}
	defer ed.engine_destroy(&e)
	text, actual := text_for_range(&e, {1, 3})
	testing.expect_value(t, text, "😀")
	testing.expect_value(t, actual, Utf16_Range{1, 3})
	changed, err := replace_and_mark_text_in_range(&e, {1, 3}, true, "猫", {0, 1}, true)
	testing.expect(t, changed && err == .None)
	marked, present := marked_text_range(&e)
	testing.expect(t, present && marked == Utf16_Range{1, 2})
	testing.expect_value(t, selected_text_range(&e), Utf16_Range{1, 2})
	changed, _ = replace_text_in_range(&e, {}, false, "犬")
	testing.expect(t, changed)
	testing.expect_value(t, ed.engine_text(&e), "a犬b")
	_, present = marked_text_range(&e)
	testing.expect(t, !present)
	_, _ = ed.engine_undo(&e)
	testing.expect_value(t, ed.engine_text(&e), "a猫b")
	changed, _ = replace_and_mark_text_in_range(&e, {1, 2}, true, "", {}, false)
	testing.expect(t, changed)
	_, present = marked_text_range(&e)
	testing.expect(t, !present)
	testing.expect_value(t, ed.engine_text(&e), "ab")
	set_selected_text_range(&e, {0, 9})
	testing.expect_value(t, selected_text_range(&e), Utf16_Range{0, text_length_utf16(&e)})
	ed.engine_set_read_only(&e, true)
	changed, _ = replace_text_in_range(&e, {}, false, "q")
	testing.expect(t, !changed)
	changed, _ = replace_and_mark_text_in_range(&e, {}, false, "q", {}, false)
	testing.expect(t, !changed)
	testing.expect_value(t, ed.engine_text(&e), "ab")
}

// is_mutating does not list Vim keys, so their read-only refusal needs its own
// control. Vim undo would otherwise edit a read-only document.
@(test)
apply_command_refuses_vim_keys_when_read_only :: proc(t: ^testing.T) {
	cfg := ed.config_default()
	cfg.vim_enabled = true
	e: ed.Engine
	if !testing.expect_value(t, ed.engine_init(&e, "one\ntwo", cfg), ed.Error.None) {return}
	defer ed.engine_destroy(&e)
	for _ in 0 ..< 2 {_, _ = apply_command(&e, {kind = .Vim_Key, key = "d"})}
	testing.expect_value(t, ed.engine_text(&e), "two")
	ed.engine_set_read_only(&e, true)
	rev := ed.engine_revision(&e)
	undo := Edit_Command{kind = .Vim_Key, key = "u"}
	changed, err := apply_command(&e, undo)
	testing.expect(t, !changed && err == .None)
	changed, err = apply_command_with_clipboard(&e, undo, {})
	testing.expect(t, !changed && err == .None)
	testing.expect_value(t, ed.engine_text(&e), "two")
	testing.expect_value(t, ed.engine_revision(&e), rev)
	ed.engine_set_read_only(&e, false)
	_, _ = apply_command(&e, undo)
	testing.expect_value(t, ed.engine_text(&e), "one\ntwo")
}

@(test)
apply_command_format_is_one_undo_entry :: proc(t: ^testing.T) {
	cfg := ed.config_default()
	cfg.language = .Json
	e: ed.Engine
	if !testing.expect_value(t, ed.engine_init(&e, "[1]", cfg), ed.Error.None) {return}
	defer ed.engine_destroy(&e)
	changed, err := apply_command(&e, {kind = .Format})
	testing.expect(t, changed && err == .None)
	testing.expect_value(t, ed.engine_text(&e), "[\n  1\n]\n")
	_, _ = apply_command(&e, {kind = .Undo})
	testing.expect_value(t, ed.engine_text(&e), "[1]")
	_, _ = apply_command(&e, {kind = .Redo})
	testing.expect_value(t, ed.engine_text(&e), "[\n  1\n]\n")
}
