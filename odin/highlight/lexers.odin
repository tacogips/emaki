package emaki_highlight

// Line tokenizers: exact ports of highlight/{rust,typescript,json,markdown}.rs.
// Syntax tests are ASCII byte tests. Unknown input consumes one full scalar.
// Every token endpoint is a scalar boundary of the (validated) input.

import "base:runtime"
import "core:unicode/utf8"

// tokenize_line tokenizes one UTF-8 row (without LF) for `lang` starting from
// `state` (a read-only borrow). The returned tokens and next state are
// independent owners allocated with `allocator`; release them with
// tokens_destroy and state_destroy. On error both results are zero owners.
tokenize_line :: proc(
	lang: Language_Id,
	text: string,
	state: Tokenizer_State,
	allocator := context.allocator,
) -> (
	tokens: [dynamic]Line_Token,
	next: Tokenizer_State,
	err: Error,
) {
	if !utf8.valid_string(text) {
		return nil, {}, .Invalid_Utf8
	}
	merr: runtime.Allocator_Error
	tokens, merr = make([dynamic]Line_Token, 0, 0, allocator)
	if merr != nil {
		return nil, {}, .Out_Of_Memory
	}
	switch lang {
	case .PlainText:
		next = Tokenizer_State{kind = .Plain}
	case .Json:
		next, err = lex_json(text, state, &tokens, allocator)
	case .Rust:
		depth: u32
		depth, err = lex_rust(text, state, &tokens)
		next = Tokenizer_State{kind = .BlockComment, depth = depth}
	case .Markdown:
		next, err = lex_markdown(text, state, &tokens)
	case .TypeScript:
		depth: u32
		depth, err = lex_ts(text, state, &tokens)
		next = Tokenizer_State{kind = .BlockComment, depth = depth}
	}
	if err != .None {
		tokens_destroy(&tokens)
		state_destroy(&next)
		return nil, {}, err
	}
	return tokens, next, .None
}

// ---------------------------------------------------------------------------
// Shared byte helpers

@(private)
is_ascii_ws :: #force_inline proc "contextless" (b: u8) -> bool {
	return b == ' ' || b == '\t' || b == '\n' || b == 0x0C || b == '\r'
}

@(private)
is_digit :: #force_inline proc "contextless" (b: u8) -> bool {
	return b >= '0' && b <= '9'
}

@(private)
is_alpha :: #force_inline proc "contextless" (b: u8) -> bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z')
}

@(private)
is_alnum :: #force_inline proc "contextless" (b: u8) -> bool {
	return is_digit(b) || is_alpha(b)
}

@(private)
is_upper :: #force_inline proc "contextless" (b: u8) -> bool {
	return b >= 'A' && b <= 'Z'
}

@(private)
push_token :: proc(tokens: ^[dynamic]Line_Token, from, to: int, tag: string) -> Error {
	_, err := append(tokens, Line_Token{uint(from), uint(to), tag})
	if err != nil {
		return .Out_Of_Memory
	}
	return .None
}

// Byte length of the scalar at text[i:] (at least 1).
@(private)
scalar_len :: proc(text: string, i: int) -> int {
	_, size := utf8.decode_rune_in_string(text[i:])
	return max(size, 1)
}

// Rust char::is_whitespace (Unicode White_Space).
@(private)
is_unicode_ws :: proc(r: rune) -> bool {
	switch r {
	case '\t' ..= '\r', ' ', 0x85, 0xA0, 0x1680, 0x2000 ..= 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
		return true
	}
	return false
}

// str::trim_start with Unicode whitespace.
@(private)
trim_start :: proc(s: string) -> string {
	i := 0
	for i < len(s) {
		r, size := utf8.decode_rune_in_string(s[i:])
		if !is_unicode_ws(r) {
			break
		}
		i += size
	}
	return s[i:]
}

@(private)
has_prefix :: proc(s, prefix: string) -> bool {
	return len(s) >= len(prefix) && s[:len(prefix)] == prefix
}

// Escape-aware quoted scan starting after the opening quote at i. Returns the
// new index and whether the closing quote was found.
@(private)
scan_quoted :: proc(text: string, start: int, quote: u8) -> (i: int, closed: bool) {
	i = start
	n := len(text)
	for i < n {
		c := text[i]
		if c == '\\' {
			i = min(i + 2, n)
		} else if c == quote {
			return i + 1, true
		} else {
			i += 1
		}
	}
	return i, false
}

