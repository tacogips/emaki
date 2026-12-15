#+private
// Internal engine of package emaki_format: dispatch, sink, UTF-8 gate, line
// scanners, emitters and the strict JSON validator. `#+private` makes every
// declaration here package-private, so white-box tests in this package keep
// access while an importing package can name none of it. The public API is
// format.odin.
package emaki_format

import "base:runtime"
import "core:unicode/utf8"
import highlight "../highlight"

MSG_UTF8 :: "invalid UTF-8"
MSG_OVERFLOW :: "output size overflow"
MSG_MEMORY :: "out of memory"
MSG_VALUE :: "expected JSON value"
MSG_LITERAL :: "invalid literal"
MSG_STRING :: "expected string"
MSG_ESCAPE :: "invalid escape"
MSG_UNICODE :: "invalid Unicode escape"
MSG_CONTROL :: "unescaped control character"
MSG_UNTERMINATED :: "unterminated string"
MSG_LEADING_ZERO :: "leading zero"
MSG_DIGIT :: "expected digit"
MSG_FRACTION :: "expected fractional digit"
MSG_EXPONENT :: "expected exponent digit"
MSG_COLON :: "expected colon"
MSG_SEPARATOR :: "expected comma or closing delimiter"
MSG_TRAILING :: "trailing input"

// Width of one code indentation level (Rust `format_braced_code(text, 4)`),
// and of one JSON level (two spaces, `indent * 2`).
CODE_INDENT_WIDTH :: 4
JSON_INDENT_WIDTH :: 2

SPACES :: "                                                                "

// ---------------------------------------------------------------------------
// Dispatch

Kind :: enum u8 {
	Plain,
	Code,
	Markdown,
	Json,
}

kind_of :: proc(lang: highlight.Language_Id) -> Kind {
	switch lang {
	case .Json:
		return .Json
	case .Rust, .TypeScript:
		return .Code
	case .Markdown:
		return .Markdown
	case .PlainText:
		return .Plain
	}
	return .Plain // out-of-range enum values behave as plain text
}

status_diag :: proc(status: Status) -> Diagnostic {
	switch status {
	case .Overflow:
		return Diagnostic{.Overflow, 0, MSG_OVERFLOW}
	case .Out_Of_Memory:
		return Diagnostic{.Out_Of_Memory, 0, MSG_MEMORY}
	case .Invalid_Json, .Invalid_Utf8, .None:
	}
	return Diagnostic{}
}

format_impl :: proc(
	lang: highlight.Language_Id,
	text: string,
	allocator: runtime.Allocator,
	checked: bool,
) -> (
	out: Output,
	diag: Diagnostic,
) {
	if off, ok := utf8_first_invalid(text); !ok {
		return {}, Diagnostic{.Invalid_Utf8, uint(off), MSG_UTF8}
	}
	kind := kind_of(lang)
	if kind == .Json && checked {
		jd := validate_json(text, allocator)
		if jd.status != .None {
			return {}, jd
		}
	}

	// Pass 1 measures the exact output without allocating. For unchecked JSON
	// it also decides the fallback before any indentation is written.
	probe: Sink
	balanced := run_pass(kind, text, &probe)
	if probe.status != .None {
		return {}, status_diag(probe.status)
	}
	if !balanced {
		kind = .Plain
		probe = {}
		run_pass(kind, text, &probe)
		if probe.status != .None {
			return {}, status_diag(probe.status)
		}
	}
	size := probe.total
	if size == 0 {
		return {}, {}
	}

	// Pass 2 writes into one exactly sized buffer, so no write can reallocate.
	buf, err := make([dynamic]u8, 0, int(size), allocator)
	if err != nil {
		return {}, status_diag(.Out_Of_Memory)
	}
	w := Sink {
		writing = true,
		buf     = buf,
	}
	run_pass(kind, text, &w)
	if w.status != .None {
		delete(w.buf)
		return {}, status_diag(w.status)
	}
	if w.total != size || uint(len(w.buf)) != size {
		delete(w.buf) // unreachable: the passes are the same deterministic function
		return {}, status_diag(.Overflow)
	}
	return Output{data = w.buf}, {}
}

