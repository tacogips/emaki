#+test
package emaki_highlight

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import document "../document"

// ---------------------------------------------------------------------------
// Helpers

@(private = "file")
begin_track :: proc(tr: ^mem.Tracking_Allocator) -> mem.Allocator {
	mem.tracking_allocator_init(tr, context.allocator)
	return mem.tracking_allocator(tr)
}

@(private = "file")
end_track :: proc(t: ^testing.T, tr: ^mem.Tracking_Allocator, loc := #caller_location) {
	testing.expectf(t, len(tr.allocation_map) == 0, "%d leaked allocations", len(tr.allocation_map), loc = loc)
	testing.expectf(t, len(tr.bad_free_array) == 0, "%d bad frees", len(tr.bad_free_array), loc = loc)
	mem.tracking_allocator_destroy(tr)
}

// Fails the fail_at-th (1-based) allocating call.
@(private = "file")
Fail_Alloc :: struct {
	backing: mem.Allocator,
	calls:   int,
	fail_at: int,
	failed:  bool,
}

@(private = "file")
fail_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	f := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.calls += 1
		if f.calls == f.fail_at {
			f.failed = true
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(private = "file")
fmt_tokens :: proc(tokens: []Line_Token) -> string {
	sb := strings.builder_make(context.temp_allocator)
	for tk, i in tokens {
		if i > 0 {
			strings.write_byte(&sb, ' ')
		}
		fmt.sbprintf(&sb, "%d:%d:%s", tk.from, tk.to, tk.tag)
	}
	return strings.to_string(sb)
}

// Lex one row from the language's start state and compare the formatted tokens.
@(private = "file")
lex_start :: proc(t: ^testing.T, lang: Language_Id, text, want: string, loc := #caller_location) {
	start := start_state(lang)
	next := lex_check(t, lang, text, start, want, loc)
	state_destroy(&next)
}

@(private = "file")
lex_check :: proc(
	t: ^testing.T,
	lang: Language_Id,
	text: string,
	state: Tokenizer_State,
	want: string,
	loc := #caller_location,
) -> Tokenizer_State {
	tokens, next, err := tokenize_line(lang, text, state)
	defer tokens_destroy(&tokens)
	testing.expect_value(t, err, Error.None, loc = loc)
	testing.expect_value(t, fmt_tokens(tokens[:]), want, loc = loc)
	return next
}

@(private = "file")
make_doc :: proc(t: ^testing.T, text: string, allocator := context.allocator) -> document.Document {
	doc: document.Document
	err := document.document_init(&doc, text, allocator)
	testing.expect_value(t, err, document.Error.None)
	return doc
}

@(private = "file")
make_hl :: proc(
	t: ^testing.T,
	lang: Language_Id,
	options := DEFAULT_OPTIONS,
	allocator := context.allocator,
) -> Highlighter {
	h: Highlighter
	err := highlighter_init(&h, lang, options, allocator)
	testing.expect_value(t, err, Error.None)
	return h
}

// Uncached from-scratch reference: rows[i] are the tokens of row i and
// states[i] the exact state entering row i (states[N] after the last row).
@(private = "file")
Full :: struct {
	rows:   [dynamic][dynamic]Line_Token,
	states: [dynamic]Tokenizer_State,
}

@(private = "file")
full_make :: proc(t: ^testing.T, doc: ^document.Document, lang: Language_Id) -> Full {
	f: Full
	n := document.document_line_count(doc)
	append(&f.states, start_state(lang))
	for i in 0 ..< n {
		tokens, next, err := tokenize_line(lang, document.document_line_text(doc, i), f.states[i])
		testing.expect_value(t, err, Error.None)
		append(&f.rows, tokens)
		append(&f.states, next)
	}
	return f
}

@(private = "file")
full_destroy :: proc(f: ^Full) {
	for &r in f.rows {
		tokens_destroy(&r)
	}
	for &s in f.states {
		state_destroy(&s)
	}
	delete(f.rows)
	delete(f.states)
	f^ = {}
}

@(private = "file")
is_boundary :: proc(row: string, off: uint) -> bool {
	return off == uint(len(row)) || (off < uint(len(row)) && (row[off] & 0xC0) != 0x80)
}

@(private = "file")
tokens_equal :: proc(a, b: []Line_Token) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(private = "file")
batch_equals_full :: proc(batch: ^Batch, f: ^Full) -> bool {
	rows := uint(len(batch.offsets)) - 1
	for i in 0 ..< rows {
		if !tokens_equal(batch_line(batch, i), f.rows[batch.first + i][:]) {
			return false
		}
	}
	return true
}

// Request [from, to), catching up between approximate answers (Rust `converge`).
@(private = "file")
converge :: proc(
	t: ^testing.T,
	h: ^Highlighter,
	doc: ^document.Document,
	from, to: uint,
	limit := 100,
) -> (
	batch: Batch,
	ok: bool,
) {
	for _ in 0 ..< limit {
		b, err := tokens_for_lines(h, doc, from, to)
		testing.expect_value(t, err, Error.None)
		if err != .None {
			return {}, false
		}
		if !b.approximate {
			return b, true
		}
		batch_destroy(&b)
		_, cerr := catch_up(h, doc)
		testing.expect_value(t, cerr, Error.None)
	}
	return {}, false
}

@(private = "file")
apply :: proc(t: ^testing.T, h: ^Highlighter, doc: ^document.Document, from, to: uint, insert: string) -> bool {
	edit := document.edit_make(from, to, insert)
	info := edit_prepare(doc, edit)
	applied, err := document.document_apply_edit(doc, edit)
	testing.expect_value(t, err, document.Error.None)
	testing.expect(t, applied)
	if !applied {
		return false
	}
	testing.expect_value(t, invalidate_after_edit(h, doc, info), Error.None)
	return true
}

@(private = "file")
repeat_rows :: proc(row: string, count: int) -> string {
	sb := strings.builder_make(context.temp_allocator)
	for i in 0 ..< count {
		if i > 0 {
			strings.write_byte(&sb, '\n')
		}
		strings.write_string(&sb, row)
	}
	return strings.to_string(sb)
}

// ---------------------------------------------------------------------------
// Language selection

@(test)
test_language_from_filename :: proc(t: ^testing.T) {
	Case :: struct {
		name: string,
		want: Language_Id,
	}
	cases := []Case {
		{"a.json", .Json},
		{"A.JSON", .Json},
		{".json", .Json},
		{"tsconfig.JsonC", .Json},
		{"a.rs", .Rust},
		{"src/Main.RS", .Rust},
		{"rs", .PlainText},
		{".rs", .Rust},
		{"a.rs ", .PlainText},
		{"a.rs.bak", .PlainText},
		{"a.md", .Markdown},
		{"README.MARKDOWN", .Markdown},
		{"x.mdown", .Markdown},
		{"a.ts", .TypeScript},
		{"a.TSX", .TypeScript},
		{"dir.d/a.js", .TypeScript},
		{"a.jsx", .TypeScript},
		{"a.mjs", .TypeScript},
		{"a.cjs", .TypeScript},
		{"", .PlainText},
		{"notes.txt", .PlainText},
		{"json", .PlainText},
		{"a.jsons", .PlainText},
		{"a.é", .PlainText},
	}
	for c in cases {
		testing.expect_value(t, language_from_filename(c.name), c.want)
	}
	names := [Language_Id]string {
		.PlainText  = "plaintext",
		.Json       = "json",
		.Rust       = "rust",
		.Markdown   = "markdown",
		.TypeScript = "typescript",
	}
	for lang in Language_Id {
		testing.expect_value(t, language_name(lang), names[lang])
	}
}

@(test)
test_start_state_has_no_allocation :: proc(t: ^testing.T) {
	for lang in Language_Id {
		s := start_state(lang)
		testing.expect(t, s.stack == nil)
		testing.expect_value(t, s.depth, u32(0))
		testing.expect(t, !s.expect_key && !s.in_fence)
	}
	testing.expect_value(t, start_state(.PlainText).kind, State_Kind.Plain)
	testing.expect_value(t, start_state(.Json).kind, State_Kind.Json)
	testing.expect_value(t, start_state(.Rust).kind, State_Kind.BlockComment)
	testing.expect_value(t, start_state(.TypeScript).kind, State_Kind.BlockComment)
	testing.expect_value(t, start_state(.Markdown).kind, State_Kind.MarkdownFence)
}

// ---------------------------------------------------------------------------
// Lexers

@(test)
test_plaintext_has_no_tokens :: proc(t: ^testing.T) {
	lex_start(t, .PlainText, "fn /* \"x\" {}", "")
	// Any input state yields Plain.
	st := Tokenizer_State {
		kind = .BlockComment,
		depth = 3,
	}
	next := lex_check(t, .PlainText, "x", st, "")
	testing.expect_value(t, next.kind, State_Kind.Plain)
	testing.expect_value(t, next.depth, u32(0))
}

@(test)
test_rust_basic_tokens :: proc(t: ^testing.T) {
	lex_start(
		t,
		.Rust,
		"fn main() { let x = 1; }",
		"0:2:keyword 3:7:function 7:8:punctuation 8:9:punctuation 10:11:punctuation 12:15:keyword 16:17:variable 18:19:operator 20:21:number 21:22:punctuation 23:24:punctuation",
	)
	lex_start(t, .Rust, "Self u32 Foo( foo! _ foo", "0:4:keyword 5:8:type 9:12:type 12:13:punctuation 14:18:function 19:20:variable 21:24:variable")
	lex_start(t, .Rust, "println!(x)", "0:8:function 8:9:punctuation 9:10:variable 10:11:punctuation")
	lex_start(t, .Rust, "#[derive(Debug)] // x", "0:21:meta")
	lex_start(t, .Rust, "#![allow]", "0:9:meta")
	lex_start(t, .Rust, "#x", "0:1:operator 1:2:variable")
	lex_start(t, .Rust, "1_000.5f64+0x1F", "0:10:number 10:11:operator 11:15:number")
	lex_start(t, .Rust, "a // c /* d", "0:1:variable 2:11:comment")
}

@(test)
test_rust_strings_and_escapes :: proc(t: ^testing.T) {
	lex_start(t, .Rust, `"a\"b" x`, "0:6:string 7:8:variable")
	lex_start(t, .Rust, `"ab\`, "0:4:string")
	lex_start(t, .Rust, `"/* not a comment */" y`, "0:21:string 22:23:variable")
	lex_start(t, .Rust, `'a'`, "0:1:operator 1:2:variable 2:3:operator")
	// Backslash skips one byte; skipped bytes may begin a scalar.
	lex_start(t, .Rust, "\"\\é\" z", "0:5:string 6:7:variable")
}

@(test)
test_rust_nested_block_comments :: proc(t: ^testing.T) {
	s := start_state(.Rust)
	s1 := lex_check(t, .Rust, "/* a /* b */ c */ x", s, "0:17:comment 18:19:variable")
	testing.expect_value(t, s1.depth, u32(0))
	s2 := lex_check(t, .Rust, "/* /* /", s, "0:7:comment")
	testing.expect_value(t, s2.depth, u32(2))
	// Resume at positive depth before whitespace; empty rows emit nothing.
	s3 := lex_check(t, .Rust, "  */ /* x", s2, "0:9:comment")
	testing.expect_value(t, s3.depth, u32(2))
	s4 := lex_check(t, .Rust, "", s3, "")
	testing.expect_value(t, s4.depth, u32(2))
	s5 := lex_check(t, .Rust, "*/*/ done", s4, "0:4:comment 5:9:variable")
	testing.expect_value(t, s5.depth, u32(0))
	// `/*/` opens; it does not close itself.
	s6 := lex_check(t, .Rust, "/*/ x", s, "0:5:comment")
	testing.expect_value(t, s6.depth, u32(1))
	for st in ([]^Tokenizer_State{&s1, &s2, &s3, &s4, &s5, &s6}) {
		state_destroy(st)
	}
}

// Pinned fixture test/fixtures/languages/rust.rs carries an attribute and a
// four-line block comment with a nested comment. State threads across rows.
// A row resumed inside a comment starts the comment token at column 0.
@(test)
test_rust_fixture_attribute_and_nested_comment_rows :: proc(t: ^testing.T) {
	s0 := start_state(.Rust)
	s1 := lex_check(t, .Rust, "#[derive(Debug)]", s0, "0:16:meta")
	testing.expect_value(t, s1.depth, u32(0))
	s2 := lex_check(t, .Rust, "    /* outer comment", s1, "4:20:comment")
	testing.expect_value(t, s2.depth, u32(1))
	s3 := lex_check(t, .Rust, "       /* nested inner comment */", s2, "0:33:comment")
	testing.expect_value(t, s3.depth, u32(1))
	s4 := lex_check(t, .Rust, "       still inside outer", s3, "0:25:comment")
	testing.expect_value(t, s4.depth, u32(1))
	s5 := lex_check(t, .Rust, "       and ends here */", s4, "0:23:comment")
	testing.expect_value(t, s5.depth, u32(0))
	for st in ([]^Tokenizer_State{&s1, &s2, &s3, &s4, &s5}) {
		state_destroy(st)
	}
}

@(test)
test_rust_depth_overflow :: proc(t: ^testing.T) {
	st := Tokenizer_State {
		kind = .BlockComment,
		depth = max(u32),
	}
	tokens, next, err := tokenize_line(.Rust, "/*", st)
	testing.expect_value(t, err, Error.Overflow)
	testing.expect(t, tokens == nil && next.stack == nil && next.kind == .Plain)
	// Closing is fine at the maximum depth.
	tokens2, next2, err2 := tokenize_line(.Rust, "*/", st)
	defer tokens_destroy(&tokens2)
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, next2.depth, max(u32) - 1)
}

@(test)
test_typescript_tokens :: proc(t: ^testing.T) {
	lex_start(
		t,
		.TypeScript,
		"const $x = `a${b}c`;",
		"0:5:keyword 6:8:variable 9:10:punctuation 11:19:string 19:20:punctuation",
	)
	lex_start(t, .TypeScript, "Foo foo( from of x_1", "0:3:type 4:7:function 7:8:punctuation 9:13:keyword 14:16:keyword 17:20:variable")
	lex_start(t, .TypeScript, `'a\'b' "c" `, "0:6:string 7:10:string")
	lex_start(t, .TypeScript, "`abc", "0:4:string") // no template carry
	lex_start(t, .TypeScript, "#[x] // y", "0:1:punctuation 1:2:punctuation 2:3:variable 3:4:punctuation 5:9:comment")
	lex_start(t, .TypeScript, "a! b?", "0:1:variable 1:2:punctuation 3:4:variable 4:5:punctuation")
	lex_start(t, .TypeScript, "1.5e3_x", "0:7:number")
}

@(test)
test_typescript_comment_first_closure :: proc(t: ^testing.T) {
	s := start_state(.TypeScript)
	s1 := lex_check(t, .TypeScript, "/* a /* b */ c */", s, "0:12:comment 13:14:variable 15:16:punctuation 16:17:punctuation")
	testing.expect_value(t, s1.depth, u32(0))
	s2 := lex_check(t, .TypeScript, "/* open", s, "0:7:comment")
	testing.expect_value(t, s2.depth, u32(1))
	s3 := lex_check(t, .TypeScript, "x */ y", s2, "0:4:comment 5:6:variable")
	testing.expect_value(t, s3.depth, u32(0))
	// Input depth > 1 keeps its value until the first closure.
	deep := Tokenizer_State {
		kind = .BlockComment,
		depth = 5,
	}
	s4 := lex_check(t, .TypeScript, "no close", deep, "0:8:comment")
	testing.expect_value(t, s4.depth, u32(5))
	for st in ([]^Tokenizer_State{&s1, &s2, &s3, &s4}) {
		state_destroy(st)
	}
}

@(test)
test_markdown_tokens :: proc(t: ^testing.T) {
	s := start_state(.Markdown)
	s1 := lex_check(t, .Markdown, "  ```rust trailing", s, "0:18:meta")
	testing.expect(t, s1.in_fence)
	s2 := lex_check(t, .Markdown, "let x = 1; # not heading", s1, "0:24:string")
	testing.expect(t, s2.in_fence)
	s3 := lex_check(t, .Markdown, "", s2, "0:0:string") // deliberate zero-width token
	testing.expect(t, s3.in_fence)
	s4 := lex_check(t, .Markdown, "````", s3, "0:4:meta")
	testing.expect(t, !s4.in_fence)
	s5 := lex_check(t, .Markdown, "# Title", s4, "0:7:heading")
	s6 := lex_check(t, .Markdown, "> quote", s5, "0:7:comment")
	s7 := lex_check(t, .Markdown, "plain text", s6, "")
	s8 := lex_check(t, .Markdown, "\u00a0\u3000# Unicode trim", s7, "0:19:heading")
	s9 := lex_check(t, .Markdown, "\u2003```\r", s8, "0:7:meta")
	testing.expect(t, s9.in_fence)
	// Mismatched kind uses mode defaults.
	other := Tokenizer_State {
		kind = .BlockComment,
		depth = 2,
	}
	s10 := lex_check(t, .Markdown, "x", other, "")
	testing.expect(t, s10.kind == .MarkdownFence && !s10.in_fence && s10.depth == 0)
	for st in ([]^Tokenizer_State{&s1, &s2, &s3, &s4, &s5, &s6, &s7, &s8, &s9, &s10}) {
		state_destroy(st)
	}
}

@(test)
test_json_structure_and_keys :: proc(t: ^testing.T) {
	s := start_state(.Json)
	s1 := lex_check(
		t,
		.Json,
		`{"a": [1, true, null, "s"], "b": -0}`,
		s,
		"0:1:json-punct 1:4:json-key 4:5:json-punct 6:7:json-punct 7:8:json-number 8:9:json-punct 10:14:json-bool 14:15:json-punct 16:20:json-null 20:21:json-punct 22:25:json-string 25:26:json-punct 26:27:json-punct 28:31:json-key 31:32:json-punct 33:35:json-number 35:36:json-punct",
	)
	testing.expect(t, len(s1.stack) == 0 && !s1.expect_key && s1.kind == .Json)

	// Key context survives rows; Unicode whitespace before the colon counts.
	s2 := lex_check(t, .Json, "{", s, "0:1:json-punct")
	testing.expect(t, string(s2.stack[:]) == "{" && s2.expect_key)
	s3 := lex_check(t, .Json, "\"k\"\u00a0:", s2, "0:3:json-key 3:5:json-invalid 5:6:json-punct")
	// A string that is not followed by a colon is a value and clears the key.
	s4 := lex_check(t, .Json, `"v" "k":`, s2, "0:3:json-string 4:7:json-string 7:8:json-punct")
	testing.expect(t, !s4.expect_key)
	// Comma re-arms key expectation only inside an object.
	s5 := lex_check(t, .Json, `[1, "a":`, s, "0:1:json-punct 1:2:json-number 2:3:json-punct 4:7:json-string 7:8:json-punct")
	testing.expect(t, string(s5.stack[:]) == "[" && !s5.expect_key)
	s6 := lex_check(t, .Json, `{"a":1, "b":2`, s, "0:1:json-punct 1:4:json-key 4:5:json-punct 5:6:json-number 6:7:json-punct 8:11:json-key 11:12:json-punct 12:13:json-number")
	testing.expect(t, string(s6.stack[:]) == "{" && !s6.expect_key)
	// Either closer pops, regardless of kind.
	s7 := lex_check(t, .Json, "{]", s, "0:1:json-punct 1:2:json-punct")
	testing.expect(t, len(s7.stack) == 0 && !s7.expect_key)
	s8 := lex_check(t, .Json, "]]", s, "0:1:json-punct 1:2:json-punct")
	testing.expect(t, len(s8.stack) == 0)
	for st in ([]^Tokenizer_State{&s1, &s2, &s3, &s4, &s5, &s6, &s7, &s8}) {
		state_destroy(st)
	}
}

@(test)
test_json_strings_and_rollback :: proc(t: ^testing.T) {
	lex_start(t, .Json, `"a\"b" "a\/b" "\u00e9"`, "0:6:json-string 7:13:json-string 14:22:json-string")
	// An unterminated string rolls back every state change on the row.
	s := start_state(.Json)
	s1 := lex_check(t, .Json, `{ [ "k": "abc\"`, s, "0:1:json-punct 2:3:json-punct 4:7:json-string 7:8:json-punct 9:15:json-string")
	testing.expect(t, state_equal(s1, s))
	// The rollback keeps the original non-JSON input even for a mismatched kind.
	other := Tokenizer_State {
		kind = .Plain,
	}
	s2 := lex_check(t, .Json, `{ "open`, other, "0:1:json-punct 2:7:json-string")
	testing.expect_value(t, s2.kind, State_Kind.Plain)
	// Rolling back from a non-empty stack returns an independent owner.
	st3 := lex_check(t, .Json, "[{", s, "0:1:json-punct 1:2:json-punct")
	s4 := lex_check(t, .Json, `"x`, st3, "0:2:json-string")
	testing.expect(t, state_equal(s4, st3))
	testing.expect(t, raw_data(s4.stack) != raw_data(st3.stack))
	for st in ([]^Tokenizer_State{&s1, &s2, &st3, &s4}) {
		state_destroy(st)
	}
}

@(test)
test_json_literals_numbers_and_invalid :: proc(t: ^testing.T) {
	lex_start(t, .Json, "-0", "0:2:json-number")
	lex_start(t, .Json, "01", "0:1:json-number 1:2:json-number")
	lex_start(t, .Json, "1.", "0:1:json-number 1:2:json-invalid")
	lex_start(t, .Json, "1.5", "0:3:json-number")
	lex_start(t, .Json, "1e+", "0:1:json-number 1:2:json-invalid 2:3:json-invalid")
	lex_start(t, .Json, "1e5", "0:3:json-number")
	lex_start(t, .Json, "-2.3E-4", "0:7:json-number")
	lex_start(t, .Json, "12abc", "0:2:json-number 2:3:json-invalid 3:4:json-invalid 4:5:json-invalid")
	lex_start(t, .Json, "-", "0:1:json-invalid")
	lex_start(t, .Json, "trueX", "0:1:json-invalid 1:2:json-invalid 2:3:json-invalid 3:4:json-invalid 4:5:json-invalid")
	lex_start(t, .Json, "null_", "0:1:json-invalid 1:2:json-invalid 2:3:json-invalid 3:4:json-invalid 4:5:json-invalid")
	lex_start(t, .Json, "true,false", "0:4:json-bool 4:5:json-punct 5:10:json-bool")
	lex_start(t, .Json, "é😀", "0:2:json-invalid 2:6:json-invalid")
	lex_start(t, .Json, "\x00", "0:1:json-invalid")
	lex_start(t, .Json, " \t\r\x0c ", "")
}

@(test)
test_tokenize_rejects_invalid_utf8 :: proc(t: ^testing.T) {
	for lang in Language_Id {
		tokens, next, err := tokenize_line(lang, "a\xffb", start_state(lang))
		testing.expect_value(t, err, Error.Invalid_Utf8)
		testing.expect(t, tokens == nil && state_equal(next, Tokenizer_State{}))
	}
}

@(test)
test_tokenize_ownership_and_leaks :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	for lang in Language_Id {
		tokens, next, err := tokenize_line(lang, "{\"a\": [ /* x */ \"y\" ```, ", start_state(lang), a)
		testing.expect_value(t, err, Error.None)
		tokens_destroy(&tokens)
		state_destroy(&next)
		testing.expect(t, tokens == nil)
		testing.expect(t, state_equal(next, Tokenizer_State{}))
	}
	// Empty results are destroyable and unchanged input stack is cloned.
	in_state := Tokenizer_State {
		kind = .Json,
	}
	append(&in_state.stack, '{')
	defer state_destroy(&in_state)
	tokens, next, err := tokenize_line(.Json, "", in_state, a)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, state_equal(next, in_state))
	testing.expect(t, raw_data(next.stack) != raw_data(in_state.stack))
	tokens_destroy(&tokens)
	state_destroy(&next)
}

