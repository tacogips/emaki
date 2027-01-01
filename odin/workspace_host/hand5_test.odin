#+test
#+build darwin
package emaki_workspace_host

import "base:intrinsics"
import "core:testing"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"
import ime "../../vendor/gekko/ime"
import "../composer"
import cn "../composer/native"
import ed "../editor"
import sw "../strip_window"
import "./code_ime"

@(test)
selector_keeps_mark :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls, install_err := ime.install_new_class(intrinsics.objc_find_class("NSView"), "EmakiHand5PaneTextView")
	if !testing.expect_value(t, install_err, ime.Install_Error.None) {return}
	for kind in ([2]Kind{.Code, .Stream}) {
		ws: Workspace
		app: sw.App
		defer drop_pointer_fixture(t, &ws, &app)
		if !pointer_fixture(t, &ws, &app, kind) {return}
		b := ws.boxes[0]
		view := intrinsics.objc_send(^NS.Object, (^NS.Object)(cls), "new")
		if !testing.expect(t, view != nil) {return}
		defer view->release()

		if kind == .Code {
			if !compose_fixture(t, b) {return}
		} else {
			if !testing.expect(t, cn.embedded_set_focus(&b.stream.adapter, true)) {return}
		}

		defer if kind == .Code {code_ime.released(&b.ime)}

		// Drive Gekko's real selector delivery into the pane handler. The fixture
		// provides the owner and admission scope without a window or renderer.
		// lifetime: the pane owns the session and the test owns view until detach.
		session := pane_session(b)
		route := ime.Route {
			deliver = proc(user: rawptr, m: ime.Message) -> ime.Delivery {
				pane := binding_owner(user)
				code_client_edit(pane, pane.ime.session.view, m, code_ime.capture(&pane.ime))
				return .Handled
			},
		}
		if kind == .Stream {
			route.deliver = proc(user: rawptr, m: ime.Message) -> ime.Delivery {
				pane := adapter_owner(user)
				stream_client_edit(pane, pane.stream.adapter.session.view, m)
				return .Handled
			}
			route.snapshot = proc(user: rawptr) -> (ime.View, bool) {return cn.embedded_snapshot((^cn.Adapter)(user))}
		}
		if !testing.expect_value(t, ime.session_set_route(session, route), ime.Error.None) {return}
		if !testing.expect_value(t, ime.attach(view, session), ime.Attach_Error.None) {return}
		defer testing.expect_value(t, ime.detach(view), ime.Error.None)
		ws.text_client.owner, b.session_attached, b.ime_held = b, true, true
		defer {
			ws.text_client.owner = nil
			b.session_attached, b.ime_held = false, false
		}
		if kind == .Code {
			if !testing.expect_value(t, code_ime.mark(&b.ime, code_ime.capture(&b.ime), "かな", {0, 1}, ime.MISSING), code_ime.Refusal.None) {return}
		} else {
			if !testing.expect_value(t, cn.embedded_mark(&b.stream.adapter, "かな", {0, 1}, ime.MISSING), cn.Edit_Outcome.Applied) {return}
		}
		if !testing.expect(t, pane_composing(b) && text_current(&ws, b)) {return}

		(^AK.TextInputClient)(view)->doCommandBySelector(intrinsics.objc_find_selector("selectAll:"))
		testing.expectf(t, pane_composing(b), "%v keeps the mark", kind)
		if kind == .Code {
			testing.expect_value(t, ed.engine_text(&b.eng), "")
		} else {
			testing.expect_value(t, composer.controller_draft(&b.stream.controller), "")
		}
	}
}
