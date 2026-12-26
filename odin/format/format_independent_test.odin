#+test
#+private
package emaki_format

// Independent verification of the formatter. Nothing here calls the production
// scanners. The reference model below is a rune-oriented, builder-based port of
// crates/emaki-core/src/format.rs (including a recursive-descent strict JSON
// validator that mirrors the Rust parser), so it shares neither structure nor
// helpers with the byte-oriented, two-pass production code. Generated inputs
// come from a fixed-seed xorshift generator so every failure is reproducible.
//
// Expectations marked "hand-derived" were computed from the Rust source, not
// from running anything.

import "core:mem"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import highlight "../highlight"

// ---------------------------------------------------------------------------
// Reference model

// Unicode PropList White_Space, as sorted inclusive ranges.
REF_WS_RANGES :: [?][2]rune {
	{0x09, 0x0D},
	{0x20, 0x20},
	{0x85, 0x85},
	{0xA0, 0xA0},
	{0x1680, 0x1680},
	{0x2000, 0x200A},
	{0x2028, 0x2029},
	{0x202F, 0x202F},
	{0x205F, 0x205F},
	{0x3000, 0x3000},
}

ref_is_ws :: proc(r: rune) -> bool {
	ranges := REF_WS_RANGES
	for rg in ranges {
		if r >= rg[0] && r <= rg[1] {
			return true
		}
	}
	return false
}

// Rust u8::is_ascii_whitespace: space, tab, LF, form feed, CR (not VT).
ref_is_ascii_ws :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == 0x0C || c == '\r'
}

// Rust str::trim for valid UTF-8.
ref_trim_unicode :: proc(s: string) -> string {
	first := -1
	last_end := 0
	for r, i in s {
		if !ref_is_ws(r) {
			if first < 0 {
				first = i
			}
			last_end = i + utf8.rune_size(r)
		}
	}
	if first < 0 {
		return ""
	}
	return s[first:last_end]
}

// Removes every Unicode White_Space rune.
ref_strip_ws :: proc(s: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for r in s {
		if !ref_is_ws(r) {
			strings.write_rune(&b, r)
		}
	}
	return strings.to_string(b)
}

// Rust str::lines.
ref_lines :: proc(text: string) -> []string {
	if len(text) == 0 {
		return nil
	}
	parts, _ := strings.split(text, "\n", context.temp_allocator)
	last := len(parts) - 1
	count := len(parts)
	if parts[last] == "" {
		count -= 1
	}
	rows := parts[:count]
	for &row, i in rows {
		if i < last && strings.has_suffix(row, "\r") {
			row = row[:len(row) - 1]
		}
	}
	return rows
}

ref_finish :: proc(b: ^strings.Builder, text: string) -> string {
	if strings.has_suffix(text, "\n") && !strings.has_suffix(strings.to_string(b^), "\n") {
		strings.write_byte(b, '\n')
	}
	return strings.to_string(b^)
}

ref_plain :: proc(text: string) -> string {
	parts, _ := strings.split(text, "\n", context.temp_allocator)
	for &part in parts {
		part = strings.trim_right(part, " \t")
	}
	joined := strings.join(parts, "\n", context.temp_allocator)
	if strings.has_suffix(text, "\n") && !strings.has_suffix(joined, "\n") {
		return strings.concatenate({joined, "\n"}, context.temp_allocator)
	}
	return joined
}

ref_markdown :: proc(text: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	blank_run := 0
	for line, idx in ref_lines(text) {
		trimmed := strings.trim_right(line, " \t")
		if len(trimmed) == 0 {
			blank_run += 1
			if blank_run > 1 {
				continue
			}
		} else {
			blank_run = 0
		}
		if idx > 0 {
			strings.write_byte(&b, '\n')
		}
		strings.write_string(&b, trimmed)
	}
	return ref_finish(&b, text)
}

ref_code :: proc(text: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	level := 0
	for raw, idx in ref_lines(text) {
		row := ref_trim_unicode(raw)
		if len(row) == 0 {
			if idx > 0 {
				strings.write_byte(&b, '\n')
			}
			continue
		}
		lead := 0
		for lead < len(row) && (row[lead] == '}' || row[lead] == ']' || row[lead] == ')') {
			lead += 1
		}
		if idx > 0 {
			strings.write_byte(&b, '\n')
		}
		for _ in 0 ..< max(0, level - lead) * 4 {
			strings.write_byte(&b, ' ')
		}
		strings.write_string(&b, row)

		opens := 0
		closes := 0
		quote: u8
		skip := false
		scan: for i in 0 ..< len(row) {
			c := row[i]
			if quote != 0 {
				switch {
				case skip:
					skip = false
				case c == '\\':
					skip = true
				case c == quote:
					quote = 0
				}
				continue
			}
			switch c {
			case '/':
				if i + 1 < len(row) && row[i + 1] == '/' {
					break scan
				}
			case '"', '\'':
				quote = c
			case '{', '[', '(':
				opens += 1
			case '}', ']', ')':
				closes += 1
			}
		}
		level = max(0, level + opens - closes)
	}
	return ref_finish(&b, text)
}

ref_json_format :: proc(text: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	i := 0
	indent := 0
	in_string := false
	for i < len(text) {
		c := text[i]
		if in_string {
			r, w := utf8.decode_rune_in_string(text[i:])
			strings.write_rune(&b, r)
			i += w
			if c == '\\' && i < len(text) {
				esc, ew := utf8.decode_rune_in_string(text[i:])
				strings.write_rune(&b, esc)
				i += ew
			} else if c == '"' {
				in_string = false
			}
			continue
		}
		if ref_is_ascii_ws(c) {
			i += 1
			continue
		}
		switch c {
		case '"':
			in_string = true
			strings.write_byte(&b, '"')
			i += 1
		case '{', '[':
			strings.write_byte(&b, c)
			i += 1
			j := i
			for j < len(text) && ref_is_ascii_ws(text[j]) {
				j += 1
			}
			closing := u8('}') if c == '{' else u8(']')
			if j < len(text) && text[j] == closing {
				strings.write_byte(&b, closing)
				i = j + 1
			} else {
				indent += 1
				strings.write_byte(&b, '\n')
				ref_indent(&b, indent * 2)
			}
		case '}', ']':
			indent = max(0, indent - 1)
			strings.write_byte(&b, '\n')
			ref_indent(&b, indent * 2)
			strings.write_byte(&b, c)
			i += 1
		case ',':
			strings.write_byte(&b, ',')
			strings.write_byte(&b, '\n')
			ref_indent(&b, indent * 2)
			i += 1
		case ':':
			strings.write_string(&b, ": ")
			i += 1
		case:
			r, w := utf8.decode_rune_in_string(text[i:])
			strings.write_rune(&b, r)
			i += w
		}
	}
	if in_string || indent != 0 {
		return ref_plain(text)
	}
	if len(b.buf) > 0 && !strings.has_suffix(strings.to_string(b), "\n") {
		strings.write_byte(&b, '\n')
	}
	return strings.to_string(b)
}