@(test)
test_tokenize_allocation_failures :: proc(t: ^testing.T) {
	for n in 1 ..= 40 {
		tr: mem.Tracking_Allocator
		backing := begin_track(&tr)
		f := Fail_Alloc {
			backing = backing,
			fail_at = n,
		}
		a := mem.Allocator {
			procedure = fail_alloc_proc,
			data      = &f,
		}
		in_state := Tokenizer_State {
			kind = .Json,
		}
		append(&in_state.stack, '{', '[')
		tokens, next, err := tokenize_line(.Json, `{"a": [1, 2, 3], "b": true, "c": null, "d": "x"}`, in_state, a)
		if err == .None {
			tokens_destroy(&tokens)
			state_destroy(&next)
		} else {
			testing.expect_value(t, err, Error.Out_Of_Memory)
			testing.expect(t, tokens == nil && state_equal(next, Tokenizer_State{}))
		}
		delete(in_state.stack)
		end_track(t, &tr)
		if !f.failed {
			break
		}
	}
}

// ---------------------------------------------------------------------------
// Incremental highlighter: ported Rust tests

@(test)
test_rust_block_comment_across_lines :: proc(t: ^testing.T) {
	doc := make_doc(t, "/* start\n   middle\n*/ fn main() {}")
	defer document.document_destroy(&doc)
	h := make_hl(t, .Rust)
	defer highlighter_destroy(&h)
	batch, err := tokens_for_lines(&h, &doc, 0, 3)
	defer batch_destroy(&batch)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !batch.approximate)
	r0, r1, r2 := batch_line(&batch, 0), batch_line(&batch, 1), batch_line(&batch, 2)
	testing.expect_value(t, r0[0].tag, TAG_COMMENT)
	testing.expect_value(t, r1[0].tag, TAG_COMMENT)
	testing.expect_value(t, r2[0].tag, TAG_COMMENT)
	testing.expect_value(t, r2[1].tag, TAG_KEYWORD)
}

