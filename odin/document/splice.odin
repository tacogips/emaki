package document

import "core:unicode/utf8"

when ODIN_TEST {
	@(thread_local) text_scanned, text_moved: int
}

Edit_Shape :: struct {first_line, last_line, text_len, line_count: uint}

// Reads the old endpoints and index and validates only the insertion.
document_edit_shape :: proc(doc: ^Document, edit: Edit) -> (Edit_Shape, bool, Error) {
	check_doc(doc)
	n := uint(len(doc.text))
	if !edit_is_wf(edit, n) || !is_boundary(doc.text[:], edit.from) || !is_boundary(doc.text[:], edit.to) {
		return {}, false, .None
	}
	if !utf8.valid_string(edit.insert) do return {}, false, .Invalid_Utf8
	kept := n - (edit.to - edit.from)
	if uint(len(edit.insert)) > MAX_TEXT_LEN - kept do return {}, false, .Overflow
	first := document_line_at_offset(doc, edit.from)
	last := document_line_at_offset(doc, edit.to)
	lines := text_lf_count(edit.insert)
	return {first, first + lines, kept + uint(len(edit.insert)), uint(len(doc.line_starts)) - (last - first) + lines}, true, .None
}

text_lf_count :: proc(text: string) -> uint {
	when ODIN_TEST {text_scanned += len(text)}
	count: uint
	for b in transmute([]u8)text {
		if b == '\n' do count += 1
	}
	return count
}

// Scalar boundary in the result of a validated edit, without constructing it.
document_clamp_after_edit :: proc(doc: ^Document, edit: Edit, offset: uint) -> uint {
	insert_end := edit.from + uint(len(edit.insert))
	n := uint(len(doc.text)) - (edit.to - edit.from) + uint(len(edit.insert))
	pos := min(offset, n)
	if pos == n do return pos
	for pos > 0 {
		b: u8
		if pos < edit.from {
			b = doc.text[int(pos)]
		} else if pos < insert_end {
			b = edit.insert[int(pos - edit.from)]
		} else {
			b = doc.text[int(edit.to + (pos - insert_end))]
		}
		if !is_continuation(b) do break
		pos -= 1
	}
	return pos
}

document_borrows :: proc(doc: ^Document, s: string) -> bool {
	return borrows_storage(doc.text, s)
}

// Owns newly allocated arrays until committed or destroyed.
Document_Room :: struct {text: [dynamic]u8, line_starts: [dynamic]uint}

@(private)
room_capacity :: proc(need, limit: uint) -> int {
	return int(need + min(need / 8 + 64, limit - need))
}

document_room_stage :: proc(doc: ^Document, text_len, line_count: uint) -> (Document_Room, Error) {
	if text_len > MAX_TEXT_LEN || line_count > MAX_TEXT_LEN + 1 do return {}, .Overflow
	room: Document_Room
	if text_len > uint(cap(doc.text)) {
		buf, err := make([dynamic]u8, 0, room_capacity(text_len, MAX_TEXT_LEN), doc.text.allocator)
		if err != nil do return {}, .Out_Of_Memory
		room.text = buf
	}
	if line_count > uint(cap(doc.line_starts)) {
		starts, err := make([dynamic]uint, 0, room_capacity(line_count, MAX_TEXT_LEN + 1), doc.line_starts.allocator)
		if err != nil {
			document_room_destroy(&room)
			return {}, .Out_Of_Memory
		}
		room.line_starts = starts
	}
	return room, .None
}

document_room_commit :: proc(doc: ^Document, room: ^Document_Room) {
	if cap(room.text) != 0 {
		append(&room.text, ..doc.text[:])
		when ODIN_TEST {text_moved += len(doc.text)}
		doc.text, room.text = room.text, doc.text
	}
	if cap(room.line_starts) != 0 {
		append(&room.line_starts, ..doc.line_starts[:])
		when ODIN_TEST {text_moved += size_of(uint) * len(doc.line_starts)}
		doc.line_starts, room.line_starts = room.line_starts, doc.line_starts
	}
	document_room_destroy(room)
}

document_room_destroy :: proc(room: ^Document_Room) {
	delete(room.text)
	delete(room.line_starts)
	room^ = {}
}

// Applies a validated replacement using reserved room. The insertion must
// remain live through the splice and cannot alias the document's storage.
document_splice :: proc(doc: ^Document, from, to: uint, insert: string) {
	document_splice_counted(doc, from, to, insert, text_lf_count(insert))
}

