#+build darwin
package emaki_workspace_host

import NS "core:sys/darwin/Foundation"
import sw "../strip_window"
import re "../rich_editor"
import cn "../composer/native"
import rl "../rich_layout"
import dec "./decision"
import "./code_ime"
import ime "../../vendor/gekko/ime"

Text_Client :: struct {
	owner: ^Pane_Box,
	servicing: bool,
	scope: Text_Scope,
	// One exact selector invocation in a supervised window.
	test_view, test_payload: rawptr,
	test_sel: NS.SEL,
}

text_screen :: proc(user: rawptr, r: rl.Rect) -> (ime.Rect,bool) {
	ws := (^Workspace)(user)
	if ws.app == nil || !ws.have_metrics {return {},false}
	when QUERY_FIXTURE {query_calls[1] += 1}
	return re.window_to_screen(ws.app.native,ws.metrics,r)
}

text_local :: proc(user: rawptr, pt: ime.Point) -> (rl.Point,bool) {
	ws := (^Workspace)(user)
	if ws.app == nil || !ws.have_metrics {return {},false}
	when QUERY_FIXTURE {query_calls[2] += 1}
	return re.screen_to_window(ws.app.native,ws.metrics,pt)
}

text_current :: proc(ws: ^Workspace, b: ^Pane_Box) -> bool {
	if b == nil || dec.blocked(&ws.st) || ws.closed || ws.failed || ws.app == nil || ws.frame.valid ||
	   !ws.have_metrics || ws.metrics_suspended || b.dead || !b.registered ||
	   ws.boxes[b.spec_index] != b {return false}
	if holding_mark(b) {return ws.text_client.owner == b && b.session_attached}
	if !b.focused || dec.focus(&ws.st) != ws.dec_keys[b.spec_index] {return false}
	h := &ws.app.host
	if !ws.published || ws.published_generation != h.hits_gen || !h.active || !h.hits_ok || !h.fchild_has || h.fchild != b.host_id || !sw.host_accepting(h) {return false}
	i := sw.find_rec(h,b.host_id)
	if i < 0 {return false}
	rec := &h.recs[i]
	if rec.user != b || !rec.has_tier || rec.tier == .Offscreen || !rec.has_placed ||
	   !rec.placed.visible || !rec.placed.focused || rec.placed.generation != h.hits_gen ||
	   rec.placed != b.placement {return false}
	#partial switch b.kind {
	case .Rich:
		return b.panel_ready && b.panel.focused && b.panel.vp_valid &&
		       b.panel.vp.metrics == ws.metrics && !b.panel.input_dead && !b.bridge.dead
	case .Code:
		return code_text_current(ws,b)
	case .Stream:
		return stream_text_current(b)
	}
	return false
}

request_text_detach :: proc(b: ^Pane_Box) {
	if !b.session_attached {return}
	b.ws.ime_pending_detach = true
	service_text_client(b.ws)
}

text_pinned :: proc(b: ^Pane_Box) -> bool {
	if b.kind == .Code {return code_ime.pinned(&b.ime)}
	if b.kind == .Stream {
		if b.stream == nil || !b.stream.open {return false}
		a := &b.stream.adapter
		return a.busy || a.session.pins != 0 || a.session.busy != 0
	}
	return b.bridge.in_delivery || b.bridge.session.pins != 0 || b.bridge.session.busy != 0 || b.panel.busy != 0
}

holding_mark :: proc(b: ^Pane_Box) -> bool {
	return b != nil && b.ime_held && pane_composing(b)
}

settle_pane_mark :: proc(b: ^Pane_Box) -> bool {
	if b == nil || !pane_composing(b) {return true}
	if text_pinned(b) {return false}
	#partial switch b.kind {
	case .Code:
		if !code_settle(b) {return false}
	case .Rich:
		if b.bridge_up {
			err, result := re.bridge_unmark(&b.bridge)
			if err != .None || result.err != .None {return false}
		} else if re.dispatch(&b.panel, {kind=.Unmark}).err != .None {
			return false
		}
		if b.panel.comp.active {return false}
	case .Stream:
		if !cn.embedded_commit(&b.stream.adapter) {return false}
	}
	b.ime_held = false
	return true
}

settle_mark :: proc(ws: ^Workspace) -> bool {
	return settle_pane_mark(ws.text_client.owner)
}