@(test)
test_incremental_matches_full_tokenization :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := make_doc(t, "{\n  \"hello\": true,\n  \"count\": 42\n}", a)
	defer document.document_destroy(&doc)
	h := make_hl(t, .Json, DEFAULT_OPTIONS, a)
	defer highlighter_destroy(&h)
	batch, err := tokens_for_lines(&h, &doc, 0, document.document_line_count(&doc), a)
	defer batch_destroy(&batch)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !batch.approximate)
	f := full_make(t, &doc, .Json)
	defer full_destroy(&f)
	testing.expect_value(t, len(batch.offsets), 5)
	testing.expect(t, batch_equals_full(&batch, &f))
	testing.expect_value(t, batch.offsets[0], uint(0))
	testing.expect_value(t, batch.offsets[4], uint(len(batch.tokens)))
}

@(test)
test_highlight_converges_after_offscreen_edit :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := make_doc(t, repeat_rows("let value = 1;", 300), a)
	defer document.document_destroy(&doc)
	h := make_hl(t, .Rust, Options{32, 16, 4096}, a)
	defer highlighter_destroy(&h)

	f0 := full_make(t, &doc, .Rust)
	original, ok := converge(t, &h, &doc, 200, 230)
	testing.expect(t, ok)
	testing.expect(t, batch_equals_full(&original, &f0))
	full_destroy(&f0)
	batch_destroy(&original)

	offset := document.document_line_col_to_offset(&doc, 10, 0)
	testing.expect(t, apply(t, &h, &doc, offset, offset, "/*"))
	f1 := full_make(t, &doc, .Rust)
	commented, ok1 := converge(t, &h, &doc, 200, 230)
	testing.expect(t, ok1)
	testing.expect(t, batch_equals_full(&commented, &f1))
	for i in 0 ..< uint(30) {
		row := batch_line(&commented, i)
		testing.expect(t, len(row) > 0)
		for tk in row {
			testing.expect_value(t, tk.tag, TAG_COMMENT)
		}
	}
	full_destroy(&f1)
	batch_destroy(&commented)

	testing.expect(t, apply(t, &h, &doc, offset, offset + 2, ""))
	f2 := full_make(t, &doc, .Rust)
	restored, ok2 := converge(t, &h, &doc, 200, 230)
	testing.expect(t, ok2)
	testing.expect(t, batch_equals_full(&restored, &f2))
	testing.expect_value(t, fmt_tokens(batch_line(&restored, 0)), "0:3:keyword 4:9:variable 10:11:operator 12:13:number 13:14:punctuation")
	full_destroy(&f2)
	batch_destroy(&restored)

	// A cold highlighter jumping to [250, 260) starts approximate.
	jump := make_hl(t, .Rust, Options{32, 16, 4096}, a)
	defer highlighter_destroy(&jump)
	first, err := tokens_for_lines(&jump, &doc, 250, 260, a)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, first.approximate && jump.approximate)
	batch_destroy(&first)
	f3 := full_make(t, &doc, .Rust)
	defer full_destroy(&f3)
	settled, ok3 := converge(t, &jump, &doc, 250, 260)
	testing.expect(t, ok3)
	testing.expect(t, batch_equals_full(&settled, &f3))
	batch_destroy(&settled)
}

