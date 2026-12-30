#+private
package typeset

// Unused by render since docs/migration/emaki-typeset-full.md; kept with its
// tests. Standalone document markup (document-grammar.md). The lexical step and the
// list group step are pure: production, grammar.qnt and its replay share them.
// Every step consumes at least one byte or rejects. Discarded comment bytes are
// validated like any other byte and no source token is copied into the output
// as syntax.

MAX_ORDINAL :: 4096
// Reserved on every wrapped line of an item: marker and gutter at the
// conservative glyph advance. An enumeration reserves four digits, the period
// and the gap for every item because Typst aligns a run to its widest number.
BULLET_GUTTER_PT :: 2 * GLYPH_ADVANCE_PT
ENUM_GUTTER_PT :: 6 * GLYPH_ADVANCE_PT

Scan_Ctx :: enum u8 {
	Text,
	Url,
	Line_Comment,
	Block_Comment,
}

Scan :: struct {
	ctx:   Scan_Ctx,
	depth: int, // open block comments
	base:  int, // inline nesting already in force, shares the MAX_NEST bound
}

Lexeme :: enum u8 {
	Reject,
	Text,
	Space,
	Newline,
	Trivia, // comment bytes
	Escape, // the second byte is literal
	Double_Quote,
	Single_Quote,
	Em_Dash,
	En_Dash,
	Star,
	Underscore,
	Math, // a whole dollar region
}

@(private = "file")
at :: proc "contextless" (s: string, i: int, token: string) -> bool {
	return len(token) <= len(s) - i && s[i:i + len(token)] == token
}

@(private = "file")
is_space_at :: proc "contextless" (s: string, i: int) -> bool {
	return i >= len(s) || s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n'
}

doc_step :: proc "contextless" (st: Scan, s: string, i: int) -> (next: Scan, lx: Lexeme, n: int) {
	next = st
	if i < 0 || i >= len(s) {
		return st, .Reject, 0
	}
	c := s[i]
	if c == '\n' || c == '\r' {
		n = 1
		if c == '\r' {
			if !at(s, i, "\r\n") {
				return st, .Reject, 0
			}
			n = 2
		}
		if st.ctx == .Block_Comment {
			return next, .Trivia, n
		}
		next.ctx = .Text
		return next, .Newline, n
	}
	w := scalar_width(s, i)
	if w == 0 {
		return st, .Reject, 0
	}
	switch st.ctx {
	case .Line_Comment:
		return next, .Trivia, w
	case .Block_Comment:
		if at(s, i, "/*") {
			if st.depth + st.base >= MAX_NEST {
				return st, .Reject, 0
			}
			next.depth += 1
			return next, .Trivia, 2
		}
		if at(s, i, "*/") {
			next.depth -= 1
			if next.depth == 0 {
				next.ctx = .Text
			}
			return next, .Trivia, 2
		}
		return next, .Trivia, w
	case .Text, .Url:
	}
	switch c {
	case ' ', '\t':
		next.ctx = .Text
		return next, .Space, 1
	case '\\':
		if i + 1 >= len(s) {
			return st, .Reject, 0
		}
		switch s[i + 1] {
		case '\\', '*', '_', '$', '#', '=', '[', ']', '<', '>', '@', '~', '-', '+', '/', '`', '"', '\'':
			return next, .Escape, 2
		}
		return st, .Reject, 0
	case '#':
		return st, .Reject, 0
	case '$':
		j := i + 1
		for j < len(s) && s[j] != '$' && s[j] != '\n' && s[j] != '\r' {
			if s[j] == '\\' {
				return st, .Reject, 0
			}
			j += 1
		}
		if j >= len(s) || s[j] != '$' || j == i + 1 {
			return st, .Reject, 0
		}
		return next, .Math, j + 1 - i
	case '"':
		return next, .Double_Quote, 1
	}
	// A literal web address shields its slashes and punctuation up to the next
	// whitespace. No link is created.
	if st.ctx == .Url {
		if c == '\'' && is_space_at(s, i + 1) {
			return next, .Single_Quote, 1
		}
		return next, .Text, w
	}
	if at(s, i, "/*") {
		if st.base >= MAX_NEST {
			return st, .Reject, 0
		}
		next.ctx, next.depth = .Block_Comment, 1
		return next, .Trivia, 2
	}
	if at(s, i, "//") {
		next.ctx = .Line_Comment
		return next, .Trivia, 2
	}
	if at(s, i, "*/") {
		return st, .Reject, 0
	}
	if at(s, i, "http://") {
		next.ctx = .Url
		return next, .Text, len("http://")
	}
	if at(s, i, "https://") {
		next.ctx = .Url
		return next, .Text, len("https://")
	}
	if at(s, i, "---") {
		return next, .Em_Dash, 3
	}
	if at(s, i, "--") {
		return next, .En_Dash, 2
	}
	switch c {
	case '\'':
		return next, .Single_Quote, 1
	case '*':
		return next, .Star, 1
	case '_':
		return next, .Underscore, 1
	}
	return next, .Text, w
}

