package markup

@(private)
Marker :: struct {
	bullet:       u8, // 0 for an ordered marker
	soft:         bool, // does not interrupt open text
	ord:          Ordinal,
	task:         u8, // 0 none, 1 unchecked, 2 checked
	width:        int, // bytes of the marker itself
	content_lo:   int,
	text_col_off: int, // columns from marker start to content start
}

// A bullet, decimal, single-letter or roman list marker, optionally in
// parentheses, followed by horizontal space or EOL. A first letter among
// ivxlcdm always selects roman.
@(private)
parse_marker :: proc(src: string, lo, hi: int) -> (m: Marker, ok: bool) {
	c := src[lo]
	j := lo
	if c == '-' || c == '+' || c == '*' {
		m.bullet = c
		j = lo + 1
	} else {
		parens := c == '('
		k := lo + 1 if parens else lo
		if k >= hi {
			return {}, false
		}
		d := src[k]
		switch {
		case d >= '0' && d <= '9':
			num: u64
			for k < hi && src[k] >= '0' && src[k] <= '9' {
				v := u64(src[k] - '0')
				if num > (max(u64) - v) / 10 {
					return {}, false
				}
				num = num * 10 + v
				k += 1
			}
			m.ord.value = num
		case (d | 0x20) >= 'a' && (d | 0x20) <= 'z':
			upper := d < 'a'
			if roman_digit(d) != 0 {
				e := k
				for e < hi && e - k <= 13 && roman_digit(src[e]) != 0 && (src[e] < 'a') == upper {
					e += 1
				}
				m.ord.value = roman_value(src[k:e])
				if m.ord.value == 0 {
					return {}, false
				}
				m.ord.numbering = .Roman_Upper if upper else .Roman_Lower
				k = e
			} else {
				m.ord.numbering = .Alpha_Upper if upper else .Alpha_Lower
				m.ord.value = u64((d | 0x20) - 'a') + 1
				k += 1
			}
		case:
			return {}, false
		}
		if k >= hi {
			return {}, false
		}
		switch {
		case parens && src[k] == ')':
			m.ord.enclosure = .Parens
		case !parens && src[k] == ')':
			m.ord.enclosure = .Paren
		case !parens && src[k] == '.':
			m.ord.enclosure = .Period
		case:
			return {}, false
		}
		m.soft = parens || m.ord.numbering != .Decimal
		j = k + 1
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
	if m.bullet != 0 && k + 3 <= hi && src[k] == '[' && src[k + 2] == ']' && (k + 3 == hi || is_hws(src[k + 3])) {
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
Pending_Item :: struct {
	on: bool,
	marker: string,
	list: int,
	nth: u64,
	qd, frames, open_lo, line: int,
}

@(private)
take_item :: proc(p: ^Parser) {
	item := p.item
	if !item.on || item.frames != len(p.frames) || item.qd != p.g.qd {
		return
	}
	if !charge(p, len(item.marker)) {
		return
	}
	p.item.on = false
	p.g.kind = .List_Item
	p.g.marker, p.g.list, p.g.nth = item.marker, item.list, item.nth
	if p.g.line0 == item.line {
		p.g.open_lo = item.open_lo
	}
}