// ---------------------------------------------------------------------------
// Rust

@(private)
is_rust_keyword :: proc(w: string) -> bool {
	switch w {
	case "as", "async", "await", "break", "const", "continue", "crate", "dyn", "else", "enum", "extern", "false",
	     "fn", "for", "if", "impl", "in", "let", "loop", "match", "mod", "move", "mut", "pub", "ref", "return",
	     "self", "Self", "static", "struct", "super", "trait", "true", "type", "unsafe", "use", "where", "while":
		return true
	}
	return false
}

@(private)
is_rust_primitive :: proc(w: string) -> bool {
	switch w {
	case "bool", "char", "str", "u8", "u16", "u32", "u64", "u128", "usize", "i8", "i16", "i32", "i64", "i128",
	     "isize", "f32", "f64":
		return true
	}
	return false
}

// Scans a Rust block comment body from i with nesting. Returns the new index.
@(private)
rust_comment_scan :: proc(text: string, start: int, depth: ^u32) -> (i: int, err: Error) {
	i = start
	n := len(text)
	for i < n && depth^ > 0 {
		if i + 1 < n && text[i] == '/' && text[i + 1] == '*' {
			if depth^ == max(u32) {
				return i, .Overflow
			}
			depth^ += 1
			i += 2
		} else if i + 1 < n && text[i] == '*' && text[i + 1] == '/' {
			depth^ -= 1
			i += 2
		} else {
			i += 1
		}
	}
	return i, .None
}

@(private)
lex_rust :: proc(text: string, state: Tokenizer_State, out: ^[dynamic]Line_Token) -> (depth: u32, err: Error) {
	depth = state.depth if state.kind == .BlockComment else 0
	n := len(text)
	i := 0
	for i < n {
		if depth > 0 {
			from := i
			i = rust_comment_scan(text, i, &depth) or_return
			push_token(out, from, i, TAG_COMMENT) or_return
			continue
		}
		b := text[i]
		if is_ascii_ws(b) {
			i += 1
			continue
		}
		from := i
		if i + 1 < n && b == '/' && text[i + 1] == '/' {
			push_token(out, from, n, TAG_COMMENT) or_return
			break
		}
		if i + 1 < n && b == '/' && text[i + 1] == '*' {
			depth = 1
			i += 2
			i = rust_comment_scan(text, i, &depth) or_return
			push_token(out, from, i, TAG_COMMENT) or_return
			continue
		}
		if b == '"' {
			i, _ = scan_quoted(text, i + 1, '"')
			push_token(out, from, i, TAG_STRING) or_return
			continue
		}
		if b == '#' && i + 1 < n && (text[i + 1] == '[' || text[i + 1] == '!') {
			push_token(out, from, n, TAG_META) or_return
			break
		}
		if is_digit(b) {
			for i < n && (is_alnum(text[i]) || text[i] == '_' || text[i] == '.') {
				i += 1
			}
			push_token(out, from, i, TAG_NUMBER) or_return
			continue
		}
		if is_alpha(b) || b == '_' {
			for i < n && (is_alnum(text[i]) || text[i] == '_') {
				i += 1
			}
			word := text[from:i]
			tag: string
			if is_rust_keyword(word) {
				tag = TAG_KEYWORD
			} else if is_rust_primitive(word) || is_upper(word[0]) {
				tag = TAG_TYPE
			} else if i < n && text[i] == '!' {
				i += 1
				tag = TAG_FUNCTION
			} else if i < n && text[i] == '(' {
				tag = TAG_FUNCTION
			} else {
				tag = TAG_VARIABLE
			}
			push_token(out, from, i, tag) or_return
			continue
		}
		switch b {
		case '(', ')', '{', '}', '[', ']', ',', ';', ':', '.':
			i += 1
			push_token(out, from, i, TAG_PUNCTUATION) or_return
		case:
			i += scalar_len(text, i)
			push_token(out, from, i, TAG_OPERATOR) or_return
		}
	}
	return depth, .None
}

// ---------------------------------------------------------------------------
// TypeScript