@(test)
test_editor_fixture_catch_up :: proc(t: ^testing.T) {
	doc := make_doc(t, repeat_rows("let value = 1;", 7000))
	defer document.document_destroy(&doc)
	h := make_hl(t, .Rust)
	defer highlighter_destroy(&h)
	// Warm the highlighter on the unedited document.
	warm, ok := converge(t, &h, &doc, 6500, 6501, 10)
	testing.expect(t, ok)
	batch_destroy(&warm)

	testing.expect(t, apply(t, &h, &doc, 0, 0, "/*"))
	first, err := tokens_for_lines(&h, &doc, 6500, 6501)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, first.approximate && h.approximate)
	batch_destroy(&first)
	pending, cerr := catch_up(&h, &doc)
	testing.expect_value(t, cerr, Error.None)
	testing.expect(t, pending)
	iterations := 1
	for pending && iterations < 10 {
		pending, cerr = catch_up(&h, &doc)
		testing.expect_value(t, cerr, Error.None)
		iterations += 1
	}
	testing.expect(t, !pending)
	testing.expect(t, h.approximate) // catch_up leaves the flag alone
	exact, err2 := tokens_for_lines(&h, &doc, 6500, 6501)
	defer batch_destroy(&exact)
	testing.expect_value(t, err2, Error.None)
	testing.expect(t, !exact.approximate && !h.approximate)
	f := full_make(t, &doc, .Rust)
	defer full_destroy(&f)
	testing.expect(t, batch_equals_full(&exact, &f))
	testing.expect_value(t, fmt_tokens(batch_line(&exact, 0)), "0:14:comment")
}

