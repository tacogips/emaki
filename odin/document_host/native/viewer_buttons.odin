#+build darwin
package document_host_native

import win "../../../vendor/gekko/window"

@(private)
viewer_button :: proc(w: ^win.Window, user: rawptr, e: win.Button_Event) {
	// lifetime: the window borrows the Viewer for synchronous hooks.
	a := (^Viewer)(user)
	if !a.attached || a.closed || a.failed || a.unattended {return}
	viewer_work(a, true)
	defer viewer_work(a, false)
	p := e.pointer
	phase: Block_Pan
	if e.button != .Middle {
		if p.kind != .Down {return}
		phase = .Cancel
	} else {
		#partial switch p.kind {
		case .Down:
			if a.capture != .None || (!a.plain && chrome_at(a.chrome, p.x, p.y) != .Document) {return}
			phase = .Begin
		case .Drag: phase = .Move
		case .Up: phase = .End
		case: return
		}
	}
	if surface_pan(&a.act.s, phase, p.x, p.y) {win.request_display(w)}
}

@(private)
viewer_pinch :: proc(w: ^win.Window, user: rawptr, e: win.Pinch) {
	// lifetime: the window borrows the Viewer for synchronous hooks.
	a := (^Viewer)(user)
	if !a.attached || a.closed || a.failed || a.unattended || a.capture != .None {return}
	if e.phase == .Cancelled || e.phase == .Ended || (!a.plain && chrome_at(a.chrome, e.x, e.y) != .Document) {return}
	viewer_work(a, true)
	defer viewer_work(a, false)
	if surface_pinch(&a.act.s, e.x, e.y, e.change) {win.request_display(w)}
}
