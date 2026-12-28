#+private
package typeset

// The bounded output builder. Every byte that reaches the compiler is appended
// here from a fixed template, a canonical number, an enumerated symbol or an
// escaped literal string. Appends are charged against MAX_EMIT before they
// happen. Source text is never copied through.

import "base:runtime"

Fail :: enum {
	None,
	Reject, // outside the grammar or over a deterministic policy bound
	Oom, // the scratch allocator or the provider budget refused
}

Node_Kind :: enum {
	Heading,
	Para,
	Math,
	Shape,
	Break,
	Item, // one list or enumeration item of a standalone document
}

// Conservative size of one top level node in points.
Node_Est :: struct {
	kind:   Node_Kind,
	w, h:   u64,
	gutter: u64, // width reserved on every wrapped line of an item
}

Emitter :: struct {
	buf:       [dynamic]u8,
	est:       [dynamic]Node_Est,
	fail:      Fail,
	lines:     int, // LF bytes in the emitted body
	relative:  bool, // some dimension was a percentage
	depth:     int, // inline nesting of spans and groups
	tokens:    int, // punctuation tokens, charged with the nodes
	// The command or character of the first refusal that has a place. It borrows
	// from the request body, which outlives the emitter.
	refused:   string,
	// Bytes read by look-ahead and moved by insertions of the LaTeX front end.
	work:      int,
	// What \label and \ref of the LaTeX front end record (latex_refs.odin).
	// lifetime: the names borrow from the request body, which outlives the emitter.
	labels:    [dynamic]Label,
	refs:      [dynamic]Ref,
	target:    Target, // what \label names now
	sections:  [3]int,
	figures:   int,
	tables:    int,
	in_section: bool, // a numbered \section was seen
	orphan:    bool, // a numbered subsection stands before the first \section
	allocator: runtime.Allocator,
}

emitter_init :: proc(e: ^Emitter, a: runtime.Allocator) {
	e^ = {}
	e.allocator = a
	e.buf = make([dynamic]u8, 0, 0, a)
	e.est = make([dynamic]Node_Est, 0, 0, a)
	e.labels = make([dynamic]Label, 0, 0, a)
	e.refs = make([dynamic]Ref, 0, 0, a)
}

emitter_destroy :: proc(e: ^Emitter) {
	delete(e.buf)
	delete(e.est)
	delete(e.labels)
	delete(e.refs)
	e^ = {}
}

reject :: proc(e: ^Emitter) -> bool {
	if e.fail == .None {
		e.fail = .Reject
	}
	return false
}

// Refuses the request because of `what`, a slice of the source.
reject_at :: proc(e: ^Emitter, what: string) -> bool {
	if e.fail != .Oom && e.refused == "" {
		e.refused = what
	}
	return reject(e)
}

oom :: proc(e: ^Emitter) -> bool {
	if e.fail == .None || e.fail == .Reject {
		e.fail = .Oom
	}
	return false
}

put :: proc(e: ^Emitter, s: string) -> bool {
	if e.fail != .None {
		return false
	}
	if !fits(u64(len(e.buf)), MAX_EMIT, u64(len(s))) {
		return reject(e)
	}
	if len(s) == 0 {
		return true
	}
	if _, err := append_string(&e.buf, s); err != nil {
		return oom(e)
	}
	for i in 0 ..< len(s) {
		if s[i] == '\n' {
			e.lines += 1
		}
	}
	return true
}

put_byte :: proc(e: ^Emitter, c: u8) -> bool {
	if e.fail != .None {
		return false
	}
	if !fits(u64(len(e.buf)), MAX_EMIT, 1) {
		return reject(e)
	}
	if _, err := append(&e.buf, c); err != nil {
		return oom(e)
	}
	if c == '\n' {
		e.lines += 1
	}
	return true
}

// Inserts s, which holds no line end, before the output offset at. The bound is
// charged before anything moves.
insert_at :: proc(e: ^Emitter, at: int, s: string) -> bool {
	if e.fail != .None {
		return false
	}
	n := len(e.buf)
	if at < 0 || at > n || !fits(u64(n), MAX_EMIT, u64(len(s))) {
		return reject(e)
	}
	if err := resize(&e.buf, n + len(s)); err != nil {
		return oom(e)
	}
	copy(e.buf[at + len(s):], e.buf[at:n])
	copy(e.buf[at:], s)
	e.work += n - at
	return true
}

// Nodes and punctuation tokens share one bound over the whole request.
charge_token :: proc(e: ^Emitter) -> bool {
	if e.fail != .None {
		return false
	}
	if len(e.est) + e.tokens >= MAX_NODES {
		return reject(e)
	}
	e.tokens += 1
	return true
}

add_node :: proc(e: ^Emitter, kind: Node_Kind, w, h: u64) -> bool {
	return add_estimate(e, Node_Est{kind = kind, w = w, h = h})
}

add_item :: proc(e: ^Emitter, w, h, gutter: u64) -> bool {
	return add_estimate(e, Node_Est{kind = .Item, w = w, h = h, gutter = gutter})
}