// ---------------------------------------------------------------------------
// Batch API and document boundaries

@(test)
test_batch_bounds_and_absolute_offsets :: proc(t: ^testing.T) {
	doc := make_doc(t, "ab\nfn x\r\n\"é\"")
	defer document.document_destroy(&doc)
	h := make_hl(t, .Rust)
	defer highlighter_destroy(&h)

	b, err := tokens_for_lines(&h, &doc, 1, 3)
	defer batch_destroy(&b)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, b.first, uint(1))
	testing.expect_value(t, len(b.offsets), 3)
	row0 := batch_line(&b, 0)
	testing.expect_value(t, fmt_tokens(row0), "0:2:keyword 3:4:variable")
	from, to := token_absolute(&doc, 1, row0[0])
	testing.expect_value(t, from, uint(3))
	testing.expect_value(t, to, uint(5))
	testing.expect_value(t, fmt_tokens(batch_line(&b, 1)), "0:4:string")
	testing.expect_value(t, len(batch_line(&b, 2)), 0)
	testing.expect_value(t, len(batch_line(&b, 99)), 0)

	// Empty request: one sentinel offset.
	e, err2 := tokens_for_lines(&h, &doc, 2, 2)
	defer batch_destroy(&e)
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, len(e.offsets), 1)
	testing.expect_value(t, e.offsets[0], uint(0))
	testing.expect_value(t, len(batch_line(&e, 0)), 0)

	// Reversed and oversized requests are clamped.
	r, err3 := tokens_for_lines(&h, &doc, 9, 1)
	defer batch_destroy(&r)
	testing.expect_value(t, err3, Error.None)
	testing.expect_value(t, r.first, uint(3))
	testing.expect_value(t, len(r.offsets), 1)
	o, err4 := tokens_for_lines(&h, &doc, 2, 1000)
	defer batch_destroy(&o)
	testing.expect_value(t, err4, Error.None)
	testing.expect_value(t, len(o.offsets), 2)
}

@(test)
test_empty_document_and_final_lf :: proc(t: ^testing.T) {
	for text in ([]string{"", "\n", "\n\n\n", "a\n"}) {
		doc := make_doc(t, text)
		h := make_hl(t, .Markdown)
		n := document.document_line_count(&doc)
		b, err := tokens_for_lines(&h, &doc, 0, n)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, uint(len(b.offsets)), n + 1)
		f := full_make(t, &doc, .Markdown)
		testing.expect(t, batch_equals_full(&b, &f))
		full_destroy(&f)
		batch_destroy(&b)
		highlighter_destroy(&h)
		document.document_destroy(&doc)
	}
}

@(test)
test_crlf_unicode_and_nul_rows :: proc(t: ^testing.T) {
	text := "let é = 1;\r\n/* \U0001F600 \r\n\x00 */ x\u0301 \"\r\n"
	doc := make_doc(t, text)
	defer document.document_destroy(&doc)
	h := make_hl(t, .Rust)
	defer highlighter_destroy(&h)
	b, err := tokens_for_lines(&h, &doc, 0, document.document_line_count(&doc))
	defer batch_destroy(&b)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, fmt_tokens(batch_line(&b, 0)), "0:3:keyword 4:6:operator 7:8:operator 9:10:number 10:11:punctuation")
	// CR is retained in the row; the comment row ends with it.
	testing.expect_value(t, fmt_tokens(batch_line(&b, 1)), "0:9:comment")
	testing.expect_value(t, fmt_tokens(batch_line(&b, 2)), "0:4:comment 5:6:variable 6:8:operator 9:11:string")
	f := full_make(t, &doc, .Rust)
	defer full_destroy(&f)
	testing.expect(t, batch_equals_full(&b, &f))
	// Every endpoint is a scalar boundary.
	for i in 0 ..< document.document_line_count(&doc) {
		row := document.document_line_text(&doc, i)
		for tk in batch_line(&b, i) {
			testing.expect(t, is_boundary(row, tk.from) && is_boundary(row, tk.to))
		}
	}
}