service_text_client :: proc(ws: ^Workspace) {
	c := &ws.text_client
	if c.servicing {return}
	c.servicing = true
	defer c.servicing = false
	if ws.app != nil {drain_pointer(ws,sw.now_ms(ws.app))}
	service_space(ws)
	service_retirements(ws)
	if ws.app == nil || ws.app.native.view == nil {return}
	old := c.owner
	if old != nil && old.dead {return}
	if old != nil && !pane_composing(old) {old.ime_held = false}
	if old != nil && (ws.closed || ws.failed || (!holding_mark(old) && (!old.focused || !ws.st.active))) {
		ws.ime_pending_detach = true
	}
	if ws.ime_pending_detach {
		if old != nil && text_pinned(old) {return}
		if old != nil && !ws.closed && !ws.failed && !settle_pane_mark(old) {
			ws.ime_pending_detach = false
			old.ime_held = true
			if old.kind == .Code {old.ime.revoked = false}
			if ws.st.active {
				_ = focus(ws, ws.dec_keys[old.spec_index], sw.now_ms(ws.app))
			}
			return
		}
		if old != nil && old.kind == .Code {
			code_ime.revoke(&old.ime)
			// Settle after routing closes and before releasing the binding.
			if !code_detach_session(old) {return}
			c.owner = nil
		} else if old != nil && old.kind == .Stream {
			if (ws.closed || ws.failed) && !settle_pane_mark(old) {_ = cn.embedded_cancel(&old.stream.adapter)}
			if !stream_detach_session(old) {return}
			if !old.focused {_ = cn.embedded_set_focus(&old.stream.adapter, false)}
			c.owner = nil
			if !ws.closed {sw.host_damage(&ws.app.host)}
		} else if old != nil {
			if text_pinned(old) {return}
			if !settle_pane_mark(old) && (ws.closed || ws.failed) {
				err, result := re.bridge_cancel(&old.bridge)
				if err != .None || result.err != .None {
					_ = re.dispatch(&old.panel, re.Event{kind=.Cancel})
					_ = re.bridge_sync(&old.bridge)
				}
				if !ws.closed {sw.host_damage(&ws.app.host)}
			}
			if text_pinned(old) || !rich_detach_session(old) {return}
			c.owner = nil
		}
		ws.ime_pending_detach = false
	}
	recovery_apply(ws)
	if ws.ime_pending_detach {return}
	if !ws.published || ws.closed || ws.failed || ws.frame.valid || ws.app.host.busy {return}
	b := box_of_key(ws,dec.focus(&ws.st))
	if b == nil || !b.focused || text_pinned(b) {return}
	if !(b.kind == .Rich && b.panel_ready || b.kind == .Code && b.code_ready ||
	     b.kind == .Stream && b.stream != nil && b.stream.open) {return}
	h := &ws.app.host
	i := sw.find_rec(h,b.host_id)
	if i < 0 || !h.hits_ok || !h.recs[i].has_placed {return}
	pl := h.recs[i].placed
	if !pl.visible || !pl.focused || pl.generation != h.hits_gen || !ws.have_metrics {return}
	if b.kind == .Stream {
		if pl != b.placement {
			b.placement = pl
			compute_bands(b,pl)
		}
		_ = stream_layout(b)
		if !text_current(ws,b) || c.owner != nil {return}
		view := rawptr(ws.app.native.view)
		if !pane_route_session(b) || ime.attach(view,&b.stream.adapter.session) != .None {
			fail(ws,.Component)
			return
		}
		c.owner, b.session_attached, ws.ime_registered = b,true,true
		return
	}
	if pl != b.placement || b.panel.vp.metrics != ws.metrics {
		b.placement = pl
		compute_bands(b,pl)
		if b.kind == .Rich && !rich_configure(b,pl) {return}
	}
	if b.kind == .Code && !dec.rect_empty(b.body_clip) && !code_layout_adapter(b,pl) {return}
	if !text_current(ws,b) {return}
	if b.kind == .Code {
		if c.owner == nil {code_attach(b)} else if c.owner == b {code_resync(b)}
		return
	}
	if !b.bridge_up {
		screen := re.Screen{user=ws,to_screen=text_screen,from_screen=text_local}
		if re.bridge_init(&b.bridge,&b.panel,screen,b.allocator) != .None {fail(ws,.Component);return}
		b.bridge_up = true
		b.bridge.clipboard = workspace_clipboard(b)
	}
	if c.owner == nil {
		if re.bridge_sync(&b.bridge) != .None || !pane_route_session(b) || ime.attach(rawptr(ws.app.native.view),&b.bridge.session) != .None {
			fail(ws,.Component)
			return
		}
		c.owner, b.session_attached, ws.ime_registered = b,true,true
	}
}
