// value.odin: the JSON value tree, a growable checked byte buffer, a strict parser that mirrors
// serde_json 1.0 (StrRead, default features) and a compact printer that mirrors its output.
//
// Everything here is scratch: values live in a caller-supplied region allocator and are released
// by one region_free. Decoded strings borrow the input when they contain no escapes, so a Value
// tree never outlives the call that borrowed the text.
//
// serde_json compatibility notes (each is covered by tests):
//   * Duplicate object keys: the last occurrence wins at every depth (BTreeMap::insert), and every
//     occurrence must still be syntactically valid. Objects are stored sorted by key bytes.
//   * Integers become u64 or i64; "-0", integers beyond the 64-bit range and everything with a
//     fraction or exponent become f64 through the same non-round-trip algorithm serde_json uses
//     without the float_roundtrip feature (significand as f64 times or divided by a power of ten).
//   * 127 nested containers are accepted, the 128th is "recursion limit exceeded".
//   * Error text and the byte column match serde_json's StrRead positions (line is always 1 here
//     because a JSONL row never contains LF).
package emaki_diagram_io

import "core:mem"
import "core:strconv"
import "core:unicode/utf8"

MAX_DEPTH :: 128 // serde_json remaining_depth; the 128th open container fails

Kind :: enum u8 {
	Null,
	Bool,
	UInt, // u64 in `bits`
	NegInt, // i64 in `bits` (bit pattern)
	Float, // f64 in `bits` (bit pattern)
	String,
	Array,
	Object, // `members` sorted strictly ascending by key bytes
}

Member :: struct {
	key: string,
	val: Value,
}

Value :: struct {
	kind:    Kind,
	bits:    u64,
	s:       string,
	items:   []Value,
	members: []Member,
}

v_bool :: proc(b: bool) -> Value {
	return Value{kind = .Bool, bits = b ? 1 : 0}
}

v_str :: proc(s: string) -> Value {
	return Value{kind = .String, s = s}
}

v_u64 :: proc(u: u64) -> Value {
	return Value{kind = .UInt, bits = u}
}

v_i64 :: proc(i: i64) -> Value {
	if i >= 0 {return Value{kind = .UInt, bits = u64(i)}}
	return Value{kind = .NegInt, bits = u64(i)}
}

// serde_json Number::from_f64: non-finite becomes null.
v_f64 :: proc(f: f64) -> Value {
	if !f64_finite(f) {return Value{kind = .Null}}
	return Value{kind = .Float, bits = transmute(u64)f}
}

f64_finite :: proc(f: f64) -> bool {
	return f == f && f <= F64_MAX && f >= -F64_MAX
}

F64_MAX :: 1.7976931348623157e308

// Value::as_f64 for numbers.
as_f64 :: proc(v: Value) -> (f: f64, ok: bool) {
	#partial switch v.kind {
	case .UInt:
		return f64(v.bits), true
	case .NegInt:
		return f64(i64(v.bits)), true
	case .Float:
		return transmute(f64)v.bits, true
	}
	return 0, false
}

// ---------------------------------------------------------------------------------------
// Checked growable byte buffer
// ---------------------------------------------------------------------------------------

Fail :: enum u8 {
	None,
	Oom,
	Capacity,
	Bad_Utf8,
}

Buf :: struct {
	data: []byte, // whole allocation; len(data) is the capacity
	n:    int,
	a:    mem.Allocator,
	fail: Fail,
}

buf_make :: proc(a: mem.Allocator) -> Buf {
	return Buf{a = a}
}

buf_free :: proc(b: ^Buf) {
	if len(b.data) > 0 {mem.free_bytes(b.data, b.a)}
	b^ = Buf{}
}

// Room for `extra` more bytes. Sticky failure: every later call fails too.
buf_reserve :: proc(b: ^Buf, extra: int) -> bool {
	if b.fail != .None {return false}
	if extra < 0 || b.n > max(int) - extra {
		b.fail = .Capacity
		return false
	}
	need := b.n + extra
	if need <= len(b.data) {return true}
	newcap := len(b.data)
	if newcap > max(int) / 2 {
		newcap = need
	} else {
		newcap *= 2
	}
	if newcap < need {newcap = need}
	if newcap < 64 {newcap = 64}
	nd, err := mem.alloc_bytes(newcap, 1, b.a)
	if err != nil {
		b.fail = .Oom
		return false
	}
	if b.n > 0 {copy(nd, b.data[:b.n])}
	if len(b.data) > 0 {mem.free_bytes(b.data, b.a)}
	b.data = nd
	return true
}

buf_put :: proc(b: ^Buf, c: byte) {
	if !buf_reserve(b, 1) {return}
	b.data[b.n] = c
	b.n += 1
}

buf_str :: proc(b: ^Buf, s: string) {
	if len(s) == 0 {return}
	if !buf_reserve(b, len(s)) {return}
	copy(b.data[b.n:], transmute([]byte)s)
	b.n += len(s)
}

