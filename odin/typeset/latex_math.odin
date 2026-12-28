#+private
package typeset

// The LaTeX math front end without macro expansion. One forward pass with one
// stack of frames feeds the typed sink of math.odin, one frame per open sink
// frame (MAX_NEST). Only \over, \choose, \limits and \nolimits look back: they
// insert text at a remembered output offset. Every look-ahead adds the bytes it
// reads to Emitter.work.

LKind :: enum u8 {
	Num,
	Den,
	Sqrt,
	Group, // the braces of a script
	Arg, // the argument of a command
	Bare, // braces that no command owns
	Left, // a \left pair
	Env,
}

Math_Env :: enum u8 {
	Cases,
	Matrix,
	Aligned,
	Align, // the formula of an align block
}

// A segment is the content of one brace group, one \left pair, one cell or the
// whole formula.
LFrame :: struct {
	kind:       LKind,
	env:        Math_Env, // of an Env frame
	name:       string, // of an Env frame, what \end must repeat
	closer:     string, // what closes the sink frame
	infix:      bool, // \over or \choose was used in this segment
	no_infix:   bool, // a \middle stands before this segment
	styled:     bool, // \displaystyle or \textstyle is open in this segment
	row:        bool, // a `\\` was read and its separator is not written yet
	amps:       int, // `&` in this row
	at:         int, // source offset of the opener, for a refusal
	seg:        int, // output offset where the segment starts
	tokens:     int, // m.tokens at that point
	over_at:    int, // source offset of \over
	paired:     int, // raw openers of this segment that still need a closer
	paired_at:  int, // source offset of the first of them
	den_mark:   int, // m.tokens after its separator
	style_mark: int, // m.tokens after the style opener
	mark:       int, // m.tokens after the lr opener
}

BARE_OPEN :: "class(\"normal\", "
MATRIX_ROW :: ";"
MATRIX_COL :: ","
PAIR_GAP :: "& wide"
ALIGNED_OPEN :: "mat(delim: #none, row-gap: #0.65em, display("

MAX_CELL_AMPS :: 63

@(private = "file")
INFIX := [?][2]string{{"over", "frac("}, {"choose", "binom("}}

@(private = "file")
LIMITS := [?][2]string{{"limits", "limits("}, {"nolimits", "scripts("}}

@(private = "file")
SIGNS := [?][2]string{{"(", "\\("}, {")", "\\)"}, {"[", "\\["}, {"]", "\\]"}, {";", "\\;"}, {",", "\\,"}}

@(private = "file")
LATEX_WORDS := [?][2]string {
	{"alpha", "alpha"}, {"beta", "beta"}, {"gamma", "gamma"}, {"delta", "delta"}, {"epsilon", "epsilon.alt"},
	{"varepsilon", "epsilon"}, {"varphi", "phi"},
	{"zeta", "zeta"}, {"eta", "eta"}, {"theta", "theta"}, {"iota", "iota"}, {"kappa", "kappa"},
	{"lambda", "lambda"}, {"mu", "mu"}, {"nu", "nu"}, {"xi", "xi"}, {"pi", "pi"}, {"rho", "rho"},
	{"sigma", "sigma"}, {"tau", "tau"}, {"upsilon", "upsilon"}, {"phi", "phi.alt"}, {"chi", "chi"}, {"psi", "psi"},
	{"omega", "omega"}, {"Gamma", "Gamma"}, {"Delta", "Delta"}, {"Theta", "Theta"}, {"Lambda", "Lambda"},
	{"Xi", "Xi"}, {"Pi", "Pi"}, {"Sigma", "Sigma"}, {"Phi", "Phi"}, {"Psi", "Psi"}, {"Omega", "Omega"},
	{"infty", "infinity"}, {"partial", "partial"}, {"nabla", "nabla"}, {"times", "times"}, {"cdot", "dot"},
	{"pm", "plus.minus"}, {"approx", "approx"}, {"sum", "sum"}, {"prod", "product"}, {"int", "integral"},
	{"sin", "sin"}, {"cos", "cos"}, {"tan", "tan"}, {"log", "log"}, {"ln", "ln"}, {"exp", "exp"}, {"min", "min"},
	{"max", "max"}, {"lim", "lim"},
}

