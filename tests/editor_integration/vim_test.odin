#+test
package editor_integration

import "core:testing"
import ed "../../odin/editor"
import hm "../../odin/heightmap"

modal_key :: proc(t: ^testing.T, e: ^ed.Engine, key: string, ctrl := false) {
	consumed, _, has_ex, err := ed.engine_handle_vim_key(e, key, ctrl)
	testing.expect_value(t, err, ed.Error.None)
	testing.expectf(t, consumed && !has_ex, "expected handled key %q", key)
}

// Exercise the same history from both host entry points. The initial case
// follows editor_engine_edit_undo_redo_and_vim in the Rust baseline.
@(test)
vim_and_host_share_document_and_history :: proc(t: ^testing.T) {
	e: ed.Engine
	cfg := ed.config_default()
	cfg.vim_enabled = true
	source :: "fn main() {\n    println!(\"hi\");\n}\n"
	if !testing.expect(t, ed.engine_init(&e, source, cfg) == .None) {return}
	defer ed.engine_destroy(&e)
	testing.expect(t, !ed.engine_is_dirty(&e) && !ed.engine_allows_text_input(&e))
	testing.expect(t, ed.engine_cursor_shape(&e) == .Block)
	modal_key(t, &e, "i")
	testing.expect(t, ed.engine_cursor_shape(&e) == .Bar && ed.engine_allows_text_input(&e))
	prefix :: "// かな🙂\n"
	inserted, err := ed.engine_insert_text(&e, prefix)
	testing.expect(t, inserted && err == .None)
	testing.expect_value(t, hm.line_count(ed.engine_heightmap(&e)), uint(5))
	modal_key(t, &e, "escape")
	modal_key(t, &e, "u")
	testing.expect_value(t, ed.engine_text(&e), source)
	testing.expect(t, !ed.engine_is_dirty(&e))
	testing.expect_value(t, hm.line_count(ed.engine_heightmap(&e)), uint(4))
	modal_key(t, &e, "r", true)
	testing.expect_value(t, ed.engine_text(&e), prefix + source)
	testing.expect_value(t, hm.line_count(ed.engine_heightmap(&e)), uint(5))
	modal_key(t, &e, "g")
	modal_key(t, &e, "g")
	modal_key(t, &e, "d")
	modal_key(t, &e, "d")
	testing.expect_value(t, ed.engine_text(&e), source)
	testing.expect(t, !ed.engine_is_dirty(&e))
	undone, ue := ed.engine_undo(&e)
	testing.expect(t, undone && ue == .None)
	testing.expect_value(t, ed.engine_text(&e), prefix + source)
	testing.expect(t, ed.engine_is_dirty(&e))
}

@(test)
vim_boundary_resets_pending_input :: proc(t: ^testing.T) {
	e: ed.Engine
	if !testing.expect(t, ed.engine_init(&e, "甲乙", ed.config_default()) == .None) {return}
	defer ed.engine_destroy(&e)
	testing.expect(t, ed.engine_set_vim_enabled(&e, true) == .None)
	modal_key(t, &e, "d")
	ed.engine_on_blur(&e)
	snap, enabled := ed.engine_vim_snapshot(&e)
	testing.expect(t, enabled && snap.mode == .Normal && snap.pending == "")
	modal_key(t, &e, "i")
	testing.expect(t, ed.engine_set_doc(&e, "新しい文書") == .None)
	testing.expect(t, !ed.engine_allows_text_input(&e))
	ed.engine_set_read_only(&e, true)
	modal_key(t, &e, "x")
	testing.expect_value(t, ed.engine_text(&e), "新しい文書")
	testing.expect(t, !ed.engine_is_dirty(&e))
}
