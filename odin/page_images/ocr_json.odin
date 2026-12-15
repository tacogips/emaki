package page_images

// ocr_json.odin: bounded RFC 8259 reader and deterministic writer for OCR sidecar v1.
//
// The reader validates the whole input as UTF-8 first, then walks it once with explicit
// presence bits. Resource limits (input, nesting, blocks, words, aggregate decoded string
// bytes) report page.Resource_Error.Overflow; allocator refusals report .Out_Of_Memory.
// Everything else is a domain Status. Nothing borrows the input after the call returns.

import "base:runtime"
import "core:slice"
import "core:strconv"
import "core:unicode/utf8"
import "../page"

@(private = "file")
Parser :: struct {
	s:         string,
	pos:       int,
	depth:     int,
	budget:    u64,
	allocator: runtime.Allocator,
	err:       Error,
	key:       [dynamic]u8, // decoded object key, valid until the next key
	tmp:       [dynamic]u8, // decoded string value scratch
	blocks:    [dynamic]Ocr_Block,
	words:     [dynamic]Ocr_Word, // completed words of the current block
	total:     int, // words accepted so far across blocks
	language:  Maybe(string),
}

@(private = "file")
pfail :: proc(p: ^Parser, s: Status) -> bool {
	p.err = error_status(s)
	return false
}

@(private = "file")
pres :: proc(p: ^Parser, r: page.Resource_Error) -> bool {
	p.err = error_res(r)
	return false
}

@(private = "file")
skip_ws :: proc(p: ^Parser) {
	for p.pos < len(p.s) {
		c := p.s[p.pos]
		if c == ' ' || c == '\t' || c == '\n' || c == '\r' {
			p.pos += 1
		} else {
			return
		}
	}
}

@(private = "file")
enter :: proc(p: ^Parser) -> bool {
	p.depth += 1
	if p.depth > MAX_DEPTH {
		return pres(p, .Overflow)
	}
	return true
}

@(private = "file")
expect :: proc(p: ^Parser, c: u8) -> bool {
	skip_ws(p)
	if p.pos < len(p.s) && p.s[p.pos] == c {
		p.pos += 1
		return true
	}
	return pfail(p, .Schema)
}

@(private = "file")
push :: proc(p: ^Parser, out: ^[dynamic]u8, b: u8) -> bool {
	if p.budget == 0 {
		return pres(p, .Overflow)
	}
	p.budget -= 1
	if _, e := append(out, b); e != .None {
		return pres(p, page.resource_from_alloc(e))
	}
	return true
}

@(private = "file")
hex4 :: proc(p: ^Parser) -> (cp: u32, ok: bool) {
	if p.pos + 4 > len(p.s) {
		return 0, pfail(p, .Schema)
	}
	for _ in 0 ..< 4 {
		c := p.s[p.pos]
		p.pos += 1
		d: u32
		switch {
		case c >= '0' && c <= '9':
			d = u32(c - '0')
		case c >= 'a' && c <= 'f':
			d = u32(c - 'a') + 10
		case c >= 'A' && c <= 'F':
			d = u32(c - 'A') + 10
		case:
			return 0, pfail(p, .Schema)
		}
		cp = cp * 16 + d
	}
	return cp, true
}

// Decode a JSON string (at the opening quote) into out. Bytes are already valid UTF-8.
@(private = "file")
read_string :: proc(p: ^Parser, out: ^[dynamic]u8) -> bool {
	if p.pos >= len(p.s) || p.s[p.pos] != '"' {
		return pfail(p, .Schema)
	}
	p.pos += 1
	for {
		if p.pos >= len(p.s) {
			return pfail(p, .Schema)
		}
		c := p.s[p.pos]
		p.pos += 1
		if c == '"' {
			return true
		}
		if c < 0x20 {
			return pfail(p, .Schema)
		}
		if c != '\\' {
			if !push(p, out, c) {
				return false
			}
			continue
		}
		if p.pos >= len(p.s) {
			return pfail(p, .Schema)
		}
		e := p.s[p.pos]
		p.pos += 1
		b: u8
		switch e {
		case '"', '\\', '/':
			b = e
		case 'b':
			b = 8
		case 'f':
			b = 12
		case 'n':
			b = 10
		case 'r':
			b = 13
		case 't':
			b = 9
		case 'u':
			cp, ok := hex4(p)
			if !ok {
				return false
			}
			if cp >= 0xDC00 && cp <= 0xDFFF {
				return pfail(p, .Schema)
			}
			if cp >= 0xD800 && cp <= 0xDBFF {
				if p.pos + 2 > len(p.s) || p.s[p.pos] != '\\' || p.s[p.pos + 1] != 'u' {
					return pfail(p, .Schema)
				}
				p.pos += 2
				lo, lok := hex4(p)
				if !lok {
					return false
				}
				if lo < 0xDC00 || lo > 0xDFFF {
					return pfail(p, .Schema)
				}
				cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00)
			}
			enc, n := utf8.encode_rune(rune(cp))
			for i in 0 ..< n {
				if !push(p, out, enc[i]) {
					return false
				}
			}
			continue
		case:
			return pfail(p, .Schema)
		}
		if !push(p, out, b) {
			return false
		}
	}
}