ref_indent :: proc(b: ^strings.Builder, spaces: int) {
	for _ in 0 ..< spaces {
		strings.write_byte(b, ' ')
	}
}

// Whitespace outside strings removed (JSON whitespace plus form feed).
ref_compact_json :: proc(text: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	in_string := false
	escaped := false
	for c in transmute([]u8)text {
		if in_string {
			strings.write_byte(&b, c)
			if escaped {
				escaped = false
			} else if c == '\\' {
				escaped = true
			} else if c == '"' {
				in_string = false
			}
			continue
		}
		if ref_is_ascii_ws(c) {
			continue
		}
		if c == '"' {
			in_string = true
		}
		strings.write_byte(&b, c)
	}
	return strings.to_string(b)
}

// Offset of the first malformed sequence found by the standard decoder.
ref_first_invalid :: proc(s: string) -> (offset: int, ok: bool) {
	i := 0
	for i < len(s) {
		r, w := utf8.decode_rune_in_string(s[i:])
		if r == utf8.RUNE_ERROR && w <= 1 {
			return i, false
		}
		i += w
	}
	return 0, true
}

// Recursive-descent strict validator mirroring the Rust `JsonValidator`. Only
// used on small generated inputs, so recursion depth is bounded by the generator.
Ref_Json :: struct {
	b:   string,
	pos: int,
}

ref_validate :: proc(text: string) -> (offset: int, ok: bool) {
	p := Ref_Json {
		b = text,
	}
	if !rj_value(&p) {
		return p.pos, false
	}
	rj_ws(&p)
	if p.pos != len(text) {
		return p.pos, false
	}
	return 0, true
}

rj_peek :: proc(p: ^Ref_Json) -> (c: u8, ok: bool) {
	if p.pos < len(p.b) {
		return p.b[p.pos], true
	}
	return 0, false
}

rj_take :: proc(p: ^Ref_Json, c: u8) -> bool {
	if got, ok := rj_peek(p); ok && got == c {
		p.pos += 1
		return true
	}
	return false
}

rj_ws :: proc(p: ^Ref_Json) {
	for {
		c, ok := rj_peek(p)
		if !ok || !(c == ' ' || c == '\t' || c == '\n' || c == '\r') {
			return
		}
		p.pos += 1
	}
}

rj_is_digit :: proc(c: u8) -> bool {
	return c >= '0' && c <= '9'
}

rj_digits :: proc(p: ^Ref_Json) {
	for {
		c, ok := rj_peek(p)
		if !ok || !rj_is_digit(c) {
			return
		}
		p.pos += 1
	}
}

rj_literal :: proc(p: ^Ref_Json, word: string) -> bool {
	for k in 0 ..< len(word) {
		if !rj_take(p, word[k]) {
			return false
		}
	}
	return true
}

rj_value :: proc(p: ^Ref_Json) -> bool {
	rj_ws(p)
	c, ok := rj_peek(p)
	if !ok {
		return false
	}
	switch c {
	case '"':
		return rj_string(p)
	case '[':
		return rj_sequence(p, ']', false)
	case '{':
		return rj_sequence(p, '}', true)
	case '-', '0' ..= '9':
		return rj_number(p)
	case 't':
		return rj_literal(p, "true")
	case 'f':
		return rj_literal(p, "false")
	case 'n':
		return rj_literal(p, "null")
	}
	return false
}

rj_string :: proc(p: ^Ref_Json) -> bool {
	if !rj_take(p, '"') {
		return false
	}
	for {
		c, has := rj_peek(p)
		if !has {
			return false
		}
		switch {
		case c == '"':
			p.pos += 1
			return true
		case c == '\\':
			p.pos += 1
			e, e_has := rj_peek(p)
			if !e_has {
				return false
			}
			switch e {
			case '"', '\\', '/', 'b', 'f', 'n', 'r', 't':
				p.pos += 1
			case 'u':
				p.pos += 1
				for _ in 0 ..< 4 {
					h, h_has := rj_peek(p)
					if !h_has || !strings.contains_rune("0123456789abcdefABCDEF", rune(h)) {
						return false
					}
					p.pos += 1
				}
			case:
				return false
			}
		case c < 0x20:
			return false
		case:
			p.pos += 1
		}
	}
}

rj_number :: proc(p: ^Ref_Json) -> bool {
	rj_take(p, '-')
	if rj_take(p, '0') {
		if c, has := rj_peek(p); has && rj_is_digit(c) {
			return false
		}
	} else {
		if c, has := rj_peek(p); !has || c < '1' || c > '9' {
			return false
		}
		rj_digits(p)
	}
	if rj_take(p, '.') {
		if c, has := rj_peek(p); !has || !rj_is_digit(c) {
			return false
		}
		rj_digits(p)
	}
	if c, has := rj_peek(p); has && (c == 'e' || c == 'E') {
		p.pos += 1
		if s, s_has := rj_peek(p); s_has && (s == '+' || s == '-') {
			p.pos += 1
		}
		if d, d_has := rj_peek(p); !d_has || !rj_is_digit(d) {
			return false
		}
		rj_digits(p)
	}
	return true
}

rj_sequence :: proc(p: ^Ref_Json, close: u8, object: bool) -> bool {
	p.pos += 1
	rj_ws(p)
	if rj_take(p, close) {
		return true
	}
	for {
		if object {
			rj_ws(p)
			if !rj_string(p) {
				return false
			}
			rj_ws(p)
			if !rj_take(p, ':') {
				return false
			}
		}
		if !rj_value(p) {
			return false
		}
		rj_ws(p)
		if rj_take(p, close) {
			return true
		}
		if !rj_take(p, ',') {
			return false
		}
	}
}

ref_format :: proc(lang: highlight.Language_Id, text: string) -> string {
	switch lang {
	case .PlainText:
		return ref_plain(text)
	case .Json:
		return ref_json_format(text)
	case .Rust, .TypeScript:
		return ref_code(text)
	case .Markdown:
		return ref_markdown(text)
	}
	return ref_plain(text)
}