buf_bytes :: proc(b: ^Buf, s: []byte) {
	if len(s) == 0 {return}
	if !buf_reserve(b, len(s)) {return}
	copy(b.data[b.n:], s)
	b.n += len(s)
}

buf_u64 :: proc(b: ^Buf, u: u64) {
	tmp: [20]byte
	i := len(tmp)
	x := u
	for {
		i -= 1
		tmp[i] = byte('0' + x % 10)
		x /= 10
		if x == 0 {break}
	}
	buf_bytes(b, tmp[i:])
}

buf_i64 :: proc(b: ^Buf, v: i64) {
	if v >= 0 {
		buf_u64(b, u64(v))
		return
	}
	buf_put(b, '-')
	buf_u64(b, 0 - u64(v)) // two's complement magnitude, exact for i64 min
}

buf_view :: proc(b: ^Buf) -> string {
	if b.n == 0 {return ""}
	return string(b.data[:b.n])
}

// ---------------------------------------------------------------------------------------
// Parse errors (serde_json ErrorCode texts)
// ---------------------------------------------------------------------------------------

Syn_Code :: enum u8 {
	None,
	Eof_List,
	Eof_Object,
	Eof_String,
	Eof_Value,
	Expected_Colon,
	Expected_List_Comma_Or_End,
	Expected_Object_Comma_Or_End,
	Expected_Ident,
	Expected_Value,
	Invalid_Escape,
	Invalid_Number,
	Number_Out_Of_Range,
	Invalid_Unicode,
	Control_Char,
	Key_Must_Be_String,
	Lone_Surrogate,
	Trailing_Comma,
	Trailing_Chars,
	Unexpected_End_Hex,
	Recursion,
	Oom,
	Capacity,
}

syn_text :: proc(code: Syn_Code) -> string {
	switch code {
	case .None:
		return ""
	case .Eof_List:
		return "EOF while parsing a list"
	case .Eof_Object:
		return "EOF while parsing an object"
	case .Eof_String:
		return "EOF while parsing a string"
	case .Eof_Value:
		return "EOF while parsing a value"
	case .Expected_Colon:
		return "expected `:`"
	case .Expected_List_Comma_Or_End:
		return "expected `,` or `]`"
	case .Expected_Object_Comma_Or_End:
		return "expected `,` or `}`"
	case .Expected_Ident:
		return "expected ident"
	case .Expected_Value:
		return "expected value"
	case .Invalid_Escape:
		return "invalid escape"
	case .Invalid_Number:
		return "invalid number"
	case .Number_Out_Of_Range:
		return "number out of range"
	case .Invalid_Unicode:
		return "invalid unicode code point"
	case .Control_Char:
		return "control character (\\u0000-\\u001F) found while parsing a string"
	case .Key_Must_Be_String:
		return "key must be a string"
	case .Lone_Surrogate:
		return "lone leading surrogate in hex escape"
	case .Trailing_Comma:
		return "trailing comma"
	case .Trailing_Chars:
		return "trailing characters"
	case .Unexpected_End_Hex:
		return "unexpected end of hex escape"
	case .Recursion:
		return "recursion limit exceeded"
	case .Oom:
		return "out of memory"
	case .Capacity:
		return "capacity exceeded"
	}
	return ""
}

Parser :: struct {
	src:   string,
	idx:   int,
	depth: int, // remaining depth, starts at MAX_DEPTH
	a:     mem.Allocator,
	snap:  bool, // canonical re-read of stored opaque bytes: recover the exact f64
	code:  Syn_Code,
	col:   int,
}

parser_make :: proc(src: string, a: mem.Allocator, snap := false) -> Parser {
	return Parser{src = src, depth = MAX_DEPTH, a = a, snap = snap}
}

// Records the error and returns false so callers can write `return v, p_err(...)`.
p_err :: proc(p: ^Parser, code: Syn_Code, col: int) -> bool {
	p.code = code
	p.col = col
	return false
}

// serde peek_error: position just after the peeked byte.
p_peek_err :: proc(p: ^Parser, code: Syn_Code) -> bool {
	col := p.idx + 1
	if col > len(p.src) {col = len(p.src)}
	return p_err(p, code, col)
}

p_oom :: proc(p: ^Parser) -> bool {
	return p_err(p, .Oom, p.idx)
}

peek_or_null :: proc(p: ^Parser) -> byte {
	if p.idx < len(p.src) {return p.src[p.idx]}
	return 0
}

parse_ws :: proc(p: ^Parser) -> (c: byte, has: bool) {
	for p.idx < len(p.src) {
		b := p.src[p.idx]
		if b == ' ' || b == '\n' || b == '\t' || b == '\r' {
			p.idx += 1
			continue
		}
		return b, true
	}
	return 0, false
}

is_digit :: proc(c: byte) -> bool {
	return c >= '0' && c <= '9'
}

// Parses one JSON value plus trailing whitespace; anything else after it is an error.
parse_document :: proc(p: ^Parser) -> (v: Value, ok: bool) {
	v, ok = parse_value(p)
	if !ok {return v, false}
	if _, has := parse_ws(p); has {
		return Value{}, p_peek_err(p, .Trailing_Chars)
	}
	return v, true
}

