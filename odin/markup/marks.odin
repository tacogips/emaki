package markup

// Ordered list numbering: roman values and the resolution of ambiguous one
// letter markers. proofs/Verified.lean proves the arithmetic and oracle/main.odin
// compares both procedures with vectors generated from the Lean definitions.

Numbering :: enum u8 {Decimal, Alpha_Lower, Alpha_Upper, Roman_Lower, Roman_Upper}
Enclosure :: enum u8 {Period, Paren, Parens} // `1.` `1)` `(1)`
Ordinal :: struct {
	numbering: Numbering,
	enclosure: Enclosure,
	value:     u64,
}

@(private)
roman_digit :: proc "contextless" (c: u8) -> u64 {
	switch c | 0x20 {
	case 'i':
		return 1
	case 'v':
		return 5
	case 'x':
		return 10
	case 'l':
		return 50
	case 'c':
		return 100
	case 'd':
		return 500
	case 'm':
		return 1000
	}
	return 0
}

// Value of 1..13 roman digits of one case, 0 for anything else.
roman_value :: proc "contextless" (s: string) -> u64 {
	if len(s) < 1 || len(s) > 13 {
		return 0
	}
	upper := s[0] < 'a'
	prev, sum: u64
	#reverse for c in transmute([]u8)s {
		v := roman_digit(c)
		if v == 0 || (c < 'a') != upper {
			return 0
		}
		if v < prev {
			sum -= v
		} else {
			sum += v
		}
		prev = v
	}
	return sum
}

// The alphabetic reading of a one letter roman numeral.
@(private)
letter_reading :: proc "contextless" (o: Ordinal) -> (x: Ordinal, ok: bool) {
	x = o
	#partial switch o.numbering {
	case .Roman_Lower:
		x.numbering = .Alpha_Lower
	case .Roman_Upper:
		x.numbering = .Alpha_Upper
	case:
		return o, false
	}
	switch o.value {
	case 1:
		x.value = 9
	case 5:
		x.value = 22
	case 10:
		x.value = 24
	case 50:
		x.value = 12
	case 100:
		x.value = 3
	case 500:
		x.value = 4
	case 1000:
		x.value = 13
	case:
		return o, false
	}
	return x, true
}

// Whether `next` continues a list whose last item was `prev`, with both readings resolved.
list_continues :: proc "contextless" (prev, next: Ordinal) -> (a, b: Ordinal, ok: bool) {
	if prev.enclosure != next.enclosure {
		return prev, next, false
	}
	if prev.numbering == next.numbering {
		return prev, next, true
	}
	if x, has := letter_reading(prev); has {
		if x.numbering == next.numbering && x.value + 1 == next.value {
			return x, next, true
		}
		return prev, next, false
	}
	if y, has := letter_reading(next); has {
		if prev.numbering == y.numbering && prev.value + 1 == y.value {
			return prev, y, true
		}
	}
	return prev, next, false
}