// ---------------------------------------------------------------------------
// Deterministic generators

Rng :: struct {
	state: u64,
}

rng_next :: proc(r: ^Rng) -> u64 {
	x := r.state
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	r.state = x
	return x
}

rng_below :: proc(r: ^Rng, n: int) -> int {
	return int(rng_next(r) % u64(n))
}

gen_frags := [?]string {
	"",
	" ",
	"  ",
	"\t",
	"\u00a0",
	"\u3000",
	"\u2028",
	"x",
	"foo(",
	"bar)",
	"{",
	"}",
	"[",
	"]",
	"(",
	")",
	"} else {",
	"));",
	"\"{\"",
	"'}'",
	"\"\\\"}\"",
	"// {",
	"// }",
	"a // b {",
	"/",
	"\\",
	"é",
	"😀",
	"\x00",
	"\"",
	"'",
	"\r",
	"http://x",
	"{}",
	"[(",
	")]",
	"```",
	"# h",
	"- item  ",
	"text  ",
}

gen_seps := [?]string{"\n", "\n", "\n", "\r\n", "\n\n", "\r", "\n \n", "\n\t\n", "\n\n\n"}

gen_text :: proc(r: ^Rng) -> string {
	b := strings.builder_make(context.temp_allocator)
	rows := rng_below(r, 9)
	for i in 0 ..< rows {
		if i > 0 {
			strings.write_string(&b, gen_seps[rng_below(r, len(gen_seps))])
		}
		parts := 1 + rng_below(r, 3)
		for _ in 0 ..< parts {
			strings.write_string(&b, gen_frags[rng_below(r, len(gen_frags))])
		}
	}
	if rng_below(r, 2) == 0 {
		strings.write_string(&b, gen_seps[rng_below(r, len(gen_seps))])
	}
	return strings.to_string(b)
}

gen_scalars := [?]string {
	`0`,
	`-0`,
	`7`,
	`-12.5e+3`,
	`0.5E-2`,
	`1e5`,
	`true`,
	`false`,
	`null`,
	`""`,
	`"a"`,
	`"a  b"`,
	`"\\"`,
	`"\""`,
	`"\\\\"`,
	`"\u00e9\uD800"`,
	`"é😀"`,
	`"{[,:]}"`,
	`"\/\b\f\n\r\t"`,
	`"a\\\"b"`,
	`"//"`,
}

gen_keys := [?]string{`"a"`, `"b c"`, `"é"`, `"k\"q"`, `"{"`, `"\\"`, `""`}

gen_ws :: proc(b: ^strings.Builder, r: ^Rng, formfeed: bool) {
	pool := " \t\n\r"
	n := rng_below(r, 3)
	for _ in 0 ..< n {
		strings.write_byte(b, pool[rng_below(r, len(pool))])
	}
	if formfeed && rng_below(r, 4) == 0 {
		strings.write_byte(b, 0x0C)
	}
}

gen_json :: proc(b: ^strings.Builder, r: ^Rng, depth: int, formfeed: bool) {
	gen_ws(b, r, formfeed)
	kind := rng_below(r, 3) if depth < 4 else 0
	switch kind {
	case 1:
		strings.write_byte(b, '[')
		count := rng_below(r, 4)
		for i in 0 ..< count {
			if i > 0 {
				gen_ws(b, r, formfeed)
				strings.write_byte(b, ',')
			}
			gen_json(b, r, depth + 1, formfeed)
		}
		gen_ws(b, r, formfeed)
		strings.write_byte(b, ']')
	case 2:
		strings.write_byte(b, '{')
		count := rng_below(r, 4)
		for i in 0 ..< count {
			if i > 0 {
				gen_ws(b, r, formfeed)
				strings.write_byte(b, ',')
			}
			gen_ws(b, r, formfeed)
			strings.write_string(b, gen_keys[rng_below(r, len(gen_keys))])
			gen_ws(b, r, formfeed)
			strings.write_byte(b, ':')
			gen_json(b, r, depth + 1, formfeed)
		}
		gen_ws(b, r, formfeed)
		strings.write_byte(b, '}')
	case:
		strings.write_string(b, gen_scalars[rng_below(r, len(gen_scalars))])
	}
	gen_ws(b, r, formfeed)
}

mutation_bytes := [?]u8{'[', ']', '{', '}', ',', ':', '"', '\\', ' ', 0x0C, 0x01, '-', '+', '.', 'e', 'E', '0', 't', '1', '\n', 0x80, 0xC3}

// One random edit: none, delete, replace, truncate, insert or append garbage.
// May produce malformed UTF-8 on purpose.
mutate :: proc(r: ^Rng, text: string) -> string {
	if len(text) == 0 {
		return text
	}
	bytes := make([dynamic]u8, 0, len(text) + 2, context.temp_allocator)
	append(&bytes, ..transmute([]u8)text)
	pos := rng_below(r, len(bytes))
	pick := mutation_bytes[rng_below(r, len(mutation_bytes))]
	switch rng_below(r, 6) {
	case 0:
	case 1:
		ordered_remove(&bytes, pos)
	case 2:
		bytes[pos] = pick
	case 3:
		resize(&bytes, pos)
	case 4:
		inject_at(&bytes, pos, pick)
	case 5:
		append(&bytes, ' ', 'x')
	}
	return string(bytes[:])
}

join_lines :: proc(lines: ..string) -> string {
	body := strings.join(lines, "\n", context.temp_allocator)
	return strings.concatenate({body, "\n"}, context.temp_allocator)
}

// ---------------------------------------------------------------------------
// Checks shared by the differential tests

check_text_case :: proc(t: ^testing.T, lang: highlight.Language_Id, text: string, loc := #caller_location) -> bool {
	want := ref_format(lang, text)
	first_pass := ""
	for checked in ([2]bool{false, true}) {
		out, d := run_format(lang, text, checked, context.allocator)
		got := output_string(&out)
		ok := d.status == .None && got == want && utf8.valid_string(got) && ref_strip_ws(got) == ref_strip_ws(text)
		if !ok {
			// `got` is a view of `out`: report before releasing it.
			testing.expectf(
				t,
				false,
				"lang=%v checked=%v status=%v input=%q got=%q want=%q",
				lang,
				checked,
				d.status,
				text,
				got,
				want,
				loc = loc,
			)
			output_destroy(&out)
			return false
		}
		if !checked {
			first_pass = strings.clone(got, context.temp_allocator)
		}
		output_destroy(&out)
	}
	if lang == .PlainText {
		again, ad := format_document(lang, first_pass, context.allocator)
		stable := ad.status == .None && output_string(&again) == first_pass
		output_destroy(&again)
		if !stable {
			testing.expectf(t, false, "plain text is not idempotent for input=%q", text, loc = loc)
			return false
		}
	}
	return true
}