// Decode a string value and return an owned copy.
@(private = "file")
read_owned :: proc(p: ^Parser) -> (s: string, ok: bool) {
	skip_ws(p)
	clear(&p.tmp)
	if !read_string(p, &p.tmp) {
		return "", false
	}
	out, res := clone_text(string(p.tmp[:]), p.allocator)
	if res != .None {
		return "", pres(p, res)
	}
	return out, true
}

@(private = "file")
is_digit :: proc(c: u8) -> bool {
	return c >= '0' && c <= '9'
}

// Validate the complete JSON number grammar and return the token.
@(private = "file")
scan_number :: proc(p: ^Parser) -> (tok: string, ok: bool) {
	skip_ws(p)
	s := p.s
	n := len(s)
	start := p.pos
	i := start
	if i < n && s[i] == '-' {
		i += 1
	}
	if i >= n {
		return "", pfail(p, .Schema)
	}
	if s[i] == '0' {
		i += 1
		if i < n && is_digit(s[i]) {
			return "", pfail(p, .Schema)
		}
	} else if s[i] >= '1' && s[i] <= '9' {
		i += 1
		for i < n && is_digit(s[i]) {
			i += 1
		}
	} else {
		return "", pfail(p, .Schema)
	}
	if i < n && s[i] == '.' {
		i += 1
		if i >= n || !is_digit(s[i]) {
			return "", pfail(p, .Schema)
		}
		for i < n && is_digit(s[i]) {
			i += 1
		}
	}
	if i < n && (s[i] == 'e' || s[i] == 'E') {
		i += 1
		if i < n && (s[i] == '+' || s[i] == '-') {
			i += 1
		}
		if i >= n || !is_digit(s[i]) {
			return "", pfail(p, .Schema)
		}
		for i < n && is_digit(s[i]) {
			i += 1
		}
	}
	p.pos = i
	return s[start:i], true
}

// Unsigned decimal integer token that fits u32.
@(private = "file")
parse_u32 :: proc(p: ^Parser) -> (v: u32, ok: bool) {
	tok, tok_ok := scan_number(p)
	if !tok_ok {
		return 0, false
	}
	acc := u64(0)
	for i in 0 ..< len(tok) {
		if !is_digit(tok[i]) {
			return 0, pfail(p, .Schema)
		}
		acc = acc * 10 + u64(tok[i] - '0')
		if acc > u64(max(u32)) {
			return 0, pfail(p, .Schema)
		}
	}
	return u32(acc), true
}

@(private = "file")
parse_f64 :: proc(p: ^Parser, bad: Status) -> (v: f64, ok: bool) {
	tok, tok_ok := scan_number(p)
	if !tok_ok {
		return 0, false
	}
	parsed, parsed_ok := strconv.parse_f64(tok)
	if !parsed_ok || !page.finite_f64(parsed) {
		return 0, pfail(p, bad)
	}
	return parsed, true
}

@(private = "file")
literal :: proc(p: ^Parser, word: string) -> bool {
	skip_ws(p)
	if p.pos + len(word) <= len(p.s) && p.s[p.pos:p.pos + len(word)] == word {
		p.pos += len(word)
		return true
	}
	return pfail(p, .Schema)
}

@(private = "file")
peek_is :: proc(p: ^Parser, c: u8) -> bool {
	skip_ws(p)
	return p.pos < len(p.s) && p.s[p.pos] == c
}

