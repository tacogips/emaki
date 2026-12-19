#+build darwin
package main

import host "emaki:workspace_host"
import ctl "emaki:strip_controller"
import dg "emaki:diagram"
import di "emaki:diagram_input"
import dh "emaki:document_host"
import drawing "emaki:drawing"
import ed "emaki:editor"
import re "emaki:rich_editor"
import win "../../../vendor/gekko/window"

// FLOWCHART has extents [40,790] x [30,270]. Check that the scale is
// maximal for a 24 pt inset, and the centre error is less than one
// hundredth of a world point. Do not derive expectations from the camera.
matches_fit :: proc(c: dg.Diagram_Camera, width,height: f64) -> bool {
	if !(width > 48 && height > 48 && width <= 1e6 && height <= 1e6) {return false}
	w,h := i128(width*100+0.5),i128(height*100+0.5)
	z := i128(c.zoom)
	if z <= 500 || z >= 160000 {return false}
	dx,dy := (w-4800)*10000-75000*z,(h-4800)*10000-24000*z
	if dx < 0 || dy < 0 || (dx >= 75000 && dy >= 24000) {return false}
	ex,ey := w*5000-(41500-i128(c.pan_x))*z,h*5000-(15000-i128(c.pan_y))*z
	return ex >= 0 && ex < z && ey >= 0 && ey < z
}

retained :: proc(ws: ^host.Workspace, s: ^Smoke) -> bool {
	text := ed.engine_text(&ws.boxes[0].eng)
	if len(text) != len(ws.specs[0].code_text)+1 || text[0] != 'x' || text[1:] != ws.specs[0].code_text {return false}
	doc := &ws.boxes[1].doc_host
	sel,err := dh.selection16(doc)
	top,ok := dh.scroll_top(doc)
	if err != .None || sel != s.selection || sel.length == 0 || !ok || top != s.scroll || top <= 0 {return false}
	if host.composing(ws) || re.state(&ws.boxes[2].panel).content.text != ws.specs[2].rich_text {return false}
	shapes := drawing.shapes(&ws.boxes[3].doc)
	if len(shapes) != 4 || shapes[3].id != s.stroke {return false}
	path,pen := shapes[3].kind.(drawing.Freehand)
	if !pen || len(path.points) < 2 || path.points[0] == path.points[len(path.points)-1] {return false}
	return di.controller_camera(&ws.boxes[4].graph.ctrl) == s.retained_camera
}

// Each call follows a settled draw. Pan the strip, cross the focus
// boundary, resize via AppKit, and revisit every pane by its shortcut.
revisit :: proc(ws: ^host.Workspace, s: ^Smoke) -> (done,ok: bool) {
	h,w := &ws.app.host,ws.app.win
	snap,valid := ctl.snapshot(&h.ctl)
	if !valid || !retained(ws,s) || h.child_cap.active {return false,false}
	switch s.revisit {
	case 0:
		at := [2]f64{ws.metrics.width-60,42}
		wheel,sent := win.send_synthetic_scroll(w,0,320,&at)
		return false,sent && wheel.precise && wheel.dx != 0
	case 1:
		if snap.camera_x == s.strip_camera || !win.window_deliver_focus(w,false) || ws.st.active || h.active {return false,false}
		return false,retained(ws,s) && win.window_deliver_focus(w,true) && h.active && ws.st.active
	case 2:
		s.before_resize = ws.metrics
		return false,win.resize_content_by(w,40,-24)
	case 3:
		if ws.metrics.width != s.before_resize.width+40 || ws.metrics.height != s.before_resize.height-24 ||
		   ws.metrics.pixel_w == s.before_resize.pixel_w || ws.metrics.pixel_h == s.before_resize.pixel_h {return false,false}
		return false,send_equivalent(ws,18,"1")
	case 4,5,6,7,8,9:
		i := s.revisit-4
		if s.revisit >= 8 {i -= 1}
		b := ws.boxes[i]
		if !b.focused || h.fchild != b.host_id || !b.placement.visible {return false,false}
		if i == 4 {return true,true}
		if i == 3 {
			graph := ws.boxes[4]
			if graph.focused || matches_fit(s.retained_camera,graph.body.w,graph.body.h) ||
			   !navigation_begin(ws,s) {return false,false}
			if s.revisit == 7 {
				s.strip_camera = snap.camera_x
				valid_f := win.send_synthetic_key(w,.Down,3,"f") && retained(ws,s) &&
				           navigation_check(ws,s,"draw-f",{key=1},{})
				navigation_end(ws,s)
				return false,valid_f
			}
			unchanged := snap.camera_x == s.strip_camera && navigation_check(ws,s,"draw-settled",{},{})
			navigation_end(ws,s)
			if !unchanged {return false,false}
		}
		codes,digits := [4]u16{19,20,21,23},"2345"
		return false,send_equivalent(ws,codes[i],digits[i:i+1])
	}
	return false,false
}
