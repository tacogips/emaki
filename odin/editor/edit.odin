package editor

import "../decor"
import "../document"
import "../heightmap"
import hl "../highlight"
import "../vim"

// Loads a new clean baseline and stages the unrecorded change for history.
engine_set_doc :: proc(e: ^Engine, text: string) -> Error {
	check(e)
	if e.revision == max(u64) {
		return .Overflow
	}
	staged: document.Document
	if derr := document.document_init(&staged, text, e.allocator); derr != .None {
		return from_doc(derr)
	}
	defer document.document_destroy(&staged)
	baseline, berr := clone_text(text, e.allocator)
	if berr != .None {
		return berr
	}
	pending: document.Edit_Pending
	if document.history_undo_depth(&e.history) != 0 || document.history_redo_depth(&e.history) != 0 {
		old := document.document_text(&e.doc)
		from, to, ins := document.text_replacement(old, document.document_text(&staged))
		var_err: document.Error
		pending, var_err = document.edit_history_stage_pending(&e.history, from, old[int(from):int(to)], ins)
		if var_err != .None {
			free_text(baseline, e.allocator)
			return from_doc(var_err)
		}
	}
	// Commit: nothing below can fail recoverably.
	document.document_swap_contents(&e.doc, &staged)
	document.edit_history_commit_pending(&e.history, pending)
	free_text(e.clean_baseline, e.allocator)
	e.clean_baseline = baseline
	e.selection = document.selection_cursor(0)
	e.composition = {}
	e.has_preferred_col = false
	e.preferred_col = 0
	heightmap.set_line_count(&e.hm, document.document_line_count(&e.doc))
	e.scroll_top = 0
	if v := cur_vim(e); v.ready {
		vim.on_document_boundary(v)
	}
	publish_reset(e)
	return .None
}

// Applies an edit after filtering and staging its state changes.
engine_apply_edit :: proc(
	e: ^Engine,
	edit: document.Edit,
	next_sel: document.Selection,
	event: document.User_Event,
	record_history: bool,
) -> (
	applied: bool,
	err: Error,
) {
	check(e)
	changed := edit.from != edit.to || len(edit.insert) != 0
	if !document.allow_transaction(e.read_only, changed, event) {
		return false, .None
	}
	if e.revision == max(u64) {
		return false, .Overflow
	}
	shape, ok, aerr := document.document_edit_shape(&e.doc, edit)
	if !ok do return false, from_doc(aerr)
	first_line, last_line := shape.first_line, shape.last_line
	line_delta := int(shape.line_count) - int(document.document_line_count(&e.doc))
	next := document.Selection {
		document.document_clamp_after_edit(&e.doc, edit, next_sel.anchor),
		document.document_clamp_after_edit(&e.doc, edit, next_sel.head),
	}
	comp := e.composition
	if comp.present {
		mapped, mok := document.range_map_through(comp.range, edit)
		if !mok {
			return false, .Overflow
		}
		comp.range = mapped
	}

	safe_edit := edit
	owned: string
	defer free_text(owned, e.allocator)
	if document.document_borrows(&e.doc, edit.insert) || document.edit_history_borrows_pending(&e.history, edit.insert) {
		cerr: Error
		owned, cerr = clone_text(edit.insert, e.allocator)
		if cerr != .None do return false, cerr
		safe_edit.insert = owned
	}
	room, rerr := document.document_room_stage(&e.doc, shape.text_len, shape.line_count)
	if rerr != .None do return false, from_doc(rerr)
	defer document.document_room_destroy(&room)

	// Stage the decoration mapping in a temporary copy so a failure leaves the
	// live store (and every borrow into it) untouched. Two empty tables map to a
	// no-op, so they are never staged. Mapping reads only edit.from, edit.to and
	// len(edit.insert), in old coordinates.
	staged_decor: decor.Decor_Store
	defer decor.store_destroy(&staged_decor)
	map_decor := len(e.decor_store.marks) != 0 || len(e.decor_store.formats) != 0
	if map_decor {
		if cerr := decor.store_clone(&staged_decor, &e.decor_store, e.allocator); cerr != .None {
			return false, from_decor(cerr)
		}
		if merr := decor.store_map_through_edit(&staged_decor, edit); merr != .None {
			return false, from_decor(merr)
		}
	}

	record: document.Edit_Record
	defer document.edit_record_destroy(&record)
	pending: document.Edit_Pending
	if changed {
		removed := document.document_text(&e.doc)[int(edit.from):int(edit.to)]
		herr: document.Error
		if record_history {
			record, herr = document.edit_history_stage_record(&e.history, edit.from, removed, safe_edit.insert, e.selection, next)
		} else {
			pending, herr = document.edit_history_stage_pending(&e.history, edit.from, removed, safe_edit.insert)
		}
		if herr != .None do return false, from_doc(herr)
	}
	document.document_room_commit(&e.doc, &room)
	document.document_splice_counted(&e.doc, safe_edit.from, safe_edit.to, safe_edit.insert, last_line - first_line)
	if record_history && changed {
		document.edit_history_commit_record(&e.history, &record)
	} else {
		document.edit_history_commit_pending(&e.history, pending)
	}
	if map_decor {
		// Exchange only the owned tables and revision. The live store keeps its
		// address, uid, allocator and ready flag; the deferred destroy frees the
		// retired tables through the temporary (same allocator).
		e.decor_store.marks, staged_decor.marks = staged_decor.marks, e.decor_store.marks
		e.decor_store.formats, staged_decor.formats = staged_decor.formats, e.decor_store.formats
		e.decor_store.revision, staged_decor.revision = staged_decor.revision, e.decor_store.revision
	}
	e.selection = next
	e.composition = comp
	e.has_preferred_col = false
	e.preferred_col = 0
	heightmap.set_line_count(&e.hm, document.document_line_count(&e.doc))
	e.transition = Transition {
		kind         = .Edit,
		old_revision = e.revision,
		new_revision = e.revision + 1,
		first_line   = first_line,
		last_line    = last_line,
		line_delta   = line_delta,
	}
	if e.lexer.ready {
		hl.invalidate_from(&e.lexer, first_line, last_line, line_delta) // allocation free
	}
	e.revision += 1
	return true, .None
}