@(private = "file")
obj_begin :: proc(p: ^Parser) -> bool {
	if !expect(p, '{') {
		return false
	}
	return enter(p)
}

// Advance to the next member. more is false after the closing brace. The decoded key is in
// p.key until the next call.
@(private = "file")
obj_next :: proc(p: ^Parser, first: ^bool) -> (more: bool, ok: bool) {
	skip_ws(p)
	if p.pos >= len(p.s) {
		return false, pfail(p, .Schema)
	}
	if p.s[p.pos] == '}' && first^ {
		p.pos += 1
		p.depth -= 1
		return false, true
	}
	if !first^ {
		if p.s[p.pos] == '}' {
			p.pos += 1
			p.depth -= 1
			return false, true
		}
		if p.s[p.pos] != ',' {
			return false, pfail(p, .Schema)
		}
		p.pos += 1
		skip_ws(p)
	}
	first^ = false
	clear(&p.key)
	if !read_string(p, &p.key) {
		return false, false
	}
	if !expect(p, ':') {
		return false, false
	}
	return true, true
}

@(private = "file")
arr_begin :: proc(p: ^Parser) -> bool {
	if !expect(p, '[') {
		return false
	}
	return enter(p)
}

@(private = "file")
arr_next :: proc(p: ^Parser, first: ^bool) -> (more: bool, ok: bool) {
	skip_ws(p)
	if p.pos >= len(p.s) {
		return false, pfail(p, .Schema)
	}
	if p.s[p.pos] == ']' && first^ {
		p.pos += 1
		p.depth -= 1
		return false, true
	}
	if !first^ {
		if p.s[p.pos] != ',' && p.s[p.pos] != ']' {
			return false, pfail(p, .Schema)
		}
		if p.s[p.pos] == ']' {
			p.pos += 1
			p.depth -= 1
			return false, true
		}
		p.pos += 1
		skip_ws(p)
		if p.pos >= len(p.s) || p.s[p.pos] == ']' {
			return false, pfail(p, .Schema)
		}
	}
	first^ = false
	return true, true
}

// Skip one well-formed value within the same budgets.
@(private = "file")
skip_value :: proc(p: ^Parser) -> bool {
	skip_ws(p)
	if p.pos >= len(p.s) {
		return pfail(p, .Schema)
	}
	switch p.s[p.pos] {
	case '"':
		clear(&p.tmp)
		return read_string(p, &p.tmp)
	case '{':
		if !obj_begin(p) {
			return false
		}
		first := true
		for {
			more, ok := obj_next(p, &first)
			if !ok {
				return false
			}
			if !more {
				return true
			}
			if !skip_value(p) {
				return false
			}
		}
	case '[':
		if !arr_begin(p) {
			return false
		}
		first := true
		for {
			more, ok := arr_next(p, &first)
			if !ok {
				return false
			}
			if !more {
				return true
			}
			if !skip_value(p) {
				return false
			}
		}
	case 't':
		return literal(p, "true")
	case 'f':
		return literal(p, "false")
	case 'n':
		return literal(p, "null")
	}
	_, ok := scan_number(p)
	return ok
}

@(private = "file")
Top_Key :: enum u8 {
	Version,
	Page_Width,
	Page_Height,
	Language,
	Blocks,
	Unknown,
}

@(private = "file")
Block_Key :: enum u8 {
	Text,
	Words,
	Unknown,
}

@(private = "file")
Word_Key :: enum u8 {
	Text,
	Rect,
	Confidence,
	Unknown,
}

@(private = "file")
parse_rect :: proc(p: ^Parser) -> (r: page.Norm_Rect, ok: bool) {
	if !arr_begin(p) {
		return {}, false
	}
	vals: [4]f64
	first := true
	for i in 0 ..< 4 {
		more, aok := arr_next(p, &first)
		if !aok {
			return {}, false
		}
		if !more {
			return {}, pfail(p, .Schema)
		}
		v, vok := parse_f64(p, .Geometry)
		if !vok {
			return {}, false
		}
		vals[i] = v
	}
	more, aok := arr_next(p, &first)
	if !aok {
		return {}, false
	}
	if more {
		return {}, pfail(p, .Schema)
	}
	rect, cerr := page.norm_rect_from_unit(vals[0], vals[1], vals[2], vals[3])
	if cerr != .None {
		return {}, pfail(p, .Geometry)
	}
	return rect, true
}

