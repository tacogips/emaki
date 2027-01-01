#+build darwin
package emaki_workspace_host

import "base:runtime"
import NS "core:sys/darwin/Foundation"
import win "../../vendor/gekko/window"
import sw "../strip_window"
import dec "./decision"

pointer_selector :: proc "c" (self: rawptr, sel: NS.SEL, event: rawptr) {
	context = runtime.default_context()
	if event == nil {return}
	w := client_scope(self)
	if w == nil {return}
	context = w.ctx
	defer win.dispatch_end(w)
	app := (^sw.App)(w.user)
	ws := (^Workspace)(app.cfg.user)
	if ws == nil || ws.app != app || app.win != w || rawptr(app.native.view) != self || ws.closed || ws.failed {return}
	synthetic := win.synthetic_event(w) == event
	if app.cfg.smoke && !synthetic {return}
	NS.scoped_autoreleasepool()
	now := sw.now_ms(app)
	defer {
		drain_pointer(ws,now)
		service_space(ws)
		service_ensure(ws)
	}
	input := win.responder_input(w,app.native.view,sel,event)
	mask := input.pressed
	switch input.kind {
	case .Ignored: return
	case .Unsupported_Button:
		if mask & 4 == 0 || mask & ~u64(4) != 0 {middle_stop(ws)}
		if mask & 1 == 0 && app.host.child_cap.active {queue_terminal(ws,{},-1,true)}
		return
	case .Invalid_Point:
		middle_stop(ws)
		queue_terminal(ws,{},-1,true)
		return
	case .Magnify:
		if ws.st.stopped || !ws.st.active || dec.blocked(&ws.st) || ws.pointer.driving || ws.pointer.draining || app.host.busy {return}
		x, y, valid := win.event_point(app.native.view, auto_cast event)
		if !valid {x = f64(1e300); y = f64(1e300)}
		pinch_route(ws, {x, y}, input.began, input.magnification, now)
		return
	case .Pointer:
	}
	raw,e := input.button,input.pointer
	phase := sw.Pointer_Phase.Move
	hover := e.kind == .Move
	switch e.kind {
	case .Down: phase = .Down
	case .Up: phase = .Up
	case .Move,.Drag:
	case .Enter,.Leave: return
	}
	if !finite64(e.x) || !finite64(e.y) {
		middle_stop(ws)
		queue_terminal(ws,{},-1,true)
		return
	}
	if phase == .Down && raw == 0 && !settle_mark(ws) {return}
	if middle_route(ws, raw, phase, {e.x,e.y}, mask) {return}
	p := sw.Pointer_In{phase=phase,pos={e.x,e.y},any_button=mask!=0,mods=sw.mods_of_window(e.modifiers)}
	if raw == 1 {p.button = .Right} else if raw == 2 {p.button = .Middle} else if raw > 2 {p.button = .Other}
	p.click_count = u32(clamp(e.click_count,0,int(max(u32))))
	lost := mask & 1 == 0 && !(phase == .Up && raw == 0)
	if phase == .Up {
		queue_terminal(ws,p,raw,lost)
		return
	}
	if hover && app.host.child_cap.active && !lost {return}
	if phase == .Down {
		if app.host.next_token == 0 || app.host.next_token == max(u64) {fail(ws,.Limit);return}
		p.token = app.host.next_token
		app.host.next_token += 1
	}
	_ = route_pointer(ws,p,now,raw,lost)
}
