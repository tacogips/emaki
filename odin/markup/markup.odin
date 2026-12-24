// Package markup parses Djot into reusable native preview blocks and discovers
// image targets with the same parse semantics. It is pure Odin: no foreign
// code, process, file, network, font, layout or GUI dependency. Parsing never
// fetches, resolves or runs anything; embedded Typst/LaTeX regions become
// typed requests that a host may pass to a Provider via render().
//
// Ownership: Document and Result are single owners. Return by value once, pass
// by pointer thereafter, never copy a live owner. The allocator given to parse
// or render is stored with the owner, must support free and must outlive it.
// Inputs are borrowed for the call and deep-copied. Views (source_text, blocks,
// requests, image_targets, view) expire on destroy. See design.md.
package markup

import "base:runtime"

Format :: enum {Djot, Typst, Latex}

Error :: enum {
	None,
	Invalid_Limits,
	Source_Limit,
	Invalid_UTF8,
	Depth_Limit,
	Output_Limit,
	Out_Of_Memory,
	Bad_Index,
}

// Half-open byte interval on scalar boundaries.
Span :: struct {
	lo, hi: int,
}

// Source anchor: byte interval of the original source and the zero-based line
// (count of LF bytes strictly before bytes.lo).
Anchor :: struct {
	bytes: Span,
	line:  int,
}

Kind :: enum {Heading, Paragraph, Quote, List_Item, Code, Rule, Image, Typeset}

// Fallback contract: a consumer that does not draw Superscript, Subscript,
// Insert or Highlight draws the run as ordinary text, which is what Rust shows.
// A consumer that ignores Block.footnote shows the definition as an ordinary
// paragraph at its place. No consumer may treat an unknown flag as an error.
Style_Flag :: enum u8 {Bold, Italic, Strike, Code, Superscript, Subscript, Insert, Highlight}
Style :: bit_set[Style_Flag]

Syntax :: enum {Typst, Typst_Fragment, Typst_Math, Latex, Latex_Math}
Placement :: enum {Inline, Display, Block, Standalone}

// One embedded typesetting request. body indexes the retained source copy. text
// is the body handed to a provider: source[body] except for an opaque region
// inside a quote, where the quote prefixes of every line are removed (a view
// into storage owned by the document, valid until destroy).
Request :: struct {
	syntax:    Syntax,
	placement: Placement,
	at:        Anchor,
	body:      Span,
	text:      string,
}

// A styled run. text indexes its block's cooked text. request is the index of
// the inline math request this run owns, or -1.
Run :: struct {
	at:      Anchor,
	text:    Span,
	style:   Style,
	linked:  bool,
	href:    string,
	request: int,
}

Block :: struct {
	kind:        Kind,
	at:          Anchor,
	text:        string,
	runs:        []Run,
	level:       int,
	depth:       int,
	quote_depth: int,
	marker:      string,
	target:      string,
	request:     int,
	footnote:    string, // label of the footnote definition this block opens, else ""
}

Limits :: struct {
	source_bytes, depth, blocks, runs, requests, cooked_bytes: int,
}

// Each default is also the hard maximum.
DEFAULT_LIMITS :: Limits {
	source_bytes = 8 * 1024 * 1024,
	depth        = 64,
	blocks       = 131072,
	runs         = 524288,
	requests     = 65536,
	cooked_bytes = 32 * 1024 * 1024,
}

Document :: struct {
	storage: ^Document_Storage,
}

// Counters of the production scan, for linear-work tests.
Stats :: struct {
	scan_steps: int, // cursor advances in line and inline scanners
	probes:     int, // delimiter, destination, attribute and fence lookahead bytes
	lines:      int,
	groups:     int,
	tokens:     int,
}

@(private)
Document_Storage :: struct {
	allocator: runtime.Allocator,
	source:    string,
	text:      [dynamic]u8,
	blocks:    [dynamic]Block,
	runs:      [dynamic]Run,
	requests:  [dynamic]Request,
	fallbacks: [dynamic]string,
	targets:   [dynamic]string,
	chunks:    [dynamic][]u8,
	stats:     Stats,
}

