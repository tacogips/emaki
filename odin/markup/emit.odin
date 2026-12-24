package markup

// Emission: turns the tokens of one prose group into blocks and runs, creates
// requests, and builds Code, Rule, Typeset and Image blocks. Pass B of the
// inline engine.

@(private)
begin_block :: proc(p: ^Parser, kind: Kind, level, depth, qd: int, marker: string, lo, line: int) {
	p.cur = Cur {
		open   = true,
		kind   = kind,
		level  = level,
		depth  = depth,
		qd     = qd,
		marker = marker,
		lo     = lo,
		hi     = lo,
		line   = line,
		tlo    = len(p.st.text),
		rlo    = len(p.st.runs),
		req    = -1,
	}
}

@(private)
end_block :: proc(p: ^Parser) {
	c := &p.cur
	if !c.open {
		return
	}
	c.open = false
	thi := len(p.st.text)
	if c.kind != .Image && c.kind != .Code && thi == c.tlo {
		return
	}
	if !admit(len(p.st.blocks), p.lim.blocks, 1) {
		fail(p, .Output_Limit)
		return
	}
	b := Block {
		kind        = c.kind,
		at          = Anchor{bytes = {c.lo, c.hi}, line = c.line},
		level       = c.level,
		depth       = c.depth,
		quote_depth = c.qd,
		marker      = c.marker,
		target      = c.target,
		request     = c.req,
	}
	b.footnote = p.footnote
	p.footnote = ""
	if !push(p, &p.st.blocks, b) {
		return
	}
	if c.list > 0 && !push(p, &p.items, Item{block = len(p.st.blocks) - 1, list = c.list - 1, nth = c.nth}) {
		return
	}
	if c.ref > 0 {
		p.refs[c.ref - 1].block = len(p.st.blocks) - 1
	}
	push(p, &p.spans, BSpan{c.tlo, thi, c.rlo, len(p.st.runs)})
}

// Matched link and style delimiters contribute to the block they belong to even
// though they produce no text: an opener starts a resumed block and a closer
// extends the end of an open block that already has content.
@(private)
touch_open :: proc(p: ^Parser, jlo: int) {
	c := &p.cur
	if c.open && c.lo < 0 {
		c.lo = src_start(p, jlo)
		c.line = seg_line(p, jlo)
	}
}

@(private)
touch_close :: proc(p: ^Parser, jhi: int) {
	c := &p.cur
	if c.open && c.lo >= 0 {
		c.hi = max(c.hi, src_end(p, jhi))
	}
}

// Appends one cooked fragment to the open block as a run, merging with the
// previous run when style, link and request barrier allow it.
@(private)
add_piece :: proc(
	p: ^Parser,
	text: string,
	style: Style,
	link: int,
	href: string,
	linked: bool,
	request: int,
	slo, shi, line: int,
	fix_lf := false,
) -> bool {
	if len(text) == 0 {
		return true
	}
	c := &p.cur
	if !admit(p.cooked, p.lim.cooked_bytes, len(text)) {
		return fail(p, .Output_Limit)
	}
	start := len(p.st.text)
	if _, err := append(&p.st.text, ..transmute([]u8)text); err != nil {
		return fail(p, .Out_Of_Memory)
	}
	p.cooked += len(text)
	if fix_lf {
		for k in start ..< len(p.st.text) {
			if p.st.text[k] == '\n' {
				p.st.text[k] = ' '
			}
		}
	}
	rel_lo := start - c.tlo
	rel_hi := rel_lo + len(text)
	last := len(p.st.runs) - 1
	if last >= c.rlo && request < 0 && p.st.runs[last].request < 0 && p.run_link[last] == link && p.st.runs[last].style == style &&
	   piece_merges(true, p.st.runs[last].text.hi, rel_lo) && p.st.runs[last].at.bytes.hi <= slo {
		p.st.runs[last].text.hi = rel_hi
		p.st.runs[last].at.bytes.hi = max(p.st.runs[last].at.bytes.hi, shi)
	} else {
		if !admit(len(p.st.runs), p.lim.runs, 1) {
			return fail(p, .Output_Limit)
		}
		r := Run {
			at      = Anchor{bytes = {slo, shi}, line = line},
			text    = {rel_lo, rel_hi},
			style   = style,
			linked  = linked,
			href    = href,
			request = request,
		}
		if !push(p, &p.st.runs, r) {
			return false
		}
		if !push(p, &p.run_link, link) {
			pop(&p.st.runs)
			return false
		}
	}
	if c.lo < 0 {
		c.lo = slo
		c.line = line
	}
	if c.hi < shi {
		c.hi = shi
	}
	return true
}

