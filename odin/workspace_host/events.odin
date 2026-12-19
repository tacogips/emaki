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
	if b == nil || b.host_id != id || b.dead {return {}}
	ws := b.ws
	key := ws.dec_keys[b.spec_index]
	if _, cancel := event.(sw.Cancel_Event); cancel {
		cancel_capture(b)
		return {handled=true,damage=true,capture=.Release}
	}
	if ws.closed || dec.blocked(&ws.st) || !b.has_placement || !ws.st.active || !dec.mounted(&ws.st,key) {return {}}
	switch ev in event {
	case sw.Cancel_Event:
	case sw.Pointer_Event:
		if !finite64(ev.window.x) || !finite64(ev.window.y) {return {}}
		if ev.phase == .Down && (ev.button != .Left || !body_hit(b,ev.window)) {return {}}
		if ev.source == .Synthetic {
			if ws.app == nil {return {}}
			if ev.phase == .Down {
				pair := ws.app.host.replay
				end := [2]f64{f64(pair.up.pos.x), f64(pair.up.pos.y)}
				if pair.target != id || !body_hit(b,end) || pair.up.button != .Left {return {}}
				b.synthetic = dec.apply(&ws.st,.synthetic,key,1,0,3).pair == key
				if !b.synthetic {return {}}
			} else {
				if ev.phase != .Up || !b.synthetic {return {}}
				b.synthetic = false
			}
		} else if ev.phase == .Down {
			if ws.app == nil {return {}}
			cap := ws.app.host.child_cap
			if !cap.active || cap.id != id || cap.button != .Left || cap.token == 0 {return {}}
			if ws.st.last_press == max(u64) {fail(ws,.Limit); return {}}
			press := ws.st.last_press + 1
			_ = dec.apply(&ws.st,.beginPress,0,0,press,0)
			if dec.apply(&ws.st,.down,key,1,cap.token,press).delivered != key {return {}}
		} else {
			action := dec.Action.move if ev.phase == .Move else dec.Action.up
			if dec.apply(&ws.st,action,key,0,ws.st.token,0).delivered != key {return {}}
		}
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
		if ev.source == .Physical && ev.phase == .Down {
			a := ws.st.authorization
			outcome: i128 = 3 if reply.capture == .Release else 2 if reply.capture == .Acquire else 1 if reply.handled else 0
			effect := dec.apply(&ws.st,.downReply,key,outcome,a.token,a.interval)
			if effect.offer_cleanup == key {pane_cancel_local(b)}
			unwind_callback(b,1,a)
			if effect.acquired != key {reply.capture = .Release}
		} else if ev.phase == .Move && reply.capture == .Release {
			_ = dec.apply(&ws.st,.moveReply,key,3,ws.st.token,0)
		}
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
		if dec.apply(&ws.st,.key,key,0,0,0).delivered != key {return {}}
		switch b.kind {
		case .Code: return code_key(b,ev)
		case .Document: return document_key(b,ev)
		case .Rich: return rich_key(b,ev)
		case .Draw: return sketch_key(b,ev)
		case .Diagram:
			if ev.mods != {} || ev.is_repeat || ev.code != 49 && ev.code != 3 {return {}}
			if !graph.layout(&b.graph,{b.body.w,b.body.h}) {return {}}
			if ev.code == 49 {return {handled=diagram_arm(b)}}
			ok, changed := graph.event(&b.graph,di.Key_Event{cmd=.Fit})
			return {handled=ok,damage=changed}
		}
	case sw.Text_Event:
		if dec.apply(&ws.st,.key,key,0,0,0).delivered != key || len(ev.text) == 0 {return {}}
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
		if !b.space.active || b.space.pending != 0 || !b.graph.ctrl.space_held || ev.mods != {} {return {}}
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

// A lifecycle revocation already cleared held. Consume its exact callback
// before running the child cancellation and retain the borrow until return.
cancel_capture :: proc(b: ^Pane_Box) {
	s := &b.ws.st
	key := b.ws.dec_keys[b.spec_index]
	a := s.authorization
	if a.kind == 7 && a.key == key {
		fx := dec.apply(s,.terminalCallback,key,4,a.token,a.interval)
		if fx.terminal_delivery != 3 {return}
		pane_cancel_local(b)
		unwind_callback(b,0,a)
	} else if s.held == key {
		_ = dec.apply(s,.cancel,key,0,s.token,0)
		pane_cancel_local(b)
	}
}

unwind_callback :: proc(b: ^Pane_Box, down: i128, a: dec.Authority) {
	record_release(b,dec.apply(&b.ws.st,.unwindCallback,a.key,down,a.token,a.interval))
	service_space(b.ws)
	service_retirement(b)
}
