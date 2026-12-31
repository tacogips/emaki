#+build darwin
package rich_layout

import "core:slice"
import "core:strings"
import dec "../decor"
import h "../highlight"
import r "../rich"

@(private)
Edit_Window :: struct {
	first, old_end, new_end: int,
	bytes, units, lines: int,
	// The text-only split. Widening only shrinks the copied head and tail.
	head, old_tail, new_tail: uint,
	text_first, text_old_end: int,
	old_text, new_text: string,
	// lifetime: the published plan owns these logical line references.
	refs: []Block_Ref,
}

@(private)
palette_values :: proc(p: dec.Palette) -> [13]Color {
	return {p.text, p.gutter, p.gutter_bg, p.cursor, p.composition, p.label_fill,
		p.label_text, p.handle, p.selection, p.background, p.active_line, p.status_bg, p.status_text}
}

@(private)
same_edit_palette :: proc(old: Maybe(dec.Palette), new: ^dec.Palette) -> bool {
	p, has := old.?
	if new == nil {return !has}
	if !has || palette_values(p) != palette_values(new^) || len(p.tokens) != len(new.tokens) {return false}
	for token, i in p.tokens {
		other := new.tokens[i]
		if token.color != other.color || string(token.key) != string(other.key) {return false}
	}
	return true
}

@(private)
edit_window :: proc(owner: ^Plan_Data, data: Content, options: Options) -> (Edit_Window, bool) {
	m := &owner.measures
	e := &m.edit
	old, new := owner.text, data.text
	before, after := owner.view.inputs, options.inputs
	if !m.complete || !e.enabled || e.ambiguous_origin || !edit_scope(data) || len(m.lines) == 0 ||
	   before.viewport != after.viewport || before.wrap != after.wrap ||
	   before.wrap_width != after.wrap_width || before.font_key != after.font_key ||
	   before.fold_version != after.fold_version || e.font != options.font || e.cursor != options.cursor ||
	   e.foreground != options.foreground || e.lead != data.lead ||
	   !same_edit_palette(e.palette, options.palette) {
		return {}, false
	}

	shared := min(len(old), len(new))
	prefix := 0
	for prefix < shared && old[prefix] == new[prefix] {prefix += 1}
	equal_text := prefix == len(old) && prefix == len(new)
	w: Edit_Window
	if equal_text {
		// No text boundary pins either edge: a changed input can widen both
		// the prefix and suffix cuts around its entire range.
		w = Edit_Window{
			first = len(m.lines), head = uint(len(old)) + 1,
			old_text = old, new_text = new, refs = m.lines[:], text_first = len(m.lines),
		}
	} else {
		w = text_edit_window(owner, old, new, shared, prefix)
	}
	spans_aligned := align_edit_entries(&w, e.spans[:], data.spans, align_byte_entry, touch_byte_entry)
	marks_aligned := align_edit_entries(&w, e.marks[:], options.marks, align_byte_entry, touch_byte_entry)
	if (!spans_aligned && (!ordered_byte_entries(e.spans[:]) || !ordered_byte_entries(data.spans))) ||
	   (!marks_aligned && (!ordered_byte_entries(e.marks[:]) || !ordered_byte_entries(options.marks))) {
		return {}, false
	}
	_ = align_edit_entries(&w, e.formats[:], options.formats, align_line_entry, touch_line_entry)
	_ = align_edit_entries(&w, e.blocks[:], data.blocks, align_line_entry, touch_line_entry)

	// Lines paired by the text cut are also paired for the relative token lists.
	// A missing list and an empty list both contribute zero tokens.
	if len(e.token_lines) > 0 || len(options.tokens) > 0 {
		for line in 0 ..< len(m.lines) {
			if equal_text {
				if !same_line_tokens(e, options.tokens, line, line) {
					w.first = min(w.first, line)
					w.old_end = max(w.old_end, line + 1)
				}
			} else if line < w.text_first {
				if !same_line_tokens(e, options.tokens, line, line) {w.first = min(w.first, line)}
			} else if line >= w.text_old_end {
				if !same_line_tokens(e, options.tokens, line, line + w.lines) {w.old_end = max(w.old_end, line + 1)}
			}
		}
	}
	if equal_text && before.marked == data.marked && w.first >= w.old_end {return {}, false}
	for mark, side in ([2]Opt_Range{before.marked, data.marked}) {
		if mark.present {
			from, to := min(mark.value.from, mark.value.to), max(mark.value.from, mark.value.to)
			if to == from && to < max(uint) {to += 1}
			widen_edit_bytes(&w, from, to, side == 1)
		}
	}
	w.new_end = w.old_end + w.lines
	if w.first >= w.old_end || w.old_end - w.first > max(16, len(m.lines) / 4) ||
	   w.new_end - w.first > max(16, (len(m.lines) + w.lines) / 4) {
		return {}, false
	}
	return w, edit_elements_aligned(&w, e.elements[:], data.elements) &&
		edit_previews_aligned(&w, e.previews[:], options.previews)
}

