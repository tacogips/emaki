#+build darwin
package rich_editor

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import rp "../rich_paint"
import gm "../../vendor/gekko/gpu"
import gtext "../../vendor/gekko/text"
import window "../../vendor/gekko/window"

// All procedures or none. Chrome borrows user for the window run.
// Calls run on the main thread outside the panel's guarded operations.
Window_Movies :: struct {
	user:    rawptr,
	gate:    proc(user: rawptr, p: ^Panel, r: ^gm.Renderer, tp: ^gtext.Painter) -> bool, // true: defer draw
	append:  proc(user: rawptr, r: ^gm.Renderer, cmd: ^gm.Command, target: ^gm.Target) -> bool, // true: discard
	retired: proc(user: rawptr, submitted, success: bool), // once per append call
}

@(private)
movies_valid :: proc(m: Window_Movies) -> bool {
	return m == {} || (m.gate != nil && m.append != nil && m.retired != nil)
}

@(private)
movies_defer :: proc(h: ^Host, r: ^gm.Renderer) -> bool {
	m := h.chrome.movies
	return m.gate != nil && m.gate(m.user, h.panel, r, &h.tp)
}

@(private)
movies_abandon :: proc(h: ^Host, f: window.Frame, idx: int, frame: rp.Frame_Handle, block: ^NS.Block) -> bool {
	m := h.chrome.movies
	if m.append == nil || !m.append(m.user, f.renderer, f.command_buffer, gm.color_target(f.pass)) {return false}
	abort_slot(h, frame)
	if h.chrome.retired != nil {h.chrome.retired(h.chrome.user)}
	movies_retired(m, false, false)
	block->release()
	frames_cancel(&h.frames, idx)
	h.frames.deferred = true
	return true
}

@(private)
movies_retired :: proc(m: Window_Movies, submitted, success: bool) {
	if m.retired != nil {m.retired(m.user, submitted, success)}
}

@(private)
movies_retire_slot :: proc(m: Window_Movies, slot: ^Host_Slot) {
	if !slot.chrome || m.retired == nil {return}
	state := intrinsics.atomic_load_explicit(&slot.state, .Acquire)
	movies_retired(m, state == SLOT_OK || state == SLOT_ERR, state == SLOT_OK)
}
