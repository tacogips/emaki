package readline

import "core:unicode/utf8"
import "../document"
import "../vim"

// The host owns modifier checks, focus and composition. Resolve only after
// the active editing mode has accepted Control bindings.
command :: proc(letter: rune) -> string {
	switch letter {
	case 'a': return "home"
	case 'e': return "end"
	case 'f': return "right"
	case 'b': return "left"
	case 'p': return "up"
	case 'n': return "down"
	case 'h': return "backspace"
	case 'd': return "delete"
	case 'k': return "kill-end"
	case 'u': return "kill-start"
	case 'w': return "delete-word"
	}
	return ""
}

// Return a half-open UTF-8 range in the current document. Empty ranges
// leave both the selection and undo history untouched. Only Ctrl-W treats
// a selection as the deletion target. Ctrl-K/U start at its moving end.
deletion :: proc(doc: ^document.Document, sel: document.Selection, name: string) -> (from, to: uint, event: document.User_Event) {
	head := document.document_clamp_char_boundary(doc, sel.head)
	switch name {
	case "kill-end":
		end := document.document_line_range(doc, document.document_line_at_offset(doc, head)).to
		if head >= end {end = document.document_next_char_boundary(doc, head)}
		return head, end, .Delete_Forward
	case "kill-start":
		start := document.document_line_range(doc, document.document_line_at_offset(doc, head)).from
		return start, head, .Delete_Backward
	case "delete-word":
		if !document.selection_is_empty(sel) {
			return document.selection_from(sel), document.selection_to(sel), .Delete_Backward
		}
		return prev_word_boundary(document.document_text(doc), head), head, .Delete_Backward
	}
	return head, head, .Delete_Backward
}

// Share the exact Unicode classes already checked against the Rust toolchain.

// Skip whitespace backwards, then consume one contiguous word or punctuation run.
@(private)
prev_word_boundary :: proc(text: string, head: uint) -> uint {
	i := int(head)
	for i > 0 {
		r, w := utf8.decode_last_rune_in_string(text[:i])
		if !vim.is_white_space(r) {
			break
		}
		i -= w
	}
	if i == 0 {
		return 0
	}
	first, w := utf8.decode_last_rune_in_string(text[:i])
	target := vim.is_word_char(first)
	i -= w
	for i > 0 {
		r, rw := utf8.decode_last_rune_in_string(text[:i])
		if vim.is_white_space(r) || vim.is_word_char(r) != target {
			break
		}
		i -= rw
	}
	return uint(i)
}
