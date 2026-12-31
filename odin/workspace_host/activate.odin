#+build darwin
package emaki_workspace_host

import AK "vendor:darwin/AppKit"

@(private)
activation_step :: proc(done, wanted, running, active: bool) -> (call, next_done: bool) {
	return !done && wanted && running && !active, done || !wanted || running
}

@(private)
activate_once :: proc(ws: ^Workspace) {
	s := &ws.schedule
	if s.activation_done {return}
	wanted := !ws.driver.smoke && !ws.unattended
	if !wanted {
		s.activation_done = true
		return
	}
	// lifetime: AppKit owns the shared application for the process lifetime.
	app := AK.Application.sharedApplication()
	if app == nil {return}
	call, done := activation_step(s.activation_done, wanted, app->isRunning(), app->isActive())
	s.activation_done = done
	if call {app->activateIgnoringOtherApps(true)}
}