check_json_case :: proc(t: ^testing.T, text: string, loc := #caller_location) -> bool {
	if bad_off, utf8_ok := ref_first_invalid(text); !utf8_ok {
		for checked in ([2]bool{false, true}) {
			bad_out, bad_d := run_format(.Json, text, checked, context.allocator)
			good := bad_d.status == .Invalid_Utf8 && bad_d.offset == uint(bad_off) && len(bad_out.data) == 0
			output_destroy(&bad_out)
			if !good {
				testing.expectf(
					t,
					false,
					"utf8 checked=%v input=%q got=%v want offset %d",
					checked,
					text,
					bad_d,
					bad_off,
					loc = loc,
				)
				return false
			}
		}
		return true
	}

	want := ref_json_format(text)
	voff, vok := ref_validate(text)

	out, d := format_document_checked(.Json, text, context.allocator)
	defer output_destroy(&out)
	if vok {
		if d.status != .None || output_string(&out) != want {
			testing.expectf(t, false, "checked accept input=%q got=%v %q want %q", text, d, output_string(&out), want, loc = loc)
			return false
		}
		got := output_string(&out)
		_, revalid := ref_validate(got)
		again, ad := format_document_checked(.Json, got, context.allocator)
		defer output_destroy(&again)
		if !revalid || ad.status != .None || output_string(&again) != got {
			testing.expectf(t, false, "valid output is not stable input=%q out=%q", text, got, loc = loc)
			return false
		}
		if ref_compact_json(got) != ref_compact_json(text) || !utf8.valid_string(got) {
			testing.expectf(t, false, "tokens changed input=%q out=%q", text, got, loc = loc)
			return false
		}
	} else if d.status != .Invalid_Json || d.offset != uint(voff) || len(out.data) != 0 || d.message == "" {
		testing.expectf(t, false, "checked reject input=%q got=%v want offset %d", text, d, voff, loc = loc)
		return false
	}

	loose, ld := format_document(.Json, text, context.allocator)
	defer output_destroy(&loose)
	if ld.status != .None || output_string(&loose) != want || !utf8.valid_string(output_string(&loose)) {
		testing.expectf(t, false, "unchecked input=%q got=%q want %q", text, output_string(&loose), want, loc = loc)
		return false
	}
	return true
}

// ---------------------------------------------------------------------------
// Oracle sanity: the reference agrees with hand-derived facts

Offset_Case :: struct {
	text:   string,
	offset: uint,
}

// Hand-derived from the Rust validator. Shared by the production test and by
// the check that the reference model itself is right.
json_offset_table := [?]Offset_Case {
	{"", 0},
	{" \n\t\r ", 5},
	{"01", 1},
	{"-01", 2},
	{"[01]", 2},
	{"1.", 2},
	{"1.e3", 2},
	{"-0.", 3},
	{"1e", 2},
	{"1e+", 3},
	{"-", 1},
	{"tru", 3},
	{"nul", 3},
	{"nulL", 3},
	{"truX", 3},
	{"falsex", 5},
	{"[1,]", 3},
	{"[1,,2]", 3},
	{"[,1]", 1},
	{"[", 1},
	{"[1,2,", 5},
	{"[1 2]", 3},
	{"[true false]", 6},
	{"[\"a\" \"b\"]", 5},
	{"[1}", 2},
	{"{]", 1},
	{"{,}", 1},
	{"{1:2}", 1},
	{"{'a':1}", 1},
	{"{\"a\"", 4},
	{"{\"a\":", 5},
	{"{\"a\" 1}", 5},
	{"{\"a\":1 \"b\":2}", 7},
	{"{\"a\":1,}", 7},
	{"{\"a\":1,,}", 7},
	{"{\"a\":1,\"b\"}", 10},
	{"{\"a\":tru}", 8},
	{"{\"a\":1]", 6},
	{"{\"a\":1}}", 7},
	{"1 2", 2},
	{"1\x00", 1},
	{"[\x7f]", 1},
	{"\x0c1", 0},
	{"\"é\"x", 4},
	{"[\"é\", x]", 7},
	{"\"\\q\"", 2},
	{"\"\\u12Z4\"", 5},
	{"\"\\u00\"", 5},
	{"\"\\u\"", 3},
	{"\"\x1f\"", 1},
	{"\"a\nb\"", 2},
	{"[\"a\x00\"]", 3},
	{"\"abc", 4},
	{"\"abc\\", 5},
	{"\"\\ud800\\\"", 9},
}

@(test)
indep_reference_validator_matches_hand_derived_offsets :: proc(t: ^testing.T) {
	for c in json_offset_table {
		off, ok := ref_validate(c.text)
		if ok || uint(off) != c.offset {
			testing.expectf(t, false, "reference: input=%q ok=%v offset=%d want %d", c.text, ok, off, c.offset)
		}
	}
}

@(test)
indep_production_matches_hand_derived_offsets :: proc(t: ^testing.T) {
	for c in json_offset_table {
		out, d := format_document_checked(.Json, c.text, context.allocator)
		if d.status != .Invalid_Json || d.offset != c.offset || len(out.data) != 0 || d.message == "" {
			testing.expectf(t, false, "production: input=%q got=%v want offset %d", c.text, d, c.offset)
		}
		output_destroy(&out)
	}
}

@(test)
indep_valid_json_table_is_accepted_by_both :: proc(t: ^testing.T) {
	valid := []string {
		`0`,
		`-0`,
		`0e0`,
		`0E-0`,
		`1.5e+10`,
		`"\u00e9"`,
		`"\ud800"`,
		`[ ]`,
		`{}`,
		`[[],{},[{}]]`,
		`{"a":{"a":{"a":null}}}`,
		"\t\r\n true \r\n",
		`"\"\\\/\b\f\n\r\t"`,
		`"é😀ü"`,
		"\"\xef\xbf\xbd\"",
	}
	for text in valid {
		_, ok := ref_validate(text)
		out, d := format_document_checked(.Json, text, context.allocator)
		if !ok || d.status != .None || len(out.data) == 0 {
			testing.expectf(t, false, "input=%q ref=%v got=%v", text, ok, d)
		}
		output_destroy(&out)
	}
}