@(test)
test_crlf_split_and_join :: proc(t: ^testing.T) {
	doc := make_doc(t, "a\r\nb /*\r\nc */ d")
	defer document.document_destroy(&doc)
	h := make_hl(t, .TypeScript, Options{2, 3, 64})
	defer highlighter_destroy(&h)
	b, ok := converge(t, &h, &doc, 0, 3)
	testing.expect(t, ok)
	batch_destroy(&b)
	// Split the CR from the LF, then join the rows again.
	testing.expect(t, apply(t, &h, &doc, 1, 2, "\n"))
	testing.expect(t, apply(t, &h, &doc, 1, 2, "\r"))
	f := full_make(t, &doc, .TypeScript)
	defer full_destroy(&f)
	b2, ok2 := converge(t, &h, &doc, 0, document.document_line_count(&doc))
	testing.expect(t, ok2)
	testing.expect(t, batch_equals_full(&b2, &f))
	batch_destroy(&b2)
}

// ---------------------------------------------------------------------------
// Configuration, reset, language

@(test)
test_invalid_config_is_rejected :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	h: Highlighter
	testing.expect_value(t, highlighter_init(&h, .Rust, Options{0, 1, 1}, a), Error.Invalid_Config)
	testing.expect(t, !h.ready)
	testing.expect_value(t, highlighter_init(&h, .Rust, Options{1, 0, 1}, a), Error.Invalid_Config)
	testing.expect(t, !h.ready)
	testing.expect_value(t, highlighter_init(&h, .Rust, Options{max(uint), 1, 1}, a), Error.Invalid_Config)
	testing.expect_value(t, highlighter_init(&h, .Rust, Options{1, 1, 0}, a), Error.None)
	highlighter_destroy(&h)
	highlighter_destroy(&h) // idempotent on a zeroed owner
}

@(test)
test_set_language_always_resets :: proc(t: ^testing.T) {
	doc := make_doc(t, "{\"a\": 1}\n/* x */ fn")
	defer document.document_destroy(&doc)
	h := make_hl(t, .Json, Options{1, 100, 64})
	defer highlighter_destroy(&h)
	b, err := tokens_for_lines(&h, &doc, 0, 2)
	testing.expect_value(t, err, Error.None)
	batch_destroy(&b)
	testing.expect(t, highlighter_checkpoint_count(&h) > 1 && highlighter_cache_len(&h) > 0)
	lines_before, hits_before := h.lines_tokenized, h.cache_hits
	set_language(&h, .Json) // same id still resets
	testing.expect_value(t, highlighter_checkpoint_count(&h), uint(1))
	testing.expect_value(t, highlighter_cache_len(&h), uint(0))
	testing.expect_value(t, h.lines_tokenized, lines_before) // cumulative
	testing.expect_value(t, h.cache_hits, hits_before)
	testing.expect_value(t, highlighter_furthest(&h), uint(0))
	set_language(&h, .Rust)
	testing.expect_value(t, highlighter_language(&h), Language_Id.Rust)
	b2, err2 := tokens_for_lines(&h, &doc, 1, 2)
	defer batch_destroy(&b2)
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, fmt_tokens(batch_line(&b2, 0)), "0:7:comment 8:10:keyword")
	line, state := highlighter_cursor(&h)
	testing.expect_value(t, line, uint(2))
	testing.expect_value(t, state.kind, State_Kind.BlockComment)
}

// ---------------------------------------------------------------------------
// Checkpoint tables

@(test)
test_stale_key_rules :: proc(t: ^testing.T) {
	Case :: struct {
		line, last: uint,
		delta:      int,
		k:          uint,
		key:        uint,
		keep:       bool,
	}
	cases := []Case {
		{8, 5, 0, 4, 8, true}, // unchanged, even inside the edited interval
		{4, 9, 0, 4, 4, true},
		{8, 5, 4, 4, 12, true},
		{8, 5, 3, 4, 0, false}, // not a multiple of K
		{8, 5, -4, 4, 4, false}, // 4 <= last
		{16, 5, -4, 4, 12, true},
		{16, 5, -8, 4, 8, true},
		{4, 0, -8, 4, 0, false}, // negative result
		{8, 8, -8, 4, 0, false}, // 0 > 8 is false
		{max(uint) - 1, 0, 8, 4, 0, false}, // overflow
		{16, 5, min(int), 4, 0, false}, // |min(int)| does not wrap
		{16, 5, 2, 2, 18, true},
		{16, 5, 2, 4, 0, false},
	}
	for c, i in cases {
		key, keep := stale_key(c.line, c.last, c.delta, c.k)
		testing.expectf(t, keep == c.keep, "case %d keep=%v", i, keep)
		if c.keep {
			testing.expectf(t, key == c.key, "case %d key=%d", i, key)
		}
	}
}

@(private = "file")
live_lines :: proc(h: ^Highlighter) -> string {
	sb := strings.builder_make(context.temp_allocator)
	for i in 0 ..< highlighter_checkpoint_count(h) {
		line, _, _ := highlighter_checkpoint_at(h, i)
		fmt.sbprintf(&sb, "%d ", line)
	}
	return strings.to_string(sb)
}

@(private = "file")
stale_lines :: proc(h: ^Highlighter) -> string {
	sb := strings.builder_make(context.temp_allocator)
	for i in 0 ..< highlighter_stale_count(h) {
		line, _, _ := highlighter_stale_at(h, i)
		fmt.sbprintf(&sb, "%d ", line)
	}
	return strings.to_string(sb)
}

@(test)
test_invalidate_transfers_suffix :: proc(t: ^testing.T) {
	doc := make_doc(t, repeat_rows("x", 20))
	defer document.document_destroy(&doc)
	h := make_hl(t, .Rust, Options{4, 100, 64})
	defer highlighter_destroy(&h)
	b, err := tokens_for_lines(&h, &doc, 0, 20)
	testing.expect_value(t, err, Error.None)
	batch_destroy(&b)
	testing.expect_value(t, live_lines(&h), "0 4 8 12 16 20 ")

	invalidate_from(&h, 5, 5, 0)
	testing.expect_value(t, live_lines(&h), "0 4 ")
	testing.expect_value(t, stale_lines(&h), "8 12 16 20 ")
	testing.expect_value(t, highlighter_changed_through(&h), uint(5))
	line, _ := highlighter_cursor(&h)
	testing.expect_value(t, line, uint(4))

	// A second notification before convergence never chains candidates.
	invalidate_from(&h, 9, 9, 4)
	testing.expect_value(t, live_lines(&h), "0 4 ")
	testing.expect_value(t, stale_lines(&h), "")
	line, _ = highlighter_cursor(&h)
	testing.expect_value(t, line, uint(0)) // floor(9/4)*4 = 8 is not live -> 0
}

@(test)
test_invalidate_missing_restart_slot_falls_back_to_zero :: proc(t: ^testing.T) {
	doc := make_doc(t, repeat_rows("x", 20))
	defer document.document_destroy(&doc)
	h := make_hl(t, .Rust, Options{4, 100, 64})
	defer highlighter_destroy(&h)
	b, err := tokens_for_lines(&h, &doc, 0, 8)
	testing.expect_value(t, err, Error.None)
	batch_destroy(&b)
	invalidate_from(&h, 14, 14, 0) // restart slot 12 is not live
	line, state := highlighter_cursor(&h)
	testing.expect_value(t, line, uint(0))
	testing.expect_value(t, state.kind, State_Kind.BlockComment)
	// The lazily restarted cursor loads on the next query.
	b2, err2 := tokens_for_lines(&h, &doc, 10, 11)
	defer batch_destroy(&b2)
	testing.expect_value(t, err2, Error.None)
}

