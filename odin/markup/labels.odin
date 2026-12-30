package markup

// Reference labels `[text][label]`. Square brackets inside a label balance, as in
// jotdown. Escapes and code spans hide brackets.

@(private)
Bracket :: struct {
	lo, hi: int, // hi is -1 while open
	up:     int, // enclosing open bracket, or -1
}

// End of the escape or closed code span at j, or j. False when a code span stays open.
@(private)
skip_opaque :: proc(p: ^Parser, j: int) -> (next: int, ok: bool) {
	jb := p.jb[:p.scan_hi]
	switch jb[j] {
	case '\\':
		return min(j + 2, len(jb)), true
	case '`':
		width := run_of(string(jb), j, len(jb), '`')
		close := find_close(p, j + width, width) or_return
		return close + width, true
	}
	return j, true
}

// The bracket that closes the label starting at `from`.
@(private)
label_end :: proc(p: ^Parser, from: int) -> (end: int, ok: bool) {
	jb := p.jb[:p.scan_hi]
	for j := from; j < len(jb); {
		p.st.stats.probes += 1
		if jb[j] == ']' {
			return j, true
		}
		if jb[j] == '[' {
			return bracket_partner(p, from - 1)
		}
		next := skip_opaque(p, j) or_return
		j = max(next, j + 1)
	}
	return 0, false
}

// Partner of the opening bracket at `at`. All brackets of the span are paired once,
// at the first question. `at` never decreases within a span.
@(private)
bracket_partner :: proc(p: ^Parser, at: int) -> (hi: int, ok: bool) {
	if len(p.brackets) == 0 {
		pair_brackets(p, at)
	}
	for p.bracket_at < len(p.brackets) && p.brackets[p.bracket_at].lo < at {
		p.bracket_at += 1
	}
	if p.err != .None || p.bracket_at == len(p.brackets) {
		return 0, false
	}
	b := p.brackets[p.bracket_at]
	return b.hi, b.lo == at && b.hi >= 0
}

@(private)
pair_brackets :: proc(p: ^Parser, from: int) {
	jb := p.jb[:p.scan_hi]
	top := -1
	for j := from; j < len(jb); {
		p.st.stats.probes += 1
		next, ok := skip_opaque(p, j)
		if !ok {
			return // the tokenizer ends at the same place
		}
		switch jb[j] {
		case '[':
			if !push(p, &p.brackets, Bracket{j, -1, top}) {
				return
			}
			top = len(p.brackets) - 1
		case ']':
			if top >= 0 {
				p.brackets[top].hi = j
				top = p.brackets[top].up
			}
		}
		j = max(next, j + 1)
	}
}