// ---------------------------------------------------------------------------
// Boundary: character classes

@(test)
indep_white_space_set_matches_property_table_for_every_rune :: proc(t: ^testing.T) {
	mismatches := 0
	for i in 0 ..= 0x10FFFF {
		r := rune(i)
		if is_white_space(r) != ref_is_ws(r) {
			mismatches += 1
			if mismatches <= 5 {
				testing.expectf(t, false, "U+%04X production=%v table=%v", i, is_white_space(r), ref_is_ws(r))
			}
		}
	}
	testing.expect_value(t, mismatches, 0)
}

@(test)
indep_trim_unicode_matches_reference_on_edges :: proc(t: ^testing.T) {
	cases := []string {
		"",
		" ",
		"x",
		"\u0085x\u0085",
		"\u00a0\u1680\u2000\u200a x \u2028\u2029\u202f\u205f\u3000",
		"\u200bx\u200b", // zero width space is not White_Space
		"\ufeffx",
		"\u180ex", // Mongolian vowel separator is not White_Space
		"é x é",
		"\x0bx\x0c",
		"\u3000\u3000",
	}
	for s in cases {
		testing.expect_value(t, trim_unicode(s), ref_trim_unicode(s))
	}
}

@(test)
indep_utf8_matches_stdlib_on_boundary_bytes :: proc(t: ^testing.T) {
	pool := [?]u8 {
		0x00,
		0x41,
		0x7f,
		0x80,
		0x8f,
		0x90,
		0x9f,
		0xa0,
		0xbf,
		0xc0,
		0xc1,
		0xc2,
		0xdf,
		0xe0,
		0xe1,
		0xec,
		0xed,
		0xee,
		0xef,
		0xf0,
		0xf1,
		0xf3,
		0xf4,
		0xf5,
		0xf8,
		0xff,
	}
	buf: [4]u8
	mismatches := 0
	for length in 1 ..= 4 {
		total := 1
		for _ in 0 ..< length {
			total *= len(pool)
		}
		for code in 0 ..< total {
			rest := code
			for k in 0 ..< length {
				buf[k] = pool[rest % len(pool)]
				rest /= len(pool)
			}
			s := string(buf[:length])
			got_off, got_ok := utf8_first_invalid(s)
			want_off, want_ok := ref_first_invalid(s)
			if got_ok != want_ok || got_ok != utf8.valid_string(s) || (!want_ok && got_off != want_off) {
				mismatches += 1
				if mismatches <= 5 {
					testing.expectf(t, false, "bytes %x: got (%d,%v) want (%d,%v)", s, got_off, got_ok, want_off, want_ok)
				}
			}
		}
	}
	testing.expect_value(t, mismatches, 0)
}

// ---------------------------------------------------------------------------
// Differential tests

@(test)
indep_differential_line_modes :: proc(t: ^testing.T) {
	rng := Rng {
		state = 0x9E3779B97F4A7C15,
	}
	langs := [4]highlight.Language_Id{.PlainText, .Rust, .Markdown, .TypeScript}
	for _ in 0 ..< 2500 {
		free_all(context.temp_allocator) // keep peak scratch constant per round
		text := gen_text(&rng)
		for lang in langs {
			if !check_text_case(t, lang, text) {
				return
			}
		}
	}
}

@(test)
indep_differential_json_generated :: proc(t: ^testing.T) {
	rng := Rng {
		state = 0xD1B54A32D192ED03,
	}
	for round in 0 ..< 1200 {
		free_all(context.temp_allocator) // keep peak scratch constant per round
		b := strings.builder_make(context.temp_allocator)
		gen_json(&b, &rng, 0, round % 3 == 0) // every third text may contain form feeds
		text := strings.to_string(b)
		if !check_json_case(t, text) {
			return
		}
		for _ in 0 ..< 3 {
			if !check_json_case(t, mutate(&rng, text)) {
				return
			}
		}
	}
}

@(test)
indep_differential_json_on_arbitrary_text :: proc(t: ^testing.T) {
	// Texts that are rarely valid JSON: the unchecked layout, the fallback and
	// the strict rejection must still agree with the reference.
	rng := Rng {
		state = 0x2545F4914F6CDD1D,
	}
	for _ in 0 ..< 2500 {
		free_all(context.temp_allocator) // keep peak scratch constant per round
		if !check_json_case(t, gen_text(&rng)) {
			return
		}
	}
}

// ---------------------------------------------------------------------------
// Boundary: hand-derived behavior

@(test)
indep_code_indent_crosses_space_chunk_boundaries :: proc(t: ^testing.T) {
	// The writer emits spaces in 64 byte chunks; 4 * levels hits and straddles it.
	for levels in ([]int{0, 1, 15, 16, 17, 31, 32, 33, 100}) {
		opens := strings.repeat("(", levels, context.temp_allocator)
		input := strings.concatenate({opens, "\nx"}, context.temp_allocator)
		want := strings.concatenate({opens, "\n", strings.repeat(" ", levels * 4, context.temp_allocator), "x"}, context.temp_allocator)
		for lang in ([2]highlight.Language_Id{.Rust, .TypeScript}) {
			expect_fmt(t, lang, input, want)
		}
	}
}

@(test)
indep_code_very_deep_level_is_exact :: proc(t: ^testing.T) {
	levels :: 100_000
	opens := strings.repeat("(", levels)
	defer delete(opens)
	closes := strings.repeat(")", levels)
	defer delete(closes)
	input := strings.concatenate({opens, "\nx\n", closes, "\ny\n"})
	defer delete(input)
	out, d := format_document(.Rust, input, context.allocator)
	defer output_destroy(&out)
	testing.expect_value(t, d.status, Status.None)
	got := output_string(&out)
	want_len := levels + 1 + levels * 4 + 2 + levels + 1 + 2
	testing.expect_value(t, len(got), want_len)
	testing.expect(t, strings.has_suffix(got, ")\ny\n"), "level returns to zero after the matching closers")
	// x is indented by exactly 4 * levels spaces.
	x_row := strings.concatenate({"\n", strings.repeat(" ", levels * 4, context.temp_allocator), "x\n"}, context.temp_allocator)
	testing.expect(t, strings.contains(got, x_row), "x row indent")
	// The closers row has no indentation: leading closers cancel the whole level.
	testing.expect(t, strings.contains(got, "x\n)))"), "closers row starts at column zero")
}

