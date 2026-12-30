#+private
package typeset

Delim :: struct {
	typst:   string,
	classed: bool, // needs class("opening") or class("closing")
	none:    bool,
	next:    int,
}

// The delimiter at s[k] after \left, \right or \middle.
delimiter :: proc(s: string, k: int) -> (d: Delim, ok: bool) {
	if k >= len(s) {
		return d, false
	}
	d.next = k + 1
	switch s[k] {
	case '(':
		d.typst = "\\("
	case ')':
		d.typst = "\\)"
	case '[':
		d.typst = "\\["
	case ']':
		d.typst = "\\]"
	case '|':
		d.typst = "|"
	case '<':
		d.typst = "chevron.l"
	case '>':
		d.typst = "chevron.r"
	case '/':
		d.typst, d.classed = "\\/", true
	case '.':
		d.none = true
	case '\\':
		j := name_end(s, k + 1)
		if j == k + 1 {
			if j >= len(s) {
				return d, false
			}
			d.next = k + 2
			switch s[j] {
			case '{':
				d.typst = "\\{"
			case '}':
				d.typst = "\\}"
			case '|':
				d.typst = "||"
			case:
				return d, false
			}
			return d, true
		}
		d.next = j
		switch s[k + 1:j] {
		case "lbrace":
			d.typst = "\\{"
		case "rbrace":
			d.typst = "\\}"
		case "lbrack":
			d.typst = "\\["
		case "rbrack":
			d.typst = "\\]"
		case "vert", "lvert", "rvert":
			d.typst = "|"
		case "Vert", "lVert", "rVert":
			d.typst = "||"
		case "langle":
			d.typst = "chevron.l"
		case "rangle":
			d.typst = "chevron.r"
		case "lfloor":
			d.typst = "\\⌊"
		case "rfloor":
			d.typst = "\\⌋"
		case "lceil":
			d.typst = "\\⌈"
		case "rceil":
			d.typst = "\\⌉"
		case "lgroup":
			d.typst = "\\⟮"
		case "rgroup":
			d.typst = "\\⟯"
		case "backslash":
			d.typst, d.classed = "backslash", true
		case "uparrow":
			d.typst, d.classed = "arrow.t", true
		case "downarrow":
			d.typst, d.classed = "arrow.b", true
		case "updownarrow":
			d.typst, d.classed = "arrow.t.b", true
		case "Uparrow":
			d.typst, d.classed = "arrow.t.double", true
		case "Downarrow":
			d.typst, d.classed = "arrow.b.double", true
		case "Updownarrow":
			d.typst, d.classed = "arrow.t.b.double", true
		case:
			return d, false
		}
	case:
		return d, false
	}
	return d, true
}
