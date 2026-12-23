package markup

// Inline tokenizer. One forward pass over the joined bytes of a prose group
// records tokens and pairs delimiters with a bounded stack. Every cursor move
// of the main loop goes through step_width, so progress is positive and
// bounded. Active nesting is bounded by limits.depth in total: the group's
// container depth (p.cg.cdepth), the pending delimiter stack and the local
// destination parentheses or attribute braces.

@(private)
Tok_Kind :: enum u8 {
	Esc,
	Nbsp,
	Hard,
	Code,
	Code_Rest,
	Math,
	Open_Link,
	Open_Image,
	Close,
	Star,
	Under,
	Del_Open,
	Del_Close,
	Footnote,
	Ellipsis,
	En,
	Em,
	Quote,
	Pipe,
}

@(private)
Tok :: struct {
	kind:    Tok_Kind,
	lo, hi:  int, // whole token in the joined buffer
	a, b:    int, // Code/Math: content; Close: destination
	partner: int,
	aux:     int, // Math: dollar count; Quote: 0 literal, 1 open, 2 close
}

@(private)
Open_Kind :: enum u8 {Bracket, Star, Under, Del}

@(private)
Open :: struct {
	tok:  int,
	kind: Open_Kind,
}

@(private)
SPECIAL := [256]bool {
	'\\' = true, '`' = true, '$' = true, '[' = true, '!' = true, ']' = true, '*' = true, '_' = true,
	'{' = true, '-' = true, '.' = true, '\'' = true, '"' = true, '|' = true,
}

@(private)
is_punct :: #force_inline proc "contextless" (c: u8) -> bool {
	return (c >= 0x21 && c <= 0x2F) || (c >= 0x3A && c <= 0x40) || (c >= 0x5B && c <= 0x60) || (c >= 0x7B && c <= 0x7E)
}

@(private)
is_wordish :: #force_inline proc "contextless" (c: u8) -> bool {
	return (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c >= 0x80
}

// Stack index of the innermost pending style opener of `kind`, or -1. A
// bracket is a barrier. The stack is bounded by limits.depth.
@(private)
opener_of :: proc(p: ^Parser, kind: Open_Kind) -> int {
	#reverse for e, i in p.stk {
		if e.kind == kind {
			return i
		}
		if e.kind == .Bracket {
			break
		}
	}
	return -1
}

// Finds the next backtick run of exactly width L at or after `from`.
@(private)
find_close :: proc(p: ^Parser, from, L: int) -> (pos: int, ok: bool) {
	jb := p.jb[:]
	m := len(jb)
	j := from
	for j < m {
		if jb[j] != '`' {
			j += 1
			p.st.stats.probes += 1
			continue
		}
		r := run_of(string(jb), j, m, '`')
		p.st.stats.probes += r
		if r == L {
			return j, true
		}
		j += r
	}
	return 0, false
}

// Scans a balanced attribute starting at the `{` at index i. Quoted strings
// hide braces and an unclosed quote consumes the tail. Returns the index after
// the closing brace.
@(private)
scan_attr :: proc(p: ^Parser, i: int) -> (end: int, ok: bool) {
	jb := p.jb[:]
	m := len(jb)
	depth := 0
	inq := false
	j := i
	for j < m {
		c := jb[j]
		p.st.stats.probes += 1
		switch {
		case c == '\\' && j + 1 < m:
			j += 2
			continue
		case inq:
			if c == '"' {
				inq = false
			}
		case c == '"':
			inq = true
		case c == '{':
			depth += 1
			if p.cg.cdepth + len(p.stk) + depth > p.lim.depth {
				fail(p, .Depth_Limit)
				return 0, false
			}
		case c == '}':
			depth -= 1
			if depth == 0 {
				return j + 1, true
			}
		}
		j += 1
	}
	return 0, false
}

