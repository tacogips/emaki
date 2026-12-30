package markup

// Identifiers of headings, the target of a reference without a definition. The
// text that a reference must match and the identifier are both derived from the
// plain words of the heading: smart punctuation, notes and symbols add nothing.

import "core:slice"
import "core:strconv"

@(private)
Heading :: struct {
	text:       Span, // in Parser.words
	base:       Span, // in Parser.slug
	label:      string, // the text, set when Parser.words has its final size
	id:         string, // unique, or the raw id of an attribute
	explicit:   bool,
	order:      int,
	url:        string, // built for the first reference
}

@(private)
Words :: struct {
	p:     ^Parser,
	space: bool, // the identifier ends in whitespace
}

@(private)
add_word_byte :: proc(p: ^Parser, buf: ^[dynamic]u8, c: u8) {
	if p.err == .None {
		push(p, buf, c)
	}
}

// One byte of shown text.
@(private)
word_byte :: proc(w: ^Words, c: u8) {
	p := w.p
	add_word_byte(p, &p.words, c)
	switch {
	case is_ws(c) || c == '\f':
		if !w.space {
			add_word_byte(p, &p.slug, '-')
		}
		w.space = true
	case !is_punct(c) || c == '-' || c == '_':
		add_word_byte(p, &p.slug, c)
		w.space = false
	}
}

// Ordinary text jb[lo:hi]: `:symbol:`, quotes and dash and dot runs add nothing.
// Returns the position after it, which a symbol may move past hi.
@(private)
word_text :: proc(w: ^Words, lo, hi: int) {
	s := string(w.p.jb[:hi])
	i := lo
	for i < hi {
		c := s[i]
		switch c {
		case '\n':
			add_word_byte(w.p, &w.p.words, ' ')
			add_word_byte(w.p, &w.p.slug, '-')
			i += 1
			continue
		case ':':
			j := i + 1
			for j < hi && (is_wordish(s[j]) && s[j] < 0x80 || s[j] == '-' || s[j] == '+' || s[j] == '_') {
				j += 1
			}
			w.p.st.stats.probes += j - i
			if j < hi && s[j] == ':' {
				i = j + 1
				continue
			}
		case '\'', '"':
			i += 2 if i + 1 < hi && s[i + 1] == '}' else 1
			continue
		case '{':
			if i + 1 < hi && (s[i + 1] == '\'' || s[i + 1] == '"') {
				i += 2
				continue
			}
			if i + 1 < hi && s[i + 1] == '-' { // an opening token, not a dash
				word_byte(w, c)
				word_byte(w, '-')
				i += 2
				continue
			}
		case '-', '.':
			n := plain_run_width(s, i, hi, c) if c == '-' else run_of(s, i, hi, c)
			drop := n / 3 * 3 if c == '.' else n if n >= 2 else 0
			for _ in drop ..< n {
				word_byte(w, c)
			}
			i += n
			continue
		}
		word_byte(w, c)
		i += 1
	}
}

@(private)
word_verbatim :: proc(w: ^Words, lo, hi: int) {
	for k in lo ..< hi {
		word_byte(w, w.p.jb[k])
	}
}

// Records the heading whose tokens were just made.
@(private)
record_heading :: proc(p: ^Parser, g: Group) -> bool {
	h := Heading{order = len(p.heads), id = g.id, explicit = g.has_id}
	h.text.lo, h.base.lo = len(p.words), len(p.slug)
	w := Words{p = p, space = true}
	p.st.stats.scan_steps += len(p.jb)
	pos := 0
	for t in p.toks {
		if t.lo < pos {
			continue // inside a destination
		}
		#partial switch t.kind {
		case .Star, .Under, .Sign, .Open_Link, .Open_Image, .Quote:
			if t.partner < 0 || t.kind == .Quote {
				continue // literal, part of the text around it
			}
		}
		word_text(&w, pos, t.lo)
		pos = t.hi
		#partial switch t.kind {
		case .Esc:
			word_byte(&w, p.jb[t.lo + 1])
		case .Code, .Math, .Raw:
			word_verbatim(&w, code_body(p, t))
		case .Auto:
			word_verbatim(&w, t.a, t.b)
		case .Code_Rest:
			a := t.lo + run_of(string(p.jb[:]), t.lo, t.hi, '$')
			word_verbatim(&w, a + run_of(string(p.jb[:]), a, t.hi, '`'), t.hi)
		}
	}
	word_text(&w, pos, len(p.jb))
	for len(p.slug) > h.base.lo && p.slug[len(p.slug) - 1] == '-' {
		pop(&p.slug)
	}
	h.text.hi, h.base.hi = len(p.words), len(p.slug)
	return p.err == .None && push(p, &p.heads, h)
}

// Gives every heading its identifier in source order, then sorts by text. A
// repeated one gets the least free number. The number to try next is kept per
// name, so a taken number is skipped at most once.
@(private)
name_headings :: proc(p: ^Parser) -> bool {
	total := 0
	for h in p.heads {
		total += h.base.hi - h.base.lo + 24
	}
	// Reserved once: the map keys below point into this buffer.
	if reserve(&p.ids, total) != nil {
		return fail(p, .Out_Of_Memory)
	}
	used, merr := make(map[string]int, len(p.heads), p.a)
	if merr != nil {
		return fail(p, .Out_Of_Memory)
	}
	defer delete(used)
	unnamed := 1
	for &h in p.heads {
		base := string(p.slug[h.base.lo:h.base.hi])
		lo := len(p.ids)
		append(&p.ids, base)
		id := string(p.ids[lo:])
		taken := &used[id]
		if taken != nil || id == "" {
			next := &unnamed
			if id == "" {
				append(&p.ids, "s")
			} else {
				next = taken
			}
			append(&p.ids, "-")
			stem := len(p.ids)
			for {
				resize(&p.ids, stem)
				buf: [24]u8
				append(&p.ids, strconv.write_int(buf[:], i64(next^), 10))
				next^ += 1
				p.st.stats.probes += 1
				id = string(p.ids[lo:])
				if id not_in used {
					break
				}
			}
		}
		if map_insert(&used, id, 1) == nil {
			return fail(p, .Out_Of_Memory)
		}
		if !h.explicit {
			h.id = id
		}
	}
	for &h in p.heads {
		h.label = string(p.words[h.text.lo:h.text.hi]) // lifetime: Parser.words, not appended to after the last block
	}
	slice.sort_by(p.heads[:], proc(a, b: Heading) -> bool {
		return a.label < b.label if a.label != b.label else a.order < b.order
	})
	p.named = true
	return true
}

// `#id` of the last heading whose text is `label`.
@(private)
heading_url :: proc(p: ^Parser, label: string) -> (url: string, ok: bool) {
	if len(p.heads) == 0 || (!p.named && !name_headings(p)) {
		return
	}
	lo, hi := 0, len(p.heads)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		p.st.stats.probes += 1
		if p.heads[mid].label <= label {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo == 0 {
		return
	}
	h := &p.heads[lo - 1]
	if h.label != label {
		return
	}
	if h.url == "" {
		clear(&p.tmp)
		push(p, &p.tmp, '#')
		for i := 0; i < len(h.id) && p.err == .None; i += 1 {
			if h.explicit && h.id[i] == '\\' && i + 1 < len(h.id) && is_punct(h.id[i + 1]) {
				i += 1
			}
			push(p, &p.tmp, h.id[i])
		}
		if p.err != .None || !charge(p, len(p.tmp)) {
			return
		}
		h.url = aux_copy(p, string(p.tmp[:])) or_return
	}
	return h.url, true
}
