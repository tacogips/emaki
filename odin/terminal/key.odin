package emaki_terminal

import "../document"
import "../vim"

// session_key routes one key press (GPUI-style key string, "escape", "up", "h", ...).
// It never submits: Return is not consumed here; the host calls session_submit with
// a fresh delivery serial. Typing printable text is not done here either: the host
// calls session_insert_text (or the IME text client) once per event.
//
// Routing: close and focus first; Hop and composition own their keys; Ctrl-C stops a
// running job; Normal f/s request a Hop capture and i/a/A enter Insert; Insert
// Up/Down/Backspace/Left/Right are handled here; everything else goes to the Vim
// controller, staged on a clone so a rejected edit cannot publish register changes.
session_key :: proc(s: ^Session, key: string, ctrl: bool) -> (res: Key_Result) {
	check(s)
	if s.phase == .Closed || !s.focused {
		return
	}
	switch s.owner {
	case .Hop:
		res.consumed = true // the Hop session owns every key, including Return
		return
	case .Composing:
		return // the IME owns the key
	case .Ordinary:
	}

	if ctrl && key == "c" && (s.phase == .Running || s.phase == .Cancelling) {
		res.consumed = true
		res.redraw = true
		res.stop, res.changed = session_cancel(s)
		return
	}

	snap := vim.snapshot(&s.vim)
	mode := snap.mode
	if mode == .Normal && !ctrl && !snap.has_prompt && len(snap.pending) == 0 {
		switch key {
		case "f":
			res.consumed = true
			res.hop = .Word
			return
		case "s":
			res.consumed = true
			res.hop = .Line
			return
		case "i", "a", "A":
			session_enter_insert(s, key == "A")
			res.consumed = true
			res.changed = true
			res.redraw = true
			return
		}
	}

	if mode == .Insert && !ctrl {
		switch key {
		case "enter":
			return // Return is the host's explicit submit, never a key effect
		case "up", "down":
			res.consumed = true
			changed, err := session_history_step(s, -1 if key == "up" else 1)
			res.err = err
			res.changed = changed
			res.redraw = changed
			return
		case "backspace":
			st, err := session_backspace(s)
			res.consumed = true
			res.err = err
			res.changed = st == .Applied
			res.redraw = res.changed
			return
		case "left", "right":
			res.consumed = true
			head := s.selection.head
			next: uint
			if key == "left" {
				next = max(document.document_prev_char_boundary(&s.doc, head), s.prompt_start) if head > s.prompt_start else head
			} else {
				next = document.document_next_char_boundary(&s.doc, head)
			}
			sel := document.selection_cursor(next)
			res.changed = sel != s.selection
			res.redraw = res.changed
			s.selection = sel
			return
		}
	}

	return key_vim(s, key, ctrl)
}

// Delegate to the Vim controller on a staged clone.
@(private)
key_vim :: proc(s: ^Session, key: string, ctrl: bool) -> (res: Key_Result) {
	stage: vim.Controller
	if verr := vim.controller_clone(&stage, &s.vim, s.allocator); verr != .None {
		res.err = from_vim_error(verr)
		return
	}
	published := false
	defer if !published {
		vim.controller_destroy(&stage)
	}

	consumed, eff, verr := vim.handle_key(&stage, key, ctrl, &s.doc, s.selection)
	if verr != .None {
		res.err = from_vim_error(verr)
		return
	}
	res.consumed = consumed
	before_sel := s.selection
	before_rev := s.revision
	mode_before := vim.mode(&s.vim)

	#partial switch eff.kind {
	case .Move:
		n := document.document_len(&s.doc)
		clamped := document.selection_clamp(eff.selection, n)
		next := document.Selection{floor_boundary(s, clamped.anchor), floor_boundary(s, clamped.head)}
		s.selection = next
	case .Replace:
		// The shell-line-only guard. A rejected edit publishes nothing from the
		// staged controller; only the pending prefix and count are cleared.
		st, rerr := apply_replace(s, eff.from, eff.to, eff.insert, true)
		if rerr != .None {
			res.err = rerr
			res.consumed = false
			return
		}
		if st != .Applied {
			vim.blur(&s.vim)
			res.consumed = true
			res.redraw = true
			return
		}
	}
	// Publish the staged controller. The old one is destroyed first; the stage is
	// moved, not copied, and is not destroyed again.
	vim.controller_destroy(&s.vim)
	s.vim = stage
	published = true

	res.changed = s.selection != before_sel || s.revision != before_rev || vim.mode(&s.vim) != mode_before
	res.redraw = consumed || res.changed
	return
}
