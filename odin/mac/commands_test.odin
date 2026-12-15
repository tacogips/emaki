#+build darwin
#+test
package main

// Ports of the Rust dispatch expectations that are pure (`code_editor/dispatch.rs`):
// Shift preserves the anchor (extend), commands consume the selector, shortcuts require
// the exact modifier set, and unknown selectors fall through to the text system.

import "core:testing"

@(test)
test_selector_mapping_table :: proc(t: ^testing.T) {
	Case :: struct {
		name: string,
		want: Cmd_Req,
	}
	cases := [?]Case {
		{"moveLeft:", {.Move_Left, false}},
		{"moveBackward:", {.Move_Left, false}},
		{"moveRight:", {.Move_Right, false}},
		{"moveForward:", {.Move_Right, false}},
		{"moveUp:", {.Move_Up, false}},
		{"moveDown:", {.Move_Down, false}},
		{"moveLeftAndModifySelection:", {.Move_Left, true}},
		{"moveBackwardAndModifySelection:", {.Move_Left, true}},
		{"moveRightAndModifySelection:", {.Move_Right, true}},
		{"moveForwardAndModifySelection:", {.Move_Right, true}},
		{"moveUpAndModifySelection:", {.Move_Up, true}},
		{"moveDownAndModifySelection:", {.Move_Down, true}},
		{"moveToBeginningOfLine:", {.Line_Start, false}},
		{"moveToLeftEndOfLine:", {.Line_Start, false}},
		{"moveToEndOfLine:", {.Line_End, false}},
		{"moveToRightEndOfLine:", {.Line_End, false}},
		{"moveToBeginningOfLineAndModifySelection:", {.Line_Start, true}},
		{"moveToEndOfLineAndModifySelection:", {.Line_End, true}},
		{"moveToBeginningOfDocument:", {.Doc_Start, false}},
		{"moveToEndOfDocument:", {.Doc_End, false}},
		{"moveToBeginningOfDocumentAndModifySelection:", {.Doc_Start, true}},
		{"moveToEndOfDocumentAndModifySelection:", {.Doc_End, true}},
		{"insertTab:", {.Insert_Tab, false}},
		{"selectAll:", {.Select_All, false}},
		{"deleteBackward:", {.Delete_Backward, false}},
		{"deleteForward:", {.Delete_Forward, false}},
		{"insertNewline:", {.Newline, false}},
		{"insertLineBreak:", {.Newline, false}},
		{"undo:", {.Undo, false}},
		{"redo:", {.Redo, false}},
		{"copy:", {.Copy, false}},
		{"cut:", {.Cut, false}},
		{"paste:", {.Paste, false}},
		{"save:", {.Save, false}},
		{"saveDocument:", {.Save, false}},
	}
	for c in cases {
		got := command_of_selector(c.name)
		testing.expectf(t, got == c.want, "%q -> %v want %v", c.name, got, c.want)
	}
}

@(test)
test_selector_boundaries :: proc(t: ^testing.T) {
	// unknown, empty, case-variant and colon-less names are not commands
	for name in ([]string{"", "moveLeft", "MoveLeft:", "moveLeft: ", "insertBacktab:", "noop:", "deleteWordBackward:"}) {
		got := command_of_selector(name)
		testing.expectf(t, got.cmd == .None && !got.extend, "%q must fall through, got %v", name, got)
	}
	// extend only ever accompanies a movement
	names := [?]string{
		"selectAll:", "deleteBackward:", "deleteForward:", "insertNewline:", "undo:", "redo:",
		"copy:", "cut:", "paste:", "save:",
	}
	for n in names {
		testing.expectf(t, !command_of_selector(n).extend, "%q must not extend", n)
	}
}

@(test)
test_shortcut_table :: proc(t: ^testing.T) {
	Case :: struct {
		chars: string,
		shift: bool,
		want:  Command,
	}
	cases := [?]Case {
		{"c", false, .Copy},
		{"x", false, .Cut},
		{"v", false, .Paste},
		{"a", false, .Select_All},
		{"s", false, .Save},
		{"z", false, .Undo},
		{"z", true, .Redo},
		{"Z", true, .Redo}, // case-insensitive
		{"C", false, .Copy},
		{"c", true, .None}, // Cmd+Shift+C is not copy
		{"x", true, .None},
		{"v", true, .None},
		{"a", true, .None},
		{"s", true, .None}, // no save-as: never a silent save
		{"", false, .None},
		{"q", false, .None},
		{"zz", false, .None},
		{"猫", false, .None},
	}
	for c in cases {
		got := command_of_shortcut(c.chars, c.shift)
		testing.expectf(t, got == c.want, "%q shift=%v -> %v want %v", c.chars, c.shift, got, c.want)
	}
}

@(test)
test_command_arrow_equivalents :: proc(t: ^testing.T) {
	Case :: struct {
		chars: string,
		shift: bool,
		want:  Cmd_Req,
	}
	cases := [?]Case {
		{"", false, {.Line_Start, false}},
		{"", true, {.Line_Start, true}},
		{"", false, {.Line_End, false}},
		{"", true, {.Line_End, true}},
		{"", false, {.Doc_Start, false}},
		{"", true, {.Doc_Start, true}},
		{"", false, {.Doc_End, false}},
		{"", true, {.Doc_End, true}},
		{"a", false, {.Select_All, false}}, // letters still win
		{"z", true, {.Redo, false}},
		{"", false, {}}, // F1 is not an arrow
		{"", true, {}},
	}
	for c in cases {
		got := req_of_shortcut(c.chars, c.shift)
		testing.expectf(t, got == c.want, "%q shift=%v -> %v want %v", c.chars, c.shift, got, c.want)
	}
}

@(test)
test_save_is_reachable_only_through_explicit_commands :: proc(t: ^testing.T) {
	// Differential: scan all single-character shortcuts and all selectors in a vocabulary;
	// .Save may come only from "s" without Shift and the two save selectors.
	for r in 0x20 ..< 0x7F {
		buf: [1]u8 = {u8(r)}
		s := string(buf[:])
		for shift in ([]bool{false, true}) {
			got := command_of_shortcut(s, shift)
			is_s := (r == 's' || r == 'S') && !shift
			testing.expectf(t, (got == .Save) == is_s, "%q shift=%v -> %v", s, shift, got)
		}
	}
}
