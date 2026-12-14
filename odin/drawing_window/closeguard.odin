#+build darwin
package emaki_drawing_window

// Native close protection. A session-local forwarding proxy is installed as the window's
// delegate (answering windowShouldClose:, before Gekko's windowWillClose: ever runs) and as
// the application delegate (answering applicationShouldTerminate:). Both route through
// host_close_intent, so Cmd-W, Cmd-Q, the close button and a host request share one
// decision. Every other selector is forwarded to the delegate that was installed before
// (Gekko's window delegate, any application delegate), so their behavior is preserved.
//
// Ownership. The proxy is a +1 object owned by the Host. Gekko detaches its window delegate
// by setting the delegate to nil, which also drops the proxy from the window; the proxy is
// released only after the run returns (guard_release). The application delegate is
// restored in the close hook. The class is registered once per process and never disposed.
// Initialization fails if the protection cannot be installed.

import "base:intrinsics"
import "base:runtime"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"

foreign import objc_lib "system:objc"

@(default_calling_convention = "c")
foreign objc_lib {
	objc_getProtocol :: proc(name: cstring) -> rawptr ---
	class_addProtocol :: proc(cls: NS.Class, protocol: rawptr) -> bool ---
	class_respondsToSelector :: proc(cls: NS.Class, sel: NS.SEL) -> bool ---
	object_getClass :: proc(obj: rawptr) -> NS.Class ---
	sel_getName :: proc(sel: NS.SEL) -> cstring ---
}

GUARD_CLASS_NAME :: "EmakiDrawingWindowGuard"
NS_TERMINATE_CANCEL :: NS.UInteger(0)
NS_TERMINATE_NOW :: NS.UInteger(1)
ALERT_SECOND_BUTTON :: 1001 // NSAlertSecondButtonReturn
ALERT_THIRD_BUTTON :: 1002

Guard :: struct {
	proxy:         ^NS.Object, // owned (+1)
	app:           ^NS.Object, // borrowed NSApplication
	win_installed: bool,
	app_installed: bool,
}

@(private = "file")
g_guard_host: ^Host
@(private = "file")
g_guard_class: NS.Class
@(private = "file")
g_prev_win: ^NS.Object
@(private = "file")
g_prev_app: ^NS.Object

// ---- implementations ---------------------------------------------------------------------

imp_should_close :: proc "c" (self: ^NS.Object, _: NS.SEL, sender: ^NS.Object) -> bool {
	context = runtime.default_context()
	h := g_guard_host
	if h == nil {
		return true
	}
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	return host_close_intent(h)
}

imp_should_terminate :: proc "c" (self: ^NS.Object, _: NS.SEL, sender: ^NS.Object) -> NS.UInteger {
	context = runtime.default_context()
	h := g_guard_host
	if h == nil {
		return NS_TERMINATE_NOW // no session: nothing to unwind
	}
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	return terminate_reply(h)
}

// The answer to applicationShouldTerminate: for a session. NSTerminateNow makes AppKit call
// exit(0) from inside terminate:, skipping the GPU drain, host_close, host_destroy and the
// exit status of a failed run. Every quit while a session exists therefore cancels the
// termination and unwinds through window.run: a live clean session closes through
// host_close_intent (which may veto and ask), a failed, stopping or approved one simply
// (idempotently) requests the stop it already owes. Only the absence of a session answers
// NSTerminateNow.
terminate_reply :: proc(h: ^Host) -> NS.UInteger {
	if h == nil {
		return NS_TERMINATE_NOW
	}
	if h.close_approved || h.failed || h.lc.phase != .Live {
		host_request_close(h)
	} else {
		_ = host_close_intent(h)
	}
	return NS_TERMINATE_CANCEL
}

// Test seams over the file-private delegate bookkeeping: seed the globals as guard_install
// would, and report whether nothing is retained.
guard_seed :: proc(h: ^Host, prev_win, prev_app: ^NS.Object) {
	g_guard_host = h
	g_prev_win = prev_win
	g_prev_app = prev_app
}

guard_idle :: proc() -> bool {
	return g_guard_host == nil && g_prev_win == nil && g_prev_app == nil
}

// Application selectors go to the previous application delegate, all others to the previous
// window delegate.
forward_target :: proc "contextless" (sel: NS.SEL) -> ^NS.Object {
	name := string(sel_getName(sel))
	if len(name) >= 11 && name[:11] == "application" {
		return g_prev_app
	}
	return g_prev_win
}

imp_forward :: proc "c" (self: ^NS.Object, _: NS.SEL, sel: NS.SEL) -> ^NS.Object {
	return forward_target(sel)
}

imp_responds :: proc "c" (self: ^NS.Object, _: NS.SEL, sel: NS.SEL) -> bool {
	context = runtime.default_context()
	if class_respondsToSelector(object_getClass(self), sel) {
		return true
	}
	target := forward_target(sel)
	if target == nil {
		return false
	}
	return intrinsics.objc_send(bool, target, "respondsToSelector:", sel)
}

