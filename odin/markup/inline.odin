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
	Auto,
	Sign,
	Raw, // code or math with a format suffix
	Span, // bracket of `[text]{attributes}`
	Attr, // attribute sets, shown as nothing
}

@(private)
Tok :: struct {
	kind:    Tok_Kind,
	lo, hi:  int, // whole token in the joined buffer
	a, b:    int, // Code/Math/Auto: content; Close: destination or label
	partner: int,
	aux:     int, // Math: dollar count; Quote: 0 literal, 1 open, 2 close; Close: REF_*; Sign: Open_Kind
}

// Close.aux of a reference; 0 is a destination.
@(private)
REF_EXPLICIT :: 1
@(private)
REF_COLLAPSED :: 2

// Tok.aux of attribute sets without any element.
@(private)
ATTR_EMPTY :: 1

@(private)
Open_Kind :: enum u8 {Bracket, Star, Under, Del, Sup, Sub, Braced_Sup, Braced_Sub, Insert, Mark, Braced_Star, Braced_Under}

@(private)
Open :: struct {
	tok:  int,
	kind: Open_Kind,
}

@(private)
SPECIAL := [256]bool {
	'\\' = true, '`' = true, '$' = true, '[' = true, '!' = true, ']' = true, '*' = true, '_' = true,
	'{' = true, '-' = true, '.' = true, '\'' = true, '"' = true, '<' = true, '^' = true,
	'~' = true, '+' = true, '=' = true,
}

@(private)
is_punct :: #force_inline proc "contextless" (c: u8) -> bool {
	return (c >= 0x21 && c <= 0x2F) || (c >= 0x3A && c <= 0x40) || (c >= 0x5B && c <= 0x60) || (c >= 0x7B && c <= 0x7E)
}

@(private)
is_wordish :: #force_inline proc "contextless" (c: u8) -> bool {
	return (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c >= 0x80
}

// Stack index of the innermost pending style opener of `kind` that a closer at
// `at` can close, or -1. A bracket is a barrier. Nothing, or only attribute sets
// without an element, between the two does not pair. The stack is bounded by
// limits.depth.
@(private)
opener_of :: proc(p: ^Parser, kind: Open_Kind, at: int) -> int {
	#reverse for e, i in p.stk {
		if e.kind == kind {
			from := p.toks[e.tok].hi
			last := p.toks[len(p.toks) - 1]
			if last.kind == .Attr && last.aux == ATTR_EMPTY && last.lo == from {
				from = last.hi
			}
			return i if at > from else -1
		}
		if e.kind == .Bracket {
			break
		}
	}
	return -1
}

// Index into Parser.signs of a sign delimiter kind.
@(private)
sign_flag :: proc "contextless" (k: Open_Kind) -> int {
	#partial switch k {
	case .Sup, .Braced_Sup:
		return 0
	case .Sub, .Braced_Sub:
		return 1
	case .Insert:
		return 2
	case .Braced_Star:
		return 4
	case .Braced_Under:
		return 5
	}
	return 3
}

@(private)
braced_kind :: proc "contextless" (c: u8) -> (k: Open_Kind, ok: bool) {
	switch c {
	case '^':
		return .Braced_Sup, true
	case '~':
		return .Braced_Sub, true
	case '+':
		return .Insert, true
	case '=':
		return .Mark, true
	case '*':
		return .Braced_Star, true
	case '_':
		return .Braced_Under, true
	}
	return .Bracket, false
}

// Position of the last possible closer of each sign kind, so that an opener
// with none after it is never pending and cannot exhaust the depth limit.
@(private)
last_closers :: proc(p: ^Parser, from: int) -> (last: [Open_Kind]int) {
	jb := p.jb[:p.scan_hi]
	m := len(jb)
	for &v in last {
		v = -1
	}
	for i in from ..< m {
		p.st.stats.scan_steps += 1
		c := jb[i]
		kind, ok := braced_kind(c)
		if !ok {
			continue
		}
		if i + 1 < m && jb[i + 1] == '}' {
			last[kind] = i
		} else if (c == '^' || c == '~') && i > 0 && !is_ws(jb[i - 1]) {
			last[.Sup if c == '^' else .Sub] = i
		}
	}
	return
}