// The cooked text of an opaque region inside a quote: quote prefixes removed
// from every line. `body` is retained by the document (Request.text); `whole`
// (opener through closer) is transient and only copied into block text.
@(private)
Cooked :: struct {
	on:    bool,
	body:  string,
	whole: string,
}

@(private)
add_request :: proc(p: ^Parser, syn: Syntax, place: Placement, at: Anchor, body: Span, text: string) -> int {
	if !admit(len(p.st.requests), p.lim.requests, 1) {
		fail(p, .Output_Limit)
		return -1
	}
	if !push(p, &p.st.requests, Request{syntax = syn, placement = place, at = at, body = body, text = text}) {
		return -1
	}
	return len(p.st.requests) - 1
}

// A Typeset block owning a request; its sole run is the visible fallback.
@(private)
emit_typeset_block :: proc(
	p: ^Parser,
	syn: Syntax,
	place: Placement,
	anchor: Anchor,
	body: Span,
	depth: int,
	qd := 0,
	body_line := -1,
	ck := Cooked{},
) {
	src := p.src
	text := src[body.lo:body.hi]
	whole := src[anchor.bytes.lo:anchor.bytes.hi]
	if ck.on {
		text = ck.body
		whole = ck.whole
	}
	req := add_request(p, syn, place, anchor, body, text)
	if req < 0 {
		return
	}
	ts := trim_ws(text, 0, len(text))
	fbs: Span
	fb_text: string
	run_at: Anchor
	if ts.lo >= ts.hi {
		fbs = anchor.bytes
		fb_text = whole
		run_at = anchor
	} else {
		fbs = trim_ws(src, body.lo, body.hi)
		fb_text = text[ts.lo:ts.hi]
		bl := body_line if body_line >= 0 else anchor.line + 1
		run_at = Anchor{bytes = fbs, line = bl + lf_count(src[body.lo:fbs.lo])}
	}
	begin_block(p, .Typeset, 0, depth, qd, "", anchor.bytes.lo, anchor.line)
	p.cur.req = req
	if !add_piece(p, fb_text, {.Code}, 0, "", false, -1, run_at.bytes.lo, run_at.bytes.hi, run_at.line) {
		return
	}
	p.cur.hi = anchor.bytes.hi
	if !push(p, &p.fb, Span{p.cur.tlo, len(p.st.text)}) {
		return
	}
	end_block(p)
}

@(private)
emit_code :: proc(p: ^Parser, tlo, thi: int, anchor: Anchor, depth: int, text_line: int, qd := 0, ck := Cooked{}) {
	begin_block(p, .Code, 0, depth, qd, "", anchor.bytes.lo, anchor.line)
	text := ""
	if ck.on {
		text = ck.body
	} else if thi > tlo {
		text = p.src[tlo:thi]
	}
	if len(text) > 0 {
		if !add_piece(p, text, {}, 0, "", false, -1, tlo, thi, text_line) {
			return
		}
	}
	p.cur.hi = anchor.bytes.hi
	end_block(p)
}