guard_class :: proc() -> NS.Class {
	if g_guard_class != nil {
		return g_guard_class
	}
	if ObjC.objc_lookUpClass(GUARD_CLASS_NAME) != nil {
		return nil // an unrelated class owns the name; never reuse it
	}
	cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), GUARD_CLASS_NAME, 0)
	if cls == nil {
		return nil
	}
	ok := bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("windowShouldClose:"), auto_cast imp_should_close, "B@:@"))
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("applicationShouldTerminate:"), auto_cast imp_should_terminate, "Q@:@")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("forwardingTargetForSelector:"), auto_cast imp_forward, "@@::")) && ok
	ok = bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("respondsToSelector:"), auto_cast imp_responds, "B@::")) && ok
	if !ok {
		ObjC.objc_disposeClassPair(cls)
		return nil
	}
	if proto := objc_getProtocol("NSWindowDelegate"); proto != nil {
		_ = class_addProtocol(cls, proto)
	}
	ObjC.objc_registerClassPair(cls)
	g_guard_class = cls
	return cls
}

// ---- install and remove ------------------------------------------------------------------

// Installs the proxy as the window and application delegate. Returns false (and leaves
// nothing installed) when any step fails.
guard_install :: proc(h: ^Host) -> bool {
	if h.native.window == nil || g_guard_host != nil {
		return false
	}
	cls := guard_class()
	if cls == nil {
		return false
	}
	proxy := intrinsics.objc_send(^NS.Object, (^NS.Object)(cls), "new")
	if proxy == nil {
		return false
	}
	h.guard.proxy = proxy
	win := (^NS.Object)(h.native.window)
	app := intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSApplication")), "sharedApplication")
	if app == nil {
		proxy->release()
		h.guard = {}
		return false
	}
	g_guard_host = h
	g_prev_win = intrinsics.objc_send(^NS.Object, win, "delegate")
	g_prev_app = intrinsics.objc_send(^NS.Object, app, "delegate")
	intrinsics.objc_send(nil, win, "setDelegate:", proxy)
	h.guard.win_installed = true
	intrinsics.objc_send(nil, app, "setDelegate:", proxy)
	h.guard.app = app
	h.guard.app_installed = true
	return true
}

// Restores the application delegate and, if the proxy is still the window's delegate, the
// previous one. Gekko's own detach already cleared the window delegate in the normal path.
guard_uninstall :: proc(h: ^Host) {
	if h.guard.app_installed && h.guard.app != nil {
		current := intrinsics.objc_send(^NS.Object, h.guard.app, "delegate")
		if current == h.guard.proxy {
			intrinsics.objc_send(nil, h.guard.app, "setDelegate:", g_prev_app)
		}
		h.guard.app_installed = false
	}
	if h.guard.win_installed && h.native.window != nil {
		win := (^NS.Object)(h.native.window)
		current := intrinsics.objc_send(^NS.Object, win, "delegate")
		if current == h.guard.proxy {
			intrinsics.objc_send(nil, win, "setDelegate:", g_prev_win)
		}
		h.guard.win_installed = false
	}
	if g_guard_host == h {
		g_guard_host = nil
		// The previous delegates are not ours to keep: Gekko releases its window delegate
		// right after the close hook, so a retained pointer would dangle.
		g_prev_win = nil
		g_prev_app = nil
	}
}

// Releases the proxy after the run returned and Gekko detached its delegates.
guard_release :: proc(h: ^Host) {
	if h.guard.win_installed || h.guard.app_installed {
		guard_uninstall(h)
	}
	if h.guard.proxy != nil {
		h.guard.proxy->release()
	}
	h.guard = {}
	if g_guard_host == h {
		g_guard_host = nil
		g_prev_win = nil
		g_prev_app = nil
	}
}

// ---- the decision alert ----------------------------------------------------------------------

alert_text :: proc(alert: ^NS.Object, message: bool, s: string) {
	str := ns_string(s)
	if str == nil {
		return
	}
	if message {
		intrinsics.objc_send(nil, alert, "setMessageText:", str)
	} else {
		intrinsics.objc_send(nil, alert, "setInformativeText:", str)
	}
	(^NS.Object)(str)->release()
}

alert_button :: proc(alert: ^NS.Object, title: string) {
	str := ns_string(title)
	if str == nil {
		return
	}
	_ = intrinsics.objc_send(^NS.Object, alert, "addButtonWithTitle:", str)
	(^NS.Object)(str)->release()
}

// Cancel (the default and first button), Discard and, only when authorized, Save. Called
// from the service tick, never from inside a callback of the host.
native_ask :: proc(h: ^Host, can_save: bool) -> Close_Choice {
	if h.headless {
		return .Cancel
	}
	NS.scoped_autoreleasepool()
	alert := intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSAlert")), "new")
	if alert == nil {
		return .Cancel
	}
	defer alert->release()
	alert_text(alert, true, "This drawing has unsaved changes.")
	if can_save {
		alert_text(alert, false, "Save them, discard them, or keep editing.")
	} else {
		alert_text(alert, false, "Discard them or keep editing. Nothing is written without an explicit Save.")
	}
	alert_button(alert, "Cancel")
	alert_button(alert, "Discard")
	if can_save {
		alert_button(alert, "Save")
	}
	r := intrinsics.objc_send(NS.Integer, alert, "runModal")
	switch r {
	case ALERT_SECOND_BUTTON:
		return .Discard
	case ALERT_THIRD_BUTTON:
		if can_save {
			return .Save
		}
	}
	return .Cancel
}
