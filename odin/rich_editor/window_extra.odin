#+build darwin
package rich_editor

import window "../../vendor/gekko/window"

host_button :: proc(w: ^window.Window, user: rawptr, e: window.Button_Event) {
	// lifetime: the window borrows its Host for this callback.
	h := (^Host)(user)
	if h.failed || h.bridge.in_delivery || h.session != nil {return}
	p := e.pointer
	ev := Event{x = p.x, y = p.y}
	if e.button != .Middle {
		if p.kind != .Down {return}
		ev.kind = .Middle_Cancel
	} else {
		#partial switch p.kind {
		case .Down: ev.kind = .Middle_Down
		case .Drag: ev.kind = .Middle_Drag
		case .Up: ev.kind = .Middle_Up
		case: return
		}
	}
	resample(h)
	settle(h, dispatch(h.panel, ev))
}

host_pinch :: proc(w: ^window.Window, user: rawptr, e: window.Pinch) {
	// lifetime: the window borrows its Host for this callback.
	h := (^Host)(user)
	if h.failed || h.bridge.in_delivery || h.session != nil || e.phase == .Cancelled || e.phase == .Ended {return}
	resample(h)
	settle(h, dispatch(h.panel, {kind = .Pinch, x = e.x, y = e.y, change = e.change}))
}