@(private = "file")
parse_word :: proc(p: ^Parser) -> bool {
	if !obj_begin(p) {
		return false
	}
	w: Ocr_Word
	seen: bit_set[Word_Key]
	good := false
	defer if !good {
		delete(w.text, p.allocator)
	}
	first := true
	for {
		more, ok := obj_next(p, &first)
		if !ok {
			return false
		}
		if !more {
			break
		}
		key := Word_Key.Unknown
		switch string(p.key[:]) {
		case "text":
			key = .Text
		case "rect":
			key = .Rect
		case "confidence":
			key = .Confidence
		}
		if key != .Unknown && key in seen {
			return pfail(p, .Schema)
		}
		seen += {key}
		switch key {
		case .Text:
			s, sok := read_owned(p)
			if !sok {
				return false
			}
			w.text = s
		case .Rect:
			r, rok := parse_rect(p)
			if !rok {
				return false
			}
			w.rect = r
		case .Confidence:
			if peek_is(p, 'n') {
				if !literal(p, "null") {
					return false
				}
			} else {
				v, vok := parse_f64(p, .Confidence)
				if !vok {
					return false
				}
				if v < 0 || v > 1 {
					return pfail(p, .Confidence)
				}
				w.confidence = f32(v)
			}
		case .Unknown:
			if !skip_value(p) {
				return false
			}
		}
	}
	if .Text not_in seen || .Rect not_in seen {
		return pfail(p, .Schema)
	}
	if p.total >= MAX_WORDS {
		return pres(p, .Overflow)
	}
	if _, e := append(&p.words, w); e != .None {
		return pres(p, page.resource_from_alloc(e))
	}
	p.total += 1
	good = true
	return true
}

@(private = "file")
free_words :: proc(a: runtime.Allocator, ws: []Ocr_Word) {
	for w in ws {
		delete(w.text, a)
	}
	delete(ws, a)
}

@(private = "file")
parse_block :: proc(p: ^Parser) -> bool {
	if !obj_begin(p) {
		return false
	}
	text: string
	words: []Ocr_Word
	seen: bit_set[Block_Key]
	good := false
	defer if !good {
		delete(text, p.allocator)
		free_words(p.allocator, words)
	}
	first := true
	for {
		more, ok := obj_next(p, &first)
		if !ok {
			return false
		}
		if !more {
			break
		}
		key := Block_Key.Unknown
		switch string(p.key[:]) {
		case "text":
			key = .Text
		case "words":
			key = .Words
		}
		if key != .Unknown && key in seen {
			return pfail(p, .Schema)
		}
		seen += {key}
		switch key {
		case .Text:
			s, sok := read_owned(p)
			if !sok {
				return false
			}
			text = s
		case .Words:
			if !arr_begin(p) {
				return false
			}
			wfirst := true
			for {
				wmore, wok := arr_next(p, &wfirst)
				if !wok {
					return false
				}
				if !wmore {
					break
				}
				if !parse_word(p) {
					return false
				}
			}
			// The words just parsed belong to this block.
			ws, e := slice.clone(p.words[:], p.allocator)
			if e != .None {
				return pres(p, page.resource_from_alloc(e))
			}
			clear(&p.words)
			words = ws
		case .Unknown:
			if !skip_value(p) {
				return false
			}
		}
	}
	if .Text not_in seen || .Words not_in seen {
		return pfail(p, .Schema)
	}
	if len(p.blocks) >= MAX_BLOCKS {
		return pres(p, .Overflow)
	}
	if _, e := append(&p.blocks, Ocr_Block{text = text, words = words}); e != .None {
		return pres(p, page.resource_from_alloc(e))
	}
	good = true
	return true
}