// Names written as they stand, before the generated table is searched.
@(private = "file")
SIGN_NAMES := [?][2]string {
	{"implies", "==>"}, {"Longrightarrow", "==>"}, {"impliedby", "<=="}, {"Longleftarrow", "<=="},
	{"gets", "<-"}, {"leftarrow", "<-"}, {"leftrightarrow", "<->"}, {"Leftrightarrow", "<=>"},
	{"longrightarrow", "-->"}, {"longleftarrow", "<--"}, {"longleftrightarrow", "<-->"},
	{"Longleftrightarrow", "<==>"}, {"mapsto", "|->"}, {"coloneqq", ":="}, {"lbrace", "\\{"}, {"rbrace", "\\}"},
	{"langle", "chevron.l"}, {"rangle", "chevron.r"},
}

@(private = "file")
LATEX_OPS := [?][2]string{{"leq", "<="}, {"geq", ">="}, {"neq", "!="}, {"to", "->"}, {"Rightarrow", "=>"}}

// Commands with one argument and the Typst function of each.
@(private = "file")
LATEX_CALLS := [?][2]string {
	{"hat", "hat"}, {"bar", "macron"}, {"vec", "arrow"}, {"dot", "dot"}, {"ddot", "dot.double"}, {"tilde", "tilde"},
	{"widetilde", "tilde"}, {"widehat", "hat"}, {"overline", "overline"}, {"underline", "underline"}, {"mathbb", "bb"},
	{"mathcal", "cal"}, {"mathfrak", "frak"}, {"mathrm", "upright"}, {"mathsf", "sans"}, {"mathtt", "mono"},
	{"mathit", "italic"}, {"mathbf", "bold"}, {"check", "caron"}, {"v", "caron"}, {"widecheck", "caron"},
	{"breve", "breve"}, {"u", "breve"}, {"acute", "acute"}, {"grave", "grave"}, {"dddot", "dot.triple"},
	{"ddddot", "dot.quad"}, {"H", "acute.double"}, {"r", "circle"}, {"overrightarrow", "arrow"},
	{"overleftarrow", "arrow.l"}, {"boldsymbol", "bold"}, {"bm", "bold"}, {"bold", "bold"}, {"pmb", "bold"},
	{"Bbb", "bb"}, {"mathnormal", "italic"}, {"cancel", "cancel"}, {"not", "cancel"},
}

// Name, opener and closer of the commands with two arguments.
@(private = "file")
FRACTIONS := [?][3]string {
	{"frac", "frac(", ")"}, {"dfrac", "display(frac(", "))"}, {"tfrac", "inline(frac(", "))"}, {"binom", "binom(", ")"},
}

@(private = "file")
Env_Row :: struct {
	name:  string,
	env:   Math_Env,
	open:  string,
	close: string,
}

@(private = "file")
ENVS := [?]Env_Row {
	{"cases", .Cases, "cases(", ")"},
	{"matrix", .Matrix, "mat(delim: #none, ", ")"},
	{"pmatrix", .Matrix, "mat(delim: \"(\", ", ")"},
	{"bmatrix", .Matrix, "mat(delim: \"[\", ", ")"},
	{"Bmatrix", .Matrix, "mat(delim: \"{\", ", ")"},
	{"vmatrix", .Matrix, "mat(delim: \"|\", ", ")"},
	{"Vmatrix", .Matrix, "mat(delim: \"‖\", ", ")"},
	{"aligned", .Aligned, ALIGNED_OPEN, "))"},
	{"split", .Aligned, ALIGNED_OPEN, "))"},
}

latex_symbol :: proc "contextless" (name: string) -> (symbol: Latex_Symbol, ok: bool) {
	lo, hi := 0, len(LATEX_SYMBOLS)
	for lo < hi {
		mid := (lo + hi) / 2
		switch {
		case name < LATEX_SYMBOLS[mid].name:
			hi = mid
		case name > LATEX_SYMBOLS[mid].name:
			lo = mid + 1
		case:
			return LATEX_SYMBOLS[mid], true
		}
	}
	return {}, false
}

