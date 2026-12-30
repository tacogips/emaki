#+build darwin
package emaki_workspace_host

// The history half of the Stream pane: which pointer and key events belong to
// it. Selection, copy, lasso and labels live in odin/composer/native. See
// docs/migration/emaki-stream-history.md.

import composer "../composer"
import cn "../composer/native"
import sw "../strip_window"
import window "../../vendor/gekko/window"

// A press outside the input starts in the history; the rest of that gesture
// follows it. Not routed means the event belongs to the input.
stream_history_pointer :: proc(b: ^Pane_Box, ev: sw.Pointer_Event) -> (reply: sw.Reply, routed: bool) {
	s := b.stream
	a := &s.adapter
	switch ev.phase {
	case .Down:
		if !stream_layout(b) {return {}, false}
		if cn.embedded_input_hit(a, ev.window.x, ev.window.y) {
			cn.history_leave(a)
			return {}, false
		}
		if !cn.history_press(a, ev.window.x, ev.window.y, .Shift in ev.mods, .Option in ev.mods) {
			return {handled = true}, true
		}
		s.history_drag = true
		return {handled = true, damage = true, capture = .Acquire}, true
	case .Move:
		if !s.history_drag {return {}, false}
		_ = stream_layout(b)
		_ = cn.history_drag(a, ev.window.x, ev.window.y)
		return {handled = true, damage = true}, true
	case .Up:
		if !s.history_drag {return {}, false}
		s.history_drag = false
		_ = stream_layout(b)
		_ = cn.history_release(a, ev.window.x, ev.window.y)
		return {handled = true, damage = true, capture = .Release}, true
	}
	return {}, false
}

// A refused clipboard write keeps everything; a refused allocation is a failure.
@(private = "file")
stream_history_copy :: proc(b: ^Pane_Box) {
	clip := workspace_clipboard(b)
	if _, err := cn.history_copy(&b.stream.adapter, clip.user, clip.write); err != .None {fail(b.ws, .Allocation)}
}

// Label keys arrive as text, so a native key down has to carry its characters.
stream_wants_chars :: proc(b: ^Pane_Box) -> bool {
	return b.stream != nil && b.stream.open && (cn.history_hop_active(&b.stream.adapter) || cn.history_vim_live(&b.stream.adapter))
}

// Not owned means the key is the input's.
stream_history_key :: proc(b: ^Pane_Box, ev: sw.Key_Event) -> (reply: sw.Reply, owned: bool) {
	a := &b.stream.adapter
	done := sw.Reply{handled = true, damage = true}
	if cn.history_hop_active(a) {
		if ev.code == window.KEY_ESCAPE {
			_ = cn.history_escape(a)
			return done, true
		}
		return {}, true
	}
	key := ev.shortcut if ev.shortcut != 0 else rune_for_code(ev.code)
	command := ev.mods == {.Command}
	if composer.controller_marked(&b.stream.controller) {
		if !command || key != 'c' || !cn.history_can_copy(a) {return {}, false}
		stream_history_copy(b)
		return done, true
	}
	if command && key == 'j' {
		_ = cn.history_hop_start(a)
		return done, true
	}
	if command && key == 'c' && cn.history_can_copy(a) {
		stream_history_copy(b)
		return done, true
	}
	if !a.history.active {
		if ev.code == window.KEY_ESCAPE && ev.mods == {} && cn.history_escape(a) {return done, true}
		return {}, false
	}
	if command && key == 'a' {
		_ = cn.history_key(a, .Select_All, false)
		return done, true
	}
	if ev.mods - {.Shift} == {} {
		move: cn.History_Key
		moves := true
		switch ev.code {
		case window.KEY_LEFT: move = .Left
		case window.KEY_RIGHT: move = .Right
		case window.KEY_UP: move = .Up
		case window.KEY_DOWN: move = .Down
		case window.KEY_HOME: move = .Home
		case window.KEY_END: move = .End
		case: moves = false
		}
		if moves {
			_ = cn.history_key(a, move, .Shift in ev.mods)
			return done, true
		}
	}
	if ev.mods == {.Control} && ev.code == window.KEY_LEFT_BRACKET {
		_ = cn.history_vim_key(a, ev.code, "[", false, true, false)
		return done, true
	}
	if .Command not_in ev.mods && .Control not_in ev.mods {
		switch ev.code {
		case window.KEY_RETURN, window.KEY_KEYPAD_ENTER, window.KEY_DELETE, window.KEY_ESCAPE:
			_ = cn.history_vim_key(a, ev.code, "", .Shift in ev.mods, false, .Option in ev.mods)
			return done, true
		}
		return {}, true // printable characters follow as a Text_Event
	}
	cn.history_leave(a)
	return {}, false
}
