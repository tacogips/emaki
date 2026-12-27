#+build darwin
package emaki_drawing_window

// Answers for Gekko's close_request hook (Gekko owns the delegates) and the unsaved alert.

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import "../../vendor/gekko/window"

ALERT_SECOND_BUTTON :: 1001 // NSAlertSecondButtonReturn
ALERT_THIRD_BUTTON :: 1002

// A quit is always refused: AppKit would exit(0) and skip host_close, host_destroy and the exit
// status. Every session instead unwinds through window.run, asking first when unsaved.
host_close_request :: proc(w: ^window.Window, user: rawptr, request: window.Close_Request) -> window.Close_Answer {
	h := (^Host)(user)
	if h == nil {
		return .Refuse
	}
	NS.scoped_autoreleasepool()
	switch request.source {
	case .Window:
		return .Allow if host_close_intent(h) else .Refuse
	case .Quit:
		if h.close_approved || h.failed || h.lc.phase != .Live {
			host_request_close(h)
		} else {
			_ = host_close_intent(h)
		}
	}
	return .Refuse
}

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
