#+build darwin
#+test
package main

// A window for the native fixtures: borderless, never ordered, with the view as its first
// responder, which is where performKeyEquivalent: and the input method look.

import "base:intrinsics"
import "core:testing"
import NS "core:sys/darwin/Foundation"

test_window :: proc(t: ^testing.T, view: rawptr) -> rawptr {
	raw := intrinsics.objc_send(rawptr, (^NS.Object)(intrinsics.objc_find_class("NSWindow")), "alloc")
	win := intrinsics.objc_send(rawptr, (^NS.Object)(raw), "initWithContentRect:styleMask:backing:defer:", NS.Rect{{0, 0}, {360, 200}}, NS.UInteger(0), NS.UInteger(2), NS.BOOL(false))
	intrinsics.objc_send(nil, (^NS.Object)(win), "setReleasedWhenClosed:", NS.BOOL(false))
	content := intrinsics.objc_send(rawptr, (^NS.Object)(win), "contentView")
	intrinsics.objc_send(nil, (^NS.Object)(content), "addSubview:", view)
	testing.expect(t, intrinsics.objc_send(bool, (^NS.Object)(win), "makeFirstResponder:", view), "the view takes first responder")
	return win
}

test_window_close :: proc(win: rawptr) {
	content := intrinsics.objc_send(rawptr, (^NS.Object)(win), "contentView")
	subs := intrinsics.objc_send(rawptr, (^NS.Object)(content), "subviews")
	for intrinsics.objc_send(NS.UInteger, (^NS.Object)(subs), "count") > 0 {
		view := intrinsics.objc_send(rawptr, (^NS.Object)(subs), "objectAtIndex:", NS.UInteger(0))
		intrinsics.objc_send(nil, (^NS.Object)(view), "removeFromSuperview")
		subs = intrinsics.objc_send(rawptr, (^NS.Object)(content), "subviews")
	}
	intrinsics.objc_send(nil, (^NS.Object)(win), "close")
	intrinsics.objc_send(nil, (^NS.Object)(win), "release")
}
