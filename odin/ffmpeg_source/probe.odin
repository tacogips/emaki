#+build darwin
package ffmpeg_source

// Pure parsing of bounded ffprobe JSON. Field text borrows from the input.
// The parser validates the whole document and allocates nothing.

import mp "../media_playback"

@(private)
MAX_DEPTH :: 16

@(private)
Field :: struct {
	present: bool,
	scalar:  bool, // an unescaped string or a number
	text:    string,
}

@(private)
Probe_Fields :: struct {
	has_streams, has_format, has_video:               bool,
	width, height, rate, stream_duration, format_duration, rotation: Field,
}

@(private = "file")
Role :: enum {
	Root,
	Stream,
	Format,
	Side_Data,
	Skip,
}

@(private = "file")
Parser :: struct {
	data: []u8,
	at:   int,
	rotation: bool,
}

@(private = "file")
skip_space :: proc(p: ^Parser) {
	for p.at < len(p.data) {
		switch p.data[p.at] {
		case ' ', '\t', '\r', '\n':
			p.at += 1
		case:
			return
		}
	}
}

// take consumes c after optional whitespace.
@(private = "file")
take :: proc(p: ^Parser, c: u8) -> bool {
	skip_space(p)
	if p.at < len(p.data) && p.data[p.at] == c {
		p.at += 1
		return true
	}
	return false
}

@(private = "file")
is_digit :: proc(c: u8) -> bool {
	return c >= '0' && c <= '9'
}

@(private = "file")
is_hex :: proc(c: u8) -> bool {
	return is_digit(c) || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')
}

@(private = "file")
parse_string :: proc(p: ^Parser) -> (raw: string, escaped: bool, ok: bool) {
	if !take(p, '"') {
		return
	}
	start := p.at
	for p.at < len(p.data) {
		c := p.data[p.at]
		if c == '"' {
			raw = string(p.data[start:p.at])
			p.at += 1
			return raw, escaped, true
		}
		if c < 0x20 {
			return
		}
		if c == '\\' {
			escaped = true
			p.at += 1
			if p.at >= len(p.data) {
				return
			}
			switch p.data[p.at] {
			case '"', '\\', '/', 'b', 'f', 'n', 'r', 't':
			case 'u':
				if p.at + 4 >= len(p.data) {
					return
				}
				for i in 1 ..= 4 {
					if !is_hex(p.data[p.at + i]) {
						return
					}
				}
				p.at += 4
			case:
				return
			}
		}
		p.at += 1
	}
	return
}

@(private = "file")
digits :: proc(p: ^Parser) -> int {
	n := 0
	for p.at < len(p.data) && is_digit(p.data[p.at]) {
		p.at += 1
		n += 1
	}
	return n
}

@(private = "file")
parse_number :: proc(p: ^Parser) -> (text: string, ok: bool) {
	start := p.at
	if p.at < len(p.data) && p.data[p.at] == '-' {
		p.at += 1
	}
	first := p.at
	n := digits(p)
	if n == 0 || (n > 1 && p.data[first] == '0') {
		return
	}
	if p.at < len(p.data) && p.data[p.at] == '.' {
		p.at += 1
		if digits(p) == 0 {
			return
		}
	}
	if p.at < len(p.data) && (p.data[p.at] == 'e' || p.data[p.at] == 'E') {
		p.at += 1
		if p.at < len(p.data) && (p.data[p.at] == '+' || p.data[p.at] == '-') {
			p.at += 1
		}
		if digits(p) == 0 {
			return
		}
	}
	return string(p.data[start:p.at]), true
}

@(private = "file")
literal :: proc(p: ^Parser, word: string) -> bool {
	if len(p.data) - p.at < len(word) || string(p.data[p.at:p.at + len(word)]) != word {
		return false
	}
	p.at += len(word)
	return true
}

