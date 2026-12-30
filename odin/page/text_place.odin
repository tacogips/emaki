package page

import "core:unicode"
import "core:unicode/utf8"

Text_Of :: enum u8 {Page, Block}

// The caller's whole copy and a half-open UTF-8 byte range in it. Borrowed for the call.
Text_Place :: struct {
	of: Text_Of,
	block: u32, // block ID for .Block
	text: string,
	start, end: uint,
}

Boxes_Status :: enum u8 {
	Unsupported,
	Ok, // at least one box, and all of them
	More, // out is full and further boxes exist
	No_Boxes,
	Empty,
	Bad_Range,
	Bad_Page,
	No_Text,
	Text_Differs,
	Cancelled,
}

// Convert byte boundaries to counts of non-whitespace scalars before each boundary.
text_ink_range :: proc(p: Text_Place) -> (first, last: int, status: Boxes_Status) {
	if p.start > p.end || p.end > uint(len(p.text)) || !text_is_valid(p.text) {
		return 0, 0, .Bad_Range
	}
	if !is_char_boundary(p.text, p.start) || !is_char_boundary(p.text, p.end) {
		return 0, 0, .Bad_Range
	}
	for r, i in p.text {
		if uint(i) >= p.end do break
		if !unicode.is_space(r) {
			last += 1
			if uint(i) < p.start do first += 1
		}
	}
	return first, last, .Empty if first == last else .Ok
}

// Consume the next matching ink of rest, ignoring whitespace on both sides.
ink_take :: proc(rest: ^string, part: string) -> bool {
	for r in part {
		if unicode.is_space(r) do continue
		matched := false
		for next, i in rest^ {
			if unicode.is_space(next) do continue
			if next != r do return false
			_, width := utf8.decode_rune_in_string(rest^[i:])
			rest^ = rest^[i + width:]
			matched = true
			break
		}
		if !matched do return false
	}
	return true
}

ink_left :: proc(rest: string) -> bool {
	for r in rest {
		if !unicode.is_space(r) do return true
	}
	return false
}

// Select the shortest byte slice containing the requested ink. after counts all ink
// through this part, including ink outside the selection.
ink_cut :: proc(part: string, before, first, last: int) -> (lo, hi, after: int) {
	after = before
	for r, i in part {
		if unicode.is_space(r) do continue
		if first <= after && after < last {
			if hi == 0 do lo = i
			_, width := utf8.decode_rune_in_string(part[i:])
			hi = i + width
		}
		after += 1
	}
	return
}

@(private = "file")
layer_word_valid :: proc(text: string, word: Word_Box) -> bool {
	return word.start < word.end && is_char_boundary(text, word.start) &&
	       is_char_boundary(text, word.end) && norm_rect_has_area(word.rect)
}

@(private = "file")
layer_block_vertical :: proc(b: Text_Block, size: [2]f32) -> bool {
	w, h := f64(size.x), f64(size.y)
	if !(w > 0 && h > 0) do w, h = 1, 1
	tall, wide := 0, 0
	for word in b.words {
		r := word.rect
		if !layer_word_valid(b.text, word) do continue
		_, _, n := ink_cut(b.text[word.start:word.end], 0, 0, 0)
		if n < 2 do continue
		width, height := f64(r.x1 - r.x0) * w, f64(r.y1 - r.y0) * h
		if height > width do tall += 1
		if width > height do wide += 1
	}
	return tall > wide
}

@(private = "file")
layer_words_same_line :: proc(a, b: Norm_Rect, vertical: bool) -> bool {
	if vertical {
		overlap := int(min(a.x1, b.x1)) - int(max(a.x0, b.x0))
		width := int(min(a.x1 - a.x0, b.x1 - b.x0))
		return b.y0 >= a.y0 && 2 * overlap >= width
	}
	overlap := int(min(a.y1, b.y1)) - int(max(a.y0, b.y0))
	height := int(min(a.y1 - a.y0, b.y1 - b.y0))
	return b.x0 >= a.x0 && 2 * overlap >= height
}

// Answer from borrowed layer text and word boxes, without allocating.
layer_text_boxes :: proc(layer: Text_Layer, place: Text_Place, size: [2]f32, out: []Norm_Rect,
	cancel: ^Cancel_Token = nil) -> (count: int, status: Boxes_Status) {
	if cancel != nil && cancel_token_is_cancelled(cancel^) do return 0, .Cancelled
	first, last, validated := text_ink_range(place)
	if validated != .Ok do return 0, validated

	blocks := layer.blocks
	if place.of == .Block {
		found := false
		for b, i in blocks {
			if cancel != nil && cancel_token_is_cancelled(cancel^) do return 0, .Cancelled
			if b.id == place.block {
				blocks = blocks[i:i+1]
				found = true
				break
			}
		}
		if !found {
			for b in blocks {
				if cancel != nil && cancel_token_is_cancelled(cancel^) do return 0, .Cancelled
				if ink_left(b.text) do return 0, .Text_Differs
			}
			return 0, .No_Text
		}
	}

	rest := place.text
	has_ink, matches := false, true
	for b in blocks {
		if cancel != nil && cancel_token_is_cancelled(cancel^) do return 0, .Cancelled
		has_ink = has_ink || ink_left(b.text)
		matches = matches && text_is_valid(b.text) && ink_take(&rest, b.text)
	}
	if !has_ink do return 0, .No_Text
	if !matches || ink_left(rest) do return 0, .Text_Differs

	before := 0
	for b in blocks {
		if cancel != nil && cancel_token_is_cancelled(cancel^) do return 0, .Cancelled
		lo, hi, after := ink_cut(b.text, before, first, last)
		before = after
		if lo == hi do continue
		vertical := layer_block_vertical(b, size)
		line, previous: Norm_Rect
		have := false
		for word in b.words {
			r := word.rect
			if !word_overlaps_span(word, uint(lo), uint(hi)) || !layer_word_valid(b.text, word) do continue
			from, to := max(word.start, uint(lo)), min(word.end, uint(hi))
			if !ink_left(b.text[from:to]) do continue
			if have && layer_words_same_line(previous, r, vertical) {
				line = {min(line.x0, r.x0), min(line.y0, r.y0), max(line.x1, r.x1), max(line.y1, r.y1)}
			} else {
				if have {
					if count == len(out) do return count, .More
					out[count] = line
					count += 1
				}
				line, have = r, true
			}
			previous = r
		}
		if have {
			if count == len(out) do return count, .More
			out[count] = line
			count += 1
		}
	}
	if cancel != nil && cancel_token_is_cancelled(cancel^) do return 0, .Cancelled
	return count, .No_Boxes if count == 0 else .Ok
}