@(test)
indep_code_scanner_heuristics_hand_derived :: proc(t: ^testing.T) {
	for lang in ([2]highlight.Language_Id{.Rust, .TypeScript}) {
		// An escaped quote inside single quotes does not end the quote.
		expect_fmt(t, lang, "x = '\\'' + {\ny\n", "x = '\\'' + {\n    y\n")
		// An unmatched quote swallows the rest of its row only.
		expect_fmt(t, lang, "\"{\n{\nx", "\"{\n{\n    x")
		// A backslash outside a quote means nothing.
		expect_fmt(t, lang, "a \\ {\nb", "a \\ {\n    b")
		// `//` inside a quote is protected.
		expect_fmt(t, lang, "c = '//{';\nd", "c = '//{';\nd")
		// A lone slash is not a comment.
		expect_fmt(t, lang, "a / {\nb", "a / {\n    b")
		expect_fmt(t, lang, "a /\n{\nb", "a /\n{\n    b")
		// Rust lifetimes are not parsed: the quote spans `'a>(x: &'`, so the `(`
		// is hidden and `)` + `{` cancel. The heuristic is kept verbatim.
		expect_fmt(t, lang, "fn f<'a>(x: &'a str) {\nx\n}\n", "fn f<'a>(x: &'a str) {\nx\n}\n")
		// A comment row has no leading closer and contributes no brackets.
		expect_fmt(t, lang, "{\n// }\nx\n}", "{\n    // }\n    x\n}")
		expect_fmt(t, lang, "{\nx", "{\n    x")
		expect_fmt(t, lang, "{\r\nx\r", "{\n    x")
		expect_fmt(t, lang, ")\n}\n]\nx\n", ")\n}\n]\nx\n")
		expect_fmt(t, lang, "[\n)))x\ny", "[\n)))x\ny")
		expect_fmt(t, lang, "{\n    \nx", "{\n\n    x")
		expect_fmt(t, lang, "a(b)(c\nd\n)\n", "a(b)(c\n    d\n)\n")
		// Net level counts leading closers once: `})` after two opens leaves 0.
		expect_fmt(t, lang, "((\n}) {\nx", "((\n}) {\n    x")
	}
}

@(test)
indep_markdown_and_plain_line_shapes :: proc(t: ^testing.T) {
	expect_fmt(t, .Markdown, "a\r\n", "a\n")
	expect_fmt(t, .Markdown, "a\n\n", "a\n")
	expect_fmt(t, .Markdown, "a\n\n\n", "a\n")
	expect_fmt(t, .Markdown, "  \n", "\n")
	expect_fmt(t, .Markdown, " \t \n\n \n", "\n")
	expect_fmt(t, .Markdown, "\r\n\r\n", "\n")
	expect_fmt(t, .Markdown, "x\r", "x\r")
	expect_fmt(t, .Markdown, "x   ", "x")
	expect_fmt(t, .Markdown, "```\na\n\n\n\nb\n```", "```\na\n\nb\n```")
	expect_fmt(t, .Markdown, "\n\n\na", "\na")
	expect_fmt(t, .Markdown, "a  \n  \n\t\nb", "a\n\nb")
	expect_fmt(t, .PlainText, "a\r\n", "a\r\n")
	expect_fmt(t, .PlainText, "a\t \r\n", "a\t \r\n")
	expect_fmt(t, .PlainText, "a  \n  b  ", "a\n  b")
	expect_fmt(t, .PlainText, "\x00 \t\n", "\x00\n")
	expect_fmt(t, .PlainText, "\u3000 \n", "\u3000\n") // ideographic space is not horizontal ASCII
}

@(test)
indep_json_string_contents_and_nesting :: proc(t: ^testing.T) {
	// Backslash parity: `\\` ends in an escaped backslash, then the quote closes.
	expect_fmt(t, .Json, `["a\\","b"]`, join_lines("[", `  "a\\",`, `  "b"`, "]"))
	// Escaped quotes and structural characters inside a string.
	expect_fmt(t, .Json, `{"k":"\"{[,:]}\""}`, join_lines("{", `  "k": "\"{[,:]}\""`, "}"))
	expect_fmt(t, .Json, ` "\u0041\u00e9\uD800\uDC00" `, `"\u0041\u00e9\uD800\uDC00"` + "\n")
	expect_fmt(t, .Json, `{"é😀":"ü","k":"a  b"}`, join_lines("{", `  "é😀": "ü",`, `  "k": "a  b"`, "}"))
	expect_fmt(t, .Json, `["\/","\b\f\n\r\t","\\\\"]`, join_lines("[", `  "\/",`, `  "\b\f\n\r\t",`, `  "\\\\"`, "]"))
	expect_fmt(t, .Json, `{"a:b":"c,d"}`, join_lines("{", `  "a:b": "c,d"`, "}"))
	expect_fmt(t, .Json, `["  a  "]`, join_lines("[", `  "  a  "`, "]"))
	expect_fmt(t, .Json, `[-0.50E+03,1E5]`, join_lines("[", `  -0.50E+03,`, `  1E5`, "]"))
	expect_fmt(t, .Json, "\"x\"\n\n\r\n  ", "\"x\"\n")
	expect_fmt(
		t,
		.Json,
		`{"a":{"b":{"c":[[],{},[{}]]}}}`,
		join_lines(
			"{",
			`  "a": {`,
			`    "b": {`,
			`      "c": [`,
			`        [],`,
			`        {},`,
			`        [`,
			`          {}`,
			`        ]`,
			`      ]`,
			`    }`,
			`  }`,
			"}",
		),
	)
	expect_fmt(t, .Json, "[ \n\t{ } , [ ] , { \"a\" : [ ] } ]", join_lines("[", "  {},", "  [],", "  {", `    "a": []`, "  }", "]"))
}