// An edit can keep existing boxes only on the unchanged lines. Changes to
// the anchors, geometry or element inventory use the whole build.
@(private)
edit_elements_aligned :: proc(w: ^Edit_Window, old: []Edit_Element, elements: []r.Rich_Element) -> bool {
	if len(old) != len(elements) {return false}
	from := w.refs[w.first].start
	to := w.refs[w.old_end].start if w.old_end < len(w.refs) else uint(len(w.old_text)) + 1
	for previous, i in old {
		current := edit_element(elements[i])
		if (from <= previous.pos && previous.pos < to) || !aligned_byte(w, previous.pos, current.pos) {return false}
		current.pos = previous.pos
		if current != previous {return false}
	}
	return true
}

// A preview keeps its layout and ordinal only when its anchor stays on a retained line.
@(private)
edit_previews_aligned :: proc(w: ^Edit_Window, old, previews: []Line_Preview) -> bool {
	if len(old) != len(previews) {return false}
	from := w.refs[w.first].start
	to := w.refs[w.old_end].start if w.old_end < len(w.refs) else uint(len(w.old_text)) + 1
	for previous, i in old {
		current := previews[i]
		if (from <= previous.at && previous.at < to) || previous.height != current.height ||
		   !aligned_byte(w, previous.at, current.at) {return false}
	}
	return true
}

// lifetime: the retained Plan_Data owns the old text and line references.
@(private)
text_edit_window :: proc(owner: ^Plan_Data, old, new: string, shared, prefix: int) -> Edit_Window {
	m := &owner.measures
	suffix := 0
	for suffix < shared - prefix && old[len(old)-1-suffix] == new[len(new)-1-suffix] {suffix += 1}

	first := edit_line_at(m.lines[:], uint(prefix))
	head := m.lines[first].start
	old_tail, new_tail := uint(len(old)), uint(len(new))
	old_end := len(m.lines)
	if lf := strings.index_byte(old[len(old)-suffix:], '\n'); lf >= 0 {
		old_tail = uint(int(len(old)) - suffix + lf + 1)
		new_tail = uint(int(len(new)) - suffix + lf + 1)
		old_end = edit_line_at(m.lines[:], old_tail)
	}
	// The unchanged suffix has the same number of LF bytes on either side.
	dl := count_lf(new[head:new_tail]) - count_lf(old[head:old_tail])
	old_units := owner.scalar_units[count_le(owner.scalar_bytes[:], old_tail) - 1] -
	             owner.scalar_units[m.edit.starts[first].scalars]
	return Edit_Window{
		first = first, old_end = old_end, new_end = old_end + dl,
		bytes = len(new) - len(old), units = edit_utf16_len(new[head:new_tail]) - int(old_units),
		lines = dl, head = head, old_tail = old_tail, new_tail = new_tail,
		old_text = old, new_text = new, refs = m.lines[:],
		text_first = first, text_old_end = old_end,
	}
}

@(private)
count_lf :: proc(text: string) -> int {
	count := 0
	for i in 0 ..< len(text) {if text[i] == '\n' {count += 1}}
	return count
}

@(private)
edit_utf16_len :: proc(text: string) -> int {
	units := 0
	for ch in text {units += 2 if ch >= 0x10000 else 1}
	return units
}

