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
}

Frame_Kind :: enum u8 {
	Plain,
	Frac,
	Sqrt,
}

Math :: struct {
	e:              ^Emitter,
	prev:           Tk,
	first:          bool,
	glue:           bool, // no space before the next token
	script_pending: bool,
	have_operand:   bool,
	depth:          int,
	frames:         [MAX_NEST]Frame_Kind,
	commas:         [MAX_NEST]int,
	tokens:         int,
	fracs:          int,
	sqrts:          int,
	bigs:           int,
	scripts:        int,
}

math_init :: proc(m: ^Math, e: ^Emitter) {
	m^ = {}
	m.e = e
	m.first = true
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
	case .Open, .Open_Frac, .Open_Sqrt, .Comma, .Close:
	}

	// Structure.
	sign_in_script := m.script_pending && kind == .Op && (text == "-" || text == "+")
	if m.script_pending && !sign_in_script {
		switch kind {
		case .Word, .Num, .Open:
		case .Op, .Script, .Open_Frac, .Open_Sqrt, .Comma, .Close:
			return reject(e)
		}
	}
	text_out := text
	switch kind {
	case .Open, .Open_Frac, .Open_Sqrt:
		if m.depth >= MAX_NEST {
			return reject(e)
		}
		m.frames[m.depth] = .Plain
		m.commas[m.depth] = 0
		text_out = "("
		if kind == .Open_Frac {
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
			if m.frames[k] == .Sqrt {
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
	case .Num, .Op:
	}

	// Spacing, fixed by the previous and the current token kinds.
	space := !m.first && !m.glue
	switch kind {
	case .Script, .Close, .Comma:
		space = false
	case .Word, .Num, .Op, .Open, .Open_Frac, .Open_Sqrt:
	}
	if m.prev == .Open || m.prev == .Open_Frac || m.prev == .Open_Sqrt {
		space = false
	}
	if space && !put_byte(e, ' ') {
		return false
	}
	if !put(e, text_out) {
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
	case .Word, .Num:
		m.script_pending = false
		m.have_operand = true
	case .Close:
		m.script_pending = false
		m.have_operand = true
	case .Op:
		if sign_in_script {
			m.glue = true
		} else {
			m.script_pending = false
			m.have_operand = text == "'" || text == "!"
		}
	case .Open, .Open_Frac, .Open_Sqrt:
		m.script_pending = false
		m.have_operand = false
	case .Comma:
		m.have_operand = false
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

// Conservative extent of the emitted formula in points.
math_extent :: proc(m: ^Math) -> (w, h: u64) {
	w = 28 * u64(m.tokens)
	h = 48 + 48 * u64(m.fracs + m.sqrts + m.bigs) + 24 * u64(m.scripts)
	return
}

@(private = "file")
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

LFrame :: enum u8 {
	Num,
	Den,
	Sqrt,
	Group,
}

@(private = "file")
LATEX_WORDS := [?][2]string {
	{"alpha", "alpha"}, {"beta", "beta"}, {"gamma", "gamma"}, {"delta", "delta"}, {"epsilon", "epsilon"},
	{"zeta", "zeta"}, {"eta", "eta"}, {"theta", "theta"}, {"iota", "iota"}, {"kappa", "kappa"},
	{"lambda", "lambda"}, {"mu", "mu"}, {"nu", "nu"}, {"xi", "xi"}, {"pi", "pi"}, {"rho", "rho"},
	{"sigma", "sigma"}, {"tau", "tau"}, {"upsilon", "upsilon"}, {"phi", "phi"}, {"chi", "chi"}, {"psi", "psi"},
	{"omega", "omega"}, {"Gamma", "Gamma"}, {"Delta", "Delta"}, {"Theta", "Theta"}, {"Lambda", "Lambda"},
	{"Xi", "Xi"}, {"Pi", "Pi"}, {"Sigma", "Sigma"}, {"Phi", "Phi"}, {"Psi", "Psi"}, {"Omega", "Omega"},
	{"infty", "infinity"}, {"partial", "partial"}, {"nabla", "nabla"}, {"times", "times"}, {"cdot", "dot"},
	{"pm", "plus.minus"}, {"approx", "approx"}, {"sum", "sum"}, {"prod", "product"}, {"int", "integral"},
	{"sin", "sin"}, {"cos", "cos"}, {"tan", "tan"}, {"log", "log"}, {"ln", "ln"}, {"exp", "exp"}, {"min", "min"},
	{"max", "max"}, {"lim", "lim"},
}

@(private = "file")
LATEX_OPS := [?][2]string{{"leq", "<="}, {"geq", ">="}, {"neq", "!="}, {"to", "->"}, {"Rightarrow", "=>"}}

// The LaTeX math front end without macro expansion. Groups are accepted only
// as the arguments of \frac, \sqrt and scripts.
latex_math :: proc(m: ^Math, s: string) -> bool {
	e := m.e
	stack: [MAX_NEST]LFrame
	sp := 0
	i := 0
	n := len(s)

	skip_ws :: proc(s: string, i: int) -> int {
		k := i
		for k < len(s) && (s[k] == ' ' || s[k] == '\t' || s[k] == '\n' || s[k] == '\r') {
			k += 1
		}
		return k
	}

	for i < n {
		c := s[i]
		switch {
		case c == ' ' || c == '\t' || c == '\n' || c == '\r':
			i += 1
		case is_letter(c):
			if !math_tok(m, .Word, s[i:i + 1]) {
				return false
			}
			i += 1
		case is_digit(c):
			j := i + 1
			if !m.script_pending {
				for j < n && is_digit(s[j]) {
					j += 1
				}
				if j + 1 < n && s[j] == '.' && is_digit(s[j + 1]) {
					j += 1
					for j < n && is_digit(s[j]) {
						j += 1
					}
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
			i = skip_ws(s, i + 1)
			if i < n && s[i] == '{' {
				if sp >= MAX_NEST {
					return reject(e)
				}
				stack[sp] = .Group
				sp += 1
				if !math_tok(m, .Open, "(") {
					return false
				}
				i += 1
			}
		case c == '{':
			return reject(e) // bare groups have no counterpart
		case c == '}':
			if sp == 0 {
				return reject(e)
			}
			switch stack[sp - 1] {
			case .Num:
				if !math_tok(m, .Comma, ",") {
					return false
				}
				i = skip_ws(s, i + 1)
				if i >= n || s[i] != '{' {
					return reject(e)
				}
				stack[sp - 1] = .Den
				i += 1
			case .Den, .Sqrt, .Group:
				if !math_tok(m, .Close, ")") {
					return false
				}
				sp -= 1
				i += 1
			}
		case c == '\\':
			j := i + 1
			for j < n && is_letter(s[j]) {
				j += 1
			}
			if j == i + 1 {
				// control symbols: only thin spaces are accepted
				if j < n && (s[j] == ',' || s[j] == ';' || s[j] == '!' || s[j] == ' ') {
					i = j + 1
					continue
				}
				return reject(e)
			}
			name := s[i + 1:j]
			i = j
			switch name {
			case "frac", "sqrt":
				k := skip_ws(s, i)
				if k >= n || s[k] != '{' || sp >= MAX_NEST {
					return reject(e)
				}
				open_kind := Tk.Open_Sqrt
				stack[sp] = LFrame.Sqrt
				if name == "frac" {
					open_kind = Tk.Open_Frac
					stack[sp] = LFrame.Num
				}
				sp += 1
				if !math_tok(m, open_kind, name) {
					return false
				}
				i = k + 1
			case "left", "right":
				k := skip_ws(s, i)
				if k >= n {
					return reject(e)
				}
				open := name == "left"
				if (open && s[k] == '(') {
					if !math_tok(m, .Open, "(") {
						return false
					}
				} else if (!open && s[k] == ')') {
					if !math_tok(m, .Close, ")") {
						return false
					}
				} else {
					return reject(e)
				}
				i = k + 1
			case:
				found := false
				for pair in LATEX_WORDS {
					if pair[0] == name {
						if !math_tok(m, .Word, pair[1]) {
							return false
						}
						found = true
						break
					}
				}
				if !found {
					for pair in LATEX_OPS {
						if pair[0] == name {
							if !math_tok(m, .Op, pair[1]) {
								return false
							}
							found = true
							break
						}
					}
				}
				if !found {
					return reject(e)
				}
			}
		case:
			if i + 1 < n && op_ok(s[i:i + 2]) && s[i] != '-' {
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
	if sp != 0 {
		return reject(e)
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