parse_value :: proc(p: ^Parser) -> (v: Value, ok: bool) {
	c, has := parse_ws(p)
	if !has {return v, p_peek_err(p, .Eof_Value)}
	switch c {
	case 'n':
		p.idx += 1
		if !parse_ident(p, "ull") {return v, false}
		return Value{kind = .Null}, true
	case 't':
		p.idx += 1
		if !parse_ident(p, "rue") {return v, false}
		return v_bool(true), true
	case 'f':
		p.idx += 1
		if !parse_ident(p, "alse") {return v, false}
		return v_bool(false), true
	case '-':
		p.idx += 1
		return parse_number(p, false)
	case '0' ..= '9':
		return parse_number(p, true)
	case '"':
		p.idx += 1
		s, sok := parse_string(p)
		if !sok {return v, false}
		return v_str(s), true
	case '[':
		return parse_array(p)
	case '{':
		return parse_object(p)
	}
	return v, p_peek_err(p, .Expected_Value)
}

parse_ident :: proc(p: ^Parser, rest: string) -> bool {
	for i in 0 ..< len(rest) {
		if p.idx >= len(p.src) {return p_err(p, .Eof_Value, p.idx)}
		c := p.src[p.idx]
		p.idx += 1
		if c != rest[i] {return p_err(p, .Expected_Ident, p.idx)}
	}
	return true
}

parse_array :: proc(p: ^Parser) -> (v: Value, ok: bool) {
	p.depth -= 1
	if p.depth == 0 {return v, p_peek_err(p, .Recursion)}
	p.idx += 1
	items := make([dynamic]Value, 0, 0, p.a)
	first := true
	for {
		c, has := parse_ws(p)
		if !has {return v, p_peek_err(p, .Eof_List)}
		if c == ']' {break}
		if c == ',' && !first {
			p.idx += 1
			c2, has2 := parse_ws(p)
			if !has2 {return v, p_peek_err(p, .Eof_Value)}
			if c2 == ']' {return v, p_peek_err(p, .Trailing_Comma)}
		} else if first {
			first = false
		} else {
			return v, p_peek_err(p, .Expected_List_Comma_Or_End)
		}
		item, iok := parse_value(p)
		if !iok {return v, false}
		if _, err := append(&items, item); err != nil {return v, p_oom(p)}
	}
	p.idx += 1 // ]
	p.depth += 1
	return Value{kind = .Array, items = items[:]}, true
}

parse_object :: proc(p: ^Parser) -> (v: Value, ok: bool) {
	p.depth -= 1
	if p.depth == 0 {return v, p_peek_err(p, .Recursion)}
	p.idx += 1
	members := make([dynamic]Member, 0, 0, p.a)
	first := true
	for {
		c, has := parse_ws(p)
		if !has {return v, p_peek_err(p, .Eof_Object)}
		if c == '}' {break}
		if c == ',' && !first {
			p.idx += 1
			c2, has2 := parse_ws(p)
			if !has2 {return v, p_peek_err(p, .Eof_Value)}
			if c2 == '}' {return v, p_peek_err(p, .Trailing_Comma)}
			if c2 != '"' {return v, p_peek_err(p, .Key_Must_Be_String)}
		} else if first {
			first = false
			if c != '"' {return v, p_peek_err(p, .Key_Must_Be_String)}
		} else {
			return v, p_peek_err(p, .Expected_Object_Comma_Or_End)
		}
		p.idx += 1 // opening quote of the key
		key, kok := parse_string(p)
		if !kok {return v, false}
		colon, chas := parse_ws(p)
		if !chas {return v, p_peek_err(p, .Eof_Object)}
		if colon != ':' {return v, p_peek_err(p, .Expected_Colon)}
		p.idx += 1
		val, vok := parse_value(p)
		if !vok {return v, false}
		if _, err := append(&members, Member{key, val}); err != nil {return v, p_oom(p)}
	}
	p.idx += 1 // }
	p.depth += 1
	ms, mok := members_canonical(p.a, members[:])
	if !mok {return v, p_oom(p)}
	return Value{kind = .Object, members = ms}, true
}

// ---------------------------------------------------------------------------------------
// Strings
// ---------------------------------------------------------------------------------------

// Opening quote already consumed. Returns the decoded text: a slice of the input when there is
// no escape, otherwise a scratch copy.
parse_string :: proc(p: ^Parser) -> (s: string, ok: bool) {
	n := len(p.src)
	i := p.idx
	seg := i
	used := false
	out: Buf
	for {
		for i < n {
			ch := p.src[i]
			if ch == '"' || ch == '\\' || ch < 0x20 {break}
			i += 1
		}
		if i == n {
			p.idx = i
			return "", p_err(p, .Eof_String, i)
		}
		c := p.src[i]
		if c == '"' {
			p.idx = i + 1
			if !used {return p.src[seg:i], true}
			buf_str(&out, p.src[seg:i])
			if out.fail != .None {return "", p_oom(p)}
			return buf_view(&out), true
		}
		if c == '\\' {
			if !used {
				used = true
				out = buf_make(p.a)
			}
			buf_str(&out, p.src[seg:i])
			if out.fail != .None {
				p.idx = i
				return "", p_oom(p)
			}
			p.idx = i + 1
			if !parse_escape(p, &out) {return "", false}
			i = p.idx
			seg = i
			continue
		}
		p.idx = i + 1
		return "", p_err(p, .Control_Char, i + 1)
	}
}

