#+build darwin
package rich_editor

import "core:fmt"
import "base:intrinsics"
import window "../../vendor/gekko/window"

// The native test binary records the observations used by the live owner.
// No callbacks, borrowed frame handles or logging inside service_tick.
@(private)
TRACE_READING :: #config(EMAKI_TRACE_READING, false)

when TRACE_READING {
	import NS "core:sys/darwin/Foundation"

	@(private)
	Credit_Record :: struct {
		sample: Session_Sample,
		ack:    u64,
		epoch:  u32,
		close:  bool,
	}

	@(private)
	Deadline_Record :: struct {
		observed: bool,
		focus: window.Focus_State,
		stale, dirty, deferred: bool,
	}

	@(private)
	Reading_Trace :: struct {
		deadline: Deadline_Record,
		lost_focus: bool,
		app_active: bool,
		lost: window.Focus_State,
		records: [SESSION_MAX_KEYS + 1]Credit_Record,
		count:   int,
	}

	// Snapshot the first loss at delivery. After teardown the window
	// no longer exists and AppKit activation may have changed.
	@(private)
	trace_focus_loss :: proc(s: ^Reading_Session, w: ^window.Window) {
		if w == nil || s == nil || !s.seen_active || s.frozen || s.state.closed ||
		   s.trace.lost_focus {return}
		cls := intrinsics.objc_find_class("NSApplication")
		app := intrinsics.objc_send(^NS.Object, (^NS.Object)(rawptr(cls)), "sharedApplication")
		s.trace.lost_focus = true
		s.trace.lost = w.native_state.focus
		s.trace.app_active = intrinsics.objc_send(bool, app, "isActive")
	}

	@(private)
	trace_result :: proc(s: ^Reading_Session, result: window.Result) {
		for record, i in s.trace.records[:s.trace.count] {
			x := record.sample
			t := x.retired
			fmt.printfln(
				"CREDIT %d %v %d %d %d %d %d %d %d %d %d %d %d %v %v %v %v %v %v",
				i, record.close, record.epoch, t.epoch, t.inc, t.gen, x.live_gen, record.ack,
				t.seq, x.submitted, x.finished, x.completed, x.errors, x.stable, x.drained,
				x.clean, x.active, x.fatal, x.latest == t,
			)
		}
		// Report only the last known scalar state, after the owner has
		// returned. No window or borrowed AppKit handles survive teardown.
		if s.trace.lost_focus {
			fmt.printfln("FOCUS_LOST app_active=%v key=%v responder=%v",
				s.trace.app_active, s.trace.lost.key, s.trace.lost.responder)
		}
		if d := s.trace.deadline; d.observed {
			fmt.printfln(
				"DEADLINE key=%v responder=%v stale=%v dirty=%v deferred=%v",
				d.focus.key, d.focus.responder, d.stale, d.dirty, d.deferred,
			)
		}
		trace_summary(s, result)
	}
} else {
	@(private)
	Reading_Trace :: struct {}
}

@(private)
trace_summary :: proc(s: ^Reading_Session, result: window.Result) {
	g := result.gpu
	fmt.printfln(
		"SESSION focus=%v submitted=%d finished=%d completed=%d failed=%d settled=%v credits=%d close=%v hooks=%d",
		s.seen_active, g.submitted, g.finished, g.completed, g.failed, g.settled,
		s.state.credits, result.reason, s.close_hooks,
	)
	if s.cause != .None {
		fmt.printfln("LATCH cause=%v site=%s", s.cause, s.latch_site)
	}
}