@(private)
push_sign :: proc(p: ^Parser, kind: Open_Kind, lo, hi: int) -> bool {
	if p.cg.cdepth + len(p.stk) >= p.lim.depth {
		return fail(p, .Depth_Limit)
	}
	if !push(p, &p.toks, Tok{kind = .Sign, lo = lo, hi = hi, partner = -1, aux = int(kind)}) {
		return false
	}
	return push(p, &p.stk, Open{tok = len(p.toks) - 1, kind = kind})
}

// Closes the pending opener at stack index `at`. Openers inside it stay literal.
@(private)
close_sign :: proc(p: ^Parser, at, lo, hi: int) -> bool {
	o := p.stk[at]
	resize(&p.stk, at)
	if !push(p, &p.toks, Tok{kind = .Sign, lo = lo, hi = hi, partner = o.tok, aux = int(o.kind)}) {
		return false
	}
	p.toks[o.tok].partner = len(p.toks) - 1
	return true
}

// `*}` and the like: always a closing token. Empty content does not pair.
@(private)
close_braced :: proc(p: ^Parser, kind: Open_Kind, i: int) -> bool {
	at := opener_of(p, kind, i)
	return at < 0 || close_sign(p, at, i, i + 2)
}

// Index of the `>` closing an autolink opened at i: no whitespace or `<` between
// and at least one `:` or `@`.
@(private)
autolink_end :: proc(p: ^Parser, i: int) -> (end: int, ok: bool) {
	jb := p.jb[:p.scan_hi]
	is_url := false
	for j := i + 1; j < len(jb); j += 1 {
		c := jb[j]
		p.st.stats.probes += 1
		switch {
		case c == '>':
			return j, is_url
		case c == '<' || is_ws(c) || c == '\f':
			return 0, false
		case c == ':' || c == '@':
			is_url = true
		}
	}
	return 0, false
}