next_or_eof :: proc(p: ^Parser) -> (c: byte, ok: bool) {
	if p.idx >= len(p.src) {return 0, p_err(p, .Eof_String, p.idx)}
	c = p.src[p.idx]
	p.idx += 1
	return c, true
}

hex_val :: proc(c: byte) -> int {
	switch {
	case c >= '0' && c <= '9':
		return int(c - '0')
	case c >= 'a' && c <= 'f':
		return int(c - 'a') + 10
	case c >= 'A' && c <= 'F':
		return int(c - 'A') + 10
	}
	return -1
}

decode_hex_escape :: proc(p: ^Parser) -> (n: u32, ok: bool) {
	digits: [4]int
	for k in 0 ..< 4 {
		c, cok := next_or_eof(p)
		if !cok {return 0, false}
		digits[k] = hex_val(c)
	}
	for k in 0 ..< 4 {
		if digits[k] < 0 {return 0, p_err(p, .Invalid_Escape, p.idx)}
	}
	return u32(digits[0] << 12 | digits[1] << 8 | digits[2] << 4 | digits[3]), true
}

put_rune :: proc(b: ^Buf, cp: u32) {
	switch {
	case cp < 0x80:
		buf_put(b, byte(cp))
	case cp < 0x800:
		buf_put(b, byte(0xC0 | (cp >> 6)))
		buf_put(b, byte(0x80 | (cp & 0x3F)))
	case cp < 0x10000:
		buf_put(b, byte(0xE0 | (cp >> 12)))
		buf_put(b, byte(0x80 | ((cp >> 6) & 0x3F)))
		buf_put(b, byte(0x80 | (cp & 0x3F)))
	case:
		buf_put(b, byte(0xF0 | (cp >> 18)))
		buf_put(b, byte(0x80 | ((cp >> 12) & 0x3F)))
		buf_put(b, byte(0x80 | ((cp >> 6) & 0x3F)))
		buf_put(b, byte(0x80 | (cp & 0x3F)))
	}
}

// The byte after the backslash is next. Appends the decoded scalar to `out`.
parse_escape :: proc(p: ^Parser, out: ^Buf) -> bool {
	c, cok := next_or_eof(p)
	if !cok {return false}
	switch c {
	case '"':
		buf_put(out, '"')
	case '\\':
		buf_put(out, '\\')
	case '/':
		buf_put(out, '/')
	case 'b':
		buf_put(out, 0x08)
	case 'f':
		buf_put(out, 0x0C)
	case 'n':
		buf_put(out, '\n')
	case 'r':
		buf_put(out, '\r')
	case 't':
		buf_put(out, '\t')
	case 'u':
		n1, ok1 := decode_hex_escape(p)
		if !ok1 {return false}
		cp: u32
		switch {
		case n1 >= 0xDC00 && n1 <= 0xDFFF:
			return p_err(p, .Lone_Surrogate, p.idx)
		case n1 >= 0xD800 && n1 <= 0xDBFF:
			if p.idx >= len(p.src) {return p_err(p, .Eof_String, p.idx)}
			if p.src[p.idx] != '\\' {
				p.idx += 1
				return p_err(p, .Unexpected_End_Hex, p.idx)
			}
			p.idx += 1
			if p.idx >= len(p.src) {return p_err(p, .Eof_String, p.idx)}
			if p.src[p.idx] != 'u' {
				p.idx += 1
				return p_err(p, .Unexpected_End_Hex, p.idx)
			}
			p.idx += 1
			n2, ok2 := decode_hex_escape(p)
			if !ok2 {return false}
			if n2 < 0xDC00 || n2 > 0xDFFF {return p_err(p, .Lone_Surrogate, p.idx)}
			cp = (((n1 - 0xD800) << 10) | (n2 - 0xDC00)) + 0x10000
		case:
			cp = n1
		}
		put_rune(out, cp)
	case:
		return p_err(p, .Invalid_Escape, p.idx)
	}
	if out.fail != .None {return p_oom(p)}
	return true
}

// ---------------------------------------------------------------------------------------
// Numbers (serde_json without float_roundtrip)
// ---------------------------------------------------------------------------------------

U64_MAX_DIV_10 :: 1844674407370955161
U64_MAX_MOD_10 :: 5
I32_MAX_DIV_10 :: 214748364
I32_MAX_MOD_10 :: 7

u64_would_overflow :: proc(sig, digit: u64) -> bool {
	return sig >= U64_MAX_DIV_10 && (sig > U64_MAX_DIV_10 || digit > U64_MAX_MOD_10)
}

