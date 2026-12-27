package markup

// Raw inline: a closed code or math span with a `{=format}` suffix. It is shown
// as plain text. It never becomes a request, a link, a target or a marked run, so
// no consumer can mistake it for active content of that format.

// End of the format suffix at the brace i, or 0. The name is not empty and has
// no whitespace and no brace.
@(private)
raw_suffix :: proc(p: ^Parser, i: int) -> int {
	if len(p.toks) == 0 {
		return 0
	}
	prev := p.toks[len(p.toks) - 1]
	jb := p.jb[:p.scan_hi]
	if (prev.kind != .Code && prev.kind != .Math) || prev.hi != i || i + 1 >= len(jb) || jb[i + 1] != '=' {
		return 0
	}
	j := i + 2
	for j < len(jb) && !is_ws(jb[j]) && jb[j] != '\f' && jb[j] != '{' && jb[j] != '}' {
		j += 1
	}
	p.st.stats.probes += j - i
	return j + 1 if j < len(jb) && jb[j] == '}' && j > i + 2 else 0
}

@(private)
emit_raw :: proc(p: ^Parser, t: Tok) -> bool {
	a, b := code_body(p, t)
	if b <= a {
		return true
	}
	return add_piece(p, string(p.jb[a:b]), cur_style(p), p.link_id, p.href, p.linked, -1, src_start(p, t.lo), src_end(p, t.hi), seg_line(p, t.lo))
}
