// json.odin: strict single-value JSON reader producing a scratch-owned tree.
//
// Why not core:encoding/json. The catalog needs (1) exact i64/u64 integers with the serde_json
// token classes (-0 is a float), (2) recoverable allocator failures reported as a status, (3) a
// serde-compatible nesting bound checked before descent and (4) last-key-wins objects whose
// members are traversed by UTF-8 byte order. core:encoding/json gives none of these as a
// contract, so the reader is isolated here and everything else (typing, validation, merge) is
// independent of it.
//
// Grammar: RFC 8259 value, no comments, no trailing commas, no raw controls in strings, no
// non-finite numbers, escapes with strict surrogate pairing. Callers pass one physical line.
package emaki_diagram_catalog

import "core:math"
import "core:strconv"
import "core:unicode/utf8"

Jkind :: enum u8 {
	Null,
	Bool,
	Int, // fits i64 (never -0)
	Uint, // positive, above max(i64), fits u64
	Float, // everything else, including -0 and tokens with a fraction or exponent
	String,
	Array,
	Object,
}

Jmember :: struct {
	key:   string,
	value: Jvalue,
}

// A decoded JSON value. Strings may borrow from the line (no escapes) or scratch. Object
// members are strictly ascending by key bytes with the LAST occurrence of a key surviving.
Jvalue :: struct {
	kind:    Jkind,
	b:       bool,
	i:       i64,
	u:       u64,
	f:       f64,
	s:       string,
	items:   []Jvalue,
	members: []Jmember,
}

@(private = "file")
Parser :: struct {
	src: string,
	pos: int,
	c:   ^Ctx,
}

// Parses exactly one value from `src` (one line). On failure the context carries a Syntax or
// Depth error with a serde-style message and column.
parse_json_line :: proc(c: ^Ctx, src: string, out: ^Jvalue) -> bool {
	p := Parser {
		src = src,
		c   = c,
	}
	skip_ws(&p)
	if !parse_value(&p, out, 0) {return false}
	skip_ws(&p)
	if p.pos < len(p.src) {
		syntax(&p, "trailing characters")
		return false
	}
	return true
}

@(private = "file")
itoa :: proc(buf: []byte, v: int) -> string {
	return strconv.write_int(buf, i64(v), 10)
}

@(private = "file")
syntax :: proc(p: ^Parser, msg: string) {
	col := p.pos + 1
	buf: [24]byte
	fail(p.c, .Syntax, "", col, msg, " at line 1 column ", itoa(buf[:], col))
}

@(private = "file")
syntax_eof :: proc(p: ^Parser, msg: string) {
	col := len(p.src)
	buf: [24]byte
	fail(p.c, .Syntax, "", col, msg, " at line 1 column ", itoa(buf[:], col))
}

@(private = "file")
skip_ws :: proc(p: ^Parser) {
	for p.pos < len(p.src) {
		switch p.src[p.pos] {
		case ' ', '\t', '\n', '\r':
			p.pos += 1
		case:
			return
		}
	}
}

@(private = "file")
is_digit :: proc(b: u8) -> bool {
	return b >= '0' && b <= '9'
}

@(private = "file")
parse_value :: proc(p: ^Parser, out: ^Jvalue, depth: int) -> bool {
	if p.pos >= len(p.src) {
		syntax_eof(p, "EOF while parsing a value")
		return false
	}
	switch p.src[p.pos] {
	case 'n':
		if !parse_word(p, "null") {return false}
		out^ = Jvalue{kind = .Null}
		return true
	case 't':
		if !parse_word(p, "true") {return false}
		out^ = Jvalue{kind = .Bool, b = true}
		return true
	case 'f':
		if !parse_word(p, "false") {return false}
		out^ = Jvalue{kind = .Bool}
		return true
	case '"':
		s, ok := parse_string(p)
		if !ok {return false}
		out^ = Jvalue{kind = .String, s = s}
		return true
	case '[':
		return parse_array(p, out, depth)
	case '{':
		return parse_object(p, out, depth)
	case '-', '0' ..= '9':
		return parse_number(p, out)
	}
	syntax(p, "expected value")
	return false
}