@(test)
indep_json_unchecked_layout_hand_derived :: proc(t: ^testing.T) {
	expect_fmt(t, .Json, "{\"a\":[1,2 \n", "{\"a\":[1,2\n", false) // depth stays 2: plain trim
	expect_fmt(t, .Json, "[1,\x0c2]", "[\n  1,\n  2\n]\n", false)
	expect_fmt(t, .Json, "{\"a\":\"x\x0cy\"}", "{\n  \"a\": \"x\x0cy\"\n}\n", false) // FF inside a string survives
	expect_fmt(t, .Json, "]]", "\n]\n]\n", false)
	expect_fmt(t, .Json, "[]]", "[]\n]\n", false)
	expect_fmt(t, .Json, "{]", "{\n  \n]\n", false) // mismatched pair still balances by count
	expect_fmt(t, .Json, "[[", "[[", false)
	expect_fmt(t, .Json, "\"a\" \"b\"", "\"a\"\"b\"\n", false)
	expect_fmt(t, .Json, "\"unterminated \n", "\"unterminated\n", false)
	expect_fmt(t, .Json, "]{}", "\n]{}\n", false)
	expect_fmt(t, .Json, "{\"a\":1}\n\n", "{\n  \"a\": 1\n}\n", false)
	expect_fmt(t, .Json, "[\u00a01]", "[\n  \u00a01\n]\n", false) // NBSP is not JSON whitespace
	expect_fmt(t, .Json, "[\x0b1]", "[\n  \x0b1\n]\n", false) // VT is not Rust ASCII whitespace
	// Strict mode rejects exactly what layout tolerated.
	for text in ([]string{"[1,\x0c2]", "]]", "[]]", "{]", "[[", "\"a\" \"b\""}) {
		out, d := format_document_checked(.Json, text, context.allocator)
		testing.expect_value(t, d.status, Status.Invalid_Json)
		testing.expect_value(t, len(out.data), 0)
		output_destroy(&out)
	}
}

@(test)
indep_utf8_is_checked_before_syntax_in_every_mode :: proc(t: ^testing.T) {
	// Invalid JSON at offset 3, malformed UTF-8 at offset 4: UTF-8 wins.
	for checked in ([2]bool{false, true}) {
		out, d := run_format(.Json, "[1,]\xff", checked, context.allocator)
		testing.expect_value(t, d.status, Status.Invalid_Utf8)
		testing.expect_value(t, d.offset, uint(4))
		testing.expect_value(t, len(out.data), 0)
		output_destroy(&out)
	}
	// Offset counts bytes, not runes, after a multibyte prefix.
	prefix := "[\"日本"
	text := strings.concatenate({prefix, "\x80"}, context.temp_allocator)
	for lang in ALL_LANGS {
		for checked in ([2]bool{false, true}) {
			out, d := run_format(lang, text, checked, context.allocator)
			testing.expect_value(t, d.status, Status.Invalid_Utf8)
			testing.expect_value(t, d.offset, uint(len(prefix)))
			testing.expect_value(t, d.offset, uint(8))
			testing.expect_value(t, len(out.data), 0)
			output_destroy(&out)
		}
	}
}

@(test)
indep_out_of_range_language_behaves_as_plain_text :: proc(t: ^testing.T) {
	raw := u8(200)
	lang := transmute(highlight.Language_Id)raw
	for checked in ([2]bool{false, true}) {
		out, d := run_format(lang, "a \t\n  b  ", checked, context.allocator)
		testing.expect_value(t, d.status, Status.None)
		testing.expect_value(t, output_string(&out), "a\n  b")
		output_destroy(&out)
	}
}

@(test)
indep_scale_many_rows_stay_linear_and_exact :: proc(t: ^testing.T) {
	rows :: 50_000
	input := strings.repeat("x  \n", rows)
	defer delete(input)
	want := strings.repeat("x\n", rows)
	defer delete(want)
	for lang in ([4]highlight.Language_Id{.PlainText, .Rust, .Markdown, .TypeScript}) {
		out, d := format_document(lang, input, context.allocator)
		testing.expect_value(t, d.status, Status.None)
		testing.expect_value(t, output_string(&out), want)
		output_destroy(&out)
	}
}

// ---------------------------------------------------------------------------
// Allocation: rollback, leaks, counts, ownership

// Fails exactly the n-th allocation of one call over a tracking allocator.
// Every earlier attempt must roll back to "nothing allocated".
sweep_one :: proc(
	t: ^testing.T,
	lang: highlight.Language_Id,
	input: string,
	checked: bool,
	loc := #caller_location,
) {
	want, want_diag := run_format(lang, input, checked, context.allocator)
	defer output_destroy(&want)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	reached := false
	for n in 0 ..< 200 {
		fa := Fail_Allocator {
			fail_at = n,
			backing = mem.tracking_allocator(&track),
		}
		got, diag := run_format(lang, input, checked, fail_allocator(&fa))
		if fa.failures == 0 {
			testing.expect_value(t, diag, want_diag, loc = loc)
			testing.expect_value(t, output_string(&got), output_string(&want), loc = loc)
			output_destroy(&got)
			reached = true
			break
		}
		testing.expect_value(t, fa.failures, 1, loc = loc)
		testing.expect_value(t, diag.status, Status.Out_Of_Memory, loc = loc)
		testing.expect_value(t, diag.offset, uint(0), loc = loc)
		testing.expect_value(t, len(got.data), 0, loc = loc)
		testing.expect_value(t, len(track.allocation_map), 0, loc = loc)
		testing.expect_value(t, len(track.bad_free_array), 0, loc = loc)
		output_destroy(&got)
	}
	testing.expect(t, reached, "a later attempt passes every allocation", loc = loc)
	testing.expect_value(t, len(track.allocation_map), 0, loc = loc)
	testing.expect_value(t, len(track.bad_free_array), 0, loc = loc)
}

@(test)
indep_allocation_sweep_is_leak_free_for_every_mode :: proc(t: ^testing.T) {
	inputs := []string {
		"{\"a\":[1,{\"b\":[[],[[]]]}],\"c\":\"x\"}",
		"[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[1]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]",
		"[[",
		"fn f() {\n\tx  \n}\n",
		"a  \n\n\n\nb\t\n",
		"[1,]",
	}
	for lang in ALL_LANGS {
		for checked in ([2]bool{false, true}) {
			for input in inputs {
				sweep_one(t, lang, input, checked)
			}
		}
	}
}

// Total allocation requests (allocs and resizes) made by one successful call.
count_allocations :: proc(lang: highlight.Language_Id, input: string, checked: bool) -> (calls: int, status: Status) {
	fa := Fail_Allocator {
		fail_at = -1, // never matches an ordinal
		backing = context.allocator,
	}
	out, d := run_format(lang, input, checked, fail_allocator(&fa))
	defer output_destroy(&out)
	return fa.calls, d.status
}

