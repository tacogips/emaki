// UTF-16 offset helpers and editor.Engine IME range helpers. These snap to
// scalar boundaries as the historical kit did. Strict native range validation
// stays in ../mac/sync.
package emaki_code_input

import "core:unicode/utf8"
import "../document"
import ed "../editor"

Utf16_Range :: struct {
	start, end: uint,
}

Byte_Range :: struct {
	start, end: uint,
}

@(private)
units_of :: proc "contextless" (r: rune) -> uint {
	return 2 if r >= 0x10000 else 1
}

// An offset inside a surrogate pair snaps down. Past the end clamps.
utf16_to_byte :: proc(text: string, u16_offset: uint) -> uint {
	units: uint
	for r, at in text {
		next := units + units_of(r)
		if u16_offset < next {return uint(at)}
		units = next
	}
	return uint(len(text))
}

byte_to_utf16 :: proc(text: string, byte_offset: uint) -> uint {
	end := int(min(byte_offset, uint(len(text))))
	for end > 0 && end < len(text) && !utf8.rune_start(text[end]) {end -= 1}
	units: uint
	for r in text[:end] {units += units_of(r)}
	return units
}

utf16_range_to_bytes :: proc(text: string, range: Utf16_Range) -> Byte_Range {
	return {utf16_to_byte(text, range.start), utf16_to_byte(text, range.end)}
}

bytes_range_to_utf16 :: proc(text: string, range: Byte_Range) -> Utf16_Range {
	return {byte_to_utf16(text, range.start), byte_to_utf16(text, range.end)}
}

// The returned text borrows the document until the next mutation.
text_for_range :: proc(e: ^ed.Engine, range: Utf16_Range) -> (text: string, actual: Utf16_Range) {
	all := ed.engine_text(e)
	bytes := utf16_range_to_bytes(all, range)
	bytes.end = max(bytes.end, bytes.start)
	return all[bytes.start:bytes.end], bytes_range_to_utf16(all, bytes)
}

text_length_utf16 :: proc(e: ^ed.Engine) -> uint {
	text := ed.engine_text(e)
	return byte_to_utf16(text, uint(len(text)))
}

selected_text_range :: proc(e: ^ed.Engine) -> Utf16_Range {
	sel := ed.engine_selection(e)
	return bytes_range_to_utf16(ed.engine_text(e), {document.selection_from(sel), document.selection_to(sel)})
}

set_selected_text_range :: proc(e: ^ed.Engine, range: Utf16_Range) {
	bytes := utf16_range_to_bytes(ed.engine_text(e), range)
	ed.engine_set_selection(e, {bytes.start, bytes.end})
}

marked_text_range :: proc(e: ^ed.Engine) -> (Utf16_Range, bool) {
	range, present := ed.engine_composition(e)
	if !present {return {}, false}
	return bytes_range_to_utf16(ed.engine_text(e), {range.from, range.to}), true
}

replace_text_in_range :: proc(
	e: ^ed.Engine,
	range: Utf16_Range,
	has_range: bool,
	text: string,
) -> (changed: bool, err: ed.Error) {
	if ed.engine_is_read_only(e) {return}
	target := replacement_target(e, range, has_range)
	length := uint(len(text))
	changed, err = ed.engine_apply_edit(e, {target.start, target.end, text},
		document.selection_cursor(target.start + length), .Input_Type, true)
	if changed {ed.engine_set_composition(e, {}, false)}
	return
}

replace_and_mark_text_in_range :: proc(
	e: ^ed.Engine,
	range: Utf16_Range,
	has_range: bool,
	text: string,
	selection: Utf16_Range,
	has_selection: bool,
) -> (changed: bool, err: ed.Error) {
	if ed.engine_is_read_only(e) {return}
	target := replacement_target(e, range, has_range)
	// `text` may borrow the document, so measure it before the edit.
	length := uint(len(text))
	relative := utf16_range_to_bytes(text, selection) if has_selection else Byte_Range{}
	changed, err = ed.engine_apply_edit(e, {target.start, target.end, text},
		document.selection_cursor(target.start + length), .Input_Type, true)
	if !changed {return}
	ed.engine_set_composition(e, {target.start, target.start + length}, length > 0)
	if has_selection {
		ed.engine_set_selection(e, {target.start + relative.start, target.start + relative.end})
	}
	return
}

unmark_text :: proc(e: ^ed.Engine) {
	ed.engine_set_composition(e, {}, false)
}

// The explicit range, then the composition, then the selection.
@(private)
replacement_target :: proc(e: ^ed.Engine, range: Utf16_Range, has_range: bool) -> Byte_Range {
	chosen := range
	if !has_range {
		marked, present := marked_text_range(e)
		chosen = marked if present else selected_text_range(e)
	}
	bytes := utf16_range_to_bytes(ed.engine_text(e), chosen)
	bytes.end = max(bytes.end, bytes.start)
	return bytes
}