// Runs one formatting pass. The result is false only for unchecked JSON whose
// delimiters or string do not close; the sink status reports resource errors.
run_pass :: proc(kind: Kind, text: string, s: ^Sink) -> (balanced: bool) {
	switch kind {
	case .Plain:
		emit_plain(text, s)
	case .Code:
		emit_code(text, s)
	case .Markdown:
		emit_markdown(text, s)
	case .Json:
		return emit_json(text, s)
	}
	return true
}

// ---------------------------------------------------------------------------
// Sink: counts bytes (writing = false) or appends them to a presized buffer.

Sink :: struct {
	writing: bool,
	total:   uint, // bytes accepted so far, always <= max(int)
	last:    u8, // last accepted byte, valid when total > 0
	buf:     [dynamic]u8,
	status:  Status,
}

sink_slice :: proc(s: ^Sink, b: []u8) -> bool {
	if s.status != .None {
		return false
	}
	n := uint(len(b))
	if n == 0 {
		return true
	}
	if s.total + n > uint(max(int)) {
		s.status = .Overflow
		return false
	}
	if s.writing {
		if _, err := append_elems(&s.buf, ..b); err != nil {
			s.status = .Out_Of_Memory
			return false
		}
	}
	s.total += n
	s.last = b[len(b) - 1]
	return true
}

sink_str :: proc(s: ^Sink, str: string) -> bool {
	return sink_slice(s, transmute([]u8)str)
}

sink_byte :: proc(s: ^Sink, c: u8) -> bool {
	one := [1]u8{c}
	return sink_slice(s, one[:])
}

sink_spaces :: proc(s: ^Sink, count: uint) -> bool {
	if s.status != .None {
		return false
	}
	if count == 0 {
		return true
	}
	if count > uint(max(int)) || s.total + count > uint(max(int)) {
		s.status = .Overflow
		return false
	}
	if !s.writing {
		s.total += count
		s.last = ' '
		return true
	}
	spaces := SPACES
	remaining := count
	for remaining > 0 {
		chunk := min(remaining, uint(len(SPACES)))
		if !sink_str(s, spaces[:chunk]) {
			return false
		}
		remaining -= chunk
	}
	return true
}

// Indentation of `levels` units of `width` spaces, with a checked product.
sink_indent :: proc(s: ^Sink, levels: uint, width: uint) -> bool {
	if levels > max(uint) / width {
		if s.status == .None {
			s.status = .Overflow
		}
		return false
	}
	return sink_spaces(s, levels * width)
}

ends_with_lf :: proc(s: ^Sink) -> bool {
	return s.total > 0 && s.last == '\n'
}

// ---------------------------------------------------------------------------
// UTF-8 validation (strict: no overlongs, surrogates or values above U+10FFFF)

// Returns the offset of the first malformed sequence, or ok = true.
utf8_first_invalid :: proc(text: string) -> (offset: int, ok: bool) {
	n := len(text)
	i := 0
	for i < n {
		b := text[i]
		if b < 0x80 {
			i += 1
			continue
		}
		lo: u8 = 0x80
		hi: u8 = 0xBF
		extra := 0
		switch {
		case b >= 0xC2 && b <= 0xDF:
			extra = 1
		case b == 0xE0:
			extra = 2
			lo = 0xA0
		case b >= 0xE1 && b <= 0xEC:
			extra = 2
		case b == 0xED:
			extra = 2
			hi = 0x9F
		case b == 0xEE || b == 0xEF:
			extra = 2
		case b == 0xF0:
			extra = 3
			lo = 0x90
		case b >= 0xF1 && b <= 0xF3:
			extra = 3
		case b == 0xF4:
			extra = 3
			hi = 0x8F
		case:
			return i, false
		}
		if extra > n - i - 1 {
			return i, false
		}
		second := text[i + 1]
		if second < lo || second > hi {
			return i, false
		}
		for k in 2 ..= extra {
			c := text[i + k]
			if c < 0x80 || c > 0xBF {
				return i, false
			}
		}
		i += extra + 1
	}
	return 0, true
}