// ---------------------------------------------------------------------------
// Contract helpers. step_width governs the main loop of the inline tokenizer;
// admit, piece_merges and lf_count are used by the builders and the typeset
// fallback line offsets. The line scanner advances by whole physical lines
// (read_line) and maximal runs (run_of), whose positive width is covered by the
// native line-correspondence tests and the Lean "doc" oracle vectors, not by
// step_width. proofs/Verified.lean proves the arithmetic of these helpers and
// oracle/main.odin compares them to vectors generated from the Lean definitions.

// Width of the next advance at cursor i of n bytes: the proposed token width if
// it fits in 1..n-i, else the validated scalar width if it fits, else one byte.
// Zero at or past the end.
step_width :: proc "contextless" (i, n, proposed, scalar: int) -> int {
	if i < 0 || i >= n {
		return 0
	}
	room := n - i
	if proposed >= 1 && proposed <= room {
		return proposed
	}
	if scalar >= 1 && scalar <= room {
		return scalar
	}
	return 1
}

// Subtraction-first budget admission: used must already be within cap.
admit :: proc "contextless" (used, cap, amount: int) -> bool {
	return used >= 0 && amount >= 0 && used <= cap && amount <= cap - used
}

// Whether a positive cooked fragment starting at `at` extends the last
// interval (which ends at last_hi) instead of starting a new one.
piece_merges :: proc "contextless" (have_last: bool, last_hi, at: int) -> bool {
	return have_last && last_hi == at
}

// Number of LF bytes in a chunk. Line numbers are the sum over disjoint
// consumed chunks.
lf_count :: proc "contextless" (s: string) -> int {
	n := 0
	for i in 0 ..< len(s) {
		if s[i] == '\n' {
			n += 1
		}
	}
	return n
}

@(private)
limits_valid :: proc "contextless" (l: Limits) -> bool {
	d := DEFAULT_LIMITS
	in_range :: proc "contextless" (v, hi: int) -> bool {
		return v >= 0 && v <= hi
	}
	return in_range(l.source_bytes, d.source_bytes) && in_range(l.depth, d.depth) && in_range(l.blocks, d.blocks) &&
		in_range(l.runs, d.runs) && in_range(l.requests, d.requests) && in_range(l.cooked_bytes, d.cooked_bytes)
}

// Exactly space, HT, CR and LF.
@(private)
is_ws :: #force_inline proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\r' || c == '\n'
}

@(private)
is_hws :: #force_inline proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\t'
}

@(private)
trim_ws :: proc "contextless" (s: string, lo, hi: int) -> Span {
	a, b := lo, hi
	for a < b && is_ws(s[a]) {
		a += 1
	}
	for b > a && is_ws(s[b - 1]) {
		b -= 1
	}
	return {a, b}
}

@(private)
blank :: proc "contextless" (s: string) -> bool {
	for i in 0 ..< len(s) {
		if !is_ws(s[i]) {
			return false
		}
	}
	return true
}

// Validates UTF-8 without allocation; a valid encoded U+FFFD is not an error.
@(private)
valid_utf8 :: proc "contextless" (s: string) -> bool {
	i := 0
	n := len(s)
	for i < n {
		c := s[i]
		if c < 0x80 {
			i += 1
			continue
		}
		w, lo, hi: int
		switch {
		case c >= 0xC2 && c <= 0xDF:
			w, lo, hi = 2, 0x80, 0xBF
		case c == 0xE0:
			w, lo, hi = 3, 0xA0, 0xBF
		case c >= 0xE1 && c <= 0xEC, c == 0xEE, c == 0xEF:
			w, lo, hi = 3, 0x80, 0xBF
		case c == 0xED:
			w, lo, hi = 3, 0x80, 0x9F
		case c == 0xF0:
			w, lo, hi = 4, 0x90, 0xBF
		case c >= 0xF1 && c <= 0xF3:
			w, lo, hi = 4, 0x80, 0xBF
		case c == 0xF4:
			w, lo, hi = 4, 0x80, 0x8F
		case:
			return false
		}
		if i + w > n {
			return false
		}
		if int(s[i + 1]) < lo || int(s[i + 1]) > hi {
			return false
		}
		for k in 2 ..< w {
			if s[i + k] & 0xC0 != 0x80 {
				return false
			}
		}
		i += w
	}
	return true
}

