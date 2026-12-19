#+build darwin
package emaki_workspace_host

import sw "../strip_window"
import sl "../strip_layout"
import ui "../../vendor/gekko/ui"
import scene "../editor_scene"
import ed "../editor"
import vr "../mac/vim_route"
import dh "../document_host"
import graph "./diagram_pane"
import di "../diagram_input"
import dec "./decision"

body_hit :: proc(b: ^Pane_Box, point: [2]f64) -> bool {
	r := b.body_clip
	return point.x >= r.x && point.x < r.x+r.w && point.y >= r.y && point.y < r.y+r.h
}

pane_event :: proc(id: sw.Pane_Id, user: rawptr, event: sw.Event) -> sw.Reply {
	b := (^Pane_Box)(user)
	if b == nil || b.host_id != id || b.dead || b.ws.closed {return {}}
	ws := b.ws
	key := ws.dec_keys[b.spec_index]
	if _, cancel := event.(sw.Cancel_Event); cancel {
		if ws.st.held == key {_ = dec.apply(&ws.st, {.Cancel,key,0})}
		pane_cancel_local(b)
		return {handled=true,damage=true,capture=.Release}
	}
	if !b.has_placement || !ws.st.active || !dec.mounted(&ws.st,key) {return {}}
	switch ev in event {
	case sw.Cancel_Event:
	case sw.Pointer_Event:
		if !finite64(ev.window.x) || !finite64(ev.window.y) {return {}}
		if ev.phase == .Down && (ev.button != .Left || !body_hit(b,ev.window)) {return {}}
		op := dec.Op.Down if ev.phase == .Down else dec.Op.Move if ev.phase == .Move else dec.Op.Up
		if dec.apply(&ws.st,{op,key,0}).delivered != key {return {}}
		local := ev.window - [2]f64{b.body.x,b.body.y}
		reply: sw.Reply
		switch b.kind {
		case .Document: reply = document_pointer(b,ev.phase,local,.Shift in ev.mods)
		case .Rich: reply = rich_pointer(b,ev.phase,local,ev.mods)
		case .Draw: reply = sketch_pointer(b,ev.phase,local)
		case .Diagram: reply = diagram_pointer(b,ev,local)
		case .Code:
			code_layout_adapter(b,b.placement)
			pt := ui.Point{f32(ev.window.x),f32(ev.window.y)}
			switch ev.phase {
			case .Down: scene.adapter_pointer_down(&b.adapter,&b.eng,code_shaper(b),&b.ui_win,pt)
			case .Move: scene.adapter_pointer_move(&b.adapter,&b.eng,code_shaper(b),&b.ui_win,pt)
			case .Up: scene.adapter_pointer_up(&b.adapter,&b.eng,code_shaper(b),&b.ui_win,pt)
			}
			reply = {handled=true,damage=true,capture=.Acquire if ev.phase == .Down else .Release if ev.phase == .Up else .None}
		}
		if ev.phase == .Down && reply.capture != .Acquire {_ = dec.apply(&ws.st,{.Cancel,key,0})}
		return reply
	case sw.Wheel_Event:
		if !body_hit(b,ev.window) || !finite64(ev.dx) || !finite64(ev.dy) || ev.dy == 0 {return {}}
		dy := ev.dy * (sl.WHEEL_LINE_PX if ev.lines else 1)
		if !finite64(dy) {return {}}
		local := ev.window - [2]f64{b.body.x,b.body.y}
		switch b.kind {
		case .Diagram:
			if ev.shift || .Shift in ev.mods || abs(ev.dx) > abs(ev.dy) {return {}}
			ok, changed := graph.event(&b.graph,di.Wheel{pos=local,delta={0,dy},zoom=true})
			return {handled=ok,damage=changed}
		case .Code: ed.engine_scroll_by(&b.eng,-f32(dy))
		case .Document: if dh.scroll_by(&b.doc_host,-f32(dy)) != .None {return {}}
		case .Rich:
			w := ev
			w.local = local
			return rich_wheel(b,w)
		case .Draw: return {}
		}
		return {handled=true,damage=true}
	case sw.Key_Event:
		if dec.apply(&ws.st,{.Key,key,0}).delivered != key {return {}}
		switch b.kind {
		case .Code: return code_key(b,ev)
		case .Document: return document_key(b,ev)
		case .Rich: return rich_key(b,ev)
		case .Draw: return sketch_key(b,ev)
		case .Diagram:
			if ev.mods != {} || ev.is_repeat || ev.code != 49 && ev.code != 3 {return {}}
			if !graph.layout(&b.graph,{b.body.w,b.body.h}) {return {}}
			ok, changed := graph.event(&b.graph,di.Key_Event{cmd=.Space_Down if ev.code == 49 else .Fit})
			return {handled=ok,damage=changed}
		}
	case sw.Text_Event:
		if dec.apply(&ws.st,{.Key,key,0}).delivered != key || len(ev.text) == 0 {return {}}
		if b.kind == .Rich {return rich_text_event(b,ev.text)}
		if b.kind == .Code {
			if snap, enabled := ed.engine_vim_snapshot(&b.eng); enabled && snap.mode != .Insert && snap.mode != .Replace {
				d := vr.dispatch_key(&b.eng, ev.text, false)
				if d.err != .None {fail(ws,.Component)}
				return {handled=true,damage=true}
			}
			changed, err := ed.engine_insert_text(&b.eng,ev.text)
			if err != .None {fail(ws,.Component)}
			return {handled=true,damage=changed}
		}
	}
	return {}
}

