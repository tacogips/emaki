package rich_commands

// UTF-16 offset conversion and marked-text replacement (kit/input.rs).
//
// Standalone conversions use the UTF-8 decoder: for each scalar prefix they count
// bytes and UTF-16 units (one for a BMP scalar, two for a supplementary one)
// and choose the greatest prefix that fits the requested coordinate. A unit
// offset inside a surrogate pair floors to the scalar start; oversized input
// clamps at the end. Endpoints are converted independently, so a reversed
// range stays reversed.

import "base:intrinsics"
import "core:simd"
import "core:unicode/utf8"
import document "../document"

Conversion_Work :: struct {calls, scalars: int}

when ODIN_TEST {
	@(thread_local) conversion_work: Conversion_Work
}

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
	when ODIN_TEST {
		conversion_work.calls += 1
	}
	seen: uint
	i := 0
	for i < len(value) {
		when ODIN_TEST {conversion_work.scalars += 1}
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
	when ODIN_TEST {
		conversion_work.calls += 1
	}
	end := min(offset, uint(len(value)))
	for end > 0 && !is_boundary(value, end) {
		end -= 1
	}
	count: uint
	i := 0
	for i < int(end) {
		when ODIN_TEST {conversion_work.scalars += 1}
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

// Document text is valid UTF-8. Each lead byte contributes one unit, or
// two for a supplementary scalar. A continuation byte contributes zero.
@(private)
UTF16_SUPPLEMENTARY_LEAD :: #config(UTF16_SUPPLEMENTARY_LEAD, 0xF0)
@(private)
UTF16_Block :: #simd[16]u8
@(private)
UTF16_BLOCK_BYTES :: len(UTF16_Block{})

// lifetime: data is owned by the document for this conversion. The caller
// checks that a full block is accessible, including on unaligned addresses.
@(private)
utf16_block_units :: #force_inline proc(data: ^u8) -> uint {
	block := intrinsics.unaligned_load(cast(^UTF16_Block)data)
	continuation := simd.lanes_eq(block & UTF16_Block(0xC0), UTF16_Block(0x80))
	supplementary := simd.lanes_ge(block, UTF16_Block(UTF16_SUPPLEMENTARY_LEAD))
	// The comparison masks use 0xFF for true. Subtracting that from
	// a byte adds one, modulo 256. The sum is at most twice the width.
	units := (continuation + UTF16_Block(1)) - supplementary
	return uint(simd.reduce_add_bisect(units))
}

@(private)
utf16_lead_units :: proc(b: u8) -> uint {
	if b & 0xC0 == 0x80 {return 0}
	return 2 if b >= UTF16_SUPPLEMENTARY_LEAD else 1
}

// Units in the document before a clamped and floored byte offset.
// lifetime: c owns the borrowed document text for this call.
document_byte_to_utf16 :: proc(c: ^Rich_Commands, offset: uint) -> uint {
	body := text(c)
	when ODIN_TEST {conversion_work.calls += 1}
	end := min(offset, uint(len(body)))
	for end > 0 && !is_boundary(body, end) {end -= 1}
	i, count: uint
	for end - i >= UTF16_BLOCK_BYTES {
		count += utf16_block_units(&raw_data(body)[i])
		i += UTF16_BLOCK_BYTES
	}
	for ; i < end; i += 1 {count += utf16_lead_units(body[i])}
	return count
}

// Byte offset of a UTF-16 position in the document. A position within a
// surrogate pair resolves to its lead byte, including across block boundaries.
// lifetime: c owns the borrowed document text for this call.
document_utf16_to_byte :: proc(c: ^Rich_Commands, units: uint) -> uint {
	body := text(c)
	when ODIN_TEST {conversion_work.calls += 1}
	n := uint(len(body))
	remaining := units
	i: uint
	for n - i >= UTF16_BLOCK_BYTES {
		count := utf16_block_units(&raw_data(body)[i])
		if count > remaining {break}
		remaining -= count
		i += UTF16_BLOCK_BYTES
	}
	// Every complete block was charged at its lead bytes. The scalar
	// containing the requested unit starts within the first block that
	// cannot be skipped, or in the short tail.
	for ; i < n; i += 1 {
		count := utf16_lead_units(body[i])
		if count > remaining {break}
		remaining -= count
	}
	return i
}

// lifetime: the caller owns c and its text through both conversions.
document_utf16_range_to_bytes :: proc(c: ^Rich_Commands, r: UTF16_Range) -> document.Range {
	return {document_utf16_to_byte(c, r.from), document_utf16_to_byte(c, r.to)}
}

// lifetime: the caller owns c and its text through both conversions.
document_bytes_range_to_utf16 :: proc(c: ^Rich_Commands, r: document.Range) -> UTF16_Range {
	return {document_byte_to_utf16(c, r.from), document_byte_to_utf16(c, r.to)}
}

// text_for_range raises the converted end to at least the start and returns the
// borrowed slice with its actual UTF-16 boundaries.
text_for_range :: proc(c: ^Rich_Commands, r: UTF16_Range) -> (value: string, actual: UTF16_Range) {
	check(c)
	body := document.document_text(&c.doc)
	bytes := document_utf16_range_to_bytes(c, r)
	end := max(bytes.to, bytes.from)
	return body[int(bytes.from):int(end)], document_bytes_range_to_utf16(c, document.Range{bytes.from, end})
}

selected_text_range :: proc(c: ^Rich_Commands) -> UTF16_Range {
	check(c)
	return document_bytes_range_to_utf16(
		c,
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
	return Optional_Range{true, document_bytes_range_to_utf16(c, c.mark.range)}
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
	requested: UTF16_Range
	if target.present {
		requested = target.value
	} else if c.mark.present {
		requested = document_bytes_range_to_utf16(c, c.mark.range)
	} else {
		requested = document_bytes_range_to_utf16(
			c,
			document.Range{document.selection_from(c.selection), document.selection_to(c.selection)},
		)
	}
	bytes := document_utf16_range_to_bytes(c, requested)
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
