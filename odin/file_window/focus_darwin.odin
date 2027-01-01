#+build darwin
package file_window

import focus "../modal_focus"

// The command has finished, including any modal panels and the text commit.
@(private)
restore_typing :: proc(w: ^File_Window) {
	if w.phase != .Live || w.busy || has_marked(w) {return}
	w.refocus = focus.restore(w.window, w.view) == .Waiting
}

@(private)
restore_typing_later :: proc(w: ^File_Window) {
	if w.refocus {restore_typing(w)}
}
