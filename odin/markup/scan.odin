package markup

// Block-level scan: physical lines, containers, opaque regions and groups of
// prose lines. Every loop advances a monotone cursor by a positive width.

import "base:runtime"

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
	bullet:      u8, // 0 for an ordered list
	first, prev: Ordinal,
	list:        int, // index into lists, ordered only
}

// An ordered list. Its start may be reread while items arrive, so markers are
// formatted only in freeze.
@(private)
List :: struct {
	start, count: u64,
}

@(private)
Item :: struct {
	block, list: int,
	nth:         u64,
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
	list:    int, // ordered list index plus one, 0 for none
	nth:     u64,
	hashes:  int, // heading marker length, uncapped
	foot:    bool,
	ind:     int, // indentation of a footnote definition
	footnote: string,
	id:       string, // raw id of an attribute line before a heading
	has_id:   bool,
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
	list:   int, // ordered list index plus one, 0 for none
	nth:    u64,
	ref:    int, // image reference index plus one, 0 for none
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
	lazy_qd: int,
	item: Pending_Item,
	item_quotes: int,
	g:        Group,
	jb:       [dynamic]u8,
	segs:     [dynamic]Seg,
	seg_cur:  int,
	toks:     [dynamic]Tok,
	stk:      [dynamic]Open,
	spans:    [dynamic]BSpan,
	run_link: [dynamic]int,
	fb:       [dynamic]Span,
	lists:    [dynamic]List,
	items:    [dynamic]Item,
	defs:     [dynamic]Def,
	refs:     [dynamic]Ref,
	parts:    [dynamic]Span, // continuation lines of one definition
	tmp:      [dynamic]u8, // label and address assembly
	link_seq: int,
	attrs:    Pending,
	divs:     [dynamic]Div,
	heads:    [dynamic]Heading,
	words:    [dynamic]u8, // heading texts
	slug:     [dynamic]u8, // heading identifiers before numbering
	ids:      [dynamic]u8, // numbered identifiers, reserved once
	named:    bool,
	scan_hi:  int, // end of the group or table cell being tokenized
	brackets:   [dynamic]Bracket, // of the span being tokenized, see labels.odin
	bracket_at: int,
	table:      Table_End, // see rows.odin
	quotes:   [2]int, // pending single and double quote tokens
	cur:      Cur,
	// inline emission state
	bold, ital:      int,
	signs:           [7]int, // open braced and sign styles, see SIGN_FLAGS
	link_ref:        int, // reference index plus one of the open link
	footnote:        string, // label waiting for the first committed block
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
	delete(p.lists)
	delete(p.items)
	delete(p.refs)
	delete(p.parts)
	delete(p.tmp)
	delete(p.divs)
	delete(p.heads)
	delete(p.words)
	delete(p.slug)
	delete(p.ids)
	delete(p.brackets)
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
	p.lists = make([dynamic]List, p.a)
	p.items = make([dynamic]Item, p.a)
	p.defs = make([dynamic]Def, p.a)
	p.refs = make([dynamic]Ref, p.a)
	p.parts = make([dynamic]Span, p.a)
	p.tmp = make([dynamic]u8, p.a)
	p.divs = make([dynamic]Div, p.a)
	p.heads = make([dynamic]Heading, p.a)
	p.words = make([dynamic]u8, p.a)
	p.slug = make([dynamic]u8, p.a)
	p.ids = make([dynamic]u8, p.a)
	p.brackets = make([dynamic]Bracket, p.a)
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
	if !resolve_refs(p) {
		return false
	}
	for it in p.items {
		start := p.lists[it.list].start
		number := start + it.nth if it.nth <= max(u64) - start else max(u64)
		nb: [24]u8
		s := format_ordinal(&nb, number)
		if !charge(p, len(s)) {
			return false
		}
		mk, ok := aux_copy(p, s)
		if !ok {
			return false
		}
		st.blocks[it.block].marker = mk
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
	for len(p.frames) > 0 && p.frames[len(p.frames) - 1].marker_col >= ind {
		pop(&p.frames)
		forget_id(p)
	}
	if p.item.frames > len(p.frames) {
		p.item.on = false
	}
	settle_divs(p, p.frame_qd, ind)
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
	if p.item_quotes > 0 {
		if p.g.active && len(p.frames) > 0 && qd == p.frame_qd + p.item_quotes {
			pos, _ := strip_quotes(src, ln.lo, ln.hi, p.frame_qd)
			_, outer_ind := indent_of(src, pos, ln.hi)
			if outer_ind > p.frames[len(p.frames) - 1].marker_col {
				qd = p.frame_qd
				ind = outer_ind
			} else {
				p.item_quotes = 0
			}
		} else {
			p.item_quotes = 0
		}
	}
	if qd < p.lazy_qd && lazy_line(p, rl, ln.hi) {
		qd = p.lazy_qd
	}
	p.lazy_qd = qd
	if rl >= ln.hi {
		p.attrs = {}
		settle_divs(p, qd, max(int))
		if qd != p.table.qd {
			p.table = {}
		}
		if qd == 0 {
			flush_group(p)
			return
		}
		bare_quote(p, ln, qd)
		return
	}
	if qd != p.frame_qd {
		if len(p.frames) > 0 || qd < p.frame_qd {
			forget_id(p)
		}
		clear(&p.frames)
		p.item.on = false
		p.frame_qd = qd
		settle_divs(p, qd, max(int))
	}
	if container_depth(p, qd) > p.lim.depth {
		fail(p, .Depth_Limit)
		return
	}
	if p.g.active && p.g.qd != qd {
		flush_group(p)
	}
	open_lo := syntax_start(p, ln)
	inner := false
	for p.err == .None {
		next, column, again := process_content(p, ln, rl, ind, qd, open_lo, inner)
		if !again {
			return
		}
		rl, ind = next, column
		inner = true
		if prefixes, pos, inner_over := quote_scan(src, rl, ln.hi, p.lim.depth); prefixes > 0 {
			p.item_quotes += prefixes
			if inner_over || container_depth(p, qd) > p.lim.depth {
				fail(p, .Depth_Limit)
				return
			}
			rl, column = indent_of(src, pos, ln.hi)
			ind += column
			if rl >= ln.hi {
				return
			}
		}
	}
}

@(private)
process_content :: proc(p: ^Parser, ln: Line, rl, ind, qd, line_open: int, inner: bool) -> (next, column: int, again: bool) {
	src := p.src
	table := p.table
	p.table = {}
	open_lo := rl if inner else line_open
	c := src[rl]

	if n := bare_colons(src, rl, ln.hi); n > 0 && div_fence(p, n, ind, qd) {
		return
	}
	line := trim_ws(src, rl, ln.hi)
	attributes := c == '{' && attr_line(p, src[line.lo:line.hi])
	if attributes && !text_open(p, ind) {
		attributes_line(p, ln, ind, qd, open_lo, src[line.lo:line.hi])
		return
	}
	defer p.attrs.on = false
	// Opaque regions, also after quote prefixes.
	if op, ok := opaque_opener(src, rl, ln.hi); ok {
		flush_group(p)
		pop_frames(p, ind)
		forget_id(p)
		run_opaque(p, ln, rl, op, qd)
		return
	}
	// ATX heading. A run of the same length continues an open heading.
	if c == '#' {
		cnt := run_of(src, rl, ln.hi, '#')
		after := rl + cnt
		if (after >= ln.hi || is_hws(src[after])) && (!inner || !all_hws(src, after, ln.hi)) {
			sp := trim_ws(src, after, ln.hi)
			if p.g.active && p.g.kind == .Heading && cnt == p.g.hashes {
				if sp.lo < sp.hi {
					add_line(p, sp.lo, sp.hi, ln.no)
				}
				return
			}
			flush_group(p)
			pop_frames(p, ind)
			if sp.lo >= sp.hi {
				literal_paragraph(p, ln)
				return
			}
			lo, at := open_lo, ln.no
			if container_depth(p, qd) > 0 {
				lo, at = attr_start(p, qd, lo, at) // a section takes the attributes of a top level heading
			}
			p.g = Group{active = true, kind = .Heading, level = min(cnt, 6), hashes = cnt, qd = qd, depth = frame_depth(p), cdepth = container_depth(p, qd), open_lo = lo, line0 = at, id = p.attrs.id, has_id = p.attrs.has_id}
			add_line(p, sp.lo, sp.hi, ln.no)
			return
		}
	}
	// Thematic break
	if (c == '-' || c == '*') && is_rule(src, rl, ln.hi, c) {
		flush_group(p)
		pop_frames(p, ind)
		forget_id(p)
		emit_rule(p, open_lo, ln, qd)
		return
	}
	// List marker
	if m, ok := parse_marker(src, rl, ln.hi); ok && (!m.soft || !text_open(p, ind)) {
		if m.content_lo < ln.hi {
			had_group := p.g.active
			flush_group(p)
			start_item(p, ln, m, ind, qd, open_lo, had_group)
			return m.content_lo, ind + m.text_col_off, true
		}
		if !inner {
			flush_group(p)
			literal_paragraph(p, ln)
			return
		}
	}
	// A term, or the caption of the table above.
	if rl + 1 < ln.hi && (c == ':' && is_hws(src[rl + 1]) || c == '^' && src[rl + 1] == ' ' && takes_caption(p, table, qd, ind)) {
		sp := trim_ws(src, rl + 1, ln.hi)
		if sp.lo < sp.hi {
			flush_group(p)
			pop_frames(p, ind)
			p.g = Group{active = true, kind = .Quote if qd > 0 else .Paragraph, qd = qd, depth = frame_depth(p), cdepth = container_depth(p, qd), open_lo = open_lo, line0 = ln.no}
			take_item(p)
			add_line(p, sp.lo, sp.hi, ln.no)
			return
		}
	}
	// Footnote and link reference definitions, only where no text is open.
	if c == '[' && !text_open(p, ind) {
		if label, content, ok := footnote_def(src, rl, ln.hi); ok {
			flush_group(p)
			pop_frames(p, ind)
			if content.lo >= content.hi {
				literal_paragraph(p, ln) // an empty definition stays visible
				return
			}
			kind := Kind.Quote if qd > 0 else Kind.Paragraph
			p.g = Group{active = true, kind = kind, qd = qd, depth = frame_depth(p), cdepth = container_depth(p, qd), open_lo = open_lo, line0 = ln.no, foot = true, ind = ind, footnote = label}
			take_item(p)
			add_line(p, content.lo, content.hi, ln.no)
			return
		}
		if label, rest, ok := link_def(src, rl, ln.hi); ok {
			flush_group(p)
			pop_frames(p, ind)
			record_def(p, ln, qd, label, rest)
			return
		}
	}
	sp := line
	// A delimiter line without a row above shows nothing.
	if c == '|' && delimiter_line(src, sp.lo, sp.hi) && !text_open(p, ind) {
		flush_group(p)
		pop_frames(p, ind)
		forget_id(p)
		p.table = {true, qd, len(p.frames)}
		return
	}
	// Table row candidate
	if c == '|' && sp.hi - sp.lo >= 2 && src[sp.hi - 1] == '|' && !escaped_at(src, sp.lo, sp.hi - 1) {
		flush_group(p)
		pop_frames(p, ind)
		forget_id(p)
		p.g = Group{active = true, kind = .Paragraph, qd = qd, depth = frame_depth(p), cdepth = container_depth(p, qd), open_lo = open_lo, line0 = ln.no, row = true}
		add_line(p, sp.lo, sp.hi, ln.no)
		flush_row(p, ln, qd)
		p.table = {true, qd, len(p.frames)}
		return
	}
	// Plain prose: lazy continuation or a new group.
	if p.g.active && !p.g.row {
		add_line(p, sp.lo, sp.hi, ln.no)
		return
	}
	pop_frames(p, ind)
	forget_id(p)
	kind := Kind.Paragraph
	if qd > 0 {
		kind = .Quote
	}
	lo, at := attr_start(p, qd, open_lo, ln.no)
	p.g = Group{active = true, kind = kind, qd = qd, depth = frame_depth(p), cdepth = container_depth(p, qd), open_lo = lo, line0 = at}
	take_item(p)
	add_line(p, sp.lo, sp.hi, ln.no)
	return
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

// `[^label]: content` with a one line label. The content may be empty.
@(private)
footnote_def :: proc(src: string, lo, hi: int) -> (label: string, content: Span, ok: bool) {
	if lo + 1 >= hi || src[lo] != '[' || src[lo + 1] != '^' {
		return
	}
	j := lo + 2
	for j < hi && src[j] != ']' && src[j] != '[' && src[j] != '\r' {
		j += 1
	}
	if j + 1 >= hi || j == lo + 2 || src[j] != ']' || src[j + 1] != ':' {
		return
	}
	return src[lo + 2:j], trim_ws(src, j + 2, hi), true
}

// Whether paragraph text is open, so that a soft block starter at indentation
// `ind` continues it. A line at or left of its item's marker ends that item.
@(private)
text_open :: proc(p: ^Parser, ind: int) -> bool {
	if !p.g.active || p.g.row || p.g.kind == .Heading {
		return false
	}
	if p.g.foot && ind <= p.g.ind {
		return false
	}
	return !(len(p.frames) > 0 && ind <= p.frames[len(p.frames) - 1].marker_col)
}

@(private)
new_frame :: proc(p: ^Parser, m: Marker, ind: int) -> (f: Frame, ok: bool) {
	f = Frame{marker_col = ind, content_col = ind + m.text_col_off, bullet = m.bullet, first = m.ord, prev = m.ord}
	if m.bullet == 0 {
		f.list = len(p.lists)
		if !push(p, &p.lists, List{start = m.ord.value}) {
			return f, false
		}
	}
	return f, true
}

@(private)
start_item :: proc(p: ^Parser, ln: Line, m: Marker, ind, qd, open_lo: int, had_group: bool) {
	// Settle the frame stack.
	for len(p.frames) > 0 {
		top := p.frames[len(p.frames) - 1]
		if top.content_col <= ind || ind >= top.marker_col {
			break
		}
		pop(&p.frames)
	}
	forget_id(p)
	settle_divs(p, qd, ind)
	if len(p.frames) > 0 && p.frames[len(p.frames) - 1].content_col > ind &&
	   (had_group || ind <= p.frames[len(p.frames) - 1].marker_col) {
		// sibling of the top frame
		top := &p.frames[len(p.frames) - 1]
		same := top.bullet == m.bullet
		if same && m.bullet == 0 {
			a, b, continued := list_continues(top.prev, m.ord)
			same = continued
			if continued {
				if top.first == top.prev {
					top.first = a
					p.lists[top.list].start = top.first.value
				}
				top.prev = b
			}
		}
		if !same {
			f, ok := new_frame(p, m, ind)
			if !ok {
				return
			}
			top^ = f
		}
	} else {
		if container_depth(p, qd) + 1 > p.lim.depth {
			fail(p, .Depth_Limit)
			return
		}
		f, ok := new_frame(p, m, ind)
		if !ok || !push(p, &p.frames, f) {
			return
		}
	}
	list := 0
	nth: u64
	marker: string
	if m.bullet == 0 {
		top := p.frames[len(p.frames) - 1]
		list = top.list + 1
		nth = p.lists[top.list].count
		p.lists[top.list].count += 1
	} else {
		marker = "[ ]" if m.task == 1 else "[x]" if m.task == 2 else "•"
	}
	p.item = Pending_Item{true, marker, list, nth, qd, len(p.frames), open_lo, ln.no}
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

// A bare quote prefix separates quoted paragraphs when the quote continues.
@(private)
bare_quote :: proc(p: ^Parser, ln: Line, qd: int) {
	src := p.src
	sep := false
	if ln.next < len(src) {
		nl := read_line(p, ln.next, ln.no + 1)
		nqd, ncp, over := quote_scan(src, nl.lo, nl.hi, p.lim.depth)
		if !over {
			rl, _ := indent_of(src, ncp, nl.hi)
			quoted_group := p.g.active && p.g.qd == qd && !p.g.row || p.table.on && p.table.qd == qd
			sep = rl < nl.hi && (nqd == qd && quoted_group || nqd < qd && lazy_line(p, rl, nl.hi))
		}
	}
	flush_group(p)
	if !sep {
		p.table = {}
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
	lo, line := attr_start(p, qd, open_lo, ln.no)
	b := Block {
		kind        = .Rule,
		at          = Anchor{bytes = {lo, hi}, line = line},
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

// A line without its full quote prefix can continue only as prose.
@(private)
lazy_line :: proc(p: ^Parser, lo, hi: int) -> bool {
	if lo >= hi {
		return false
	}
	src := p.src
	if bare_colons(src, lo, hi) > 0 {
		return false
	}
	if _, ok := opaque_opener(src, lo, hi); ok {
		return false
	}
	sp := trim_ws(src, lo, hi)
	c := src[lo]
	if c == '{' && attr_line(p, src[sp.lo:sp.hi]) {
		return false
	}
	if c == '#' {
		end := lo + run_of(src, lo, hi, '#')
		if end == hi || is_hws(src[end]) {
			return false
		}
	}
	if (c == '-' || c == '*') && is_rule(src, lo, hi, c) {
		return false
	}
	if _, ok := parse_marker(src, lo, hi); ok {
		return false
	}
	if c == ':' && lo + 1 < hi && is_hws(src[lo + 1]) {
		return false
	}
	if c == '[' {
		if _, _, ok := link_def(src, lo, hi); ok {
			return false
		}
		if _, _, ok := footnote_def(src, lo, hi); ok {
			return false
		}
	}
	return !(c == '|' && sp.hi - sp.lo >= 2 && src[sp.hi - 1] == '|' && !escaped_at(src, lo, sp.hi - 1))
}