@(private = "file")
parse_root :: proc(p: ^Parser, width, height: ^u32) -> bool {
	if !obj_begin(p) {
		return false
	}
	seen: bit_set[Top_Key]
	first := true
	for {
		more, ok := obj_next(p, &first)
		if !ok {
			return false
		}
		if !more {
			break
		}
		key := Top_Key.Unknown
		switch string(p.key[:]) {
		case "version":
			key = .Version
		case "page_width":
			key = .Page_Width
		case "page_height":
			key = .Page_Height
		case "language":
			key = .Language
		case "blocks":
			key = .Blocks
		}
		if key != .Unknown && key in seen {
			return pfail(p, .Schema)
		}
		seen += {key}
		switch key {
		case .Version:
			v, vok := parse_u32(p)
			if !vok {
				return false
			}
			if v != 1 {
				return pfail(p, .Version)
			}
		case .Page_Width:
			v, vok := parse_u32(p)
			if !vok {
				return false
			}
			if v == 0 {
				return pfail(p, .Schema)
			}
			width^ = v
		case .Page_Height:
			v, vok := parse_u32(p)
			if !vok {
				return false
			}
			if v == 0 {
				return pfail(p, .Schema)
			}
			height^ = v
		case .Language:
			if peek_is(p, 'n') {
				if !literal(p, "null") {
					return false
				}
			} else {
				s, sok := read_owned(p)
				if !sok {
					return false
				}
				p.language = s
			}
		case .Blocks:
			if !arr_begin(p) {
				return false
			}
			bfirst := true
			for {
				bmore, bok := arr_next(p, &bfirst)
				if !bok {
					return false
				}
				if !bmore {
					break
				}
				if !parse_block(p) {
					return false
				}
			}
		case .Unknown:
			if !skip_value(p) {
				return false
			}
		}
	}
	required := bit_set[Top_Key]{.Version, .Page_Width, .Page_Height, .Blocks}
	if required - seen != {} {
		return pfail(p, .Schema)
	}
	skip_ws(p)
	if p.pos != len(p.s) {
		return pfail(p, .Schema)
	}
	return true
}

@(private = "file")
parser_cleanup :: proc(p: ^Parser, keep_blocks: bool) {
	a := p.allocator
	if !keep_blocks {
		if lang, ok := p.language.?; ok {
			delete(lang, a)
		}
		for b in p.blocks {
			delete(b.text, a)
			for w in b.words {
				delete(w.text, a)
			}
			delete(b.words, a)
		}
		for w in p.words {
			delete(w.text, a)
		}
	}
	delete(p.blocks)
	delete(p.words)
	delete(p.key)
	delete(p.tmp)
}

// Parse an OCR sidecar. On success the document owns all of its storage (ocr_destroy).
parse_ocr_sidecar :: proc(input: string, allocator := context.allocator) -> (doc: Ocr_Doc, err: Error) {
	if len(input) > MAX_JSON_BYTES {
		return {}, error_res(.Overflow)
	}
	if !utf8.valid_string(input) {
		return {}, error_status(.Invalid_UTF8)
	}
	p := Parser {
		s         = input,
		budget    = MAX_STRING_BYTES,
		allocator = allocator,
		err       = error_status(.Schema),
	}
	p.key = make([dynamic]u8, 0, 0, allocator)
	p.tmp = make([dynamic]u8, 0, 0, allocator)
	p.blocks = make([dynamic]Ocr_Block, 0, 0, allocator)
	p.words = make([dynamic]Ocr_Word, 0, 0, allocator)
	width, height: u32
	if !parse_root(&p, &width, &height) {
		e := p.err
		parser_cleanup(&p, false)
		return {}, e
	}
	blocks, ce := slice.clone(p.blocks[:], allocator)
	if ce != .None {
		parser_cleanup(&p, false)
		return {}, error_res(page.resource_from_alloc(ce))
	}
	doc = Ocr_Doc {
		view = Ocr_View{page_width = width, page_height = height, language = p.language, blocks = blocks},
		allocator = allocator,
	}
	parser_cleanup(&p, true)
	if e := ocr_validate(doc.view); !error_is_ok(e) {
		ocr_destroy(&doc)
		return {}, e
	}
	return doc, error_ok()
}

// ---------------------------------------------------------------------------
// Serialization

Json_Buffer :: struct {
	data:      []u8,
	allocator: runtime.Allocator,
}

json_destroy :: proc(b: ^Json_Buffer) {
	if b.allocator.procedure != nil {
		delete(b.data, b.allocator)
	}
	b^ = {}
}

@(private = "file")
Sink :: struct {
	buf:   []u8,
	n:     u64,
	write: bool,
}

