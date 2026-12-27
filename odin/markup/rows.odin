package markup

// Table rows. As in jotdown the pipes outside code spans and escapes split a row
// before any other inline syntax is read, so no construct crosses a cell border.

// End of the cell that starts at `from`: the next splitting pipe. False when a
// code span stays open, which leaves the row without cells.
@(private)
cell_end :: proc(p: ^Parser, from: int) -> (end: int, ok: bool) {
	s := string(p.jb[:])
	i := from
	open := 0
	defer p.st.stats.probes += i - from
	for i < len(s) {
		switch {
		case s[i] == '`':
			n := run_of(s, i, len(s), '`')
			if open == 0 {
				open = n
			} else if open == n {
				open = 0
			}
			i += n
		case open > 0:
			i += 1
		case s[i] == '\\' && i + 1 < len(s) && (is_punct(s[i + 1]) || is_ws(s[i + 1])):
			i += 2
		case s[i] == '|':
			return i, true
		case:
			i += 1
		}
	}
	return len(s), false
}

@(private)
tokenize :: proc(p: ^Parser, row: bool) -> bool {
	clear(&p.toks)
	clear(&p.stk)
	p.quotes = {-1, -1}
	m := len(p.jb)
	if !row {
		p.scan_hi = m
		return tokenize_span(p, 0)
	}
	// The row starts and ends with a pipe. A code span left open hides the last one.
	for i := 0; i < m; {
		end, ok := cell_end(p, i)
		if !ok {
			clear(&p.toks)
			p.quotes = {-1, -1}
			p.scan_hi = m
			return tokenize_span(p, 0)
		}
		p.scan_hi = end
		clear(&p.stk)
		if !tokenize_span(p, i) || !push(p, &p.toks, Tok{kind = .Pipe, lo = end, hi = end + 1, partner = -1}) {
			return false
		}
		i = end + 1
	}
	return true
}

// Whether src[lo:hi], a line between pipes, holds only delimiter cells.
@(private)
delimiter_line :: proc "contextless" (src: string, lo, hi: int) -> bool {
	if hi - lo < 3 || src[lo] != '|' || src[hi - 1] != '|' {
		return false
	}
	for i := lo + 1; i < hi; {
		j := i
		for j < hi && src[j] != '|' {
			j += 1
		}
		cell := trim_ws(src, i, j)
		if !delimiter_cell(src[cell.lo:cell.hi]) {
			return false
		}
		i = j + 1
	}
	return true
}