// The plain text of `\text{…}`. What TeX would change in it is refused.
@(private = "file")
text_argument :: proc "contextless" (t: string) -> (ok: bool, bad: int) {
	for i in 0 ..< len(t) {
		switch t[i] {
		case '\\', '{', '}', '$', '%', '#', '&', '^', '_', '~', '`', '\'', '"', '\n':
			return false, i
		case '-':
			if i + 1 < len(t) && t[i + 1] == '-' {
				return false, i
			}
		}
	}
	return len(t) > 0, 0
}

@(private = "file")
LParser :: struct {
	m:     ^Math,
	s:     string,
	sp:    int,
	at:    int, // position of the token that is being read
	root:  LFrame,
	stack: [MAX_NEST]LFrame,
}

@(private = "file")
is_blank :: proc "contextless" (c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

@(private = "file")
is_digit :: proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9'
}

// Skips blanks and comments.
@(private = "file")
skip :: proc(l: ^LParser, i: int) -> int {
	s := l.s
	k := i
	for k < len(s) {
		if is_blank(s[k]) {
			k += 1
		} else if s[k] == '%' {
			for k < len(s) && s[k] != '\n' {
				k += 1
			}
		} else {
			break
		}
	}
	l.m.e.work += k - i
	return k
}

@(private = "file")
top :: proc(l: ^LParser) -> ^LFrame {
	if l.sp > 0 {
		return &l.stack[l.sp - 1]
	}
	return &l.root
}

// Refuses at the command or character at s[at].
@(private = "file")
no :: proc(l: ^LParser, at: int) -> bool {
	return reject_at(l.m.e, latex_word(l.s, min(at, len(l.s) - 1)))
}

@(private = "file")
tok :: proc(l: ^LParser, kind: Tk, text: string) -> bool {
	return math_tok(l.m, kind, text)
}

@(private = "file")
new_segment :: proc(l: ^LParser) {
	f := top(l)
	f.seg = len(l.m.e.buf)
	f.tokens = l.m.tokens
	f.infix = false
	f.styled = false
	f.paired = 0
}

// Whether nothing was written into the segment.
@(private = "file")
segment_empty :: proc(l: ^LParser) -> bool {
	f := top(l)
	return l.m.tokens == f.tokens && !f.infix && !f.styled
}

// Closes what \displaystyle and \over opened.
@(private = "file")
close_segment :: proc(l: ^LParser) -> bool {
	f := top(l)
	if f.paired > 0 {
		return no(l, f.paired_at)
	}
	if f.infix && l.m.tokens == f.den_mark {
		return no(l, f.over_at)
	}
	if f.styled {
		if l.m.tokens == f.style_mark {
			tok(l, .Symbol, "zws") or_return
		}
		tok(l, .End, ")") or_return
	}
	if f.infix {
		tok(l, .End, ")") or_return
	}
	return true
}

@(private = "file")
push :: proc(l: ^LParser, kind: LKind, opener, closer: string, at: int, call := false) -> bool {
	if l.sp >= MAX_NEST {
		return no(l, at)
	}
	tok(l, .Open_Call if call else .Open_Text, opener) or_return
	l.stack[l.sp] = LFrame{kind = kind, closer = closer, at = at}
	l.sp += 1
	new_segment(l)
	return true
}

// Closes the top frame and its sink frame. An empty argument is written as zws.
@(private = "file")
pop :: proc(l: ^LParser) -> bool {
	f := top(l)
	empty := segment_empty(l)
	switch f.kind {
	case .Left:
	case .Env:
		empty = empty && (f.env == .Matrix || f.amps == 0)
	case .Num, .Den, .Sqrt, .Group, .Arg, .Bare:
	}
	close_segment(l) or_return
	if empty && f.kind != .Left {
		tok(l, .Symbol, "zws") or_return
	}
	tok(l, .Close_Text, f.closer) or_return
	l.sp -= 1
	return true
}

