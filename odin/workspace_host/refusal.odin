#+build darwin
package emaki_workspace_host

import "core:fmt"
import sw "../strip_window"

pane_note :: proc(b: ^Pane_Box, stage: string, err: any = nil) {
	if b.ws.app == nil {return}
	if err == nil {
		sw.host_note(&b.ws.app.host, b.host_id, stage)
		return
	}
	buffer: [160]u8
	sw.host_note(&b.ws.app.host, b.host_id, fmt.bprintf(buffer[:], "%s %v", stage, err))
}

workspace_refused :: proc(user: rawptr, refusal: ^sw.Refusal) {
	// lifetime: app and workspace own the callback data through the window run.
	app := (^sw.App)(user)
	ws := (^Workspace)(app.cfg.user)
	ws.refused_pane = "frame"
	if refusal.pane != 0 {
		ws.refused_pane = "pane"
		for b in ws.boxes[:ws.nboxes] {
			if b != nil && b.host_id == refusal.pane {
				// lifetime: the workspace owns its spec title through reporting.
				ws.refused_pane = ws.specs[b.spec_index].title
				break
			}
		}
	}
	fmt.eprintfln("workspace: %s cannot be drawn: %s (next try in %d ms)",
	             ws.refused_pane, sw.refusal_text(refusal), refusal.retry_ms)
}
