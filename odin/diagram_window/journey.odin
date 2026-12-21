#+build darwin
package emaki_diagram_window

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import "core:fmt"
import "core:os"
import dg "../diagram"
import window "../../vendor/gekko/window"

JOURNEY_FIXTURE :: `{"k":"doc","v":1,"id":"zoom-journey","title":"Zoom","libraries":["flowchart"]}` + "\n" + `{"k":"el","id":"red","shape":"flowchart/rect","x":210,"y":170,"w":100,"h":80,"z":"a","style":{"fill":"#ff0000","strokeWidth":0}}` + "\n" + `{"k":"el","id":"blue","shape":"flowchart/rect","x":620,"y":395,"w":90,"h":60,"z":"b","style":{"fill":"#0000ff","strokeWidth":0}}` + "\n"

Journey_Phase :: enum u8 { Initial, Pan, Zoom, Reverse, Fit, Done, Failed }
Journey :: struct {
	scratch: string,
	phase: Journey_Phase,
	start_ns: i64,
	info: window.Capture_Info,
	phase_at_capture: Journey_Phase,
	slot_inc: u64,
	generation: u64,
	camera: dg.Diagram_Camera,
	metrics: window.Metrics,
	committed, completed, armed: bool,
	receipts: int,
	images: [int(Journey_Phase.Done)]window.Capture_Image,
}

// Notifications are synchronous on the AppKit thread. Observe window.run through close.
journey_observer: ^NS.Object
journey_focus_transition: bool
journey_note :: proc "c" (self: ^NS.Object, sel: NS.SEL, note: ^NS.Notification) {
	journey_focus_transition = true
}
journey_witness_install :: proc() -> bool {
	journey_focus_transition = false
	cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), "EmakiJourneyFocusWitness", 0)
	if cls == nil {
		return false
	}
	if !bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("focusChanged:"), auto_cast journey_note, "v@:@")) {
		ObjC.objc_disposeClassPair(cls)
		return false
	}
	ObjC.objc_registerClassPair(cls)
	journey_observer = intrinsics.objc_send(^NS.Object, intrinsics.objc_send(^NS.Object, (^NS.Object)(cls), "alloc"), "init")
	center := intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSNotificationCenter")), "defaultCenter")
	if journey_observer == nil || center == nil {
		return false
	}
	names := [2]cstring{"NSApplicationDidBecomeActiveNotification", "NSWindowDidBecomeKeyNotification"}
	for name in names {
		n := intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSString")), "stringWithUTF8String:", name)
		if n == nil {
			journey_witness_remove()
			return false
		}
		intrinsics.objc_send(nil, center, "addObserver:selector:name:object:", journey_observer, ObjC.sel_registerName("focusChanged:"), n, (^NS.Object)(nil))
	}
	return true
}
journey_witness_remove :: proc() {
	if journey_observer == nil {
		return
	}
	center := intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSNotificationCenter")), "defaultCenter")
	intrinsics.objc_send(nil, center, "removeObserver:", journey_observer)
	intrinsics.objc_send(nil, journey_observer, "release")
	journey_observer = nil
}

journey_begin :: proc(h: ^Host) {
	h.journey.phase = .Initial
	h.journey.start_ns = now_ns()
}

journey_disposition :: proc(user: rawptr, sequence: u32, committed: bool) {
	h := (^Host)(user)
	if h.mode != .Journey || h.journey.info.id == 0 || h.journey.info.sequence != sequence {
		return
	}
	if !committed {
		journey_fail(h, "journey frame abandoned")
		return
	}
	h.journey.committed = true
}

journey_window_state :: proc(h: ^Host) -> (safe, visible: bool) {
	application := intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSApplication")), "sharedApplication")
	nw := (^NS.Object)(window.native_window(h.win))
	if application == nil || nw == nil {
		return false, false
	}
	active := intrinsics.objc_send(bool, application, "isActive")
	key := intrinsics.objc_send(^NS.Object, application, "keyWindow") != nil || intrinsics.objc_send(bool, nw, "isKeyWindow")
	visible = intrinsics.objc_send(bool, nw, "isVisible") && (u64(intrinsics.objc_send(NS.UInteger, nw, "occlusionState")) & 2) != 0
	return !active && !key && !journey_focus_transition, visible
}

