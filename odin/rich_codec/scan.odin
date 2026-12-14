package rich_codec

// Iterative JSON syntax scanner for the persistence envelope. It mirrors the
// grammar, the first-failure order and the byte offsets of rich/json.rs, but
// produces flat tokens (kind, byte span, subtree end, child count) instead of
// a value tree. There is no recursion on input depth: containers use a fixed
// frame stack bounded by MAX_DEPTH. Strings stay raw until a schema reader
// needs their decoded bytes; numbers stay lexemes.

@(private)
Tok_Kind :: enum u8 {
	Null,
	False,
	True,
	Number,
	String,
	Array,
	Object,
}

// start/end are byte offsets of the token text (strings include the quotes).
// sub_end is the index of the first token after the subtree. count is the
// number of elements (arrays) or members (objects, keys not counted). An
// object's members are its tokens: key, value, key, value, ...
@(private)
Token :: struct {
	kind:    Tok_Kind,
	start:   int,
	end:     int,
	sub_end: int,
	count:   int,
}

@(private)
Parser :: struct {
	input:  string,
	pos:    int,
	tokens: [dynamic]Token,
	err:    Persist_Error,
}

@(private)
fail :: proc(p: ^Parser, code: Error, off: int, msg: string) -> bool {
	p.err = Persist_Error {
		code    = code,
		offset  = off,
		message = msg,
	}
	return false
}

@(private)
is_ws :: #force_inline proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\r' || c == '\n'
}

@(private)
is_digit :: #force_inline proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9'
}

@(private)
skip_ws :: proc(p: ^Parser) {
	for p.pos < len(p.input) && is_ws(p.input[p.pos]) {
		p.pos += 1
	}
}

@(private)
consume :: proc(p: ^Parser, c: u8) -> bool {
	if p.pos < len(p.input) && p.input[p.pos] == c {
		p.pos += 1
		return true
	}
	return false
}

// Appends a token that ends at the current position. Enforces the value and
// key budget at the token start.
@(private)
push_token :: proc(p: ^Parser, kind: Tok_Kind, start: int) -> (idx: int, ok: bool) {
	if len(p.tokens) >= MAX_VALUES {
		return 0, fail(p, .Limit_Exceeded, start, MSG_LIMIT)
	}
	idx = len(p.tokens)
	_, aerr := append(&p.tokens, Token{kind = kind, start = start, end = p.pos, sub_end = idx + 1})
	if aerr != nil {
		return 0, fail(p, .Out_Of_Memory, 0, MSG_OOM)
	}
	return idx, true
}

@(private)
scan_literal :: proc(p: ^Parser, word: string) -> bool {
	end := p.pos + len(word)
	if end <= len(p.input) && p.input[p.pos:end] == word {
		p.pos = end
		return true
	}
	return fail(p, .Syntax, p.pos, "invalid literal")
}

@(private)
hex_value :: proc "contextless" (c: u8) -> (v: u32, ok: bool) {
	switch {
	case c >= '0' && c <= '9':
		return u32(c - '0'), true
	case c >= 'a' && c <= 'f':
		return u32(c - 'a') + 10, true
	case c >= 'A' && c <= 'F':
		return u32(c - 'A') + 10, true
	}
	return 0, false
}

@(private)
scan_hex4 :: proc(p: ^Parser) -> (v: u32, ok: bool) {
	for _ in 0 ..< 4 {
		if p.pos >= len(p.input) {
			return 0, fail(p, .Syntax, p.pos, "incomplete Unicode escape")
		}
		d, dok := hex_value(p.input[p.pos])
		if !dok {
			return 0, fail(p, .Syntax, p.pos, "invalid Unicode escape")
		}
		v = v * 16 + d
		p.pos += 1
	}
	return v, true
}