// Scalar width implied by a lead byte of validated UTF-8.
@(private)
scalar_len :: #force_inline proc "contextless" (c: u8) -> int {
	switch {
	case c < 0xC0:
		return 1
	case c < 0xE0:
		return 2
	case c < 0xF0:
		return 3
	}
	return 4
}

// ---------------------------------------------------------------------------
// Public accessors and lifetime.

parse :: proc(
	source: string,
	allocator: runtime.Allocator,
	format := Format.Djot,
	limits := DEFAULT_LIMITS,
) -> (
	doc: Document,
	err: Error,
) {
	if !limits_valid(limits) {
		return {}, .Invalid_Limits
	}
	if len(source) > limits.source_bytes {
		return {}, .Source_Limit
	}
	if !valid_utf8(source) {
		return {}, .Invalid_UTF8
	}
	st, aerr := new(Document_Storage, allocator)
	if aerr != nil {
		return {}, .Out_Of_Memory
	}
	st.allocator = allocator
	st.text = make([dynamic]u8, allocator)
	st.blocks = make([dynamic]Block, allocator)
	st.runs = make([dynamic]Run, allocator)
	st.requests = make([dynamic]Request, allocator)
	st.fallbacks = make([dynamic]string, allocator)
	st.targets = make([dynamic]string, allocator)
	st.chunks = make([dynamic][]u8, allocator)
	if len(source) > 0 {
		buf, merr := make([]u8, len(source), allocator)
		if merr != nil {
			destroy_storage(st)
			return {}, .Out_Of_Memory
		}
		copy(buf, source)
		st.source = string(buf)
	}
	switch format {
	case .Djot:
		err = parse_djot(st, limits)
	case .Typst:
		err = parse_standalone(st, limits, .Typst)
	case .Latex:
		err = parse_standalone(st, limits, .Latex)
	}
	if err != .None {
		destroy_storage(st)
		return {}, err
	}
	return Document{storage = st}, .None
}

@(private)
destroy_storage :: proc(st: ^Document_Storage) {
	a := st.allocator
	if len(st.source) > 0 {
		delete(transmute([]u8)st.source, a)
	}
	delete(st.text)
	delete(st.blocks)
	delete(st.runs)
	delete(st.requests)
	delete(st.fallbacks)
	delete(st.targets)
	for c in st.chunks {
		delete(c, a)
	}
	delete(st.chunks)
	free(st, a)
}

destroy :: proc(d: ^Document) {
	if d == nil || d.storage == nil {
		return
	}
	destroy_storage(d.storage)
	d^ = {}
}

source_text :: proc(d: ^Document) -> string {
	if d == nil || d.storage == nil {
		return ""
	}
	return d.storage.source
}

blocks :: proc(d: ^Document) -> []Block {
	if d == nil || d.storage == nil {
		return nil
	}
	return d.storage.blocks[:]
}

requests :: proc(d: ^Document) -> []Request {
	if d == nil || d.storage == nil {
		return nil
	}
	return d.storage.requests[:]
}

image_targets :: proc(d: ^Document) -> []string {
	if d == nil || d.storage == nil {
		return nil
	}
	return d.storage.targets[:]
}

stats :: proc(d: ^Document) -> Stats {
	if d == nil || d.storage == nil {
		return {}
	}
	return d.storage.stats
}
