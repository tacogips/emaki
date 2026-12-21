#+private
package typeset

// Controlled LaTeX translation for the historical non-recursive subset. There
// is no macro expansion, no definition and no file command: every command is
// matched against a fixed list and anything else rejects the whole request.
// Group nesting is counted with the emitter's shared MAX_NEST depth.

@(private = "file")
has_at :: proc "contextless" (s: string, i: int, lit: string) -> bool {
	return i >= 0 && i + len(lit) <= len(s) && s[i:i + len(lit)] == lit
}

@(private = "file")
find_from :: proc "contextless" (s: string, from: int, lit: string) -> int {
	for i := from; i + len(lit) <= len(s); i += 1 {
		if s[i:i + len(lit)] == lit {
			return i
		}
	}
	return -1
}

// Reads the balanced brace group starting at s[i]. Returns the inner text and
// the index after the closing brace.
@(private = "file")
read_group :: proc(e: ^Emitter, s: string, i: int) -> (inner: string, next: int, ok: bool) {
	if i >= len(s) || s[i] != '{' {
		return "", i, reject(e)
	}
	depth := 0
	k := i
	for k < len(s) {
		switch s[k] {
		case '\\':
			k += 1
		case '{':
			depth += 1
			if depth > MAX_NEST {
				return "", i, reject(e)
			}
		case '}':
			depth -= 1
			if depth == 0 {
				return s[i + 1:k], k + 1, true
			}
		}
		k += 1
	}
	return "", i, reject(e)
}

@(private = "file")
skip_blank :: proc "contextless" (s: string, i: int) -> int {
	k := i
	for k < len(s) && (s[k] == ' ' || s[k] == '\t' || s[k] == '\r' || s[k] == '\n') {
		k += 1
	}
	return k
}

// Inline text mode over s, with commands from the fixed list.
latex_inline :: proc(e: ^Emitter, p: ^Para, s: string) -> bool {
	i, rs := 0, 0
	n := len(s)
	flush :: proc(e: ^Emitter, p: ^Para, s: string, rs, i: int) -> bool {
		if i > rs {
			return inl_lit(e, p, s[rs:i])
		}
		return true
	}
	for i < n {
		c := s[i]
		switch c {
		case '\n':
			flush(e, p, s, rs, i) or_return
			inl_lit(e, p, " ") or_return
			i += 1
			rs = i
		case '~':
			flush(e, p, s, rs, i) or_return
			inl_lit(e, p, " ") or_return
			i += 1
			rs = i
		case '%':
			flush(e, p, s, rs, i) or_return
			for i < n && s[i] != '\n' {
				i += 1
			}
			rs = i
		case '$':
			flush(e, p, s, rs, i) or_return
			j := find_from(s, i + 1, "$")
			if j < 0 || j == i + 1 || has_at(s, i, "$$") {
				return reject(e)
			}
			inl_math(e, p, latex_math, s[i + 1:j]) or_return
			i = j + 1
			rs = i
		case '{', '}', '^', '_', '&', '#':
			return reject(e)
		case '\\':
			flush(e, p, s, rs, i) or_return
			if i + 1 >= n {
				return reject(e)
			}
			nc := s[i + 1]
			if nc == '(' {
				j := find_from(s, i + 2, "\\)")
				if j < 0 || j == i + 2 {
					return reject(e)
				}
				inl_math(e, p, latex_math, s[i + 2:j]) or_return
				i = j + 2
				rs = i
				continue
			}
			if nc == '%' || nc == '&' || nc == '$' || nc == '#' || nc == '_' || nc == '{' || nc == '}' || nc == ' ' {
				// An escaped text symbol is a literal run of its own.
				rs = i + 1
				i += 2
				continue
			}
			j := i + 1
			for j < n && ((s[j] >= 'a' && s[j] <= 'z') || (s[j] >= 'A' && s[j] <= 'Z')) {
				j += 1
			}
			name := s[i + 1:j]
			k: Span_Kind
			switch name {
			case "textbf":
				k = .Strong
			case "emph", "textit":
				k = .Emph
			case:
				return reject(e)
			}
			inner, after, ok := read_group(e, s, j)
			if !ok {
				return false
			}
			inl_open(e, p, k) or_return
			latex_inline(e, p, inner) or_return
			inl_close(e, p, k) or_return
			i = after
			rs = i
		case:
			w := scalar_width(s, i)
			if w == 0 {
				return reject(e)
			}
			i += w
		}
	}
	return flush(e, p, s, rs, n)
}

// Whether a single line formula is bare math: no text delimiters and a parsed
// script or one of the math commands.
@(private = "file")
bare_math :: proc "contextless" (b: string) -> bool {
	for i in 0 ..< len(b) {
		if b[i] == '\n' || b[i] == '$' {
			return false
		}
	}
	if find_from(b, 0, "\\[") >= 0 || find_from(b, 0, "\\(") >= 0 || find_from(b, 0, "\\begin") >= 0 || find_from(b, 0, "\\section") >= 0 {
		return false
	}
	for i := 0; i < len(b); i += 1 {
		if b[i] == '\\' {
			i += 1
			continue
		}
		if b[i] == '^' || b[i] == '_' {
			return true
		}
	}
	for cmd in ([?]string{"\\frac", "\\sqrt", "\\sum", "\\int", "\\alpha", "\\beta", "\\pi"}) {
		if find_from(b, 0, cmd) >= 0 {
			return true
		}
	}
	return false
}

