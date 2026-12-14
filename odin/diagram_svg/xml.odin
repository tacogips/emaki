// xml.odin: the checked output buffer, XML 1.0 escaping and the Rust f64 Display formatter.
//
// Every append is length checked. A failed append latches `status` and later appends become
// no-ops, so the export returns one explicit error and no partial bytes.
package emaki_diagram_svg

import "core:mem"
import "core:unicode/utf8"

Writer :: struct {
	alloc:  mem.Allocator,
	buf:    []byte,
	n:      int,
	status: Status,
}

writer_destroy :: proc(w: ^Writer) {
	if len(w.buf) > 0 {mem.free_bytes(w.buf, w.alloc)}
	w.buf = nil
	w.n = 0
}

// Ensures room for `extra` more bytes. Sizes are checked before any arithmetic is used.
w_reserve :: proc(w: ^Writer, extra: int) -> bool {
	if w.status != .Ok {return false}
	if extra < 0 || extra > max(int) - w.n {
		w.status = .Capacity
		return false
	}
	need := w.n + extra
	if need <= len(w.buf) {return true}
	new_cap := 256
	if len(w.buf) > max(int) / 2 {
		new_cap = need
	} else if len(w.buf) * 2 > new_cap {
		new_cap = len(w.buf) * 2
	}
	if new_cap < need {new_cap = need}
	nb, err := mem.alloc_bytes_non_zeroed(new_cap, 1, w.alloc)
	if err != nil {
		w.status = .Out_Of_Memory
		return false
	}
	if w.n > 0 {copy(nb[:w.n], w.buf[:w.n])}
	if len(w.buf) > 0 {mem.free_bytes(w.buf, w.alloc)}
	w.buf = nb
	return true
}

put :: proc(w: ^Writer, s: string) {
	if !w_reserve(w, len(s)) {return}
	copy(w.buf[w.n:], s)
	w.n += len(s)
}

put_byte :: proc(w: ^Writer, b: byte) {
	if !w_reserve(w, 1) {return}
	w.buf[w.n] = b
	w.n += 1
}

// Internal decimal index (clip ids). Never user text.
put_uint :: proc(w: ^Writer, v: int) {
	tmp: [24]byte
	i := len(tmp)
	x := v
	if x <= 0 {
		put_byte(w, '0')
		return
	}
	for x > 0 {
		i -= 1
		tmp[i] = byte('0' + x % 10)
		x /= 10
	}
	put(w, string(tmp[i:]))
}

@(private = "file")
fail :: proc(w: ^Writer, st: Status) {
	if w.status == .Ok {w.status = st}
}

// Rust `{}` for f64: shortest round-trip digits, positional notation (no exponent), no ".0"
// for integral values, "-0" for negative zero. Non-finite values are rejected with `bad`.
// The longest output is a subnormal, about 326 bytes.
put_num :: proc(w: ^Writer, v: f64, bad: Status) {
	if w.status != .Ok {return}
	if v - v != 0 {
		fail(w, bad)
		return
	}
	tmp: [NUM_MAX]byte
	n, ok := format_f64(tmp[:], v)
	if !ok {
		fail(w, .Geometry)
		return
	}
	put(w, string(tmp[:n]))
}

NUM_MAX :: 330 // "-0." + 323 zeros + digits fits; the longest f64 text is 326 bytes.

// Rust `{}` for a finite f64 into `buf`. Integral values below 2^53 are their own shortest digits;
// everything else goes through the exact shortest-digit search in number.odin.
format_f64 :: proc "contextless" (buf: []byte, v: f64) -> (n: int, ok: bool) {
	bits := transmute(u64)v
	neg := bits >> 63 != 0
	mag := bits & (u64(1) << 63 - 1)
	if len(buf) < NUM_MAX {return 0, false}
	if neg {
		buf[n] = '-'
		n += 1
	}
	if mag == 0 {
		buf[n] = '0'
		return n + 1, true
	}
	digits: [32]u8
	nd, dp: int
	absv := transmute(f64)mag
	if absv < 9007199254740992.0 && f64(u64(absv)) == absv {
		x := u64(absv)
		tmp: [20]u8
		k := len(tmp)
		for x > 0 {
			k -= 1
			tmp[k] = u8(x % 10)
			x /= 10
		}
		nd = len(tmp) - k
		dp = nd
		copy(digits[:nd], tmp[k:])
	} else {
		nd, dp, ok = shortest_digits(mag, &digits)
		if !ok {return 0, false}
	}
	// Lay out: 0.000ddd, ddd000, or dd.dd, always positional.
	switch {
	case dp <= 0:
		buf[n] = '0'
		buf[n + 1] = '.'
		n += 2
		for _ in 0 ..< -dp {
			buf[n] = '0'
			n += 1
		}
		for i in 0 ..< nd {
			buf[n] = '0' + digits[i]
			n += 1
		}
	case dp >= nd:
		for i in 0 ..< nd {
			buf[n] = '0' + digits[i]
			n += 1
		}
		for _ in 0 ..< dp - nd {
			buf[n] = '0'
			n += 1
		}
	case:
		for i in 0 ..< dp {
			buf[n] = '0' + digits[i]
			n += 1
		}
		buf[n] = '.'
		n += 1
		for i in dp ..< nd {
			buf[n] = '0' + digits[i]
			n += 1
		}
	}
	return n, true
}

// XML 1.0 Char production.
xml_char_ok :: proc "contextless" (r: rune) -> bool {
	switch {
	case r == 0x9 || r == 0xA || r == 0xD:
		return true
	case r >= 0x20 && r <= 0xD7FF:
		return true
	case r >= 0xE000 && r <= 0xFFFD:
		return true
	case r >= 0x10000 && r <= 0x10FFFF:
		return true
	}
	return false
}

// Scans `s` once. Malformed UTF-8 or a forbidden character latches Invalid_XML. The five
// markup characters become predefined entities; everything else is copied unchanged.
put_escaped :: proc(w: ^Writer, s: string) {
	if w.status != .Ok {return}
	run := 0
	i := 0
	for i < len(s) {
		c := s[i]
		if c < 0x80 {
			ent: string
			switch c {
			case '&':
				ent = "&amp;"
			case '<':
				ent = "&lt;"
			case '>':
				ent = "&gt;"
			case '"':
				ent = "&quot;"
			case '\'':
				ent = "&apos;"
			}
			if c < 0x20 && c != 0x9 && c != 0xA && c != 0xD {
				fail(w, .Invalid_XML)
				return
			}
			if len(ent) > 0 {
				put(w, s[run:i])
				put(w, ent)
				i += 1
				run = i
			} else {
				i += 1
			}
			continue
		}
		r, width := utf8.decode_rune_in_string(s[i:])
		if r == utf8.RUNE_ERROR && width <= 1 {
			fail(w, .Invalid_XML)
			return
		}
		if !xml_char_ok(r) {
			fail(w, .Invalid_XML)
			return
		}
		i += width
	}
	put(w, s[run:])
}
