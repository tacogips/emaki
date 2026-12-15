package markup

// Opaque regions: fenced code and colon divs. Their interior is never parsed.
// A region may sit inside quotes: every interior line must then carry the same
// number of quote prefixes, and a line with fewer ends the region unclosed.

@(private)
Opener :: struct {
	div:  bool,
	ch:   u8,
	cnt:  int,
	lang: Span,
}

@(private)
word_at :: proc(src: string, lo, hi: int) -> Span {
	a := lo
	for a < hi && is_hws(src[a]) {
		a += 1
	}
	b := a
	for b < hi && !is_hws(src[b]) {
		b += 1
	}
	return {a, b}
}

// Fence of three or more backticks (no backtick in the info) or tildes, or a
// colon div of three or more colons followed by a class.
@(private)
opaque_opener :: proc(src: string, rl, hi: int) -> (o: Opener, ok: bool) {
	c := src[rl]
	if c == '`' || c == '~' {
		cnt := run_of(src, rl, hi, c)
		if cnt < 3 {
			return
		}
		rest := rl + cnt
		if c == '`' {
			for i in rest ..< hi {
				if src[i] == '`' {
					return
				}
			}
		}
		return Opener{div = false, ch = c, cnt = cnt, lang = word_at(src, rest, hi)}, true
	}
	if c == ':' {
		cnt := run_of(src, rl, hi, c)
		if cnt < 3 {
			return
		}
		rest := rl + cnt
		if rest >= hi || !is_hws(src[rest]) {
			return
		}
		w := word_at(src, rest, hi)
		if w.lo >= w.hi {
			return
		}
		return Opener{div = true, ch = ':', cnt = cnt, lang = w}, true
	}
	return
}

@(private)
language_of :: proc(name: string) -> (Syntax, bool) {
	switch name {
	case "typst", "typ":
		return .Typst_Fragment, true
	case "typst-math":
		return .Typst_Math, true
	case "latex", "tex":
		return .Latex, true
	case "latex-math":
		return .Latex_Math, true
	}
	return .Typst, false
}

// A closer: optional indentation, the same character at least `need` times,
// then only horizontal whitespace.
@(private)
closes :: proc(src: string, l: Line, ch: u8, need: int) -> (cnt: int, ok: bool) {
	s, _ := indent_of(src, l.lo, l.hi)
	if s >= l.hi || src[s] != ch {
		return 0, false
	}
	cnt = run_of(src, s, l.hi, ch)
	if cnt < need || !all_hws(src, s + cnt, l.hi) {
		return cnt, false
	}
	return cnt, true
}

// Removes exactly qd quote prefixes from the start of a line payload.
@(private)
strip_quotes :: proc(src: string, lo, hi, qd: int) -> (pos: int, ok: bool) {
	pos = lo
	for _ in 0 ..< qd {
		q := pos
		for q < hi && is_hws(src[q]) {
			q += 1
		}
		if q < hi && src[q] == '>' && (q + 1 == hi || is_hws(src[q + 1])) {
			pos = q + 1
			if pos < hi && src[pos] == ' ' {
				pos += 1
			}
		} else {
			return pos, false
		}
	}
	return pos, true
}

// Reads the physical line at pos. `il` is the line with quote prefixes removed
// (same hi and next); ok is false when the line carries fewer than qd prefixes,
// which ends a quoted region.
@(private)
body_line :: proc(p: ^Parser, pos, no, qd: int) -> (l, il: Line, ok: bool) {
	l = read_line(p, pos, no)
	p.st.stats.probes += l.hi - l.lo + 1
	il = l
	if qd == 0 {
		return l, il, true
	}
	ip: int
	ip, ok = strip_quotes(p.src, l.lo, l.hi, qd)
	il.lo = ip
	return
}

@(private)
qput :: proc(p: ^Parser, qb: ^[dynamic]u8, lo, hi: int) -> bool {
	if hi <= lo {
		return true
	}
	if _, err := append(qb, ..transmute([]u8)p.src[lo:hi]); err != nil {
		return fail(p, .Out_Of_Memory)
	}
	return true
}

// Region state shared by the line loops.
@(private)
Region :: struct {
	qb:       [dynamic]u8, // cooked text (quoted regions only)
	quoted:   bool,
	first_ip: int, // source start of the first interior line's content, or -1
	last_hi:  int, // payload end of the last consumed line
}

@(private)
consume :: proc(p: ^Parser, r: ^Region, l, il: Line) -> bool {
	if r.quoted {
		if r.first_ip < 0 {
			r.first_ip = il.lo
		}
		if !qput(p, &r.qb, il.lo, l.next) {
			return false
		}
	}
	r.last_hi = l.hi
	return true
}