@(test)
test_stale_promotion_and_mismatch :: proc(t: ^testing.T) {
	// Equal state at a common suffix start promotes every later candidate.
	doc := make_doc(t, repeat_rows("x", 20))
	defer document.document_destroy(&doc)
	h := make_hl(t, .Rust, Options{4, 100, 64})
	defer highlighter_destroy(&h)
	b, err := tokens_for_lines(&h, &doc, 0, 20)
	testing.expect_value(t, err, Error.None)
	batch_destroy(&b)
	offset5 := document.document_line_col_to_offset(&doc, 5, 0)
	testing.expect(t, apply(t, &h, &doc, offset5, offset5, "y")) // same states afterwards
	testing.expect_value(t, stale_lines(&h), "8 12 16 20 ")
	b1, err1 := tokens_for_lines(&h, &doc, 4, 9)
	testing.expect_value(t, err1, Error.None)
	batch_destroy(&b1)
	testing.expect_value(t, stale_lines(&h), "")
	testing.expect_value(t, live_lines(&h), "0 4 8 12 16 20 ")

	// A comment opener changes every later state: candidates are rejected.
	testing.expect(t, apply(t, &h, &doc, offset5, offset5, "/*"))
	testing.expect_value(t, stale_lines(&h), "8 12 16 20 ")
	b2, ok := converge(t, &h, &doc, 0, 20)
	testing.expect(t, ok)
	testing.expect_value(t, stale_lines(&h), "")
	f := full_make(t, &doc, .Rust)
	defer full_destroy(&f)
	testing.expect(t, batch_equals_full(&b2, &f))
	_, s12, found := highlighter_checkpoint_at(&h, 3)
	testing.expect(t, found)
	testing.expect(t, state_equal(s12, f.states[12]))
	batch_destroy(&b2)
}

@(test)
test_shifted_candidates_after_line_insertion :: proc(t: ^testing.T) {
	doc := make_doc(t, repeat_rows("x", 20))
	defer document.document_destroy(&doc)
	h := make_hl(t, .Rust, Options{4, 100, 64})
	defer highlighter_destroy(&h)
	b, err := tokens_for_lines(&h, &doc, 0, 20)
	testing.expect_value(t, err, Error.None)
	batch_destroy(&b)
	// Insert four rows after row 5: d = 4 is a multiple of K.
	offset := document.document_line_col_to_offset(&doc, 5, 0)
	testing.expect(t, apply(t, &h, &doc, offset, offset, "a\nb\nc\nd\n"))
	testing.expect_value(t, live_lines(&h), "0 4 ")
	testing.expect_value(t, stale_lines(&h), "12 16 20 24 ") // old 8, 12, 16, 20 shift by 4; g = 9
	b2, ok := converge(t, &h, &doc, 0, 24)
	testing.expect(t, ok)
	f := full_make(t, &doc, .Rust)
	defer full_destroy(&f)
	testing.expect(t, batch_equals_full(&b2, &f))
	batch_destroy(&b2)
	testing.expect_value(t, stale_lines(&h), "")
	// Delete them again, through the end of the document.
	testing.expect(t, apply(t, &h, &doc, offset, document.document_len(&doc), ""))
	b3, ok3 := converge(t, &h, &doc, 0, document.document_line_count(&doc))
	testing.expect(t, ok3)
	f2 := full_make(t, &doc, .Rust)
	defer full_destroy(&f2)
	testing.expect(t, batch_equals_full(&b3, &f2))
	batch_destroy(&b3)
}

// ---------------------------------------------------------------------------
// Work, budget, cache and ownership

@(test)
test_budget_counts_hits_and_speculative_rows_stay_off_the_cursor :: proc(t: ^testing.T) {
	doc := make_doc(t, repeat_rows("x", 40))
	defer document.document_destroy(&doc)
	h := make_hl(t, .Rust, Options{4, 1, 4096})
	defer highlighter_destroy(&h)
	for round in 0 ..< 6 {
		before := h.lines_tokenized + h.cache_hits
		b, err := tokens_for_lines(&h, &doc, 20, 22)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, b.approximate && h.approximate)
		work := h.lines_tokenized + h.cache_hits - before
		testing.expectf(t, work <= 1 + 2, "round %d work %d", round, work)
		testing.expect_value(t, len(batch_line(&b, 0)), 1)
		batch_destroy(&b)
		line, _ := highlighter_cursor(&h)
		testing.expect_value(t, line, uint(round + 1))
		// Only recorded aligned boundaries 0 and (once reached) 4.
		for i in 0 ..< highlighter_checkpoint_count(&h) {
			l, _, _ := highlighter_checkpoint_at(&h, i)
			testing.expect(t, l % 4 == 0 && l <= line)
		}
	}
	testing.expect(t, h.cache_hits > 0)
	pending, err := catch_up(&h, &doc)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, pending)
}

@(test)
test_warm_distant_views_do_not_rescan_prefix :: proc(t: ^testing.T) {
	doc := make_doc(t, repeat_rows("let v = 1;", 2000))
	defer document.document_destroy(&doc)
	h := make_hl(t, .Rust)
	defer highlighter_destroy(&h)
	b, ok := converge(t, &h, &doc, 1990, 1991)
	testing.expect(t, ok)
	batch_destroy(&b)
	for start in ([]uint{1000, 1500, 1990, 40, 1999}) {
		before := h.lines_tokenized + h.cache_hits
		b2, err := tokens_for_lines(&h, &doc, start, start + 1)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, !b2.approximate)
		work := h.lines_tokenized + h.cache_hits - before
		testing.expectf(t, work <= 32 + 1, "start %d work %d", start, work)
		batch_destroy(&b2)
	}
}

@(test)
test_cache_capacities_and_eviction :: proc(t: ^testing.T) {
	text := "a\n/*\na\n*/\na\nfoo(1)\nbar(2)\nfoo(1)"
	for capacity in ([]uint{0, 1, 4, 4096}) {
		tr: mem.Tracking_Allocator
		a := begin_track(&tr)
		doc := make_doc(t, text, a)
		h := make_hl(t, .Rust, Options{2, 100, capacity}, a)
		b, err := tokens_for_lines(&h, &doc, 0, 8, a)
		testing.expect_value(t, err, Error.None)
		f := full_make(t, &doc, .Rust)
		testing.expect(t, batch_equals_full(&b, &f))
		full_destroy(&f)
		testing.expect(t, highlighter_cache_len(&h) <= capacity)
		switch capacity {
		case 0:
			testing.expect_value(t, h.cache_hits, u64(0))
			testing.expect_value(t, h.lines_tokenized, u64(8))
		case 4096:
			// Same bytes "a" under different entry states are distinct keys;
			// the repeated ("a", depth 0) and ("foo(1)", depth 0) rows hit.
			testing.expect_value(t, highlighter_cache_len(&h), uint(6))
			testing.expect_value(t, h.cache_hits, u64(2))
		}
		// Results held across eviction, mutation and destruction stay valid.
		highlighter_destroy(&h)
		document.document_destroy(&doc)
		testing.expect_value(t, fmt_tokens(batch_line(&b, 5)), "0:3:function 3:4:punctuation 4:5:number 5:6:punctuation")
		batch_destroy(&b)
		end_track(t, &tr)
	}
}

