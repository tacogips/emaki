#+private
package typeset

// Unused by render since docs/migration/emaki-typeset-full.md; kept with its
// tests. The typed Typst grammar. Standalone documents additionally admit the markup
// of document.odin (document-grammar.md). A line oriented parser with a forward
// only cursor admits headings, paragraphs with strong and emphasized spans and
// inline math, display math lines, explicit page breaks and the six drawing
// calls with literal labels. A drawing call's argument list may span lines.
// Every accepted construct is re-emitted from a fixed template. Anything else is
// rejected before a process exists.

Unit :: enum u8 {
	None,
	Pt,
	Mm,
	Cm,
	In,
	Pct,
	Deg,
}

UNIT_TEXT := [Unit]string {
	.None = "",
	.Pt   = "pt",
	.Mm   = "mm",
	.Cm   = "cm",
	.In   = "in",
	.Pct  = "%",
	.Deg  = "deg",
}

Num :: struct {
	milli: u64,
	neg:   bool,
	unit:  Unit,
}

Cur :: struct {
	s: string,
	i: int,
}

CONTENT_PT :: FIXED_WIDTH_PT - 2 * MARGIN_PT

COLORS := [?]string {
	"black", "gray", "silver", "white", "navy", "blue", "aqua", "teal", "eastern", "purple", "fuchsia", "maroon",
	"red", "orange", "yellow", "olive", "green", "lime",
}

@(private = "file")
is_alpha :: proc "contextless" (c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
}

@(private = "file")
is_num :: proc "contextless" (c: u8) -> bool {
	return c >= '0' && c <= '9'
}

trim_hws :: proc "contextless" (s: string) -> string {
	a, b := 0, len(s)
	for a < b && (s[a] == ' ' || s[a] == '\t' || s[a] == '\r') {
		a += 1
	}
	for b > a && (s[b - 1] == ' ' || s[b - 1] == '\t' || s[b - 1] == '\r') {
		b -= 1
	}
	return s[a:b]
}

cur_ws :: proc "contextless" (c: ^Cur) {
	for c.i < len(c.s) && (c.s[c.i] == ' ' || c.s[c.i] == '\t') {
		c.i += 1
	}
}

cur_peek :: proc "contextless" (c: ^Cur) -> u8 {
	if c.i < len(c.s) {
		return c.s[c.i]
	}
	return 0
}

cur_word :: proc "contextless" (c: ^Cur) -> string {
	a := c.i
	for c.i < len(c.s) && is_alpha(c.s[c.i]) {
		c.i += 1
	}
	return c.s[a:c.i]
}

color_index :: proc "contextless" (name: string) -> int {
	for x, i in COLORS {
		if x == name {
			return i
		}
	}
	return -1
}

parse_color :: proc(e: ^Emitter, c: ^Cur) -> (idx: int, ok: bool) {
	w := cur_word(c)
	idx = color_index(w)
	if idx < 0 {
		return 0, reject(e)
	}
	return idx, true
}

// A bounded decimal with a unit: at most four integer digits, at most three
// fractional digits, magnitude at most MAX_NUMBER (percentages MAX_PERCENT).
parse_num :: proc(e: ^Emitter, c: ^Cur, allow_neg: bool) -> (n: Num, ok: bool) {
	if cur_peek(c) == '-' {
		if !allow_neg {
			return n, reject(e)
		}
		n.neg = true
		c.i += 1
	}
	a := c.i
	whole: u64
	for c.i < len(c.s) && is_num(c.s[c.i]) {
		if c.i - a >= 4 {
			return n, reject(e)
		}
		whole = whole * 10 + u64(c.s[c.i] - '0')
		c.i += 1
	}
	if c.i == a {
		return n, reject(e)
	}
	frac: u64
	if cur_peek(c) == '.' {
		c.i += 1
		b := c.i
		scale := u64(100)
		for c.i < len(c.s) && is_num(c.s[c.i]) {
			if c.i - b >= 3 {
				return n, reject(e)
			}
			frac += u64(c.s[c.i] - '0') * scale
			scale /= 10
			c.i += 1
		}
		if c.i == b {
			return n, reject(e)
		}
	}
	n.milli = whole * 1000 + frac
	if cur_peek(c) == '%' {
		c.i += 1
		n.unit = .Pct
	} else {
		w := cur_word(c)
		switch w {
		case "pt":
			n.unit = .Pt
		case "mm":
			n.unit = .Mm
		case "cm":
			n.unit = .Cm
		case "in":
			n.unit = .In
		case "deg":
			n.unit = .Deg
		case:
			return n, reject(e)
		}
	}
	limit := u64(MAX_NUMBER) * 1000
	if n.unit == .Pct {
		limit = u64(MAX_PERCENT) * 1000
	}
	if n.milli > limit {
		return n, reject(e)
	}
	return n, true
}