@(private)
parse_standalone :: proc(st: ^Document_Storage, limits: Limits, syn: Syntax) -> Error {
	if blank(st.source) {
		return .None
	}
	p := Parser {
		st = st, src = st.source, lim = limits, a = st.allocator,
		link_open = -1, img_open = -1, outer_close = -1,
	}
	p.spans = make([dynamic]BSpan, p.a)
	p.run_link = make([dynamic]int, p.a)
	p.fb = make([dynamic]Span, p.a)
	defer parser_destroy(&p)
	n := len(st.source)
	emit_typeset_block(&p, syn, .Standalone, Anchor{bytes = {0, n}, line = 0}, Span{0, n}, 0, 0, 0)
	if p.err != .None {
		return p.err
	}
	if !freeze(&p) {
		return p.err
	}
	return .None
}

// ---------------------------------------------------------------------------
// Joined-buffer to source mapping (monotone cursor).

@(private)
seg_index :: proc(p: ^Parser, j: int) -> int {
	k := p.seg_cur
	for k > 0 && p.segs[k].jlo > j {
		k -= 1
	}
	for k + 1 < len(p.segs) && p.segs[k + 1].jlo <= j {
		k += 1
	}
	p.seg_cur = k
	return k
}

@(private)
src_start :: proc(p: ^Parser, j: int) -> int {
	s := p.segs[seg_index(p, j)]
	off := j - s.jlo
	if off >= s.len {
		return s.slo + s.len
	}
	return s.slo + off
}

@(private)
src_end :: proc(p: ^Parser, j: int) -> int {
	if j <= 0 {
		return src_start(p, 0)
	}
	k := seg_index(p, j - 1)
	s := p.segs[k]
	off := j - 1 - s.jlo
	if off < s.len {
		return s.slo + off + 1
	}
	if k + 1 < len(p.segs) {
		return p.segs[k + 1].slo
	}
	return s.slo + s.len
}

@(private)
seg_line :: proc(p: ^Parser, j: int) -> int {
	return p.segs[seg_index(p, j)].line
}

// ---------------------------------------------------------------------------

@(private, rodata)
SIGN_FLAGS := [4]Style_Flag{.Superscript, .Subscript, .Insert, .Highlight}

@(private)
cur_style :: proc(p: ^Parser) -> Style {
	s: Style
	if p.bold > 0 || p.force_bold {
		s += {.Bold}
	}
	if p.ital > 0 {
		s += {.Italic}
	}
	if p.del > 0 {
		s += {.Strike}
	}
	for flag, i in SIGN_FLAGS {
		if p.signs[i] > 0 {
			s += {flag}
		}
	}
	return s
}

// Cooked text from the joined buffer [a,b) (soft breaks become spaces), with
// the source anchor of the same range.
@(private)
piece_jb :: proc(p: ^Parser, a, b: int, extra: Style, text_lo := -1, text_hi := -1) -> bool {
	if b <= a {
		return true
	}
	ta, tb := a, b
	if text_lo >= 0 {
		ta, tb = text_lo, text_hi
	}
	if tb <= ta {
		return true
	}
	return add_piece(
		p,
		string(p.jb[ta:tb]),
		cur_style(p) + extra,
		p.link_id,
		p.href,
		p.linked,
		-1,
		src_start(p, a),
		src_end(p, b),
		seg_line(p, a),
		true,
	)
}

@(private)
piece_lit :: proc(p: ^Parser, text: string, a, b: int) -> bool {
	return add_piece(p, text, cur_style(p), p.link_id, p.href, p.linked, -1, src_start(p, a), src_end(p, b), seg_line(p, a))
}

@(private)
dest_string :: proc(p: ^Parser, a, b: int) -> (string, bool) {
	jb := p.jb[:]
	k := 0
	for i := a; i < b; i += 1 {
		c := jb[i]
		if c == '\\' && i + 1 < b && is_punct(jb[i + 1]) {
			continue
		}
		if c == '\n' {
			continue
		}
		k += 1
	}
	if k == 0 {
		return "", true
	}
	if !charge(p, k) {
		return "", false
	}
	buf, err := make([]u8, k, p.a)
	if err != nil {
		fail(p, .Out_Of_Memory)
		return "", false
	}
	if _, perr := append(&p.st.chunks, buf); perr != nil {
		delete(buf, p.a)
		fail(p, .Out_Of_Memory)
		return "", false
	}
	o := 0
	for i := a; i < b; i += 1 {
		c := jb[i]
		if c == '\\' && i + 1 < b && is_punct(jb[i + 1]) {
			continue
		}
		if c == '\n' {
			continue
		}
		buf[o] = c
		o += 1
	}
	return string(buf), true
}

