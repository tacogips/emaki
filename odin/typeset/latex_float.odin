#+private
package typeset

// The figure and table floats and the tabular block of LaTeX. Every scan reads
// its body once and adds what it read to Emitter.work.

FIGURE_FLOAT :: "kind: image, supplement: [Figure]"
TABLE_FLOAT :: "kind: table, supplement: [Table]"
MAX_COLUMNS :: 64

// The command at s[i], or "" when s[i] starts none.
@(private = "file")
command_at :: proc "contextless" (s: string, i: int) -> string {
	if i >= len(s) || s[i] != '\\' {
		return ""
	}
	j := i + 1
	for j < len(s) && is_letter(s[j]) {
		j += 1
	}
	return s[i + 1:j]
}

// Whether s holds more than blanks, comments, \centering and \label.
@(private = "file")
has_content :: proc(e: ^Emitter, s: string) -> bool {
	i := 0
	defer e.work += len(s)
	for {
		i = skip_blank(s, i)
		if i >= len(s) {
			return false
		}
		switch command_at(s, i) {
		case "centering":
			i += len("\\centering")
		case "label":
			k := i + len("\\label")
			if k >= len(s) || s[k] != '{' {
				return true
			}
			for k < len(s) && s[k] != '}' {
				k += 1
			}
			i = k + 1
		case:
			return true
		}
	}
}

// The next `\caption` of a float body at or after `from`, outside braces and
// environments, or -1. `from` is outside both. Each byte is read once per float.
@(private = "file")
find_caption :: proc(e: ^Emitter, s: string, from: int) -> int {
	braces, envs := 0, 0
	k := from
	defer e.work += k - from
	for k < len(s) {
		switch {
		case has_at(s, k, "\\begin{"):
			envs += 1
		case has_at(s, k, "\\end{"):
			envs -= 1
		case s[k] == '{':
			braces += 1
		case s[k] == '}':
			braces -= 1
		case braces == 0 && envs == 0 && command_at(s, k) == "caption":
			return k
		}
		k = skip_escaped(e, s, k)
	}
	return -1
}

// The argument of the `\caption` at s[at] and the position after it.
@(private = "file")
caption_text :: proc(e: ^Emitter, s: string, at: int) -> (text: string, after: int, ok: bool) {
	open := skip_blank(s, at + len("\\caption"))
	text, after = read_group(e, s, open) or_return
	e.work += after - open
	return text, after, true
}

@(private = "file")
open_figure :: proc(e: ^Emitter, table: bool) -> bool {
	put(e, "#figure(") or_return
	put(e, TABLE_FLOAT if table else FIGURE_FLOAT) or_return
	return put(e, ", [\n")
}

// Ends the figure after its body. A figure without a caption takes no number.
@(private = "file")
close_figure :: proc(e: ^Emitter, caption: string, captioned, top: bool) -> bool {
	put_byte(e, ']') or_return
	if captioned {
		put(e, ", caption: ") or_return
		put(e, "figure.caption(position: top, [" if top else "[") or_return
		para: Para
		para_init(&para)
		latex_inline(e, &para, caption, .Caption) or_return
		inl_done(e, &para) or_return
		put(e, "])" if top else "]") or_return
	} else {
		put(e, ", numbering: none") or_return
	}
	return put(e, ")\n\n")
}

