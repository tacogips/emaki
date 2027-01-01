#+build darwin
package emaki_modal_focus

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"

foreign import appkit_lib "system:AppKit.framework"

// Referencing an AppKit symbol keeps the framework linked for the class lookups.
@(private, default_calling_convention = "c")
foreign appkit_lib {
	NSApplicationMain :: proc(argc: i32, argv: [^]cstring) -> i32 ---
}

@(private)
Id :: ^NS.Object

@(private)
facts :: proc(app, window, view: Id) -> (f: Facts) {
	f.active = intrinsics.objc_send(bool, app, "isActive")
	f.visible = intrinsics.objc_send(bool, window, "isVisible")
	if key := intrinsics.objc_send(Id, app, "keyWindow"); key == window {
		f.key = .Ours
	} else if key != nil && intrinsics.objc_send(bool, key, "isVisible") {
		f.key = .Other
	}
	f.responder = intrinsics.objc_send(Id, window, "firstResponder") == view
	own := intrinsics.objc_send(Id, view, "inputContext")
	class := (Id)(intrinsics.objc_find_class("NSTextInputContext"))
	f.input = own == nil || intrinsics.objc_send(Id, class, "currentInputContext") == own
	return
}

// Returns the keyboard to view. Call it on the main thread after the question has closed,
// when the view holds no marked text. It never activates the application and never takes the
// keyboard from another visible window.
// lifetime: the caller owns window and view through the call.
restore :: proc(window, view: rawptr) -> Outcome {
	if NSApplicationMain == nil || window == nil || view == nil || !bool(NS.Thread.isMainThreadStatic()) {return .Failed}
	NS.scoped_autoreleasepool()
	app := intrinsics.objc_send(Id, (Id)(intrinsics.objc_find_class("NSApplication")), "sharedApplication")
	if app == nil {return .Failed}
	w, v := Id(window), Id(view)
	p := plan(facts(app, w, v))
	if p.make_key {intrinsics.objc_send(nil, w, "makeKeyWindow")}
	if p.seat {
		intrinsics.objc_send(bool, w, "makeFirstResponder:", Id(nil))
		if !intrinsics.objc_send(bool, w, "makeFirstResponder:", v) ||
		   intrinsics.objc_send(Id, w, "firstResponder") != v {return .Failed}
	}
	return p.outcome
}