// depth counts the containers already open around the value.
@(private = "file")
skip_value :: proc(p: ^Parser, depth: int, f: ^Probe_Fields) -> bool {
	skip_space(p)
	if p.at >= len(p.data) {
		return false
	}
	switch p.data[p.at] {
	case '{':
		return parse_object(p, depth, .Skip, f)
	case '[':
		if depth >= MAX_DEPTH {
			return false
		}
		p.at += 1
		if take(p, ']') {
			return true
		}
		for {
			if !skip_value(p, depth + 1, f) {
				return false
			}
			if take(p, ']') {
				return true
			}
			if !take(p, ',') {
				return false
			}
		}
	case '"':
		_, _, ok := parse_string(p)
		return ok
	case 't':
		return literal(p, "true")
	case 'f':
		return literal(p, "false")
	case 'n':
		return literal(p, "null")
	}
	_, ok := parse_number(p)
	return ok
}

// capture reads one selected field and rejects a second occurrence.
@(private = "file")
capture :: proc(p: ^Parser, depth: int, f: ^Probe_Fields, out: ^Field) -> bool {
	if out.present {
		return false
	}
	out.present = true
	skip_space(p)
	if p.at >= len(p.data) {
		return false
	}
	c := p.data[p.at]
	if c == '"' {
		raw, escaped, ok := parse_string(p)
		out.scalar = !escaped
		out.text = raw
		return ok
	}
	if c == '-' || is_digit(c) {
		text, ok := parse_number(p)
		out.scalar = true
		out.text = text
		return ok
	}
	return skip_value(p, depth, f)
}

// Only the first element of streams is the selected video stream.
@(private = "file")
parse_streams :: proc(p: ^Parser, depth: int, f: ^Probe_Fields) -> bool {
	if f.has_streams || depth >= MAX_DEPTH || !take(p, '[') {
		return false
	}
	f.has_streams = true
	if take(p, ']') {
		return true
	}
	index := 0
	for {
		if index == 0 {
			if !parse_object(p, depth + 1, .Stream, f) {
				return false
			}
			f.has_video = true
		} else if !skip_value(p, depth + 1, f) {
			return false
		}
		index += 1
		if take(p, ']') {
			return true
		}
		if !take(p, ',') {
			return false
		}
	}
}

@(private = "file")
parse_side_data :: proc(p: ^Parser, depth: int, f: ^Probe_Fields) -> bool {
	if depth >= MAX_DEPTH || !take(p, '[') {return false}
	if take(p, ']') {return true}
	for {
		skip_space(p)
		if !f.rotation.present && p.at < len(p.data) && p.data[p.at] == '{' {
			if !parse_object(p, depth + 1, .Side_Data, f) {return false}
		} else if !skip_value(p, depth + 1, f) {
			return false
		}
		if take(p, ']') {return true}
		if !take(p, ',') {return false}
	}
}

@(private = "file")
parse_object :: proc(p: ^Parser, depth: int, role: Role, f: ^Probe_Fields) -> bool {
	if depth >= MAX_DEPTH || !take(p, '{') {
		return false
	}
	inner := depth + 1
	if take(p, '}') {
		return true
	}
	for {
		key, escaped, ok := parse_string(p)
		// An escaped key could alias a selected field, so selected objects reject it.
		if !ok || (escaped && role != .Skip) || !take(p, ':') {
			return false
		}
		good: bool
		switch {
		case role == .Root && key == "streams":
			good = parse_streams(p, inner, f)
		case role == .Root && key == "format":
			good = !f.has_format && parse_object(p, inner, .Format, f)
			f.has_format = true
		case role == .Stream && key == "width":
			good = capture(p, inner, f, &f.width)
		case role == .Stream && key == "height":
			good = capture(p, inner, f, &f.height)
		case role == .Stream && key == "avg_frame_rate":
			good = capture(p, inner, f, &f.rate)
		case role == .Stream && key == "duration":
			good = capture(p, inner, f, &f.stream_duration)
		case role == .Stream && p.rotation && key == "side_data_list":
			skip_space(p)
			if p.at < len(p.data) && p.data[p.at] == '[' {
				good = parse_side_data(p, inner, f)
			} else {
				good = skip_value(p, inner, f)
			}
		case role == .Side_Data && key == "rotation" && !f.rotation.present:
			good = capture(p, inner, f, &f.rotation)
		case role == .Format && key == "duration":
			good = capture(p, inner, f, &f.format_duration)
		case:
			good = skip_value(p, inner, f)
		}
		if !good {
			return false
		}
		if take(p, '}') {
			return true
		}
		if !take(p, ',') {
			return false
		}
	}
}

