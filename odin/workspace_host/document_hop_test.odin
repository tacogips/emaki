#+build darwin
#+test
package emaki_workspace_host

import "core:testing"
import dh "../document_host"
import sw "../strip_window"

// "select this document text": the words start at bytes 0, 7, 12 and 21. With the caret
// at 0 the targets are 7, 12 and 21, nearest first, labelled a, s and d.

hop_selection :: proc(b: ^Pane_Box) -> u64 {
	selection, err := dh.selection16(&b.doc_host)
	return selection.location if err == .None else max(u64)
}

reset_caret :: proc(b: ^Pane_Box) {
	_ = dh.set_selection16(&b.doc_host, {location = 0, length = 0}, false)
}

@(test)
document_hop_from_cmd_j :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !pointer_fixture(t, &ws, &app, .Document) {return}
	h, b := &app.host, ws.boxes[0]
	focused := h.fchild
	reset_caret(b)
	testing.expect(t, sw.host_key(h, HOP_KEY_IN, 1))
	testing.expect_value(t, document_hop_count(b), 3)
	testing.expect(t, sw.host_key(h, {text = "a"}, 2))
	testing.expect_value(t, hop_selection(b), 7)
	testing.expect_value(t, document_hop_count(b), 0)
	reset_caret(b)
	testing.expect(t, sw.host_key(h, HOP_KEY_IN, 3))
	testing.expect(t, sw.host_key(h, {text = "s"}, 4))
	testing.expect_value(t, hop_selection(b), 12)
	// The layout shortcut names the chord, whatever the key position.
	reset_caret(b)
	testing.expect(t, sw.host_key(h, {code = 8, shortcut = 'j', mods = {.Command}}, 5))
	testing.expect_value(t, document_hop_count(b), 3)
	testing.expect(t, sw.host_key(h, {code = 53}, 6))
	testing.expect_value(t, document_hop_count(b), 0)
	testing.expect_value(t, h.fchild, focused)
	testing.expect(t, !ws.failed)
}

@(test)
document_hop_ends_on_blur_and_hide :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !pointer_fixture(t, &ws, &app, .Document, second = true, second_kind = .Draw) {return}
	h, b := &app.host, ws.boxes[0]
	reset_caret(b)
	testing.expect(t, sw.host_key(h, HOP_KEY_IN, 1))
	testing.expect_value(t, document_hop_count(b), 3)
	testing.expect_value(t, focus(&ws, ws.dec_keys[1], 2), Error.None)
	testing.expect_value(t, document_hop_count(b), 0)
	testing.expect_value(t, hop_selection(b), 0)
	testing.expect_value(t, focus(&ws, ws.dec_keys[0], 3), Error.None)
	testing.expect(t, sw.host_key(h, HOP_KEY_IN, 4))
	testing.expect_value(t, document_hop_count(b), 3)
	pane_visibility(b.host_id, b, .Offscreen)
	testing.expect_value(t, document_hop_count(b), 0)
	testing.expect_value(t, hop_selection(b), 0)
	testing.expect(t, !ws.failed)
}