@(private)
tokenize :: proc(p: ^Parser, row: bool) -> bool {
	clear(&p.toks)
	clear(&p.stk)
	jb := p.jb[:]
	js := string(jb)
	m := len(jb)
	brk := 0
	pend := [2]int{-1, -1}
	i := 0
	for i < m {
		c := jb[i]
		p.st.stats.scan_steps += 1
		if !SPECIAL[c] {
			i += step_width(i, m, 0, scalar_len(c))
			continue
		}
		w := 0
		switch c {
		case '\\':
			if i + 1 < m {
				d := jb[i + 1]
				kind: Tok_Kind
				ok := true
				switch {
				case d == '\n':
					kind = .Hard
				case d == ' ':
					kind = .Nbsp
				case is_punct(d):
					kind = .Esc
				case:
					ok = false
				}
				if ok {
					if !push(p, &p.toks, Tok{kind = kind, lo = i, hi = i + 2, partner = -1}) {
						return false
					}
					w = 2
				}
			}
		case '`':
			L := run_of(js, i, m, '`')
			cl, ok := find_close(p, i + L, L)
			if ok {
				if !push(p, &p.toks, Tok{kind = .Code, lo = i, hi = cl + L, a = i + L, b = cl, partner = -1}) {
					return false
				}
				w = cl + L - i
			} else {
				if !push(p, &p.toks, Tok{kind = .Code_Rest, lo = i, hi = m, partner = -1}) {
					return false
				}
				w = m - i
			}
		case '$':
			d := run_of(js, i, m, '$')
			if d <= 2 && i + d < m && jb[i + d] == '`' {
				L := run_of(js, i + d, m, '`')
				cl, ok := find_close(p, i + d + L, L)
				if ok {
					if !push(p, &p.toks, Tok{kind = .Math, lo = i, hi = cl + L, a = i + d + L, b = cl, partner = -1, aux = d}) {
						return false
					}
					w = cl + L - i
				} else {
					if !push(p, &p.toks, Tok{kind = .Code_Rest, lo = i, hi = m, partner = -1}) {
						return false
					}
					w = m - i
				}
			} else {
				w = d
			}
		case '[':
			if i + 1 < m && jb[i + 1] == '^' {
				j := i + 2
				for j < m && jb[j] != ']' && jb[j] != '[' && !is_ws(jb[j]) && jb[j] != '\\' && jb[j] != '`' {
					j += 1
					p.st.stats.probes += 1
				}
				if j < m && jb[j] == ']' && j > i + 2 && !(j + 1 < m && jb[j + 1] == '(') {
					if !push(p, &p.toks, Tok{kind = .Footnote, lo = i, hi = j + 1, a = i + 2, b = j, partner = -1}) {
						return false
					}
					w = j + 1 - i
					break
				}
			}
			if p.cg.cdepth + len(p.stk) >= p.lim.depth {
				return fail(p, .Depth_Limit)
			}
			if !push(p, &p.toks, Tok{kind = .Open_Link, lo = i, hi = i + 1, partner = -1}) {
				return false
			}
			if !push(p, &p.stk, Open{tok = len(p.toks) - 1, kind = .Bracket}) {
				return false
			}
			brk += 1
			w = 1
		case '!':
			if i + 1 < m && jb[i + 1] == '[' {
				if p.cg.cdepth + len(p.stk) >= p.lim.depth {
					return fail(p, .Depth_Limit)
				}
				if !push(p, &p.toks, Tok{kind = .Open_Image, lo = i, hi = i + 2, partner = -1}) {
					return false
				}
				if !push(p, &p.stk, Open{tok = len(p.toks) - 1, kind = .Bracket}) {
					return false
				}
				brk += 1
				w = 2
			}
		case ']':
			if brk == 0 {
				break
			}
			open_tok := -1
			for len(p.stk) > 0 {
				e := pop(&p.stk)
				if e.kind == .Bracket {
					open_tok = e.tok
					brk -= 1
					break
				}
			}
			if open_tok < 0 {
				break
			}
			// `[text][label]` with no definition of `label` links to the label, as in
			// jotdown. A defined reference is unsupported and stays literal.
			if p.toks[open_tok].kind == .Open_Link && i + 2 < m && jb[i + 1] == '[' && jb[i + 2] != '^' {
				j := i + 2
				for j < m && jb[j] != ']' && jb[j] != '[' && jb[j] != '\\' && jb[j] != '`' && jb[j] != '\n' {
					j += 1
					p.st.stats.probes += 1
				}
				if j < m && jb[j] == ']' && j > i + 2 && !(j + 1 < m && jb[j + 1] == '{') {
					defined, ok := label_defined(p, js[i + 2:j])
					if !ok {
						return false
					}
					if !defined {
						if !push(p, &p.toks, Tok{kind = .Close, lo = i, hi = j + 1, a = i + 2, b = j, partner = open_tok}) {
							return false
						}
						p.toks[open_tok].partner = len(p.toks) - 1
					}
					w = j + 1 - i
					break
				}
			}
			if !(i + 1 < m && jb[i + 1] == '(') {
				break
			}
			q := i + 2
			depth := 1
			j := q
			found := false
			for j < m {
				ch := jb[j]
				p.st.stats.probes += 1
				if ch == '\\' && j + 1 < m {
					j += 2
					continue
				}
				if ch == '(' {
					depth += 1
					if p.cg.cdepth + len(p.stk) + depth > p.lim.depth {
						return fail(p, .Depth_Limit)
					}
				} else if ch == ')' {
					depth -= 1
					if depth == 0 {
						found = true
						break
					}
				}
				j += 1
			}
			if !found {
				// Malformed destination: everything after is literal through the group end.
				i = m
				continue
			}
			end := j + 1
			tail := false
			if end < m && jb[end] == '{' {
				if e2, aok := scan_attr(p, end); aok {
					end = e2
				} else {
					if p.err != .None {
						return false
					}
					tail = true
				}
			}
			if !push(p, &p.toks, Tok{kind = .Close, lo = i, hi = end, a = q, b = j, partner = open_tok}) {
				return false
			}
			p.toks[open_tok].partner = len(p.toks) - 1
			if tail {
				// Closed destination committed; the brace suffix is literal.
				i = m
				continue
			}
			w = end - i
		case '*', '_':
			L := run_of(js, i, m, c)
			if L != 1 {
				w = L
				break
			}
			can_open := i + 1 < m && !is_ws(jb[i + 1])
			can_close := i > 0 && !is_ws(jb[i - 1])
			kind := Open_Kind.Star if c == '*' else Open_Kind.Under
			tk := Tok_Kind.Star if c == '*' else Tok_Kind.Under
			if at := opener_of(p, kind); can_close && at >= 0 {
				// The first pair to close wins. Openers inside it stay literal.
				o := p.stk[at]
				resize(&p.stk, at)
				if !push(p, &p.toks, Tok{kind = tk, lo = i, hi = i + 1, partner = o.tok}) {
					return false
				}
				p.toks[o.tok].partner = len(p.toks) - 1
			} else if can_open {
				if p.cg.cdepth + len(p.stk) >= p.lim.depth {
					return fail(p, .Depth_Limit)
				}
				if !push(p, &p.toks, Tok{kind = tk, lo = i, hi = i + 1, partner = -1}) {
					return false
				}
				if !push(p, &p.stk, Open{tok = len(p.toks) - 1, kind = kind}) {
					return false
				}
			}
			w = 1
		case '{':
			if i + 2 < m && jb[i + 1] == '-' && !is_ws(jb[i + 2]) {
				if p.cg.cdepth + len(p.stk) >= p.lim.depth {
					return fail(p, .Depth_Limit)
				}
				if !push(p, &p.toks, Tok{kind = .Del_Open, lo = i, hi = i + 2, partner = -1}) {
					return false
				}
				if !push(p, &p.stk, Open{tok = len(p.toks) - 1, kind = .Del}) {
					return false
				}
				w = 2
			}
		case '-':
			L := run_of(js, i, m, '-')
			switch {
			case L == 1 && i + 1 < m && jb[i + 1] == '}':
				if at := opener_of(p, .Del); i > 0 && !is_ws(jb[i - 1]) && at >= 0 && i > p.toks[p.stk[at].tok].hi {
					o := p.stk[at]
					resize(&p.stk, at)
					if !push(p, &p.toks, Tok{kind = .Del_Close, lo = i, hi = i + 2, partner = o.tok}) {
						return false
					}
					p.toks[o.tok].partner = len(p.toks) - 1
					w = 2
				} else {
					w = 1
				}
			case L == 2:
				if !push(p, &p.toks, Tok{kind = .En, lo = i, hi = i + 2, partner = -1}) {
					return false
				}
				w = 2
			case L == 3:
				if !push(p, &p.toks, Tok{kind = .Em, lo = i, hi = i + 3, partner = -1}) {
					return false
				}
				w = 3
			case:
				w = L
			}
		case '.':
			L := run_of(js, i, m, '.')
			if L == 3 {
				if !push(p, &p.toks, Tok{kind = .Ellipsis, lo = i, hi = i + 3, partner = -1}) {
					return false
				}
			}
			w = L
		case '\'', '"':
			k := 0 if c == '\'' else 1
			prev: u8 = 0
			next: u8 = 0
			if i > 0 {
				prev = jb[i - 1]
			}
			if i + 1 < m {
				next = jb[i + 1]
			}
			if prev != 0 && next != 0 && is_wordish(prev) && is_wordish(next) {
				break
			}
			can_open := next != 0 && !is_ws(next)
			can_close := prev != 0 && !is_ws(prev)
			if pend[k] >= 0 && can_close {
				if !push(p, &p.toks, Tok{kind = .Quote, lo = i, hi = i + 1, partner = pend[k], aux = 2}) {
					return false
				}
				p.toks[pend[k]].aux = 1
				p.toks[pend[k]].partner = len(p.toks) - 1
				pend[k] = -1
			} else if can_open {
				if !push(p, &p.toks, Tok{kind = .Quote, lo = i, hi = i + 1, partner = -1}) {
					return false
				}
				pend[k] = len(p.toks) - 1
			}
			w = 1
		case '|':
			if row {
				if !push(p, &p.toks, Tok{kind = .Pipe, lo = i, hi = i + 1, partner = -1}) {
					return false
				}
			}
			w = 1
		}
		i += step_width(i, m, w, scalar_len(c))
	}
	p.st.stats.tokens += len(p.toks)
	return true
}