// parse_probe accepts exactly one JSON object followed by optional whitespace.
@(private)
parse_probe :: proc(data: []u8, rotation := false) -> (f: Probe_Fields, ok: bool) {
	p := Parser {
		data = data,
		rotation = rotation,
	}
	if !parse_object(&p, 0, .Root, &f) {
		return {}, false
	}
	skip_space(&p)
	if p.at != len(p.data) {
		return {}, false
	}
	return f, true
}

@(private)
parse_u64 :: proc(s: string) -> (u64, bool) {
	if len(s) == 0 {
		return 0, false
	}
	v := u64(0)
	for i in 0 ..< len(s) {
		if !is_digit(s[i]) {
			return 0, false
		}
		d := u64(s[i] - '0')
		if v > (max(u64) - d) / 10 {
			return 0, false
		}
		v = v * 10 + d
	}
	return v, true
}

// Unsigned decimal seconds to milliseconds, truncated after three digits.
@(private)
parse_duration_ms :: proc(s: string) -> (u64, bool) {
	dot := len(s)
	for i in 0 ..< len(s) {
		if s[i] == '.' {
			dot = i
			break
		}
	}
	seconds, ok := parse_u64(s[:dot])
	if !ok || seconds > max(u64) / 1000 {
		return 0, false
	}
	fraction := u64(0)
	scale := u64(100)
	for i in dot + 1 ..< len(s) {
		if !is_digit(s[i]) {
			return 0, false
		}
		fraction += u64(s[i] - '0') * scale
		scale /= 10
	}
	whole := seconds * 1000
	if whole > max(u64) - fraction {
		return 0, false
	}
	return whole + fraction, true
}

// infer_rate is the production counterpart of proofs/Verified.lean.
@(private)
infer_rate :: proc(a, b: u64) -> u32 {
	if a == 0 || b == 0 {
		return DEFAULT_RATE
	}
	half := b / 2
	sum := a + half if a <= max(u64) - half else max(u64)
	return u32(clamp(sum / b, 1, 30))
}

@(private)
rate_of :: proc(s: string) -> u32 {
	for i in 0 ..< len(s) {
		if s[i] == '/' {
			a, a_ok := parse_u64(s[:i])
			b, b_ok := parse_u64(s[i + 1:])
			if !a_ok || !b_ok {
				return DEFAULT_RATE
			}
			return infer_rate(a, b)
		}
	}
	return DEFAULT_RATE
}

@(private = "file")
dimension :: proc(f: Field) -> (u32, bool) {
	if !f.scalar {
		return 0, false
	}
	v, ok := parse_u64(f.text)
	if !ok || v == 0 || v > u64(max(u32)) {
		return 0, false
	}
	return u32(v), true
}

// resolve_info applies duration precedence, average rate rules and the output
// selection to a complete probe document.
@(private)
resolve_info :: proc(data: []u8, out: mp.Output, input := Input.Matroska) -> (mp.Info, mp.Error) {
	if e := mp.output_valid(out); e != .None {
		return {}, e
	}
	f, ok := parse_probe(data, input == .Common)
	if !ok || !f.has_video {
		return {}, .Probe
	}
	w, w_ok := dimension(f.width)
	h, h_ok := dimension(f.height)
	if !w_ok || !h_ok {
		return {}, .Metadata
	}
	if f.rotation.scalar {
		switch f.rotation.text {
		case "90", "-90", "270", "-270":
			w, h = h, w
		}
	}
	if _, _, e := mp.layout(w, h); e != .None {
		return {}, e
	}
	duration := u64(0)
	found := false
	if f.stream_duration.scalar {
		duration, found = parse_duration_ms(f.stream_duration.text)
	}
	if !found && f.format_duration.scalar {
		duration, found = parse_duration_ms(f.format_duration.text)
	}
	if !found {
		return {}, .Probe
	}
	info := mp.Info {
		w           = w,
		h           = h,
		rate        = DEFAULT_RATE,
		duration_ms = duration,
	}
	if out.w.present {
		info.w = out.w.value
		info.h = out.h.value
	}
	if out.rate.present {
		info.rate = out.rate.value
	} else if f.rate.scalar {
		info.rate = rate_of(f.rate.text)
	}
	if e := mp.info_check(info, out); e != .None {
		return {}, e
	}
	return info, .None
}