@(private = "file")
parse_word :: proc(p: ^Parser, word: string) -> bool {
	for k in 0 ..< len(word) {
		if p.pos + k >= len(p.src) {
			p.pos = len(p.src)
			syntax_eof(p, "EOF while parsing a value")
			return false
		}
		if p.src[p.pos + k] != word[k] {
			p.pos += k
			syntax(p, "expected ident")
			return false
		}
	}
	p.pos += len(word)
	return true
}

@(private = "file")
parse_number :: proc(p: ^Parser, out: ^Jvalue) -> bool {
	src := p.src
	n := len(src)
	start := p.pos
	i := start
	neg := false
	if src[i] == '-' {
		neg = true
		i += 1
	}
	if i >= n {
		syntax_eof(p, "EOF while parsing a value")
		return false
	}
	digits_start := i
	if src[i] == '0' {
		i += 1
		if i < n && is_digit(src[i]) {
			p.pos = i
			syntax(p, "invalid number")
			return false
		}
	} else if src[i] >= '1' && src[i] <= '9' {
		for i < n && is_digit(src[i]) {
			i += 1
		}
	} else {
		p.pos = i
		syntax(p, "invalid number")
		return false
	}
	digits_end := i
	is_float := false
	if i < n && src[i] == '.' {
		is_float = true
		i += 1
		if i >= n {
			syntax_eof(p, "EOF while parsing a value")
			return false
		}
		if !is_digit(src[i]) {
			p.pos = i
			syntax(p, "invalid number")
			return false
		}
		for i < n && is_digit(src[i]) {
			i += 1
		}
	}
	if i < n && (src[i] == 'e' || src[i] == 'E') {
		is_float = true
		i += 1
		if i < n && (src[i] == '+' || src[i] == '-') {
			i += 1
		}
		if i >= n {
			syntax_eof(p, "EOF while parsing a value")
			return false
		}
		if !is_digit(src[i]) {
			p.pos = i
			syntax(p, "invalid number")
			return false
		}
		for i < n && is_digit(src[i]) {
			i += 1
		}
	}
	token := src[start:i]
	p.pos = i

	if !is_float {
		mag: u64 = 0
		overflow := false
		for k in digits_start ..< digits_end {
			d := u64(src[k] - '0')
			if mag > (max(u64) - d) / 10 {
				overflow = true
				break
			}
			mag = mag * 10 + d
		}
		if !overflow {
			if !neg {
				if mag <= u64(max(i64)) {
					out^ = Jvalue{kind = .Int, i = i64(mag)}
				} else {
					out^ = Jvalue{kind = .Uint, u = mag}
				}
				return true
			}
			if mag == 0 {
				// serde_json reads "-0" as the float -0.0.
				z: f64 = 0
				z = -z
				out^ = Jvalue{kind = .Float, f = z}
				return true
			}
			if mag <= u64(max(i64)) {
				out^ = Jvalue{kind = .Int, i = -i64(mag)}
				return true
			}
			if mag == u64(max(i64)) + 1 {
				out^ = Jvalue{kind = .Int, i = min(i64)}
				return true
			}
		}
	}
	val, nr, ok := strconv.parse_f64_prefix(token)
	if !ok || nr != len(token) || math.is_inf(val) || math.is_nan(val) {
		syntax(p, "number out of range")
		return false
	}
	out^ = Jvalue{kind = .Float, f = val}
	return true
}

@(private = "file")
hex4 :: proc(s: string, at: int) -> (u32, bool) {
	if at < 0 || at + 4 > len(s) {return 0, false}
	v: u32 = 0
	for k in 0 ..< 4 {
		ch := s[at + k]
		d: u32
		switch {
		case ch >= '0' && ch <= '9':
			d = u32(ch - '0')
		case ch >= 'a' && ch <= 'f':
			d = u32(ch - 'a') + 10
		case ch >= 'A' && ch <= 'F':
			d = u32(ch - 'A') + 10
		case:
			return 0, false
		}
		v = v * 16 + d
	}
	return v, true
}

