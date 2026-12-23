#+build darwin
package main

// Bytes the control must not lose. A leading U+FEFF stays out of the control and survives
// every edit. CRLF line endings pass through unchanged. check.py seeds bom.txt.

import editor "emaki:editor"
import fe "emaki:file_editor"
import fw "emaki:file_window"

// The control hides the mark while the engine and the disk keep it.
keeps :: proc(w: ^fw.File_Window, control, document, title: string, loc := #caller_location) {
	expect(fw.window_text(w) == control, "control text without the mark", loc)
	expect(live_bytes(w) == document, "engine text with the mark", loc)
	expect(fw.window_title(w) == title, "native title", loc)
}

signature_bytes :: proc(root: string) {
	path := join(root, "bom.txt")
	argv := []string{"file-window", "bom.txt"}
	s := &harness.script
	w := &harness.window
	expect(open_window(root, argv) == .None, "open a file with a byte order mark")
	if w.phase != .Live {
		return
	}
	expect(!w.unfaithful, "the control holds the text exactly")
	keeps(w, "bom\r\n", "\uFEFFbom\r\n", "bom.txt — emaki")

	// Opening places the cursor at the start, which is after the hidden mark.
	fw.window_insert(w, "x")
	keeps(w, "xbom\r\n", "\uFEFFxbom\r\n", "bom.txt • — emaki")
	cursor := editor.engine_selection(fe.session_engine(&w.session))
	expect(cursor.anchor == len("\uFEFFx") && cursor.head == cursor.anchor, "engine cursor after the mark")
	invoke(w, .Save)
	expect(disk(path) == "\uFEFFxbom\r\n", "mark and line ending saved")

	// Replacing everything visible cannot remove the mark.
	fw.window_select_all(w)
	fw.window_insert(w, JAPANESE)
	keeps(w, JAPANESE, "\uFEFF" + JAPANESE, "bom.txt • — emaki")
	invoke(w, .Save)
	expect(disk(path) == "\uFEFF" + JAPANESE, "mark kept after replacing all")
	keeps(w, JAPANESE, "\uFEFF" + JAPANESE, "bom.txt — emaki")

	invoke(w, .Close)
	expect(prompts(s) == "", "bound saves and a clean close do not ask")
	finish(w, root)
}
