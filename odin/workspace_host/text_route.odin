#+build darwin
package emaki_workspace_host

// The text client route of the three panes that edit text. Gekko implements
// NSTextInputClient; this file decides whether a pane may take a message, holds the
// window scope and the pane pin around it, and applies it to the pane's editor.

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import ime "../../vendor/gekko/ime"
import win "../../vendor/gekko/window"
import sw "../strip_window"
import re "../rich_editor"
import cn "../composer/native"
import dec "./decision"
import "./code_ime"

// What one outermost delivery holds open until it settles.
Text_Scope :: struct {
	window: ^win.Window, // nil while nothing is open
	pinned: ^Pane_Box, // the pane this delivery pinned
	code: code_ime.Scope, // the Code publication the message was admitted against
}

@(private)
pane_session :: proc(b: ^Pane_Box) -> ^ime.Session {
	#partial switch b.kind {
	case .Code:
		return &b.ime.session
	case .Stream:
		return &b.stream.adapter.session
	}
	return &b.bridge.session
}

// The session's user differs by pane, so each pane kind gets its own procedures.
@(private)
pane_route :: proc($box: proc(user: rawptr) -> ^Pane_Box) -> ime.Route {
	return ime.Route {
		permit = proc(user: rawptr, kind: ime.Message_Kind) -> bool {return pane_permit(box(user), kind)},
		deliver = proc(user: rawptr, m: ime.Message) -> ime.Delivery {return pane_deliver(box(user), m)},
		settled = proc(user: rawptr) {pane_settled(box(user))},
		snapshot = nil,
	}
}

@(private)
bridge_owner :: proc(user: rawptr) -> ^Pane_Box {
	return container_of((^re.Bridge)(user), Pane_Box, "bridge")
}

@(private)
binding_owner :: proc(user: rawptr) -> ^Pane_Box {
	return (^Pane_Box)((^code_ime.Binding)(user).owner)
}

@(private)
adapter_owner :: proc(user: rawptr) -> ^Pane_Box {
	return (^Pane_Box)((^cn.Adapter)(user).user)
}

// Routes the pane's idle, unbound session. The caller attaches it next.
@(private)
pane_route_session :: proc(b: ^Pane_Box) -> bool {
	route: ime.Route
	#partial switch b.kind {
	case .Code:
		route = pane_route(binding_owner)
	case .Stream:
		route = pane_route(adapter_owner)
		// The stream session keeps no document of its own.
		route.snapshot = proc(user: rawptr) -> (ime.View, bool) {return cn.embedded_snapshot((^cn.Adapter)(user))}
	case:
		route = pane_route(bridge_owner)
		route.snapshot = re.bridge_snapshot
	}
	return ime.session_set_route(pane_session(b), route) == .None
}

// A supervised window admits one exact invocation, named by view and message.
@(private = "file")
client_admits :: proc(app: ^sw.App, view: rawptr, kind: ime.Message_Kind) -> bool {
	if !sw.native_unscripted(app) {return true}
	c := &(^Workspace)(app.cfg.user).text_client
	want: ime.Message_Kind
	switch c.test_sel {
	case intrinsics.objc_find_selector("insertText:replacementRange:"):
		want = .Insert
	case intrinsics.objc_find_selector("setMarkedText:selectedRange:replacementRange:"):
		want = .Mark
	case intrinsics.objc_find_selector("unmarkText"):
		want = .Unmark
	case intrinsics.objc_find_selector("cancelOperation:"):
		want = .Cancel
	case intrinsics.objc_find_selector("doCommandBySelector:"):
		want = .Command
	case:
		return false
	}
	// Gekko reports cancelOperation: forwarded as a command selector as a cancel.
	forwarded_cancel := want == .Command && kind == .Cancel
	if c.test_view != view || want != kind && !forwarded_cancel {return false}
	c.test_sel, c.test_view, c.test_payload = nil, nil, nil
	return true
}

