#+private
package typeset

// Typed math. Two front ends (Typst math and LaTeX math) feed one validating
// token sink that owns structure and canonical spacing. Nothing from the source
// is spliced: letters and numbers are re-emitted, words come from an allowlist
// and operators from a fixed set. Nesting is bounded by MAX_NEST and every
// cursor advance is at least one byte.

Tk :: enum {
	Word,
	Num,
	Op,
	Script,
	Open,
	Open_Frac,
	Open_Sqrt,
	Comma,
	Close,
	Symbol, // a fixed operand from a table, emitted as written
	Str, // a literal run of text, quoted and escaped
	Open_Call, // a one argument function of a table
	// Used by the LaTeX front end only.
	Open_Text, // writes the given opener and pushes a frame
	Close_Text, // writes the given closer and pops it
	Sep, // a separator: ends the current operand
	Delim, // a delimiter of lr: written, but no operand
	Style, // opens a call that the front end closes with End, without a frame
	End, // closes a call that has no frame
}

Frame_Kind :: enum u8 {
	Plain,
	Frac,
	Sqrt,
	Call,
}

Math :: struct {
	e:              ^Emitter,
	prev:           Tk,
	first:          bool,
	glue:           bool, // no space before the next token
	script_pending: bool,
	have_operand:   bool,
	depth:          int,
	atom:           int, // output offset of the last complete operand, or -1
	open_at:        [MAX_NEST]int, // output offset of each open frame
	in_script:      [MAX_NEST]bool, // the frame is the operand of a script
	frames:         [MAX_NEST]Frame_Kind,
	commas:         [MAX_NEST]int,
	tokens:         int,
	fracs:          int,
	sqrts:          int,
	bigs:           int,
	scripts:        int,
	extra_width:    u64,
	extra_height:   u64,
}

math_init :: proc(m: ^Math, e: ^Emitter) {
	m^ = {}
	m.e = e
	m.first = true
	m.atom = -1
}

// Enumerated words. Single ASCII letters are always accepted.
@(private = "file")
WORDS := [?]string {
	"alpha", "beta", "gamma", "delta", "epsilon", "zeta", "eta", "theta", "iota", "kappa", "lambda", "mu", "nu",
	"xi", "pi", "rho", "sigma", "tau", "upsilon", "phi", "chi", "psi", "omega", "Gamma", "Delta", "Theta",
	"Lambda", "Xi", "Pi", "Sigma", "Phi", "Psi", "Omega", "infinity", "partial", "nabla", "times", "dot",
	"plus.minus", "approx", "sum", "product", "integral", "sin", "cos", "tan", "log", "ln", "exp", "min", "max",
	"lim",
}

@(private = "file")
BIG_WORDS := [?]string{"sum", "product", "integral"}

word_ok :: proc "contextless" (w: string) -> bool {
	if len(w) == 1 {
		c := w[0]
		return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
	}
	for x in WORDS {
		if x == w {
			return true
		}
	}
	return false
}

@(private = "file")
is_big :: proc "contextless" (w: string) -> bool {
	for x in BIG_WORDS {
		if x == w {
			return true
		}
	}
	return false
}

@(private = "file")
OPS := [?]string{"+", "-", "*", "/", "=", "<", ">", "!", "'", "|", ":", ".", "<=", ">=", "!=", "->", "=>"}

op_ok :: proc "contextless" (o: string) -> bool {
	for x in OPS {
		if x == o {
			return true
		}
	}
	return false
}