// Upper bound in whole points. Percentages resolve against the fixed content width.
to_pt :: proc "contextless" (n: Num) -> u64 {
	switch n.unit {
	case .Pt:
		return (n.milli + 999) / 1000
	case .Mm:
		return (n.milli * 72 + 25399) / 25400
	case .Cm:
		return (n.milli * 720 + 25399) / 25400
	case .In:
		return (n.milli * 72 + 999) / 1000
	case .Pct:
		return (n.milli * CONTENT_PT + 99999) / 100000
	case .None, .Deg:
		return 0
	}
	return 0
}

put_num :: proc(e: ^Emitter, n: Num) -> bool {
	if n.neg && n.milli != 0 && !put_byte(e, '-') {
		return false
	}
	return put_milli(e, n.milli) && put(e, UNIT_TEXT[n.unit])
}

// A positive absolute length, optionally a percentage.
parse_len :: proc(e: ^Emitter, c: ^Cur, allow_pct: bool) -> (n: Num, ok: bool) {
	n = parse_num(e, c, false) or_return
	if n.unit == .Deg || n.milli == 0 || (n.unit == .Pct && !allow_pct) {
		return n, reject(e)
	}
	if n.unit == .Pct {
		e.relative = true
	}
	return n, true
}

Arg :: enum {
	Width,
	Height,
	Size,
	Radius,
	Length,
	Angle,
	Fill,
	Stroke,
}

ARG_NAME := [Arg]string {
	.Width  = "width",
	.Height = "height",
	.Size   = "size",
	.Radius = "radius",
	.Length = "length",
	.Angle  = "angle",
	.Fill   = "fill",
	.Stroke = "stroke",
}

Shape_Kind :: enum {
	Rect,
	Square,
	Circle,
	Ellipse,
	Line,
	Polygon,
}

SHAPE_NAME := [Shape_Kind]string {
	.Rect    = "rect",
	.Square  = "square",
	.Circle  = "circle",
	.Ellipse = "ellipse",
	.Line    = "line",
	.Polygon = "polygon",
}

SHAPE_ALLOWED := [Shape_Kind]bit_set[Arg] {
	.Rect    = {.Width, .Height, .Fill, .Stroke},
	.Square  = {.Size, .Fill, .Stroke},
	.Circle  = {.Radius, .Fill, .Stroke},
	.Ellipse = {.Width, .Height, .Fill, .Stroke},
	.Line    = {.Length, .Angle, .Stroke},
	.Polygon = {.Fill, .Stroke},
}

SHAPE_REQUIRED := [Shape_Kind]bit_set[Arg] {
	.Rect    = {.Width, .Height},
	.Square  = {.Size},
	.Circle  = {.Radius},
	.Ellipse = {.Width, .Height},
	.Line    = {.Length},
	.Polygon = {},
}

Args :: struct {
	have:      bit_set[Arg],
	nums:      [Arg]Num,
	fill:      int,
	stroke_c:  int,
	has_color: bool, // the stroke names a color
	pts:       [MAX_VERTICES][2]Num,
	npts:      int,
}

