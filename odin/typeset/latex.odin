#+private
package typeset

// Controlled LaTeX translation. There is no macro expansion, no definition and
// no file command: every command and environment is matched against a fixed
// list and anything else refuses the whole request, naming the place. Group,
// span and environment nesting is counted with the emitter's shared MAX_NEST
// depth. Look-ahead adds the bytes it reads to Emitter.work.

MAX_LIST_DEPTH :: 8

// Where inline text stands.
Inline_Place :: enum u8 {
	Body,
	Heading,
	Caption,
	Cell,
	Note,
}

// Where blocks stand.
Blocks :: struct {
	lists:  int,
	nested: bool, // no heading here
	float:  bool,
	sized:  bool, // inherits an explicit size from the enclosing content
}

// Conservative bounds for the largest admitted text size (34.83 pt).
LATEX_SIZED_ADVANCE :: 50
LATEX_SIZED_LINE :: 70

has_at :: proc "contextless" (s: string, i: int, lit: string) -> bool {
	return i >= 0 && i + len(lit) <= len(s) && s[i:i + len(lit)] == lit
}

find_from :: proc "contextless" (s: string, from: int, lit: string) -> int {
	for i := from; i + len(lit) <= len(s); i += 1 {
		if s[i:i + len(lit)] == lit {
			return i
		}
	}
	return -1
}