@(test)
indep_nonempty_success_uses_one_buffer :: proc(t: ^testing.T) {
	// Both passes are measured before the single sized allocation.
	for lang in ([4]highlight.Language_Id{.PlainText, .Rust, .Markdown, .TypeScript}) {
		for checked in ([2]bool{false, true}) {
			calls, status := count_allocations(lang, "{\nx  \n}\n", checked)
			testing.expect_value(t, status, Status.None)
			testing.expect_value(t, calls, 1)
		}
	}
	// Unchecked JSON never builds a frame stack, including on fallback.
	for input in ([]string{"{\"a\":[1,{}]}", "[[", "\"open", "]]"}) {
		calls, status := count_allocations(.Json, input, false)
		testing.expect_value(t, status, Status.None)
		testing.expect_value(t, calls, 1)
	}
	// Checked JSON allocates a frame stack only when a container is nonempty.
	for input in ([]string{"1", "\"s\"", "{}", "[ ]", "null"}) {
		calls, status := count_allocations(.Json, input, true)
		testing.expect_value(t, status, Status.None)
		testing.expect_value(t, calls, 1)
	}
	calls_one, status_one := count_allocations(.Json, "[1]", true)
	testing.expect_value(t, status_one, Status.None)
	testing.expect_value(t, calls_one, 2) // the one frame bit store plus the output
	// Empty output allocates nothing, with or without validation.
	for input in ([]string{"", " ", "\n\t"}) {
		calls_empty, status_empty := count_allocations(.Json, input, false)
		testing.expect_value(t, status_empty, Status.None)
		testing.expect_value(t, calls_empty, 0)
	}
}

@(test)
indep_sink_append_failure_commits_nothing :: proc(t: ^testing.T) {
	fa := Fail_Allocator {
		fail_at = 0,
		backing = context.allocator,
	}
	s := Sink {
		writing = true,
		buf     = make([dynamic]u8, 0, 0, fail_allocator(&fa)),
	}
	defer delete(s.buf)
	testing.expect(t, !sink_str(&s, "abc"), "append needs memory that is refused")
	testing.expect_value(t, s.status, Status.Out_Of_Memory)
	testing.expect_value(t, s.total, uint(0))
	testing.expect_value(t, len(s.buf), 0)
	// The failure is sticky: later writes cannot change anything.
	testing.expect(t, !sink_byte(&s, 'x'), "sink stays failed")
	testing.expect(t, !sink_spaces(&s, 3), "sink stays failed")
	testing.expect_value(t, s.total, uint(0))
	testing.expect_value(t, len(s.buf), 0)
	testing.expect_value(t, s.status, Status.Out_Of_Memory)
}

@(test)
indep_borrowed_previous_output_survives_every_failure :: proc(t: ^testing.T) {
	sample := "{\"a\":[1,2],\"b\":{}}  \n"
	for lang in ALL_LANGS {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		first, d1 := format_document_checked(lang, sample, mem.tracking_allocator(&track))
		testing.expect_value(t, d1.status, Status.None)
		snapshot := strings.clone(output_string(&first))
		expected, d2 := format_document_checked(lang, output_string(&first), context.allocator)
		testing.expect_value(t, d2.status, Status.None)

		for n in 0 ..< 6 {
			fa := Fail_Allocator {
				fail_at = n,
				backing = context.allocator,
			}
			// The input is the retained output of the previous call.
			second, d := format_document_checked(lang, output_string(&first), fail_allocator(&fa))
			testing.expect_value(t, output_string(&first), snapshot)
			if d.status == .None {
				testing.expect_value(t, output_string(&second), output_string(&expected))
			} else {
				testing.expect_value(t, d.status, Status.Out_Of_Memory)
				testing.expect_value(t, len(second.data), 0)
			}
			output_destroy(&second)
		}

		output_destroy(&expected)
		output_destroy(&first)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
		delete(snapshot)
	}
}

@(test)
indep_output_is_released_through_its_own_allocator :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	out, d := format_document(.PlainText, "abc \n", mem.tracking_allocator(&track))
	testing.expect_value(t, d.status, Status.None)
	testing.expect_value(t, output_string(&out), "abc\n")
	testing.expect_value(t, len(track.allocation_map), 1)

	output_destroy(&out)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	testing.expect_value(t, len(out.data), 0)
	testing.expect_value(t, cap(out.data), 0)
	testing.expect(t, raw_data(out.data) == nil, "owner is zeroed")

	output_destroy(&out) // second destroy is a no-op
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
indep_error_result_is_a_zero_owner :: proc(t: ^testing.T) {
	// Errors return a zero Output, so a caller can destroy it any number of times
	// without knowing which call produced it.
	fa := Fail_Allocator {
		fail_at = -1,
		backing = context.allocator,
	}
	out, d := format_document_checked(.Json, "[1,]", fail_allocator(&fa))
	testing.expect_value(t, d.status, Status.Invalid_Json)
	testing.expect_value(t, cap(out.data), 0)
	testing.expect(t, raw_data(out.data) == nil, "no buffer on error")
	output_destroy(&out)
	output_destroy(&out)
	testing.expect_value(t, fa.calls, 1) // only the validator's frame bit store
}

// ---------------------------------------------------------------------------
// Integration with the highlight package

Dispatch_Case :: struct {
	file:  string,
	input: string,
	want:  string,
}

@(test)
indep_filename_dispatch_drives_formatting :: proc(t: ^testing.T) {
	cases := []Dispatch_Case {
		{"Config.JSON", "{\"a\":[1,2]}", "{\n  \"a\": [\n    1,\n    2\n  ]\n}\n"},
		{"x.jsonc", "[ ]", "[]\n"},
		{"lib.rs", "fn f() {\nx  \n}\n", "fn f() {\n    x\n}\n"},
		{"app.tsx", "if (a) {\nb;\n}", "if (a) {\n    b;\n}"},
		{"a.mjs", "f(\nx\n);\n", "f(\n    x\n);\n"},
		{"README.markdown", "a  \n\n\n\nb  ", "a\n\nb"},
		{"notes.txt", "a \t\n\n", "a\n\n"},
		{"Makefile", "x  \n", "x\n"},
	}
	for c in cases {
		lang := highlight.language_from_filename(c.file)
		for checked in ([2]bool{false, true}) {
			out, d := run_format(lang, c.input, checked, context.allocator)
			testing.expect_value(t, d.status, Status.None)
			testing.expect_value(t, output_string(&out), c.want)
			output_destroy(&out)
		}
	}
}

@(test)
indep_every_language_id_is_dispatched :: proc(t: ^testing.T) {
	// A newly added Language_Id must be given a formatter and a model case.
	for lang in highlight.Language_Id {
		out, d := format_document(lang, "a \n", context.allocator)
		testing.expect_value(t, d.status, Status.None)
		testing.expect(t, len(out.data) > 0, highlight.language_name(lang))
		testing.expect_value(t, output_string(&out), ref_format(lang, "a \n"))
		output_destroy(&out)
	}
}
