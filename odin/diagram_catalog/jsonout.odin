// jsonout.odin: compact canonical JSON text of a decoded value, used for opaque extras, dash and
// fontWeight (model.rs ExtraMap values). Objects are already byte-sorted by the reader, arrays keep
// order, nulls are explicit. Integers print exactly; floats print like serde_json (ryu).
package emaki_diagram_catalog

import "core:strconv"

// Appends the compact JSON of v. Returns false on allocation failure.
write_json :: proc(buf: ^[dynamic]u8, v: ^Jvalue) -> bool {
	tmp: [64]u8
	switch v.kind {
	case .Null:
		return put(buf, "null")
	case .Bool:
		return put(buf, "true" if v.b else "false")
	case .Int:
		return put(buf, strconv.write_int(tmp[:], v.i, 10))
	case .Uint:
		return put(buf, strconv.write_uint(tmp[:], v.u, 10))
	case .Float:
		return write_f64(buf, v.f)
	case .String:
		return write_json_string(buf, v.s)
	case .Array:
		if !put(buf, "[") {return false}
		for k in 0 ..< len(v.items) {
			if k > 0 && !put(buf, ",") {return false}
			if !write_json(buf, &v.items[k]) {return false}
		}
		return put(buf, "]")
	case .Object:
		if !put(buf, "{") {return false}
		for k in 0 ..< len(v.members) {
			if k > 0 && !put(buf, ",") {return false}
			if !write_json_string(buf, v.members[k].key) {return false}
			if !put(buf, ":") {return false}
			if !write_json(buf, &v.members[k].value) {return false}
		}
		return put(buf, "}")
	}
	return false
}

@(private = "file")
put :: proc(buf: ^[dynamic]u8, s: string) -> bool {
	if len(s) == 0 {return true}
	_, err := append_string(buf, s)
	return err == nil
}

@(private = "file")
put_byte :: proc(buf: ^[dynamic]u8, b: u8) -> bool {
	_, err := append(buf, b)
	return err == nil
}

write_json_string :: proc(buf: ^[dynamic]u8, s: string) -> bool {
	HEX := "0123456789abcdef"
	if !put_byte(buf, '"') {return false}
	run_start := 0
	for i in 0 ..< len(s) {
		b := s[i]
		esc: string
		switch b {
		case '"':
			esc = "\\\""
		case '\\':
			esc = "\\\\"
		case 8:
			esc = "\\b"
		case 12:
			esc = "\\f"
		case '\n':
			esc = "\\n"
		case '\r':
			esc = "\\r"
		case '\t':
			esc = "\\t"
		}
		if esc == "" && b >= 0x20 {continue}
		if !put(buf, s[run_start:i]) {return false}
		run_start = i + 1
		if esc != "" {
			if !put(buf, esc) {return false}
		} else {
			if !put(buf, "\\u00") {return false}
			if !put_byte(buf, HEX[b >> 4]) {return false}
			if !put_byte(buf, HEX[b & 15]) {return false}
		}
	}
	if !put(buf, s[run_start:]) {return false}
	return put_byte(buf, '"')
}

// serde_json 1.0.157 (zmij) float text: shortest round-trip digits, fixed notation when the
// decimal exponent position kk is in (-5, 16], otherwise d[.ddd]e+<exp> / e-<exp>. Integral
// values keep a ".0" suffix.
write_f64 :: proc(buf: ^[dynamic]u8, f: f64) -> bool {
	tmp: [64]u8
	text := strconv.write_float(tmp[:], f, 'e', -1, 64, {})
	neg := false
	if len(text) > 0 && text[0] == '-' {
		neg = true
		text = text[1:]
	}
	epos := 0
	for epos < len(text) && text[epos] != 'e' {
		epos += 1
	}
	mant := text[:epos]
	exp10 := 0
	if epos < len(text) {
		es := text[epos + 1:]
		eneg := false
		if len(es) > 0 && (es[0] == '+' || es[0] == '-') {
			eneg = es[0] == '-'
			es = es[1:]
		}
		for ch in transmute([]u8)es {
			exp10 = exp10 * 10 + int(ch - '0')
		}
		if eneg {exp10 = -exp10}
	}
	digits: [32]u8
	nd := 0
	for ch in transmute([]u8)mant {
		if ch != '.' && nd < len(digits) {
			digits[nd] = ch
			nd += 1
		}
	}
	kk := exp10 + 1
	k := kk - nd
	if neg && !put_byte(buf, '-') {return false}
	ds := string(digits[:nd])
	zeros := "0000000000000000000000000"
	switch {
	case k >= 0 && kk <= 16:
		return put(buf, ds) && put(buf, zeros[:k]) && put(buf, ".0")
	case kk > 0 && kk <= 16:
		return put(buf, ds[:kk]) && put(buf, ".") && put(buf, ds[kk:])
	case kk > -5 && kk <= 0:
		return put(buf, "0.") && put(buf, zeros[:-kk]) && put(buf, ds)
	}
	if !put(buf, ds[:1]) {return false}
	if nd > 1 && !(put(buf, ".") && put(buf, ds[1:])) {return false}
	ebuf: [24]u8
	return put(buf, kk - 1 >= 0 ? "e+" : "e") && put(buf, strconv.write_int(ebuf[:], i64(kk - 1), 10))
}
