#+build darwin
package rich_editor

import "core:sync"
import sp "../silent_policy"
import window "../../vendor/gekko/window"

// Opt-in driver for an already configured unattended run (Client.driver). The callback
// runs on the main thread from Gekko's unattended service at a safe point, with the
// borrowed window; the native view stays valid only while the window is live and no
// borrowed value may be retained after the callback returns. Within the callback the
// editor accepts synthetic native input through its normal wrappers without any focus.
// A nil callback disables delivery. Delivery never implies activation, key status or
// human input.
Unattended_Driver :: struct {
	user:    rawptr,
	deliver: proc(user: rawptr, w: ^window.Window),
}

@(private)
host_admission :: proc(config: window.Config, client: Client, read_key: Reading_Handler, sess: ^Reading_Session) -> sp.Admission {
	return sp.admit({
		driver     = client.driver.deliver != nil,
		unattended = config.unattended,
		activate   = config.activate,
		excluded   = window.unattended_config_failure(config, config.backend != nil) != .None,
		reading    = read_key != nil || sess != nil,
	})
}

@(private)
host_event :: proc(h: ^Host, e: sp.Event, f: sp.Facts) -> (sp.Effect, sp.Denial) {
	n, fx, d := sp.step(h.life, e, f)
	h.life = n
	return fx, d
}

@(private)
host_facts :: proc(h: ^Host, w: ^window.Window) -> sp.Facts {
	f := sp.Facts{driver = h.client.driver.deliver != nil, right = w != nil && h.win == w}
	if !f.right {return f}
	d := window.unattended_dispatch_state(w)
	st := window.unattended_window_state(w)
	snap := window.gpu_snapshot(w)
	f.live = w.phase == .Live && w.callbacks && w.init_ok && !w.stopped && !h.failed && !h.quiesced &&
		h.native.view != nil && h.native.window != nil && h.panel != nil && .Session in h.up && .Bridge in h.up
	f.service = d.service_active
	f.depth_zero = d.depth == 0 && d.draw_depth == 0 && !d.in_draw
	f.idle = !h.busy && !h.in_handler && !h.frames.closing && !h.life.in_driver && h.panel != nil &&
		h.panel.busy == 0 && !h.bridge.in_delivery
	f.inert = window.unattended_process_inert()
	f.hidden = window.native_window(w) != nil && !st.visible && !st.key && !st.main
	f.unfocused = !window.focus_state(w).effective && !h.active && (h.panel == nil || !h.panel.focused)
	f.gpu_ok = snap.failed == 0 && w.failure == .None && sync.atomic_load(&w.gpu.err_state) == 0
	f.settled = snap.settled
	return f
}

// Ends delivery for good: no later callback, no grant, no retained driver reference.
@(private)
host_disable_driver :: proc(h: ^Host, e: sp.Event) {
	host_event(h, e, {})
	if h.panel != nil {h.panel.grant = false}
	h.client.driver = {}
}

// The only Gekko service of an unattended host. The ordinary service always runs first;
// the callback is then decided from a fresh sample, outside the editor's busy bracket.
@(private)
host_service :: proc(h: ^Host, w: ^window.Window) {
	if h.client.driver.deliver == nil {
		service_body(h)
		return
	}
	if w.stopped || w.phase != .Live {host_event(h, .Stop, {})}
	if h.failed || w.failure != .None {host_event(h, .Fail, {})}
	fx, d := host_event(h, .Turn_Begin, host_facts(h, w))
	if fx == .Refused {
		if d == .Terminal {service_body(h)} // ordinary work only; delivery stays off
		return
	}
	defer host_event(h, .Turn_End, {})
	service_body(h)
	if w.stopped || w.phase != .Live {host_event(h, .Stop, {})}
	if h.failed || w.failure != .None {host_event(h, .Fail, {})}
	if sp.terminal(h.life) {return}
	if run, _ := host_event(h, .Deliver, host_facts(h, w)); run != .Run_Driver {return}
	h.panel.grant = true
	defer h.panel.grant = false
	h.client.driver.deliver(h.client.driver.user, w)
	host_event(h, .Driver_Return, {})
	if w.stopped {host_event(h, .Stop, {})}
}