// Scans a string literal at the cursor; returns its start offset.
@(private)
scan_string :: proc(p: ^Parser) -> (start: int, ok: bool) {
	if !consume(p, '"') {
		return 0, fail(p, .Syntax, p.pos, "expected string")
	}
	start = p.pos - 1
	for {
		if p.pos >= len(p.input) {
			return 0, fail(p, .Syntax, p.pos, "unterminated string")
		}
		c := p.input[p.pos]
		switch {
		case c == '"':
			p.pos += 1
			return start, true
		case c == '\\':
			p.pos += 1
			if p.pos >= len(p.input) {
				return 0, fail(p, .Syntax, p.pos, "unterminated escape")
			}
			esc := p.input[p.pos]
			p.pos += 1
			switch esc {
			case '"', '\\', '/', 'b', 'f', 'n', 'r', 't':
			case 'u':
				first, fok := scan_hex4(p)
				if !fok {
					return 0, false
				}
				if first >= 0xD800 && first <= 0xDBFF {
					if !consume(p, '\\') || !consume(p, 'u') {
						return 0, fail(p, .Syntax, p.pos, "expected low surrogate")
					}
					second, sok := scan_hex4(p)
					if !sok {
						return 0, false
					}
					if second < 0xDC00 || second > 0xDFFF {
						return 0, fail(p, .Syntax, p.pos, "invalid low surrogate")
					}
				} else if first >= 0xDC00 && first <= 0xDFFF {
					return 0, fail(p, .Syntax, p.pos, "unexpected low surrogate")
				}
			case:
				return 0, fail(p, .Syntax, p.pos, "invalid escape")
			}
		case c < 0x20:
			return 0, fail(p, .Syntax, p.pos, "unescaped control character")
		case:
			p.pos += 1
		}
	}
}

// Consumes a run of digits, enforcing the lexeme budget as it goes.
@(private)
scan_digits :: proc(p: ^Parser, start: int) -> bool {
	for p.pos < len(p.input) && is_digit(p.input[p.pos]) {
		p.pos += 1
		if p.pos - start > MAX_NUMBER {
			return fail(p, .Limit_Exceeded, start, MSG_LIMIT)
		}
	}
	return true
}

@(private)
scan_number :: proc(p: ^Parser) -> bool {
	start := p.pos
	consume(p, '-')
	if consume(p, '0') {
		if p.pos < len(p.input) && is_digit(p.input[p.pos]) {
			return fail(p, .Syntax, p.pos, "leading zero")
		}
	} else {
		if !(p.pos < len(p.input) && p.input[p.pos] >= '1' && p.input[p.pos] <= '9') {
			return fail(p, .Syntax, p.pos, "expected digit")
		}
		if !scan_digits(p, start) {
			return false
		}
	}
	if consume(p, '.') {
		if !(p.pos < len(p.input) && is_digit(p.input[p.pos])) {
			return fail(p, .Syntax, p.pos, "expected fractional digit")
		}
		if !scan_digits(p, start) {
			return false
		}
	}
	if p.pos < len(p.input) && (p.input[p.pos] == 'e' || p.input[p.pos] == 'E') {
		p.pos += 1
		if p.pos < len(p.input) && (p.input[p.pos] == '+' || p.input[p.pos] == '-') {
			p.pos += 1
		}
		if !(p.pos < len(p.input) && is_digit(p.input[p.pos])) {
			return fail(p, .Syntax, p.pos, "expected exponent digit")
		}
		if !scan_digits(p, start) {
			return false
		}
	}
	if p.pos - start > MAX_NUMBER {
		return fail(p, .Limit_Exceeded, start, MSG_LIMIT)
	}
	return true
}

// Object key followed by its colon: ws string ws ':'.
@(private)
scan_key :: proc(p: ^Parser) -> bool {
	skip_ws(p)
	start, ok := scan_string(p)
	if !ok {
		return false
	}
	_, pok := push_token(p, .String, start)
	if !pok {
		return false
	}
	skip_ws(p)
	if !consume(p, ':') {
		return fail(p, .Syntax, p.pos, "expected colon")
	}
	return true
}

@(private)
close_container :: proc(p: ^Parser, idx: int) {
	p.tokens[idx].end = p.pos
	p.tokens[idx].sub_end = len(p.tokens)
}

@(private)
Frame :: struct {
	tok: int,
	obj: bool,
}

