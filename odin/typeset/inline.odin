#+private
package typeset

// Inline content shared by the Typst and LaTeX front ends.

Span_Kind :: enum u8 {
	Strong,
	Emph,
	Underline,
	Footnote,
}

@(private = "file")
SPAN_OPEN := [Span_Kind]string {
	.Strong    = "#strong[",
	.Emph      = "#emph[",
	.Underline = "#underline[",
	.Footnote  = "#footnote[",
}

Para :: struct {
	chars:  u64, // scalar count of literal text
	extra:  u64, // unwrapped width of inline math in points
	line_h: u64, // tallest inline element in points
	adv:    u64, // glyph advance bound
	// Nothing is written yet, or the last thing written is a blank. LaTeX skips
	// the blanks after \label only then.
	blank:  bool,
	bare:   bool, // LaTeX group whose brackets are deferred until a size change
	sized:  bool, // the current LaTeX content scope contains an explicit size
	sp:     int,
	spans:  [MAX_NEST]Span_Kind,
}

para_init :: proc(p: ^Para) {
	p^ = {}
	p.adv = GLYPH_ADVANCE_PT
	p.line_h = LINE_HEIGHT_PT
	p.blank = true
}

inl_lit :: proc(e: ^Emitter, p: ^Para, s: string) -> bool {
	n := put_text_run(e, s) or_return
	p.chars += u64(n)
	if len(s) > 0 {
		last := s[len(s) - 1]
		p.blank = last == ' ' || last == '\n' || last == '\t'
	}
	return true
}

inl_open :: proc(e: ^Emitter, p: ^Para, k: Span_Kind) -> bool {
	enter(e) or_return
	p.spans[p.sp] = k
	p.sp += 1
	return put(e, SPAN_OPEN[k])
}

inl_close :: proc(e: ^Emitter, p: ^Para, k: Span_Kind) -> bool {
	if p.sp == 0 || p.spans[p.sp - 1] != k {
		return reject(e)
	}
	p.sp -= 1
	leave(e)
	return put_byte(e, ']')
}

inl_math :: proc(e: ^Emitter, p: ^Para, front: proc(m: ^Math, s: string) -> bool, src: string) -> bool {
	m: Math
	math_init(&m, e)
	put_byte(e, '$') or_return
	front(&m, src) or_return
	put_byte(e, '$') or_return
	p.blank = false
	w, h := math_extent(&m)
	p.extra += w
	p.line_h = max(p.line_h, h)
	return true
}

inl_done :: proc(e: ^Emitter, p: ^Para) -> bool {
	if p.sp != 0 {
		return reject(e)
	}
	return true
}

// Unwrapped width estimate of the text and inline math of a paragraph.
para_width :: proc(e: ^Emitter, p: ^Para) -> (w: u64, ok: bool) {
	chars, cok := mul_capped(p.chars, p.adv, MAX_EMIT * 64)
	if !cok {
		return 0, reject(e)
	}
	return chars + p.extra, true
}

// Node estimate of a paragraph or heading: unwrapped width and line height.
para_node :: proc(e: ^Emitter, p: ^Para, kind: Node_Kind) -> bool {
	h := p.line_h
	if kind == .Heading {
		h = max(h, HEADING_LINE_PT)
	}
	w := para_width(e, p) or_return
	return add_node(e, kind, w, h)
}