// The address of a destination or the label of a reference, which also records
// the reference for resolution in freeze.
@(private)
address :: proc(p: ^Parser, cl: Tok, link: int) -> (s: string, ref: int, ok: bool) {
	if cl.aux == 0 {
		s, ok = dest_string(p, cl.a, cl.b)
		return
	}
	s, ok = ref_label(p, cl)
	if !ok {
		return
	}
	n := len(p.st.runs)
	if !push(p, &p.refs, Ref{label = s, link = link, rlo = n, rhi = n, block = -1}) {
		return "", 0, false
	}
	return s, len(p.refs), true
}

@(private)
start_link :: proc(p: ^Parser, cl: Tok) -> bool {
	href, ref, ok := address(p, cl, p.link_seq + 1)
	if !ok {
		return false
	}
	p.link_seq += 1
	p.link_id = p.link_seq
	p.link_ref = ref
	p.href = href
	p.linked = true
	return true
}

@(private)
end_link :: proc(p: ^Parser) {
	if p.link_ref > 0 {
		p.refs[p.link_ref - 1].rhi = len(p.st.runs)
		p.link_ref = 0
	}
	p.link_id = 0
	p.href = ""
	p.linked = false
}

// An autolink is its own link occurrence, inside a label too. It has no line
// break, so its address is a view of the retained source.
@(private)
emit_auto :: proc(p: ^Parser, t: Tok) -> bool {
	id, href, linked := p.link_id, p.href, p.linked
	p.link_seq += 1
	p.link_id = p.link_seq
	p.href = p.src[src_start(p, t.a):src_end(p, t.b)]
	p.linked = true
	ok := piece_jb_range(p, t.lo, t.hi, t.a, t.b, {})
	p.link_id, p.href, p.linked = id, href, linked
	return ok
}

// Djot drops the one space that separates content from its ticks.
@(private)
code_body :: proc(p: ^Parser, t: Tok) -> (a, b: int) {
	a, b = t.a, t.b
	if b - a >= 2 && p.jb[a] == ' ' && p.jb[a + 1] == '`' {
		a += 1
	}
	if b - a >= 2 && p.jb[b - 1] == ' ' && p.jb[b - 2] == '`' {
		b -= 1
	}
	return
}

// Whether the first top-level row structure is valid: pipes bound the line and
// every cell has at least one byte. Returns the cell count.
@(private)
row_check :: proc(p: ^Parser) -> (cells: int, ok: bool) {
	m := len(p.jb)
	prev_hi := -1
	first := true
	ti := 0
	for ti < len(p.toks) {
		t := p.toks[ti]
		if (t.kind == .Open_Link || t.kind == .Open_Image) && t.partner >= 0 {
			ti = t.partner + 1
			continue
		}
		if t.kind == .Pipe {
			if first {
				if t.lo != 0 {
					return 0, false
				}
				first = false
			} else {
				// A blank cell is valid. Adjacent pipes stay literal prose.
				if t.lo == prev_hi {
					return 0, false
				}
				cells += 1
			}
			prev_hi = t.hi
		}
		ti += 1
	}
	if first || cells == 0 || prev_hi != m {
		return 0, false
	}
	return cells, true
}