// One logical line: it ends at a line end outside block comments.
Extent :: struct {
	end:   int, // position of the terminator or len
	next:  int, // position after the terminator
	first: int, // first surviving non-space byte, -1 when only comments and space
	last:  int, // end of the last surviving non-space lexeme
	ok:    bool,
}

doc_extent :: proc "contextless" (s: string, from: int) -> Extent {
	x := Extent{first = -1}
	st: Scan
	i := from
	for i < len(s) {
		next, lx, n := doc_step(st, s, i)
		#partial switch lx {
		case .Reject:
			return x
		case .Newline:
			x.end, x.next, x.ok = i, i + n, true
			return x
		case .Trivia, .Space:
		case:
			if x.first < 0 {
				x.first = i
			}
			x.last = i + n
		}
		st = next
		i += n
	}
	x.end, x.next, x.ok = len(s), len(s), st.ctx != .Block_Comment
	return x
}

@(private = "file")
doc_flush :: proc(e: ^Emitter, p: ^Para, s: string, rs, re: int, x: Extent) -> bool {
	a, b := max(rs, x.first), min(re, x.last)
	if rs < 0 || b <= a {
		return true
	}
	return inl_lit(e, p, s[a:b])
}

// A fixed markup token for punctuation. Dashes are emitted as their scalar so
// that tokens separated by a comment can never fuse into another shorthand.
@(private = "file")
doc_token :: proc(e: ^Emitter, p: ^Para, token: string) -> bool {
	charge_token(e) or_return
	p.chars += 1
	return put(e, token)
}

// Emits the surviving inline content of the logical line starting at from.
doc_inline :: proc(e: ^Emitter, p: ^Para, s: string, from: int, x: Extent) -> bool {
	st: Scan
	i, rs, re := from, -1, -1
	for i < x.end {
		st.base = e.depth
		next, lx, n := doc_step(st, s, i)
		if lx == .Text || lx == .Space {
			if rs < 0 {
				rs = i
			}
			re = i + n
		} else {
			doc_flush(e, p, s, rs, re, x) or_return
			rs, re = -1, -1
			switch lx {
			case .Reject:
				return reject(e)
			case .Escape:
				rs, re = i + 1, i + 2
			case .Double_Quote:
				doc_token(e, p, "\"") or_return
			case .Single_Quote:
				doc_token(e, p, "'") or_return
			case .Em_Dash:
				doc_token(e, p, "\u2014") or_return
			case .En_Dash:
				doc_token(e, p, "\u2013") or_return
			case .Star:
				inl_toggle(e, p, .Strong) or_return
			case .Underscore:
				inl_toggle(e, p, .Emph) or_return
			case .Math:
				inl_math(e, p, typst_math, s[i + 1:i + n - 1]) or_return
			case .Text, .Space, .Newline, .Trivia:
			}
		}
		st = next
		i += n
	}
	return doc_flush(e, p, s, rs, re, x)
}

