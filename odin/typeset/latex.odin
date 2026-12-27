#+private
package typeset

// Controlled LaTeX translation. There is no macro expansion, no definition and
// no file command: every command and environment is matched against a fixed
// list and anything else refuses the whole request, naming the place. Group and
// environment nesting is counted with the emitter's shared MAX_NEST depth.

MAX_LIST_DEPTH :: 8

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

@(private = "file")
is_letter :: proc "contextless" (c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
}

// The command or the character that starts at s[i], for a refusal.
latex_word :: proc "contextless" (s: string, i: int) -> string {
	if i < 0 || i >= len(s) {
		return ""
	}
	j := i + 1
	if s[i] == '\\' {
		for j < len(s) && is_letter(s[j]) {
			j += 1
		}
		if j == i + 1 && j < len(s) {
			j += max(scalar_width(s, j), 1)
		}
		// an environment is named with its name
		if (s[i:j] == "\\begin" || s[i:j] == "\\end") && j < len(s) && s[j] == '{' {
			for k in j + 1 ..< len(s) {
				if s[k] == '}' {
					j = k + 1
					break
				}
				if !is_letter(s[k]) && s[k] != '*' {
					break
				}
			}
		}
	} else {
		j = i + max(scalar_width(s, i), 1)
	}
	return s[i:min(j, len(s))]
}

// Refuses at s[i].
@(private = "file")
refuse :: proc(e: ^Emitter, s: string, i: int) -> bool {
	return reject_at(e, latex_word(s, i))
}

// Reads the balanced brace group starting at s[i]. Returns the inner text and
// the index after the closing brace.
read_group :: proc(e: ^Emitter, s: string, i: int) -> (inner: string, next: int, ok: bool) {
	if i >= len(s) || s[i] != '{' {
		return "", i, refuse(e, s, i)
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
				return "", i, refuse(e, s, k)
			}
		case '}':
			depth -= 1
			if depth == 0 {
				return s[i + 1:k], k + 1, true
			}
		}
		k += 1
	}
	return "", i, refuse(e, s, i)
}

@(private = "file")
is_blank_byte :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\r' || c == '\n'
}

// Skips blank space and whole comments.
@(private = "file")
skip_blank :: proc "contextless" (s: string, i: int) -> int {
	k := i
	for k < len(s) {
		if is_blank_byte(s[k]) {
			k += 1
		} else if s[k] == '%' {
			for k < len(s) && s[k] != '\n' {
				k += 1
			}
		} else {
			break
		}
	}
	return k
}

// A run of blank space and comments at s[i]. A comment takes its line end and
// the leading blanks of the next line, as in TeX.
@(private = "file")
blank_run :: proc "contextless" (s: string, i: int) -> (next: int, space, newline: bool) {
	k := i
	for k < len(s) {
		c := s[k]
		if is_blank_byte(c) {
			space = true
			newline = newline || c == '\n'
			k += 1
		} else if c == '%' {
			for k < len(s) && s[k] != '\n' {
				k += 1
			}
			if k < len(s) {
				k += 1
			}
			for k < len(s) && (s[k] == ' ' || s[k] == '\t') {
				k += 1
			}
		} else {
			break
		}
	}
	return k, space, newline
}

// A ligature of TeX text at s[i] and the bytes it takes.
@(private = "file")
ligature :: proc "contextless" (s: string, i: int) -> (text: string, width: int) {
	switch s[i] {
	case '`':
		if has_at(s, i, "``") {
			return "\u201C", 2
		}
		return "\u2018", 1
	case '\'':
		if has_at(s, i, "''") {
			return "\u201D", 2
		}
		return "\u2019", 1
	case '-':
		if has_at(s, i, "---") {
			return "\u2014", 3
		}
		if has_at(s, i, "--") {
			return "\u2013", 2
		}
	case '~':
		return "\u00A0", 1
	}
	return "", 0
}