@(private = "file")
parse_string :: proc(p: ^Parser) -> (string, bool) {
	src := p.src
	start := p.pos + 1
	i := start
	has_escape := false
	for {
		if i >= len(src) {
			p.pos = len(src)
			syntax_eof(p, "EOF while parsing a string")
			return "", false
		}
		ch := src[i]
		if ch == '"' {break}
		if ch == '\\' {
			has_escape = true
			i += 2
			continue
		}
		if ch < 0x20 {
			p.pos = i
			syntax(p, "control character (\\u0000-\\u001F) found while parsing a string")
			return "", false
		}
		i += 1
	}
	end := i
	if !has_escape {
		p.pos = end + 1
		return src[start:end], true
	}
	buf, ok := take_slice(&p.c.scratch, u8, end - start)
	if !ok {
		fail_alloc(p.c)
		return "", false
	}
	n := 0
	j := start
	for j < end {
		ch := src[j]
		if ch != '\\' {
			buf[n] = ch
			n += 1
			j += 1
			continue
		}
		j += 1
		e := src[j]
		switch e {
		case '"':
			buf[n] = '"'
			n += 1
			j += 1
		case '\\':
			buf[n] = '\\'
			n += 1
			j += 1
		case '/':
			buf[n] = '/'
			n += 1
			j += 1
		case 'b':
			buf[n] = 8
			n += 1
			j += 1
		case 'f':
			buf[n] = 12
			n += 1
			j += 1
		case 'n':
			buf[n] = 10
			n += 1
			j += 1
		case 'r':
			buf[n] = 13
			n += 1
			j += 1
		case 't':
			buf[n] = 9
			n += 1
			j += 1
		case 'u':
			if j + 5 > end {
				p.pos = end
				syntax(p, "EOF while parsing a string")
				return "", false
			}
			a, hex_ok := hex4(src, j + 1)
			if !hex_ok {
				p.pos = j
				syntax(p, "invalid escape")
				return "", false
			}
			j += 5
			r: rune
			switch {
			case a >= 0xD800 && a <= 0xDBFF:
				if !(j + 6 <= end && src[j] == '\\' && src[j + 1] == 'u') {
					p.pos = j
					syntax(p, "unexpected end of hex escape")
					return "", false
				}
				b, b_ok := hex4(src, j + 2)
				if !b_ok {
					p.pos = j + 1
					syntax(p, "invalid escape")
					return "", false
				}
				if b < 0xDC00 || b > 0xDFFF {
					p.pos = j
					syntax(p, "lone leading surrogate in hex escape")
					return "", false
				}
				j += 6
				r = rune(0x10000 + ((a - 0xD800) << 10) + (b - 0xDC00))
			case a >= 0xDC00 && a <= 0xDFFF:
				p.pos = j - 1
				syntax(p, "lone leading surrogate in hex escape")
				return "", false
			case:
				r = rune(a)
			}
			enc, w := utf8.encode_rune(r)
			for k in 0 ..< w {
				buf[n] = enc[k]
				n += 1
			}
		case:
			p.pos = j
			syntax(p, "invalid escape")
			return "", false
		}
	}
	p.pos = end + 1
	return string(buf[:n]), true
}

@(private = "file")
parse_array :: proc(p: ^Parser, out: ^Jvalue, depth: int) -> bool {
	if depth + 1 >= MAX_JSON_DEPTH {
		p.pos += 1
		buf: [24]byte
		fail(p.c, .Depth, "", p.pos, "recursion limit exceeded at line 1 column ", itoa(buf[:], p.pos))
		return false
	}
	p.pos += 1
	skip_ws(p)
	items: [dynamic]Jvalue
	items.allocator = scratch_allocator(p.c)
	if p.pos < len(p.src) && p.src[p.pos] == ']' {
		p.pos += 1
		out^ = Jvalue{kind = .Array}
		return true
	}
	for {
		elem: Jvalue
		if !parse_value(p, &elem, depth + 1) {return false}
		if _, err := append(&items, elem); err != nil {
			fail_alloc(p.c)
			return false
		}
		skip_ws(p)
		if p.pos >= len(p.src) {
			syntax_eof(p, "EOF while parsing a list")
			return false
		}
		switch p.src[p.pos] {
		case ',':
			p.pos += 1
			skip_ws(p)
			if p.pos < len(p.src) && p.src[p.pos] == ']' {
				syntax(p, "trailing comma")
				return false
			}
		case ']':
			p.pos += 1
			out^ = Jvalue {
				kind  = .Array,
				items = items[:],
			}
			return true
		case:
			syntax(p, "expected `,` or `]`")
			return false
		}
	}
}

