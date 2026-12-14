package editor_integration

import "core:testing"
import ed "../../odin/editor"
import hm "../../odin/heightmap"

@(test)
multiline_utf8_history :: proc(t: ^testing.T) {
	e: ed.Engine
	if !testing.expect(t, ed.engine_init(&e, "末尾", ed.config_default()) == .None) {return}
	defer ed.engine_destroy(&e)
	prefix :: "かな😀\n"
	ok, err := ed.engine_insert_text(&e, prefix)
	testing.expect(t, ok && err == .None)
	testing.expect_value(t, ed.engine_text(&e), prefix + "末尾")
	testing.expect_value(t, ed.engine_selection(&e).head, uint(len(prefix)))
	testing.expect_value(t, hm.line_count(ed.engine_heightmap(&e)), uint(2))
	testing.expect(t, ed.engine_is_dirty(&e))
	ok, err = ed.engine_undo(&e)
	testing.expect(t, ok && err == .None)
	testing.expect_value(t, ed.engine_text(&e), "末尾")
	testing.expect_value(t, ed.engine_selection(&e).head, uint(0))
	testing.expect_value(t, hm.line_count(ed.engine_heightmap(&e)), uint(1))
	testing.expect(t, !ed.engine_is_dirty(&e))
	ok, err = ed.engine_redo(&e)
	testing.expect(t, ok && err == .None)
	testing.expect_value(t, ed.engine_text(&e), prefix + "末尾")
	testing.expect_value(t, ed.engine_selection(&e).head, uint(len(prefix)))
	testing.expect_value(t, hm.line_count(ed.engine_heightmap(&e)), uint(2))
	testing.expect_value(t, ed.engine_revision(&e), u64(3))
}