// ---------------------------------------------------------------------------
// Line helpers

index_lf :: proc(s: string) -> int {
	for i in 0 ..< len(s) {
		if s[i] == '\n' {
			return i
		}
	}
	return -1
}

// Rust `str::lines`: LF ends a row, CR directly before that LF belongs to the
// separator, the final LF adds no row, empty input has none, and a bare final
// CR stays in the last row.
Lines :: struct {
	rest: string,
}

next_line :: proc(l: ^Lines) -> (line: string, ok: bool) {
	if len(l.rest) == 0 {
		return "", false
	}
	idx := index_lf(l.rest)
	if idx < 0 {
		line = l.rest
		l.rest = ""
		return line, true
	}
	line = l.rest[:idx]
	l.rest = l.rest[idx + 1:]
	if len(line) > 0 && line[len(line) - 1] == '\r' {
		line = line[:len(line) - 1]
	}
	return line, true
}

// Removes trailing ASCII space and tab only.
trim_horizontal :: proc(s: string) -> string {
	end := len(s)
	for end > 0 && (s[end - 1] == ' ' || s[end - 1] == '\t') {
		end -= 1
	}
	return s[:end]
}

// Unicode White_Space (Rust `char::is_whitespace`).
is_white_space :: proc(r: rune) -> bool {
	switch r {
	case '\t' ..= '\r', ' ', 0x85, 0xA0, 0x1680, 0x2000 ..= 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
		return true
	}
	return false
}

// Rust `str::trim`.
trim_unicode :: proc(s: string) -> string {
	start := 0
	for start < len(s) {
		r, w := utf8.decode_rune_in_string(s[start:])
		if !is_white_space(r) {
			break
		}
		start += w
	}
	end := len(s)
	for end > start {
		r, w := utf8.decode_last_rune_in_string(s[start:end])
		if !is_white_space(r) {
			break
		}
		end -= w
	}
	return s[start:end]
}

// ---------------------------------------------------------------------------
// PlainText: split on LF, trim trailing spaces and tabs, join with LF.

emit_plain :: proc(text: string, s: ^Sink) {
	rest := text
	first := true
	for {
		idx := index_lf(rest)
		field := rest if idx < 0 else rest[:idx]
		if !first && !sink_byte(s, '\n') {
			return
		}
		first = false
		if !sink_str(s, trim_horizontal(field)) {
			return
		}
		if idx < 0 {
			break
		}
		rest = rest[idx + 1:]
	}
	// Rust re-appends LF when the input ended in LF and the output did not. The
	// last field of such input is empty, so the output already ends in LF and
	// that branch is unreachable here.
}

// ---------------------------------------------------------------------------
// Rust and TypeScript: row trim plus bracket-depth indentation.

// Counts brackets outside quotes and before a `//` comment, as the Rust
// heuristic does. Lifetimes, raw strings and block comments are not parsed.
bracket_counts :: proc(row: string) -> (opens, closes: uint) {
	n := len(row)
	i := 0
	quote: u8 = 0
	for i < n {
		b := row[i]
		if quote != 0 {
			if b == '\\' {
				i = min(i + 2, n)
				continue
			}
			if b == quote {
				quote = 0
			}
			i += 1
			continue
		}
		if b == '/' && i + 1 < n && row[i + 1] == '/' {
			break
		}
		if b == '"' || b == '\'' {
			quote = b
			i += 1
			continue
		}
		switch b {
		case '{', '[', '(':
			opens += 1
		case '}', ']', ')':
			closes += 1
		}
		i += 1
	}
	return opens, closes
}

