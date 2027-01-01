#+build darwin
package document_host_native

import gpu "../../../vendor/gekko/gpu"
import ime "../../../vendor/gekko/ime"
import win "../../../vendor/gekko/window"

@(private)
Capture :: enum u8 {None, Document, Strip, Divider, Pane, Action}

@(private)
viewer_area :: proc(a: ^Viewer, part: Viewer_Focus) -> (Area, gpu.Rect) {
	switch part {
	case .Strip: return a.options.strip.area, a.chrome.strip
	case .Pane: return a.options.pane.area, a.chrome.pane
	case .Document: return {}, a.chrome.content
	}
	return {}, {}
}

@(private)
area_input :: proc(a: Area) -> bool {
	return a.key != nil || a.edit != nil || a.focus != nil
}

@(private)
viewer_client_gate :: proc(a: ^Viewer) {
	a.client.origin = {a.chrome.content.x, a.chrome.content.y}
	a.client.gate = {user = a, key = viewer_gate_key, action = viewer_gate_edit, document = viewer_gate_document}
}

@(private)
viewer_gate_document :: proc(user: rawptr) -> bool {
	return (^Viewer)(user).at == .Document
}

@(private)
viewer_gate_key :: proc(user: rawptr, key: Area_Key) -> Client_Decision {
	a := (^Viewer)(user)
	viewer_work(a, true)
	defer viewer_work(a, false)
	shortcut := a.options.shortcut
	if shortcut.key != nil && shortcut.key(shortcut.user, key) {return .Consumed}
	if a.at == .Document {return .Pass}
	area, _ := viewer_area(a, a.at)
	if area.key != nil && area.key(area.user, key) {
		win.request_display(a.w)
		return .Consumed
	}
	if key.code == 53 {
		a.want = .Document
		win.request_display(a.w)
		return .Consumed
	}
	return .Blocked
}

@(private)
viewer_gate_edit :: proc(user: rawptr, op: ime.Edit_Op) -> Client_Decision {
	a := (^Viewer)(user)
	if a.at == .Document {return .Pass}
	viewer_work(a, true)
	defer viewer_work(a, false)
	area, _ := viewer_area(a, a.at)
	if area.edit != nil && area.edit(area.user, op) {
		win.request_display(a.w)
		return .Consumed
	}
	return .Blocked
}

// A refusal keeps the owner and schedules a retry. Failed reattachment is terminal.
@(private)
viewer_apply_focus :: proc(a: ^Viewer, closing: bool = false) -> bool {
	if a.handing_over {return false}
	if a.want != .Document {
		_, r := viewer_area(a, a.want)
		if r.width <= 0 || r.height <= 0 {a.want = .Document}
	}
	if a.at == a.want && !a.client.pending && (a.client.view != nil || a.lent) {return true}
	a.handing_over = true
	defer a.handing_over = false
	area, _ := viewer_area(a, a.at)
	if a.at == .Document {
		viewer_document_focus(a, false)
	} else if area.focus != nil {
		view := a.view if a.lent else nil
		if !area.focus(area.user, false, view) || (a.lent && ime.bound_session(a.view) != nil) {
			if !closing {win.request_display(a.w)}
			return false
		}
	}
	a.follow = {}
	a.at, a.lent = .Document, false
	// Leave callbacks can change the wish. The current owner is already released.
	to := a.want if !closing else .Document
	next, rect := viewer_area(a, to)
	if to != .Document && (rect.width <= 0 || rect.height <= 0) {
		to, a.want = .Document, .Document
	}
	view: rawptr
	if next.takes_view && to != .Document {
		if !client_detach(&a.client) {
			win.request_display(a.w)
			return false
		}
		view = a.view
		a.lent = true
	} else if a.client.view == nil || a.client.pending {
		if a.client.pending && !client_detach(&a.client) {
			if !closing {win.request_display(a.w)}
			return false
		}
		if client_attach(&a.client, a.view, &a.act.s) != .None {
			a.failed = true
			if !closing {win.request_close(a.w)}
			return false
		}
		viewer_client_gate(a)
	}
	a.at = to
	if to == .Document {
		viewer_document_focus(a, a.active && !closing)
		return true
	}
	if next.focus != nil && !next.focus(next.user, true, view) {
		a.want = .Document
		win.request_display(a.w)
		return false
	}
	return true
}

