#+build darwin
package rich_editor

import rp "../rich_paint"
import rc "../rich_commands"
import rich "../rich"
import window "../../vendor/gekko/window"

// A reading window has no text client, pasteboard bridge or edit gestures.
// It uses the same scrolling, damage tracking and in-flight frames as the editor.
Reading_Key :: enum {Previous, Next, First, Last, Up, Down, Page_Up, Page_Down, Contents, Confirm, Cancel}
Reading_Handler :: #type proc(user: rawptr, p: ^Panel, key: Reading_Key) -> Error

@(private)
reading_key :: proc(ev: window.Key) -> (Reading_Key,bool) {
	if ev.kind != .Down || .Command in ev.modifiers || .Control in ev.modifiers || .Option in ev.modifiers {
		return {},false
	}
	switch ev.key_code {
	case 17: return .Contents,!ev.is_repeat // T
	case 36,76: return .Confirm,!ev.is_repeat // Return or keypad Enter
	case 53: return .Cancel,!ev.is_repeat
	case 123: return .Previous,!ev.is_repeat
	case 124: return .Next,!ev.is_repeat
	case 115: return .First,!ev.is_repeat
	case 119: return .Last,!ev.is_repeat
	case 126: return .Up,true
	case 125: return .Down,true
	case 116: return .Page_Up,true
	case 121: return .Page_Down,true
	case 49: return .Page_Up if .Shift in ev.modifiers else .Page_Down,true
	}
	return {},false
}

// Shared guarded handler invocation: the ordinary physical path and the
// finite service tick call exactly this helper with a decoded key. Callers
// own the busy guard; this proc never touches h.busy or p.busy. It does
// mark in_handler so focus/resize hooks delivered reentrantly from
// inside the callback latch interruption instead of resampling.
@(private)
invoke_reading_key :: proc(h: ^Host, key: Reading_Key) -> Error {
	was := h.in_handler
	h.in_handler = true
	defer h.in_handler = was
	return h.read_key(h.client.user, h.panel, key)
}

@(private)
host_read_key :: proc(w: ^window.Window, user: rawptr, ev: window.Key) -> bool {
	h := (^Host)(user)
	if h.failed || h.busy || h.frames.closing || h.read_key == nil {return false}
	if h.session != nil {return true} // consume physical keys during a finite run
	if !h.active {return false}
	key,ok := reading_key(ev)
	if !ok {return false}
	h.busy = true
	defer h.busy = false
	if err := invoke_reading_key(h,key); err != .None {
		fail(h,err)
	} else if h.panel.dirty && w != nil {
		window.request_display(w)
	}
	return true
}

// Replace read-only content on the owner thread. Keep the panel and its
// generation counters stable so late frame completions cannot clear new damage.
replace_reading :: proc(p: ^Panel, text: string, store: ^rich.Rich_Store) -> Error {
	if p == nil || !p.ready {return .Closed}
	if (p.adapters != 0 && !p.reading) || p.busy != 0 || p.focused || p.comp.active || p.media_attached || p.dragging {return .Busy}
	if !generation_ok(p) {return .Overflow}
	p.busy += 1
	defer p.busy -= 1
	next: rc.Rich_Commands
	if err := rc.init(&next,text,store,p.allocator); err != .None {return command_error(err)}
	rc.destroy(&p.cmds)
	p.cmds = next
	p.reveal,p.has_pref,p.scroll_y = false,false,0
	bump(p,true)
	return .None
}

reading_viewport :: proc(user: rawptr, metrics: window.Metrics, active: bool) -> Viewport {
	margin := min(32.0,metrics.width/8,metrics.height/8)
	box := Viewport{metrics=metrics}
	box.bounds = {margin,margin,metrics.width-2*margin,metrics.height-2*margin}
	box.clip = box.bounds
	return box
}

run_reader :: proc(p: ^Panel, title: string, user: rawptr, handler: Reading_Handler, media := rp.Media_Provider{}) -> (ok,safe: bool) {
	if handler == nil {return false,true}
	result,err := run_window(p,{title=title,width=820,height=720,activate=true},
	                         {user=user,viewport=reading_viewport,media=media},handler)
	return err == .None,window.result_ok(result) && err != .GPU
}