// The separator of a pending `\\`.
@(private = "file")
flush_row :: proc(l: ^LParser) -> bool {
	f := top(l)
	empty := segment_empty(l) && (f.env == .Matrix || (f.env != .Align && f.amps == 0))
	close_segment(l) or_return
	if empty {
		tok(l, .Symbol, "zws") or_return
	}
	switch f.env {
	case .Cases:
		tok(l, .Sep, ",") or_return
	case .Matrix:
		tok(l, .Sep, MATRIX_ROW) or_return
	case .Aligned:
		tok(l, .Sep, "); display(") or_return
	case .Align:
		put_byte(l.m.e, ' ') or_return
		tok(l, .Sep, "\\") or_return
	}
	f.row = false
	f.amps = 0
	new_segment(l)
	return true
}

@(private = "file")
ampersand :: proc(l: ^LParser, at: int) -> bool {
	f := top(l)
	if f.kind != .Env || f.amps >= (1 if f.env == .Cases else MAX_CELL_AMPS) {
		return no(l, at)
	}
	empty := f.env == .Matrix && segment_empty(l)
	close_segment(l) or_return
	if empty {
		tok(l, .Symbol, "zws") or_return
	}
	switch f.env {
	case .Cases:
		put_byte(l.m.e, ' ') or_return
		tok(l, .Sep, "&") or_return
	case .Matrix:
		tok(l, .Sep, MATRIX_COL) or_return
	case .Aligned, .Align:
		put_byte(l.m.e, ' ') or_return
		tok(l, .Sep, "&" if f.amps % 2 == 0 else PAIR_GAP) or_return
	}
	f.amps += 1
	new_segment(l)
	return true
}

// A sign that is written as it stands. Bars are set as ordinary signs, so that
// Typst neither pairs nor spaces them.
@(private = "file")
latex_sign :: proc(l: ^LParser, bar: string) -> bool {
	tok(l, .Symbol, BARE_OPEN) or_return
	return put(l.m.e, bar) && put_byte(l.m.e, ')')
}

// A command that is a plain symbol or operator. handled is false for any other.
@(private = "file")
emit_name :: proc(l: ^LParser, name: string) -> (handled, ok: bool) {
	for pair in LATEX_WORDS {
		if pair[0] == name {
			return true, tok(l, .Word if word_ok(pair[1]) else .Symbol, pair[1])
		}
	}
	for pair in SIGN_NAMES {
		if pair[0] == name {
			return true, tok(l, .Symbol, pair[1])
		}
	}
	for pair in LATEX_OPS {
		if pair[0] == name {
			return true, tok(l, .Op, pair[1])
		}
	}
	if name == "Vert" || name == "lVert" || name == "rVert" {
		return true, latex_sign(l, "||")
	}
	symbol, found := latex_symbol(name)
	if !found {
		return false, true
	}
	if symbol.typst == "|" || symbol.typst == "||" {
		return true, latex_sign(l, symbol.typst)
	}
	if !tok(l, .Op if symbol.op else .Symbol, symbol.typst) {
		return true, false
	}
	// lifetime: l owns the selected frame.
	f := top(l)
	switch symbol.typst {
	case "⌊", "⌈", "⟮", "⦃", "⌞", "⌜":
		if f.paired == 0 {
			f.paired_at = l.at
		}
		f.paired += 1
		l.m.atom = -1
	case "⌋", "⌉", "⟯", "⦄", "⌟", "⌝", "⎱":
		f.paired = max(f.paired - 1, 0)
		l.m.atom = -1
	}
	return true, true
}

@(private = "file")
name_end :: proc "contextless" (s: string, i: int) -> int {
	j := i
	for j < len(s) && is_letter(s[j]) {
		j += 1
	}
	return j
}