@(private = "file")
parse_object :: proc(p: ^Parser, out: ^Jvalue, depth: int) -> bool {
	if depth + 1 >= MAX_JSON_DEPTH {
		p.pos += 1
		buf: [24]byte
		fail(p.c, .Depth, "", p.pos, "recursion limit exceeded at line 1 column ", itoa(buf[:], p.pos))
		return false
	}
	p.pos += 1
	skip_ws(p)
	members: [dynamic]Jmember
	members.allocator = scratch_allocator(p.c)
	if p.pos < len(p.src) && p.src[p.pos] == '}' {
		p.pos += 1
		out^ = Jvalue{kind = .Object}
		return true
	}
	for {
		if p.pos >= len(p.src) {
			syntax_eof(p, "EOF while parsing an object")
			return false
		}
		if p.src[p.pos] != '"' {
			syntax(p, "key must be a string")
			return false
		}
		key, ok := parse_string(p)
		if !ok {return false}
		skip_ws(p)
		if p.pos >= len(p.src) {
			syntax_eof(p, "EOF while parsing an object")
			return false
		}
		if p.src[p.pos] != ':' {
			syntax(p, "expected `:`")
			return false
		}
		p.pos += 1
		skip_ws(p)
		m := Jmember {
			key = key,
		}
		if !parse_value(p, &m.value, depth + 1) {return false}
		if _, err := append(&members, m); err != nil {
			fail_alloc(p.c)
			return false
		}
		skip_ws(p)
		if p.pos >= len(p.src) {
			syntax_eof(p, "EOF while parsing an object")
			return false
		}
		switch p.src[p.pos] {
		case ',':
			p.pos += 1
			skip_ws(p)
			if p.pos < len(p.src) && p.src[p.pos] == '}' {
				syntax(p, "trailing comma")
				return false
			}
		case '}':
			p.pos += 1
			list, list_ok := normalize_members(p.c, members[:])
			if !list_ok {return false}
			out^ = Jvalue {
				kind    = .Object,
				members = list,
			}
			return true
		case:
			syntax(p, "expected `,` or `}`")
			return false
		}
	}
}

// Sorts members by key bytes (stable) and keeps the last occurrence of each key.
@(private = "file")
normalize_members :: proc(c: ^Ctx, m: []Jmember) -> ([]Jmember, bool) {
	n := len(m)
	strictly_sorted := true
	for k in 1 ..< n {
		if !(m[k - 1].key < m[k].key) {
			strictly_sorted = false
			break
		}
	}
	if strictly_sorted {return m, true}
	tmp, ok := take_slice(&c.scratch, Jmember, n)
	if !ok {
		fail_alloc(c)
		return nil, false
	}
	src := m
	dst := tmp
	width := 1
	for width < n {
		lo := 0
		for lo < n {
			mid := min(lo + width, n)
			hi := min(lo + 2 * width, n)
			a := lo
			b := mid
			k := lo
			for a < mid && b < hi {
				// Stable: take the right element only when strictly smaller.
				if src[b].key < src[a].key {
					dst[k] = src[b]
					b += 1
				} else {
					dst[k] = src[a]
					a += 1
				}
				k += 1
			}
			for a < mid {
				dst[k] = src[a]
				a += 1
				k += 1
			}
			for b < hi {
				dst[k] = src[b]
				b += 1
				k += 1
			}
			lo = hi
		}
		src, dst = dst, src
		width *= 2
	}
	// `src` now holds the sorted data; make m the sorted storage.
	if raw_data(src) != raw_data(m) {
		copy(m, src)
	}
	w := 0
	for k in 0 ..< n {
		if k + 1 < n && m[k].key == m[k + 1].key {continue}
		m[w] = m[k]
		w += 1
	}
	return m[:w], true
}

// Member of a normalized object by key, or nil.
obj_find :: proc(v: ^Jvalue, key: string) -> ^Jvalue {
	lo := 0
	hi := len(v.members)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if v.members[mid].key < key {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo < len(v.members) && v.members[lo].key == key {return &v.members[lo].value}
	return nil
}
