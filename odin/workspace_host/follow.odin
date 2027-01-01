#+build darwin
package emaki_workspace_host

import cf "../caret_follow"
import sw "../strip_window"

workspace_disposition :: proc(user: rawptr, sequence: u32, committed: bool) {
	if !committed || user == nil {return}
	// lifetime: Workspace.run owns the app and workspace through the last disposition.
	app := (^sw.App)(user)
	ws := (^Workspace)(app.cfg.user)
	if ws == nil || ws.closed || ws.failed || app.failed {return}
	_ = cf.presented(&ws.follow, rawptr(app.native.view))
}