@(private = "file")
put :: proc(s: ^Sink, str: string) {
	if s.write {
		copy(s.buf[int(s.n):], str)
	}
	s.n += u64(len(str))
}

@(private = "file")
putb :: proc(s: ^Sink, b: u8) {
	if s.write {
		s.buf[int(s.n)] = b
	}
	s.n += 1
}

@(private = "file")
put_u32 :: proc(s: ^Sink, v: u32) {
	digits: [10]u8
	n := 0
	x := v
	for {
		digits[n] = u8('0' + x % 10)
		n += 1
		x /= 10
		if x == 0 {
			break
		}
	}
	for i := n - 1; i >= 0; i -= 1 {
		putb(s, digits[i])
	}
}

@(private = "file")
put_escaped :: proc(s: ^Sink, str: string) {
	hex := "0123456789abcdef"
	putb(s, '"')
	for i in 0 ..< len(str) {
		c := str[i]
		switch c {
		case '"':
			put(s, `\"`)
		case '\\':
			put(s, `\\`)
		case '\b':
			put(s, `\b`)
		case '\f':
			put(s, `\f`)
		case '\n':
			put(s, `\n`)
		case '\r':
			put(s, `\r`)
		case '\t':
			put(s, `\t`)
		case:
			if c < 0x20 {
				put(s, `\u00`)
				putb(s, hex[c >> 4])
				putb(s, hex[c & 15])
			} else {
				putb(s, c)
			}
		}
	}
	putb(s, '"')
}

// Shortest round-trippable text of a finite f32 in [0, 1]. Either zero is "0".
@(private)
format_confidence :: proc(v: f32, buf: ^[48]u8) -> string {
	if v == 0 {
		buf[0] = '0'
		return string(buf[:1])
	}
	text := strconv.write_float(buf[:], f64(v), 'g', -1, 32, {})
	if len(text) > 0 && (text[0] == '+' || text[0] == ' ') {
		text = text[1:]
	}
	return text
}

@(private = "file")
emit_doc :: proc(s: ^Sink, v: Ocr_View) {
	put(s, `{"version":1,"page_width":`)
	put_u32(s, v.page_width)
	put(s, `,"page_height":`)
	put_u32(s, v.page_height)
	put(s, `,"language":`)
	if lang, ok := v.language.?; ok {
		put_escaped(s, lang)
	} else {
		put(s, "null")
	}
	put(s, `,"blocks":[`)
	for b, bi in v.blocks {
		if bi > 0 {
			putb(s, ',')
		}
		put(s, `{"text":`)
		put_escaped(s, b.text)
		put(s, `,"words":[`)
		for w, wi in b.words {
			if wi > 0 {
				putb(s, ',')
			}
			put(s, `{"text":`)
			put_escaped(s, w.text)
			put(s, `,"rect":[`)
			nb: [6]u8
			put(s, page.norm_format(w.rect.x0, &nb))
			putb(s, ',')
			put(s, page.norm_format(w.rect.y0, &nb))
			putb(s, ',')
			put(s, page.norm_format(w.rect.x1, &nb))
			putb(s, ',')
			put(s, page.norm_format(w.rect.y1, &nb))
			put(s, `],"confidence":`)
			if c, has := w.confidence.?; has {
				cb: [48]u8
				put(s, format_confidence(c, &cb))
			} else {
				put(s, "null")
			}
			putb(s, '}')
		}
		put(s, `]}`)
	}
	put(s, `]}`)
}

// Validate, count the output, then write exactly that many bytes.
serialize_ocr_sidecar :: proc(v: Ocr_View, allocator := context.allocator) -> (out: Json_Buffer, err: Error) {
	if e := ocr_validate(v); !error_is_ok(e) {
		return {}, e
	}
	counter := Sink{}
	emit_doc(&counter, v)
	if counter.n > MAX_JSON_BYTES {
		return {}, error_res(.Overflow)
	}
	buf, me := make([]u8, int(counter.n), allocator)
	if me != .None {
		return {}, error_res(page.resource_from_alloc(me))
	}
	w := Sink {
		buf   = buf,
		write = true,
	}
	emit_doc(&w, v)
	ensure(w.n == counter.n, "page_images: serializer passes disagree")
	return Json_Buffer{data = buf, allocator = allocator}, error_ok()
}
