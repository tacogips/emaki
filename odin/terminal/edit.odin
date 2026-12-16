package emaki_terminal

import "core:strings"
import "../document"
import "../vim"

// ---------------------------------------------------------------------------
// Containment guard

@(private)
guard_basic :: proc(s: ^Session) -> Edit_Status {
	if s.phase != .Ready {
		return .Rejected_Phase
	}
	if !s.focused {
		return .Rejected_Focus
	}
	if s.owner == .Hop {
		return .Rejected_Owner
	}
	return .Applied
}

@(private)
current_prompt :: proc(s: ^Session) -> string {
	row := document.document_line_at_offset(&s.doc, s.prompt_start)
	start := document.document_line_range(&s.doc, row).from
	return document.document_text(&s.doc)[start:s.prompt_start]
}

// Check an entire provisional IME tail without publishing an edit.
session_accepts_tail :: proc(s: ^Session, tail: string) -> bool {
	check(s)
	return s.phase == .Ready && valid_input(tail) &&
	       (s.accept_row == nil || s.accept_row(current_prompt(s), "", tail, ""))
}

// Validate a raw replacement [f,t) by `ins` against invariant 1 without mutating.
@(private)
guard_replace :: proc(s: ^Session, f, t: uint, ins: string) -> Edit_Status {
	if st := guard_basic(s); st != .Applied {
		return st
	}
	n := document.document_len(&s.doc)
	if f > t || f < s.prompt_start || t > n {
		return .Rejected_Range
	}
	if floor_boundary(s, f) != f || floor_boundary(s, t) != t {
		return .Rejected_Boundary
	}
	if !valid_input(ins) {
		return .Rejected_Input
	}
	if s.accept_row != nil {
		d := document.document_text(&s.doc)
		if !s.accept_row(current_prompt(s), d[s.prompt_start:f], ins, d[t:]) {
			return .Rejected_Input
		}
	}
	return .Applied
}

// Apply a guarded replacement. `detach` ends history browsing (a user edit);
// recall passes false. On success the selection collapses at f + |ins| and the
// revision advances. On any non-Applied status nothing changed.
@(private)
apply_replace :: proc(s: ^Session, f, t: uint, ins: string, detach: bool) -> (Edit_Status, Error) {
	if st := guard_replace(s, f, t, ins); st != .Applied {
		return st, .None
	}
	if s.revision == max(u64) {
		return .Failed, .Overflow
	}
	applied, derr := document.document_apply_edit(&s.doc, document.edit_make(f, t, ins))
	if derr != .None {
		return .Failed, from_doc_error(derr)
	}
	if !applied {
		return .Rejected_Range, .None
	}
	s.revision += 1
	s.selection = document.selection_cursor(f + uint(len(ins)))
	if detach {
		drop_browse(s)
	}
	return .Applied, .None
}

// session_replace is the raw replacement of [from,to) by `insert` in the editable
// tail. Containment, in order: Ready, focused, not under Hop, P <= from <= to <= N,
// exact scalar boundaries, valid insertion without CR, LF or NUL, and a
// representable size. D[0:P], P and every span are unchanged on success.
session_replace :: proc(s: ^Session, from, to: uint, insert: string) -> (Edit_Status, Error) {
	check(s)
	return apply_replace(s, from, to, insert, true)
}

// ---------------------------------------------------------------------------
// Typing, deletion and clipboard transitions

// Typed text replaces the selection intersected with the tail; a selection before
// P snaps to P (Rust insert_shell_text). Requires Insert mode.
session_insert_text :: proc(s: ^Session, text: string) -> (Edit_Status, Error) {
	check(s)
	if st := guard_basic(s); st != .Applied {
		return st, .None
	}
	if !vim.allows_text_input(&s.vim) || vim.mode(&s.vim) != .Insert {
		return .Rejected_Mode, .None
	}
	if len(text) == 0 {
		return .Rejected_Input, .None
	}
	from := max(document.selection_from(s.selection), s.prompt_start)
	to := max(document.selection_to(s.selection), s.prompt_start)
	return apply_replace(s, from, to, text, true)
}