emit_code :: proc(text: string, s: ^Sink) {
	level: uint
	lines := Lines {
		rest = text,
	}
	idx := 0
	for {
		raw, ok := next_line(&lines)
		if !ok {
			break
		}
		row := trim_unicode(raw)
		if len(row) == 0 {
			if idx > 0 && !sink_byte(s, '\n') {
				return
			}
			idx += 1
			continue
		}
		leading: uint
		for leading < uint(len(row)) {
			c := row[leading]
			if c != '}' && c != ']' && c != ')' {
				break
			}
			leading += 1
		}
		row_level := level - leading if level > leading else 0
		if idx > 0 && !sink_byte(s, '\n') {
			return
		}
		if !sink_indent(s, row_level, CODE_INDENT_WIDTH) || !sink_str(s, row) {
			return
		}
		opens, closes := bracket_counts(row)
		sum := level + opens
		if sum < level {
			sum = max(uint) // saturating_add
		}
		level = sum - closes if sum > closes else 0
		idx += 1
	}
	if ends_with_lf_text(text) && !ends_with_lf(s) {
		sink_byte(s, '\n')
	}
}

ends_with_lf_text :: proc(text: string) -> bool {
	return len(text) > 0 && text[len(text) - 1] == '\n'
}

// ---------------------------------------------------------------------------
// Markdown: trim trailing spaces and tabs, keep the first blank of each run.

emit_markdown :: proc(text: string, s: ^Sink) {
	lines := Lines {
		rest = text,
	}
	idx := 0
	prev_blank := false
	for {
		raw, ok := next_line(&lines)
		if !ok {
			break
		}
		row := trim_horizontal(raw)
		if len(row) == 0 {
			skip := prev_blank // Rust `blank_run > 1`
			prev_blank = true
			if skip {
				idx += 1
				continue
			}
		} else {
			prev_blank = false
		}
		if idx > 0 && !sink_byte(s, '\n') {
			return
		}
		if !sink_str(s, row) {
			return
		}
		idx += 1
	}
	if ends_with_lf_text(text) && !ends_with_lf(s) {
		sink_byte(s, '\n')
	}
}

// ---------------------------------------------------------------------------
// JSON layout (unvalidated). Depth is a counter, never recursion.

is_ascii_space :: proc(b: u8) -> bool {
	// Rust u8::is_ascii_whitespace: space, tab, LF, form feed, CR.
	return b == ' ' || b == '\t' || b == '\n' || b == 0x0C || b == '\r'
}

json_newline :: proc(s: ^Sink, depth: uint) -> bool {
	return sink_byte(s, '\n') && sink_indent(s, depth, JSON_INDENT_WIDTH)
}

// Returns false when the layout must fall back to plain trimming: a string
// that does not close or a nonzero final depth (saturating at zero on closers).
// A sink failure also returns false; the caller reads sink.status first.
emit_json :: proc(text: string, s: ^Sink) -> (balanced: bool) {
	n := len(text)
	i := 0
	depth: uint
	in_string := false
	for i < n {
		b := text[i]
		if in_string {
			if !sink_byte(s, b) {
				return false
			}
			i += 1
			if b == '\\' && i < n {
				if !sink_byte(s, text[i]) {
					return false
				}
				i += 1
			} else if b == '"' {
				in_string = false
			}
			continue
		}
		if is_ascii_space(b) {
			i += 1
			continue
		}
		switch b {
		case '"':
			in_string = true
			if !sink_byte(s, b) {
				return false
			}
			i += 1
		case '{', '[':
			if !sink_byte(s, b) {
				return false
			}
			i += 1
			j := i
			for j < n && is_ascii_space(text[j]) {
				j += 1
			}
			closer: u8 = '}' if b == '{' else ']'
			if j < n && text[j] == closer {
				if !sink_byte(s, closer) {
					return false
				}
				i = j + 1
			} else {
				depth += 1
				if !json_newline(s, depth) {
					return false
				}
			}
		case '}', ']':
			if depth > 0 {
				depth -= 1
			}
			if !json_newline(s, depth) || !sink_byte(s, b) {
				return false
			}
			i += 1
		case ',':
			if !sink_byte(s, ',') || !json_newline(s, depth) {
				return false
			}
			i += 1
		case ':':
			if !sink_str(s, ": ") {
				return false
			}
			i += 1
		case:
			if !sink_byte(s, b) {
				return false
			}
			i += 1
		}
	}
	if in_string || depth != 0 {
		return false
	}
	if s.total > 0 && !ends_with_lf(s) {
		if !sink_byte(s, '\n') {
			return false
		}
	}
	return true
}

