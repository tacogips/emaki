#+build darwin
package emaki_workspace_host

import sw "../strip_window"
import carousel "../strip_controller"
import sl "../strip_layout"
import ui "../../vendor/gekko/ui"
import scene "../editor_scene"
import ed "../editor"
import ci "../code_input"
import ce "../code_editor"
import vr "../vim_policy"
import dh "../document_host"
import graph "./diagram_pane"
import di "../diagram_input"
import dec "./decision"
import vsrc "../viewer_source"
import window "../../vendor/gekko/window"

pointer_hit :: proc(b: ^Pane_Box, point: [2]f64) -> bool {
	return body_hit(b,point) || book_tool_at(b,point) >= 0 || lasso_button_at(b,point) || rich_band_at(b,point)
}

body_hit :: proc(b: ^Pane_Box, point: [2]f64) -> bool {
	return ui.area_contains(b.body_clip, point.x, point.y)
}

pane_event :: proc(id: sw.Pane_Id, user: rawptr, event: sw.Event) -> sw.Reply {
	return dispatch_pane_event(id,user,event,confirm_down)
}

Down_Reply :: proc(s: ^dec.State, a: dec.Authority, outcome: i128) -> dec.Outcome

confirm_down :: proc(s: ^dec.State, a: dec.Authority, outcome: i128) -> dec.Outcome {
	return dec.apply(s,.downReply,a.key,outcome,a.token,a.interval)
}