// Marks the journey failed, then latches the host failure.
journey_fail :: proc(h: ^Host, msg: string) {
	h.journey.phase = .Failed
	fail(h, msg)
}

journey_tick :: proc(h: ^Host) {
	j := &h.journey
	if j.phase == .Done || j.phase == .Failed {
		return
	}
	safe, visible := journey_window_state(h)
	if !safe {
		journey_fail(h, "journey window activated or became key")
		return
	}
	if now_ns() - j.start_ns > SMOKE_WATCHDOG_NS {
		journey_fail(h, "zoom journey watchdog expired")
		return
	}
	if j.info.id == 0 || !j.committed || !j.completed {
		return
	}
	status := window.poll_frame_capture(h.win, j.info.id)
	if status == .Pending {
		return
	}
	if status != .Ready {
		journey_fail(h, "journey capture failed")
		return
	}
	// AppKit can report occlusion before the first window ordering settles.
	// Retain the ready frame and focus witness until visibility or the watchdog.
	if !visible {
		return
	}
	image, taken := window.take_frame_capture(h.win, j.info.id, h.allocator)
	if taken != .Ok {
		journey_fail(h, "journey capture take failed")
		return
	}
	if image.info != j.info || len(image.bgra) != image.info.width * image.info.height * 4 {
		delete(image.bgra, h.allocator)
		journey_fail(h, "journey capture metadata mismatch")
		return
	}
	name := fmt.tprintf("%s/%v.bgra", j.scratch, j.phase)
	if err := os.write_entire_file(name, image.bgra); err != nil {
		delete(image.bgra, h.allocator)
		journey_fail(h, "journey pixel export failed")
		return
	}
	record := fmt.tprintf("phase=%v sequence=%v generation=%v width=%v height=%v camera=%v metrics=%v\n", j.phase, image.info.sequence, j.generation, image.info.width, image.info.height, j.camera, j.metrics)
	if err := os.write_entire_file_from_string(fmt.tprintf("%s/%v.txt", j.scratch, j.phase), record); err != nil {
		delete(image.bgra, h.allocator)
		journey_fail(h, "journey record export failed")
		return
	}
	j.images[int(j.phase)] = image
	j.info = {}
	j.committed = false
	j.completed = false
	if j.phase == .Fit {
		j.phase = .Done
		window.request_close(h.win)
		return
	}
	j.phase = Journey_Phase(int(j.phase) + 1)
	j.armed = true
	j.receipts = 0
	ok := false
	#partial switch j.phase {
	case .Pan:
		at := [2]f64{480, 320}
		_, ok = window.send_synthetic_scroll(h.win, 20, -40, &at)
	case .Zoom, .Reverse:
		at := [2]f64{220, 230}
		delta: i32 = 20
		if j.phase == .Reverse {
			delta = -20
		}
		_, ok = window.send_synthetic_scroll(h.win, delta, 0, &at, {.Command})
	case .Fit:
		ok = window.send_synthetic_key(h.win, .Down, FIT_KEY_CODE, "0")
	case:
	}
	j.armed = false
	if !ok || j.receipts != 1 {
		journey_fail(h, "journey input rejected")
		return
	}
}

// The terminal witness is evaluated after window.run has drained the host slots.
journey_verdict :: proc(h: ^Host, result: window.Result) -> bool {
	occupied := lc_occupied(&h.lc)
	ok := h.journey.phase == .Done && !journey_focus_transition &&
		window.result_ok(result) && result.reason == .Requested &&
		h.io_calls == 0 && !h.fs.has_path && occupied == 0 &&
		h.frame_errors == 0 && h.lc.created == h.lc.released && !h.failed && !h.leaked
	fmt.printfln("diagram-window: journey terminal phase=%v focus_changed=%v reason=%v result_ok=%v failure=%v gpu_submitted=%d gpu_finished=%d gpu_failed=%d io_calls=%d has_path=%v occupied=%d frame_errors=%d created=%d released=%d host_failed=%v leaked=%v verdict=%v",
		h.journey.phase, journey_focus_transition, result.reason, window.result_ok(result), result.failure,
		result.gpu.submitted, result.gpu.finished, result.gpu.failed,
		h.io_calls, h.fs.has_path, occupied, h.frame_errors, h.lc.created, h.lc.released, h.failed, h.leaked, ok)
	return ok
}
