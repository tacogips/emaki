#+build darwin
package main

import "core:fmt"
import ctl "emaki:strip_controller"
import host "emaki:workspace_host"
import ed "emaki:editor"
import win "../../../vendor/gekko/window"

Column_Probe :: struct {
	code,doc: ^host.Pane_Box,
	width,cycled,upper,lower: f64,
}

// tick waits for presentation and controller settling between actions.
// Use actual sampled pane bounds, not a second application of strip commands.
column_step :: proc(ws: ^host.Workspace, s: ^Smoke) -> (done,ok: bool) {
	p := &s.columns
	if p.code != ws.boxes[0] || p.doc != ws.boxes[1] {return false,false}
	text := ed.engine_text(&p.code.eng)
	if len(text) == 0 || text[0] != 'x' || text[1:] != ws.specs[0].code_text {return false,false}
	code,doc := p.code.placement,p.doc.placement
	h := &ws.app.host
	active := p.code
	if s.action == 10 || s.action == 13 {active = p.doc}
	if !active.focused || h.fchild != active.host_id || !active.placement.visible || h.child_cap.active {return false,false}
	snap,valid := ctl.snapshot(&h.ctl)
	if !valid {return false,false}
	if (snap.mode.kind == .Overview) != (s.action >= 17 && s.action <= 20) {return false,false}
	w := ws.app.win
	switch s.action {
	case 2: return false,send_equivalent(ws,15,"r")
	case 3:
		p.cycled = code.bounds.width
		return false,p.cycled > p.width && send_equivalent(ws,3,"f")
	case 4: return false,code.bounds.width > p.cycled && send_equivalent(ws,3,"f")
	case 5: return false,code.bounds.width == p.cycled && send_equivalent(ws,15,"r")
	case 6: return false,code.bounds.width > p.cycled && send_equivalent(ws,15,"r")
	case 7: return false,code.bounds.width < p.width && send_equivalent(ws,15,"r")
	case 8: return false,code.bounds.width == p.width && send_equivalent(ws,37,"L",true)
	case 9: return false,code.column == 1 && doc.column == 0 && send_equivalent(ws,4,"h")
	case 10: return false,send_equivalent(ws,43,",")
	case 11:
		if code.column != doc.column || code.index != 1 || doc.index != 0 {return false,false}
		p.upper,p.lower = doc.bounds.height,code.bounds.height
		x,y := doc.clip.x+doc.clip.width/2,doc.bounds.y+p.upper+1
		return false,win.send_synthetic_mouse(w,.Down,x,y) && !h.child_cap.active &&
		       win.send_synthetic_mouse(w,.Drag,x,y+36) && win.send_synthetic_mouse(w,.Up,x,y+36)
	case 12:
		return false,doc.bounds.height > p.upper+20 && code.bounds.height < p.lower-20 &&
		       send_equivalent(ws,40,"k")
	case 13: return false,send_equivalent(ws,38,"j")
	case 14: return false,send_equivalent(ws,47,".")
	case 15: return false,code.column == 1 && doc.column == 0 && code.index == 0 && send_equivalent(ws,4,"H",true)
	case 16:
		if code.column != 0 || doc.column != 1 || code.bounds.width != p.width {return false,false}
		return false,send_equivalent(ws,31,"o")
	case 17:
		// A drag across the left edge must not wrap to the final column.
		x := code.bounds.x+code.bounds.width/2
		return false,win.send_synthetic_mouse(w,.Down,x,12) &&
		       win.send_synthetic_mouse(w,.Drag,x-code.bounds.width,12) &&
		       win.send_synthetic_mouse(w,.Up,x-code.bounds.width,12)
	case 18:
		if code.column != 0 || doc.column != 1 {return false,false}
		x := code.bounds.x+10
		// Lose focus before the swap threshold. Late motion must not
		// resume the abandoned header gesture on reactivation.
		return false,win.send_synthetic_mouse(w,.Down,x,12) &&
		       win.window_deliver_focus(w,false) && !h.active && win.window_deliver_focus(w,true) &&
		       win.send_synthetic_mouse(w,.Drag,x+doc.bounds.width,12) &&
		       win.send_synthetic_mouse(w,.Up,x+doc.bounds.width,12)
	case 19:
		if code.column != 0 || doc.column != 1 {return false,false}
		x := code.bounds.x+10
		return false,win.send_synthetic_mouse(w,.Down,x,12) &&
		       win.send_synthetic_mouse(w,.Drag,x+doc.bounds.width,12) &&
		       win.send_synthetic_mouse(w,.Up,x+doc.bounds.width,12)
	case 20:
		return false,code.column == 1 && doc.column == 0 && send_equivalent(ws,31,"o")
	case 21:
		return false,code.column == 1 && doc.column == 0 && send_equivalent(ws,4,"H",true)
	case 22:
		if code.column != 0 || doc.column != 1 || code.bounds.width != p.width {return false,false}
		fmt.eprintln("workspace columns preserved edit through cycle, maximize, swap, stack, resize and expel")
		fmt.eprintln("workspace overview rejected edge and interrupted drags, then reordered once")
		return true,true
	}
	return false,false
}