// The command or the character that starts at s[i], for a refusal.
latex_word :: proc "contextless" (s: string, i: int) -> string {
	if i < 0 || i >= len(s) {
		return ""
	}
	j := i + 1
	if s[i] == '\\' {
		if j < len(s) && s[j] == '@' {
			j += 1
		}
		for j < len(s) && is_letter(s[j]) {
			j += 1
		}
		if j == i + 1 && j < len(s) {
			j += max(scalar_width(s, j), 1)
		}
		// These commands have a distinct starred spelling in the inventory.
		if j < len(s) && s[j] == '*' {
			switch s[i + 1:j] {
			case "CheckCommand", "DeclareOption", "DeclareRobustCommand", "newcommand", "newenvironment",
			     "operatorname", "providecommand", "renewcommand", "renewenvironment":
				j += 1
			}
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

is_blank_byte :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\r' || c == '\n'
}

// Skips blank space and whole comments.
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

// The index of the closer of a formula that starts before from, or -1. Escapes
// and comments are skipped.
math_end :: proc(e: ^Emitter, s: string, from: int, closer: string) -> int {
	k := from
	defer e.work += min(k, len(s)) - from
	for k < len(s) {
		if has_at(s, k, closer) {
			return k
		}
		k = skip_escaped(e, s, k)
	}
	return -1
}

// The end of a formula inside a paragraph scan, past its closer. A formula does
// not cross a blank line, so the scan returns from there. After a failed search
// no closer of this kind stands in the rest of the paragraph.
@(private = "file")
formula_in_paragraph :: proc(e: ^Emitter, s: string, from: int, closer: string) -> (next: int, ok: bool) {
	k := from
	defer e.work += min(k, len(s)) - from
	for k < len(s) {
		if has_at(s, k, closer) {
			return k + len(closer), true
		}
		if s[k] == '\n' {
			j := k + 1
			for j < len(s) && (s[j] == ' ' || s[j] == '\t' || s[j] == '\r') {
				j += 1
			}
			if j >= len(s) || s[j] == '\n' {
				return from, false
			}
		}
		if s[k] == '%' {
			for k < len(s) && s[k] != '\n' {
				k += 1
			}
			continue
		}
		k += 2 if s[k] == '\\' else 1
	}
	return from, false
}

// The index after the balanced group of an address at s[i], or i when there is
// none. The scan stops at what no address holds, so that the scans from several
// unclosed addresses do not overlap.
@(private = "file")
group_end :: proc(e: ^Emitter, s: string, i: int) -> int {
	depth := 0
	for k := i; k < len(s); k += 1 {
		switch s[k] {
		case '\\':
			if k + 1 >= len(s) || (s[k + 1] != '%' && s[k + 1] != '#' && s[k + 1] != '_' && s[k + 1] != '&') {
				e.work += k + 1 - i
				return i
			}
			k += 1
		case ' ', '\t', '\r', '\n':
			e.work += k + 1 - i
			return i
		case '{':
			depth += 1
		case '}':
			depth -= 1
			if depth == 0 {
				e.work += k + 1 - i
				return k + 1
			}
		}
	}
	e.work += len(s) - i
	return i
}

// A display formula, which \label inside cannot refer to.
@(private = "file")
display_formula :: proc(e: ^Emitter, front: proc(m: ^Math, s: string) -> bool, src: string) -> bool {
	emit_display(e, front, src) or_return
	return put(e, "\n\n")
}

// Inline text mode over s, with commands from the fixed list. A line break
// between two non-ASCII characters is written as one, so that Typst applies its
// rule for CJK text, unless the text is a heading.
latex_inline :: proc(e: ^Emitter, p: ^Para, s: string, place := Inline_Place.Body) -> bool {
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
				if newline && place != .Heading && i > 0 && s[i - 1] >= 0x80 && next < n && s[next] >= 0x80 {
					put_byte(e, '\n') or_return
					p.blank = true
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
			j := math_end(e, s, i + 1, "$")
			if j < 0 || j == i + 1 || has_at(s, i, "$$") {
				return refuse(e, s, i)
			}
			inl_math(e, p, latex_math, s[i + 1:j]) or_return
			i = j + 1
			rs = i
		case '{':
			flush(e, p, s, rs, i) or_return
			if e.depth >= MAX_NEST {
				return refuse(e, s, i)
			}
			inner, after := read_group(e, s, i) or_return
			e.work += after - i
			enter(e) or_return
			latex_bare_group(e, p, inner, place) or_return
			leave(e)
			i = after
			rs = i
		case '}', '^', '_', '&', '#', '"':
			return refuse(e, s, i)
		case '\\':
			flush(e, p, s, rs, i) or_return
			if i + 1 >= n {
				return refuse(e, s, i)
			}
			nc := s[i + 1]
			if nc == '(' {
				j := math_end(e, s, i + 2, "\\)")
				if j < 0 || j == i + 2 {
					return refuse(e, s, i)
				}
				inl_math(e, p, latex_math, s[i + 2:j]) or_return
				i = j + 2
				rs = i
				continue
			}
			if nc == '\\' {
				k := skip_blank(s, i + 2)
				e.work += k - i
				if (place != .Body && place != .Note) || (k < n && (s[k] == '[' || s[k] == '*')) {
					return refuse(e, s, i)
				}
				put(e, "#linebreak()") or_return
				p.blank = false
				i, _, _ = blank_run(s, i + 2)
				rs = i
				continue
			}
			if nc == '\r' || nc == '\n' {
				i += 2
				if nc == '\r' && i < n && s[i] == '\n' {
					i += 1
				}
				inl_lit(e, p, " ") or_return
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
			after := latex_command(e, p, s, s[i + 1:j], i, j, place) or_return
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

// Group text is normally transparent. Open a content scope at its first
// size command and close it here so its setting cannot escape the group.
@(private = "file")
latex_bare_group :: proc(e: ^Emitter, p: ^Para, inner: string, place: Inline_Place) -> bool {
	bare, sized := p.bare, p.sized
	p.bare, p.sized = true, false
	latex_inline(e, p, inner, place) or_return
	if p.sized {
		put_byte(e, ']') or_return
	}
	p.bare, p.sized = bare, sized
	return true
}

// A text command whose backslash is s[i] and whose name ends before j.
@(private = "file")
latex_command :: proc(
	e: ^Emitter,
	p: ^Para,
	s: string,
	name: string,
	i, j: int,
	place: Inline_Place,
) -> (next: int, ok: bool) {
	if text, found := text_sign(name); found {
		after, _, _ := blank_run(s, j)
		return after, inl_lit(e, p, text)
	}
	if points, found := text_size(name); found {
		if p.bare && !p.sized {
			put(e, "#[") or_return
			p.sized = true
		}
		put(e, "#set text(size: ") or_return
		put(e, points) or_return
		put(e, "pt);") or_return
		p.adv = max(p.adv, LATEX_SIZED_ADVANCE)
		p.line_h = max(p.line_h, LATEX_SIZED_LINE)
		if !p.bare && p.sp == 0 && place == .Body {
			p.sized = true
		}
		after, _, _ := blank_run(s, j)
		return after, true
	}
	if rare_nothing(name) {
		after, _, _ := blank_run(s, j)
		return after, true
	}
	switch name {
	case "kern", "hskip":
		length, stop, fine := space_length(s, j, false)
		if !fine {
			return i, refuse(e, s, i)
		}
		after, _, _ := blank_run(s, stop)
		e.work += after - j
		buf: [24]u8
		put(e, length_typst(&length, &buf)) or_return
		p.extra += length.bound
		p.blank = false
		return after, true
	case "newline":
		after, _, _ := blank_run(s, j)
		if place != .Body && place != .Note {
			return i, refuse(e, s, i)
		}
		p.blank = false
		return after, put(e, "#linebreak()")
	case "textbf", "emph", "textit", "underline", "footnote":
		k := Span_Kind.Emph
		switch name {
		case "textbf":
			k = .Strong
		case "underline":
			k = .Underline
		case "footnote":
			k = .Footnote
		}
		if (k == .Footnote && place != .Body) || e.depth >= MAX_NEST {
			return i, refuse(e, s, i)
		}
		inner, after := read_group(e, s, j) or_return
		e.work += after - j
		inl_open(e, p, k) or_return
		bare, sized := p.bare, p.sized
		p.bare, p.sized = false, false
		if k == .Footnote {
			outer := e.target
			e.target = {}
			p.blank = true
			latex_inline(e, p, inner, .Note) or_return
			e.target = outer
		} else {
			latex_inline(e, p, inner, place) or_return
		}
		inl_close(e, p, k) or_return
		p.bare, p.sized = bare, sized
		if k == .Footnote {
			p.blank = false
		}
		return after, true
	case "texttt":
		inner, after := read_group(e, s, j) or_return
		e.work += after - j
		emit_texttt(e, p, inner) or_return
		return after, true
	case "url":
		u, after := url_group(e, s, i, j) or_return
		emit_url(e, p, u) or_return
		return after, true
	case "href":
		_, after := url_group(e, s, i, j) or_return
		if e.depth >= MAX_NEST {
			return i, refuse(e, s, i)
		}
		inner, stop := read_group(e, s, after) or_return
		e.work += stop - after
		enter(e) or_return
		latex_bare_group(e, p, inner, place) or_return
		leave(e)
		return stop, true
	case "label":
		label, after := label_name(e, s, i, j) or_return
		record_label(e, label, e.target) or_return
		if p.blank {
			after, _, _ = blank_run(s, after)
		}
		return after, true
	case "ref":
		label, after := label_name(e, s, i, j) or_return
		record_ref(e, label, s[i:j]) or_return
		p.chars += MAX_REF_CHARS
		p.blank = false
		return after, true
	}
	return i, refuse(e, s, i)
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
	for cmd in ([?]string {
			"\\[", "\\(", "\\begin", "\\section", "\\url", "\\href", "\\texttt", "\\footnote", "\\ref", "\\label",
			"\\underline",
		}) {
		if find_from(b, 0, cmd) >= 0 {
			return false
		}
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
emit_heading :: proc(e: ^Emitter, level: int, arg: string, star: bool) -> bool {
	hp: Para
	para_init(&hp)
	if star {
		put(e, "#heading(level: ") or_return
		put_byte(e, u8('0' + level)) or_return
		put(e, ", numbering: none)[") or_return
	} else {
		for _ in 0 ..< level {
			put_byte(e, '=') or_return
		}
		put_byte(e, ' ') or_return
		step_section(e, level)
	}
	latex_inline(e, &hp, arg, .Heading) or_return
	inl_done(e, &hp) or_return
	if hp.chars == 0 && hp.extra == 0 {
		return reject_at(e, arg)
	}
	if star {
		put_byte(e, ']') or_return
	}
	put_byte(e, '\n') or_return
	return para_node(e, &hp, .Heading)
}

// The name of the environment that `\begin{` or `\end{` at s[i] names.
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

// The next position after k that is neither escaped nor in a comment. The
// address of \url and \href is passed over whole.
skip_escaped :: proc(e: ^Emitter, s: string, k: int) -> int {
	if s[k] == '%' {
		j := k
		for j < len(s) && s[j] != '\n' {
			j += 1
		}
		e.work += j - k
		return max(j, k + 1)
	}
	if s[k] == '\\' {
		if has_at(s, k, "\\url{") {
			return max(group_end(e, s, k + len("\\url")), k + 2)
		}
		if has_at(s, k, "\\href{") {
			return max(group_end(e, s, k + len("\\href")), k + 2)
		}
		return k + 2
	}
	return k + 1
}

// The index of the `\end{name}` that closes the environment opened before from.
env_end :: proc(e: ^Emitter, s: string, from: int, name: string) -> int {
	depth := 0
	k := from
	defer e.work += min(k, len(s)) - from
	for k < len(s) {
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
		k = skip_escaped(e, s, k)
	}
	return -1
}

// The next `\item` of this list, not inside a nested environment.
@(private = "file")
next_item :: proc(e: ^Emitter, s: string, from: int) -> int {
	depth := 0
	k := from
	defer e.work += min(k, len(s)) - from
	for k < len(s) {
		if has_at(s, k, "\\begin{") {
			depth += 1
		} else if has_at(s, k, "\\end{") {
			depth -= 1
		} else if depth == 0 && has_at(s, k, "\\item") && (k + 5 >= len(s) || !is_letter(s[k + 5])) {
			return k
		}
		k = skip_escaped(e, s, k)
	}
	return -1
}

// `\begin{itemize}` and `\begin{enumerate}`: each item is a content block, so
// that the items are spaced as the Rust version spaced them.
@(private = "file")
emit_list :: proc(e: ^Emitter, marker: string, body: string, ctx: Blocks) -> bool {
	if ctx.lists >= MAX_LIST_DEPTH {
		return reject_at(e, latex_word(body, skip_blank(body, 0)))
	}
	at := next_item(e, body, 0)
	start := skip_blank(body, 0)
	if at < 0 || start != at {
		return reject_at(e, latex_word(body, start))
	}
	for at >= 0 {
		from := at + len("\\item")
		if from < len(body) && skip_blank(body, from) < len(body) && body[skip_blank(body, from)] == '[' {
			return reject_at(e, latex_word(body, skip_blank(body, from)))
		}
		following := next_item(e, body, from)
		stop := following if following >= 0 else len(body)
		put(e, marker) or_return
		put(e, " #[\n") or_return
		parse_blocks(e, body[from:stop], Blocks{ctx.lists + 1, true, ctx.float, ctx.sized}) or_return
		put(e, "]\n\n") or_return
		at = following
	}
	return true
}

@(private = "file")
emit_environment :: proc(e: ^Emitter, s: string, i: int, ctx: Blocks) -> (next: int, ok: bool) {
	name, after := env_name(s, i + len("\\begin{"))
	word := s[i:after] if after > i + len("\\begin{") else latex_word(s, i)
	switch name {
	case "figure", "table":
		return emit_float(e, s, i, after, name, ctx)
	case "tabular":
		return emit_tabular(e, s, i, after)
	case "itemize", "enumerate", "quote", "abstract", "cases", "align", "align*":
	case:
		return i, reject_at(e, word)
	}
	end := env_end(e, s, after, name)
	if end < 0 {
		return i, reject_at(e, word)
	}
	stop := end + len("\\end{") + len(name) + 1
	inner := s[after:end]
	switch name {
	case "cases":
		display_formula(e, latex_math, s[i:stop]) or_return
		return stop, true
	case "align", "align*":
		display_formula(e, latex_align, inner) or_return
		return stop, true
	}
	if e.depth >= MAX_NEST {
		return i, reject_at(e, word)
	}
	enter(e) or_return
	defer leave(e)
	switch name {
	case "itemize", "enumerate":
		outer := e.target
		e.target = {}
		emit_list(e, "-" if name == "itemize" else "+", inner, ctx) or_return
		e.target = outer
	case:
		put(e, "#quote(block: true)[\n") or_return
		parse_blocks(e, inner, Blocks{ctx.lists, true, ctx.float, ctx.sized}) or_return
		put(e, "]\n\n") or_return
	}
	add_node(e, .Item, 0, 0) or_return
	return stop, true
}

// Paragraphs, headings, display formulas and environments of s. Headings are
// only admitted at the top.
parse_blocks :: proc(e: ^Emitter, body: string, scope: Blocks) -> bool {
	ctx := scope
	i := 0
	n := len(body)
	for {
		i = skip_blank(body, i)
		if i >= n {
			break
		}
		switch {
		case ctx.float && has_at(body, i, "\\centering") && (i + 10 >= n || !is_letter(body[i + 10])):
			i += len("\\centering")
		case has_at(body, i, "\\subsubsection"), has_at(body, i, "\\subsection"), has_at(body, i, "\\section"):
			level, width := 1, len("\\section")
			if has_at(body, i, "\\subsubsection") {
				level, width = 3, len("\\subsubsection")
			} else if has_at(body, i, "\\subsection") {
				level, width = 2, len("\\subsection")
			}
			star := has_at(body, i + width, "*")
			if star {
				width += 1
			}
			if ctx.nested || !has_at(body, i + width, "{") {
				return refuse(e, body, i)
			}
			arg, after := read_group(e, body, i + width) or_return
			e.work += after - i
			emit_heading(e, level, arg, star) or_return
			i = after
		case has_at(body, i, "\\["), has_at(body, i, "$$"):
			closer := "\\]" if body[i] == '\\' else "$$"
			j := math_end(e, body, i + 2, closer)
			if j < 0 {
				return refuse(e, body, i)
			}
			display_formula(e, latex_math, body[i + 2:j]) or_return
			i = j + 2
		case has_at(body, i, "\\begin{equation"):
			star := has_at(body, i, "\\begin{equation*}")
			open_len := len("\\begin{equation}") + (1 if star else 0)
			if !star && !has_at(body, i, "\\begin{equation}") {
				return refuse(e, body, i)
			}
			closer := "\\end{equation*}" if star else "\\end{equation}"
			j := math_end(e, body, i + open_len, closer)
			if j < 0 {
				return refuse(e, body, i)
			}
			display_formula(e, latex_math, body[i + open_len:j]) or_return
			i = j + len(closer)
		case has_at(body, i, "\\begin{"):
			next := emit_environment(e, body, i, ctx) or_return
			i = next
		case has_at(body, i, "\\end{"), has_at(body, i, "\\item"):
			return refuse(e, body, i)
		case:
			// A paragraph runs to a blank line or the next block construct.
			j := i
			no_dollar, no_paren := false, false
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
				// A formula or an address is passed over whole, so that what stands
				// in it does not end the paragraph.
				dollar := body[j] == '$'
				if (dollar && !no_dollar) || (!no_paren && has_at(body, j, "\\(")) {
					closer := "$" if dollar else "\\)"
					if next, found := formula_in_paragraph(e, body, j + (1 if dollar else 2), closer); found {
						// `$$` right after the closer still starts a display, as before.
						j = next - 1 if dollar && has_at(body, next - 1, "$$") else next
						continue
					}
					no_dollar = no_dollar || dollar
					no_paren = no_paren || !dollar
				}
				if has_at(body, j, "\\url{") || has_at(body, j, "\\href{") {
					j = skip_escaped(e, body, j)
					continue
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
			e.work += j - i
			para: Para
			para_init(&para)
			if ctx.sized {
				para.adv, para.line_h = LATEX_SIZED_ADVANCE, LATEX_SIZED_LINE
			}
			written := len(e.buf)
			latex_inline(e, &para, body[i:j]) or_return
			inl_done(e, &para) or_return
			ctx.sized = ctx.sized || para.sized
			// A paragraph of labels draws nothing and is no node.
			if len(e.buf) != written || para.chars > 0 {
				put(e, "\n\n") or_return
				para_node(e, &para, .Para) or_return
			}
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
	e.work += 20 * len(body) // the passes of bare_math
	if bare_math(body) {
		return display_formula(e, latex_math, body)
	}
	parse_blocks(e, body, Blocks{}) or_return
	return resolve_refs(e)
}
