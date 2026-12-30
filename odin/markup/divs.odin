package markup

// Classless divs (`:::`). Their fences show nothing and their content is parsed
// as blocks. A bare colon run closes the outermost open div of its quote depth
// that is not longer than the run, so open lengths strictly decrease inwards.

@(private)
Div :: struct {
	cnt:    int,
	qd:     int,
	frames: int, // list frames open outside the div
	marker: int, // marker column of the enclosing item, or -1
	indent: int,
}

// Length of a line that consists of three or more colons, else 0.
@(private)
bare_colons :: proc(src: string, lo, hi: int) -> int {
	n := run_of(src, lo, hi, ':')
	return n if n >= 3 && all_hws(src, lo + n, hi) else 0
}

// Ends the divs whose quote or list item ended.
@(private)
settle_divs :: proc(p: ^Parser, qd, ind: int) {
	for len(p.divs) > 0 {
		d := p.divs[len(p.divs) - 1]
		if d.qd <= qd && d.frames <= len(p.frames) && (d.qd < qd || ind > d.marker) {
			break
		}
		pop(&p.divs)
		forget_id(p)
	}
}

// The outermost open div that a bare run of `cnt` colons closes, or -1.
@(private)
closing_div :: proc(p: ^Parser, cnt, qd: int) -> int {
	for d, i in p.divs {
		if d.qd == qd && d.cnt <= cnt {
			return i
		}
	}
	return -1
}

@(private)
div_indent :: proc(p: ^Parser) -> int {
	return p.divs[len(p.divs) - 1].indent if len(p.divs) > 0 else 0
}

// Handles a bare colon line. False means that it continues open text.
@(private)
div_fence :: proc(p: ^Parser, cnt, ind, qd: int) -> bool {
	settle_divs(p, qd, ind)
	if i := closing_div(p, cnt, qd); i >= 0 {
		flush_group(p)
		if p.divs[i].frames < len(p.frames) {
			resize(&p.frames, p.divs[i].frames)
		}
		resize(&p.divs, i)
		p.attrs = {}
		return true
	}
	if text_open(p, ind) {
		return false
	}
	flush_group(p)
	marker := -1
	#reverse for f in p.frames {
		if f.marker_col < ind {
			marker = f.marker_col
			break
		}
	}
	pop_frames(p, ind)
	if container_depth(p, qd) + 1 > p.lim.depth {
		fail(p, .Depth_Limit)
		return true
	}
	p.attrs.on = false
	push(p, &p.divs, Div{cnt, qd, len(p.frames), marker, ind})
	return true
}

@(private)
container_depth :: proc(p: ^Parser, qd: int) -> int {
	return len(p.frames) + qd + len(p.divs) + p.item_quotes
}