// Whether a block level construct starts at s[i].
@(private = "file")
block_start :: proc "contextless" (s: string, i: int) -> bool {
	if has_at(s, i, "\\section") || has_at(s, i, "\\subsection") || has_at(s, i, "\\subsubsection") {
		return true
	}
	return has_at(s, i, "\\[") || has_at(s, i, "$$") || has_at(s, i, "\\begin{equation")
}

@(private = "file")
emit_heading :: proc(e: ^Emitter, level: int, arg: string) -> bool {
	hp: Para
	para_init(&hp)
	for _ in 0 ..< level {
		put_byte(e, '=') or_return
	}
	put_byte(e, ' ') or_return
	latex_inline(e, &hp, arg) or_return
	inl_done(e, &hp) or_return
	if hp.chars == 0 && hp.extra == 0 {
		return reject(e)
	}
	put_byte(e, '\n') or_return
	return para_node(e, &hp, .Heading)
}

parse_latex :: proc(e: ^Emitter, src: string) -> bool {
	body := src
	DOC_BEGIN :: "\\begin{document}"
	DOC_END :: "\\end{document}"
	if b := find_from(src, 0, DOC_BEGIN); b >= 0 {
		prefix := src[:b]
		for len(prefix) > 0 && (prefix[len(prefix) - 1] == '\n' || prefix[len(prefix) - 1] == ' ' || prefix[len(prefix) - 1] == '\r') {
			prefix = prefix[:len(prefix) - 1]
		}
		prefix = trim_hws(prefix)
		if len(prefix) > 0 {
			// Only a bare article class may precede the document.
			if !has_at(prefix, 0, "\\documentclass{article}") || len(trim_hws(prefix[len("\\documentclass{article}"):])) != 0 {
				return reject(e)
			}
		}
		end := find_from(src, b + len(DOC_BEGIN), DOC_END)
		if end < 0 {
			return reject(e)
		}
		for t in src[end + len(DOC_END):] {
			if t != ' ' && t != '\t' && t != '\r' && t != '\n' {
				return reject(e)
			}
		}
		body = src[b + len(DOC_BEGIN):end]
	} else if find_from(src, 0, DOC_END) >= 0 || find_from(src, 0, "\\documentclass") >= 0 {
		return reject(e)
	}
	body = trim_hws(body)
	for len(body) > 0 && (body[0] == '\n' || body[len(body) - 1] == '\n') {
		if body[0] == '\n' {
			body = body[1:]
		} else {
			body = body[:len(body) - 1]
		}
		body = trim_hws(body)
	}
	if len(body) == 0 {
		return reject(e)
	}
	if bare_math(body) {
		return emit_display(e, latex_math, body) && put(e, "\n\n")
	}

	i := 0
	n := len(body)
	for {
		i = skip_blank(body, i)
		if i >= n {
			break
		}
		switch {
		case has_at(body, i, "\\subsubsection"):
			arg, after, ok := read_group(e, body, i + len("\\subsubsection"))
			if !ok {
				return false
			}
			emit_heading(e, 3, arg) or_return
			i = after
		case has_at(body, i, "\\subsection"):
			arg, after, ok := read_group(e, body, i + len("\\subsection"))
			if !ok {
				return false
			}
			emit_heading(e, 2, arg) or_return
			i = after
		case has_at(body, i, "\\section"):
			arg, after, ok := read_group(e, body, i + len("\\section"))
			if !ok {
				return false
			}
			emit_heading(e, 1, arg) or_return
			i = after
		case has_at(body, i, "\\["):
			j := find_from(body, i + 2, "\\]")
			if j < 0 {
				return reject(e)
			}
			emit_display(e, latex_math, body[i + 2:j]) or_return
			put(e, "\n\n") or_return
			i = j + 2
		case has_at(body, i, "$$"):
			j := find_from(body, i + 2, "$$")
			if j < 0 {
				return reject(e)
			}
			emit_display(e, latex_math, body[i + 2:j]) or_return
			put(e, "\n\n") or_return
			i = j + 2
		case has_at(body, i, "\\begin{equation"):
			star := has_at(body, i, "\\begin{equation*}")
			open_len := len("\\begin{equation}") + (1 if star else 0)
			if !star && !has_at(body, i, "\\begin{equation}") {
				return reject(e)
			}
			closer := "\\end{equation*}" if star else "\\end{equation}"
			j := find_from(body, i + open_len, closer)
			if j < 0 {
				return reject(e)
			}
			emit_display(e, latex_math, body[i + open_len:j]) or_return
			put(e, "\n\n") or_return
			i = j + len(closer)
		case:
			// A paragraph runs to a blank line or the next block construct.
			j := i
			for j < n {
				if body[j] == '\n' {
					k := j + 1
					for k < n && (body[k] == ' ' || body[k] == '\t' || body[k] == '\r') {
						k += 1
					}
					if k >= n || body[k] == '\n' {
						break
					}
				}
				if j > i && block_start(body, j) {
					break
				}
				if body[j] == '\\' {
					j += 1
				}
				j += 1
			}
			if j > n {
				j = n
			}
			para: Para
			para_init(&para)
			latex_inline(e, &para, body[i:j]) or_return
			inl_done(e, &para) or_return
			put(e, "\n\n") or_return
			para_node(e, &para, .Para) or_return
			i = j
		}
	}
	return true
}