// An argument of one token without braces. ok is false for anything else. sign
// admits an operator sign, as after \not.
@(private = "file")
one_token :: proc(l: ^LParser, k: int, sign: bool) -> (next: int, ok: bool) {
	s := l.s
	if k >= len(s) {
		return k, false
	}
	c := s[k]
	switch {
	case is_letter(c):
		return k + 1, tok(l, .Word, s[k:k + 1])
	case is_digit(c):
		return k + 1, tok(l, .Num, s[k:k + 1])
	case sign && (c == '=' || c == '<' || c == '>'):
		return k + 1, tok(l, .Op, s[k:k + 1])
	case c == '\\':
		j := name_end(s, k + 1)
		if j == k + 1 {
			return k, false
		}
		handled, fine := emit_name(l, s[k + 1:j])
		return j, handled && fine
	}
	return k, false
}

// Reads the start of the argument of the top frame: a brace, or one token,
// after which the frame ends.
@(private = "file")
argument :: proc(l: ^LParser, i: int, sign := false) -> (next: int, ok: bool) {
	k := skip(l, i)
	if k < len(l.s) && l.s[k] == '{' {
		return k + 1, true
	}
	at := top(l).at
	after, fine := one_token(l, k, sign)
	if !fine {
		return k, no(l, at)
	}
	return argument_end(l, after)
}

@(private = "file")
argument_end :: proc(l: ^LParser, i: int) -> (next: int, ok: bool) {
	f := top(l)
	if f.kind != .Num {
		return i, pop(l)
	}
	empty := segment_empty(l)
	close_segment(l) or_return
	if empty {
		tok(l, .Symbol, "zws") or_return
	}
	tok(l, .Sep, ",") or_return
	f.kind = .Den
	new_segment(l)
	return argument(l, i)
}

@(private = "file")
Delim :: struct {
	typst:   string,
	classed: bool, // needs class("opening") or class("closing")
	none:    bool,
	next:    int,
}

// The delimiter at s[k] after \left, \right or \middle.
@(private = "file")
delimiter :: proc(l: ^LParser, k: int) -> (d: Delim, ok: bool) {
	s := l.s
	if k >= len(s) {
		return d, false
	}
	d.next = k + 1
	switch s[k] {
	case '(':
		d.typst = "\\("
	case ')':
		d.typst = "\\)"
	case '[':
		d.typst = "\\["
	case ']':
		d.typst = "\\]"
	case '|':
		d.typst = "|"
	case '<':
		d.typst = "chevron.l"
	case '>':
		d.typst = "chevron.r"
	case '/':
		d.typst, d.classed = "\\/", true
	case '.':
		d.none = true
	case '\\':
		j := name_end(s, k + 1)
		if j == k + 1 {
			if j >= len(s) {
				return d, false
			}
			d.next = k + 2
			switch s[j] {
			case '{':
				d.typst = "\\{"
			case '}':
				d.typst = "\\}"
			case '|':
				d.typst = "||"
			case:
				return d, false
			}
			return d, true
		}
		d.next = j
		switch s[k + 1:j] {
		case "lbrace":
			d.typst = "\\{"
		case "rbrace":
			d.typst = "\\}"
		case "lbrack":
			d.typst = "\\["
		case "rbrack":
			d.typst = "\\]"
		case "vert", "lvert", "rvert":
			d.typst = "|"
		case "Vert", "lVert", "rVert":
			d.typst = "||"
		case "langle":
			d.typst = "chevron.l"
		case "rangle":
			d.typst = "chevron.r"
		case "lfloor":
			d.typst = "\\⌊"
		case "rfloor":
			d.typst = "\\⌋"
		case "lceil":
			d.typst = "\\⌈"
		case "rceil":
			d.typst = "\\⌉"
		case "lgroup":
			d.typst = "\\⟮"
		case "rgroup":
			d.typst = "\\⟯"
		case "backslash":
			d.typst, d.classed = "backslash", true
		case "uparrow":
			d.typst, d.classed = "arrow.t", true
		case "downarrow":
			d.typst, d.classed = "arrow.b", true
		case "updownarrow":
			d.typst, d.classed = "arrow.t.b", true
		case "Uparrow":
			d.typst, d.classed = "arrow.t.double", true
		case "Downarrow":
			d.typst, d.classed = "arrow.b.double", true
		case "Updownarrow":
			d.typst, d.classed = "arrow.t.b.double", true
		case:
			return d, false
		}
	case:
		return d, false
	}
	return d, true
}

