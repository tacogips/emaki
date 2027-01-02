#+build darwin
package rich_editor

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import window "../../vendor/gekko/window"

// Native test fixture for finite reading sessions. It acts on the exact owned,
// invisible native window at a safe unattended service point (depth zero, outside
// draw), after a handler has returned and before the next credit is spent. The
// window is borrowed from the host; it is never found by title, key window or
// enumeration. The installer exists only in a build with
// -define:EMAKI_TEST_SERVICE_POINT=true; production never installs a fixture.
TEST_SERVICE_POINT :: #config(EMAKI_TEST_SERVICE_POINT, false)

Service_Point_Action :: enum {
	None,
	Resize,
	Close,
}

Service_Point_Fixture :: struct {
	action:             Service_Point_Action,
	after_keys:         u32, // act once the handler for this many keys has returned
	// Observations, written by the host at the service point.
	fired:              bool,
	owned:              bool, // the handle is the host's current live native window
	invisible:          bool, // not visible, not key, not main when acted on
	close_sent:         bool,
	bounds_before:      NS.Rect,
	bounds_after:       NS.Rect,
	bounds_changed:     bool,
	metrics_before:     window.Metrics,
	awaiting_metrics:   bool,
	metrics_refreshed:  bool,
	credits_at_fire:    u32,
	credits_at_refresh: u32,
	keys_at_fire:       u32,
}

@(private)
service_point_active: ^Service_Point_Fixture

when TEST_SERVICE_POINT {
	// Install (or clear with nil) the fixture for the next finite run.
	test_service_point_install :: proc(f: ^Service_Point_Fixture) {
		service_point_active = f
	}
}

// Returns true when the service pass must end without deciding (a close was
// sent). Called only from session_service in unattended runs.
@(private)
service_point_run :: proc(h: ^Host, w: ^window.Window) -> bool {
	f := service_point_active
	sess := h.session
	if f == nil || sess == nil || f.action == .None {
		return false
	}
	if f.awaiting_metrics {
		cm, ok := window.current_metrics(w)
		if ok && cm == h.metrics && h.metrics != f.metrics_before {
			f.awaiting_metrics = false
			f.metrics_refreshed = true
			f.credits_at_refresh = sess.state.credits
		}
	}
	if f.fired || sess.state.cursor < f.after_keys || f.after_keys == 0 {
		return false
	}
	f.fired = true
	f.keys_at_fire = sess.state.cursor
	f.credits_at_fire = sess.state.credits
	f.owned = h.win == w && window.native_window(w) != nil && w.phase == .Live && !w.stopped
	if !f.owned {
		return false
	}
	state := window.unattended_window_state(w)
	f.invisible = !state.visible && !state.key && !state.main
	if !f.invisible {
		return false // fail closed: never act on a window that is not inert
	}
	native := (^NS.Object)(rawptr(window.native_window(w)))
	f.bounds_before = intrinsics.objc_send(NS.Rect, native, "frame")
	switch f.action {
	case .None:
	case .Resize:
		frame := f.bounds_before
		frame.size.width += 120
		frame.size.height += 80
		f.metrics_before = h.metrics
		display := false
		intrinsics.objc_send(nil, native, "setFrame:display:", frame, display)
		f.bounds_after = intrinsics.objc_send(NS.Rect, native, "frame")
		f.bounds_changed = f.bounds_after.size.width != f.bounds_before.size.width ||
			f.bounds_after.size.height != f.bounds_before.size.height
		f.awaiting_metrics = f.bounds_changed
	case .Close:
		f.close_sent = true
		intrinsics.objc_send(nil, native, "close")
		return true
	}
	return false
}