@(private)
is_ts_keyword :: proc(w: string) -> bool {
	switch w {
	case "async", "await", "break", "case", "catch", "class", "const", "continue", "default", "else", "enum",
	     "export", "extends", "false", "finally", "for", "from", "function", "if", "implements", "import", "in",
	     "interface", "let", "new", "null", "of", "private", "public", "readonly", "return", "static", "switch",
	     "this", "throw", "true", "try", "type", "typeof", "undefined", "var", "void", "while":
		return true
	}
	return false
}

// TypeScript comments stop at the first */ and reset depth to zero.
@(private)
ts_comment_scan :: proc(text: string, start: int, depth: ^u32) -> int {
	i := start
	n := len(text)
	for i < n {
		if i + 1 < n && text[i] == '*' && text[i + 1] == '/' {
			depth^ = 0
			return i + 2
		}
		i += 1
	}
	return i
}

@(private)
lex_ts :: proc(text: string, state: Tokenizer_State, out: ^[dynamic]Line_Token) -> (depth: u32, err: Error) {
	depth = state.depth if state.kind == .BlockComment else 0
	n := len(text)
	i := 0
	for i < n {
		if depth > 0 {
			from := i
			i = ts_comment_scan(text, i, &depth)
			push_token(out, from, i, TAG_COMMENT) or_return
			continue
		}
		b := text[i]
		if is_ascii_ws(b) {
			i += 1
			continue
		}
		from := i
		if i + 1 < n && b == '/' && text[i + 1] == '/' {
			push_token(out, from, n, TAG_COMMENT) or_return
			break
		}
		if i + 1 < n && b == '/' && text[i + 1] == '*' {
			depth = 1
			i += 2
			i = ts_comment_scan(text, i, &depth)
			push_token(out, from, i, TAG_COMMENT) or_return
			continue
		}
		if b == '"' || b == '\'' || b == '`' {
			i, _ = scan_quoted(text, i + 1, b)
			push_token(out, from, i, TAG_STRING) or_return
			continue
		}
		if is_digit(b) {
			for i < n && (is_alnum(text[i]) || text[i] == '_' || text[i] == '.') {
				i += 1
			}
			push_token(out, from, i, TAG_NUMBER) or_return
			continue
		}
		if is_alpha(b) || b == '_' || b == '$' {
			for i < n && (is_alnum(text[i]) || text[i] == '_' || text[i] == '$') {
				i += 1
			}
			word := text[from:i]
			tag: string
			if is_ts_keyword(word) {
				tag = TAG_KEYWORD
			} else if is_upper(word[0]) {
				tag = TAG_TYPE
			} else if i < n && text[i] == '(' {
				tag = TAG_FUNCTION
			} else {
				tag = TAG_VARIABLE
			}
			push_token(out, from, i, tag) or_return
			continue
		}
		i += scalar_len(text, i)
		push_token(out, from, i, TAG_PUNCTUATION) or_return
	}
	return depth, .None
}

// ---------------------------------------------------------------------------
// Markdown

@(private)
lex_markdown :: proc(
	text: string,
	state: Tokenizer_State,
	out: ^[dynamic]Line_Token,
) -> (
	next: Tokenizer_State,
	err: Error,
) {
	in_fence := state.in_fence if state.kind == .MarkdownFence else false
	trimmed := trim_start(text)
	if has_prefix(trimmed, "```") {
		in_fence = !in_fence
		push_token(out, 0, len(text), TAG_META) or_return
		return Tokenizer_State{kind = .MarkdownFence, in_fence = in_fence}, .None
	}
	if in_fence {
		push_token(out, 0, len(text), TAG_STRING) or_return
		return Tokenizer_State{kind = .MarkdownFence, in_fence = true}, .None
	}
	if has_prefix(trimmed, "#") {
		push_token(out, 0, len(text), TAG_HEADING) or_return
	} else if has_prefix(trimmed, ">") {
		push_token(out, 0, len(text), TAG_COMMENT) or_return
	}
	return Tokenizer_State{kind = .MarkdownFence, in_fence = false}, .None
}

// ---------------------------------------------------------------------------
// JSON

@(private)
json_literal_len :: proc(rest: string, lit: string) -> int {
	if !has_prefix(rest, lit) {
		return 0
	}
	if len(rest) > len(lit) {
		c := rest[len(lit)]
		if is_alnum(c) || c == '_' {
			return 0
		}
	}
	return len(lit)
}

