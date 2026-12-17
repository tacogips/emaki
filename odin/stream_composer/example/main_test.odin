#+test
package main

import "core:testing"
import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import AK "vendor:darwin/AppKit"

foreground_calls: int
foreground_ignore: bool

record_foreground :: proc "c" (_: rawptr, _: NS.SEL, ignore: bool) {
	foreground_calls += 1
	foreground_ignore = ignore
}

@(test)
foreground_request_explicitly_ignores_other_apps :: proc(t: ^testing.T) {
	cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), "EmakiForegroundProbe", 0)
	if !testing.expect(t, cls != nil) {return}
	if !testing.expect(t, bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("activateIgnoringOtherApps:"), auto_cast record_foreground, "v@:B"))) {return}
	ObjC.objc_registerClassPair(cls)
	object := intrinsics.objc_send(^NS.Object, (^NS.Object)(cls), "new")
	defer object->release()
	foreground_calls = 0
	foreground_ignore = false
	request_foreground((^AK.Application)(object))
	testing.expect_value(t, foreground_calls, 1)
	testing.expect(t, foreground_ignore)
}

@(test)
activation_retries_remain_available_after_focus_loss :: proc(t: ^testing.T) {
	for tick in 0..=300 {
		testing.expect_value(t, activation_retry_due(tick), tick > 0 && tick % 30 == 0)
	}
}

@(test)
completed_probe_is_terminal :: proc(t: ^testing.T) {
	h := Host{phase = 7}
	testing.expect(t, advance(&h))
	testing.expect_value(t, h.phase, 7)
	testing.expect(t, advance(&h))
	testing.expect_value(t, h.phase, 7)
}

@(test)
restored_viewport_requires_new_frame :: proc(t: ^testing.T) {
	h := Host{phase=6, shown=8, restore_sequence=9, presented_sequence=9}
	testing.expect(t, !ready_to_advance(&h))
	h.presented_sequence = 10
	testing.expect(t, ready_to_advance(&h))
}