// Finds the next backtick run of exactly width L at or after `from`.
@(private)
find_close :: proc(p: ^Parser, from, L: int) -> (pos: int, ok: bool) {
	jb := p.jb[:p.scan_hi]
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
	jb := p.jb[:p.scan_hi]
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

// Tokens of jb[from:scan_hi], a whole group or one table cell.
@(private)
tokenize_span :: proc(p: ^Parser, from: int) -> bool {
	jb := p.jb[:p.scan_hi]
	js := string(jb)
	m := len(jb)
	brk := 0
	closers: [Open_Kind]int
	closers_known := false
	suffix: Run_Closers
	i := from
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
				for j < m && jb[j] != ']' && jb[j] != '[' && jb[j] != '\n' && jb[j] != '\r' {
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
			// Reference labels preserve their source bytes.
			ref, q, qe, end := 0, 0, 0, 0
			if i + 2 < m && jb[i + 1] == '[' && jb[i + 2] != '^' {
				j := i + 2
				for j < m && jb[j] != ']' && jb[j] != '[' {
					p.st.stats.probes += 1
					if jb[j] == '\\' && j + 1 < m {
						j += 2
						continue
					}
					if jb[j] == '`' {
						width := run_of(js, j, m, '`')
						close, ok := find_close(p, j + width, width)
						if !ok {
							break
						}
						j = close + width
						continue
					}
					j += 1
				}
				if j < m && jb[j] == ']' {
					ref = REF_COLLAPSED if j == i + 2 else REF_EXPLICIT
					q, qe, end = i + 2, j, j + 1
				}
			}
			if ref == 0 {
				if !(i + 1 < m && jb[i + 1] == '(') {
					// `[text]{attributes}`. Sets without an element stay literal.
					if e, empty := attr_sets(p, js, i + 1); e > i + 1 {
						if empty {
							w = e - i
							break
						}
						o := &p.toks[open_tok]
						o.lo = o.hi - 1 // an exclamation mark before it is text
						o.kind, o.partner = .Span, len(p.toks)
						if !push(p, &p.toks, Tok{kind = .Span, lo = i, hi = e, partner = open_tok}) {
							return false
						}
						w = e - i
					}
					break
				}
				q = i + 2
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
				qe, end = j, j + 1
			}
			tail := false
			if end < m && jb[end] == '{' {
				if e, _ := attr_sets(p, js, end); e > end {
					end = e
				} else if e2, aok := scan_attr(p, end); aok {
					end = e2
				} else {
					if p.err != .None {
						return false
					}
					tail = true
				}
			}
			if !push(p, &p.toks, Tok{kind = .Close, lo = i, hi = end, a = q, b = qe, partner = open_tok, aux = ref}) {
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
			L := plain_run_width(js, i, m, c)
			kind := Open_Kind.Star if c == '*' else Open_Kind.Under
			tk := Tok_Kind.Star if c == '*' else Tok_Kind.Under
			if L > 1 {
				if !style_run(p, &suffix, kind, tk, i, i + L) {
					return false
				}
				w = L
				break
			}
			if i + 1 < m && jb[i + 1] == '}' {
				braced, _ := braced_kind(c)
				if !close_braced(p, braced, i) {
					return false
				}
				w = 2
				break
			}
			can_open := i + 1 < m && !is_ws(jb[i + 1])
			can_close := i > 0 && !is_ws(jb[i - 1])
			if at := opener_of(p, kind, i); can_close && at >= 0 {
				if !close_style(p, at, tk, i) {
					return false
				}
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
		case '<':
			if j, ok := autolink_end(p, i); ok {
				if !push(p, &p.toks, Tok{kind = .Auto, lo = i, hi = j + 1, a = i + 1, b = j, partner = -1}) {
					return false
				}
				w = j + 1 - i
			}
		case '^', '~', '+', '=':
			L := plain_run_width(js, i, m, c) if c == '^' || c == '~' else 1
			kind, _ := braced_kind(c)
			if L == 1 && i + 1 < m && jb[i + 1] == '}' {
				// Always a closing token, never a plain closer.
				if !close_braced(p, kind, i) {
					return false
				}
				w = 2
				break
			}
			w = L
			if c != '^' && c != '~' {
				break
			}
			kind = .Sup if c == '^' else .Sub
			if L > 1 {
				if !style_run(p, &suffix, kind, .Sign, i, i + L) {
					return false
				}
				break
			}
			if at := opener_of(p, kind, i); at >= 0 && i > 0 && !is_ws(jb[i - 1]) {
				if !close_sign(p, at, i, i + 1) {
					return false
				}
			} else if i + 1 < m && !is_ws(jb[i + 1]) {
				if !closers_known {
					closers, closers_known = last_closers(p, i), true
				}
				if closers[kind] > i + 1 && !push_sign(p, kind, i, i + 1) {
					return false
				}
			}
		case '{':
			if e := raw_suffix(p, i); e > 0 {
				p.toks[len(p.toks) - 1].kind = .Raw
				p.toks[len(p.toks) - 1].hi = e
				w = e - i
				break
			}
			if e, empty := attr_sets(p, js, i); e > i {
				if !push(p, &p.toks, Tok{kind = .Attr, lo = i, hi = e, partner = -1, aux = ATTR_EMPTY if empty else 0}) {
					return false
				}
				w = e - i
				break
			}
			if i + 1 < m {
				if kind, ok := braced_kind(jb[i + 1]); ok {
					if !closers_known {
						closers, closers_known = last_closers(p, i), true
					}
					if closers[kind] >= i + 2 && !push_sign(p, kind, i, i + 2) {
						return false
					}
					w = 2
					break
				}
			}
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
				if at := opener_of(p, .Del, i); i > 0 && !is_ws(jb[i - 1]) && at >= 0 {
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
			if p.quotes[k] >= 0 && can_close {
				if !push(p, &p.toks, Tok{kind = .Quote, lo = i, hi = i + 1, partner = p.quotes[k], aux = 2}) {
					return false
				}
				p.toks[p.quotes[k]].aux = 1
				p.toks[p.quotes[k]].partner = len(p.toks) - 1
				p.quotes[k] = -1
			} else if can_open {
				if !push(p, &p.toks, Tok{kind = .Quote, lo = i, hi = i + 1, partner = -1}) {
					return false
				}
				p.quotes[k] = len(p.toks) - 1
			}
			w = 1
		}
		i += step_width(i, m, w, scalar_len(c))
	}
	p.st.stats.tokens += len(p.toks)
	return true
}