@(private)
restore :: proc(e: ^Engine, undo: bool) -> (applied: bool, err: Error) {
	check(e)
	depth := document.history_undo_depth(&e.history) if undo else document.history_redo_depth(&e.history)
	if depth == 0 {
		return false, .None
	}
	if e.revision == max(u64) {
		return false, .Overflow
	}
	route, found, herr := document.edit_history_stage_restore(&e.history, undo)
	if herr != .None || !found do return false, from_doc(herr)
	n := document.document_len(&e.doc)
	lines := document.document_line_count(&e.doc)
	max_n, max_lines := n, lines
	for part in route.parts[:route.count] {
		pos := len(part.text) if part.backward else 0
		for _, i in part.steps {
			_, removed, inserted := route_step(part, i, &pos)
			n = n - uint(len(removed)) + uint(len(inserted))
			lines = lines - document.text_lf_count(removed) + document.text_lf_count(inserted)
			max_n, max_lines = max(max_n, n), max(max_lines, lines)
		}
	}
	room, rerr := document.document_room_stage(&e.doc, max_n, max_lines)
	if rerr != .None do return false, from_doc(rerr)
	document.document_room_commit(&e.doc, &room)
	for part in route.parts[:route.count] {
		pos := len(part.text) if part.backward else 0
		for _, i in part.steps {
			at, removed, inserted := route_step(part, i, &pos)
			document.document_splice(&e.doc, at, at + uint(len(removed)), inserted)
		}
	}
	document.edit_history_commit_restore(&e.history, undo)
	saved := route.sel
	e.selection = document.selection_clamp(saved, document.document_len(&e.doc))
	heightmap.set_line_count(&e.hm, document.document_line_count(&e.doc))
	engine_scroll_to_caret(e)
	publish_reset(e)
	return true, .None
}

// lifetime: the returned strings borrow the route's history payload.
@(private)
route_step :: proc(part: document.Edit_Route_Part, i: int, pos: ^int) -> (uint, string, string) {
	s := part.steps[len(part.steps) - 1 - i] if part.backward else part.steps[i]
	n := int(s.removed + s.inserted)
	if part.backward do pos^ -= n
	mid := pos^ + int(s.removed)
	end := pos^ + n
	removed, inserted := string(part.text[pos^:mid]), string(part.text[mid:end])
	if part.backward do return s.from, inserted, removed
	pos^ = end
	return s.from, removed, inserted
}
