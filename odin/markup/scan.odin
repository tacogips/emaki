package markup

// Block-level scan: physical lines, containers, opaque regions and groups of
// prose lines. Every loop advances a monotone cursor by a positive width.

import "base:runtime"
import "core:slice"

@(private)
Seg :: struct {
	jlo:  int, // start in the joined group buffer
	slo:  int, // source offset of the content
	len:  int,
	line: int,
}

@(private)
Frame :: struct {
	marker_col:  int,
	content_col: int,
	family:      u8,
	next:        u64,
}

@(private)
Group :: struct {
	active:  bool,
	kind:    Kind,
	level:   int,
	qd:      int,
	depth:   int,
	cdepth:  int, // container depth at creation: open list frames plus quote prefixes
	marker:  string,
	open_lo: int,
	line0:   int,
	row:     bool, // single-line table row candidate
}

@(private)
Line :: struct {
	lo, hi, next, no: int, // payload [lo,hi), start of next line, zero-based index
}

@(private)
BSpan :: struct {
	tlo, thi, rlo, rhi: int,
}

@(private)
Cur :: struct {
	open:   bool,
	kind:   Kind,
	level:  int,
	depth:  int,
	qd:     int,
	marker: string,
	target: string,
	lo, hi: int,
	line:   int,
	tlo:    int,
	rlo:    int,
	req:    int,
}

@(private)
Parser :: struct {
	st:       ^Document_Storage,
	src:      string,
	lim:      Limits,
	a:        runtime.Allocator,
	err:      Error,
	cooked:   int,
	frames:   [dynamic]Frame,
	frame_qd: int,
	g:        Group,
	jb:       [dynamic]u8,
	segs:     [dynamic]Seg,
	seg_cur:  int,
	toks:     [dynamic]Tok,
	stk:      [dynamic]Open,
	spans:    [dynamic]BSpan,
	run_link: [dynamic]int,
	fb:       [dynamic]Span,
	defs:     [dynamic]string, // sorted reference definition labels, built on demand
	defs_ok:  bool,
	link_seq: int,
	cur:      Cur,
	// inline emission state
	bold, ital, del: int,
	force_bold:      bool,
	link_id:         int,
	href:            string,
	linked:          bool,
	media:           int,
	link_open:       int,
	img_open:        int,
	outer_close:     int,
	outer_lo:        int,
	img_link:        bool,
	cg:              Group,
	skip_to:         int,
	skip_no:         int,
	skip_set:        bool,
	next_pos:        int,
	next_no:         int,
}

@(private)
fail :: proc(p: ^Parser, e: Error) -> bool {
	if p.err == .None {
		p.err = e
	}
	return false
}

@(private)
push :: proc(p: ^Parser, a: ^[dynamic]$T, v: T) -> bool {
	_, err := append(a, v)
	if err != nil {
		return fail(p, .Out_Of_Memory)
	}
	return true
}

@(private)
parser_destroy :: proc(p: ^Parser) {
	delete(p.frames)
	delete(p.jb)
	delete(p.segs)
	delete(p.toks)
	delete(p.stk)
	delete(p.spans)
	delete(p.run_link)
	delete(p.fb)
	delete(p.defs)
}

@(private)
read_line :: proc(p: ^Parser, pos, no: int) -> Line {
	src := p.src
	n := len(src)
	i := pos
	for i < n && src[i] != '\n' {
		i += 1
	}
	p.st.stats.scan_steps += i - pos + 1
	hi := i
	next := i
	if i < n {
		next = i + 1
		if hi > pos && src[hi - 1] == '\r' {
			hi -= 1
		}
	}
	return Line{lo = pos, hi = hi, next = next, no = no}
}

// Quote prefixes: `>` followed by a space, tab or end of line.
@(private)
quote_scan :: proc(src: string, lo, hi, limit: int) -> (qd, pos: int, over: bool) {
	pos = lo
	for {
		q := pos
		for q < hi && is_hws(src[q]) {
			q += 1
		}
		if q < hi && src[q] == '>' && (q + 1 == hi || is_hws(src[q + 1])) {
			qd += 1
			if qd > limit {
				return qd, q, true
			}
			pos = q + 1
			if pos < hi && src[pos] == ' ' {
				pos += 1
			}
			continue
		}
		return qd, pos, false
	}
}