// A trimmed delimiter cell `:?-+:?`. Alignment is not stored: a row is one
// paragraph without columns.
@(private)
delimiter_cell :: proc "contextless" (s: string) -> bool {
	lo, hi := 0, len(s)
	if hi > lo && s[lo] == ':' {
		lo += 1
	}
	if hi > lo && s[hi - 1] == ':' {
		hi -= 1
	}
	for k in lo ..< hi {
		if s[k] != '-' {
			return false
		}
	}
	return hi > lo
}

// A delimiter row follows: equal cell count, each cell dashes with optional colons.
@(private)
delimiter_follows :: proc(p: ^Parser, g: Group, cells: int) -> bool {
	src := p.src
	if p.next_pos >= len(src) {
		return false
	}
	nl := read_line(p, p.next_pos, p.next_no)
	nqd, ncp, over := quote_scan(src, nl.lo, nl.hi, p.lim.depth)
	if over || nqd != g.qd {
		return false
	}
	sp := trim_ws(src, ncp, nl.hi)
	if sp.hi - sp.lo < 3 || src[sp.lo] != '|' || src[sp.hi - 1] != '|' {
		return false
	}
	count := 0
	i := sp.lo + 1
	for i <= sp.hi - 1 {
		j := i
		for j < sp.hi - 1 && src[j] != '|' {
			j += 1
		}
		cs := trim_ws(src, i, j)
		if !delimiter_cell(src[cs.lo:cs.hi]) {
			return false
		}
		count += 1
		i = j + 1
	}
	if count != cells {
		return false
	}
	p.skip_set = true
	p.skip_to = nl.next
	p.skip_no = nl.no + 1
	return true
}

