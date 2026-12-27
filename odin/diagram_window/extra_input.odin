#+build darwin
package emaki_diagram_window

// Middle button pan and pinch zoom. Gekko's view class handles the left button and the wheel
// only, so the window configuration names an installer that adds the remaining selectors to
// this window's own view subclass. Gekko decodes the native event; the host sees the same
// Pointer value as for the left button.

import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import AK "vendor:darwin/AppKit"
import window "../../vendor/gekko/window"

MIDDLE_BUTTON :: 2

// Class_Installer. False rejects the class and the window does not open.
install_extra_input :: proc(cls: NS.Class) -> bool {
	for name in ([4]cstring{"otherMouseDown:", "otherMouseDragged:", "otherMouseUp:", "magnifyWithEvent:"}) {
		if !bool(ObjC.class_addMethod(cls, ObjC.sel_registerName(name), auto_cast extra_selector, "v@:@")) {
			return false
		}
	}
	return true
}

@(private = "file")
extra_selector :: proc "c" (self: rawptr, sel: NS.SEL, event: rawptr) {
	w := window.bound_window(self) // nil once the window is unbound
	if w == nil || w.user == nil || event == nil {
		return
	}
	context = w.ctx
	if !window.dispatch_begin(w) {
		return
	}
	defer window.dispatch_end(w)
	NS.scoped_autoreleasepool()
	h := (^Host)(w.user) // lifetime: owned by run_host, freed after window.run returns
	view := window.native_view(w)
	in_ := window.responder_input(w, view, sel, event)
	#partial switch in_.kind {
	case .Pointer:
		if in_.button == MIDDLE_BUTTON {
			host_button(h, .Middle, in_.pointer)
		}
	case .Magnify:
		if x, y, ok := window.event_point(view, (^AK.Event)(event)); ok {
			host_pinch(h, x, y, in_.magnification)
		}
	}
}

host_pinch :: proc(h: ^Host, x, y, magnification: f64) {
	if !host_accepting(h) {
		return
	}
	if (h.mode == .Smoke || h.mode == .Journey) && h.win != nil {
		return // a self-driving run sends no pinch: a native one must not alter the canvas
	}
	pinch, ok := plan_pinch(x, y, magnification)
	if !ok {
		return
	}
	_ = dispatch(h, pinch)
}