// First non-horizontal-whitespace position and its column (tabs to multiples of 4).
@(private)
indent_of :: proc(src: string, lo, hi: int) -> (pos, col: int) {
	pos = lo
	for pos < hi && is_hws(src[pos]) {
		if src[pos] == '\t' {
			col = (col / 4 + 1) * 4
		} else {
			col += 1
		}
		pos += 1
	}
	return
}

@(private)
all_hws :: proc(src: string, lo, hi: int) -> bool {
	for i in lo ..< hi {
		if !is_hws(src[i]) {
			return false
		}
	}
	return true
}

@(private)
run_of :: proc(src: string, i, hi: int, c: u8) -> int {
	j := i
	for j < hi && src[j] == c {
		j += 1
	}
	return j - i
}

// ---------------------------------------------------------------------------

@(private)
parse_djot :: proc(st: ^Document_Storage, limits: Limits) -> (err: Error) {
	if blank(st.source) {
		return .None
	}
	p := Parser {
		st        = st,
		src       = st.source,
		lim       = limits,
		a         = st.allocator,
		link_open = -1,
		img_open  = -1,
		outer_close = -1,
	}
	p.frames = make([dynamic]Frame, p.a)
	p.jb = make([dynamic]u8, p.a)
	p.segs = make([dynamic]Seg, p.a)
	p.toks = make([dynamic]Tok, p.a)
	p.stk = make([dynamic]Open, p.a)
	p.spans = make([dynamic]BSpan, p.a)
	p.run_link = make([dynamic]int, p.a)
	p.fb = make([dynamic]Span, p.a)
	defer parser_destroy(&p)
	run_blocks(&p)
	if p.err != .None {
		return p.err
	}
	if !freeze(&p) {
		return p.err
	}
	return .None
}

@(private)
freeze :: proc(p: ^Parser) -> bool {
	st := p.st
	for &b, i in st.blocks {
		sp := p.spans[i]
		b.text = string(st.text[sp.tlo:sp.thi])
		b.runs = st.runs[sp.rlo:sp.rhi]
	}
	for sp in p.fb {
		if !push(p, &st.fallbacks, string(st.text[sp.lo:sp.hi])) {
			return false
		}
	}
	for b in st.blocks {
		if b.kind == .Image {
			if !push(p, &st.targets, b.target) {
				return false
			}
		}
	}
	return true
}

@(private)
run_blocks :: proc(p: ^Parser) {
	n := len(p.src)
	pos, no := 0, 0
	for pos < n && p.err == .None {
		ln := read_line(p, pos, no)
		p.st.stats.lines += 1
		pos = ln.next
		no += 1
		p.next_pos = pos
		p.next_no = no
		p.skip_set = false
		process_line(p, ln)
		if p.err != .None {
			return
		}
		if p.skip_set {
			pos = p.skip_to
			no = p.skip_no
		}
	}
	flush_group(p)
}

// Where a line's own syntax starts: the first non-indent byte.
@(private)
syntax_start :: proc(p: ^Parser, ln: Line) -> int {
	pos, _ := indent_of(p.src, ln.lo, ln.hi)
	return pos
}

@(private)
pop_frames :: proc(p: ^Parser, ind: int) {
	for len(p.frames) > 0 && p.frames[len(p.frames) - 1].content_col > ind {
		pop(&p.frames)
	}
}

@(private)
frame_depth :: proc(p: ^Parser) -> int {
	if len(p.frames) == 0 {
		return 0
	}
	return len(p.frames) - 1
}