@(private)
emit_group :: proc(p: ^Parser, g: Group) {
	m := len(p.jb)
	if m == 0 {
		return
	}
	p.cg = g
	if !tokenize(p, g.row) {
		return
	}
	p.bold, p.ital, p.del = 0, 0, 0
	p.signs = {}
	p.force_bold = false
	p.footnote = g.footnote
	end_link(p)
	p.media = 0
	p.link_open = -1
	p.img_open = -1
	p.outer_close = -1
	p.seg_cur = 0
	row_ok := false
	if g.row {
		cells, ok := row_check(p)
		if ok {
			row_ok = true
			p.force_bold = delimiter_follows(p, g, cells)
		}
	}
	p.cg = g
	begin_block(p, g.kind, g.level, g.depth, g.qd, g.marker, g.open_lo, g.line0)
	p.cur.list, p.cur.nth = g.list, g.nth
	nt := len(p.toks)
	pos := 0
	ti := 0
	cell_start := row_ok
	for ti < nt && p.err == .None {
		t := p.toks[ti]
		if pos < t.lo {
			tr := row_ok && t.kind == .Pipe && p.media == 0
			a, b := pos, t.lo
			if row_ok {
				if cell_start {
					for a < b && is_hws(p.jb[a]) {
						a += 1
					}
				}
				if tr {
					for b > a && is_hws(p.jb[b - 1]) {
						b -= 1
					}
				}
			}
			if !piece_jb(p, pos, t.lo, {}, a, b) {
				return
			}
			if b > a {
				cell_start = false
			}
			pos = t.lo
		}
		advanced := true
		switch t.kind {
		case .Esc:
			if !piece_lit(p, string(p.jb[t.lo + 1:t.lo + 2]), t.lo, t.hi) {
				return
			}
		case .Nbsp:
			if !piece_lit(p, " ", t.lo, t.hi) {
				return
			}
		case .Hard:
			if !piece_lit(p, "\n", t.lo, t.hi) {
				return
			}
		case .Code:
			a, b := code_body(p, t)
			if !piece_jb_range(p, t.lo, t.hi, a, b, {.Code}) {
				return
			}
		case .Code_Rest:
			if !piece_jb_range(p, t.lo, t.hi, t.lo, t.hi, {.Code}) {
				return
			}
		case .Math:
			if p.media > 0 {
				if !piece_jb_range(p, t.lo, t.hi, t.lo, t.hi, {.Code}) {
					return
				}
			} else if !emit_math(p, t) {
				return
			}
		case .Open_Link:
			if t.partner < 0 {
				advanced = false
			} else if p.media > 0 {
				cl := p.toks[t.partner]
				if !piece_jb_range(p, t.lo, cl.hi, t.lo, cl.hi, {}) {
					return
				}
				ti = t.partner
				pos = cl.hi
				advanced = false
				ti += 1
				continue
			} else {
				cl := p.toks[t.partner]
				if ti + 1 < nt && p.toks[ti + 1].kind == .Open_Image && p.toks[ti + 1].partner >= 0 && p.toks[ti + 1].lo == t.hi &&
				   p.toks[p.toks[ti + 1].partner].hi == cl.lo {
					if !start_link(p, cl) {
						return
					}
					touch_open(p, t.lo)
					p.outer_close = t.partner
					p.outer_lo = t.lo
				} else {
					if !start_link(p, cl) {
						return
					}
					touch_open(p, t.lo)
					p.link_open = ti
					p.media = 1
				}
			}
		case .Open_Image:
			if t.partner < 0 {
				advanced = false
			} else if p.media > 0 {
				cl := p.toks[t.partner]
				if !piece_jb_range(p, t.lo, cl.hi, t.lo, cl.hi, {}) {
					return
				}
				pos = cl.hi
				ti = t.partner + 1
				continue
			} else {
				cl := p.toks[t.partner]
				end_block(p)
				target, ref, ok := address(p, cl, 0)
				if !ok {
					return
				}
				lo_j := t.lo
				if p.outer_close >= 0 {
					lo_j = p.outer_lo
				}
				begin_block(p, .Image, 0, g.depth, g.qd, "", src_start(p, lo_j), seg_line(p, lo_j))
				p.cur.target = target
				p.cur.ref = ref
				p.media = 1
				p.img_open = ti
			}
		case .Close:
			switch {
			case t.partner == p.link_open:
				touch_close(p, t.hi)
				end_link(p)
				p.media = 0
				p.link_open = -1
			case t.partner == p.img_open:
				hi_j := t.hi
				if p.outer_close >= 0 {
					hi_j = p.toks[p.outer_close].hi
				}
				p.cur.hi = src_end(p, hi_j)
				end_block(p)
				if p.outer_close >= 0 {
					end_link(p)
				}
				p.media = 0
				p.img_open = -1
				begin_block(p, .Paragraph, 0, g.depth, g.qd, "", -1, 0)
			case ti == p.outer_close:
				p.outer_close = -1
			case:
				advanced = false
			}
		case .Star:
			if t.partner < 0 {
				advanced = false
			} else if t.partner > ti {
				touch_open(p, t.lo)
				p.bold += 1
			} else {
				touch_close(p, t.hi)
				p.bold -= 1
			}
		case .Under:
			if t.partner < 0 {
				advanced = false
			} else if t.partner > ti {
				touch_open(p, t.lo)
				p.ital += 1
			} else {
				touch_close(p, t.hi)
				p.ital -= 1
			}
		case .Del_Open, .Del_Close:
			if t.partner < 0 {
				advanced = false
			} else if t.kind == .Del_Open {
				touch_open(p, t.lo)
				p.del += 1
			} else {
				touch_close(p, t.hi)
				p.del -= 1
			}
		case .Auto:
			if !emit_auto(p, t) {
				return
			}
		case .Sign:
			if t.partner < 0 {
				advanced = false
			} else {
				flag := sign_flag(Open_Kind(t.aux))
				if t.partner > ti {
					touch_open(p, t.lo)
					p.signs[flag] += 1
				} else {
					touch_close(p, t.hi)
					p.signs[flag] -= 1
				}
			}
		case .Footnote:
			ok := piece_lit(p, "[", t.lo, t.lo + 1)
			ok = ok && piece_jb(p, t.a, t.b, {})
			ok = ok && piece_lit(p, "]", t.hi - 1, t.hi)
			if !ok {
				return
			}
		case .Ellipsis:
			if !piece_lit(p, "…", t.lo, t.hi) {
				return
			}
		case .En:
			if !piece_lit(p, "–", t.lo, t.hi) {
				return
			}
		case .Em:
			if !piece_lit(p, "—", t.lo, t.hi) {
				return
			}
		case .Quote:
			if t.aux == 0 {
				advanced = false
			} else {
				double := p.jb[t.lo] == '"'
				open := t.aux == 1
				s: string
				switch {
				case double && open:
					s = "“"
				case double:
					s = "”"
				case open:
					s = "‘"
				case:
					s = "’"
				}
				if !piece_lit(p, s, t.lo, t.hi) {
					return
				}
			}
		case .Pipe:
			if !row_ok || p.media > 0 {
				advanced = false
			} else {
				first := t.lo == 0
				last := t.hi == m
				// No separator before the row has produced any text.
				if !first && !last && len(p.st.text) > p.cur.tlo {
					fb := p.force_bold
					p.force_bold = false
					ok := piece_lit(p, "  |  ", t.lo, t.hi)
					p.force_bold = fb
					if !ok {
						return
					}
				}
				cell_start = true
			}
		}
		if advanced {
			pos = t.hi
			if t.kind != .Pipe {
				cell_start = false
			}
		}
		ti += 1
	}
	if p.err != .None {
		return
	}
	if pos < m {
		a, b := pos, m
		if row_ok && cell_start {
			for a < b && is_hws(p.jb[a]) {
				a += 1
			}
		}
		if !piece_jb(p, pos, m, {}, a, b) {
			return
		}
	}
	// The last block of a group ends after the group's final source byte, so
	// closing delimiters belong to the block they close.
	if p.cur.open && p.cur.lo >= 0 && len(p.st.text) > p.cur.tlo {
		last := p.segs[len(p.segs) - 1]
		p.cur.hi = max(p.cur.hi, last.slo + last.len)
	}
	end_block(p)
	p.footnote = ""
}

