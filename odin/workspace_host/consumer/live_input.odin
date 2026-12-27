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
	if s.index == 0 && s.action >= 2 {return column_step(ws,s)}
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
	case .Reader, .Catalog, .Scans, .Stream: return false,false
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
			if !probe_clipboard(ws,s,b) {return false,false}
			// Verify the installed AppKit equivalent handler, including layout
			// decoding and the Shift modifier, without touching the pasteboard.
			if !send_equivalent(ws,0,"a") || !win.send_synthetic_key(w,.Down,18,"1   ") ||
			   ed.engine_text(&b.eng) != "1   " || !send_equivalent(ws,3,"F",true) {return false,false}
			want := "1\n" if ed.engine_language(&b.eng) == .Json else "1"
			if ed.engine_text(&b.eng) != want || !send_equivalent(ws,6,"z") ||
			   ed.engine_text(&b.eng) != "1   " {return false,false}
			if vim {
				if !win.send_synthetic_key(w,.Down,53,"\x1b") {return false,false}
				command := ":format"
				codes := [7]u16{41,3,31,15,46,0,17}
				for code,i in codes {
					if !win.send_synthetic_key(w,.Down,code,command[i:i+1]) {return false,false}
				}
				if ed.engine_text(&b.eng) != "1   " || !win.send_synthetic_key(w,.Down,36,"\r") ||
				   ed.engine_text(&b.eng) != want || !win.send_synthetic_key(w,.Down,32,"u") ||
				   ed.engine_text(&b.eng) != "1   " {return false,false}
			}
			if !send_equivalent(ws,6,"z") ||
			   len(ed.engine_text(&b.eng)) != len(ws.specs[s.index].code_text)+1 {return false,false}
			if vim {
				snap,enabled := ed.engine_vim_snapshot(&b.eng)
				if !enabled || snap.mode != .Normal {return false,false}
			}
			s.columns = {code=b,doc=ws.boxes[1],width=b.placement.bounds.width}
			return false,true
		}
	case .Document:
		switch s.action {
		case 0:
			if !probe_primary_recovery(ws,b,at) {return false,false}
			fmt.eprintln("workspace Document recovered repeated Down and lost primary with controller-only Up")
			return false,drag(ws,at)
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
		return true,!host.composing(ws) && re.state(&b.panel).content.text == ws.specs[s.index].rich_text && probe_clipboard(ws,s,b)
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
		if !navigation_begin(ws,s) {return false,false}
		defer navigation_end(ws,s)
		c := &b.graph.ctrl
		cam := di.controller_camera(c)
		switch s.action {
		case 0:
			if !matches_fit(cam,b.body.w,b.body.h) {return false,false}
			s.fit = cam
			if !win.send_synthetic_key(w,.Down,49," ") || !c.space_held ||
			   !win.send_synthetic_mouse(w,.Down,at.x,at.y) || c.drag.kind != .Pan ||
			   b.gesture.token == 0 || !h.child_cap.active {return false,false}
			return false,win.send_synthetic_mouse(w,.Drag,at.x+72,at.y+32) && h.child_cap.active &&
			       navigation_check(ws,s,"drag",{pointer=2,key=1},{down=1,move=1,arm=1})
		case 1:
			z := dg.camera_zoom_f64(cam)
			if cam.zoom != s.fit.zoom || abs(f64(cam.pan_x-s.fit.pan_x)+7200/z)>1 ||
			   abs(f64(cam.pan_y-s.fit.pan_y)+3200/z)>1 {return false,false}
			if !win.send_synthetic_mouse(w,.Up,at.x+72,at.y+32) || h.child_cap.active || b.gesture.token != 0 {return false,false}
			return false,probe_space_release(ws,b,at) &&
			       navigation_check(ws,s,"release",{pointer=4,key=4},{down=1,up=2,arm=1,disarm=2})
		case 2:
			if !win.send_synthetic_mouse(w,.Down,at.x,at.y) || c.drag.kind == .Pan ||
			   !win.send_synthetic_mouse(w,.Up,at.x,at.y) {return false,false}
			fmt.eprintln("workspace Diagram Space Up passed immediate, deferred, unmatched forwarding, nested duplicate mouse Up and fresh press")
			s.moved = cam
			native,sent := win.send_synthetic_scroll(w,24,0,&at)
			return false,sent && native.precise && native.dx == 0 &&
			       navigation_check(ws,s,"zoom",{pointer=2,scroll=1},{down=1,up=1,zoom=1})
		case 3:
			if cam.zoom == s.moved.zoom ||
			   dg.camera_screen_to_world(cam,{3000,1600}) != dg.camera_screen_to_world(s.moved,{3000,1600}) {return false,false}
			s.moved = cam
			chrome := [2]f64{at.x,b.chrome.y+10}
			_,sent := win.send_synthetic_scroll(w,24,0,&chrome)
			return false,sent && di.controller_camera(c) == cam && navigation_check(ws,s,"chrome",{scroll=1},{})
		case 4:
			return false,cam == s.moved && win.send_synthetic_key(w,.Down,3,"f") &&
			       navigation_check(ws,s,"fit",{key=1},{fit=1})
		case 5:
			if cam == s.moved || !matches_fit(cam,b.body.w,b.body.h) {return false,false}
			// Leave the camera away from fit for the subsequent Draw focus probe.
			_,sent := win.send_synthetic_scroll(w,24,0,&at)
			return false,sent && navigation_check(ws,s,"displace",{scroll=1},{zoom=1})
		case 6:
			s.retained_camera = cam
			return true,cam != s.fit && !matches_fit(cam,b.body.w,b.body.h) &&
			       navigation_check(ws,s,"settled",{},{})
		}
	}
	return false,false
}