@(private)
process_line :: proc(p: ^Parser, ln: Line) {
	src := p.src
	qd, cp, over := quote_scan(src, ln.lo, ln.hi, p.lim.depth)
	if over {
		fail(p, .Depth_Limit)
		return
	}
	rl, ind := indent_of(src, cp, ln.hi)
	if rl >= ln.hi {
		if qd == 0 {
			flush_group(p)
			return
		}
		bare_quote(p, ln, qd)
		return
	}
	if qd != p.frame_qd {
		clear(&p.frames)
		p.frame_qd = qd
	}
	if len(p.frames) + qd > p.lim.depth {
		fail(p, .Depth_Limit)
		return
	}
	if p.g.active && p.g.qd != qd {
		flush_group(p)
	}
	open_lo := syntax_start(p, ln)
	c := src[rl]

	// Opaque regions, also after quote prefixes.
	if op, ok := opaque_opener(src, rl, ln.hi); ok {
		flush_group(p)
		pop_frames(p, ind)
		run_opaque(p, ln, rl, op, qd)
		return
	}
	// ATX heading
	if c == '#' {
		cnt := run_of(src, rl, ln.hi, '#')
		after := rl + cnt
		if after >= ln.hi || is_hws(src[after]) {
			flush_group(p)
			pop_frames(p, ind)
			sp := trim_ws(src, after, ln.hi)
			if sp.lo >= sp.hi {
				literal_paragraph(p, ln)
				return
			}
			p.g = Group{active = true, kind = .Heading, level = min(cnt, 6), qd = qd, depth = frame_depth(p), cdepth = len(p.frames) + qd, open_lo = open_lo, line0 = ln.no}
			add_line(p, sp.lo, sp.hi, ln.no)
			flush_group(p)
			return
		}
	}
	// Thematic break
	if (c == '-' || c == '*') && is_rule(src, rl, ln.hi, c) {
		flush_group(p)
		pop_frames(p, ind)
		emit_rule(p, open_lo, ln, qd)
		return
	}
	// List marker
	if m, ok := parse_marker(src, rl, ln.hi); ok && admits_marker(p, m, ind) {
		if m.content_lo >= ln.hi || blank_from(src, m.content_lo, ln.hi) {
			flush_group(p)
			literal_paragraph(p, ln)
			return
		}
		flush_group(p)
		start_item(p, ln, m, ind, qd, open_lo)
		return
	}
	// Caption / term prefixes
	if (c == '^' || c == ':') && rl + 1 < ln.hi && is_hws(src[rl + 1]) {
		sp := trim_ws(src, rl + 1, ln.hi)
		if sp.lo < sp.hi {
			flush_group(p)
			pop_frames(p, ind)
			p.g = Group{active = true, kind = .Paragraph, qd = qd, depth = frame_depth(p), cdepth = len(p.frames) + qd, open_lo = open_lo, line0 = ln.no}
			add_line(p, sp.lo, sp.hi, ln.no)
			return
		}
	}
	// Link reference definition: suppressed whole line.
	if c == '[' && is_link_def(src, rl, ln.hi) {
		flush_group(p)
		return
	}
	sp := trim_ws(src, rl, ln.hi)
	// Table row candidate
	if c == '|' && sp.hi - sp.lo >= 3 && src[sp.hi - 1] == '|' && !escaped_at(src, sp.lo, sp.hi - 1) {
		flush_group(p)
		pop_frames(p, ind)
		p.g = Group{active = true, kind = .Paragraph, qd = qd, depth = frame_depth(p), cdepth = len(p.frames) + qd, open_lo = open_lo, line0 = ln.no, row = true}
		add_line(p, sp.lo, sp.hi, ln.no)
		flush_row(p, ln, qd)
		return
	}
	// Plain prose: lazy continuation or a new group.
	if p.g.active && !p.g.row {
		add_line(p, sp.lo, sp.hi, ln.no)
		return
	}
	pop_frames(p, ind)
	kind := Kind.Paragraph
	if qd > 0 {
		kind = .Quote
	}
	p.g = Group{active = true, kind = kind, qd = qd, depth = frame_depth(p), cdepth = len(p.frames) + qd, open_lo = open_lo, line0 = ln.no}
	add_line(p, sp.lo, sp.hi, ln.no)
}

@(private)
blank_from :: proc(src: string, lo, hi: int) -> bool {
	return all_hws(src, lo, hi)
}

// `\` immediately before position i (an odd number of backslashes).
@(private)
escaped_at :: proc(src: string, lo, i: int) -> bool {
	k := 0
	for j := i - 1; j >= lo && src[j] == '\\'; j -= 1 {
		k += 1
	}
	return k % 2 == 1
}

