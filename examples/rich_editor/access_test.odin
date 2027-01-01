#+test
#+build darwin
package main

import "base:intrinsics"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import va "../../odin/view_access"
import editor "../../odin/rich_editor"
import window "../../vendor/gekko/window"

@(private = "file")
Run :: struct {
	t: ^testing.T, // lifetime: the runner owns t through run_chrome_window.
	app: ^App,   // lifetime: the test owns the app through window close.
	turns, step, undo: int,
}

@(private = "file")
text_of :: proc(o: ^NS.Object) -> string {return string(intrinsics.objc_send(cstring, o, "UTF8String")) if o != nil else ""}

@(private = "file")
find :: proc(o: ^NS.Object, label: string) -> ^NS.Object {
	list := intrinsics.objc_send(^NS.Object, o, "accessibilityChildren")
	for i in 0 ..< intrinsics.objc_send(uint, list, "count") {
		x := intrinsics.objc_send(^NS.Object, list, "objectAtIndex:", i)
		if text_of(intrinsics.objc_send(^NS.Object, x, "accessibilityLabel")) == label {return x}
	}
	return nil
}

@(private = "file")
deliver :: proc(user: rawptr, w: ^window.Window) {
	r := (^Run)(user) // lifetime: the test keeps Run until run_chrome_window returns.
	r.turns += 1
	if r.turns > 20000 {testing.expect(r.t, false, "no progress"); window.request_close(w); return}
	g := find((^NS.Object)(window.native_view(w)), "Formatting toolbar")
	if g == nil {return}
	switch r.step {
	case 0:
		b := find(g, "Align center")
		r.undo = editor.state(&r.app.panel).history.undo
		if !testing.expect(r.t, b != nil && !intrinsics.objc_send(bool, b, "isAccessibilitySelected")) ||
		   !testing.expect(r.t, intrinsics.objc_send(bool, b, "accessibilityPerformPress")) {
			window.request_close(w)
			return
		}
		testing.expect_value(r.t, editor.state(&r.app.panel).history.undo, r.undo)
		r.step = 1
	case 1:
		if editor.state(&r.app.panel).history.undo != r.undo + 1 {return}
		if !intrinsics.objc_send(bool, find(g, "Align center"), "isAccessibilitySelected") {return}
		r.step = 2
		window.request_close(w)
	}
}

@(test)
toolbar_press_in_hidden_window :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	app, app_err := new(App)
	if !testing.expect(t, app_err == nil && app != nil) {return}
	defer free(app)
	if !testing.expect(t, start(app)) {return}
	defer testing.expect_value(t, editor.destroy(&app.panel), editor.Error.None)
	bar, bar_err := new(Toolbar)
	if !testing.expect(t, bar_err == nil && bar != nil) {return}
	defer free(bar)
	app.toolbar = bar
	r := Run{t = t, app = app}
	result, e := editor.run_chrome_window(&app.panel, {title = "Rich toolbar accessibility", width = 820, height = 720, unattended = true},
		{user = app, viewport = viewport, driver = {user = &r, deliver = deliver}}, chrome(app.toolbar))
	testing.expect(t, window.result_ok(result) && e == .None)
	testing.expect_value(t, r.step, 2)
	testing.expect(t, !va.is_open(&bar.access))
}