// Backspace in Insert: delete the selection intersected with the tail, or the
// previous scalar when the caret is after P. Nothing happens at P or over only
// protected text (status Rejected_Range).
session_backspace :: proc(s: ^Session) -> (Edit_Status, Error) {
	check(s)
	if st := guard_basic(s); st != .Applied {
		return st, .None
	}
	if vim.mode(&s.vim) != .Insert {
		return .Rejected_Mode, .None
	}
	from, to: uint
	if document.selection_is_empty(s.selection) {
		if s.selection.head <= s.prompt_start {
			return .Rejected_Range, .None
		}
		from = max(document.document_prev_char_boundary(&s.doc, s.selection.head), s.prompt_start)
		to = s.selection.head
	} else {
		from = max(document.selection_from(s.selection), s.prompt_start)
		to = max(document.selection_to(s.selection), s.prompt_start)
	}
	if from >= to {
		return .Rejected_Range, .None
	}
	return apply_replace(s, from, to, "", true)
}

// Cut removes a nonempty selection that lies wholly in the tail. The host writes
// the clipboard first and calls this only after the write succeeded.
session_cut :: proc(s: ^Session) -> (Edit_Status, Error) {
	check(s)
	if st := guard_basic(s); st != .Applied {
		return st, .None
	}
	from := document.selection_from(s.selection)
	to := document.selection_to(s.selection)
	if from >= to || from < s.prompt_start {
		return .Rejected_Range, .None
	}
	return apply_replace(s, from, to, "", true)
}

// Paste is one validated replacement of a selection wholly in the tail (or a
// caret in the tail). A selection reaching before P is refused, not clipped.
session_paste :: proc(s: ^Session, text: string) -> (Edit_Status, Error) {
	check(s)
	if st := guard_basic(s); st != .Applied {
		return st, .None
	}
	if vim.mode(&s.vim) != .Insert {
		return .Rejected_Mode, .None
	}
	if len(text) == 0 {
		return .Rejected_Input, .None
	}
	from := document.selection_from(s.selection)
	to := document.selection_to(s.selection)
	if from < s.prompt_start {
		return .Rejected_Range, .None
	}
	return apply_replace(s, from, to, text, true)
}

// ---------------------------------------------------------------------------
// Selection and navigation

// session_select sets a directed selection, clamped to [0,N] and floored to scalar
// boundaries. Navigation never grants edit authority. A changed selection ends an
// active Hop capture.
session_select :: proc(s: ^Session, anchor, head: uint) -> Transition {
	check(s)
	if s.phase == .Closed {
		return {}
	}
	next := document.Selection{floor_boundary(s, anchor), floor_boundary(s, head)}
	if next == s.selection {
		return {}
	}
	s.selection = next
	tr := Transition{changed = true}
	if s.owner == .Hop {
		s.owner = .Ordinary
		tr.owner_cancelled = true
		tr.lost = .Hop
	}
	return tr
}

// Cmd+A: the input in Insert, the whole transcript plus tail otherwise.
session_select_all :: proc(s: ^Session) -> Transition {
	check(s)
	n := document.document_len(&s.doc)
	if vim.mode(&s.vim) == .Insert {
		return session_select(s, s.prompt_start, n)
	}
	return session_select(s, 0, n)
}

// session_enter_normal switches to Normal without moving the selection (the Hop
// button). It does nothing while another owner holds the input.
session_enter_normal :: proc(s: ^Session) -> bool {
	check(s)
	if s.phase == .Closed || s.owner != .Ordinary {
		return false
	}
	if vim.mode(&s.vim) == .Normal && !vim.snapshot(&s.vim).has_prompt {
		return false
	}
	vim.handle_escape(&s.vim)
	return true
}

// session_enter_insert is Normal i/a/A: leave pending Vim state, snap the head
// into [P,N] (or EOF for `A`) and enter Insert.
session_enter_insert :: proc(s: ^Session, to_eof: bool) -> bool {
	check(s)
	if s.phase == .Closed || !s.focused || s.owner != .Ordinary {
		return false
	}
	if vim.mode(&s.vim) != .Insert {
		vim.handle_escape(&s.vim)
		vim.tap_mode(&s.vim)
	}
	n := document.document_len(&s.doc)
	head := n if to_eof else min(max(s.selection.head, s.prompt_start), n)
	s.selection = document.selection_cursor(floor_boundary(s, head))
	return true
}

// ---------------------------------------------------------------------------
// Focus and input ownership