@(private)
is_rule :: proc(src: string, lo, hi: int, c: u8) -> bool {
	cnt := 0
	for i in lo ..< hi {
		switch src[i] {
		case c:
			cnt += 1
		case ' ', '\t':
		case:
			return false
		}
	}
	return cnt >= 3
}

@(private)
is_link_def :: proc(src: string, lo, hi: int) -> bool {
	// [id]: url
	i := lo + 1
	if i < hi && src[i] == '^' {
		return false
	}
	id_lo := i
	for i < hi && src[i] != ']' && src[i] != '[' {
		i += 1
	}
	if i >= hi || src[i] != ']' || i == id_lo {
		return false
	}
	i += 1
	if i >= hi || src[i] != ':' {
		return false
	}
	i += 1
	if i >= hi || !is_hws(src[i]) {
		return false
	}
	return !all_hws(src, i, hi)
}

// Whether the source has a `[label]:` line, after quote prefixes, indentation and
// list markers. Deliberately broader than is_link_def, also counting empty and
// opaque definitions, so that a possibly defined reference stays literal. ok is
// false on allocation failure.
@(private)
label_defined :: proc(p: ^Parser, label: string) -> (defined, ok: bool) {
	if !p.defs_ok {
		p.defs = make([dynamic]string, p.a)
		src := p.src
		for pos := 0; pos < len(src); {
			ln := read_line(p, pos, 0)
			pos = ln.next
			_, cp, _ := quote_scan(src, ln.lo, ln.hi, p.lim.depth)
			at, _ := indent_of(src, cp, ln.hi)
			for at < ln.hi {
				m, is_marker := parse_marker(src, at, ln.hi)
				if !is_marker {
					break
				}
				at = m.content_lo
			}
			if at >= ln.hi || src[at] != '[' {
				continue
			}
			j := at + 1
			for j < ln.hi && src[j] != ']' && src[j] != '[' {
				j += 1
			}
			if j + 1 < ln.hi && src[j] == ']' && src[j + 1] == ':' {
				if !push(p, &p.defs, src[at + 1:j]) {
					return false, false
				}
			}
		}
		slice.sort(p.defs[:])
		p.defs_ok = true
	}
	_, found := slice.binary_search(p.defs[:], label)
	return found, true
}

@(private)
Marker :: struct {
	family:      u8,
	ordered:     bool,
	alpha:       bool, // single ASCII letter
	roman:       bool, // the letter is also a roman numeral
	number:      u64,
	task:        u8, // 0 none, 1 unchecked, 2 checked
	width:       int, // bytes of the marker itself
	content_lo:   int,
	text_col_off: int, // columns from marker start to content start
}

// A bullet, decimal or single-letter list marker followed by horizontal space or
// EOL. An alphabetic marker also needs admits_marker.
@(private)
parse_marker :: proc(src: string, lo, hi: int) -> (m: Marker, ok: bool) {
	c := src[lo]
	j := lo
	switch {
	case c == '-' || c == '+' || c == '*':
		m.family = c
		j = lo + 1
	case c >= '0' && c <= '9':
		k := lo
		var_over := false
		num: u64
		for k < hi && src[k] >= '0' && src[k] <= '9' {
			d := u64(src[k] - '0')
			if num > (max(u64) - d) / 10 {
				var_over = true
			} else {
				num = num * 10 + d
			}
			k += 1
		}
		if var_over || k >= hi || (src[k] != '.' && src[k] != ')') {
			return {}, false
		}
		m.family = src[k]
		m.ordered = true
		m.number = num
		j = k + 1
	case (c | 0x20) >= 'a' && (c | 0x20) <= 'z' && lo + 1 < hi && (src[lo + 1] == '.' || src[lo + 1] == ')'):
		// Four families: letter case and delimiter.
		m.family = 'a' if c >= 'a' else 'A'
		if src[lo + 1] == ')' {
			m.family += 1
		}
		m.ordered = true
		m.alpha = true
		switch c | 0x20 {
		case 'i', 'v', 'x', 'l', 'c', 'd', 'm':
			m.roman = true
		}
		m.number = u64((c | 0x20) - 'a') + 1
		j = lo + 2
	case:
		return {}, false
	}
	if j < hi && !is_hws(src[j]) {
		return {}, false
	}
	m.width = j - lo
	// separator columns
	k := j
	sepcols := 0
	for k < hi && is_hws(src[k]) {
		if src[k] == '\t' {
			sepcols = ((m.width + sepcols) / 4 + 1) * 4 - m.width
		} else {
			sepcols += 1
		}
		k += 1
	}
	if sepcols > 4 {
		sepcols = 1
	}
	if sepcols == 0 {
		sepcols = 1
	}
	m.content_lo = k
	m.text_col_off = m.width + sepcols
	// Task prefix on bullets.
	if !m.ordered && k + 3 <= hi && src[k] == '[' && src[k + 2] == ']' && (k + 3 == hi || is_hws(src[k + 3])) {
		switch src[k + 1] {
		case ' ':
			m.task = 1
		case 'x', 'X':
			m.task = 2
		}
		if m.task != 0 {
			m.content_lo = k + 3
			for m.content_lo < hi && is_hws(src[m.content_lo]) {
				m.content_lo += 1
			}
		}
	}
	return m, true
}