// `\begin{figure}` or `\begin{table}` at s[i], whose name ends before after.
emit_float :: proc(e: ^Emitter, s: string, i, after: int, name: string, ctx: Blocks) -> (next: int, ok: bool) {
	word := s[i:after]
	table := name == "table"
	end := env_end(e, s, after, name)
	if ctx.float || end < 0 || e.depth >= MAX_NEST {
		return i, reject_at(e, word)
	}
	k := after
	for k < end && (s[k] == ' ' || s[k] == '\t') {
		k += 1
	}
	if k < end && s[k] == '[' {
		j := k + 1
		for j < end && (is_letter(s[j]) || s[j] == '!') {
			j += 1
		}
		if j >= end || s[j] != ']' {
			return i, reject_at(e, latex_word(s, k))
		}
		k = j + 1
	}
	inner := s[k:end]
	at := find_caption(e, inner, 0)
	first, last := at, 0
	for c := at; c >= 0; c = find_caption(e, inner, last) {
		_, last = caption_text(e, inner, c) or_return
	}
	// Captions stand above their content if content follows the last one only.
	trailing := first >= 0 && has_content(e, inner[last:])
	top := trailing && !has_content(e, inner[:first])
	sub := Blocks{lists = ctx.lists, nested = true, float = true, sized = ctx.sized}

	outer := e.target
	e.target = {}
	enter(e) or_return
	// One figure for each caption, in source order. `from` is what is not drawn yet.
	from := 0
	for at >= 0 {
		text, stop := caption_text(e, inner, at) or_return
		following := find_caption(e, inner, stop)
		open_figure(e, table) or_return
		parse_blocks(e, inner[from:at], sub) or_return
		step_float(e, table)
		from = stop
		if top || following < 0 && !trailing {
			from = following if following >= 0 else len(inner)
			parse_blocks(e, inner[stop:from], sub) or_return
		}
		close_figure(e, text, true, top) or_return
		at = following
	}
	if first < 0 || trailing && !top {
		open_figure(e, table) or_return
		parse_blocks(e, inner[from:], sub) or_return
		close_figure(e, "", false, false) or_return
	}
	leave(e)
	e.target = outer
	add_node(e, .Item, 0, 0) or_return
	return end + len("\\end{") + len(name) + 1, true
}

@(private = "file")
Separator :: enum u8 {
	End,
	Amp,
	Row,
}

// The next `&` or `\\` of a row at or after from, outside braces, formulas and
// environments.
@(private = "file")
next_separator :: proc(e: ^Emitter, s: string, from: int) -> (at: int, kind: Separator) {
	at, kind = scan_separator(e, s, from)
	e.work += at - from
	return
}

@(private = "file")
scan_separator :: proc(e: ^Emitter, s: string, from: int) -> (int, Separator) {
	braces, envs := 0, 0
	k := from
	for k < len(s) {
		outside := braces <= 0 && envs <= 0
		switch {
		case has_at(s, k, "\\\\") && outside:
			return k, .Row
		case has_at(s, k, "\\begin{"):
			envs += 1
		case has_at(s, k, "\\end{"):
			envs -= 1
		case has_at(s, k, "\\url{") || has_at(s, k, "\\href{"):
			k = skip_escaped(e, s, k)
			continue
		case s[k] == '$' || has_at(s, k, "\\("):
			closer := "$" if s[k] == '$' else "\\)"
			j := math_end(e, s, k + (1 if s[k] == '$' else 2), closer)
			// The cell keeps an unclosed formula, which the text then refuses.
			if j < 0 {
				return len(s), .End
			}
			k = j + len(closer)
			continue
		case s[k] == '{':
			braces += 1
		case s[k] == '}':
			braces -= 1
		case s[k] == '&' && outside:
			return k, .Amp
		}
		k = skip_escaped(e, s, k)
	}
	return len(s), .End
}

// The cell between from and to without the blanks and comments at its ends.
@(private = "file")
trim_cell :: proc(e: ^Emitter, s: string, from, to: int) -> string {
	a := skip_blank(s[:to], from)
	last := a
	for k := a; k < to; {
		switch {
		case s[k] == ' ' || s[k] == '\t' || s[k] == '\r' || s[k] == '\n':
			k += 1
		case s[k] == '%':
			for k < to && s[k] != '\n' {
				k += 1
			}
		case s[k] == '\\':
			k = min(k + 2, to)
			last = k
		case:
			k += 1
			last = k
		}
	}
	e.work += to - from
	return s[a:last]
}

