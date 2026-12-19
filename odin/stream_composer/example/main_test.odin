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
	// Phase 8 is the final geometry case; it completes the probe by
	// advancing to 9 and requesting close. Only phase 9 is terminal.
	h := Host{phase = 9}
	testing.expect(t, advance(&h))
	testing.expect_value(t, h.phase, 9)
	testing.expect(t, advance(&h))
	testing.expect_value(t, h.phase, 9)
}

@(test)
resize_wait_requires_target_metrics :: proc(t: ^testing.T) {
	// Exact target and sub-half-point snap reach; stale pre-resize metrics,
	// single-axis misses and the zero baseline do not.
	testing.expect(t,resize_reached(460,681,460,681))
	testing.expect(t,resize_reached(460.4,680.6,460,681))
	testing.expect(t,resize_reached(459.6,681.4,460,681))
	testing.expect(t,!resize_reached(520,721,460,681))
	testing.expect(t,!resize_reached(460,721,460,681))
	testing.expect(t,!resize_reached(520,681,460,681))
	testing.expect(t,!resize_reached(0,0,460,681))
	testing.expect(t,!resize_reached(460.6,681,460,681))
	h := Host{}
	testing.expect(t,!h.await_resize)
	h.await_resize = true
	h.seen_w,h.seen_h = 520,721
	h.resize_w,h.resize_h = 460,681
	testing.expect(t,!resize_reached(h.seen_w,h.seen_h,h.resize_w,h.resize_h))
	h.seen_w,h.seen_h = 460,681
	testing.expect(t,resize_reached(h.seen_w,h.seen_h,h.resize_w,h.resize_h))
}

@(test)
restore_frame_wait_and_completed_probe :: proc(t: ^testing.T) {
	// Phase 8 keeps requesting a display until a frame presented after
	// the restore point; other phases never wait on the restore sequence.
	h := Host{phase=8, shown=9, restore_sequence=11, presented_sequence=11}
	testing.expect(t, awaiting_restore_frame(&h))
	h.presented_sequence = 10
	testing.expect(t, awaiting_restore_frame(&h))
	h.presented_sequence = 12
	testing.expect(t, !awaiting_restore_frame(&h))
	h.phase = 7
	h.presented_sequence = 11
	testing.expect(t, !awaiting_restore_frame(&h))
	// Only the phase-8 case itself completes the probe.
	h.phase = 8
	testing.expect(t, !probe_complete(&h))
	h.phase = 9
	testing.expect(t, probe_complete(&h))
}

@(test)
restored_viewport_requires_new_frame :: proc(t: ^testing.T) {
	h := Host{phase=8, shown=9, restore_sequence=9, presented_sequence=9}
	testing.expect(t, !ready_to_advance(&h))
	h.presented_sequence = 10
	testing.expect(t, ready_to_advance(&h))
}