// Cooked text from [ta,tb) with the anchor of the whole token [lo,hi).
@(private)
piece_jb_range :: proc(p: ^Parser, lo, hi, ta, tb: int, extra: Style) -> bool {
	if tb <= ta {
		return true
	}
	return add_piece(
		p,
		string(p.jb[ta:tb]),
		cur_style(p) + extra,
		p.link_id,
		p.href,
		p.linked,
		-1,
		src_start(p, lo),
		src_end(p, hi),
		seg_line(p, lo),
		true,
	)
}

// A closed math construct outside labels: inline math is a request-owning run,
// display math splits the group around a Typeset block.
@(private)
emit_math :: proc(p: ^Parser, t: Tok) -> bool {
	src := p.src
	slo := src_start(p, t.lo)
	shi := src_end(p, t.hi)
	line := seg_line(p, t.lo)
	blo := src_start(p, t.a)
	bhi := blo
	if t.b > t.a {
		bhi = src_end(p, t.b)
	}
	anchor := Anchor{bytes = {slo, shi}, line = line}
	body := Span{blo, bhi}
	if t.aux == 2 {
		end_block(p)
		emit_typeset_block(p, .Latex_Math, .Display, anchor, body, p.cg.depth, p.cg.qd, seg_line(p, t.a))
		begin_block(p, .Paragraph, 0, p.cg.depth, p.cg.qd, "", -1, 0)
		return p.err == .None
	}
	req := add_request(p, .Latex_Math, .Inline, anchor, body, src[body.lo:body.hi])
	if req < 0 {
		return false
	}
	fbs := trim_ws(src, blo, bhi)
	if fbs.lo >= fbs.hi {
		fbs = anchor.bytes
	}
	start := len(p.st.text)
	if !add_piece(p, src[fbs.lo:fbs.hi], cur_style(p) + {.Code}, p.link_id, p.href, p.linked, req, slo, shi, line) {
		return false
	}
	return push(p, &p.fb, Span{start, len(p.st.text)})
}