f_value :: proc(f: f64) -> Value {
	return v_f64(f)
}

// First digit not yet consumed (after an optional minus).
parse_number :: proc(p: ^Parser, positive: bool) -> (v: Value, ok: bool) {
	start := p.idx
	if !positive && p.idx > 0 {start = p.idx - 1}
	if p.idx >= len(p.src) {return v, p_err(p, .Eof_Value, p.idx)}
	c := p.src[p.idx]
	p.idx += 1
	if c == '0' {
		if is_digit(peek_or_null(p)) {return v, p_peek_err(p, .Invalid_Number)}
		return parse_number_tail(p, positive, 0, start)
	}
	if c >= '1' && c <= '9' {
		sig := u64(c - '0')
		for {
			d := peek_or_null(p)
			if !is_digit(d) {return parse_number_tail(p, positive, sig, start)}
			digit := u64(d - '0')
			if u64_would_overflow(sig, digit) {
				f, fok := parse_long_integer(p, positive, sig, start)
				if !fok {return v, false}
				return f_value(f), true
			}
			p.idx += 1
			sig = sig * 10 + digit
		}
	}
	return v, p_err(p, .Invalid_Number, p.idx)
}

parse_number_tail :: proc(p: ^Parser, positive: bool, sig: u64, start: int) -> (v: Value, ok: bool) {
	c := peek_or_null(p)
	if c == '.' {
		f, fok := parse_decimal(p, positive, sig, 0, start)
		if !fok {return v, false}
		return f_value(f), true
	}
	if c == 'e' || c == 'E' {
		f, fok := parse_exponent(p, positive, sig, 0, start)
		if !fok {return v, false}
		return f_value(f), true
	}
	if positive {return v_u64(sig), true}
	neg := i64(0 - sig) // (sig as i64).wrapping_neg()
	if neg >= 0 {
		return f_value(-f64(sig)), true // "-0" and magnitudes beyond i64
	}
	return Value{kind = .NegInt, bits = u64(neg)}, true
}

parse_long_integer :: proc(p: ^Parser, positive: bool, sig: u64, start: int) -> (f: f64, ok: bool) {
	exponent: i32 = 0
	for {
		c := peek_or_null(p)
		if is_digit(c) {
			p.idx += 1
			if exponent < max(i32) {exponent += 1}
			continue
		}
		if c == '.' {return parse_decimal(p, positive, sig, exponent, start)}
		if c == 'e' || c == 'E' {return parse_exponent(p, positive, sig, exponent, start)}
		return f64_from_parts(p, positive, sig, exponent, start)
	}
}

parse_decimal :: proc(p: ^Parser, positive: bool, sig_in: u64, exp_in: i32, start: int) -> (f: f64, ok: bool) {
	sig := sig_in
	exponent := exp_in
	p.idx += 1 // '.'
	at_least_one := false
	for {
		c := peek_or_null(p)
		if !is_digit(c) {break}
		p.idx += 1
		digit := u64(c - '0')
		at_least_one = true
		if u64_would_overflow(sig, digit) {
			// ignore all further digits
			for is_digit(peek_or_null(p)) {p.idx += 1}
			break
		}
		sig = sig * 10 + digit
		exponent -= 1
	}
	if !at_least_one {
		if p.idx < len(p.src) {return 0, p_peek_err(p, .Invalid_Number)}
		return 0, p_peek_err(p, .Eof_Value)
	}
	tail := peek_or_null(p)
	if tail == 'e' || tail == 'E' {return parse_exponent(p, positive, sig, exponent, start)}
	return f64_from_parts(p, positive, sig, exponent, start)
}

parse_exponent :: proc(p: ^Parser, positive: bool, sig: u64, starting_exp: i32, start: int) -> (f: f64, ok: bool) {
	p.idx += 1 // e
	positive_exp := true
	switch peek_or_null(p) {
	case '+':
		p.idx += 1
	case '-':
		p.idx += 1
		positive_exp = false
	}
	c := peek_or_null(p)
	if !is_digit(c) {
		if p.idx < len(p.src) {return 0, p_peek_err(p, .Invalid_Number)}
		return 0, p_peek_err(p, .Eof_Value)
	}
	p.idx += 1
	exp := i32(c - '0')
	for {
		d := peek_or_null(p)
		if !is_digit(d) {break}
		p.idx += 1
		digit := i32(d - '0')
		if exp >= I32_MAX_DIV_10 && (exp > I32_MAX_DIV_10 || digit > I32_MAX_MOD_10) {
			// exponent overflow: error instead of infinity unless the value is zero or tiny
			if sig != 0 && positive_exp {return 0, p_err(p, .Number_Out_Of_Range, p.idx)}
			for is_digit(peek_or_null(p)) {p.idx += 1}
			if positive {return 0, true}
			return transmute(f64)(u64(1) << 63), true // negative zero
		}
		exp = exp * 10 + digit
	}
	final: i32
	if positive_exp {
		final = sat_add_i32(starting_exp, exp)
	} else {
		final = sat_add_i32(starting_exp, -exp)
	}
	return f64_from_parts(p, positive, sig, final, start)
}

