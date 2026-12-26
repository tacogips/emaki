#+build darwin
package emaki_diagram_window

// The one step after the command bridge published on the window's session. The window menu
// and the window command driver share it; admission and reporting stay theirs.

import dg "../diagram"
import edit "../diagram_edit"
import input "../diagram_input"

// The first step of a reconciliation that failed. The publication stands either way.
Publication_Fault :: enum u8 {
	None,
	Sync_Failed,
	Cancel_Failed,
}

Publication :: struct {
	gen:            u64, // generation after the command
	gen_changed:    bool,
	camera_changed: bool,
	fault:          Publication_Fault,
}

// Brings the controller, pointer bookkeeping, camera and lifecycle in line with what the
// bridge published: `before` was probed ahead of the command and `staged` is the camera it
// left. Call it once per successful command, under host_enter; a fault is the caller's to
// latch and report.
host_publish :: proc(h: ^Host, before: Probe, staged: dg.Diagram_Camera) -> (p: Publication) {
	p.gen = edit.snapshot(&h.sess).generation
	p.gen_changed = p.gen != before.gen
	p.camera_changed = staged != before.cam
	if p.gen_changed {
		// Discards stale drags and drafts and intersects the selection in order.
		if st := input.controller_sync(&h.ctrl); st != .Ok {
			p.fault = .Sync_Failed
		}
		clear_pointer_state(h)
	}
	if p.camera_changed {
		if h.ctrl.drag.kind != .None || h.ctrl.draft.active {
			cancelled: input.Outcome
			st := input.handle_event(&h.ctrl, input.Key_Event{cmd = .Escape}, &cancelled, h.allocator)
			input.outcome_destroy(&cancelled)
			if st != .Ok && p.fault == .None {
				p.fault = .Cancel_Failed
			}
		}
		clear_pointer_state(h)
		// Installed even after an unexpected cancellation fault.
		input.controller_set_camera(&h.ctrl, staged)
	}
	host_after(h, before)
	return
}

// The old native drag and release must not commit after a publication or camera change.
@(private = "file")
clear_pointer_state :: proc(h: ^Host) {
	h.capture = false
	h.token = 0
	h.swallow = false
}
