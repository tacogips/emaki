#+build darwin
package emaki_workspace_host

import "core:fmt"
import rt "../rich_tools"
import va "../view_access"
import sw "../strip_window"
import dec "./decision"

RICH_REGION :: 0

access_open :: proc(ws: ^Workspace, app: ^sw.App) {
	if !ws.cfg.rich_editing || rich_box(ws) == nil || app.win == nil {return}
	// lifetime: workspace owns the callback data through native close.
	if !va.open(&ws.access, app.win, access_wake, ws, ws.allocator) {
		fmt.eprintln("workspace: the toolbar has no accessibility elements")
	}
}

access_wake :: proc(user: rawptr) {
	ws := (^Workspace)(user) // lifetime: workspace owns the data through detach
	if ws.app == nil {return}
	context = ws.app.ctx
	service_ensure(ws)
}

access_demand :: proc(ws: ^Workspace) -> bool {
	return va.is_open(&ws.access) && (ws.access_dirty || va.pending(&ws.access))
}

access_service :: proc(ws: ^Workspace) {
	if !access_demand(ws) || ws.app == nil || ws.app.host.busy {return}
	for !dec.blocked(&ws.st) && !ws.failed && !ws.closed {
		region, id, ok := va.next(&ws.access)
		if !ok {break}
		if region == RICH_REGION {kit_press(ws, id)}
	}
	// Keep the published positions through a strip animation. Pane visibility
	// can mark the region dirty before the final frame has been published.
	if !ws.access_dirty || ws.failed || ws.closed || ws.app.host.anim {return}
	ws.access_dirty = false
	nodes: [rt.ACTIONS]va.Node
	clip: dec.Rect
	n := 0
	b := access_pane(ws)
	if b != nil && kit_layout(b) {
		clip, n = kit_band_clip(b), rt.nodes(&b.kit.tools, &nodes)
	}
	_ = va.sync(&ws.access, RICH_REGION, rt.TOOLBAR_NAME, {clip.x, clip.y, clip.w, clip.h}, nodes[:n])
}

@(private)
access_pane :: proc(ws: ^Workspace) -> ^Pane_Box {
	b := kit_box(ws)
	if b == nil || !b.has_tier || b.tier == .Offscreen || !b.has_placement || !b.placement.visible {return nil}
	return b // lifetime: the workspace owns the pane through this service turn.
}

@(private)
kit_press :: proc(ws: ^Workspace, id: u64) {
	b := access_pane(ws)
	if b == nil || !kit_layout(b) {return}
	nodes: [rt.ACTIONS]va.Node
	n := rt.nodes(&b.kit.tools, &nodes)
	eligible := false
	for node in nodes[:n] {
		if node.id == id && !node.disabled {eligible = true; break}
	}
	if !eligible {return}
	if !b.focused && focus(ws, ws.dec_keys[b.spec_index], sw.now_ms(ws.app)) != .None {return}
	if !kit_layout(b) {return}
	_ = rich_configure(b, b.placement)
	result := rt.press_node(&b.kit.tools, id)
	kit_settle(b, result)
	if !ws.failed && result.redraw {sw.host_damage(&ws.app.host)}
}