// The width of a horizontal rule command, or "" for any other command.
@(private = "file")
rule_stroke :: proc "contextless" (name: string) -> string {
	switch name {
	case "hline", "midrule":
		return "0.5pt"
	case "toprule", "bottomrule":
		return "1pt"
	}
	return ""
}

@(private = "file")
put_count :: proc(e: ^Emitter, n: int) -> bool {
	return put_milli(e, u64(n) * 1000)
}

// `\begin{tabular}{SPEC}` at s[i], whose name ends before after.
emit_tabular :: proc(e: ^Emitter, s: string, i, after: int) -> (next: int, ok: bool) {
	word := s[i:after]
	end := env_end(e, s, after, "tabular")
	if end < 0 || after >= end || s[after] != '{' {
		return i, reject_at(e, word)
	}
	columns := 0
	aligns: [MAX_COLUMNS]u8
	lines: [MAX_COLUMNS + 1]bool
	k := after + 1
	for k < end && s[k] != '}' {
		switch s[k] {
		case 'l', 'c', 'r':
			if columns >= MAX_COLUMNS {
				return i, reject_at(e, latex_word(s, k))
			}
			aligns[columns] = s[k]
			columns += 1
		case '|':
			if lines[columns] {
				return i, reject_at(e, latex_word(s, k))
			}
			lines[columns] = true
		case ' ', '\t', '\r', '\n':
		case:
			return i, reject_at(e, latex_word(s, k))
		}
		k += 1
	}
	e.work += k - after
	if k >= end || columns == 0 {
		return i, reject_at(e, word)
	}
	body := s[k + 1:end]

	put(e, "#table(columns: ") or_return
	put_count(e, columns) or_return
	put(e, ", align: (") or_return
	for x in 0 ..< columns {
		switch aligns[x] {
		case 'l':
			put(e, "left, ") or_return
		case 'c':
			put(e, "center, ") or_return
		case:
			put(e, "right, ") or_return
		}
	}
	put(e, "), stroke: none, ") or_return
	for x in 0 ..= columns {
		if lines[x] {
			put(e, "table.vline(x: ") or_return
			put_count(e, x) or_return
			put(e, ", stroke: 0.5pt), ") or_return
		}
	}

	total := 0
	c := 0
	for {
		// rules stand at the start of a row
		rules := 0
		for {
			c = skip_blank(body, c)
			name := command_at(body, c)
			stroke := rule_stroke(name)
			if stroke == "" {
				break
			}
			if rules > 0 {
				return i, reject_at(e, latex_word(body, c))
			}
			put(e, "table.hline(stroke: ") or_return
			put(e, stroke) or_return
			put(e, "), ") or_return
			rules += 1
			c += 1 + len(name)
		}
		if c >= len(body) {
			break
		}
		cells := 0
		for {
			at, kind := next_separator(e, body, c)
			cell := trim_cell(e, body, c, at)
			if kind == .End && cells == 0 && cell == "" {
				c = len(body)
				break
			}
			put_byte(e, '[') or_return
			para: Para
			para_init(&para)
			latex_inline(e, &para, cell, .Cell) or_return
			inl_done(e, &para) or_return
			put(e, "], ") or_return
			charge_token(e) or_return
			cells += 1
			total += 1
			c = at
			if kind == .Amp {
				if cells + 1 > columns {
					return i, reject_at(e, latex_word(body, at))
				}
				c += 1
				continue
			}
			if kind == .Row {
				c += 2
				if c < len(body) && (body[c] == '[' || body[c] == '*') {
					return i, reject_at(e, latex_word(body, at))
				}
			}
			break
		}
		if cells > 0 {
			for n := cells; n < columns; n += 1 {
				put(e, "[], ") or_return
				charge_token(e) or_return
			}
		}
		if c >= len(body) {
			break
		}
	}
	if total == 0 {
		return i, reject_at(e, word)
	}
	put(e, ")\n\n") or_return
	add_node(e, .Item, 0, 0) or_return
	return end + len("\\end{tabular}"), true
}
