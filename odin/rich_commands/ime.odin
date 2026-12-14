package rich_commands

// UTF-16 offset conversion and marked-text replacement (kit/input.rs).
//
// Standalone conversions require valid UTF-8: for each scalar prefix they count
// bytes and UTF-16 units (one for a BMP scalar, two for a supplementary one)
// and choose the greatest prefix that fits the requested coordinate. A unit
// offset inside a surrogate pair floors to the scalar start; oversized input
// clamps at the end. Endpoints are converted independently, so a reversed
// range stays reversed.

import "core:unicode/utf8"
import document "../document"

@(private)
scalar_units :: proc(r: rune) -> uint {
	return 2 if r >= 0x10000 else 1
}

// A byte offset is a scalar boundary at the end or at a non-continuation byte.
@(private)
is_boundary :: proc(value: string, off: uint) -> bool {
	n := uint(len(value))
	return off == n || (off < n && (value[off] & 0xC0) != 0x80)
}

// utf16_to_byte snaps a unit offset down to the byte offset of its scalar.
utf16_to_byte :: proc(value: string, units: uint) -> uint {
	seen: uint
	i := 0
	for i < len(value) {
		r, w := utf8.decode_rune_in_string(value[i:])
		next_seen := seen + scalar_units(r)
		if units < next_seen {
			return uint(i)
		}
		seen = next_seen
		i += w
	}
	return uint(len(value))
}

// byte_to_utf16 clamps and floors a byte offset, then counts the units before it.
byte_to_utf16 :: proc(value: string, offset: uint) -> uint {
	end := min(offset, uint(len(value)))
	for end > 0 && !is_boundary(value, end) {
		end -= 1
	}
	count: uint
	i := 0
	for i < int(end) {
		r, w := utf8.decode_rune_in_string(value[i:int(end)])
		count += scalar_units(r)
		i += w
	}
	return count
}

utf16_range_to_bytes :: proc(value: string, r: UTF16_Range) -> document.Range {
	return document.Range{utf16_to_byte(value, r.from), utf16_to_byte(value, r.to)}
}

bytes_range_to_utf16 :: proc(value: string, r: document.Range) -> UTF16_Range {
	return UTF16_Range{byte_to_utf16(value, r.from), byte_to_utf16(value, r.to)}
}

// text_for_range raises the converted end to at least the start and returns the
// borrowed slice with its actual UTF-16 boundaries.
text_for_range :: proc(c: ^Rich_Commands, r: UTF16_Range) -> (value: string, actual: UTF16_Range) {
	check(c)
	body := document.document_text(&c.doc)
	bytes := utf16_range_to_bytes(body, r)
	end := max(bytes.to, bytes.from)
	return body[int(bytes.from):int(end)], bytes_range_to_utf16(body, document.Range{bytes.from, end})
}

selected_text_range :: proc(c: ^Rich_Commands) -> UTF16_Range {
	check(c)
	return bytes_range_to_utf16(
		document.document_text(&c.doc),
		document.Range{document.selection_from(c.selection), document.selection_to(c.selection)},
	)
}

// marked_text_range converts the raw composition against the current text,
// flooring and clamping, so stale offsets after undo stay harmless.
marked_text_range :: proc(c: ^Rich_Commands) -> Optional_Range {
	check(c)
	if !c.mark.present {
		return {}
	}
	return Optional_Range{true, bytes_range_to_utf16(document.document_text(&c.doc), c.mark.range)}
}

// replace_ime resolves the target (explicit, else the mark, else the selection),
// converts it on the old text once and replaces it with `value` through edit
// (Input_Type, cursor after the insertion). Only on success does it change the
// composition: .Commit clears it; .Mark with an absent `relative` marks the
// whole nonempty insertion (empty clears); with a present `relative` it
// converts inside `value`, adds the insertion start and sets the directed
// selection. Everything derived from `value` is computed before the edit, since
// `value` may alias the text the edit retires.
replace_ime :: proc(
	c: ^Rich_Commands,
	target: Optional_Range,
	value: string,
	mode: IME_Mode,
	relative: Optional_Range = {},
) -> (
	applied: bool,
	err: Error,
) {
	check(c)
	body := document.document_text(&c.doc)
	requested: UTF16_Range
	if target.present {
		requested = target.value
	} else if c.mark.present {
		requested = bytes_range_to_utf16(body, c.mark.range)
	} else {
		requested = bytes_range_to_utf16(
			body,
			document.Range{document.selection_from(c.selection), document.selection_to(c.selection)},
		)
	}
	bytes := utf16_range_to_bytes(body, requested)
	start := bytes.from
	end := max(bytes.to, start)
	n := uint(len(value))
	if n > max(uint) - start {
		return false, .Overflow
	}
	rel_sel: document.Selection
	has_rel := false
	if mode == .Mark && relative.present {
		inner := utf16_range_to_bytes(value, relative.value)
		rel_sel = document.Selection{start + inner.from, start + inner.to}
		has_rel = true
	}
	ok, eerr := edit(c, document.Edit{start, end, value}, document.selection_cursor(start + n), .Input_Type)
	if eerr != .None || !ok {
		return ok, eerr
	}
	switch mode {
	case .Commit:
		c.mark = {}
	case .Mark:
		if n != 0 {
			c.mark = Composition{true, document.Range{start, start + n}}
		} else {
			c.mark = {}
		}
		if has_rel {
			set_selection(c, rel_sel)
		}
	}
	return true, .None
}

// unmark_text only clears the composition: no revision and no history.
unmark_text :: proc(c: ^Rich_Commands) {
	check(c)
	c.mark = {}
}