@(private = "file")
put_delimiter :: proc(l: ^LParser, d: Delim, side: string) -> bool {
	if d.none {
		return true
	}
	if d.classed {
		tok(l, .Delim, "class(\"") or_return
		return put(l.m.e, side) && put(l.m.e, "\", ") && put(l.m.e, d.typst) && put_byte(l.m.e, ')')
	}
	return tok(l, .Delim, d.typst)
}

// \operatorname{w}: letters, digits, hyphens and thin spaces.
@(private = "file")
operator_name :: proc(l: ^LParser, i, cmd: int) -> (next: int, ok: bool) {
	s := l.s
	k := i
	limits := k < len(s) && s[k] == '*'
	if limits {
		k += 1
	}
	k = skip(l, k)
	if k >= len(s) || s[k] != '{' {
		return k, no(l, cmd)
	}
	j := k + 1
	for j < len(s) && s[j] != '}' {
		c := s[j]
		if is_letter(c) || is_digit(c) || c == '-' {
			j += 1
		} else if c == '\\' && j + 1 < len(s) && s[j + 1] == ',' {
			j += 2
		} else {
			return j, no(l, cmd)
		}
	}
	l.m.e.work += j - k
	if j >= len(s) || j == k + 1 {
		return j, no(l, cmd)
	}
	tok(l, .Symbol, "op(\"") or_return
	for p := k + 1; p < j; p += 1 {
		if s[p] == '\\' {
			put(l.m.e, "\" thin \"") or_return
			p += 1
		} else {
			put_byte(l.m.e, s[p]) or_return
		}
	}
	put(l.m.e, "\", limits: #true)" if limits else "\")") or_return
	return j + 1, true
}

@(private = "file")
environment :: proc(l: ^LParser, i, cmd: int) -> (next: int, ok: bool) {
	s := l.s
	if i >= len(s) || s[i] != '{' {
		return i, no(l, cmd)
	}
	name, after := env_name(s, i + 1)
	l.m.e.work += after - i
	for row in ENVS {
		if row.name == name {
			push(l, .Env, row.open, row.close, cmd) or_return
			f := top(l)
			f.env, f.name = row.env, name
			return after, true
		}
	}
	return i, no(l, cmd)
}

@(private = "file")
environment_end :: proc(l: ^LParser, i, cmd: int) -> (next: int, ok: bool) {
	s := l.s
	if i >= len(s) || s[i] != '{' {
		return i, no(l, cmd)
	}
	name, after := env_name(s, i + 1)
	l.m.e.work += after - i
	f := top(l)
	if l.sp == 0 || f.kind != .Env || f.name != name {
		return i, no(l, cmd)
	}
	return after, pop(l)
}

