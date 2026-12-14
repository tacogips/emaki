package main

// Isolates the fatal ownership preconditions of odin/document so they can be
// checked in a separate process (see check.py step "guards"). Each case must
// terminate abnormally with its message on stderr; the guards use `ensure`, so
// they stay active under -disable-assert.

import "core:os"
import document "../"

main :: proc() {
	d, d2: document.Document
	e, e2: document.History_Entry
	h, h2: document.History
	sel := document.selection_cursor(0)
	switch os.args[1] {
	case "doc_reinit":
		_ = document.document_init(&d, "a")
		_ = document.document_init(&d, "b")
	case "doc_self_clone":
		_ = document.document_init(&d, "a")
		_ = document.document_clone(&d, &d)
	case "doc_clone_occupied":
		_ = document.document_init(&d, "a")
		_ = document.document_init(&d2, "b")
		_ = document.document_clone(&d2, &d)
	case "entry_reinit":
		_ = document.entry_init(&e, "a", "b", sel, sel)
		_ = document.entry_init(&e, "c", "d", sel, sel)
	case "entry_reinit_bytes":
		_ = document.entry_init_with_bytes(&e, "a", "b", sel, sel, 0)
		_ = document.entry_init_with_bytes(&e, "a", "b", sel, sel, 0)
	case "entry_self_clone":
		_ = document.entry_init(&e, "a", "b", sel, sel)
		_ = document.entry_clone(&e, &e)
	case "entry_clone_occupied":
		_ = document.entry_init(&e, "a", "b", sel, sel)
		_ = document.entry_init(&e2, "c", "d", sel, sel)
		_ = document.entry_clone(&e2, &e)
	case "history_undo_occupied", "history_redo_occupied":
		document.history_init(&h)
		_ = document.entry_init(&e, "a", "b", sel, sel)
		_ = document.history_push(&h, &e)
		_ = document.entry_init(&e2, "c", "d", sel, sel)
		if os.args[1] == "history_redo_occupied" {
			moved: document.History_Entry
			_, _ = document.history_undo(&h, &moved)
			document.entry_destroy(&moved)
			_, _ = document.history_redo(&h, &e2)
		} else {
			_, _ = document.history_undo(&h, &e2)
		}
	case "history_reinit":
		document.history_init(&h)
		document.history_init(&h)
	case "history_self_clone":
		document.history_init(&h)
		_ = document.history_clone(&h, &h)
	case "history_clone_occupied":
		document.history_init(&h)
		document.history_init(&h2)
		_ = document.history_clone(&h2, &h)
	}
}