// One token. Returns false and records the failure on the emitter.
math_tok :: proc(m: ^Math, kind: Tk, text: string) -> bool {
	e := m.e
	if e.fail != .None {
		return false
	}
	if m.tokens >= MAX_NODES {
		return reject(e)
	}
	switch kind {
	case .Word:
		if !word_ok(text) {
			// A single non-ASCII scalar is admitted as a literal symbol.
			if len(text) < 2 || scalar_width(text, 0) != len(text) || text[0] < 0x80 {
				return reject(e)
			}
		}
	case .Num:
		if len(text) == 0 || len(text) > 32 {
			return reject(e)
		}
		for i in 0 ..< len(text) {
			c := text[i]
			if !(c >= '0' && c <= '9') && c != '.' {
				return reject(e)
			}
		}
	case .Op:
		if !op_ok(text) {
			return reject(e)
		}
	case .Script:
		if !m.have_operand || m.script_pending {
			return reject(e)
		}
	case .Open, .Open_Frac, .Open_Sqrt, .Comma, .Close, .Symbol, .Str, .Open_Call, .Open_Text, .Close_Text, .Sep, .Delim,
	     .Style, .End:
	}

	// Structure.
	sign_in_script := m.script_pending && kind == .Op && (text == "-" || text == "+")
	if m.script_pending && !sign_in_script {
		switch kind {
		case .Word, .Num, .Open, .Symbol, .Str, .Open_Call, .Open_Text:
		case .Op, .Script, .Open_Frac, .Open_Sqrt, .Comma, .Close, .Close_Text, .Sep, .Delim, .Style, .End:
			return reject(e)
		}
	}
	text_out := text
	switch kind {
	case .Open, .Open_Frac, .Open_Sqrt, .Open_Call, .Open_Text:
		if m.depth >= MAX_NEST {
			return reject(e)
		}
		m.frames[m.depth] = .Plain
		m.commas[m.depth] = 0
		text_out = "("
		if kind == .Open_Call || kind == .Open_Text {
			m.frames[m.depth] = .Call
			text_out = text
		} else if kind == .Open_Frac {
			m.frames[m.depth] = .Frac
			m.fracs += 1
			text_out = "frac("
		} else if kind == .Open_Sqrt {
			m.frames[m.depth] = .Sqrt
			m.sqrts += 1
			text_out = "sqrt("
		}
		m.depth += 1
	case .Comma:
		text_out = ","
		if m.depth > 0 {
			k := m.depth - 1
			if m.frames[k] == .Sqrt || m.frames[k] == .Call {
				return reject(e)
			}
			m.commas[k] += 1
			if m.frames[k] == .Frac && m.commas[k] > 1 {
				return reject(e)
			}
		}
	case .Close:
		text_out = ")"
		if m.depth == 0 {
			return reject(e)
		}
		k := m.depth - 1
		if m.frames[k] == .Frac && m.commas[k] != 1 {
			return reject(e)
		}
		m.depth -= 1
	case .Close_Text:
		if m.depth == 0 {
			return reject(e)
		}
		m.depth -= 1
	case .Script:
		text_out = text
		if text != "^" && text != "_" {
			return reject(e)
		}
		m.scripts += 1
	case .Word:
		if is_big(text) {
			m.bigs += 1
		}
	case .Num, .Op, .Symbol, .Str, .Sep, .Delim, .Style, .End:
	}

	// Spacing, fixed by the previous and the current token kinds.
	space := !m.first && !m.glue
	switch kind {
	case .Script, .Close, .Comma, .Close_Text, .Sep, .End:
		space = false
	case .Word, .Num, .Op, .Open, .Open_Frac, .Open_Sqrt, .Symbol, .Str, .Open_Call, .Open_Text, .Delim, .Style:
	}
	if m.prev == .Open || m.prev == .Open_Frac || m.prev == .Open_Sqrt || m.prev == .Open_Call || m.prev == .Open_Text ||
	   m.prev == .Style {
		space = false
	}
	if space && !put_byte(e, ' ') {
		return false
	}
	start := len(e.buf)
	was_pending := m.script_pending
	if kind == .Str {
		if _, ok := put_literal(e, text_out); !ok {
			return false
		}
	} else if !put(e, text_out) {
		return false
	} else if kind == .Open_Call && !put_byte(e, '(') {
		return false
	}

	// State after the token.
	m.first = false
	m.prev = kind
	m.tokens += 1
	m.glue = false
	switch kind {
	case .Script:
		m.script_pending = true
		m.have_operand = false
		m.glue = true
	case .Word, .Num, .Symbol, .Str:
		m.script_pending = false
		m.have_operand = true
	case .Close, .Close_Text, .End:
		m.script_pending = false
		m.have_operand = true
	case .Op:
		if sign_in_script {
			m.glue = true
		} else {
			m.script_pending = false
			m.have_operand = text == "'" || text == "!"
		}
	case .Open, .Open_Frac, .Open_Sqrt, .Open_Call, .Open_Text:
		m.script_pending = false
		m.have_operand = false
	case .Comma, .Sep, .Delim, .Style:
		m.have_operand = false
	}
	// What \limits would wrap: the last complete operand that no script holds.
	switch kind {
	case .Word, .Num, .Symbol, .Str:
		if was_pending {
			m.atom = -1
		} else if !(kind == .Symbol && len(text) > 0 && text[0] == '\'') {
			m.atom = start // primes stay with their base
		}
	case .Op:
		if text != "'" && text != "!" {
			m.atom = -1
		}
	case .Open, .Open_Frac, .Open_Sqrt, .Open_Call, .Open_Text:
		m.atom = -1
		m.open_at[m.depth - 1] = start
		m.in_script[m.depth - 1] = was_pending
	case .Close, .Close_Text:
		m.atom = -1 if m.in_script[m.depth] else m.open_at[m.depth]
	case .Script, .Comma, .Sep, .Delim, .Style, .End:
		m.atom = -1
	}
	return true
}