@(private = "file")
pane_permit :: proc(b: ^Pane_Box, kind: ime.Message_Kind) -> bool {
	session := pane_session(b)
	view := session.view
	w := win.bound_window(view)
	if w == nil || w.user == nil {return false}
	if w.stopped {
		// A late edit can owe a discard while the closing pane still owns its mark.
		// Gekko's detach consumes this hold, the debt, and any mark in one notification.
		if kind == .Insert || kind == .Mark {ime.discard_hold(session)}
		return false
	}
	context = w.ctx
	app := (^sw.App)(w.user)
	if kind == .Query {
		if client_owner(w, view) != b {return false}
		when QUERY_FIXTURE {query_calls[0] += 1}
		return true
	}
	c := &b.ws.text_client
	if c.scope.window == nil {
		if client_scope(view) == nil {return false}
		c.scope = {window = w}
	}
	if !client_admits(app, view, kind) || client_owner(w, view) != b || app.host.busy || dec.blocked(&b.ws.st) {
		return false
	}
	if !holding_mark(b) && !b.ws.st.panes[b.spec_index].ime_pinned {
		_ = dec.apply(&b.ws.st, .imeBegin, b.ws.dec_keys[b.spec_index], 1, 0, 0)
		if !b.ws.st.panes[b.spec_index].ime_pinned {return false}
		c.scope.pinned = b
	}
	if b.kind == .Code {c.scope.code = code_ime.capture(&b.ime)}
	return true
}

@(private = "file")
pane_deliver :: proc(b: ^Pane_Box, m: ime.Message) -> ime.Delivery {
	ws := b.ws
	session := pane_session(b)
	view := session.view
	w := win.bound_window(view)
	if w == nil {return .Refused}
	context = w.ctx
	// Conversion runs foreign code. Never deliver to a registration that lost the view.
	if ws.text_client.owner != b || ws.ime_pending_detach || !text_current(ws, b) ||
	   ime.bound_session(view) != session {
		return .Refused
	}
	#partial switch b.kind {
	case .Code:
		code_client_edit(b, view, m, ws.text_client.scope.code)
	case .Stream:
		stream_client_edit(b, view, m)
	case:
		rich_client_edit(b, view, m)
	}
	return .Handled
}

// Runs once after the outermost message, key event or refusal.
@(private = "file")
pane_settled :: proc(b: ^Pane_Box) {
	c := &b.ws.text_client
	scope := c.scope
	if scope.window == nil {return}
	context = scope.window.ctx
	if p := scope.pinned; p != nil {
		record_release(p, dec.apply(&p.ws.st, .imeEnd, p.ws.dec_keys[p.spec_index], 0, 0, 0))
	}
	last := pane_session(b).last
	if last == .Allocation || last == .Native {fail(b.ws, .Component)}
	c.scope = {}
	client_exit(scope.window)
}

// An unhandled selector goes on to the next responder.
@(private)
forward_command :: proc(view: rawptr, selector: rawptr) {
	next := intrinsics.objc_send(^NS.Object, (^NS.Object)(view), "nextResponder")
	if next != nil {intrinsics.objc_send(nil, next, "doCommandBySelector:", NS.SEL(selector))}
}

@(private = "file")
rich_client_edit :: proc(b: ^Pane_Box, view: rawptr, m: ime.Message) {
	br := &b.bridge
	err: ime.Error
	result: re.Result
	switch m.kind {
	case .Mark:
		err, result = re.bridge_mark(br, m.text, m.selected, m.replacement)
	case .Insert:
		err, result = re.bridge_insert(br, m.text, m.replacement)
	case .Unmark:
		err, result = re.bridge_unmark(br)
	case .Cancel, .Command:
		cancel := m.kind == .Cancel
		if cancel && ime.has_marked_text(&br.session) {
			err, result = re.bridge_cancel(br)
			break
		}
		handled: bool
		handled, result = re.bridge_do_command(br, m.selector, cancel)
		err = br.session.last
		if !handled && err == .None {forward_command(view, m.selector)}
	case .Query:
		return
	}
	br.session.last = err
	if err == .Allocation || err == .Native || result.err == .Allocation || result.err == .Native || result.err == .Overflow {
		fail(b.ws, .Component)
		return
	}
	lasso_yield(b)
	if result.redraw || result.changed || result.selection_changed {sw.host_damage(&b.ws.app.host)}
}