@(private)
edit_line_at :: proc(lines: []Block_Ref, byte: uint) -> int {
	lo, hi := 0, len(lines)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if lines[mid].start <= byte {lo = mid + 1} else {hi = mid}
	}
	return lo - 1
}

@(private)
same_line_tokens :: proc(e: ^Edit_Inputs, tokens: [][]h.Line_Token, old, new: int) -> bool {
	previous, next: []h.Line_Token
	if old < len(e.token_lines) {
		span := e.token_lines[old]
		previous = e.tokens[span[0]:span[1]]
	}
	if new < len(tokens) {next = tokens[new]}
	return slice.equal(previous, next)
}

// Retain the common head and tail in input order. Matching entries have the
// same effect outside the text cut, including both ends of a crossing range.
// Every unmatched entry is removed from the copied lines by widening the cut.
@(private)
align_edit_entries :: proc(w: ^Edit_Window, old, new: []$T, equivalent: proc(^Edit_Window, T, T) -> bool, touch: proc(^Edit_Window, T, bool)) -> bool {
	head := 0
	for head < min(len(old), len(new)) && equivalent(w, old[head], new[head]) {head += 1}
	oi, ni := len(old), len(new)
	for oi > head && ni > head && equivalent(w, old[oi-1], new[ni-1]) {oi -= 1; ni -= 1}
	for value in old[head:oi] {touch(w, value, false)}
	for value in new[head:ni] {touch(w, value, true)}
	return oi == head && ni == head
}

// Ordered input can replace its unmatched middle outright. Unsorted input
// has precedence in slice order; declining an unmatched middle preserves it.
@(private)
ordered_byte_entries :: proc(entries: []$T) -> bool {
	for i in 1 ..< len(entries) {
		if entries[i].from < entries[i-1].from {return false}
	}
	return true
}

@(private)
aligned_byte :: proc(w: ^Edit_Window, old, new: uint) -> bool {
	if old < w.head || new < w.head {return old == new}
	if old >= w.old_tail || new >= w.new_tail {
		return old >= w.old_tail && new >= w.new_tail && old - w.old_tail == new - w.new_tail
	}
	return old == new
}

@(private)
align_byte_entry :: proc(w: ^Edit_Window, old, new: $T) -> bool {
	if !aligned_byte(w, old.from, new.from) || !aligned_byte(w, old.to, new.to) {return false}
	value := new
	value.from, value.to = old.from, old.to
	return old == value
}

@(private)
touch_byte_entry :: proc(w: ^Edit_Window, value: $T, new: bool) {
	if value.from < value.to {widen_edit_bytes(w, value.from, value.to, new)}
}

@(private)
widen_edit_bytes :: proc(w: ^Edit_Window, from, to: uint, new: bool) {
	if from < w.head {w.first = min(w.first, edit_line_at(w.refs, from))}
	tail := w.new_tail if new else w.old_tail
	if to <= tail {return}
	// Restrict out-of-range inputs to the last byte. This also keeps the
	// rebasing subtraction in range for decorators extending past the body.
	n := uint(len(w.new_text) if new else len(w.old_text))
	last := min(to - 1, n)
	if last >= tail {
		w.old_end = max(w.old_end, edit_line_at(w.refs, w.old_tail + last - tail) + 1)
	}
}

@(private)
align_line_entry :: proc(w: ^Edit_Window, old, new: $T) -> bool {
	first, old_end := uint(w.text_first), uint(w.text_old_end)
	new_end := uint(int(old_end) + w.lines)
	if old.line < first || new.line < first {
		if old.line != new.line {return false}
	} else if old.line >= old_end || new.line >= new_end {
		if old.line < old_end || new.line < new_end || old.line - old_end != new.line - new_end {return false}
	} else if old.line != new.line {return false}
	value := new
	value.line = old.line
	return old == value
}

@(private)
touch_line_entry :: proc(w: ^Edit_Window, value: $T, new: bool) {
	total := len(w.refs) + (w.lines if new else 0)
	if value.line >= uint(total) {return}
	line := int(value.line)
	if line < w.text_first {w.first = min(w.first, line)}
	old_line := line - (w.lines if new else 0)
	if old_line >= w.text_old_end {w.old_end = max(w.old_end, old_line + 1)}
}
