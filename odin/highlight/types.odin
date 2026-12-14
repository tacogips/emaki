// Package emaki_highlight is the Odin port of the Emaki incremental,
// line-based syntax highlighter (crates/emaki-core/src/highlight.rs and
// highlight/*.rs at commit 6937479). See design.md for the contract and
// Highlight.lean for the proved incremental model.
//
// Ownership: Tokenizer_State, token arrays and Batch are owners. Their dynamic
// arrays carry the allocator they were created with. Release them with
// state_destroy, tokens_destroy and batch_destroy, which free backing storage
// and zero the argument. Tag strings are static and never freed. A Highlighter
// owns every byte it stores (checkpoints, cache keys and values); it never
// retains the Document, document text slices or caller storage.
package emaki_highlight

import "base:runtime"

Language_Id :: enum u8 {
	PlainText,
	Json,
	Rust,
	Markdown,
	TypeScript,
}

State_Kind :: enum u8 {
	Plain,
	Json,
	BlockComment,
	MarkdownFence,
}

// Tokenizer state carried across line boundaries. Only the payload of the
// active kind is meaningful; inactive fields are zero.
Tokenizer_State :: struct {
	kind:       State_Kind,
	stack:      [dynamic]u8, // Json: '{' / '[' opener bytes
	expect_key: bool, // Json
	depth:      u32, // BlockComment
	in_fence:   bool, // MarkdownFence
}

// A token within one line: [from, to) bytes relative to the line start.
Line_Token :: struct {
	from, to: uint,
	tag:      string, // static
}

Error :: enum u8 {
	None,
	Invalid_Utf8,
	Overflow,
	Out_Of_Memory,
	Invalid_Config,
}

// Token tags (static strings).
TAG_COMMENT :: "comment"
TAG_STRING :: "string"
TAG_NUMBER :: "number"
TAG_KEYWORD :: "keyword"
TAG_TYPE :: "type"
TAG_FUNCTION :: "function"
TAG_VARIABLE :: "variable"
TAG_META :: "meta"
TAG_PUNCTUATION :: "punctuation"
TAG_OPERATOR :: "operator"
TAG_HEADING :: "heading"
TAG_JSON_PUNCT :: "json-punct"
TAG_JSON_KEY :: "json-key"
TAG_JSON_STRING :: "json-string"
TAG_JSON_BOOL :: "json-bool"
TAG_JSON_NULL :: "json-null"
TAG_JSON_NUMBER :: "json-number"
TAG_JSON_INVALID :: "json-invalid"

// ---------------------------------------------------------------------------
// Language selection

language_name :: proc(lang: Language_Id) -> string {
	switch lang {
	case .PlainText:
		return "plaintext"
	case .Json:
		return "json"
	case .Rust:
		return "rust"
	case .Markdown:
		return "markdown"
	case .TypeScript:
		return "typescript"
	}
	return "plaintext"
}

// Literal ASCII case-insensitive suffix of the whole input, dot included.
language_from_filename :: proc(filename: string) -> Language_Id {
	ends :: proc(s, suffix: string) -> bool {
		if len(s) < len(suffix) {
			return false
		}
		tail := s[len(s) - len(suffix):]
		for i in 0 ..< len(suffix) {
			c := tail[i]
			if c >= 'A' && c <= 'Z' {
				c += 'a' - 'A'
			}
			if c != suffix[i] {
				return false
			}
		}
		return true
	}
	if ends(filename, ".json") || ends(filename, ".jsonc") {
		return .Json
	}
	if ends(filename, ".rs") {
		return .Rust
	}
	if ends(filename, ".md") || ends(filename, ".markdown") || ends(filename, ".mdown") {
		return .Markdown
	}
	if ends(filename, ".ts") ||
	   ends(filename, ".tsx") ||
	   ends(filename, ".js") ||
	   ends(filename, ".jsx") ||
	   ends(filename, ".mjs") ||
	   ends(filename, ".cjs") {
		return .TypeScript
	}
	return .PlainText
}

// ---------------------------------------------------------------------------
// State helpers

// start_state never allocates.
start_state :: proc(lang: Language_Id) -> Tokenizer_State {
	switch lang {
	case .PlainText:
		return Tokenizer_State{kind = .Plain}
	case .Json:
		return Tokenizer_State{kind = .Json}
	case .Rust, .TypeScript:
		return Tokenizer_State{kind = .BlockComment}
	case .Markdown:
		return Tokenizer_State{kind = .MarkdownFence}
	}
	return Tokenizer_State{kind = .Plain}
}

state_destroy :: proc(state: ^Tokenizer_State) {
	delete(state.stack)
	state^ = {}
}

tokens_destroy :: proc(tokens: ^[dynamic]Line_Token) {
	delete(tokens^)
	tokens^ = nil
}

// state_equal compares kind, every payload field and every stack byte.
state_equal :: proc(a, b: Tokenizer_State) -> bool {
	if a.kind != b.kind || a.expect_key != b.expect_key || a.depth != b.depth || a.in_fence != b.in_fence {
		return false
	}
	if len(a.stack) != len(b.stack) {
		return false
	}
	for i in 0 ..< len(a.stack) {
		if a.stack[i] != b.stack[i] {
			return false
		}
	}
	return true
}

// state_clone returns an independent owner.
state_clone :: proc(
	src: Tokenizer_State,
	allocator: runtime.Allocator,
) -> (
	out: Tokenizer_State,
	err: Error,
) {
	out = src
	out.stack = nil
	if len(src.stack) == 0 {
		return out, .None
	}
	buf, merr := make([dynamic]u8, 0, len(src.stack), allocator)
	if merr != nil {
		return {}, .Out_Of_Memory
	}
	append(&buf, ..src.stack[:])
	out.stack = buf
	return out, .None
}

// Moves the state out of src and clears src.
@(private)
state_take :: proc(src: ^Tokenizer_State) -> Tokenizer_State {
	out := src^
	src^ = {}
	return out
}