dispatch_pane_event :: proc(id: sw.Pane_Id, user: rawptr, event: sw.Event, $respond: Down_Reply) -> sw.Reply {
	b := (^Pane_Box)(user)
	if b == nil || b.host_id != id {return {}}
	ws := b.ws
	key := ws.dec_keys[b.spec_index]
	if ev, cancel := event.(sw.Cancel_Event); cancel {
		when TEARDOWN_FIXTURE {
			p := probe_of(ws)
			p.cancels += 1
			observe_step(p,6,b.spec_index == 0 && ev.token == p.token && b.doc_drag &&
			             !ws.app.host.child_cap.active && ws.app.host.busy && ws.destroys == 0)
			check_stopped(ws)
		}
		if !cancel_capture(b,ev.token) {return {}}
		when TEARDOWN_FIXTURE {
			r := ws.pointer.lifecycle_return
			a := ws.st.callback_borrow
			if r.source != .Close || a.kind != 7 || b.doc_drag {p.bad = true}
			teardown_trace("WORKSPACE_OBS cancel id=%d key=%d token=%d interval=%d serial=%d",
			               r.capture.id,a.key,a.token,a.interval,r.serial)
		}
		return {handled=true,damage=true,capture=.Release}
	}
	call := &ws.pointer.call
	pe, pointer := event.(sw.Pointer_Event)
	if pointer && pe.source == .Synthetic {
		return replay_click(ws,b,pe,key)
	}
	up := pointer && pe.source == .Physical && pe.phase == .Up
	if up {
		if ws.app == nil || ws.app.host.child_cap.active || !ws.pointer.draining || call.phase != .Up || call.id != id || call.key != key ||
		   pe.button != .Left || pe.token == 0 || pe.token != call.token {return {}}
		fx := dec.apply(&ws.st,.terminalCallback,key,2,pe.token,call.interval)
		if fx.terminal_delivery == 0 {return {}}
		call.borrow = {key=key,token=pe.token,interval=call.interval,kind=2}
		if fx.terminal_delivery == 3 || b.dead || ws.closed || !finite64(pe.window.x) || !finite64(pe.window.y) {
			pane_cancel_local(b)
			return {handled=true,damage=true,capture=.Release}
		}
	}
	if b.dead || ws.closed || (!up && dec.blocked(&ws.st)) || !b.has_placement || !ws.st.active || !dec.mounted(&ws.st,key) {return {}}
	switch ev in event {
	case sw.Cancel_Event:
	case sw.Pointer_Event:
		if !finite64(ev.window.x) || !finite64(ev.window.y) {return {}}
		if ev.phase == .Down && (ev.button != .Left || !pointer_hit(b,ev.window)) {return {}}
		if !up {
			if ws.app == nil || !ws.pointer.driving || call.phase != ev.phase || call.key != key ||
			   call.id != id || call.token == 0 || call.token != ev.token || call.interval != ws.st.interval ||
			   ev.button != .Left {return {capture=.Release}}
			cap := ws.app.host.child_cap
			if !cap.active || cap.id != id || cap.button != .Left || cap.token != ev.token {return {}}
			if ev.phase == .Down {
				if call.press == 0 || call.clip != b.body_clip || call.generation != ws.app.host.hits_gen ||
				   !current_body(b,ev.window) {return {capture=.Release}}
				if dec.apply(&ws.st,.down,key,1,ev.token,call.press).delivered != key {return {capture=.Release}}
				call.borrow = {key=key,token=ev.token,interval=call.interval,kind=6}
				b.capture_interval = call.interval
				b.capture_token = ev.token
			} else if dec.apply(&ws.st,.move,key,0,ev.token,0).delivered != key {return {}}
		}
		scope := call.borrow
		reply := component_pointer(b,ev)
		if ev.source == .Physical && ev.phase == .Down {
			outcome: i128 = 3 if reply.capture == .Release else 2 if reply.capture == .Acquire else 1 if reply.handled else 0
			effect := respond(&ws.st,scope,outcome)
			// Expire only the unanswered offer. A confirmed reply already
			// transferred it to the Down borrow, even if later revoked.
			missing := ws.st.authorization.kind != 0 &&
			           dec.apply(&ws.st,.endTerminalScope,scope.key,0,scope.token,scope.interval).terminal_missing
			if missing {fail(ws,.Component)}
			if missing || effect.offer_cleanup == key {
				pane_cancel_local(b)
				reply.damage = true
			}
			if missing || effect.acquired != key {b.capture_token,reply.capture = 0,.Release}
		} else if ev.phase == .Move && reply.capture == .Release {
			reply = move_release(b, ev.token, reply)
		} else if up {
			b.capture_token = 0
		}
		return reply
	case sw.Wheel_Event:
		if !body_hit(b,ev.window) || !finite64(ev.dx) || !finite64(ev.dy) || ev.dy == 0 {return {}}
		dy := ev.dy * (sl.WHEEL_LINE_PX if ev.lines else 1)
		if !finite64(dy) {return {}}
		local := ev.window - [2]f64{b.body.x,b.body.y}
		switch b.kind {
		case .Reader, .Catalog, .Scans: return book_wheel(b,ev)
		case .Diagram:
			if ev.shift || .Shift in ev.mods || abs(ev.dx) > abs(ev.dy) {return {}}
			ok, changed := graph.event(&b.graph,di.Wheel{pos=local,delta={0,dy},zoom=true})
			return {handled=ok,damage=changed}
		case .Code:
			if !code_wrap_sync(b) {return {}}
			ed.engine_scroll_by(&b.eng,-f32(dy))
			if b.ime.preview.ready {ed.engine_scroll_by(&b.ime.preview,-f32(dy))}
			if !code_wrap_sync(b) {return {}}
		case .Document:
			if !b.doc_ready || dh.scroll_by(&b.doc_host,-f32(dy)) != .None {return {}}
			b.doc_reload, _, _ = vsrc.step(b.doc_reload, .Scroll)
		case .Rich:
			w := ev
			w.local = local
			return rich_wheel(b,w)
		case .Draw: return {}
		case .Stream: return stream_wheel(b,ev.window,dy)
		}
		return {handled=true,damage=true}
	case sw.Key_Event:
		if dec.apply(&ws.st,.key,key,0,0,0).delivered != key {return {}}
		switch b.kind {
		case .Code:
			// An edit from outside interpretation never lands on a mark.
			if !code_rollback(b) {return {handled=true}}
			return code_key(b,ev)
		case .Document: return document_key(b,ev)
		case .Rich:
			if reply, owned := rich_tools_key(b,ev); owned {return reply}
			if lasso_escape(b,ev) {return {handled=true,damage=true}}
			return rich_key(b,ev)
		case .Draw: return sketch_key(b,ev)
		case .Reader, .Catalog, .Scans: return book_key(b,ev)
		case .Stream: return stream_key(b,ev)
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
		if b.kind == .Stream {return stream_text(b,ev.text)}
		if b.kind == .Document {return document_text(b,ev.text)}
		if b.kind == .Code {
			if !code_rollback(b) {return {handled=true}}
			if reply, owned := code_hop_text(b,ev.text); owned {return reply}
			out := ce.dispatch_text(code_host_refs(b),ev.text)
			if out.err != .None {fail(ws,.Component)}
			return {handled=out.handled,damage=out.damage}
		}
	}
	return {}
}

replay_click :: proc(ws: ^Workspace, b: ^Pane_Box, ev: sw.Pointer_Event, key: u64) -> sw.Reply {
	staged := ws.click
	ws.click = {}
	if ws.app == nil || ws.closed || ws.failed || b.dead || !b.registered ||
	   ws.boxes[b.spec_index] != b || ev.button != .Left ||
	   !finite64(ev.window.x) || !finite64(ev.window.y) {return {}}
	h := &ws.app.host
	pair := h.replay
	if !h.busy || pair.target != b.host_id || !sw.host_accepting(h) ||
	   !ws.st.active || !h.active || dec.blocked(&ws.st) || !dec.mounted(&ws.st,key) {return {}}
	if ev.phase == .Down {
		ws.click = {b,ev,pair,h.cnt.replays,h.hits_gen,ws.st.interval}
		return {}
	}
	if ev.phase != .Up || staged.owner != b || staged.replay != h.cnt.replays ||
	   staged.pair != pair || staged.generation != h.hits_gen || !carousel.replay_valid(&h.ctl,pair) ||
	   pair.down.button != .Left || pair.up.button != .Left ||
	   staged.down.window != ([2]f64{f64(pair.down.pos.x),f64(pair.down.pos.y)}) ||
	   ev.window != ([2]f64{f64(pair.up.pos.x),f64(pair.up.pos.y)}) {return {}}
	if staged.interval != ws.st.interval ||
	   (h.child_cap.active && h.child_cap.id == b.host_id) || ws.published_metrics != ws.metrics ||
	   (ws.frame.valid && ws.frame.metrics != ws.metrics) ||
	   !current_body(b,staged.down.window) || !current_body(b,ev.window) {return {}}
	i := sw.find_rec(h,b.host_id)
	if i < 0 {return {}}
	rec := &h.recs[i]
	if rec.user != b || !rec.has_placed || !rec.has_tier || rec.tier == .Offscreen ||
	   !rec.placed.visible || rec.placed != b.placement {return {}}
	if dec.apply(&ws.st,.synthetic,key,1,0,3).pair != key {return {}}
	ws.admitted_clicks += 1
	first := component_pointer(b,staged.down)
	if !first.handled {return {damage=first.damage}}
	second := component_pointer(b,ev)
	return {handled=true,damage=first.damage || second.damage}
}

component_pointer :: proc(b: ^Pane_Box, ev: sw.Pointer_Event) -> sw.Reply {
	if reply, routed := lasso_control_pointer(b,ev); routed {return reply}
	if reply, routed := rich_tools_pointer(b,ev); routed {return reply}
	local := ev.window - [2]f64{b.body.x,b.body.y}
	reply: sw.Reply
	switch b.kind {
	case .Document: reply = document_pointer(b,ev.phase,local,.Shift in ev.mods,ev.window)
	case .Rich:
		if routed, ok := lasso_pointer(b,ev); ok {return routed}
		reply = rich_pointer(b,ev.phase,local,ev.mods)
	case .Draw: reply = sketch_pointer(b,ev.phase,local)
	case .Reader, .Catalog, .Scans: reply = book_pointer(b, ev)
	case .Stream: reply = stream_pointer(b, ev)
	case .Diagram: reply = diagram_pointer(b,ev,local)
	case .Code:
		if routed, ok := lasso_pointer(b,ev); ok {return routed}
		pt := ui.Point{f32(ev.window.x),f32(ev.window.y)}
		// Independent selection cancels the composition before it moves.
		if ev.phase == .Down && !code_rollback(b) {return {handled=true}}
		switch ev.phase {
		case .Down: scene.adapter_pointer_down(&b.adapter,code_engine(b),code_shaper(b),&b.ui_win,pt)
		case .Move: scene.adapter_pointer_move(&b.adapter,code_engine(b),code_shaper(b),&b.ui_win,pt)
		case .Up: scene.adapter_pointer_up(&b.adapter,code_engine(b),code_shaper(b),&b.ui_win,pt)
		}
		reply = {handled=true,damage=true,capture=.Acquire if ev.phase == .Down else .Release if ev.phase == .Up else .None}
	}
	return reply
}

// The reducer owns the prompt. Act only on a complete, classified command,
// once its borrowed arguments have been consumed by the route.
code_modal :: proc(b: ^Pane_Box, name: string, ctrl: bool) -> bool {
	d := vr.dispatch_key(&b.eng,name,ctrl,allow_format=true)
	if d.err != .None {
		fail(b.ws,.Component)
		return true
	}
	if d.ex == .Format {
		_ = code_format(b)
		return true
	}
	return d.consumed
}

code_key :: proc(b: ^Pane_Box, ev: sw.Key_Event) -> sw.Reply {
	if lasso_escape(b,ev) {return {handled=true,damage=true}}
	extend := .Shift in ev.mods
	if reply, owned := code_hop_key(b,ev); owned {return reply}
	if reply, owned := code_switch_key(b,ev); owned {return reply}
	if .Command in ev.mods {return code_shortcut(b,ev,workspace_clipboard(b))}
	if .Control in ev.mods && .Option not_in ev.mods && ed.engine_allows_text_input(&b.eng) {
		if reply := code_readline(b,ev); reply.handled {return reply}
	}
	if ed.engine_vim_enabled(&b.eng) {
		// Preserve modal Ctrl-R and Ctrl-[ without replaying committed text.
		chars := ""
		if .Control in ev.mods {
			letter := ev.shortcut if ev.shortcut != 0 else rune_for_code(ev.code)
			if letter == 'r' {chars = "r"}
			if letter == '[' {chars = "["}
		}
		name, ctrl, kind := vr.decode_modal({key_code=ev.code,chars=chars,control=.Control in ev.mods,option=.Option in ev.mods,shift=extend})
		if kind != .Unmapped {
			if code_modal(b,name,ctrl) {return {handled=true,damage=true}}
		}
	}
	if .Control in ev.mods || .Option in ev.mods {return {}}
	name := code_named_key(ev.code)
	if name == "" || (name == ci.KEY_TAB_NAME && !ed.engine_allows_text_input(&b.eng)) {return {}}
	// Return stays consumed on a read-only document. The command then refuses the edit.
	command, ok := ci.map_keystroke(name,{shift=extend},false,true)
	if !ok {return {}}
	_, err := ci.apply_command(&b.eng,command,b.allocator)
	if err != .None {fail(b.ws,.Component)}
	return {handled=true,damage=true}
}

// Command-Option-V switches Vim and Command-Option-L soft wrap. Rust has no
// key for either; the strip leaves Option chords to the pane.
code_switch_key :: proc(b: ^Pane_Box, ev: sw.Key_Event) -> (reply: sw.Reply, owned: bool) {
	if ev.mods != {.Command,.Option} {return {}, false}
	letter := ev.shortcut if ev.shortcut != 0 else rune_for_code(ev.code)
	if letter != 'v' && letter != 'l' {return {}, false}
	if ev.is_repeat {return {handled=true}, true}
	ws := b.ws
	key := ws.dec_keys[b.spec_index]
	err: Error
	if letter == 'v' {
		err = set_code_vim(ws,key,!ed.engine_vim_enabled(&b.eng))
	} else {
		err = set_code_wrap(ws,key,!b.wrap.on)
	}
	// A busy pane consumes the chord and changes nothing.
	if err != .None && err != .Busy {fail(ws,.Component)}
	return {handled=true,damage=err == .None}, true
}

// The keymap names of the native editing keys.
code_named_key :: proc(code: u16) -> string {
	switch code {
	case 123: return "left"
	case 124: return "right"
	case 125: return "down"
	case 126: return "up"
	case 115: return "home"
	case 119: return "end"
	case 51: return "backspace"
	case 117: return "delete"
	case 48: return ci.KEY_TAB_NAME
	case window.KEY_RETURN, window.KEY_KEYPAD_ENTER: return ci.KEY_ENTER_NAME
	}
	return ""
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
// A lifecycle edge may revoke a confirmed drag inside its Move. The strip
// still owes Cancel on host_leave, so keep both physical identifiers alive.
move_release :: proc(b: ^Pane_Box, token: u64, reply: sw.Reply) -> sw.Reply {
	ws := b.ws
	key := ws.dec_keys[b.spec_index]
	a := ws.st.authorization
	if a.kind == 7 && a.key == key && a.token == token && a.interval == b.capture_interval {
		keep := reply
		keep.capture = .None
		return keep
	}
	_ = dec.apply(&ws.st, .moveReply, key, 3, token, 0)
	b.capture_token = 0
	return reply
}

// Authorize only the registered strip operation, while both copies of the
// capture still exist. Removal precedes the later destruction permission.
prepare_cancel :: proc(id: sw.Pane_Id, user: rawptr, receipt: sw.Cancel_Receipt) {
	b := (^Pane_Box)(user)
	if b == nil || b.host_id != id || b.ws.app == nil {return}
	ws := b.ws
	h := &ws.app.host
	key := ws.dec_keys[b.spec_index]
	cap := receipt.capture
	i := sw.find_rec(h,id)
	if !h.busy || h.owner != h || i < 0 || h.recs[i].user != b || !b.registered ||
	   receipt != h.cancel_current || !cap.active || cap != h.child_cap || cap.id != id ||
	   cap.button != .Left || cap.token == 0 || cap.token != b.capture_token {return}
	a := ws.st.authorization
	call := ws.pointer.call
	exact := ws.pointer.draining && call.id == id && call.key == key &&
	         call.token == cap.token && call.interval == b.capture_interval
	if receipt.source == .None || (receipt.source == .Loss && (!exact || a.kind != 3)) ||
	   (receipt.source == .Revoke && (!exact || a.kind != 7)) ||
	   ((a.kind == 2 || a.kind == 3) && !exact) {return}
	if ws.st.held == key {
		if !validate_held_capture(ws) {fail(ws,.Component);return}
		// Losing the drag basis to strip arbitration invalidates the same
		// press and capture as a geometry change, without changing focus.
		switch receipt.source {
		case .Remove: _ = dec.apply(&ws.st,.close,key,0,0,0)
		case .Blur: _ = dec.apply(&ws.st,.window,0,0,0,0)
		case .Close: _ = dec.apply(&ws.st,.shutdown,0,0,0,0)
		case .Mode,.Pan,.Replace,.Missing,.Metrics: _ = dec.apply(&ws.st,.resize,0,0,0,0)
		case .None,.Loss,.Revoke: return
		}
	}
	ws.pointer.prepared = receipt
}

cancel_capture :: proc(b: ^Pane_Box, token: u64) -> bool {
	ws := b.ws
	s := &ws.st
	key := ws.dec_keys[b.spec_index]
	if token == 0 || b.capture_token != token || ws.app == nil || ws.app.host.child_cap.active || !ws.app.host.busy {return false}
	h := &ws.app.host
	receipt := ws.pointer.prepared
	if receipt.source == .None || receipt != h.cancel_current || receipt.capture != h.canceling ||
	   h.cancel_loss != (receipt.source == .Loss) {return false}
	saved := h.canceling
	if !saved.active || saved.id != b.host_id || saved.button != .Left || saved.token != token {return false}
	interval := b.capture_interval
	a := s.authorization
	call := &ws.pointer.call
	in_call := ws.pointer.draining && call.id == saved.id && call.key == key &&
	           call.token == token && call.interval == interval
	if (a.kind == 2 || a.kind == 3 || receipt.source == .Revoke) && !in_call {return false}
	if h.cancel_loss && a.kind != 3 {return false}
	if a.kind == 7 || a.kind == 2 || a.kind == 3 {
		origin: i128 = 3 if h.cancel_loss else 4
		fx := dec.apply(s,.terminalCallback,key,origin,token,interval)
		if fx.terminal_delivery != 3 {return false}
		ws.pointer.prepared = {}
		b.capture_token = 0
		if in_call {
			ws.pointer.call.cancel = receipt
			ws.pointer.call.borrow = {key=key,token=token,interval=interval,kind=a.kind}
		} else if s.callback_borrow.kind == 7 {
			// host_close and host_leave still own the registration here.
			ws.pointer.lifecycle_borrow = s.callback_borrow
			ws.pointer.lifecycle_return = receipt
		} else if s.callback_borrow.kind == 6 {
			ws.pointer.call.cancel = receipt
		}
		pane_cancel_local(b)
		return true
	}
	if s.offered == key && s.offer_token == token {
		ws.pointer.prepared = {}
		_ = dec.apply(s,.cancel,key,0,token,0)
		return true
	}
	return false
}

unwind_callback :: proc(b: ^Pane_Box, down: i128, a: dec.Authority) {
	record_release(b,dec.apply(&b.ws.st,.unwindCallback,a.key,down,a.token,a.interval))
	service_space(b.ws)
	service_retirement(b)
}
