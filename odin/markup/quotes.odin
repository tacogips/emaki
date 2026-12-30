package markup

// Straight quotes become curly in pairs. `{'` and `'}` say which side is meant, so
// they never stay literal. Tok.aux is 0 for a literal sign, 1 for an opening and 2
// for a closing one.

@(private)
quote_index :: proc "contextless" (c: u8) -> int {
	return 0 if c == '\'' else 1
}

@(private)
open_quote :: proc(p: ^Parser, lo, hi, aux: int) -> bool {
	p.quotes[quote_index(p.jb[hi - 1])] = len(p.toks)
	return push(p, &p.toks, Tok{kind = .Quote, lo = lo, hi = hi, partner = -1, aux = aux})
}

// Reads the quote sign at i and returns its width, or 0 after a failure.
@(private)
quote_sign :: proc(p: ^Parser, i: int) -> int {
	jb := p.jb[:p.scan_hi]
	prev := jb[i - 1] if i > 0 else 0
	next := jb[i + 1] if i + 1 < len(jb) else 0
	braced := next == '}'
	if prev != 0 && next != 0 && is_wordish(prev) && is_wordish(next) {
		return 1 // an apostrophe
	}
	k := quote_index(jb[i])
	can_open := next != 0 && !is_ws(next) && !braced
	width := 2 if braced else 1
	from := p.quotes[k]
	if from >= 0 && prev != 0 && !is_ws(prev) {
		// Single quotes around nothing are two closing signs, as in jotdown.
		hollow := k == 0 && !can_open && after_empty_set(p, p.toks[from].hi) == i
		if !push(p, &p.toks, Tok{kind = .Quote, lo = i, hi = i + width, partner = from, aux = 2}) {
			return 0
		}
		p.toks[from].aux = 2 if hollow else 1
		p.toks[from].partner = len(p.toks) - 1
		p.quotes[k] = -1
	} else if braced {
		if !push(p, &p.toks, Tok{kind = .Quote, lo = i, hi = i + 2, partner = -1, aux = 2}) {
			return 0
		}
	} else if can_open && !open_quote(p, i, i + 1, 0) {
		return 0
	}
	return width
}