// Commands of letters. cmd is the position of the backslash and i the position
// after the name.
@(private = "file")
command :: proc(l: ^LParser, name: string, cmd, i: int) -> (next: int, ok: bool) {
	s := l.s
	for row in FRACTIONS {
		if row[0] == name {
			push(l, .Num, row[1], row[2], cmd) or_return
			return argument(l, i)
		}
	}
	for pair in INFIX {
		if pair[0] == name {
			f := top(l)
			if f.infix || f.styled || f.no_infix || l.m.tokens == f.tokens || l.m.script_pending {
				return i, no(l, cmd)
			}
			if f.paired > 0 {
				return i, no(l, f.paired_at)
			}
			at := f.seg
			// Keep the first token's separator outside the infix call.
			if at < len(l.m.e.buf) && l.m.e.buf[at] == ' ' {
				at += 1
			}
			math_insert(l.m, at, pair[1]) or_return
			tok(l, .Sep, ",") or_return
			f.infix, f.over_at, f.den_mark = true, cmd, l.m.tokens
			return i, true
		}
	}
	for pair in LIMITS {
		if pair[0] == name {
			if l.m.atom < 0 || l.m.script_pending {
				return i, no(l, cmd)
			}
			math_insert(l.m, l.m.atom, pair[1]) or_return
			return i, tok(l, .End, ")")
		}
	}
	switch name {
	case "sqrt":
		push(l, .Sqrt, "sqrt(", ")", cmd) or_return
		l.m.sqrts += 1
		return argument(l, i)
	case "left":
		d, fine := delimiter(l, skip(l, i))
		if !fine {
			return i, no(l, cmd)
		}
		push(l, .Left, "lr(", ")", cmd) or_return
		f := top(l)
		f.mark = l.m.tokens
		put_delimiter(l, d, "opening") or_return
		new_segment(l)
		return d.next, true
	case "middle", "right":
		f := top(l)
		if l.sp == 0 || f.kind != .Left {
			return i, no(l, cmd)
		}
		middle := name == "middle"
		d, fine := delimiter(l, skip(l, i))
		if !fine || (middle && (d.none || d.classed || f.styled || f.infix)) {
			return i, no(l, cmd)
		}
		close_segment(l) or_return
		if middle {
			tok(l, .Delim, "mid(") or_return
			put(l.m.e, d.typst) or_return
			put_byte(l.m.e, ')') or_return
			f.no_infix = true
			new_segment(l)
			return d.next, true
		}
		if l.m.tokens == f.mark && d.none {
			tok(l, .Symbol, "zws") or_return
		}
		put_delimiter(l, d, "closing") or_return
		// the segment is closed already
		f.infix, f.styled = false, false
		tok(l, .Close_Text, f.closer) or_return
		l.sp -= 1
		return d.next, true
	case "begin":
		return environment(l, i, cmd)
	case "end":
		return environment_end(l, i, cmd)
	case "displaystyle", "textstyle":
		f := top(l)
		if f.styled || l.m.script_pending {
			return i, no(l, cmd)
		}
		tok(l, .Style, "display(" if name == "displaystyle" else "inline(") or_return
		f.styled, f.style_mark = true, l.m.tokens
		return i, true
	case "label":
		label, after := label_name(l.m.e, s, cmd, i) or_return
		record_label(l.m.e, label, {}) or_return
		return after, true
	case "nonumber", "notag":
		return i, true
	case "text":
		k := skip(l, i)
		group, after, gok := read_group(l.m.e, s, k)
		if !gok {
			return k, false
		}
		l.m.e.work += after - k
		if fine, _ := text_argument(group); !fine {
			return k, no(l, cmd)
		}
		return after, tok(l, .Str, group)
	case "operatorname":
		return operator_name(l, i, cmd)
	}
	for pair in LATEX_CALLS {
		if pair[0] == name {
			push(l, .Arg, pair[1], ")", cmd, true) or_return
			return argument(l, i, name == "not")
		}
	}
	handled, fine := emit_name(l, name)
	if !handled {
		return i, no(l, cmd)
	}
	return i, fine
}

@(private = "file")
control_symbol :: proc(l: ^LParser, i: int) -> (next: int, ok: bool) {
	s := l.s
	c: u8 = s[i + 1] if i + 1 < len(s) else 0
	switch c {
	case '\\':
		f := top(l)
		if f.kind != .Env || (i + 2 < len(s) && (s[i + 2] == '[' || s[i + 2] == '*')) {
			return i, no(l, i)
		}
		f.row = true
		return i + 2, true
	case ',':
		return i + 2, tok(l, .Symbol, "thin")
	case ':':
		return i + 2, tok(l, .Symbol, "med")
	case ';':
		return i + 2, tok(l, .Symbol, "thick")
	case '!':
		return i + 2, tok(l, .Symbol, "#h(-0.1667em)")
	case ' ':
		return i + 2, tok(l, .Symbol, "space")
	case '{':
		return i + 2, tok(l, .Symbol, "\\{")
	case '}':
		return i + 2, tok(l, .Symbol, "\\}")
	case '$':
		return i + 2, tok(l, .Symbol, "\\$")
	case '%':
		return i + 2, tok(l, .Symbol, "%")
	case '#':
		return i + 2, tok(l, .Symbol, "\\#")
	case '&':
		return i + 2, tok(l, .Symbol, "\\&")
	case '_':
		return i + 2, tok(l, .Symbol, "\\_")
	case '|':
		return i + 2, latex_sign(l, "||")
	}
	return i, no(l, i)
}

