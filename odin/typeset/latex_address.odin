#+private
package typeset

// The balanced group of \url or \href at s[i]. Braces balance, no blank and no
// control character stands in it, and a backslash escapes only `% # _ &`.
url_group :: proc(e: ^Emitter, s: string, cmd, i: int) -> (url: string, next: int, ok: bool) {
	if i >= len(s) || s[i] != '{' {
		return "", i, refuse(e, s, cmd)
	}
	depth := 0
	k := i
	defer e.work += min(k, len(s)) - i
	for k < len(s) {
		c := s[k]
		switch {
		case c == '{':
			depth += 1
		case c == '}':
			depth -= 1
			if depth == 0 {
				return s[i + 1:k], k + 1, true
			}
		case c == '\\':
			if k + 1 >= len(s) || (s[k + 1] != '%' && s[k + 1] != '#' && s[k + 1] != '_' && s[k + 1] != '&') {
				return "", i, refuse(e, s, cmd)
			}
			k += 1
		case c <= 0x20 || c == 0x7F:
			return "", i, refuse(e, s, cmd)
		case c >= 0x80:
			w := scalar_width(s, k)
			if w == 0 {
				return "", i, refuse(e, s, cmd)
			}
			k += w - 1
		}
		k += 1
	}
	return "", i, refuse(e, s, cmd)
}

// #raw("u"), with the backslashes of the four escapes dropped.
emit_url :: proc(e: ^Emitter, p: ^Para, u: string) -> bool {
	put(e, "#raw(\"") or_return
	from := 0
	for i := 0; i < len(u); i += 1 {
		if u[i] == '\\' {
			chars := put_escaped(e, u[from:i]) or_return
			p.chars += u64(chars)
			from = i + 1
			i += 1
		}
	}
	chars := put_escaped(e, u[from:]) or_return
	p.chars += u64(chars)
	p.blank = false
	return put(e, "\")")
}

// #raw("x") of the plain text of \texttt.
emit_texttt :: proc(e: ^Emitter, p: ^Para, x: string) -> bool {
	put(e, "#raw(\"") or_return
	i := 0
	for i < len(x) {
		c := x[i]
		piece := ""
		switch c {
		case ' ', '\t', '\r', '\n':
			for i < len(x) && is_blank_byte(x[i]) {
				i += 1
			}
			piece = " "
		case '\\':
			if i + 1 >= len(x) {
				return refuse(e, x, i)
			}
			switch x[i + 1] {
			case '_', '%', '#', '&', '$', '{', '}':
				piece = x[i + 1:i + 2]
				i += 2
			case:
				return refuse(e, x, i)
			}
		case '{', '}', '$', '%', '#', '&', '_', '^', '"':
			return refuse(e, x, i)
		case '~':
			piece = "\u00A0"
			i += 1
		case '`', '\'':
			text, width := ligature(x, i)
			piece = text
			i += width
		case:
			w := scalar_width(x, i)
			if w == 0 {
				return refuse(e, x, i)
			}
			piece = x[i:i + w]
			i += w
		}
		chars := put_escaped(e, piece) or_return
		p.chars += u64(chars)
	}
	p.blank = false
	return put(e, "\")")
}
