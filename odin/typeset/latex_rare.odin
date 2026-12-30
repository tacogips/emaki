#+private
package typeset

// Fixed LaTeX vocabulary. The strings on the right are emitted as Typst.
rare_sign :: proc(name: string) -> (string, bool) {
	switch name {
	case "aa": return "circle(a)", true
	case "AA": return "circle(A)", true
	case "approxcolon": return "approx:", true
	case "approxcoloncolon": return "approx::", true
	case "Colonapprox": return "::approx", true
	case "colonapprox": return ":approx", true
	case "coloncolon": return "::", true
	case "coloncolonapprox": return "::approx", true
	case "coloncolonequals": return "::=", true
	case "coloncolonminus": return "::−", true
	case "coloncolonsim": return "::tilde.op", true
	case "Coloneq": return "::−", true
	case "coloneq": return ":−", true
	case "Coloneqq": return "::=", true
	case "colonequals": return ":=", true
	case "colonminus": return ":−", true
	case "Colonsim": return "::tilde.op", true
	case "colonsim": return ":tilde.op", true
	case "dbcolon": return "::", true
	case "Eqcolon": return "−::", true
	case "Eqqcolon": return "=::", true
	case "eqqcolon": return "=:", true
	case "equalscolon": return "=:", true
	case "equalscoloncolon": return "=::", true
	case "gggtr": return ">>>", true
	case "harr": return "<->", true
	case "hArr": return "<=>", true
	case "Harr": return "<=>", true
	case "larr": return "<-", true
	case "llless": return "<<<", true
	case "lrarr": return "<->", true
	case "lrArr": return "<=>", true
	case "Lrarr": return "<=>", true
	case "mathellipsis": return "...", true
	case "minuscoloncolon": return "−::", true
	case "simcolon": return "tilde.op:", true
	case "simcoloncolon": return "tilde.op::", true
	case "surd": return "\\√", true
	case "textasciicircum": return "\\^", true
	case "textasciitilde": return "\\~", true
	case "textbackslash": return "\\\\", true
	case "textbar": return "\\|", true
	case "textbraceleft": return "\\{", true
	case "textbraceright": return "\\}", true
	case "textdollarsign": return "\\$", true
	case "textellipsis": return "...", true
	case "textemdash": return "#\"—\"", true
	case "textendash": return "#\"–\"", true
	case "textunderscore": return "\\_", true
	}
	return "", false
}

text_sign :: proc(name: string) -> (string, bool) {
	switch name {
	case "textbar": return "|", true
	case "textdollarsign": return "$", true
	case "textunderscore": return "_", true
	case "textasciicircum": return "^", true
	case "textbackslash": return "\\", true
	case "textellipsis": return "…", true
	case "textemdash": return "—", true
	case "textendash": return "–", true
	case "textasciitilde": return "~", true
	case "textbraceleft": return "{", true
	case "textbraceright": return "}", true
	case "aa": return "å", true
	case "AA": return "Å", true
	}
	return "", false
}

text_size :: proc "contextless" (name: string) -> (string, bool) {
	switch name {
	case "tiny": return "7", true
	case "scriptsize": return "9.8", true
	case "footnotesize": return "11.2", true
	case "small": return "12.6", true
	case "normalsize": return "14", true
	case "large": return "16.8", true
	case "Large": return "20.16", true
	case "LARGE": return "24.19", true
	case "huge": return "29.04", true
	case "Huge": return "34.83", true
	}
	return "", false
}

rare_nothing :: proc "contextless" (name: string) -> bool {
	switch name {
	case "relax", "nobreak", "ignorespaces", "ignorespacesafterend":
		return true
	}
	return false
}

Length :: struct {
	digits: [9]u8, // sign, three whole digits, point and four fractional digits
	n: int,
	unit: string, // selected from the fixed unit literals
	bound: u64,   // absolute length rounded up, in points
}

space_length :: proc(s: string, from: int, mu: bool) -> (l: Length, next: int, ok: bool) {
	i := skip_blank(s, from)
	if i < len(s) && (s[i] == '-' || s[i] == '+') {
		if s[i] == '-' {
			l.digits[0] = '-'
			l.n = 1
		}
		i += 1
	}
	whole := i
	value: u64
	for i < len(s) && s[i] >= '0' && s[i] <= '9' {
		if i - whole == 3 {
			return {}, i, false
		}
		value = value * 10 + u64(s[i] - '0')
		l.digits[l.n] = s[i]
		l.n += 1
		i += 1
	}
	has_whole := i > whole
	if i < len(s) && (s[i] == '.' || s[i] == ',') {
		if !has_whole {
			l.digits[l.n] = '0'
			l.n += 1
		}
		l.digits[l.n] = '.'
		l.n += 1
		i += 1
		fraction := i
		nonzero := false
		for i < len(s) && s[i] >= '0' && s[i] <= '9' {
			if i - fraction == 4 {
				return {}, i, false
			}
			nonzero ||= s[i] != '0'
			l.digits[l.n] = s[i]
			l.n += 1
			i += 1
		}
		if i == fraction {
			return {}, i, false
		}
		value += 1 if nonzero else 0
	} else if !has_whole {
		return {}, i, false
	}
	i = skip_blank(s, i)
	if i + 2 > len(s) {
		return {}, i, false
	}
	unit := s[i:i + 2]
	if (unit == "mu") != mu {
		return {}, i, false
	}
	switch unit {
	case "mu": l.unit, l.bound = "em / 18", value * 2
	case "pt": l.unit, l.bound = "pt", value
	case "mm": l.unit, l.bound = "mm", value * 3
	case "cm": l.unit, l.bound = "cm", value * 29
	case "in": l.unit, l.bound = "in", value * 72
	case "em": l.unit, l.bound = "em", value * 35
	case: return {}, i, false
	}
	i += 2
	if i < len(s) && is_letter(s[i]) {
		return {}, i, false
	}
	after := skip_blank(s, i)
	for word in ([2]string{"plus", "minus"}) {
		if has_at(s, after, word) {
			end := after + len(word)
			if end == len(s) || !is_letter(s[end]) {
				return {}, after, false
			}
		}
	}
	return l, i, true
}

// lifetime: the caller owns l and buf. The resulting snippet borrows buf.
// Only digits, a normalized radix point and a selected unit reach Typst.
length_typst :: proc(l: ^Length, buf: ^[24]u8) -> string {
	n := copy(buf[:], "#h(")
	n += copy(buf[n:], l.digits[:l.n])
	n += copy(buf[n:], l.unit)
	buf[n] = ')'
	return string(buf[:n + 1])
}