// Caller supplies the insertion LF count from document_edit_shape.
document_splice_counted :: proc(doc: ^Document, from, to: uint, insert: string, insert_lines: uint) {
	assert(edit_is_wf({from, to, insert}, uint(len(doc.text))))
	assert(is_boundary(doc.text[:], from) && is_boundary(doc.text[:], to))
	assert(!document_borrows(doc, insert))
	a := int(document_line_at_offset(doc, from)) + 1
	b := int(document_line_at_offset(doc, to)) + 1
	old_len, old_lines := len(doc.text), len(doc.line_starts)
	delta := len(insert) - int(to - from)
	n := old_len + delta
	index_delta := int(insert_lines) - (b - a)
	lines := old_lines + index_delta
	assert(n <= cap(doc.text) && lines <= cap(doc.line_starts))
	if n > old_len do non_zero_resize(&doc.text, n)
	if delta != 0 {
		copy(doc.text[int(from) + len(insert):n], doc.text[int(to):old_len])
		when ODIN_TEST {text_moved += old_len - int(to)}
	}
	copy(doc.text[int(from):int(from) + len(insert)], transmute([]u8)insert)
	if n < old_len do non_zero_resize(&doc.text, n)

	if lines > old_lines do non_zero_resize(&doc.line_starts, lines)
	index_shift := delta
	if index_delta > 0 {
		for i := old_lines - 1; i >= b; i -= 1 {
			doc.line_starts[i + index_delta] = uint(int(doc.line_starts[i]) + index_shift)
		}
	} else if index_delta < 0 {
		for i in b ..< old_lines {
			doc.line_starts[i + index_delta] = uint(int(doc.line_starts[i]) + index_shift)
		}
	} else if delta != 0 {
		// A typical keystroke shifts offsets in their current slots. Borrow
		// the checked suffix once and update each element through that slice.
		for &start in doc.line_starts[b:old_lines] {
			start = uint(int(start) + index_shift)
		}
	}
	when ODIN_TEST {
		if index_delta != 0 || delta != 0 do text_moved += (old_lines - b) * size_of(uint)
		text_scanned += len(insert)
	}
	for ch, i in transmute([]u8)insert {
		if ch == '\n' {
			doc.line_starts[a] = from + uint(i) + 1
			a += 1
		}
	}
	assert(a == b + index_delta)
	if lines < old_lines do non_zero_resize(&doc.line_starts, lines)
}

// A rejected edit or allocation failure leaves the document and all borrows intact.
document_apply_edit :: proc(doc: ^Document, edit: Edit) -> (bool, Error) {
	shape, ok, err := document_edit_shape(doc, edit)
	if !ok do return false, err
	insert := edit.insert
	owned: string
	defer free_string(owned, doc.text.allocator)
	if document_borrows(doc, insert) {
		owned, err = clone_string(insert, doc.text.allocator)
		if err != .None do return false, err
		insert = owned
	}
	room, rerr := document_room_stage(doc, shape.text_len, shape.line_count)
	if rerr != .None do return false, rerr
	document_room_commit(doc, &room)
	document_splice_counted(doc, edit.from, edit.to, insert, shape.last_line - shape.first_line)
	return true, .None
}

// One replacement turning a into z, with both bounds on shared scalar starts.
text_replacement :: proc(a, z: string) -> (from, to: uint, text: string) {
	n := min(len(a), len(z))
	head := 0
	for head < n && a[head] == z[head] {head += 1}
	for head > 0 && !(scalar_start(a, head) && scalar_start(z, head)) {head -= 1}
	tail := 0
	for tail < n - head && a[len(a)-1-tail] == z[len(z)-1-tail] {tail += 1}
	for tail > 0 && !(scalar_start(a, len(a)-tail) && scalar_start(z, len(z)-tail)) {tail -= 1}
	// Subtract as int before converting. A uint hint would also retype len.
	end_a, end_z := len(a)-tail, len(z)-tail
	return uint(head), uint(end_a), z[head:end_z]
}

@(private)
scalar_start :: proc(s: string, i: int) -> bool {
	// UTF-8 continuation bytes have the form 10xxxxxx.
	return i == 0 || i == len(s) || s[i] & 0xC0 != 0x80
}

