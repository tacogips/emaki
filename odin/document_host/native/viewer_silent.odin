#+build darwin
package document_host_native

import "core:sync"
import sp "../../silent_policy"
import win "../../../vendor/gekko/window"

// Opt-in driver for an already configured unattended viewer run. The callback runs
// on the main thread from Gekko's unattended service at a safe point, with the
// borrowed window (native view valid while it is live). Neither the window nor the
// view may be retained after the callback returns. A nil callback disables delivery.
// Delivery never implies application activation, key status or human input.
Unattended_Driver :: struct {
	user:    rawptr,
	deliver: proc(user: rawptr, w: ^win.Window),
}

@(private)
viewer_admission :: proc(config: win.Config, driver: Unattended_Driver) -> sp.Admission {
	return sp.admit({
		driver     = driver.deliver != nil,
		unattended = config.unattended,
		activate   = config.activate,
		excluded   = win.unattended_config_failure(config, config.backend != nil) != .None,
	})
}

@(private)
viewer_event :: proc(a: ^Viewer, e: sp.Event, f: sp.Facts) -> sp.Effect {
	n, fx, _ := sp.step(a.life, e, f)
	a.life = n
	return fx
}

@(private)
viewer_facts :: proc(a: ^Viewer, w: ^win.Window, snap: win.Gpu_Snapshot) -> sp.Facts {
	f := sp.Facts{driver = a.driver.deliver != nil, right = w != nil && a.w == w}
	if !f.right {return f}
	d := win.unattended_dispatch_state(w)
	st := win.unattended_window_state(w)
	f.live = a.attached && !a.closed && w.phase == .Live && w.callbacks && !w.stopped && w.init_ok && (a.client.view != nil || a.lent)
	f.service = d.service_active
	f.depth_zero = d.depth == 0 && d.draw_depth == 0 && !d.in_draw
	f.idle = !a.life.in_driver
	f.inert = win.unattended_process_inert()
	f.hidden = w.native_state.window != nil && !st.visible && !st.key && !st.main
	f.unfocused = !w.native_state.focus.effective
	f.gpu_ok = snap.failed == 0 && w.failure == .None && sync.atomic_load(&w.gpu.err_state) == 0
	f.settled = snap.settled
	return f
}

// Gekko's single service for this unattended host. It runs even without a driver
// so a busy draw is retried exactly when its sequence settles. Nested entry and
// foreign windows are refused before any work. Never called after quiesce.
@(private)
viewer_service :: proc(w: ^win.Window, user: rawptr) {
	a := (^Viewer)(user)
	if a == nil {return}
	snap := win.gpu_snapshot(w)
	f := viewer_facts(a, w, snap)
	if viewer_event(a, .Turn_Begin, f) == .Refused {return}
	defer viewer_event(a, .Turn_End, {})
	if w.stopped || w.phase != .Live {viewer_event(a, .Stop, {})}
	if w.failure != .None || !f.gpu_ok {viewer_event(a, .Fail, {})}
	if a.life.retry {
		switch viewer_event(a, .Settle, f) {
		case .Request_Display: win.request_display(w)
		case .Refused:
			a.failed = true
			win.request_close(w)
		case .None, .Run_Driver:
		}
	}
	// The unattended host has no timer: each service turn advances the block owner.
	if !sp.terminal(a.life) {viewer_blocks_turn(a)}
	if sp.terminal(a.life) || a.driver.deliver == nil {return}
	// Recheck after the ordinary service, then deliver at most once.
	f = viewer_facts(a, w, win.gpu_snapshot(w))
	if viewer_event(a, .Deliver, f) != .Run_Driver {return}
	a.driver.deliver(a.driver.user, w)
	viewer_event(a, .Driver_Return, {})
	if w.stopped {viewer_event(a, .Stop, {})}
}