// Inline text mode over s, with commands from the fixed list. A line break
// between two non-ASCII characters is written as one, so that Typst applies its
// rule for CJK text, unless the text is a heading.
latex_inline :: proc(e: ^Emitter, p: ^Para, s: string, heading := false) -> bool {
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
		case ' ', '\t', '\r', '\n', '%':
			// one plain space stays inside its literal run
			if c == ' ' && i + 1 < n && !is_blank_byte(s[i + 1]) && s[i + 1] != '%' {
				i += 1
				continue
			}
			flush(e, p, s, rs, i) or_return
			next, space, newline := blank_run(s, i)
			if space {
				if newline && !heading && i > 0 && s[i - 1] >= 0x80 && next < n && s[next] >= 0x80 {
					put_byte(e, '\n') or_return
				} else {
					inl_lit(e, p, " ") or_return
				}
			}
			i = next
			rs = i
		case '~', '`', '\'', '-':
			text, width := ligature(s, i)
			if width == 0 {
				i += 1
				continue
			}
			flush(e, p, s, rs, i) or_return
			inl_lit(e, p, text) or_return
			i += width
			rs = i
		case '$':
			flush(e, p, s, rs, i) or_return
			j := find_from(s, i + 1, "$")
			if j < 0 || j == i + 1 || has_at(s, i, "$$") {
				return refuse(e, s, i)
			}
			inl_math(e, p, latex_math, s[i + 1:j]) or_return
			i = j + 1
			rs = i
		case '{', '}', '^', '_', '&', '#', '"':
			return refuse(e, s, i)
		case '\\':
			flush(e, p, s, rs, i) or_return
			if i + 1 >= n {
				return refuse(e, s, i)
			}
			nc := s[i + 1]
			if nc == '(' {
				j := find_from(s, i + 2, "\\)")
				if j < 0 || j == i + 2 {
					return refuse(e, s, i)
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
			for j < n && is_letter(s[j]) {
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
				return refuse(e, s, i)
			}
			inner, after, ok := read_group(e, s, j)
			if !ok {
				return false
			}
			inl_open(e, p, k) or_return
			latex_inline(e, p, inner, heading) or_return
			inl_close(e, p, k) or_return
			i = after
			rs = i
		case:
			w := scalar_width(s, i)
			if w == 0 {
				return refuse(e, s, i)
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
	return has_at(s, i, "\\[") || has_at(s, i, "$$") || has_at(s, i, "\\begin{") || has_at(s, i, "\\end{") ||
	       has_at(s, i, "\\item")
}

@(private = "file")
emit_heading :: proc(e: ^Emitter, level: int, arg: string) -> bool {
	hp: Para
	para_init(&hp)
	for _ in 0 ..< level {
		put_byte(e, '=') or_return
	}
	put_byte(e, ' ') or_return
	latex_inline(e, &hp, arg, true) or_return
	inl_done(e, &hp) or_return
	if hp.chars == 0 && hp.extra == 0 {
		return reject_at(e, arg)
	}
	put_byte(e, '\n') or_return
	return para_node(e, &hp, .Heading)
}

// The name of the environment that `\begin{` or `\end{` at s[i] names.
@(private = "file")
env_name :: proc "contextless" (s: string, from: int) -> (name: string, after: int) {
	k := from
	for k < len(s) && (is_letter(s[k]) || s[k] == '*') {
		k += 1
	}
	if k >= len(s) || s[k] != '}' {
		return "", from
	}
	return s[from:k], k + 1
}

// The next position at or after k that is neither escaped nor in a comment.
@(private = "file")
skip_escaped :: proc "contextless" (s: string, k: int) -> int {
	if s[k] == '%' {
		j := k
		for j < len(s) && s[j] != '\n' {
			j += 1
		}
		return j
	}
	if s[k] == '\\' {
		return k + 2
	}
	return k + 1
}

// The index of the `\end{name}` that closes the environment opened before from.
@(private = "file")
env_end :: proc "contextless" (s: string, from: int, name: string) -> int {
	depth := 0
	for k := from; k < len(s); {
		if has_at(s, k, "\\begin{") {
			if got, _ := env_name(s, k + 7); got == name {
				depth += 1
			}
		} else if has_at(s, k, "\\end{") {
			if got, _ := env_name(s, k + 5); got == name {
				if depth == 0 {
					return k
				}
				depth -= 1
			}
		}
		k = skip_escaped(s, k)
	}
	return -1
}

// The next `\item` of this list, not inside a nested environment.
@(private = "file")
next_item :: proc "contextless" (s: string, from: int) -> int {
	depth := 0
	for k := from; k < len(s); {
		if has_at(s, k, "\\begin{") {
			depth += 1
		} else if has_at(s, k, "\\end{") {
			depth -= 1
		} else if depth == 0 && has_at(s, k, "\\item") && (k + 5 >= len(s) || !is_letter(s[k + 5])) {
			return k
		}
		k = skip_escaped(s, k)
	}
	return -1
}

// `\begin{itemize}` and `\begin{enumerate}`: each item is a content block, so
// that the items are spaced as the Rust version spaced them.
@(private = "file")
emit_list :: proc(e: ^Emitter, marker: string, body: string, lists: int) -> bool {
	if lists >= MAX_LIST_DEPTH {
		return reject_at(e, latex_word(body, skip_blank(body, 0)))
	}
	at := next_item(body, 0)
	start := skip_blank(body, 0)
	if at < 0 || start != at {
		return reject_at(e, latex_word(body, start))
	}
	for at >= 0 {
		from := at + len("\\item")
		if from < len(body) && skip_blank(body, from) < len(body) && body[skip_blank(body, from)] == '[' {
			return reject_at(e, latex_word(body, skip_blank(body, from)))
		}
		following := next_item(body, from)
		stop := following if following >= 0 else len(body)
		put(e, marker) or_return
		put(e, " #[\n") or_return
		parse_blocks(e, body[from:stop], lists + 1, true) or_return
		put(e, "]\n\n") or_return
		at = following
	}
	return true
}

@(private = "file")
emit_environment :: proc(e: ^Emitter, s: string, i: int, lists: int) -> (next: int, ok: bool) {
	name, after := env_name(s, i + len("\\begin{"))
	word := s[i:after] if after > i + len("\\begin{") else latex_word(s, i)
	switch name {
	case "itemize", "enumerate", "quote", "abstract":
	case:
		return i, reject_at(e, word)
	}
	end := env_end(s, after, name)
	if end < 0 {
		return i, reject_at(e, word)
	}
	inner := s[after:end]
	enter(e) or_return
	defer leave(e)
	switch name {
	case "itemize":
		emit_list(e, "-", inner, lists) or_return
	case "enumerate":
		emit_list(e, "+", inner, lists) or_return
	case:
		put(e, "#quote(block: true)[\n") or_return
		parse_blocks(e, inner, lists, true) or_return
		put(e, "]\n\n") or_return
	}
	add_node(e, .Item, 0, 0) or_return
	return end + len("\\end{") + len(name) + 1, true
}

// Paragraphs, headings, display formulas and environments of s. Headings are
// only admitted at the top.
@(private = "file")
parse_blocks :: proc(e: ^Emitter, body: string, lists: int, nested: bool) -> bool {
	i := 0
	n := len(body)
	for {
		i = skip_blank(body, i)
		if i >= n {
			break
		}
		switch {
		case has_at(body, i, "\\subsubsection"), has_at(body, i, "\\subsection"), has_at(body, i, "\\section"):
			level, width := 1, len("\\section")
			if has_at(body, i, "\\subsubsection") {
				level, width = 3, len("\\subsubsection")
			} else if has_at(body, i, "\\subsection") {
				level, width = 2, len("\\subsection")
			}
			if nested || !has_at(body, i + width, "{") {
				return refuse(e, body, i)
			}
			arg, after, ok := read_group(e, body, i + width)
			if !ok {
				return false
			}
			emit_heading(e, level, arg) or_return
			i = after
		case has_at(body, i, "\\["), has_at(body, i, "$$"):
			closer := "\\]" if body[i] == '\\' else "$$"
			j := find_from(body, i + 2, closer)
			if j < 0 {
				return refuse(e, body, i)
			}
			emit_display(e, latex_math, body[i + 2:j]) or_return
			put(e, "\n\n") or_return
			i = j + 2
		case has_at(body, i, "\\begin{equation"):
			star := has_at(body, i, "\\begin{equation*}")
			open_len := len("\\begin{equation}") + (1 if star else 0)
			if !star && !has_at(body, i, "\\begin{equation}") {
				return refuse(e, body, i)
			}
			closer := "\\end{equation*}" if star else "\\end{equation}"
			j := find_from(body, i + open_len, closer)
			if j < 0 {
				return refuse(e, body, i)
			}
			emit_display(e, latex_math, body[i + open_len:j]) or_return
			put(e, "\n\n") or_return
			i = j + len(closer)
		case has_at(body, i, "\\begin{"):
			next, ok := emit_environment(e, body, i, lists)
			if !ok {
				return false
			}
			i = next
		case has_at(body, i, "\\end{"), has_at(body, i, "\\item"):
			return refuse(e, body, i)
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
				} else if body[j] == '%' {
					for j + 1 < n && body[j + 1] != '\n' {
						j += 1
					}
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

// What stands before `\begin{document}` is dropped, as the Rust version did,
// except that a definition, whose use would be drawn wrongly, and a class
// other than article are refused.
@(private = "file")
check_preamble :: proc(e: ^Emitter, p: string) -> bool {
	i := skip_blank(p, 0)
	for i < len(p) {
		j := i + 1
		for j < len(p) && is_letter(p[j]) {
			j += 1
		}
		if p[i] != '\\' {
			return refuse(e, p, i)
		}
		name := p[i + 1:j]
		switch name {
		case "documentclass", "usepackage", "title", "author", "date":
		case:
			return refuse(e, p, i)
		}
		k := skip_blank(p, j)
		if k < len(p) && p[k] == '[' && (name == "documentclass" || name == "usepackage") {
			close := find_from(p, k, "]")
			if close < 0 {
				return refuse(e, p, i)
			}
			k = skip_blank(p, close + 1)
		}
		group, after, ok := read_group(e, p, k)
		if !ok {
			return false
		}
		if name == "documentclass" && group != "article" {
			return refuse(e, p, i)
		}
		i = skip_blank(p, after)
	}
	return true
}

parse_latex :: proc(e: ^Emitter, src: string) -> bool {
	body := src
	DOC_BEGIN :: "\\begin{document}"
	DOC_END :: "\\end{document}"
	if b := find_from(src, 0, DOC_BEGIN); b >= 0 {
		check_preamble(e, src[:b]) or_return
		end := find_from(src, b + len(DOC_BEGIN), DOC_END)
		if end < 0 {
			return refuse(e, src, b)
		}
		rest := skip_blank(src, end + len(DOC_END))
		if rest < len(src) {
			return refuse(e, src, rest)
		}
		body = src[b + len(DOC_BEGIN):end]
	} else if at := find_from(src, 0, DOC_END); at >= 0 {
		return refuse(e, src, at)
	} else if at = find_from(src, 0, "\\documentclass"); at >= 0 {
		return refuse(e, src, at)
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
	if len(body) == 0 || skip_blank(body, 0) >= len(body) {
		return reject(e)
	}
	if bare_math(body) {
		return emit_display(e, latex_math, body) && put(e, "\n\n")
	}
	return parse_blocks(e, body, 0, false)
}