// Whitespace inside a shape argument list, which may continue over lines. A
// carriage return counts only as part of a line break.
arg_ws :: proc "contextless" (c: ^Cur) {
	for c.i < len(c.s) {
		switch c.s[c.i] {
		case ' ', '\t', '\n':
			c.i += 1
		case '\r':
			if c.i + 1 >= len(c.s) || c.s[c.i + 1] != '\n' {
				return
			}
			c.i += 1
		case:
			return
		}
	}
}

// The source of the shape call on the line at start. When its argument list
// closes on a later line the statement runs to the end of that line. An
// unclosed list stays a single line, which parse_args then rejects. next is the
// position of the following line. A standalone document trims only the line
// break and horizontal space, so a lone carriage return still rejects.
shape_statement :: proc "contextless" (src: string, start, eol: int, doc: bool) -> (stmt: string, next: int) {
	depth := 0
	scan: for i in start ..< len(src) {
		switch src[i] {
		case '(':
			depth += 1
		case ')':
			depth -= 1
			if depth <= 0 {
				end := i
				for end < len(src) && src[end] != '\n' {
					end += 1
				}
				if !doc {
					return trim_hws(src[start:end]), end + 1
				}
				stop := end
				if end < len(src) && stop > start && src[stop - 1] == '\r' {
					stop -= 1
				}
				for stop > start && (src[stop - 1] == ' ' || src[stop - 1] == '\t') {
					stop -= 1
				}
				return src[start:stop], end + 1
			}
		case '\n':
			if depth == 0 {
				break scan
			}
		}
	}
	return trim_hws(src[start:eol]), eol + 1
}

parse_args :: proc(e: ^Emitter, c: ^Cur, kind: Shape_Kind, a: ^Args) -> bool {
	for {
		arg_ws(c)
		ch := cur_peek(c)
		if ch == ')' {
			c.i += 1
			return true
		}
		if c.i >= len(c.s) {
			return reject(e)
		}
		if ch == '(' {
			if kind != .Polygon || a.npts >= MAX_VERTICES {
				return reject(e)
			}
			c.i += 1
			arg_ws(c)
			x := parse_num(e, c, true) or_return
			arg_ws(c)
			if cur_peek(c) != ',' {
				return reject(e)
			}
			c.i += 1
			arg_ws(c)
			y := parse_num(e, c, true) or_return
			arg_ws(c)
			if cur_peek(c) != ')' {
				return reject(e)
			}
			c.i += 1
			if x.unit == .Pct || y.unit == .Pct || x.unit == .Deg || y.unit == .Deg {
				return reject(e)
			}
			a.pts[a.npts] = {x, y}
			a.npts += 1
		} else {
			name := cur_word(c)
			key: Arg
			found := false
			for k in Arg {
				if ARG_NAME[k] == name {
					key, found = k, true
				}
			}
			if !found || key not_in SHAPE_ALLOWED[kind] || key in a.have {
				return reject(e)
			}
			arg_ws(c)
			if cur_peek(c) != ':' {
				return reject(e)
			}
			c.i += 1
			arg_ws(c)
			switch key {
			case .Width, .Length:
				a.nums[key] = parse_len(e, c, true) or_return
			case .Height, .Size, .Radius:
				a.nums[key] = parse_len(e, c, false) or_return
			case .Angle:
				n := parse_num(e, c, true) or_return
				if n.unit != .Deg {
					return reject(e)
				}
				a.nums[key] = n
			case .Fill:
				a.fill = parse_color(e, c) or_return
			case .Stroke:
				n := parse_len(e, c, false) or_return
				a.nums[key] = n
				arg_ws(c)
				if cur_peek(c) == '+' {
					c.i += 1
					arg_ws(c)
					a.stroke_c = parse_color(e, c) or_return
					a.has_color = true
				}
			}
			a.have += {key}
		}
		arg_ws(c)
		switch cur_peek(c) {
		case ',':
			c.i += 1
		case ')':
		case:
			return reject(e)
		}
	}
	return false
}

