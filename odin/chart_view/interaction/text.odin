package chart_interaction

import "core:unicode/utf8"

// Deterministic fallback text metrics. East Asian wide runes advance one em, other
// runes 0.6 em and combining marks nothing. The painter replaces this with CoreText
// measurements; tests use it as the fixture font.

@(private)
rune_wide :: proc "contextless" (r: rune) -> bool {
	switch r {
	case 0x1100 ..= 0x115f,
	     0x2e80 ..= 0x303e,
	     0x3041 ..= 0x33ff,
	     0x3400 ..= 0x4dbf,
	     0x4e00 ..= 0x9fff,
	     0xa000 ..= 0xa4cf,
	     0xac00 ..= 0xd7a3,
	     0xf900 ..= 0xfaff,
	     0xfe30 ..= 0xfe6f,
	     0xff00 ..= 0xff60,
	     0xffe0 ..= 0xffe6,
	     0x1f300 ..= 0x1faff,
	     0x20000 ..= 0x3fffd:
		return true
	}
	return false
}

@(private)
rune_zero_width :: proc "contextless" (r: rune) -> bool {
	switch r {
	case 0x0300 ..= 0x036f, 0x200b ..= 0x200f, 0x3099, 0x309a, 0xfe00 ..= 0xfe0f, 0x1f3fb ..= 0x1f3ff:
		return true
	}
	return false
}

@(private)
rune_advance :: proc "contextless" (r: rune, size: f32) -> f32 {
	if rune_zero_width(r) {
		return 0
	}
	if rune_wide(r) {
		return size
	}
	return size * 0.6
}

estimate_width :: proc(user: rawptr, text: string, size: f32) -> f32 {
	w: f32 = 0
	for r in text {
		w += rune_advance(r, size)
	}
	return w
}

// estimate_fit: bytes of the longest prefix of whole clusters whose width is <= max_width.
estimate_fit :: proc(user: rawptr, text: string, size: f32, max_width: f32) -> int {
	w: f32 = 0
	fit := 0
	i := 0
	for i < len(text) {
		r, n := utf8.decode_rune_in_string(text[i:])
		adv := rune_advance(r, size)
		// A zero-width rune belongs to the previous cluster; it never ends a prefix by itself.
		if adv > 0 {
			if w + adv > max_width {
				break
			}
			w += adv
			fit = i + n
		} else if fit == i {
			fit = i + n
		}
		i += n
	}
	// Absorb trailing zero-width runes into the last cluster.
	for fit < len(text) {
		r, n := utf8.decode_rune_in_string(text[fit:])
		if rune_advance(r, size) != 0 {
			break
		}
		fit += n
	}
	return fit
}

// ---------------------------------------------------------------------------
// Measurement and line breaking through the chart's measurer.

@(private)
measure :: proc(c: ^Chart, text: string) -> f32 {
	if len(text) == 0 {
		return 0
	}
	c.stats.measurements += 1
	w := c.measurer.width(c.measurer.user, text, TEXT_SIZE)
	if !(w >= 0) || w - w != 0 {
		return 0
	}
	return w
}

// break_line returns the byte length of the next wrapped line of text for wrap_width:
// at least one composed character, otherwise the longest fitting prefix.
text_break :: proc(m: Measurer, text: string, size: f32, wrap_width: f32) -> int {
	if len(text) == 0 {
		return 0
	}
	n := m.fit(m.user, text, size, wrap_width)
	if n <= 0 || n > len(text) {
		// Always advance by one composed character so wrapping terminates.
		r, w := utf8.decode_rune_in_string(text)
		_ = r
		n = w
		for n < len(text) {
			r2, w2 := utf8.decode_rune_in_string(text[n:])
			if rune_advance(r2, size) != 0 {
				break
			}
			n += w2
		}
	}
	return n
}

// text_line_count counts wrapped lines (at least one) at the final inner width.
text_line_count :: proc(m: Measurer, text: string, size: f32, wrap_width: f32) -> int {
	if len(text) == 0 || !(wrap_width > 0) || wrap_width - wrap_width != 0 {
		return 1
	}
	lines := 0
	rest := text
	for len(rest) > 0 {
		n := text_break(m, rest, size, wrap_width)
		rest = rest[n:]
		lines += 1
	}
	return max(lines, 1)
}

// ---------------------------------------------------------------------------
// Formatting into the scene arena

@(private)
format_value :: proc(c: ^Chart, value: f64, scratch: []u8) -> (text: string, st: Status, heap: []u8) {
	n := c.formatter.format(c.formatter.user, value, scratch)
	if n < 0 || n > 1 << 20 {
		return "", .Bad_Argument, nil
	}
	buf := scratch
	if n > len(scratch) {
		big, err := make([]u8, n, c.allocator)
		if err != nil {
			return "", .Allocation_Failed, nil
		}
		m := c.formatter.format(c.formatter.user, value, big)
		if m < 0 || m > len(big) {
			delete(big, c.allocator)
			return "", .Bad_Argument, nil
		}
		buf = big
		heap = big
		n = m
	}
	text = string(buf[:n])
	if !utf8.valid_string(text) {
		if heap != nil {
			delete(heap, c.allocator)
		}
		return "", .Invalid_UTF8, nil
	}
	return text, .Ok, heap
}

// format_to_arena formats a value and appends it to the scene text arena.
@(private)
format_to_arena :: proc(c: ^Chart, value: f64) -> (span: Text_Span, st: Status) {
	scratch: [FORMAT_STACK]u8
	text, fst, heap := format_value(c, value, scratch[:])
	if fst != .Ok {
		return {}, fst
	}
	defer if heap != nil {
		delete(heap, c.allocator)
	}
	return append_arena(c, text)
}

@(private)
append_arena :: proc(c: ^Chart, text: string) -> (span: Text_Span, st: Status) {
	if len(text) > max(int) - len(c.arena) {
		return {}, .Overflow
	}
	if gst := grow(c, &c.arena, len(c.arena) + len(text)); gst != .Ok {
		return {}, gst
	}
	span = Text_Span{off = len(c.arena), len = len(text)}
	append(&c.arena, ..transmute([]u8)text)
	return span, .Ok
}
