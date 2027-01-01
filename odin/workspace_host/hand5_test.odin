#+test
#+build darwin
package emaki_workspace_host

import "base:intrinsics"
import "core:testing"
import kana "../key_rules/test_event"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"
import ime "../../vendor/gekko/ime"
import "../composer"
import cn "../composer/native"
import ed "../editor"
import dh "../document_host"
import sw "../strip_window"
import sh "../stream_history"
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

_ :: kana.Answers
_ :: sh.Pos
_ :: dh.Host

when #config(ODIN_TEST_INLINE, false) {

@(private = "file")
kana_workspace_key :: proc(app: ^sw.App, code: u16, typed: string) -> bool {
	plain := NS.String.alloc()->initWithOdinString(typed)
	assert(plain != nil)
	defer plain->release()
	answers: kana.Answers
	event := kana.event(&answers, code, plain)
	defer kana.dispose(event)
	return workspace_key(nil, app, {kind = .Down, key_code = code, event = auto_cast event})
}

@(test)
kana_vim_commands :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !hop_fixture(t, &ws, &app, "ab cd ま ef") {return}
	app.cfg.user = &ws
	b := ws.boxes[0]
	e := &b.eng
	if !testing.expect_value(t, ed.engine_set_vim_enabled(e, true), ed.Error.None) {return}
	testing.expect(t, kana_workspace_key(&app, 13, "て"))
	testing.expect_value(t, ed.engine_selection(e).head, uint(3))
	testing.expect(t, kana_workspace_key(&app, 44, "め"))
	testing.expect(t, kana_workspace_key(&app, 38, "ま"))
	snap, _ := ed.engine_vim_snapshot(e)
	testing.expect_value(t, snap.prompt_text, "ま")
	testing.expect(t, sw.host_key(&app.host, {code = 53}, 2))
	ed.engine_set_selection(e, {0, 0})
	testing.expect(t, sw.host_key(&app.host, HOP_KEY_IN, 3))
	testing.expect(t, kana_workspace_key(&app, 0, "ち"))
	testing.expect_value(t, ed.engine_selection(e).head, uint(3))
}


@(test)
kana_stream_commands :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !pointer_fixture(t, &ws, &app, .Stream) {return}
	app.cfg.user = &ws
	b := ws.boxes[0]
	a := &b.stream.adapter
	id, err := stream_start(&ws, ws.dec_keys[0])
	if !testing.expect_value(t, err, Error.None) {return}
	applied, _ := stream_append(&ws, ws.dec_keys[0], id, "ab cd ま ef")
	testing.expect(t, applied)
	done, _ := stream_finish(&ws, ws.dec_keys[0], id)
	testing.expect(t, done)
	if !testing.expect(t, stream_layout(b) && cn.embedded_prepare(a)) {return}
	sh.place(&a.history, {}, false)
	for row in ([?]struct {code: u16, typed: string}{{13, "て"}, {44, "め"}, {38, "ま"}}) {
		testing.expect(t, kana_workspace_key(&app, row.code, row.typed))
		testing.expect_value(t, a.history.head, sh.Pos{0, 3})
	}
	testing.expect_value(t, string(a.history_vim.ctl.prompt_buf[:]), "ま")
	testing.expect(t, sw.host_key(&app.host, {code = 36}, 2))
	sh.place(&a.history, {}, false)
	testing.expect(t, sw.host_key(&app.host, HOP_KEY_IN, 3))
	testing.expect(t, cn.history_hop_active(a))
	testing.expect(t, kana_workspace_key(&app, 0, "ち"))
	testing.expect_value(t, a.history.head, sh.Pos{0, 3})
}

@(test)
kana_reader_commands :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !pointer_fixture(t, &ws, &app, .Document) {return}
	app.cfg.user = &ws
	b := ws.boxes[0]
	testing.expect(t, kana_workspace_key(&app, 13, "て"))
	snap, _ := dh.snapshot(&b.doc_host)
	testing.expect_value(t, snap.selection.head, uint(7))
	_ = dh.set_selection16(&b.doc_host, {0, 0}, false)
	testing.expect(t, document_key(b, {code = 38, shortcut = 'j', mods = {.Command}}).handled)
	testing.expect(t, kana_workspace_key(&app, 0, "ち"))
	snap, _ = dh.snapshot(&b.doc_host)
	testing.expect_value(t, snap.selection.head, uint(7))
}

}