// A literal run inside brackets: no brackets, backslash, hash or control text.
parse_literal :: proc(e: ^Emitter, c: ^Cur) -> (lit: string, ok: bool) {
	a := c.i
	for c.i < len(c.s) && c.s[c.i] != ']' {
		ch := c.s[c.i]
		if ch == '[' || ch == '\\' || ch == '#' || ch == '\n' {
			return "", reject(e)
		}
		w := scalar_width(c.s, c.i)
		if w == 0 {
			return "", reject(e)
		}
		c.i += w
	}
	if c.i >= len(c.s) || c.i == a || c.i - a > MAX_LABEL {
		return "", reject(e)
	}
	return c.s[a:c.i], true
}

// #text(size: L, weight: W, fill: C)[literal], emitted from the template.
// Returns the literal's scalar count and the size in points (zero if unset).
emit_text_call :: proc(e: ^Emitter, c: ^Cur) -> (chars: int, size_pt: u64, ok: bool) {
	if cur_word(c) != "text" || cur_peek(c) != '(' {
		return 0, 0, reject(e)
	}
	c.i += 1
	size, weight, fill := Num{}, 0, -1
	have_size, have_weight := false, false
	for {
		cur_ws(c)
		if cur_peek(c) == ')' {
			c.i += 1
			break
		}
		if c.i >= len(c.s) {
			return 0, 0, reject(e)
		}
		name := cur_word(c)
		cur_ws(c)
		if cur_peek(c) != ':' {
			return 0, 0, reject(e)
		}
		c.i += 1
		cur_ws(c)
		switch name {
		case "size":
			if have_size {
				return 0, 0, reject(e)
			}
			size = parse_len(e, c, false) or_return
			if to_pt(size) > 200 {
				return 0, 0, reject(e)
			}
			have_size = true
		case "weight":
			if have_weight {
				return 0, 0, reject(e)
			}
			if cur_peek(c) == '"' {
				c.i += 1
				w := cur_word(c)
				if cur_peek(c) != '"' {
					return 0, 0, reject(e)
				}
				c.i += 1
				switch w {
				case "bold":
					weight = 700
				case "regular":
					weight = 400
				case:
					return 0, 0, reject(e)
				}
			} else {
				a := c.i
				for c.i < len(c.s) && is_num(c.s[c.i]) && c.i - a < 3 {
					weight = weight * 10 + int(c.s[c.i] - '0')
					c.i += 1
				}
				if c.i - a != 3 || weight < 100 || weight > 900 || weight % 100 != 0 {
					return 0, 0, reject(e)
				}
			}
			have_weight = true
		case "fill":
			if fill >= 0 {
				return 0, 0, reject(e)
			}
			fill = parse_color(e, c) or_return
		case:
			return 0, 0, reject(e)
		}
		cur_ws(c)
		switch cur_peek(c) {
		case ',':
			c.i += 1
		case ')':
		case:
			return 0, 0, reject(e)
		}
	}
	if cur_peek(c) != '[' {
		return 0, 0, reject(e)
	}
	c.i += 1
	lit := parse_literal(e, c) or_return
	c.i += 1 // the closing bracket
	put(e, "#text(") or_return
	first := true
	sep :: proc(e: ^Emitter, first: ^bool) -> bool {
		if !first^ && !put(e, ", ") {
			return false
		}
		first^ = false
		return true
	}
	if have_size {
		sep(e, &first) or_return
		put(e, "size: ") or_return
		put_num(e, size) or_return
	}
	if have_weight {
		sep(e, &first) or_return
		put(e, "weight: ") or_return
		put_byte(e, u8('0' + weight / 100)) or_return
		put(e, "00") or_return
	}
	if fill >= 0 {
		sep(e, &first) or_return
		put(e, "fill: ") or_return
		put(e, COLORS[fill]) or_return
	}
	put(e, ")[") or_return
	chars = put_text_run(e, lit) or_return
	put_byte(e, ']') or_return
	return chars, to_pt(size), true
}

Shape_Pt :: struct {
	w, h: u64,
}