sat_add_i32 :: proc(a, b: i32) -> i32 {
	s := i64(a) + i64(b)
	if s > i64(max(i32)) {return max(i32)}
	if s < i64(min(i32)) {return min(i32)}
	return i32(s)
}

f64_from_parts :: proc(p: ^Parser, positive: bool, sig: u64, exponent_in: i32, start: int) -> (f: f64, ok: bool) {
	r := f64(sig)
	e := i64(exponent_in)
	for {
		ae := e
		if ae < 0 {ae = -ae}
		if ae <= 308 {
			pw := POW10[ae]
			if e >= 0 {
				r *= pw
				if r > F64_MAX {return 0, p_err(p, .Number_Out_Of_Range, p.idx)}
			} else {
				r /= pw
			}
			break
		}
		if r == 0 {break}
		if e >= 0 {return 0, p_err(p, .Number_Out_Of_Range, p.idx)}
		r /= 1e308
		e += 308
	}
	if !positive {r = -r}
	if p.snap {r = snap_float(r, p.src[start:p.idx])}
	return r, true
}

// Canonical re-read of a float token produced by `format_f64`: serde_json's fast parser can be a
// few ULPs off for long significands, but a canonical token is the shortest digits of exactly one
// f64, so search the neighbours for the value that prints as this token.
snap_float :: proc(candidate: f64, token: string) -> f64 {
	if !f64_finite(candidate) {return candidate}
	tmp: [64]byte
	if format_f64_into(tmp[:], candidate) == token {return candidate}
	bits := transmute(u64)candidate
	sign := bits & (1 << 63)
	mag := bits & ~u64(1 << 63)
	for step in 1 ..= 8 {
		for dir in 0 ..< 2 {
			var_mag: u64
			if dir == 0 {
				var_mag = mag + u64(step)
			} else {
				if mag < u64(step) {continue}
				var_mag = mag - u64(step)
			}
			if var_mag >= 0x7FF0000000000000 {continue}
			f := transmute(f64)(var_mag | sign)
			if format_f64_into(tmp[:], f) == token {return f}
		}
	}
	return candidate
}

// ---------------------------------------------------------------------------------------
// Float printing: ryu's pretty format, as used by serde_json
// ---------------------------------------------------------------------------------------

// Shortest round-trip digits of a finite non-zero magnitude: value = 0.DIGITS * 10^kk.
shortest_digits :: proc(f: f64, digits: []byte) -> (n: int, kk: int) {
	tmp: [64]byte
	s := strconv.write_float(tmp[:], f, 'e', -1, 64)
	i := 0
	if i < len(s) && (s[i] == '-' || s[i] == '+') {i += 1}
	for i < len(s) && s[i] != 'e' && s[i] != 'E' {
		if is_digit(s[i]) && n < len(digits) {
			digits[n] = s[i]
			n += 1
		}
		i += 1
	}
	exp := 0
	neg := false
	if i < len(s) {
		i += 1
		if i < len(s) && (s[i] == '-' || s[i] == '+') {
			neg = s[i] == '-'
			i += 1
		}
		for i < len(s) && is_digit(s[i]) {
			exp = exp * 10 + int(s[i] - '0')
			i += 1
		}
	}
	if neg {exp = -exp}
	for n > 1 && digits[n - 1] == '0' {n -= 1}
	return n, exp + 1
}

// Formats `f` (finite) into `out`, which must have at least 40 bytes; returns the text.
format_f64_into :: proc(out: []byte, f: f64) -> string {
	pos := 0
	put :: proc(dst: []byte, at: ^int, ch: byte) {
		dst[at^] = ch
		at^ += 1
	}
	bits := transmute(u64)f
	if bits & (1 << 63) != 0 {put(out, &pos, '-')}
	if f == 0 {
		put(out, &pos, '0')
		put(out, &pos, '.')
		put(out, &pos, '0')
		return string(out[:pos])
	}
	mag := f
	if mag < 0 {mag = -mag}
	digits: [24]byte
	length, kk := shortest_digits(mag, digits[:])
	k := kk - length
	switch {
	case k >= 0 && kk <= 16:
		for i in 0 ..< length {put(out, &pos, digits[i])}
		for _ in 0 ..< k {put(out, &pos, '0')}
		put(out, &pos, '.')
		put(out, &pos, '0')
	case kk > 0 && kk <= 16:
		for i in 0 ..< length {
			if i == kk {put(out, &pos, '.')}
			put(out, &pos, digits[i])
		}
	case kk > -5 && kk <= 0:
		put(out, &pos, '0')
		put(out, &pos, '.')
		for _ in 0 ..< -kk {put(out, &pos, '0')}
		for i in 0 ..< length {put(out, &pos, digits[i])}
	case:
		put(out, &pos, digits[0])
		if length > 1 {
			put(out, &pos, '.')
			for i in 1 ..< length {put(out, &pos, digits[i])}
		}
		put(out, &pos, 'e')
		e := kk - 1
		if e < 0 {
			put(out, &pos, '-')
			e = -e
		} else {
			// serde_json 1.0.157 emits the explicit sign for positive exponents.
			put(out, &pos, '+')
		}
		ed: [4]byte
		en := 0
		for {
			ed[en] = byte('0' + e % 10)
			en += 1
			e /= 10
			if e == 0 {break}
		}
		for j := en - 1; j >= 0; j -= 1 {put(out, &pos, ed[j])}
	}
	return string(out[:pos])
}