// Parses exactly one JSON value followed by optional whitespace to EOF.
// On failure p.err holds the error. Tokens are appended to p.tokens.
@(private)
parse_document :: proc(p: ^Parser) -> bool {
	stack: [MAX_DEPTH]Frame
	depth := 0
	for {
		skip_ws(p)
		start := p.pos
		if start >= len(p.input) {
			return fail(p, .Syntax, start, "expected JSON value")
		}
		switch p.input[start] {
		case 'n':
			if !scan_literal(p, "null") {
				return false
			}
			if _, ok := push_token(p, .Null, start); !ok {
				return false
			}
		case 't':
			if !scan_literal(p, "true") {
				return false
			}
			if _, ok := push_token(p, .True, start); !ok {
				return false
			}
		case 'f':
			if !scan_literal(p, "false") {
				return false
			}
			if _, ok := push_token(p, .False, start); !ok {
				return false
			}
		case '"':
			s, ok := scan_string(p)
			if !ok {
				return false
			}
			if _, pok := push_token(p, .String, s); !pok {
				return false
			}
		case '-', '0' ..= '9':
			if !scan_number(p) {
				return false
			}
			if _, ok := push_token(p, .Number, start); !ok {
				return false
			}
		case '[', '{':
			if depth >= MAX_DEPTH {
				return fail(p, .Limit_Exceeded, start, MSG_LIMIT)
			}
			is_obj := p.input[start] == '{'
			kind := Tok_Kind.Array
			closer: u8 = ']'
			if is_obj {
				kind = .Object
				closer = '}'
			}
			idx, ok := push_token(p, kind, start)
			if !ok {
				return false
			}
			p.pos += 1
			skip_ws(p)
			if consume(p, closer) {
				close_container(p, idx)
			} else {
				stack[depth] = Frame{idx, is_obj}
				depth += 1
				if is_obj && !scan_key(p) {
					return false
				}
				continue
			}
		case:
			return fail(p, .Syntax, start, "expected JSON value")
		}

		// A value is complete: close containers and find the next member.
		for {
			if depth == 0 {
				skip_ws(p)
				if p.pos != len(p.input) {
					return fail(p, .Syntax, p.pos, "trailing input")
				}
				return true
			}
			f := stack[depth - 1]
			p.tokens[f.tok].count += 1
			skip_ws(p)
			if f.obj {
				if consume(p, '}') {
					close_container(p, f.tok)
					depth -= 1
					continue
				}
				if !consume(p, ',') {
					return fail(p, .Syntax, p.pos, "expected comma or closing brace")
				}
				if !scan_key(p) {
					return false
				}
			} else {
				if consume(p, ']') {
					close_container(p, f.tok)
					depth -= 1
					continue
				}
				if !consume(p, ',') {
					return fail(p, .Syntax, p.pos, "expected comma or closing bracket")
				}
			}
			break
		}
	}
}

// ---------------------------------------------------------------------------
// Decoded string access (input already validated by the scanner)

@(private)
put_rune :: proc(out: []u8, n: int, cp: u32) -> int {
	buf: [4]u8
	w := 0
	switch {
	case cp < 0x80:
		buf[0] = u8(cp)
		w = 1
	case cp < 0x800:
		buf[0] = 0xC0 | u8(cp >> 6)
		buf[1] = 0x80 | u8(cp & 0x3F)
		w = 2
	case cp < 0x10000:
		buf[0] = 0xE0 | u8(cp >> 12)
		buf[1] = 0x80 | u8((cp >> 6) & 0x3F)
		buf[2] = 0x80 | u8(cp & 0x3F)
		w = 3
	case:
		buf[0] = 0xF0 | u8(cp >> 18)
		buf[1] = 0x80 | u8((cp >> 12) & 0x3F)
		buf[2] = 0x80 | u8((cp >> 6) & 0x3F)
		buf[3] = 0x80 | u8(cp & 0x3F)
		w = 4
	}
	if n + w <= len(out) {
		for i in 0 ..< w {
			out[n + i] = buf[i]
		}
	}
	return w
}

@(private)
hex4_at :: proc "contextless" (s: string, i: int) -> u32 {
	v: u32 = 0
	for k in 0 ..< 4 {
		d, _ := hex_value(s[i + k])
		v = v * 16 + d
	}
	return v
}

// Decodes the content of a validated string literal (the bytes between the
// quotes). Returns the full decoded length. Bytes are written only for pieces
// that fit completely in out, so the call with a nil out counts and the call
// with an exactly sized out fills.
@(private)
unescape :: proc(raw: string, out: []u8) -> int {
	n := 0
	i := 0
	for i < len(raw) {
		if raw[i] != '\\' {
			j := i
			for j < len(raw) && raw[j] != '\\' {
				j += 1
			}
			run := j - i
			if n + run <= len(out) {
				copy(out[n:], raw[i:j])
			}
			n += run
			i = j
			continue
		}
		if i + 1 >= len(raw) {
			break // unreachable for scanned input
		}
		esc := raw[i + 1]
		i += 2
		c: u8
		switch esc {
		case 'b':
			c = 0x08
		case 'f':
			c = 0x0C
		case 'n':
			c = '\n'
		case 'r':
			c = '\r'
		case 't':
			c = '\t'
		case 'u':
			if i + 4 > len(raw) {
				return n
			}
			cp := hex4_at(raw, i)
			i += 4
			if cp >= 0xD800 && cp <= 0xDBFF && i + 6 <= len(raw) {
				lo := hex4_at(raw, i + 2)
				i += 6
				cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00)
			}
			n += put_rune(out, n, cp)
			continue
		case:
			c = esc // quote, backslash, solidus
		}
		if n + 1 <= len(out) {
			out[n] = c
		}
		n += 1
	}
	return n
}
