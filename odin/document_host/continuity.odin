package document_host

// One Stream feed continued by a fresh bind. The live Host is only read, so a
// refusal leaves it as it was.

import "../document"
import dv "../document_view"

// carry_stream moves the directed selection and the literal search query of src
// into dst. Both endpoints are followed by stable entry id and local byte offset.
// If either has no position, dst keeps the unanchored caret of its fresh bind.
// The query is recomputed on the new text, even when it matches nothing. Other
// source kinds keep their fresh state.
carry_stream :: proc(dst, src: ^Host) -> Error {
	if dst == src {
		return .Invalid_Config
	}
	from, ferr := enter(src)
	if ferr != .None {
		return ferr
	}
	defer leave(from)
	to, terr := enter(dst)
	if terr != .None {
		return terr
	}
	defer leave(to)
	if dv.source_kind(&from.view) != .Stream || dv.source_kind(&to.view) != .Stream {
		return .None
	}
	sel, _ := dv.selection(&from.view)
	anchor, anchored := carried_byte(&to.view, &from.view, sel.anchor)
	head, headed := carried_byte(&to.view, &from.view, sel.head)
	if a, h, kept := dv.resolve_selection(anchor, anchored, head, headed); kept {
		if r := set_sel(to, document.Selection{a, h}); r.err != .None {
			return r.err
		}
	}
	if query, ok := dv.query(&from.view); ok && len(query) > 0 {
		if _, e := dv.search(&to.view, query); e != .None {
			return from_dv(e)
		}
		layout_free(to)
	}
	return .None
}

@(private)
carried_byte :: proc(to, from: ^dv.View, at: uint) -> (uint, bool) {
	id, offset, ok := dv.entry_position(from, at)
	if !ok {
		return 0, false
	}
	return dv.entry_byte(to, id, offset)
}