// An alphabetic marker continues a sibling list of its own family. Otherwise it
// opens a list only where no text is open, and never with a roman numeral letter,
// whose list style and number this subset does not resolve.
@(private)
admits_marker :: proc(p: ^Parser, m: Marker, ind: int) -> bool {
	if !m.alpha {
		return true
	}
	k := len(p.frames)
	for k > 0 && p.frames[k - 1].content_col > ind && ind < p.frames[k - 1].marker_col {
		k -= 1
	}
	if k > 0 && p.frames[k - 1].content_col > ind && p.frames[k - 1].family == m.family {
		return true
	}
	return !m.roman && !p.g.active
}

@(private)
format_ordinal :: proc(buf: ^[24]u8, n: u64) -> string {
	i := len(buf)
	i -= 1
	buf[i] = '.'
	v := n
	if v == 0 {
		i -= 1
		buf[i] = '0'
	}
	for v > 0 {
		i -= 1
		buf[i] = u8('0' + v % 10)
		v /= 10
	}
	return string(buf^[i:])
}

@(private)
start_item :: proc(p: ^Parser, ln: Line, m: Marker, ind, qd, open_lo: int) {
	// Settle the frame stack.
	for len(p.frames) > 0 {
		top := p.frames[len(p.frames) - 1]
		if top.content_col <= ind || ind >= top.marker_col {
			break
		}
		pop(&p.frames)
	}
	number: u64
	if len(p.frames) > 0 && p.frames[len(p.frames) - 1].content_col > ind {
		// sibling of the top frame
		top := &p.frames[len(p.frames) - 1]
		if top.family == m.family {
			number = top.next
			if top.next != max(u64) {
				top.next += 1
			}
		} else {
			number = m.number
			top^ = Frame{marker_col = ind, content_col = ind + m.text_col_off, family = m.family, next = m.number if m.number == max(u64) else m.number + 1}
		}
	} else {
		if len(p.frames) + qd + 1 > p.lim.depth {
			fail(p, .Depth_Limit)
			return
		}
		number = m.number
		nx := m.number
		if nx != max(u64) {
			nx += 1
		}
		if !push(p, &p.frames, Frame{marker_col = ind, content_col = ind + m.text_col_off, family = m.family, next = nx}) {
			return
		}
	}
	marker: string
	switch {
	case m.task == 1:
		marker = "[ ]"
	case m.task == 2:
		marker = "[x]"
	case m.ordered:
		nb: [24]u8
		s := format_ordinal(&nb, number)
		if !charge(p, len(s)) {
			return
		}
		mk, ok := aux_copy(p, s)
		if !ok {
			return
		}
		marker = mk
	case:
		marker = "•"
	}
	if !m.ordered && !charge(p, len(marker)) {
		return
	}
	p.g = Group {
		active  = true,
		kind    = .List_Item,
		qd      = qd,
		cdepth  = len(p.frames) + qd,
		depth   = len(p.frames) - 1,
		marker  = marker,
		open_lo = open_lo,
		line0   = ln.no,
	}
	sp := trim_ws(p.src, m.content_lo, ln.hi)
	add_line(p, sp.lo, sp.hi, ln.no)
}