buf_f64 :: proc(b: ^Buf, f: f64) {
	tmp: [64]byte
	buf_str(b, format_f64_into(tmp[:], f))
}

// ---------------------------------------------------------------------------------------
// Compact printing (serde_json Value Display)
// ---------------------------------------------------------------------------------------

hex_lower :: proc "contextless" (digit: u8) -> u8 {
	return '0' + digit if digit < 10 else 'a' + (digit - 10)
}

// serde_json format_escaped_str. Invalid UTF-8 cannot be written: the buffer fails with Bad_Utf8.
print_string :: proc(b: ^Buf, s: string) {
	if !utf8.valid_string(s) {
		b.fail = .Bad_Utf8
		return
	}
	buf_put(b, '"')
	for i in 0 ..< len(s) {
		c := s[i]
		switch c {
		case '"':
			buf_str(b, "\\\"")
		case '\\':
			buf_str(b, "\\\\")
		case 0x08:
			buf_str(b, "\\b")
		case 0x0C:
			buf_str(b, "\\f")
		case '\n':
			buf_str(b, "\\n")
		case '\r':
			buf_str(b, "\\r")
		case '\t':
			buf_str(b, "\\t")
		case:
			if c < 0x20 {
				buf_str(b, "\\u00")
				buf_put(b, hex_lower(c >> 4))
				buf_put(b, hex_lower(c & 15))
			} else {
				buf_put(b, c)
			}
		}
	}
	buf_put(b, '"')
}

print_value :: proc(b: ^Buf, v: Value) {
	switch v.kind {
	case .Null:
		buf_str(b, "null")
	case .Bool:
		buf_str(b, v.bits != 0 ? "true" : "false")
	case .UInt:
		buf_u64(b, v.bits)
	case .NegInt:
		buf_i64(b, i64(v.bits))
	case .Float:
		buf_f64(b, transmute(f64)v.bits)
	case .String:
		print_string(b, v.s)
	case .Array:
		buf_put(b, '[')
		for i in 0 ..< len(v.items) {
			if i > 0 {buf_put(b, ',')}
			print_value(b, v.items[i])
		}
		buf_put(b, ']')
	case .Object:
		buf_put(b, '{')
		for i in 0 ..< len(v.members) {
			if i > 0 {buf_put(b, ',')}
			print_string(b, v.members[i].key)
			buf_put(b, ':')
			print_value(b, v.members[i].val)
		}
		buf_put(b, '}')
	}
}

// ---------------------------------------------------------------------------------------
// Object member order: stable merge sort and last-wins deduplication
// ---------------------------------------------------------------------------------------

members_sorted_unique :: proc(ms: []Member) -> bool {
	for i in 1 ..< len(ms) {
		if !(ms[i - 1].key < ms[i].key) {return false}
	}
	return true
}

// Sorts by key bytes (stable) and keeps the LAST occurrence of every key. Works in place on
// `ms` and returns the shortened slice; the temporary buffer comes from `a`.
members_canonical :: proc(a: mem.Allocator, ms: []Member) -> ([]Member, bool) {
	if len(ms) < 2 || members_sorted_unique(ms) {return ms, true}
	tmp, err := make([]Member, len(ms), a)
	if err != nil {return nil, false}
	merge_sort_members(ms, tmp)
	w := 0
	for i in 0 ..< len(ms) {
		if i + 1 < len(ms) && ms[i].key == ms[i + 1].key {continue}
		ms[w] = ms[i]
		w += 1
	}
	return ms[:w], true
}

merge_sort_members :: proc(ms, tmp: []Member) {
	n := len(ms)
	if n < 2 {return}
	// bottom-up, stable: ties take from the left run first
	width := 1
	src := ms
	dst := tmp
	for width < n {
		i := 0
		for i < n {
			mid := min(i + width, n)
			hi := min(i + 2 * width, n)
			l := i
			r := mid
			o := i
			for l < mid && r < hi {
				if src[r].key < src[l].key {
					dst[o] = src[r]
					r += 1
				} else {
					dst[o] = src[l]
					l += 1
				}
				o += 1
			}
			for l < mid {
				dst[o] = src[l]
				l += 1
				o += 1
			}
			for r < hi {
				dst[o] = src[r]
				r += 1
				o += 1
			}
			i = hi
		}
		src, dst = dst, src
		width *= 2
	}
	if raw_data(src) != raw_data(ms) {copy(ms, src)}
}

