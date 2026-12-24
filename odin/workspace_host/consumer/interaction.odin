#+build darwin
package main

import "core:fmt"
import "core:strings"
import sw "emaki:strip_window"
import host "emaki:workspace_host"
import ed "emaki:editor"
import dh "emaki:document_host"
import re "emaki:rich_editor"
import drawing "emaki:drawing"
import di "emaki:diagram_input"
import dg "emaki:diagram"
import win "../../../vendor/gekko/window"

Smoke :: struct {
	board: Clipboard_Probe,
	columns: Column_Probe,
	start: u64,
	index: int,
	entered, complete: bool,
	stage, interpretations: int,
	action: int,
	strip_camera, stroke: u64,
	selection: dh.Range16,
	revisit: int,
	before_resize: win.Metrics,
	fit, moved, retained_camera: dg.Diagram_Camera,
	navigation: Navigation_Probe,
	wait_after: u64,
	scroll: f32,
	refused, stale_sent, stale_rejected: bool,
	original, successor: win.Metrics,
	pixels: Pixel_Probe,
}

exercise :: proc(ws: ^host.Workspace, i: int, now: u64) -> bool {
	b := ws.boxes[i]
	h := &ws.app.host
	if b == nil || !b.focused || !b.placement.visible || h.fchild != b.host_id {return false}
	r := b.body_clip
	if r.w < 140 || r.h < 84 {return false}
	at := [2]f64{r.x+30,r.y+16}
	key :: proc(h: ^sw.Host, now: u64, code: u16, text: string, mods: sw.Mods = {}) -> bool {
		return sw.host_key(h,{code=code,text=text,mods=mods},now)
	}
	drag :: proc(ws: ^host.Workspace, now: u64, at: [2]f64) -> bool {
		h := &ws.app.host
		_ = host.route_pointer(ws,{phase=.Down,button=.Left,pos=at,token=h.next_token,click_count=1},now)
		h.next_token += 1
		acquired := h.child_cap.active
		_ = host.route_pointer(ws,{phase=.Move,button=.Left,pos=at+{72,32},any_button=true},now)
		_ = host.route_pointer(ws,{phase=.Up,button=.Left,pos=at+{91,52}},now)
		return acquired && !h.child_cap.active
	}
	switch b.kind {
	case .Reader, .Catalog, .Scans, .Stream: return false
	case .Code:
		if ed.engine_vim_enabled(&b.eng) && !key(h,now,34,"i") {return false}
		if !key(h,now,7,"x") {return false}
		// Exercise Command shortcuts through the real focused strip child.
		// Keep the edited document in place for the pixel comparison.
		if !key(h,now,6,"z",{.Command}) || ed.engine_text(&b.eng) != ws.specs[i].code_text {return false}
		if !key(h,now,6,"Z",{.Command,.Shift}) {return false}
		if ed.engine_vim_enabled(&b.eng) && !key(h,now,53,"") {return false}
		return len(ed.engine_text(&b.eng)) == len(ws.specs[i].code_text)+1
	case .Document:
		if !drag(ws,now,at) {return false}
		selection,err := dh.selection16(&b.doc_host)
		return err == .None && selection.length > 0
	case .Rich:
		if ws.app.win != nil && !exercise_text_client(ws,b,now) {return false}
		if !key(h,now,7,"x") || !strings.contains(re.state(&b.panel).content.text,"x") {return false}
		if !key(h,now,6,"z",{.Command}) {return false}
		return re.state(&b.panel).content.text == ws.specs[i].rich_text
	case .Draw:
		before := len(drawing.shapes(&b.doc))
		if !key(h,now,29,"0") || b.doc.tool != .Select {return false}
		point := [2]f64{b.body.x+36,b.body.y+92}
		_ = host.route_pointer(ws,{phase=.Down,button=.Left,pos=point,token=h.next_token,click_count=1},now)
		h.next_token += 1
		_ = host.route_pointer(ws,{phase=.Up,button=.Left,pos=point},now)
		if !b.doc.selected_id.present || b.doc.selected_id.value != drawing.shapes(&b.doc)[0].id || h.child_cap.active {return false}
		if !key(h,now,18,"1") || b.doc.tool != .Pen {return false}
		return drag(ws,now,at) && len(drawing.shapes(&b.doc)) == before+1
	case .Diagram:
		cam := di.controller_camera(&b.graph.ctrl)
		if !key(h,now,49," ") || !drag(ws,now,at) {return false}
		if !host.diagram_space_up(ws) || b.graph.ctrl.space_held {return false}
		if cam == di.controller_camera(&b.graph.ctrl) {return false}
		if !sw.host_wheel(h,{pos=at,dy=24,precise=true},now) || di.controller_camera(&b.graph.ctrl).zoom == cam.zoom {return false}
		return key(h,now,3,"f") && matches_fit(di.controller_camera(&b.graph.ctrl),b.body.w,b.body.h)
	}
	return false
}

tick :: proc(ws: ^host.Workspace, app: ^sw.App, now: u64) -> bool {
	s := (^Smoke)(ws.cfg.user)
	h := &app.host
	if s.start == 0 {s.start = now+1}
	if now > s.start+90000 || ws.failed || h.failed {
		fmt.eprintfln("workspace smoke stopped at %d, failure %v",s.index,ws.first_err)
		win.request_close(app.win)
		return false
	}
	if !h.active {host.workspace_focus(app.win,app,true);return true}
	if h.lc.ack < h.lc.demand || sw.lc_occupied(&h.lc) != 0 || !h.hits_ok || h.anim || h.sched.has || h.cnt.completions < 1 {return true}
	if s.index == ws.nboxes {
		if s.wait_after != 0 && u64(h.cnt.completions) <= s.wait_after {return true}
		done,ok := revisit(ws,s)
		if ok && !done {
			s.revisit += 1
			s.wait_after = u64(h.cnt.completions)
			sw.host_damage(h)
			return true
		}
		s.complete = done && ok
		if s.complete {
			fmt.eprintln("workspace retained five panes through pan, blur, resize and focus switches")
		} else {
			fmt.eprintfln("workspace retention failed at step %d",s.revisit)
		}
		win.request_close(app.win)
		if s.complete && !stopped_queries(ws) {
			fmt.eprintln("workspace stopped IME query check failed")
			s.complete = false
		}
		return false
	}
	if !s.entered {
		codes := [5]u16{18, 19, 20, 21, 23}
		digits := "12345"
		if !send_equivalent(ws,codes[s.index],digits[s.index:s.index+1]) {win.request_close(app.win);return false}
		s.entered = true
		return true
	}
	if s.index == 2 && s.stage < 3 {
		if !probe_interpretation(ws,s) {
			fmt.eprintfln("IME lifetime failure stage=%d calls=%d refused=%v stale=%v rejected=%v",s.stage,s.interpretations,s.refused,s.stale_sent,s.stale_rejected)
			win.request_close(app.win)
			return false
		}
		return true
	}
	if s.wait_after != 0 && u64(h.cnt.completions) <= s.wait_after {return true}
	done,ok := live_action(ws,s,now)
	if !ok {
		fmt.eprintfln("action %d failed",s.action)
		fmt.eprintfln("workspace interaction failed for %v",ws.boxes[s.index].kind)
		win.request_close(app.win)
		return false
	}
	if !done {
		s.action += 1
		s.wait_after = u64(h.cnt.completions)
		sw.host_damage(h)
		return true
	}
	s.action,s.wait_after = 0,0
	fmt.eprintfln("workspace interaction passed for %v",ws.boxes[s.index].kind)
	s.index += 1
	s.entered = false
	return true
}
