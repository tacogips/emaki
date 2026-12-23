#+test
package code_editor_consumer

import "core:testing"
import ci "../../odin/code_input"
import ce "../../odin/code_editor"
import ed "../../odin/editor"
import "../../odin/workspace_host/code_ime"
import ime "../../vendor/gekko/ime"

CMD :: ci.Key_Mods{cmd = true}
FORMAT_CHORD :: ci.Key_Mods{cmd = true, shift = true}

@(private)
open :: proc(t: ^testing.T, editor: ^ce.Editor, text: string, cfg: ce.Config) -> bool {
	return testing.expect_value(t, ce.init(editor, text, cfg), ed.Error.None)
}

@(test)
public_keymap_and_printable_deferral :: proc(t: ^testing.T) {
	editor: ce.Editor
	if !open(t, &editor, "alpha\nbeta", ce.config_default()) {return}
	defer ce.destroy(&editor)
	board: Board
	rev := ed.engine_revision(&editor.engine)
	printable := ce.handle_key(&editor, "a", {}, clipboard(&board))
	testing.expect(t, !printable.owned && !printable.handled)
	testing.expect_value(t, ed.engine_revision(&editor.engine), rev)
	// The committed text arrives once.
	_ = ce.handle_text(&editor, "a")
	testing.expect_value(t, ed.engine_text(&editor.engine), "aalpha\nbeta")
	_ = ce.handle_key(&editor, "k", {ctrl = true}, clipboard(&board))
	testing.expect_value(t, ed.engine_text(&editor.engine), "a\nbeta")
	_ = ce.handle_key(&editor, "z", CMD, clipboard(&board))
	testing.expect_value(t, ed.engine_text(&editor.engine), "aalpha\nbeta")
	_ = ce.handle_key(&editor, "a", CMD, clipboard(&board))
	_ = ce.handle_key(&editor, "c", CMD, clipboard(&board))
	_ = ce.handle_key(&editor, "delete", {}, clipboard(&board))
	testing.expect_value(t, ed.engine_text(&editor.engine), "")
	_ = ce.handle_key(&editor, "v", CMD, clipboard(&board))
	testing.expect_value(t, ed.engine_text(&editor.engine), "aalpha\nbeta")
	ed.engine_set_read_only(&editor.engine, true)
	rev = ed.engine_revision(&editor.engine)
	for key in ([]string{"x", "v", "z"}) {_ = ce.handle_key(&editor, key, CMD, clipboard(&board))}
	_ = ce.handle_key(&editor, "backspace", {}, clipboard(&board))
	_ = ce.handle_text(&editor, "q")
	testing.expect_value(t, ed.engine_revision(&editor.engine), rev)
}

@(test)
public_ime_composition_and_ranges :: proc(t: ^testing.T) {
	editor: ce.Editor
	if !open(t, &editor, "a😀b", ce.config_default()) {return}
	defer ce.destroy(&editor)
	if !testing.expect_value(t, ce.attach_ime(&editor, {}), ime.Error.None) {return}
	code_ime.publish(&editor.ime)
	mark := code_ime.mark(&editor.ime, code_ime.capture(&editor.ime), "かな", ime.MISSING, ime.MISSING)
	testing.expect_value(t, mark, code_ime.Refusal.None)
	testing.expect_value(t, ed.engine_text(ce.visible_engine(&editor)), "かなa😀b")
	testing.expect_value(t, ed.engine_text(&editor.engine), "a😀b")
	held := ce.handle_key(&editor, "backspace", {}, {})
	testing.expect(t, !held.handled)
	done := code_ime.insert(&editor.ime, code_ime.capture(&editor.ime), "仮名", ime.MISSING)
	testing.expect_value(t, done, code_ime.Refusal.None)
	testing.expect_value(t, ed.engine_text(&editor.engine), "仮名a😀b")
	_ = ce.handle_key(&editor, "z", CMD, {})
	testing.expect_value(t, ed.engine_text(&editor.engine), "a😀b")
	text, actual := ci.text_for_range(&editor.engine, {1, 3})
	testing.expect(t, text == "😀" && actual == ci.Utf16_Range{1, 3})
}

@(test)
public_format_valid_and_malformed :: proc(t: ^testing.T) {
	editor: ce.Editor
	if !open(t, &editor, "[1]", {language = .Json}) {return}
	defer ce.destroy(&editor)
	out := ce.handle_key(&editor, "f", FORMAT_CHORD, {})
	testing.expect(t, out.changed)
	testing.expect_value(t, ed.engine_text(&editor.engine), "[\n  1\n]\n")
	_ = ce.handle_key(&editor, "z", CMD, {})
	testing.expect_value(t, ed.engine_text(&editor.engine), "[1]")
	ed.engine_set_selection(&editor.engine, {3, 3})
	_ = ce.handle_text(&editor, "]")
	out = ce.handle_key(&editor, "f", FORMAT_CHORD, {})
	testing.expect(t, !out.changed && out.diagnostic_changed)
	testing.expect_value(t, ed.engine_text(&editor.engine), "[1]]")
	testing.expect(t, ce.diagnostic_text(ce.refs(&editor)) != "")
}

@(test)
public_vim_single_undo_and_format_command :: proc(t: ^testing.T) {
	editor: ce.Editor
	if !open(t, &editor, "[1,\n2]", {language = .Json, vim = true}) {return}
	defer ce.destroy(&editor)
	_ = ce.handle_text(&editor, "d")
	_ = ce.handle_text(&editor, "d")
	testing.expect_value(t, ed.engine_text(&editor.engine), "2]")
	_ = ce.handle_text(&editor, "u")
	testing.expect_value(t, ed.engine_text(&editor.engine), "[1,\n2]")
	command := ":format"
	for i in 0 ..< len(command) {_ = ce.handle_text(&editor, command[i:i+1])}
	_ = ce.handle_key(&editor, "enter", {}, {})
	testing.expect_value(t, ed.engine_text(&editor.engine), "[\n  1,\n  2\n]\n")
}

@(test)
public_hop_overlay_lifecycle :: proc(t: ^testing.T) {
	editor: ce.Editor
	if !open(t, &editor, "ab cd ef", ce.config_default()) {return}
	defer ce.destroy(&editor)
	_ = ce.handle_key(&editor, "j", CMD, {})
	frame, ok := paint_overlay(&editor, true)
	testing.expect(t, ok && frame.fills == 2 && frame.texts == 2)
	testing.expect_value(t, string(frame.labels[:frame.label_len]), "sa")
	_ = ce.handle_text(&editor, "s")
	testing.expect_value(t, ed.engine_selection(&editor.engine).head, 6)
	frame, ok = paint_overlay(&editor, true)
	testing.expect(t, ok && frame.fills == 0)
	for ending in 0 ..< 3 {
		ed.engine_set_selection(&editor.engine, {0, 0})
		_ = ce.handle_key(&editor, "j", CMD, {})
		focused := true
		switch ending {
		case 0: _ = ce.handle_key(&editor, "escape", {}, {})
		case 1: focused = false
		case 2:
			_, err := ed.engine_insert_text(&editor.engine, "x")
			testing.expect_value(t, err, ed.Error.None)
		}
		frame, ok = paint_overlay(&editor, focused)
		testing.expectf(t, ok && frame.fills == 0, "ending %d kept %d badges", ending, frame.fills)
	}
}