// Index of `key` in a sorted member slice, or -1.
find_member :: proc(ms: []Member, key: string) -> int {
	lo := 0
	hi := len(ms)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if ms[mid].key < key {
			lo = mid + 1
		} else if key < ms[mid].key {
			hi = mid
		} else {
			return mid
		}
	}
	return -1
}

// Stable merge sort of indices with a caller-supplied order.
Index_Less :: proc(data: rawptr, a, b: int) -> bool

sort_indices :: proc(idx, tmp: []int, data: rawptr, less: Index_Less) {
	n := len(idx)
	if n < 2 {return}
	width := 1
	src := idx
	dst := tmp
	for width < n {
		i := 0
		for i < n {
			mid := min(i + width, n)
			hi := min(i + 2 * width, n)
			l := i
			r := mid
			o := i
			for l < mid && r < hi {
				if less(data, src[r], src[l]) {
					dst[o] = src[r]
					r += 1
				} else {
					dst[o] = src[l]
					l += 1
				}
				o += 1
			}
			for l < mid {
				dst[o] = src[l]
				l += 1
				o += 1
			}
			for r < hi {
				dst[o] = src[r]
				r += 1
				o += 1
			}
			i = hi
		}
		src, dst = dst, src
		width *= 2
	}
	if raw_data(src) != raw_data(idx) {copy(idx, src)}
}

POW10 := [309]f64 {
	1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9,
	1e10, 1e11, 1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19,
	1e20, 1e21, 1e22, 1e23, 1e24, 1e25, 1e26, 1e27, 1e28, 1e29,
	1e30, 1e31, 1e32, 1e33, 1e34, 1e35, 1e36, 1e37, 1e38, 1e39,
	1e40, 1e41, 1e42, 1e43, 1e44, 1e45, 1e46, 1e47, 1e48, 1e49,
	1e50, 1e51, 1e52, 1e53, 1e54, 1e55, 1e56, 1e57, 1e58, 1e59,
	1e60, 1e61, 1e62, 1e63, 1e64, 1e65, 1e66, 1e67, 1e68, 1e69,
	1e70, 1e71, 1e72, 1e73, 1e74, 1e75, 1e76, 1e77, 1e78, 1e79,
	1e80, 1e81, 1e82, 1e83, 1e84, 1e85, 1e86, 1e87, 1e88, 1e89,
	1e90, 1e91, 1e92, 1e93, 1e94, 1e95, 1e96, 1e97, 1e98, 1e99,
	1e100, 1e101, 1e102, 1e103, 1e104, 1e105, 1e106, 1e107, 1e108, 1e109,
	1e110, 1e111, 1e112, 1e113, 1e114, 1e115, 1e116, 1e117, 1e118, 1e119,
	1e120, 1e121, 1e122, 1e123, 1e124, 1e125, 1e126, 1e127, 1e128, 1e129,
	1e130, 1e131, 1e132, 1e133, 1e134, 1e135, 1e136, 1e137, 1e138, 1e139,
	1e140, 1e141, 1e142, 1e143, 1e144, 1e145, 1e146, 1e147, 1e148, 1e149,
	1e150, 1e151, 1e152, 1e153, 1e154, 1e155, 1e156, 1e157, 1e158, 1e159,
	1e160, 1e161, 1e162, 1e163, 1e164, 1e165, 1e166, 1e167, 1e168, 1e169,
	1e170, 1e171, 1e172, 1e173, 1e174, 1e175, 1e176, 1e177, 1e178, 1e179,
	1e180, 1e181, 1e182, 1e183, 1e184, 1e185, 1e186, 1e187, 1e188, 1e189,
	1e190, 1e191, 1e192, 1e193, 1e194, 1e195, 1e196, 1e197, 1e198, 1e199,
	1e200, 1e201, 1e202, 1e203, 1e204, 1e205, 1e206, 1e207, 1e208, 1e209,
	1e210, 1e211, 1e212, 1e213, 1e214, 1e215, 1e216, 1e217, 1e218, 1e219,
	1e220, 1e221, 1e222, 1e223, 1e224, 1e225, 1e226, 1e227, 1e228, 1e229,
	1e230, 1e231, 1e232, 1e233, 1e234, 1e235, 1e236, 1e237, 1e238, 1e239,
	1e240, 1e241, 1e242, 1e243, 1e244, 1e245, 1e246, 1e247, 1e248, 1e249,
	1e250, 1e251, 1e252, 1e253, 1e254, 1e255, 1e256, 1e257, 1e258, 1e259,
	1e260, 1e261, 1e262, 1e263, 1e264, 1e265, 1e266, 1e267, 1e268, 1e269,
	1e270, 1e271, 1e272, 1e273, 1e274, 1e275, 1e276, 1e277, 1e278, 1e279,
	1e280, 1e281, 1e282, 1e283, 1e284, 1e285, 1e286, 1e287, 1e288, 1e289,
	1e290, 1e291, 1e292, 1e293, 1e294, 1e295, 1e296, 1e297, 1e298, 1e299,
	1e300, 1e301, 1e302, 1e303, 1e304, 1e305, 1e306, 1e307, 1e308,
}