@(test)
test_independent_json_stacks :: proc(t: ^testing.T) {
	doc := make_doc(t, "[[[\n{\"a\":\n1}\n]]]\n[[[\n")
	defer document.document_destroy(&doc)
	h := make_hl(t, .Json, Options{1, 100, 64})
	defer highlighter_destroy(&h)
	b, err := tokens_for_lines(&h, &doc, 0, 5)
	defer batch_destroy(&b)
	testing.expect_value(t, err, Error.None)
	// Every live checkpoint owns its own stack storage and matches the fold.
	f := full_make(t, &doc, .Json)
	defer full_destroy(&f)
	seen := make([dynamic]rawptr, context.temp_allocator)
	for i in 0 ..< highlighter_checkpoint_count(&h) {
		line, state, _ := highlighter_checkpoint_at(&h, i)
		testing.expect(t, state_equal(state, f.states[line]))
		if len(state.stack) > 0 {
			for p in seen {
				testing.expect(t, p != raw_data(state.stack))
			}
			append(&seen, raw_data(state.stack))
		}
	}
}

@(test)
test_highlighter_allocation_failures :: proc(t: ^testing.T) {
	doc := make_doc(t, "{\"a\": [1, 2, {\"b\": null}],\n \"c\": \"x\"}\n[[[]]]\n{\"k\": 1}\n")
	defer document.document_destroy(&doc)
	completed := false
	for n in 1 ..= 4000 {
		tr: mem.Tracking_Allocator
		backing := begin_track(&tr)
		f := Fail_Alloc {
			backing = backing,
			fail_at = n,
		}
		a := mem.Allocator {
			procedure = fail_alloc_proc,
			data      = &f,
		}
		h: Highlighter
		if highlighter_init(&h, .Json, Options{1, 100, 3}, a) == .None {
			batch, err := tokens_for_lines(&h, &doc, 0, 5, a)
			if err == .None {
				testing.expect(t, !batch.approximate)
				batch_destroy(&batch)
			} else {
				testing.expect_value(t, err, Error.Out_Of_Memory)
				testing.expect(t, batch.offsets == nil && batch.tokens == nil)
				// A failed request is never reported exact and the tables stay sound.
				testing.expect(t, !h.approximate)
				line, state := highlighter_cursor(&h)
				fl := full_make(t, &doc, .Json)
				testing.expect(t, state_equal(state, fl.states[line]))
				for i in 0 ..< highlighter_checkpoint_count(&h) {
					l, s, _ := highlighter_checkpoint_at(&h, i)
					testing.expect(t, state_equal(s, fl.states[l]))
				}
				full_destroy(&fl)
			}
			highlighter_destroy(&h)
		}
		end_track(t, &tr)
		if !f.failed {
			completed = true
			break
		}
	}
	testing.expect(t, completed)
}

// ---------------------------------------------------------------------------
// Randomized incremental == full, with live-table soundness after every step

@(private = "file")
Lcg :: struct {
	s: u64,
}

@(private = "file")
lcg_next :: proc(r: ^Lcg, n: uint) -> uint {
	r.s = r.s * 6364136223846793005 + 1442695040888963407
	return uint((r.s >> 33) % u64(n))
}

@(private = "file")
check_tables :: proc(t: ^testing.T, h: ^Highlighter, doc: ^document.Document, f: ^Full, k: uint) {
	n := document.document_line_count(doc)
	prev := -1
	for i in 0 ..< highlighter_checkpoint_count(h) {
		line, state, _ := highlighter_checkpoint_at(h, i)
		testing.expect(t, int(line) > prev)
		prev = int(line)
		testing.expect(t, line % k == 0)
		testing.expect(t, line <= n)
		if line <= n {
			testing.expect(t, state_equal(state, f.states[line]))
		}
	}
	line0, _, _ := highlighter_checkpoint_at(h, 0)
	testing.expect_value(t, line0, uint(0))
	cl, cs := highlighter_cursor(h)
	testing.expect(t, cl <= n)
	if cl <= n {
		testing.expect(t, state_equal(cs, f.states[cl]))
	}
}

@(test)
test_random_edits_match_full_tokenization :: proc(t: ^testing.T) {
	pool := [?]string {
		"let a = 1;", "/* c", "*/", "/*", "\"s\"", "{", "}", "[", "]", "\"k\": 1,", "```", "# h", "> q",
		"x(y)", "é😀", "", "a \\", "'q'", "`t${x}`", "// z", "#[m]", "true", "-1.5e3", "\"u", "\r",
	}
	lang_all := [?]Language_Id{.PlainText, .Json, .Rust, .Markdown, .TypeScript}
	for lang in lang_all {
		tr: mem.Tracking_Allocator
		a := begin_track(&tr)
		rng := Lcg {
			s = 12345 + u64(lang),
		}
		sb := strings.builder_make(context.temp_allocator)
		for i in 0 ..< 60 {
			if i > 0 {
				strings.write_byte(&sb, '\n')
			}
			strings.write_string(&sb, pool[lcg_next(&rng, len(pool))])
		}
		doc := make_doc(t, strings.to_string(sb), a)
		opts := Options{4, 3, 16}
		h := make_hl(t, lang, opts, a)
		for step in 0 ..< 250 {
			// Random edit at scalar boundaries.
			len_doc := document.document_len(&doc)
			p0 := document.document_clamp_char_boundary(&doc, lcg_next(&rng, len_doc + 1))
			p1 := document.document_clamp_char_boundary(&doc, lcg_next(&rng, len_doc + 1))
			from, to := min(p0, p1), max(p0, p1)
			if to - from > 40 {
				to = document.document_clamp_char_boundary(&doc, from + 40)
			}
			frag := strings.builder_make(context.temp_allocator)
			for _ in 0 ..< lcg_next(&rng, 3) {
				strings.write_string(&frag, pool[lcg_next(&rng, len(pool))])
				if lcg_next(&rng, 2) == 0 {
					strings.write_byte(&frag, '\n')
				}
			}
			if !apply(t, &h, &doc, from, to, strings.to_string(frag)) {
				break
			}
			f := full_make(t, &doc, lang)
			n := document.document_line_count(&doc)
			a0 := lcg_next(&rng, n)
			a1 := min(n, a0 + 1 + lcg_next(&rng, 12))
			iterations := int(n) + 10
			b, ok := converge(t, &h, &doc, a0, a1, iterations)
			testing.expectf(t, ok, "lang %v step %d did not converge", lang, step)
			if ok {
				testing.expectf(t, batch_equals_full(&b, &f), "lang %v step %d tokens differ", lang, step)
				batch_destroy(&b)
			}
			check_tables(t, &h, &doc, &f, opts.checkpoint_every)
			full_destroy(&f)
		}
		highlighter_destroy(&h)
		document.document_destroy(&doc)
		end_track(t, &tr)
	}
}