math_finish :: proc(m: ^Math) -> bool {
	if m.e.fail != .None {
		return false
	}
	if m.depth != 0 || m.script_pending || m.tokens == 0 {
		return reject(m.e)
	}
	return true
}

// Inserts text into the formula at an offset that the front end remembered. What
// \limits would wrap is then wrapped.
math_insert :: proc(m: ^Math, at: int, s: string) -> bool {
	m.atom = -1
	return insert_at(m.e, at, s)
}

// Conservative extent of the emitted formula in points.
math_extent :: proc(m: ^Math) -> (w, h: u64) {
	w = 28 * u64(m.tokens) + m.extra_width
	h = 48 + 48 * u64(m.fracs + m.sqrts + m.bigs) + 24 * u64(m.scripts) + m.extra_height
	return
}

is_letter :: proc "contextless" (c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
}

@(private = "file")
is_digit :: proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9'
}

// The Typst math front end. s is the formula source without delimiters.
typst_math :: proc(m: ^Math, s: string) -> bool {
	e := m.e
	i := 0
	n := len(s)
	for i < n {
		c := s[i]
		switch {
		case c == ' ' || c == '\t' || c == '\n' || c == '\r':
			i += 1
		case is_letter(c):
			j := i
			for j < n && is_letter(s[j]) {
				j += 1
			}
			// plus.minus style dotted names
			for dots := 0; dots < 2 && j + 1 < n && s[j] == '.' && is_letter(s[j + 1]); dots += 1 {
				j += 1
				for j < n && is_letter(s[j]) {
					j += 1
				}
			}
			w := s[i:j]
			if w == "frac" || w == "sqrt" {
				if j >= n || s[j] != '(' {
					return reject(e)
				}
				open_kind := Tk.Open_Sqrt
				if w == "frac" {
					open_kind = Tk.Open_Frac
				}
				if !math_tok(m, open_kind, w) {
					return false
				}
				j += 1
			} else if len(w) == 1 || word_ok(w) {
				if !math_tok(m, .Word, w) {
					return false
				}
			} else {
				return reject(e)
			}
			i = j
		case is_digit(c):
			j := i
			for j < n && is_digit(s[j]) {
				j += 1
			}
			if j + 1 < n && s[j] == '.' && is_digit(s[j + 1]) {
				j += 1
				for j < n && is_digit(s[j]) {
					j += 1
				}
			}
			if !math_tok(m, .Num, s[i:j]) {
				return false
			}
			i = j
		case c == '(':
			if !math_tok(m, .Open, "(") {
				return false
			}
			i += 1
		case c == ')':
			if !math_tok(m, .Close, ")") {
				return false
			}
			i += 1
		case c == ',':
			if !math_tok(m, .Comma, ",") {
				return false
			}
			i += 1
		case c == '^' || c == '_':
			if !math_tok(m, .Script, s[i:i + 1]) {
				return false
			}
			i += 1
		case c >= 0x80:
			w := scalar_width(s, i)
			if w < 2 {
				return reject(e)
			}
			if !math_tok(m, .Word, s[i:i + w]) {
				return false
			}
			i += w
		case:
			if i + 1 < n && op_ok(s[i:i + 2]) {
				if !math_tok(m, .Op, s[i:i + 2]) {
					return false
				}
				i += 2
			} else if op_ok(s[i:i + 1]) {
				if !math_tok(m, .Op, s[i:i + 1]) {
					return false
				}
				i += 1
			} else {
				return reject(e)
			}
		}
	}
	return math_finish(m)
}

// A complete display equation: "$ ... $".
emit_display :: proc(e: ^Emitter, front: proc(m: ^Math, s: string) -> bool, src: string) -> bool {
	m: Math
	math_init(&m, e)
	if !put(e, "$ ") || !front(&m, src) || !put(e, " $") {
		return false
	}
	w, h := math_extent(&m)
	return add_node(e, .Math, w, h)
}