// ---------------------------------------------------------------------------
// Strict JSON validation with an explicit heap stack (no recursion).

Validator :: struct {
	text: string,
	pos:  int,
}

v_peek :: proc(v: ^Validator) -> (c: u8, ok: bool) {
	if v.pos < len(v.text) {
		return v.text[v.pos], true
	}
	return 0, false
}

v_take :: proc(v: ^Validator, c: u8) -> bool {
	if v.pos < len(v.text) && v.text[v.pos] == c {
		v.pos += 1
		return true
	}
	return false
}

v_ws :: proc(v: ^Validator) {
	for v.pos < len(v.text) {
		c := v.text[v.pos]
		if c != ' ' && c != '\t' && c != '\n' && c != '\r' {
			return
		}
		v.pos += 1
	}
}

is_digit :: proc(c: u8) -> bool {
	return c >= '0' && c <= '9'
}

is_hex :: proc(c: u8) -> bool {
	return is_digit(c) || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
}

v_digits :: proc(v: ^Validator) {
	for v.pos < len(v.text) && is_digit(v.text[v.pos]) {
		v.pos += 1
	}
}

// Each scanner returns an empty message on success, else a static message with
// v.pos at the Rust error cursor.
v_literal :: proc(v: ^Validator, word: string) -> string {
	for k in 0 ..< len(word) {
		if !v_take(v, word[k]) {
			return MSG_LITERAL
		}
	}
	return ""
}

v_string :: proc(v: ^Validator) -> string {
	if !v_take(v, '"') {
		return MSG_STRING
	}
	for {
		c, has := v_peek(v)
		if !has {
			return MSG_UNTERMINATED
		}
		switch {
		case c == '"':
			v.pos += 1
			return ""
		case c == '\\':
			v.pos += 1
			e, e_has := v_peek(v)
			if !e_has {
				return MSG_ESCAPE
			}
			switch e {
			case '"', '\\', '/', 'b', 'f', 'n', 'r', 't':
				v.pos += 1
			case 'u':
				v.pos += 1
				for _ in 0 ..< 4 {
					h, h_has := v_peek(v)
					if !h_has || !is_hex(h) {
						return MSG_UNICODE
					}
					v.pos += 1
				}
			case:
				return MSG_ESCAPE
			}
		case c < 0x20:
			return MSG_CONTROL
		case:
			v.pos += 1
		}
	}
}

v_number :: proc(v: ^Validator) -> string {
	v_take(v, '-')
	if v_take(v, '0') {
		if c, has := v_peek(v); has && is_digit(c) {
			return MSG_LEADING_ZERO
		}
	} else {
		c, has := v_peek(v)
		if !has || c < '1' || c > '9' {
			return MSG_DIGIT
		}
		v_digits(v)
	}
	if v_take(v, '.') {
		c, has := v_peek(v)
		if !has || !is_digit(c) {
			return MSG_FRACTION
		}
		v_digits(v)
	}
	if c, has := v_peek(v); has && (c == 'e' || c == 'E') {
		v.pos += 1
		if sign, sign_has := v_peek(v); sign_has && (sign == '+' || sign == '-') {
			v.pos += 1
		}
		d, d_has := v_peek(v)
		if !d_has || !is_digit(d) {
			return MSG_EXPONENT
		}
		v_digits(v)
	}
	return ""
}

Parse_State :: enum u8 {
	Value, // a value is required (root, after colon, after comma in an array)
	Key, // a string key is required (first or after comma in an object)
	After, // a value just completed: close, comma or end of input
}

json_error :: proc(v: ^Validator, message: string) -> Diagnostic {
	return Diagnostic{.Invalid_Json, uint(v.pos), message}
}

// Container stack: one bit per unmatched opener (set = object, clear = array).
// The backing store is a single allocation sized from max_frames(text), so the
// depth can never exceed the store and it never grows or reallocates.
Frames :: struct {
	bits:  []u8,
	depth: uint,
}

