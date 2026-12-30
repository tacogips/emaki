package markup

@(private)
Run_Closers :: struct {
	cursor: int,
	counts: [Open_Kind]int,
	ready: bool,
}

@(private)
run_closer_kind :: proc(jb: []u8, i: int) -> (Open_Kind, bool) {
	if i == 0 || is_ws(jb[i - 1]) || (i + 1 < len(jb) && jb[i + 1] == '}') {
		return .Bracket, false
	}
	switch jb[i] {
	case '*': return .Star, true
	case '_': return .Under, true
	case '^': return .Sup, true
	case '~': return .Sub, true
	}
	return .Bracket, false
}

// lifetime: the tokenizer owns suffix. p owns the joined bytes.
// The suffix counts only shrink after initialization. A closer in an opaque
// inline token can overestimate the room needed, but cannot form a pair.
@(private)
run_left :: proc(p: ^Parser, suffix: ^Run_Closers, kind: Open_Kind, end: int) -> int {
	jb := p.jb[:p.scan_hi]
	if !suffix.ready {
		for i in end ..< len(jb) {
			if k, ok := run_closer_kind(jb, i); ok {
				suffix.counts[k] += 1
			}
		}
		p.st.stats.scan_steps += len(jb) - end
		suffix.ready = true
	} else {
		for i in suffix.cursor ..< end {
			if k, ok := run_closer_kind(jb, i); ok {
				suffix.counts[k] -= 1
			}
		}
		p.st.stats.scan_steps += end - suffix.cursor
	}
	suffix.cursor = end
	return suffix.counts[kind]
}

@(private)
style_run :: proc(p: ^Parser, suffix: ^Run_Closers, kind: Open_Kind, tk: Tok_Kind, start, end: int) -> bool {
	jb := p.jb[:p.scan_hi]
	j := start
	for j < end && j > 0 && !is_ws(jb[j - 1]) {
		at := opener_of(p, kind, j)
		if at < 0 {
			break
		}
		if !close_style(p, at, tk, j) {
			return false
		}
		j += 1
	}
	open_end := end
	if end == len(jb) || is_ws(jb[end]) {
		open_end -= 1
	}
	left := run_left(p, suffix, kind, end)
	room := max(0, p.lim.depth / 2 - p.cg.cdepth - len(p.stk))
	count := min(max(0, open_end - j), left, room)
	for i in open_end - count ..< open_end {
		if !push(p, &p.toks, Tok{kind = tk, lo = i, hi = i + 1, partner = -1, aux = int(kind)}) ||
		   !push(p, &p.stk, Open{tok = len(p.toks) - 1, kind = kind}) {
			return false
		}
	}
	return true
}

@(private)
close_style :: proc(p: ^Parser, at: int, tk: Tok_Kind, lo: int) -> bool {
	o := p.stk[at]
	resize(&p.stk, at)
	if !push(p, &p.toks, Tok{kind = tk, lo = lo, hi = lo + 1, partner = o.tok, aux = int(o.kind)}) {
		return false
	}
	p.toks[o.tok].partner = len(p.toks) - 1
	return true
}

// Leave a sign followed by a closing brace to the next tokenizer step.
@(private)
plain_run_width :: proc(s: string, i, end: int, c: u8) -> int {
	width := run_of(s, i, end, c)
	if width > 1 && i + width < end && s[i + width] == '}' {
		width -= 1
	}
	return width
}