// Whether the text at s[i] leaves a pending row break pending.
@(private = "file")
quiet :: proc "contextless" (s: string, i: int) -> bool {
	if s[i] != '\\' {
		return false
	}
	switch s[i + 1:name_end(s, i + 1)] {
	case "end", "label", "nonumber", "notag":
		return true
	}
	return false
}

@(private = "file")
formula :: proc(l: ^LParser) -> bool {
	m := l.m
	s := l.s
	n := len(s)
	i := 0
	new_segment(l)
	for i < n {
		c := s[i]
		l.at = i
		if is_blank(c) || c == '%' {
			i = skip(l, i)
			continue
		}
		if f := top(l); f.row && !quiet(s, i) {
			flush_row(l) or_return
		}
		switch {
		case is_letter(c):
			tok(l, .Word, s[i:i + 1]) or_return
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
			tok(l, .Num, s[i:j]) or_return
			i = j
		case c == '^' || c == '_':
			tok(l, .Script, s[i:i + 1]) or_return
			i = skip(l, i + 1)
			if i < n && s[i] == '{' {
				push(l, .Group, "(", ")", i) or_return
				i += 1
			}
		case c == '{':
			k := skip(l, i + 1)
			if k < n && s[k] == '}' {
				tok(l, .Symbol, "zws") or_return
				i = k + 1
			} else {
				push(l, .Bare, BARE_OPEN, ")", i) or_return
				i += 1
			}
		case c == '}':
			f := top(l)
			if l.sp == 0 {
				return no(l, i)
			}
			switch f.kind {
			case .Num, .Den, .Sqrt, .Group, .Arg:
				i = argument_end(l, i + 1) or_return
			case .Bare:
				pop(l) or_return
				i += 1
			case .Left, .Env:
				return no(l, i)
			}
		case c == '&':
			ampersand(l, i) or_return
			i += 1
		case c == '~':
			tok(l, .Symbol, "space.nobreak") or_return
			i += 1
		case c == '|':
			latex_sign(l, "|") or_return
			i += 1
		case c == '\\':
			j := name_end(s, i + 1)
			if j == i + 1 {
				i = control_symbol(l, i) or_return
			} else {
				i = command(l, s[i + 1:j], i, j) or_return
			}
		case c == '\'':
			// primes written together stay together
			j := i + 1
			for j < n && s[j] == '\'' {
				j += 1
			}
			tok(l, .Symbol, s[i:j]) or_return
			i = j
		case c == '/':
			// a slash is a slash, not a fraction
			math_tok(m, .Symbol, "\\/") or_return
			i += 1
		case:
			found := false
			for pair in SIGNS {
				if pair[0] == s[i:i + 1] {
					tok(l, .Symbol, pair[1]) or_return
					found = true
					break
				}
			}
			if !found {
				// Signs written one after another stay separate signs.
				if !op_ok(s[i:i + 1]) {
					return no(l, i)
				}
				tok(l, .Op, s[i:i + 1]) or_return
			}
			i += 1
		}
	}
	// A frame left open is refused at its opener.
	if l.sp != 0 {
		return no(l, l.stack[l.sp - 1].at)
	}
	if l.root.kind != .Env && !l.root.infix && !l.root.styled {
		l.root.paired = 0 // the end of the formula closes it
	}
	close_segment(l) or_return
	return math_finish(m)
}

@(private = "file")
run_formula :: proc(m: ^Math, s: string, align: bool) -> bool {
	l := LParser{m = m, s = s}
	if align {
		l.root = LFrame{kind = .Env, env = .Align}
	}
	if formula(&l) {
		return true
	}
	return no(&l, l.at)
}

latex_math :: proc(m: ^Math, s: string) -> bool {
	return run_formula(m, s, false)
}

// The content of an `align` block: a formula whose top admits `&` and `\\`.
latex_align :: proc(m: ^Math, s: string) -> bool {
	return run_formula(m, s, true)
}