shape_extent :: proc(kind: Shape_Kind, a: ^Args) -> Shape_Pt {
	s: Shape_Pt
	switch kind {
	case .Rect, .Ellipse:
		s = {to_pt(a.nums[.Width]), to_pt(a.nums[.Height])}
	case .Square:
		v := to_pt(a.nums[.Size])
		s = {v, v}
	case .Circle:
		v := 2 * to_pt(a.nums[.Radius])
		s = {v, v}
	case .Line:
		v := to_pt(a.nums[.Length])
		s = {v, v}
	case .Polygon:
		lo_x, hi_x, lo_y, hi_y := i64(0), i64(0), i64(0), i64(0)
		for k in 0 ..< a.npts {
			x, y := i64(to_pt(a.pts[k][0])), i64(to_pt(a.pts[k][1]))
			if a.pts[k][0].neg {
				x = -x
			}
			if a.pts[k][1].neg {
				y = -y
			}
			if k == 0 {
				lo_x, hi_x, lo_y, hi_y = x, x, y, y
			}
			lo_x, hi_x = min(lo_x, x), max(hi_x, x)
			lo_y, hi_y = min(lo_y, y), max(hi_y, y)
		}
		s = {u64(hi_x - lo_x), u64(hi_y - lo_y)}
	}
	if .Stroke in a.have {
		s.w += 2 * to_pt(a.nums[.Stroke])
		s.h += 2 * to_pt(a.nums[.Stroke])
	}
	return s
}

// #name(args) with an optional bracketed label. c is after the hash and name.
emit_shape :: proc(e: ^Emitter, c: ^Cur, kind: Shape_Kind) -> bool {
	if cur_peek(c) != '(' {
		return reject(e)
	}
	c.i += 1
	a: Args
	parse_args(e, c, kind, &a) or_return
	if a.have & SHAPE_REQUIRED[kind] != SHAPE_REQUIRED[kind] || (kind == .Polygon && a.npts < 3) {
		return reject(e)
	}
	put_byte(e, '#') or_return
	put(e, SHAPE_NAME[kind]) or_return
	put_byte(e, '(') or_return
	first := true
	for k in Arg {
		if k not_in a.have {
			continue
		}
		if !first {
			put(e, ", ") or_return
		}
		first = false
		put(e, ARG_NAME[k]) or_return
		put(e, ": ") or_return
		switch k {
		case .Width, .Height, .Size, .Radius, .Length, .Angle:
			put_num(e, a.nums[k]) or_return
		case .Fill:
			put(e, COLORS[a.fill]) or_return
		case .Stroke:
			put_num(e, a.nums[k]) or_return
			if a.has_color {
				put(e, " + ") or_return
				put(e, COLORS[a.stroke_c]) or_return
			}
		}
	}
	for k in 0 ..< a.npts {
		if !first {
			put(e, ", ") or_return
		}
		first = false
		put_byte(e, '(') or_return
		put_num(e, a.pts[k][0]) or_return
		put(e, ", ") or_return
		put_num(e, a.pts[k][1]) or_return
		put_byte(e, ')') or_return
	}
	put_byte(e, ')') or_return
	cur_ws(c)
	if c.i < len(c.s) {
		if cur_peek(c) != '[' || kind == .Line || kind == .Polygon {
			return reject(e)
		}
		c.i += 1
		put_byte(e, '[') or_return
		if cur_peek(c) == '#' {
			// Styled label: the outer closing bracket follows the text call.
			c.i += 1
			emit_text_call(e, c) or_return
			if cur_peek(c) != ']' {
				return reject(e)
			}
		} else {
			lit := parse_literal(e, c) or_return // stops on the closing bracket
			put_text_run(e, lit) or_return
		}
		c.i += 1
		put_byte(e, ']') or_return
		cur_ws(c)
		if c.i != len(c.s) {
			return reject(e)
		}
	}
	return finish_shape(e, kind, &a)
}

@(private = "file")
finish_shape :: proc(e: ^Emitter, kind: Shape_Kind, a: ^Args) -> bool {
	put_byte(e, '\n') or_return
	s := shape_extent(kind, a)
	return add_node(e, .Shape, s.w, s.h)
}

