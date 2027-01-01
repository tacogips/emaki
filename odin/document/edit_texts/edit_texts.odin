// Reconstructs whole-text history for test and replay observers.
package edit_texts

import "base:runtime"
import "core:strings"
import ".."

// The caller owns all strings and the result slice. Release them with destroy.
stack :: proc(h: ^document.Edit_History, live: string, undo: bool, allocator := context.allocator) -> ([]document.History_Entry_View, bool) {
	depth := document.history_undo_depth(&h.core) if undo else document.history_redo_depth(&h.core)
	if depth == 0 do return nil, true
	entries, err := make([]document.History_Entry_View, int(depth), allocator)
	if err != nil do return nil, false
	published := false
	defer if !published do destroy(entries, allocator)
	cursor, cerr := strings.clone(live, allocator)
	if cerr != nil do return nil, false
	defer delete(cursor, allocator)
	if !walk(&cursor, h.steps[:], h.text[:], true, allocator) do return nil, false
	if undo && h.at_before {
		next, ok := document.edit_history_redo_at(&h.core, document.history_redo_depth(&h.core) - 1)
		if !ok || !walk(&cursor, next.bridge, next.bridge_text, true, allocator) do return nil, false
	}
	at := document.edit_history_undo_at if undo else document.edit_history_redo_at
	for i := int(depth) - 1; i >= 0; i -= 1 {
		e, ok := at(&h.core, uint(i))
		if !ok do return nil, false
		v := &entries[i]
		v.before_sel, v.after_sel, v.bytes = e.before_sel, e.after_sel, e.bytes
		if undo {
			v.after_doc, err = strings.clone(cursor, allocator)
			if err != nil || !replace(&cursor, e.from, e.inserted, e.removed, allocator) do return nil, false
			v.before_doc, err = strings.clone(cursor, allocator)
			if err != nil do return nil, false
			if i > 0 && !walk(&cursor, e.bridge, e.bridge_text, true, allocator) do return nil, false
		} else {
			if (i != int(depth) - 1 || !h.at_before) && !walk(&cursor, e.bridge, e.bridge_text, false, allocator) {
				return nil, false
			}
			v.before_doc, err = strings.clone(cursor, allocator)
			if err != nil || !replace(&cursor, e.from, e.removed, e.inserted, allocator) do return nil, false
			v.after_doc, err = strings.clone(cursor, allocator)
			if err != nil do return nil, false
		}
	}
	published = true
	return entries, true
}

destroy :: proc(entries: []document.History_Entry_View, allocator := context.allocator) {
	for entry in entries {
		delete(entry.before_doc, allocator)
		delete(entry.after_doc, allocator)
	}
	delete(entries, allocator)
}

@(private)
walk :: proc(cursor: ^string, steps: []document.Edit_Step, text: []u8, backward: bool, allocator: runtime.Allocator) -> bool {
	pos := len(text) if backward else 0
	for _, i in steps {
		step := steps[len(steps) - 1 - i] if backward else steps[i]
		bytes := step.removed + step.inserted
		available := pos if backward else len(text) - pos
		if bytes > uint(available) do return false
		if backward do pos -= int(bytes)
		mid := pos + int(step.removed)
		end := pos + int(bytes)
		removed, inserted := string(text[pos:mid]), string(text[mid:end])
		if backward do removed, inserted = inserted, removed
		if !replace(cursor, step.from, removed, inserted, allocator) do return false
		if !backward do pos = end
	}
	return pos == (0 if backward else len(text))
}

@(private)
replace :: proc(cursor: ^string, from: uint, removed, inserted: string, allocator: runtime.Allocator) -> bool {
	old := cursor^
	if from > uint(len(old)) || len(removed) > len(old) - int(from) do return false
	at := int(from)
	end := at + len(removed)
	if old[at:end] != removed do return false
	next, err := strings.concatenate({old[:at], inserted, old[end:]}, allocator)
	if err != nil do return false
	delete(old, allocator)
	cursor^ = next
	return true
}
