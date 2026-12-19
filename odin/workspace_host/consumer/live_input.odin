#+build darwin
package main

import "core:fmt"
import win "../../../vendor/gekko/window"
import host "emaki:workspace_host"
import ctl "emaki:strip_controller"
import ed "emaki:editor"
import dh "emaki:document_host"
import re "emaki:rich_editor"
import drawing "emaki:drawing"
import di "emaki:diagram_input"
import dg "emaki:diagram"

// Each action runs after completion of the previous frame. No responder
// outside this window receives synthetic mouse or keyboard input.
live_action :: proc(ws: ^host.Workspace, s: ^Smoke, now: u64) -> (done,ok: bool) {
	b := ws.boxes[s.index]
	h,w := &ws.app.host,ws.app.win
	if !b.focused || !b.placement.visible || h.fchild != b.host_id {return false,false}
	r := b.body_clip
	if r.w < 140 || r.h < 100 {return false,false}
	at := [2]f64{r.x+30,r.y+16}
	drag :: proc(ws: ^host.Workspace, at: [2]f64) -> bool {
		h,w := &ws.app.host,ws.app.win
		return win.send_synthetic_mouse(w,.Down,at.x,at.y) && h.child_cap.active &&
		       win.send_synthetic_mouse(w,.Drag,at.x+72,at.y+32) && h.child_cap.active &&
		       win.send_synthetic_mouse(w,.Up,at.x+91,at.y+52) && !h.child_cap.active
	}
	switch b.kind {
	case .Code:
		vim := ed.engine_vim_enabled(&b.eng)
		switch s.action {
		case 0:
			if vim {
				if !win.send_synthetic_key(w,.Down,34,"i") {return false,false}
				snap,enabled := ed.engine_vim_snapshot(&b.eng)
				if !enabled || snap.mode != .Insert {return false,false}
			}
			return false,win.send_synthetic_key(w,.Down,7,"x")
		case 1:
			if len(ed.engine_text(&b.eng)) != len(ws.specs[s.index].code_text)+1 {return false,false}
			if !vim {return true,true}
			if !win.send_synthetic_key(w,.Down,53,"\x1b") {return false,false}
			snap,enabled := ed.engine_vim_snapshot(&b.eng)
			return true,enabled && snap.mode == .Normal
		}
	case .Document:
		switch s.action {
		case 0: return false,drag(ws,at)
		case 1:
			sel,err := dh.selection16(&b.doc_host)
			if err != .None || sel.length == 0 {return false,false}
			top,valid := dh.scroll_top(&b.doc_host)
			s.scroll,s.selection = top,sel
			native,sent := win.send_synthetic_scroll(w,-64,0,&at)
			return false,valid && sent && native.precise
		case 2:
			top,valid := dh.scroll_top(&b.doc_host)
			if !valid || top <= s.scroll {return false,false}
			s.scroll = top
			return true,true
		}
	case .Rich:
		if s.action == 0 {return false,exercise_text_client(ws,b,now)}
		return true,!host.composing(ws) && re.state(&b.panel).content.text == ws.specs[s.index].rich_text
	case .Draw:
		switch s.action {
		case 0:
			x,y := b.body.x+36,b.body.y+92
			return false,win.send_synthetic_key(w,.Down,29,"0") && b.doc.tool == .Select &&
			       win.send_synthetic_mouse(w,.Down,x,y) && win.send_synthetic_mouse(w,.Up,x,y)
		case 1:
			if !b.doc.selected_id.present || b.doc.selected_id.value != drawing.shapes(&b.doc)[0].id {return false,false}
			return false,win.send_synthetic_key(w,.Down,18,"1") && b.doc.tool == .Pen && drag(ws,at)
		case 2:
			shapes := drawing.shapes(&b.doc)
			if len(shapes) != 4 || h.child_cap.active {return false,false}
			s.stroke = shapes[3].id
			return true,true
		}
	case .Diagram:
		snap,valid := ctl.snapshot(&h.ctl)
		if !valid || snap.mode.kind != .Normal || ctl.pan_phase(&h.ctl) != .Idle {return false,false}
		if s.action == 0 {s.strip_camera = snap.camera_x}
		if snap.camera_x != s.strip_camera {return false,false}
		c := &b.graph.ctrl
		cam := di.controller_camera(c)
		switch s.action {
		case 0:
			if !matches_fit(cam,b.body.w,b.body.h) {return false,false}
			s.fit = cam
			if !win.send_synthetic_key(w,.Down,49," ") || !c.space_held ||
			   !win.send_synthetic_mouse(w,.Down,at.x,at.y) || c.drag.kind != .Pan ||
			   b.pan_token == 0 || !h.child_cap.active {return false,false}
			return false,win.send_synthetic_mouse(w,.Drag,at.x+72,at.y+32) && h.child_cap.active
		case 1:
			z := dg.camera_zoom_f64(cam)
			if cam.zoom != s.fit.zoom || abs(f64(cam.pan_x-s.fit.pan_x)+7200/z)>1 ||
			   abs(f64(cam.pan_y-s.fit.pan_y)+3200/z)>1 {return false,false}
			if !win.send_synthetic_mouse(w,.Up,at.x+72,at.y+32) || h.child_cap.active || b.pan_token != 0 {return false,false}
			return false,probe_space_release(ws,b,at)
		case 2:
			if !win.send_synthetic_mouse(w,.Down,at.x,at.y) || c.drag.kind == .Pan ||
			   !win.send_synthetic_mouse(w,.Up,at.x,at.y) {return false,false}
			fmt.eprintln("workspace Diagram Space Up passed immediate, deferred, unmatched forwarding, nested duplicate mouse Up and fresh press")
			s.moved = cam
			native,sent := win.send_synthetic_scroll(w,24,0,&at)
			return false,sent && native.precise && native.dx == 0
		case 3:
			if cam.zoom == s.moved.zoom ||
			   dg.camera_screen_to_world(cam,{3000,1600}) != dg.camera_screen_to_world(s.moved,{3000,1600}) {return false,false}
			s.moved = cam
			chrome := [2]f64{at.x,b.chrome.y+10}
			_,sent := win.send_synthetic_scroll(w,24,0,&chrome)
			return false,sent && di.controller_camera(c) == cam && win.send_synthetic_key(w,.Down,3,"f")
		case 4:
			return true,cam != s.moved && matches_fit(cam,b.body.w,b.body.h)
		}
	}
	return false,false
}