// A repeated press or a no-button move must cancel the original drag.
// The eventual Up belongs only to the strip. Drive the installed selectors
// so a second component Down cannot hide behind a correct final selection.
probe_primary_recovery :: proc(ws: ^host.Workspace, b: ^host.Pane_Box, at: [2]f64) -> bool {
	w,h := ws.app.win,&ws.app.host
	for repeated in ([2]bool{true,false}) {
		if !win.send_synthetic_mouse(w,.Down,at.x,at.y) ||
		   !win.send_synthetic_mouse(w,.Drag,at.x+85,at.y+32) {return false}
		sel,err := dh.selection16(&b.doc_host)
		if err != .None || sel.length == 0 || !b.doc_drag || !h.child_cap.active ||
		   h.child_cap.id != b.host_id || ws.st.held != ws.dec_keys[b.spec_index] ||
		   ws.st.token != h.child_cap.token || b.capture_token != ws.st.token {return false}
		press,inputs,cancels := ws.st.last_press,h.cnt.inputs,h.cnt.child_cancels
		if !win.send_synthetic_mouse(w,.Down if repeated else .Move,at.x+18,at.y+14) {return false}
		if h.child_cap.active || b.doc_drag || b.capture_token != 0 || ws.st.held != 0 ||
		   ws.st.last_press != press || h.cnt.child_cancels != cancels+1 ||
		   h.cnt.inputs != inputs+int(repeated) || ws.st.count != 0 {return false}
		deliveries := h.cnt.child_events
		if !win.send_synthetic_mouse(w,.Up,at.x+80,at.y+44) {return false}
		after,status := dh.selection16(&b.doc_host)
		if status != .None || after != sel || h.cnt.child_events != deliveries ||
		   h.cnt.inputs != inputs+int(repeated)+1 || h.child_cap.active || b.doc_drag ||
		   ws.st.authorization.kind != 0 || ws.st.callback_borrow.kind != 0 ||
		   ws.st.count != 0 || ctl.pan_phase(&h.ctl) != .Idle {return false}
	}
	return true
}