// Length of a JSON number prefix of s, or 0 if none.
@(private)
json_number_len :: proc(s: string) -> int {
	n := len(s)
	i := 0
	if i < n && s[i] == '-' {
		i += 1
	}
	if i >= n || !is_digit(s[i]) {
		return 0
	}
	if s[i] == '0' {
		i += 1
	} else {
		for i < n && is_digit(s[i]) {
			i += 1
		}
	}
	if i < n && s[i] == '.' {
		dot := i
		i += 1
		if i < n && is_digit(s[i]) {
			for i < n && is_digit(s[i]) {
				i += 1
			}
		} else {
			i = dot
		}
	}
	if i < n && (s[i] == 'e' || s[i] == 'E') {
		exp := i
		i += 1
		if i < n && (s[i] == '+' || s[i] == '-') {
			i += 1
		}
		if i < n && is_digit(s[i]) {
			for i < n && is_digit(s[i]) {
				i += 1
			}
		} else {
			i = exp
		}
	}
	return i
}

@(private)
lex_json :: proc(
	text: string,
	state: Tokenizer_State,
	out: ^[dynamic]Line_Token,
	allocator: runtime.Allocator,
) -> (
	next: Tokenizer_State,
	err: Error,
) {
	// The working stack always carries `allocator`, even when empty.
	seed: []u8
	if state.kind == .Json {
		seed = state.stack[:]
	}
	stack, merr := make([dynamic]u8, 0, len(seed), allocator)
	if merr != nil {
		return {}, .Out_Of_Memory
	}
	defer if err != .None {delete(stack)}
	append(&stack, ..seed)
	expect_key := state.expect_key if state.kind == .Json else false

	n := len(text)
	i := 0
	for i < n {
		b := text[i]
		if is_ascii_ws(b) {
			i += 1
			continue
		}
		from := i
		if b == '"' {
			closed: bool
			i, closed = scan_quoted(text, i + 1, '"')
			if !closed {
				push_token(out, from, i, TAG_JSON_STRING) or_return
				// Discard every state change made on this row.
				delete(stack)
				stack = nil
				return state_clone(state, allocator)
			}
			rest := trim_start(text[i:])
			is_key := expect_key && has_prefix(rest, ":")
			push_token(out, from, i, TAG_JSON_KEY if is_key else TAG_JSON_STRING) or_return
			if !is_key {
				expect_key = false
			}
			continue
		}
		switch b {
		case '{', '}', '[', ']', ':', ',':
			i += 1
			push_token(out, from, i, TAG_JSON_PUNCT) or_return
			switch b {
			case '{':
				_, aerr := append(&stack, '{')
				if aerr != nil {
					return {}, .Out_Of_Memory
				}
				expect_key = true
			case '[':
				_, aerr := append(&stack, '[')
				if aerr != nil {
					return {}, .Out_Of_Memory
				}
				expect_key = false
			case '}', ']':
				if len(stack) > 0 {
					_ = pop(&stack)
				}
				expect_key = false
			case ',':
				expect_key = len(stack) > 0 && stack[len(stack) - 1] == '{'
			case:
				expect_key = false
			}
			continue
		}
		rest := text[i:]
		if true_len := json_literal_len(rest, "true"); true_len > 0 {
			i += true_len
			push_token(out, from, i, TAG_JSON_BOOL) or_return
			expect_key = false
		} else if false_len := json_literal_len(rest, "false"); false_len > 0 {
			i += false_len
			push_token(out, from, i, TAG_JSON_BOOL) or_return
			expect_key = false
		} else if null_len := json_literal_len(rest, "null"); null_len > 0 {
			i += null_len
			push_token(out, from, i, TAG_JSON_NULL) or_return
			expect_key = false
		} else if num_len := json_number_len(rest); num_len > 0 {
			i += num_len
			push_token(out, from, i, TAG_JSON_NUMBER) or_return
			expect_key = false
		} else {
			i += scalar_len(text, i)
			push_token(out, from, i, TAG_JSON_INVALID) or_return
		}
	}
	return Tokenizer_State{kind = .Json, stack = stack, expect_key = expect_key}, .None
}