// ---------------------------------------------------------------------------
// List and enumeration groups

Item_Kind :: enum u8 {
	None,
	Bullet,
	Enum,
}

Line_Class :: enum u8 {
	Blank,
	Comment,
	Prose,
	Block, // heading, code call or display equation
	Bullet,
	Auto,
	Numbered,
	Bare, // a marker with nothing after it
}

Group :: struct {
	kind:  Item_Kind,
	last:  u64, // ordinal of the latest enumeration item
	blank: bool, // a blank line followed the latest item
}

// Decimal ordinal in 1..MAX_ORDINAL without leading zeros, 0 otherwise. The
// bound is checked before each digit is accumulated.
parse_ordinal :: proc "contextless" (digits: string) -> u64 {
	if len(digits) == 0 || digits[0] == '0' {
		return 0
	}
	v: u64
	for i in 0 ..< len(digits) {
		d := digits[i]
		if d < '0' || d > '9' || v > (MAX_ORDINAL - u64(d - '0')) / 10 {
			return 0
		}
		v = v * 10 + u64(d - '0')
	}
	return v
}

// Classifies an unindented view of a line with trailing space removed. length is
// the size of the marker itself.
line_marker :: proc "contextless" (line: string) -> (class: Line_Class, number: u64, length: int) {
	k := 0
	for k < len(line) && line[k] >= '0' && line[k] <= '9' {
		k += 1
	}
	if k > 0 {
		if k >= len(line) || line[k] != '.' {
			return .Prose, 0, 0
		}
		class, number, length = .Numbered, parse_ordinal(line[:k]), k + 1
	} else if len(line) > 0 && line[0] == '-' {
		class, length = .Bullet, 1
	} else if len(line) > 0 && line[0] == '+' {
		class, length = .Auto, 1
	} else {
		return .Prose, 0, 0
	}
	if length == len(line) {
		return .Bare, 0, length
	}
	if line[length] != ' ' && line[length] != '\t' {
		return .Prose, 0, 0
	}
	return
}

// The ordinal of an enumeration item. prev is zero at the start of a run.
item_ordinal :: proc "contextless" (auto: bool, prev, number: u64) -> (u64, bool) {
	if auto {
		if prev >= MAX_ORDINAL {
			return 0, false
		}
		return prev + 1, true
	}
	if number < 1 || number > MAX_ORDINAL {
		return 0, false
	}
	return number, true
}

group_step :: proc "contextless" (g: Group, class: Line_Class, indented: bool, number: u64) -> (next: Group, ordinal: u64, ok: bool) {
	next = g
	switch class {
	case .Blank:
		next.blank = g.kind != .None
	case .Comment:
	case .Prose:
		if g.kind != .None && (indented || !g.blank) {
			return g, 0, false
		}
		next = {}
	case .Block:
		if g.kind != .None && indented {
			return g, 0, false
		}
		next = {}
	case .Bullet:
		if indented {
			return g, 0, false
		}
		next = Group{kind = .Bullet}
	case .Auto, .Numbered:
		if indented {
			return g, 0, false
		}
		ordinal = item_ordinal(class == .Auto, g.last if g.kind == .Enum else 0, number) or_return
		next = Group{kind = .Enum, last = ordinal}
	case .Bare:
		return g, 0, false
	}
	return next, ordinal, true
}

// A display equation line whose only tail is comments.
doc_display :: proc "contextless" (s: string, start: int, line: string) -> (math: string, next: int, ok: bool) {
	if len(line) < 4 || line[0] != '$' || line[1] != ' ' {
		return "", 0, false
	}
	j := 2
	for j < len(line) && line[j] != '$' {
		j += 1
	}
	if j >= len(line) || j < 3 || line[j - 1] != ' ' {
		return "", 0, false
	}
	x := doc_extent(s, start + j + 1)
	if !x.ok || x.first >= 0 {
		return "", 0, false
	}
	return line[2:j - 1], x.next, true
}