add_estimate :: proc(e: ^Emitter, n: Node_Est) -> bool {
	if e.fail != .None {
		return false
	}
	if len(e.est) + e.tokens >= MAX_NODES {
		return reject(e)
	}
	if _, err := append(&e.est, n); err != nil {
		return oom(e)
	}
	return true
}

enter :: proc(e: ^Emitter) -> bool {
	if e.depth >= MAX_NEST {
		return reject(e)
	}
	e.depth += 1
	return true
}

leave :: proc(e: ^Emitter) {
	if e.depth > 0 {
		e.depth -= 1
	}
}

// Width of the scalar at s[i] if admissible in literal text, else 0. Rejects
// control characters other than HT and LF, DEL, C1 controls, line and
// paragraph separators and bidirectional controls. Malformed UTF-8 is refused.
scalar_width :: proc "contextless" (s: string, i: int) -> int {
	n := len(s)
	if i < 0 || i >= n {
		return 0
	}
	c := s[i]
	if c < 0x80 {
		if c < 0x20 && c != '\t' && c != '\n' {
			return 0
		}
		if c == 0x7F {
			return 0
		}
		return 1
	}
	w: int
	switch {
	case c >= 0xC2 && c <= 0xDF:
		w = 2
	case c >= 0xE0 && c <= 0xEF:
		w = 3
	case c >= 0xF0 && c <= 0xF4:
		w = 4
	case:
		return 0
	}
	if i + w > n {
		return 0
	}
	for k in 1 ..< w {
		if s[i + k] & 0xC0 != 0x80 {
			return 0
		}
	}
	// RFC 3629 second byte limits: overlong, surrogates and above U+10FFFF.
	if (c == 0xE0 && s[i + 1] < 0xA0) ||
	   (c == 0xED && s[i + 1] >= 0xA0) ||
	   (c == 0xF0 && s[i + 1] < 0x90) ||
	   (c == 0xF4 && s[i + 1] >= 0x90) {
		return 0
	}
	if c == 0xC2 && s[i + 1] >= 0x80 && s[i + 1] <= 0x9F {
		return 0
	}
	if c == 0xE2 && s[i + 1] == 0x80 && s[i + 2] >= 0xA8 && s[i + 2] <= 0xAE {
		return 0
	}
	if c == 0xE2 && s[i + 1] == 0x81 && s[i + 2] >= 0xA6 && s[i + 2] <= 0xA9 {
		return 0
	}
	return w
}

// Emits a double quoted Typst string literal for s. Only backslash and the
// quote are escaped, HT becomes \t. LF is not admitted in a literal run.
put_literal :: proc(e: ^Emitter, s: string) -> (chars: int, ok: bool) {
	if !put_byte(e, '"') {
		return 0, false
	}
	chars = put_escaped(e, s) or_return
	return chars, put_byte(e, '"')
}

// The inside of a string literal, without its quotes.
put_escaped :: proc(e: ^Emitter, s: string) -> (chars: int, ok: bool) {
	i := 0
	for i < len(s) {
		w := scalar_width(s, i)
		if w == 0 || s[i] == '\n' {
			return 0, reject(e)
		}
		switch s[i] {
		case '\\':
			if !put(e, "\\\\") {
				return 0, false
			}
		case '"':
			if !put(e, "\\\"") {
				return 0, false
			}
		case '\t':
			if !put(e, "\\t") {
				return 0, false
			}
		case:
			if !put(e, s[i:i + w]) {
				return 0, false
			}
		}
		chars += 1
		i += w
	}
	return chars, true
}

// A text run as markup content: #"literal".
put_text_run :: proc(e: ^Emitter, s: string) -> (chars: int, ok: bool) {
	if len(s) == 0 {
		return 0, true
	}
	if len(s) > MAX_TEXT_RUN {
		return 0, reject(e)
	}
	if !put_byte(e, '#') {
		return 0, false
	}
	return put_literal(e, s)
}

// Canonical decimal of milli units, trailing fractional zeros removed.
put_milli :: proc(e: ^Emitter, milli: u64) -> bool {
	digits: [24]u8
	n := 0
	whole := milli / 1000
	frac := milli % 1000
	if whole == 0 {
		digits[n] = '0'
		n += 1
	} else {
		tmp: [20]u8
		k := 0
		for whole > 0 {
			tmp[k] = u8('0' + whole % 10)
			whole /= 10
			k += 1
		}
		for k > 0 {
			k -= 1
			digits[n] = tmp[k]
			n += 1
		}
	}
	if frac != 0 {
		digits[n] = '.'
		n += 1
		f := [3]u8{u8('0' + frac / 100), u8('0' + frac / 10 % 10), u8('0' + frac % 10)}
		last := 3
		for last > 0 && f[last - 1] == '0' {
			last -= 1
		}
		for k in 0 ..< last {
			digits[n] = f[k]
			n += 1
		}
	}
	return put(e, string(digits[:n]))
}
