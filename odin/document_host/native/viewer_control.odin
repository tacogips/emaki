#+build darwin
package document_host_native

import dh ".."
import win "../../../vendor/gekko/window"

@(private)
viewer_live :: proc(c: ^Viewer_Source) -> ^Viewer {
	a := control_owner(c)
	if a == nil || a.plain || a.src.phase != .Live || a.failed || a.closed {return nil}
	return a
}

viewer_set_ink :: proc(c: ^Viewer_Source, ink: Ink) -> bool {
	a := viewer_live(c)
	if a == nil || !ink_valid(ink) {return false}
	a.ink_wish = ink
	win.request_display(a.w)
	return true
}

viewer_set_strip :: proc(c: ^Viewer_Source, height: f64) -> bool {
	a := viewer_live(c)
	if a == nil || !viewer_size_valid(height) || (height > 0 && a.options.strip.draw == nil) {return false}
	a.strip_wish = height
	win.request_display(a.w)
	return true
}

viewer_set_pane :: proc(c: ^Viewer_Source, shown: bool, width: f64 = 0) -> bool {
	a := viewer_live(c)
	if a == nil || !viewer_size_valid(width) || (shown && a.options.pane.draw == nil) {return false}
	a.pane_shown_wish = shown
	if width > 0 {a.pane_width_wish = clamp(width, a.chrome_input.pane_min, a.chrome_input.pane_max)}
	win.request_display(a.w)
	return true
}

viewer_pane :: proc(c: ^Viewer_Source) -> (shown, drawer: bool, width: f64, ok: bool) {
	a := viewer_live(c)
	if a == nil || !a.measured {return false, false, 0, false}
	return a.chrome.pane.width > 0, a.chrome.drawer, a.chrome.pane.width, true
}

viewer_focus_to :: proc(c: ^Viewer_Source, to: Viewer_Focus) -> bool {
	a := viewer_live(c)
	if a == nil {return false}
	switch to {
	case .Document:
	case .Strip: if a.strip_wish == 0 {return false}
	case .Pane: if !a.pane_shown_wish {return false}
	case: return false
	}
	a.want = to
	win.request_display(a.w)
	return true
}

viewer_focused :: proc(c: ^Viewer_Source) -> (Viewer_Focus, bool) {
	a := viewer_live(c)
	if a == nil {return .Document, false}
	return a.at, true
}

viewer_go :: proc(c: ^Viewer_Source, p: Place) -> bool {
	a := viewer_live(c)
	if a == nil || !place_valid(p) {return false}
	a.place_wish = p
	win.request_display(a.w)
	return true
}

viewer_place :: proc(c: ^Viewer_Source) -> (Place, bool) {
	a := viewer_live(c)
	if a == nil {return {}, false}
	if p, set := a.place_wish.?; set {return p, true}
	if a.src.pending {return {}, false}
	return a.place.?
}

viewer_act :: proc(c: ^Viewer_Source) -> bool {
	a := viewer_live(c)
	return a != nil && viewer_receive_selection(a)
}

viewer_redraw :: proc(c: ^Viewer_Source) -> bool {
	a := viewer_live(c)
	if a == nil {return false}
	win.request_display(a.w)
	return true
}

// Borrowed until close. The window and all setters are main-thread only.
viewer_window :: proc(c: ^Viewer_Source) -> ^win.Window {
	a := viewer_live(c)
	return a.w if a != nil else nil
}

@(private)
viewer_apply_place :: proc(a: ^Viewer) -> bool {
	if a.src.pending {
		a.place = nil
		a.place_due = false
		return true
	}
	if wished, set := a.place_wish.?; set {
		a.place, a.place_wish, a.place_due = wished, nil, true
	}
	if a.place_due {
		if p, set := a.place.?; set {
			if !surface_go(&a.act.s, p) {return false}
			a.place_top, _ = dh.scroll_top(&a.act.h)
		}
		a.place_due = false
	}
	return true
}

@(private)
viewer_take_place :: proc(a: ^Viewer) {
	top, ok := dh.scroll_top(&a.act.h)
	if !ok {return}
	if _, known := a.place.?; !known || top != a.place_top {
		if p, found := surface_place(&a.act.s); found {
			a.place, a.place_top = p, top
		}
	}
}
