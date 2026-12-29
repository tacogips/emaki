package markup

// Link reference definitions, reference labels and their resolution. A
// definition is recorded while the block scanner runs, a reference while a
// group is emitted, and freeze joins them after all input has been seen, so a
// reference may precede its definition.

import "core:slice"

@(private)
Def :: struct {
	label, url: string,
	order:      int,
}

@(private)
Ref :: struct {
	label:    string,
	link:     int, // link id of the runs in [rlo, rhi), 0 for an image
	rlo, rhi: int,
	block:    int, // image block, or -1
}

// `[label]:` with a nonempty label ending at the first closing bracket and no leading `^`.
@(private)
link_def :: proc(src: string, lo, hi: int) -> (label: string, rest: int, ok: bool) {
	if lo >= hi || src[lo] != '[' {
		return
	}
	i := lo + 1
	if i < hi && src[i] == '^' {
		return
	}
	for i < hi && src[i] != ']' {
		i += 1
	}
	if i + 1 >= hi || src[i] != ']' || src[i + 1] != ':' || i == lo + 1 {
		return
	}
	return src[lo + 1:i], i + 2, true
}

// Records the definition whose line ends at ln.hi with its address starting at
// `rest`, consuming the indented continuation lines.
@(private)
record_def :: proc(p: ^Parser, ln: Line, qd: int, label: string, rest: int) {
	src := p.src
	clear(&p.parts)
	total := 0
	first := trim_ws(src, rest, ln.hi)
	if first.hi > first.lo {
		if !push(p, &p.parts, first) {
			return
		}
		total = first.hi - first.lo
	}
	pos, no := ln.next, ln.no + 1
	for pos < len(src) {
		nl := read_line(p, pos, no)
		nqd, ncp, over := quote_scan(src, nl.lo, nl.hi, p.lim.depth)
		if over || nqd != qd {
			break
		}
		at, ind := indent_of(src, ncp, nl.hi)
		if at >= nl.hi {
			break
		}
		if len(p.frames) == 0 {
			if src[ncp] != ' ' || ind <= div_indent(p) {
				break
			}
		} else if ind < p.frames[len(p.frames) - 1].content_col {
			break
		}
		if n := bare_colons(src, at, nl.hi); n > 0 && closing_div(p, n, qd) >= 0 {
			break
		}
		part := trim_ws(src, at, nl.hi)
		if !push(p, &p.parts, part) {
			return
		}
		total += part.hi - part.lo
		pos, no = nl.next, no + 1
		p.skip_set = true
		p.skip_to = pos
		p.skip_no = no
	}
	url := ""
	if len(p.parts) == 1 {
		url = src[p.parts[0].lo:p.parts[0].hi]
	} else if len(p.parts) > 1 {
		clear(&p.tmp)
		if !charge(p, total) {
			return
		}
		for part in p.parts {
			if _, err := append(&p.tmp, src[part.lo:part.hi]); err != nil {
				fail(p, .Out_Of_Memory)
				return
			}
		}
		joined, ok := aux_copy(p, string(p.tmp[:]))
		if !ok {
			return
		}
		url = joined
	}
	push(p, &p.defs, Def{label = label, url = url, order = len(p.defs)})
}

@(private)
tmp_add :: proc(p: ^Parser, s: string) -> bool {
	start := len(p.tmp)
	if _, err := append(&p.tmp, s); err != nil {
		return fail(p, .Out_Of_Memory)
	}
	for k in start ..< len(p.tmp) {
		if p.tmp[k] == '\n' {
			p.tmp[k] = ' '
		}
	}
	return true
}

// The label of the reference closed by `cl`, owned by the document. An explicit
// label is its own bytes; a collapsed one is the plain text of the brackets.
@(private)
ref_label :: proc(p: ^Parser, cl: Tok) -> (label: string, ok: bool) {
	js := string(p.jb[:])
	clear(&p.tmp)
	if cl.aux == REF_EXPLICIT {
		if !tmp_add(p, js[cl.a:cl.b]) {
			return
		}
	} else {
		open := p.toks[cl.partner]
		pos := open.hi
		for ti := cl.partner + 1; ti < open.partner; ti += 1 {
			t := p.toks[ti]
			if t.lo < pos {
				continue // inside a destination already skipped
			}
			if !tmp_add(p, js[pos:t.lo]) {
				return
			}
			pos = t.hi
			text := js[t.lo:t.hi]
			switch t.kind {
			case .Esc:
				text = js[t.lo + 1:t.hi]
			case .Nbsp, .Hard:
				text = " "
			case .Code, .Raw:
				a, b := code_body(p, t)
				text = js[a:b]
			case .Math, .Auto:
				text = js[t.a:t.b]
			case .Open_Link, .Open_Image:
				if t.partner >= 0 {
					text = ""
				}
			case .Close, .Span, .Attr:
				text = ""
			case .Star, .Under, .Del_Open, .Del_Close, .Sign:
				if t.partner >= 0 {
					text = ""
				}
			case .Code_Rest, .Footnote, .Ellipsis, .En, .Em, .Quote, .Pipe:
			}
			if !tmp_add(p, text) {
				return
			}
		}
		if !tmp_add(p, js[pos:cl.lo]) {
			return
		}
	}
	if !charge(p, len(p.tmp)) {
		return
	}
	return aux_copy(p, string(p.tmp[:]))
}

// The last definition of `label` in source order.
@(private)
find_def :: proc(p: ^Parser, label: string) -> (url: string, ok: bool) {
	lo, hi := 0, len(p.defs)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		p.st.stats.probes += 1
		if p.defs[mid].label <= label {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo > 0 && p.defs[lo - 1].label == label {
		return p.defs[lo - 1].url, true
	}
	return "", false
}

// Gives every reference with a definition its address. Addresses are shared.
@(private)
resolve_refs :: proc(p: ^Parser) -> bool {
	if len(p.refs) == 0 {
		return true
	}
	slice.sort_by(p.defs[:], proc(a, b: Def) -> bool {
		if a.label != b.label {
			return a.label < b.label
		}
		return a.order < b.order
	})
	st := p.st
	for r in p.refs {
		url, ok := find_def(p, r.label)
		if !ok {
			url, ok = heading_url(p, r.label)
		}
		if p.err != .None {
			return false
		}
		if !ok {
			continue
		}
		for i in r.rlo ..< r.rhi {
			if p.run_link[i] == r.link {
				st.runs[i].href = url
			}
		}
		if r.block >= 0 {
			st.blocks[r.block].target = url
		}
	}
	return true
}