@(private)
run_opaque :: proc(p: ^Parser, ln: Line, rl: int, op: Opener, qd: int) {
	src := p.src
	n := len(src)
	base := len(p.frames) + qd
	if base + 1 > p.lim.depth {
		fail(p, .Depth_Limit)
		return
	}
	r := Region {
		quoted   = qd > 0,
		first_ip = -1,
		last_hi  = ln.hi,
	}
	r.qb = make([dynamic]u8, p.a)
	defer delete(r.qb)
	if r.quoted && !qput(p, &r.qb, rl, ln.next) {
		return
	}
	body_off := len(r.qb)
	body_lo := ln.next
	pos := ln.next
	no := ln.no + 1
	closed := false
	dropped := false
	cl, cil, drop: Line
	if !op.div {
		for pos < n {
			l, il, ok := body_line(p, pos, no, qd)
			if !ok {
				dropped = true
				drop = l
				break
			}
			if _, cok := closes(src, il, op.ch, op.cnt); cok {
				closed = true
				cl, cil = l, il
				break
			}
			if !consume(p, &r, l, il) {
				return
			}
			pos = l.next
			no += 1
		}
	} else {
		lens := make([dynamic]int, p.a)
		defer delete(lens)
		if !push(p, &lens, op.cnt) {
			return
		}
		scan: for pos < n {
			l, il, ok := body_line(p, pos, no, qd)
			if !ok {
				dropped = true
				drop = l
				break scan
			}
			s, _ := indent_of(src, il.lo, il.hi)
			if s < il.hi {
				c := src[s]
				if inner, isf := opaque_opener(src, s, il.hi); isf && !inner.div {
					// A literal fence inside a div is inert with respect to div closers.
					if base + len(lens) + 1 > p.lim.depth {
						fail(p, .Depth_Limit)
						return
					}
					if !consume(p, &r, l, il) {
						return
					}
					pos = l.next
					no += 1
					for {
						if pos >= n {
							break scan
						}
						fl, fil, fok := body_line(p, pos, no, qd)
						if !fok {
							dropped = true
							drop = fl
							break scan
						}
						if !consume(p, &r, fl, fil) {
							return
						}
						pos = fl.next
						no += 1
						if _, cok := closes(src, fil, inner.ch, inner.cnt); cok {
							break
						}
					}
					continue scan
				} else if isf && inner.div {
					if base + len(lens) + 1 > p.lim.depth {
						fail(p, .Depth_Limit)
						return
					}
					if !push(p, &lens, inner.cnt) {
						return
					}
				} else if c == ':' {
					if cnt, cok := closes(src, il, ':', 3); cok && cnt >= lens[len(lens) - 1] {
						pop(&lens)
						if len(lens) == 0 {
							closed = true
							cl, cil = l, il
							break scan
						}
					}
				}
			}
			if !consume(p, &r, l, il) {
				return
			}
			pos = l.next
			no += 1
		}
	}
	p.skip_set = true
	line := ln.no
	depth := frame_depth(p)
	// A quoted region starts at its first quote prefix.
	alo := rl
	if r.quoted {
		alo = syntax_start(p, ln)
	}
	if closed {
		p.skip_to = cl.next
		p.skip_no = cl.no + 1
		anchor := Anchor{bytes = {alo, cl.hi}, line = line}
		lang := src[op.lang.lo:op.lang.hi]
		body_end := len(r.qb)
		if r.quoted && !qput(p, &r.qb, cil.lo, cl.hi) {
			return
		}
		ck: Cooked
		fence_lo := body_lo
		if r.quoted {
			ck.on = true
			ck.whole = string(r.qb[:])
			if r.first_ip >= 0 {
				fence_lo = r.first_ip
			} else {
				fence_lo = cl.lo
			}
		}
		if syn, ok := language_of(lang); ok {
			body := Span{fence_lo, cl.lo}
			if r.quoted {
				btxt, bok := aux_copy(p, string(r.qb[body_off:body_end]))
				if !bok {
					return
				}
				ck.body = btxt
			}
			emit_typeset_block(p, syn, .Block, anchor, body, depth, qd, -1, ck)
			return
		}
		if op.div {
			if r.quoted {
				ck.body = ck.whole
			}
			emit_code(p, rl, cl.hi, anchor, depth, line, qd, ck)
		} else {
			if r.quoted {
				ck.body = string(r.qb[body_off:body_end])
			}
			emit_code(p, fence_lo, cl.lo, anchor, depth, line + 1, qd, ck)
		}
		return
	}
	// Unclosed: Code from the opener to the end of the region.
	end_hi := n
	if dropped {
		p.skip_to = drop.lo
		p.skip_no = drop.no
		end_hi = r.last_hi
	} else {
		p.skip_to = n
		p.skip_no = no
	}
	ck: Cooked
	if r.quoted {
		cooked := r.qb[:]
		if dropped {
			if len(cooked) > 0 && cooked[len(cooked) - 1] == '\n' {
				cooked = cooked[:len(cooked) - 1]
			}
			if len(cooked) > 0 && cooked[len(cooked) - 1] == '\r' {
				cooked = cooked[:len(cooked) - 1]
			}
		}
		ck = Cooked{on = true, body = string(cooked), whole = string(cooked)}
	}
	emit_code(p, rl, end_hi, Anchor{bytes = {alo, end_hi}, line = line}, depth, line, qd, ck)
}