@(private)
viewer_draw_areas :: proc(a: ^Viewer, dst: Target) -> bool {
	if a.chrome.strip.height == 0 && a.chrome.pane.width == 0 {return true}
	target := gpu.color_target(dst.pass)
	pass := gpu.overlay_pass(target)
	if pass == nil {return false}
	enc := gpu.begin_overlay(dst.command, pass)
	if enc == nil {return false}
	defer gpu.end_overlay(enc)
	ink := surface_ink(&a.act.s)
	if r := a.chrome.divider; r.width > 0 {
		gpu.emit_quads(dst.renderer, enc, dst.logical, dst.pixels,
		               []gpu.Quad{{bounds = r, clip = r, rgba = ink.divider}}, nil)
	}
	for part in ([2]Viewer_Focus{.Strip, .Pane}) {
		area, r := viewer_area(a, part)
		if area.draw == nil || r.width <= 0 || r.height <= 0 {continue}
		box, ok := gpu.quad_pixel_box({bounds = r, clip = r, rgba = {1, 1, 1, 1}}, dst.logical.x, dst.logical.y, dst.pixels.x, dst.pixels.y)
		if !ok {continue}
		if !gpu.set_clip(enc, dst.pixels, box) {return false}
		f := Area_Frame{
			target = dst, encoder = enc, painter = &a.tp, rect = r, scale = f64(a.act.s.scale),
			focused = a.at == part, active = a.active, ink = ink,
		}
		a.drew_areas += {part}
		if !area.draw(area.user, &f) {return false}
	}
	return true
}

@(private)
viewer_release_areas :: proc(a: ^Viewer) {
	viewer_work(a, true)
	defer viewer_work(a, false)
	for part in a.drew_areas {
		area, _ := viewer_area(a, part)
		if area.released != nil {area.released(area.user)}
	}
	a.drew_areas = {}
}

@(private)
viewer_area_pointer :: proc(a: ^Viewer, part: Viewer_Focus, e: win.Pointer) {
	area, r := viewer_area(a, part)
	win.request_display(a.w)
	if area.pointer == nil {return}
	e := e
	e.x, e.y = e.x - r.x, e.y - r.y
	area.pointer(area.user, e)
}

@(private)
viewer_cancel_divider :: proc(a: ^Viewer) {
	if a.capture != .Divider {return}
	a.pane_width_wish = a.drag_old
	a.capture = .None
}

@(private)
viewer_width_at :: proc(a: ^Viewer, x: f64) -> f64 {
	return drag_width(a.chrome_input, x, a.drag_grab)
}

@(private)
viewer_route_pointer :: proc(a: ^Viewer, e: win.Pointer) {
	part := chrome_at(a.chrome, e.x, e.y)
	focus_part := .Pane if part == .Pane else (.Strip if part == .Strip else Viewer_Focus.Document)
	#partial switch e.kind {
	case .Enter, .Move, .Leave:
		hover := .Document if e.kind == .Leave else focus_part
		if a.hover != .Document && a.hover != hover {
			leave := e
			leave.kind = .Leave
			viewer_area_pointer(a, a.hover, leave)
		}
		a.hover = hover
		if hover != .Document {viewer_area_pointer(a, hover, e)}
		return
	case .Down:
		viewer_cancel_divider(a)
		switch part {
		case .Strip, .Pane:
			a.capture = .Strip if part == .Strip else .Pane
			area, _ := viewer_area(a, focus_part)
			if area_input(area) {
				a.want = focus_part
				viewer_apply_focus(a)
			}
		case .Divider:
			if e.click_count >= 2 {
				a.pane_width_wish = a.first_width
				viewer_report_width(a)
				win.request_display(a.w)
				return
			}
			a.capture = .Divider
			a.drag_old = a.pane_width_wish
			a.drag_grab = e.x - a.chrome.divider.x
		case .Document:
			if !rect_has(a.chrome.content, e.x, e.y) {return}
			a.want = .Document
			if !viewer_apply_focus(a) {win.request_display(a.w); return}
			a.capture = .Action if action_contains(&a.act.s, e.x, e.y) else .Document
		}
	}
	capture := a.capture
	if e.kind == .Up {a.capture = .None}
	switch capture {
	case .None:
	case .Strip, .Pane:
		viewer_area_pointer(a, .Strip if capture == .Strip else .Pane, e)
	case .Divider:
		if e.kind == .Drag || e.kind == .Up {
			a.pane_width_wish = viewer_width_at(a, e.x)
			if e.kind == .Up {viewer_report_width(a)}
			win.request_display(a.w)
		}
	case .Document:
		local := e
		local.x, local.y = e.x - a.chrome.content.x, e.y - a.chrome.content.y
		viewer_document_pointer(a, local)
		if e.kind == .Up && a.options.action.receive != nil {win.request_display(a.w)}
	case .Action:
		if e.kind == .Up && part == .Document && action_contains(&a.act.s, e.x, e.y) {viewer_receive_selection(a)}
	}
}

@(private)
viewer_report_width :: proc(a: ^Viewer) {
	pane := a.options.pane
	if pane.resized != nil {pane.resized(pane.user, a.pane_width_wish)}
}

@(private)
viewer_route_scroll :: proc(a: ^Viewer, e: win.Scroll) -> bool {
	part := chrome_at(a.chrome, e.x, e.y)
	switch part {
	case .Divider: return true
	case .Document: return false
	case .Strip, .Pane:
		area, r := viewer_area(a, .Strip if part == .Strip else .Pane)
		win.request_display(a.w)
		if area.scroll != nil {
			e := e
			e.x, e.y = e.x - r.x, e.y - r.y
			area.scroll(area.user, e)
		}
		return true
	}
	return false
}