// ---------------------------------------------------------------------------
// Inline content shared by the Typst and LaTeX front ends.

Span_Kind :: enum u8 {
	Strong,
	Emph,
}

Para :: struct {
	chars:  u64, // scalar count of literal text
	extra:  u64, // unwrapped width of inline math in points
	line_h: u64, // tallest inline element in points
	adv:    u64, // glyph advance bound
	sp:     int,
	spans:  [MAX_NEST]Span_Kind,
}

para_init :: proc(p: ^Para) {
	p^ = {}
	p.adv = GLYPH_ADVANCE_PT
	p.line_h = LINE_HEIGHT_PT
}

inl_lit :: proc(e: ^Emitter, p: ^Para, s: string) -> bool {
	n := put_text_run(e, s) or_return
	p.chars += u64(n)
	return true
}

inl_open :: proc(e: ^Emitter, p: ^Para, k: Span_Kind) -> bool {
	enter(e) or_return
	p.spans[p.sp] = k
	p.sp += 1
	return put(e, "#strong[" if k == .Strong else "#emph[")
}

inl_close :: proc(e: ^Emitter, p: ^Para, k: Span_Kind) -> bool {
	if p.sp == 0 || p.spans[p.sp - 1] != k {
		return reject(e)
	}
	p.sp -= 1
	leave(e)
	return put_byte(e, ']')
}

inl_math :: proc(e: ^Emitter, p: ^Para, front: proc(m: ^Math, s: string) -> bool, src: string) -> bool {
	m: Math
	math_init(&m, e)
	put_byte(e, '$') or_return
	front(&m, src) or_return
	put_byte(e, '$') or_return
	w, h := math_extent(&m)
	p.extra += w
	p.line_h = max(p.line_h, h)
	return true
}

inl_done :: proc(e: ^Emitter, p: ^Para) -> bool {
	if p.sp != 0 {
		return reject(e)
	}
	return true
}

// Unwrapped width estimate of the text and inline math of a paragraph.
para_width :: proc(e: ^Emitter, p: ^Para) -> (w: u64, ok: bool) {
	chars, cok := mul_capped(p.chars, p.adv, MAX_EMIT * 64)
	if !cok {
		return 0, reject(e)
	}
	return chars + p.extra, true
}

// Node estimate of a paragraph or heading: unwrapped width and line height.
para_node :: proc(e: ^Emitter, p: ^Para, kind: Node_Kind) -> bool {
	h := p.line_h
	if kind == .Heading {
		h = max(h, HEADING_LINE_PT)
	}
	w := para_width(e, p) or_return
	return add_node(e, kind, w, h)
}

// A strong or emphasis delimiter: closes the innermost span of its kind,
// otherwise opens one that is not already open.
inl_toggle :: proc(e: ^Emitter, p: ^Para, k: Span_Kind) -> bool {
	if p.sp > 0 && p.spans[p.sp - 1] == k {
		return inl_close(e, p, k)
	}
	for q in 0 ..< p.sp {
		if p.spans[q] == k {
			return reject(e)
		}
	}
	return inl_open(e, p, k)
}

// One line of Typst inline text.
typst_inline :: proc(e: ^Emitter, p: ^Para, s: string) -> bool {
	i, rs := 0, 0
	n := len(s)
	flush :: proc(e: ^Emitter, p: ^Para, s: string, rs, i: int) -> bool {
		if i > rs {
			return inl_lit(e, p, s[rs:i])
		}
		return true
	}
	for i < n {
		switch s[i] {
		case '*', '_':
			flush(e, p, s, rs, i) or_return
			inl_toggle(e, p, .Strong if s[i] == '*' else .Emph) or_return
			i += 1
			rs = i
		case '$':
			flush(e, p, s, rs, i) or_return
			j := i + 1
			for j < n && s[j] != '$' {
				if s[j] == '\\' {
					return reject(e)
				}
				j += 1
			}
			if j >= n || j == i + 1 {
				return reject(e)
			}
			inl_math(e, p, typst_math, s[i + 1:j]) or_return
			i = j + 1
			rs = i
		case '#':
			return reject(e)
		case '\\':
			if i + 1 >= n {
				return reject(e)
			}
			switch s[i + 1] {
			case '\\', '*', '_', '$', '#', '=', '[', ']', '<', '>', '@', '~', '-', '+', '/', '`':
			case:
				return reject(e)
			}
			flush(e, p, s, rs, i) or_return
			rs = i + 1 // the escaped byte starts the next literal run
			i += 2
		case:
			w := scalar_width(s, i)
			if w == 0 {
				return reject(e)
			}
			i += w
		}
	}
	return flush(e, p, s, rs, n)
}

