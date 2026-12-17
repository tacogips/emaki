#+build darwin
#+test
package rich_editor

import "core:testing"
import rc "../rich_commands"

@(test)
visual_damage_preserves_layout :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "video sibling") {return}
	defer fixture_destroy(t, &f)
	before := f.p.generation
	layout_before := f.p.layout_gen
	visual_damage(&f.p)
	testing.expect(t, f.p.generation == before + 1 && f.p.dirty)
	testing.expect(t, f.p.layout_gen == layout_before && is_current(&f.p))
	testing.expect_value(t, frame_finished(&f.p, before, true), .Stale)
	testing.expect(t, f.p.dirty && is_current(&f.p))
	testing.expect_value(t, frame_finished(&f.p, f.p.generation, false), .None)
	testing.expect(t, f.p.dirty && is_current(&f.p))
	testing.expect_value(t, frame_finished(&f.p, f.p.generation, true), .None)
	testing.expect(t, !f.p.dirty && is_current(&f.p))
	bump(&f.p)
	testing.expect(t, f.p.layout_gen == layout_before + 1 && !is_current(&f.p))
}

@(test)
document_load_is_transactional :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "old") {return}
	defer fixture_destroy(t, &f)
	f.p.scroll_y = 17
	f.p.reveal = true
	f.p.dragging = true
	f.p.has_pref = true
	before := f.p.generation
	testing.expect_value(t, load_document(&f.p, "invalid"), .Command)
	testing.expect(t, rc.text(&f.p.cmds) == "old" && f.p.generation == before)
	testing.expect(t, f.p.scroll_y == 17 && f.p.reveal && f.p.dragging && f.p.has_pref)
	doc := `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"new","spans":[],"blocks":[],"elements":[],"canvases":[]}`
	testing.expect_value(t, load_document(&f.p, doc), .None)
	testing.expect(t, rc.text(&f.p.cmds) == "new" && f.p.generation == before + 1)
	testing.expect(t, f.p.scroll_y == 0 && !f.p.reveal && !f.p.dragging && !f.p.has_pref && !is_current(&f.p))
	testing.expect_value(t, load_document(&f.p, doc), .None)
	testing.expect(t, f.p.generation == before + 2)
	f.p.adapters = 1
	testing.expect_value(t, load_document(&f.p, doc), .Busy)
	f.p.adapters = 0
}
