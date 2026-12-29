#+build darwin
package emaki_workspace_host

import "core:time"
import watch "../diagram_watch"
import sw "../strip_window"
import graph "./diagram_pane"

diagram_library_demand :: proc(ws: ^Workspace) -> bool {
	for b in ws.boxes[:ws.nboxes] {
		if b != nil && !b.dead && b.kind == .Diagram && b.graph.watcher != nil {return true}
	}
	return false
}

diagram_library_service :: proc(ws: ^Workspace) {
	if ws.frame.valid {return}
	now := u64(time.tick_now()._nsec)
	for b in ws.boxes[:ws.nboxes] {
		if b != nil && !b.dead && b.kind == .Diagram && b.graph.watcher != nil {
			_ = diagram_poll(b, now, false)
		}
	}
}

diagram_reload_libraries :: proc(ws: ^Workspace, key: u64) -> (outcome: graph.Library_Outcome, err: Error) {
	if ws == nil || ws.closed || ws.failed {return .Skipped, .Invalid}
	b := box_of_key(ws, key)
	if b == nil || b.dead || b.kind != .Diagram {return .Skipped, .Invalid}
	if ws.frame.valid || ws.pointer.driving || ws.pointer.draining || ws.schedule.running ||
	   (ws.app != nil && ws.app.host.busy) {return .Skipped, .None}
	return diagram_poll(b, u64(time.tick_now()._nsec), true), .None
}

@(private)
diagram_poll :: proc(b: ^Pane_Box, now: u64, force: bool) -> graph.Library_Outcome {
	if b.gesture.route != .None {return .Skipped}
	previous: [watch.MAX_DIAG_BYTES]u8
	n := copy(previous[:], graph.libraries_warning(&b.graph))
	outcome := graph.libraries_poll(&b.graph, now, force)
	if outcome == .Committed {
		_ = canvas_tools_init(b)
		b.tools.laid = {}
		// Update hit cells and the body even if the strip placement stays identical.
		if b.has_placement {compute_bands(b, b.placement)}
	}
	if (outcome == .Committed || string(previous[:n]) != graph.libraries_warning(&b.graph)) && b.ws.app != nil {
		sw.host_damage(&b.ws.app.host)
	}
	return outcome
}