// ---------------------------------------------------------------------------
// Document

Typst_Mode :: enum u8 {
	Fragment,
	Math,
	Document,
}

parse_typst :: proc(e: ^Emitter, src: string, mode: Typst_Mode) -> bool {
	if mode == .Math {
		return emit_display(e, typst_math, src) && put_byte(e, '\n')
	}
	doc := mode == .Document
	pos := 0
	para: Para
	in_para := false
	group: Group
	end_para :: proc(e: ^Emitter, p: ^Para, in_para: ^bool, break_text := "\n\n") -> bool {
		if !in_para^ {
			return true
		}
		in_para^ = false
		inl_done(e, p) or_return
		put(e, break_text) or_return
		return para_node(e, p, .Para)
	}
	// Advances the list group of a document. Fragments have no groups.
	block_step :: proc(e: ^Emitter, g: ^Group, class: Line_Class, indented: bool, number: u64 = 0) -> (ordinal: u64, ok: bool) {
		next, value, admitted := group_step(g^, class, indented, number)
		if !admitted {
			return 0, reject(e)
		}
		g^ = next
		return value, true
	}
	for pos < len(src) {
		eol := pos
		for eol < len(src) && src[eol] != '\n' {
			eol += 1
		}
		// Every construct that runs past its first line moves next to its end.
		next := eol + 1
		start := pos // the first byte of line in a document
		indented := false
		line: string
		if doc {
			stop := eol
			if eol < len(src) && stop > pos && src[stop - 1] == '\r' {
				stop -= 1
			}
			for start < stop && (src[start] == ' ' || src[start] == '\t') {
				start += 1
			}
			indented = start > pos
			for stop > start && (src[stop - 1] == ' ' || src[stop - 1] == '\t') {
				stop -= 1
			}
			line = src[start:stop]
		} else {
			line = trim_hws(src[pos:eol])
		}
		if len(line) == 0 {
			end_para(e, &para, &in_para) or_return
			if doc {
				// keep one blank separator between items and what follows them
				if group.kind != .None && !group.blank {
					put_byte(e, '\n') or_return
				}
				_ = block_step(e, &group, .Blank, indented) or_return
			}
			pos = next
			continue
		}
		class, number, marker := Line_Class.Prose, u64(0), 0
		math, math_next, display := "", 0, false
		if doc {
			class, number, marker = line_marker(line)
			math, math_next, display = doc_display(src, start, line)
		}
		switch {
		case line[0] == '=':
			end_para(e, &para, &in_para) or_return
			level := 0
			for level < len(line) && line[level] == '=' {
				level += 1
			}
			if level > 6 || level >= len(line) || line[level] != ' ' {
				return reject(e)
			}
			hp: Para
			para_init(&hp)
			for _ in 0 ..< level {
				put_byte(e, '=') or_return
			}
			put_byte(e, ' ') or_return
			if doc {
				_ = block_step(e, &group, .Block, indented) or_return
				x := doc_extent(src, start + level)
				if !x.ok || x.first < 0 {
					return reject(e)
				}
				doc_inline(e, &hp, src, start + level, x) or_return
				next = x.next
			} else {
				text := trim_hws(line[level:])
				if len(text) == 0 {
					return reject(e)
				}
				typst_inline(e, &hp, text) or_return
			}
			inl_done(e, &hp) or_return
			put_byte(e, '\n') or_return
			para_node(e, &hp, .Heading) or_return
		case line[0] == '#':
			end_para(e, &para, &in_para) or_return
			if doc {
				_ = block_step(e, &group, .Block, indented) or_return
			}
			c := Cur{line, 1}
			name := cur_word(&c)
			switch name {
			case "pagebreak":
				if line != "#pagebreak()" {
					return reject(e)
				}
				put(e, "#pagebreak()\n") or_return
				add_node(e, .Break, 0, 0) or_return
			case "text":
				c.i = 1
				tp: Para
				para_init(&tp)
				chars, size, _ := emit_text_call(e, &c)
				if e.fail != .None {
					return false
				}
				cur_ws(&c)
				if c.i != len(c.s) {
					return reject(e)
				}
				tp.chars = u64(chars)
				if size > 0 {
					tp.adv = max(GLYPH_ADVANCE_PT, size * 3 / 2)
					tp.line_h = max(LINE_HEIGHT_PT, size * 2)
				}
				put(e, "\n\n") or_return
				para_node(e, &tp, .Para) or_return
			case:
				kind: Shape_Kind
				found := false
				for k in Shape_Kind {
					if SHAPE_NAME[k] == name {
						kind, found = k, true
					}
				}
				if !found {
					return reject(e)
				}
				stmt, after := shape_statement(src, start, eol, doc)
				next = after
				call := Cur{stmt, c.i}
				emit_shape(e, &call, kind) or_return
			}
		case display:
			end_para(e, &para, &in_para) or_return
			_ = block_step(e, &group, .Block, indented) or_return
			emit_display(e, typst_math, math) or_return
			put(e, "\n\n") or_return
			next = math_next
		case line[0] == '$' && len(line) >= 4 && line[1] == ' ' && line[len(line) - 1] == '$' && line[len(line) - 2] == ' ':
			end_para(e, &para, &in_para) or_return
			if doc {
				_ = block_step(e, &group, .Block, indented) or_return
			}
			emit_display(e, typst_math, line[2:len(line) - 2]) or_return
			put(e, "\n\n") or_return
		case class != .Prose:
			// a tight list stays attached to the paragraph before it
			end_para(e, &para, &in_para, "\n") or_return
			ordinal := block_step(e, &group, class, indented, number) or_return
			body := start + marker
			x := doc_extent(src, body)
			if !x.ok || x.first < 0 {
				return reject(e)
			}
			// no block directly inside an item
			k := body
			for k < len(src) && (src[k] == ' ' || src[k] == '\t') {
				k += 1
			}
			if x.first == k {
				rest := src[k:start + len(line)]
				inner, _, _ := line_marker(rest)
				if inner != .Prose || rest[0] == '=' {
					return reject(e)
				}
			}
			gutter := u64(BULLET_GUTTER_PT)
			if class == .Bullet {
				put(e, "- ") or_return
			} else {
				gutter = ENUM_GUTTER_PT
				put_milli(e, ordinal * 1000) or_return
				put(e, ". ") or_return
			}
			ip: Para
			para_init(&ip)
			doc_inline(e, &ip, src, body, x) or_return
			inl_done(e, &ip) or_return
			put_byte(e, '\n') or_return
			width := para_width(e, &ip) or_return
			add_item(e, width, ip.line_h, gutter) or_return
			next = x.next
		case:
			x: Extent
			if doc {
				x = doc_extent(src, start)
				if !x.ok {
					return reject(e)
				}
				next = x.next
				if x.first < 0 {
					pos = next // only comments: not a blank line
					continue
				}
				_ = block_step(e, &group, .Prose, indented) or_return
			}
			if !in_para {
				para_init(&para)
				in_para = true
			} else {
				put_byte(e, ' ') or_return
				if doc {
					para.chars += 1
				}
			}
			if doc {
				doc_inline(e, &para, src, start, x) or_return
			} else {
				typst_inline(e, &para, line) or_return
			}
		}
		pos = next
	}
	end_para(e, &para, &in_para) or_return
	if doc && len(e.est) == 0 {
		return reject(e)
	}
	return true
}
