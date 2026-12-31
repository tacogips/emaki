#+build darwin
package emaki_caret_follow

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import ime "../gekko/ime"

// The host owns f and keeps its view alive through synchronous client queries.
presented :: proc(f: ^Follow, view: rawptr) -> bool {
	if view == nil || f.telling {return false}
	// lifetime: the attached view's host owns the session. Read its flags before sending messages.
	s := ime.bound_session(view)
	if s == nil {return step(f, .Unmarked, {})}
	if s.busy > 0 || s.pins > 0 || s.delivering || s.in_key_down {return false}
	client := (^NS.Object)(view)
	if !intrinsics.objc_send(bool, client, "hasMarkedText") {return step(f, .Unmarked, {})}
	mark := intrinsics.objc_send(NS._NSRange, client, "markedRange")
	selection := intrinsics.objc_send(NS._NSRange, client, "selectedRange")
	at: Anchors
	starts := [2]NS.UInteger{mark.location, selection.location}
	for start, i in starts {
		if uint(start) == ime.NOT_FOUND {return false}
		actual := NS._NSRange{NS.UInteger(ime.NOT_FOUND), 0}
		r := intrinsics.objc_send(NS.Rect, client, "firstRectForCharacterRange:actualRange:", NS._NSRange{start, 0}, &actual)
		if uint(actual.location) == ime.NOT_FOUND {return false}
		at[i] = {f64(r.origin.x), f64(r.origin.y), f64(r.size.width), f64(r.size.height)}
		if !finite(at[i].x) || !finite(at[i].y) || !finite(at[i].w) || !finite(at[i].h) {return false}
	}
	origin, ok := ime.view_to_screen(view, {})
	if !ok {return false}
	f.origin = origin
	if !step(f, .Marked, at) {return false}
	f.telling = true
	ime.invalidate_coordinates(view)
	f.telling = false
	return true
}

moved :: proc(f: ^Follow, view: rawptr) -> bool {
	if !f.valid || f.telling {return false}
	origin, ok := ime.view_to_screen(view, {})
	if !ok || origin == f.origin {return false}
	return presented(f, view)
}