// Blur cancels Hop and composition, clears pending Vim prefixes and blocks input.
// It leaves a running job alone.
session_set_focus :: proc(s: ^Session, focused: bool) -> Transition {
	check(s)
	if s.phase == .Closed || s.focused == focused {
		return {}
	}
	s.focused = focused
	tr := Transition{changed = true}
	if !focused {
		if s.owner != .Ordinary {
			tr.owner_cancelled = true
			tr.lost = s.owner
			s.owner = .Ordinary
		}
		vim.blur(&s.vim)
	}
	return tr
}

// session_begin_owner records that the view started a Hop capture (Normal mode, no
// pending prompt) or an IME composition (Ready Insert). It refuses when another
// owner is active, focus is missing or the phase forbids it.
session_begin_owner :: proc(s: ^Session, owner: Owner) -> bool {
	check(s)
	if s.phase == .Closed || !s.focused || s.owner != .Ordinary {
		return false
	}
	snap := vim.snapshot(&s.vim)
	switch owner {
	case .Ordinary:
		return false
	case .Hop:
		if snap.mode != .Normal || snap.has_prompt || len(snap.pending) != 0 {
			return false
		}
	case .Composing:
		if s.phase != .Ready || snap.mode != .Insert {
			return false
		}
	}
	s.owner = owner
	return true
}

// session_end_owner reports completion, failure or cancellation of the capture.
session_end_owner :: proc(s: ^Session) -> bool {
	check(s)
	if s.owner == .Ordinary {
		return false
	}
	s.owner = .Ordinary
	return true
}

// session_jump lands a Hop jump. `revision` is the document revision the labels
// were computed from; a different value cancels the capture as stale.
session_jump :: proc(s: ^Session, byte: uint, revision: u64) -> Jump_Status {
	check(s)
	if s.owner != .Hop {
		return .Rejected_Owner
	}
	if s.phase == .Closed || !s.focused {
		s.owner = .Ordinary
		return .Rejected_Focus
	}
	if revision != s.revision {
		s.owner = .Ordinary
		return .Stale
	}
	if byte > document.document_len(&s.doc) || floor_boundary(s, byte) != byte {
		s.owner = .Ordinary
		return .Rejected_Range
	}
	s.owner = .Ordinary
	s.selection = document.selection_cursor(byte)
	return .Applied
}

// ---------------------------------------------------------------------------
// History

// session_history_step recalls older (dir < 0) or newer (dir > 0) input. First Up
// saves the exact tail as the draft; Down past the newest restores it. Idle Down and
// an empty history are identities. Recall replaces exactly [P,N) and puts the
// caret at EOF. It needs a focused Ready Insert session under ordinary input.
session_history_step :: proc(s: ^Session, dir: int) -> (changed: bool, err: Error) {
	check(s)
	if guard_basic(s) != .Applied || vim.mode(&s.vim) != .Insert {
		return false, .None
	}
	n := uint(len(s.history))
	if n == 0 || dir == 0 {
		return false, .None
	}
	n_doc := document.document_len(&s.doc)
	new_draft: string
	text: string
	next_index: uint
	restore := false
	if dir < 0 {
		if s.browsing {
			next_index = s.browse_index - 1 if s.browse_index > 0 else 0
		} else {
			tail := string(document.document_text(&s.doc)[int(s.prompt_start):])
			cerr: Error
			new_draft, cerr = clone_str(tail, s.allocator)
			if cerr != .None {
				return false, cerr
			}
			next_index = n - 1
		}
		text = s.history[int(next_index)]
	} else {
		if !s.browsing {
			return false, .None
		}
		if s.browse_index + 1 < n {
			next_index = s.browse_index + 1
			text = s.history[int(next_index)]
		} else {
			restore = true
			text = s.draft
		}
	}
	st, rerr := apply_replace(s, s.prompt_start, n_doc, text, false)
	if st != .Applied {
		if new_draft != "" {
			delete(new_draft, s.allocator)
		}
		return false, rerr
	}
	if restore {
		drop_browse(s)
	} else {
		if !s.browsing {
			s.draft = new_draft
			s.browsing = true
		}
		s.browse_index = next_index
	}
	return true, .None
}

@(private)
trim_command :: proc(tail: string) -> string {
	return strings.trim_space(tail)
}