code_key :: proc(b: ^Pane_Box, ev: sw.Key_Event) -> sw.Reply {
	extend := .Shift in ev.mods
	if ed.engine_vim_enabled(&b.eng) {
		name, ctrl, kind := vr.decode_modal({key_code=ev.code,command=.Command in ev.mods,control=.Control in ev.mods,option=.Option in ev.mods,shift=extend})
		if kind != .Unmapped {
			r := vr.dispatch_key(&b.eng,name,ctrl)
			if r.err != .None {fail(b.ws,.Component)}
			if r.consumed {return {handled=true,damage=true}}
		}
	}
	if .Command in ev.mods || .Control in ev.mods || .Option in ev.mods {return {}}
	err: ed.Error
	switch ev.code {
	case 123: ed.engine_move_left(&b.eng,extend)
	case 124: ed.engine_move_right(&b.eng,extend)
	case 125: ed.engine_move_down(&b.eng,extend)
	case 126: ed.engine_move_up(&b.eng,extend)
	case 51: _,err = ed.engine_delete_backward(&b.eng)
	case 117: _,err = ed.engine_delete_forward(&b.eng)
	case 36,76: _,err = ed.engine_insert_text(&b.eng,"\n")
	case: return {}
	}
	if err != .None {fail(b.ws,.Component)}
	return {handled=true,damage=true}
}

diagram_pointer :: proc(b: ^Pane_Box, ev: sw.Pointer_Event, local: [2]f64) -> sw.Reply {
	if ev.source != .Physical {return {}}
	switch ev.phase {
	case .Down:
		if !b.graph.ctrl.space_held || ev.mods != {} {return {}}
		ok, _ := graph.event(&b.graph,di.Pointer_Down{button=.Left,pos=local})
		if !ok {return {}}
		b.pan_token = di.controller_token(&b.graph.ctrl)
		return {handled=true,capture=.Acquire}
	case .Move:
		if b.pan_token == 0 {return {}}
		ok, changed := graph.event(&b.graph,di.Pointer_Move{pos=local,token=b.pan_token})
		return {handled=ok,damage=changed}
	case .Up:
		if b.pan_token == 0 {return {}}
		ok, changed := graph.event(&b.graph,di.Pointer_Up{button=.Left,pos=local,token=b.pan_token})
		b.pan_token = 0
		return {handled=ok,damage=changed,capture=.Release}
	}
	return {}
}