// Peak simultaneous nonempty containers. The same string scanner and
// whitespace rules as validate_json keep this count in sync through every
// valid prefix. A mismatched closer ends validation before another push,
// so scanning past it can only overestimate the required peak.
max_frames :: proc(text: string) -> uint {
	v := Validator{text = text}
	depth, peak: uint
	for v.pos < len(text) {
		c := text[v.pos]
		if c == '"' {
			if v_string(&v) != "" {
				break
			}
			continue
		}
		v.pos += 1
		switch c {
		case '[', '{':
			v_ws(&v)
			closer: u8 = ']' if c == '[' else '}'
			if !v_take(&v, closer) {
				depth += 1
				peak = max(peak, depth)
			}
		case ']', '}':
			if depth == 0 {
				return peak
			}
			depth -= 1
		}
	}
	return peak
}

// One bit per simultaneous frame, independent of the number of siblings.
frames_bytes_for :: proc(text: string) -> uint {
	return (max_frames(text) + 7) / 8
}

frames_push :: proc(f: ^Frames, object: bool) {
	mask := u8(1) << (f.depth & 7)
	if object {
		f.bits[f.depth >> 3] |= mask
	} else {
		f.bits[f.depth >> 3] &~= mask
	}
	f.depth += 1
}

// The innermost open container is an object. Requires depth > 0.
frames_top_is_object :: proc(f: ^Frames) -> bool {
	top := f.depth - 1
	return f.bits[top >> 3] & (u8(1) << (top & 7)) != 0
}

// One value followed only by JSON whitespace. The only allocation is the
// frame bit store of frames_bytes_for(text) bytes (none for scalar input), made
// once up front, so a failed allocation is reported before any parsing and the
// store is always released.
validate_json :: proc(text: string, allocator: runtime.Allocator) -> Diagnostic {
	v := Validator {
		text = text,
	}
	f: Frames
	if need := frames_bytes_for(text); need > 0 {
		err: runtime.Allocator_Error
		f.bits, err = make([]u8, int(need), allocator)
		if err != nil {
			return status_diag(.Out_Of_Memory)
		}
	}
	defer delete(f.bits, allocator)
	state := Parse_State.Value
	for {
		switch state {
		case .Value:
			v_ws(&v)
			c, has := v_peek(&v)
			if !has {
				return json_error(&v, MSG_VALUE)
			}
			msg := ""
			switch c {
			case '"':
				msg = v_string(&v)
				state = .After
			case '[':
				v.pos += 1
				v_ws(&v)
				if v_take(&v, ']') {
					state = .After
				} else {
					frames_push(&f, false)
				}
			case '{':
				v.pos += 1
				v_ws(&v)
				if v_take(&v, '}') {
					state = .After
				} else {
					frames_push(&f, true)
					state = .Key
				}
			case '-', '0' ..= '9':
				msg = v_number(&v)
				state = .After
			case 't':
				msg = v_literal(&v, "true")
				state = .After
			case 'f':
				msg = v_literal(&v, "false")
				state = .After
			case 'n':
				msg = v_literal(&v, "null")
				state = .After
			case:
				msg = MSG_VALUE
			}
			if msg != "" {
				return json_error(&v, msg)
			}
		case .Key:
			v_ws(&v)
			if msg := v_string(&v); msg != "" {
				return json_error(&v, msg)
			}
			v_ws(&v)
			if !v_take(&v, ':') {
				return json_error(&v, MSG_COLON)
			}
			state = .Value
		case .After:
			v_ws(&v)
			if f.depth == 0 {
				if v.pos != len(v.text) {
					return json_error(&v, MSG_TRAILING)
				}
				return Diagnostic{}
			}
			object := frames_top_is_object(&f)
			closer: u8 = '}' if object else ']'
			if v_take(&v, closer) {
				f.depth -= 1
			} else if v_take(&v, ',') {
				state = .Key if object else .Value
			} else {
				return json_error(&v, MSG_SEPARATOR)
			}
		}
	}
}