@(private)
charge :: proc(p: ^Parser, n: int) -> bool {
	if !admit(p.cooked, p.lim.cooked_bytes, n) {
		return fail(p, .Output_Limit)
	}
	p.cooked += n
	return true
}

@(private)
aux_copy :: proc(p: ^Parser, s: string) -> (string, bool) {
	if len(s) == 0 {
		return "", true
	}
	buf, err := make([]u8, len(s), p.a)
	if err != nil {
		fail(p, .Out_Of_Memory)
		return "", false
	}
	if _, perr := append(&p.st.chunks, buf); perr != nil {
		delete(buf, p.a)
		fail(p, .Out_Of_Memory)
		return "", false
	}
	copy(buf, s)
	return string(buf), true
}

// Appends one content line to the active group (joined by a soft break).
@(private)
add_line :: proc(p: ^Parser, lo, hi, line: int) {
	if len(p.segs) > 0 {
		if _, err := append(&p.jb, '\n'); err != nil {
			fail(p, .Out_Of_Memory)
			return
		}
	}
	if !push(p, &p.segs, Seg{jlo = len(p.jb), slo = lo, len = hi - lo, line = line}) {
		return
	}
	if hi > lo {
		if _, err := append(&p.jb, ..transmute([]u8)p.src[lo:hi]); err != nil {
			fail(p, .Out_Of_Memory)
		}
	}
}

@(private)
flush_group :: proc(p: ^Parser) {
	if !p.g.active {
		return
	}
	g := p.g
	p.g.active = false
	if p.err == .None {
		p.st.stats.groups += 1
		emit_group(p, g)
	}
	clear(&p.jb)
	clear(&p.segs)
	p.seg_cur = 0
}

// A table row occupies its own group and consumes a following delimiter row.
@(private)
flush_row :: proc(p: ^Parser, ln: Line, qd: int) {
	p.g.row = true
	g := p.g
	p.g.active = false
	if p.err == .None {
		p.st.stats.groups += 1
		emit_group(p, g)
	}
	clear(&p.jb)
	clear(&p.segs)
	p.seg_cur = 0
}

// Bare quote prefix: separator between quoted lines of equal depth, else literal.
@(private)
bare_quote :: proc(p: ^Parser, ln: Line, qd: int) {
	src := p.src
	sep := false
	if p.g.active && p.g.qd == qd && (p.g.kind == .Quote || p.g.kind == .List_Item || p.g.kind == .Paragraph) && !p.g.row {
		if ln.next < len(src) {
			nl := read_line(p, ln.next, ln.no + 1)
			nqd, ncp, nover := quote_scan(src, nl.lo, nl.hi, p.lim.depth)
			if !nover && nqd == qd {
				rl, _ := indent_of(src, ncp, nl.hi)
				sep = rl < nl.hi
			}
		}
	}
	flush_group(p)
	if !sep {
		literal_paragraph(p, ln)
	}
}

// The original line excluding EOL as one plain paragraph with zero context.
@(private)
literal_paragraph :: proc(p: ^Parser, ln: Line) {
	if ln.hi <= ln.lo {
		return
	}
	begin_block(p, .Paragraph, 0, 0, 0, "", ln.lo, ln.no)
	add_piece(p, p.src[ln.lo:ln.hi], {}, 0, "", false, -1, ln.lo, ln.hi, ln.no)
	end_block(p)
}

@(private)
emit_rule :: proc(p: ^Parser, open_lo: int, ln: Line, qd: int) {
	hi := ln.hi
	for hi > open_lo && is_hws(p.src[hi - 1]) {
		hi -= 1
	}
	if !admit(len(p.st.blocks), p.lim.blocks, 1) {
		fail(p, .Output_Limit)
		return
	}
	b := Block {
		kind        = .Rule,
		at          = Anchor{bytes = {open_lo, hi}, line = ln.no},
		depth       = frame_depth(p),
		quote_depth = qd,
		request     = -1,
	}
	if !push(p, &p.st.blocks, b) {
		return
	}
	t := len(p.st.text)
	push(p, &p.spans, BSpan{t, t, len(p.st.runs), len(p.st.runs)})
}
