// Package chart_interaction: the headless half of the chart view. It owns the
// stacked-bar data, legend visibility, horizontal viewport, hover/tooltip model and
// pointer reducer, and it composes the pure odin/charts geometry. It imports no
// Gekko, window, Raven or GPU package. Port of the observable behavior of
// crates/emaki-gpui/src/kit/charts at 6937479 (palette, theme, gauges, stacked bar,
// pan, tooltip); GPUI types and builder signatures are not ported.
package chart_interaction

import "core:math"
import "core:unicode/utf8"

// Normalized HSLA: every component in [0, 1], hue turns, straight alpha.
Hsla :: struct {
	h, s, l, a: f32,
}

@(private)
F32_EPSILON :: f32(1.1920929e-7)

// ---------------------------------------------------------------------------
// Whitespace trimming (Unicode White_Space, as Rust str::trim).

@(private)
is_white :: proc "contextless" (r: rune) -> bool {
	switch r {
	case 0x09 ..= 0x0d, 0x20, 0x85, 0xa0, 0x1680, 0x2000 ..= 0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000:
		return true
	}
	return false
}

@(private)
trim_white :: proc(s: string) -> string {
	lo := 0
	for lo < len(s) {
		r, w := utf8.decode_rune_in_string(s[lo:])
		if !is_white(r) {
			break
		}
		lo += w
	}
	hi := len(s)
	for hi > lo {
		r, w := utf8.decode_last_rune_in_string(s[lo:hi])
		if !is_white(r) {
			break
		}
		hi -= w
	}
	return s[lo:hi]
}

@(private)
hex_digit :: proc "contextless" (c: u8) -> (v: int, ok: bool) {
	switch c {
	case '0' ..= '9':
		return int(c - '0'), true
	case 'a' ..= 'f':
		return int(c - 'a') + 10, true
	case 'A' ..= 'F':
		return int(c - 'A') + 10, true
	}
	return 0, false
}

// hex_to_hsla parses #RRGGBB or RRGGBB (surrounding whitespace and leading hashes are
// trimmed) into an opaque HSLA color. Exactly six ASCII hex digits are required; gray
// has zero hue and saturation.
hex_to_hsla :: proc(hex: string) -> (color: Hsla, ok: bool) {
	clean := trim_white(hex)
	for len(clean) > 0 && clean[0] == '#' {
		clean = clean[1:]
	}
	if len(clean) != 6 {
		return {}, false
	}
	ch: [3]f32
	for i in 0 ..< 3 {
		hi, ok_hi := hex_digit(clean[2 * i])
		lo, ok_lo := hex_digit(clean[2 * i + 1])
		if !ok_hi || !ok_lo {
			return {}, false
		}
		ch[i] = f32(hi * 16 + lo) / 255.0
	}
	r, g, b := ch[0], ch[1], ch[2]
	mx := max(r, max(g, b))
	mn := min(r, min(g, b))
	delta := mx - mn
	l := (mx + mn) * 0.5
	s: f32 = 0
	if delta != 0 {
		s = delta / (1.0 - abs(2.0 * l - 1.0))
	}
	h: f32 = 0
	if delta == 0 {
		h = 0
	} else if abs(mx - r) < F32_EPSILON {
		h = math.mod((g - b) / delta, f32(6.0)) / 6.0
	} else if abs(mx - g) < F32_EPSILON {
		h = ((b - r) / delta + 2.0) / 6.0
	} else {
		h = ((r - g) / delta + 4.0) / 6.0
	}
	if h < 0 {
		h += 1.0
	}
	return Hsla{h, s, l, 1.0}, true
}

// ---------------------------------------------------------------------------
// Hash: wrapping u64 FNV-1a followed by the SplitMix64 finalizer.

@(private)
mix64 :: proc "contextless" (h_in: u64) -> u64 {
	h := h_in
	h = (h ~ (h >> 30)) * 0xbf58476d1ce4e5b9
	h = (h ~ (h >> 27)) * 0x94d049bb133111eb
	return h ~ (h >> 31)
}

splitmix_hash64 :: proc "contextless" (input: string) -> u64 {
	return mix64(fnv64(input))
}

// fnv64 is the 64-bit FNV-1a hash (offset 0xcbf29ce484222325, prime 0x100000001b3).
@(private)
fnv64 :: proc "contextless" (input: string) -> u64 {
	h: u64 = 0xcbf29ce484222325
	for i in 0 ..< len(input) {
		h = (h ~ u64(input[i])) * 0x100000001b3
	}
	return h
}

@(private)
lower_byte :: proc "contextless" (c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' {
		return c + 32
	}
	return c
}

// Hash of the ASCII-lowercased bytes without materializing the copy.
@(private)
hash_lower :: proc "contextless" (input: string) -> u64 {
	h: u64 = 0xcbf29ce484222325
	for i in 0 ..< len(input) {
		h = (h ~ u64(lower_byte(input[i]))) * 0x100000001b3
	}
	return mix64(h)
}

@(private)
eq_lower :: proc "contextless" (a: string, lit: string) -> bool {
	if len(a) != len(lit) {
		return false
	}
	for i in 0 ..< len(a) {
		if lower_byte(a[i]) != lit[i] {
			return false
		}
	}
	return true
}

@(private)
prefix_lower :: proc "contextless" (a: string, lit: string) -> bool {
	if len(a) < len(lit) {
		return false
	}
	return eq_lower(a[:len(lit)], lit)
}

@(private)
contains_lower :: proc "contextless" (a: string, lit: string) -> bool {
	if len(lit) == 0 {
		return true
	}
	if len(a) < len(lit) {
		return false
	}
	for i in 0 ..= len(a) - len(lit) {
		if eq_lower(a[i:i + len(lit)], lit) {
			return true
		}
	}
	return false
}

// A family name: either a lowercase literal or a slice of the caller's input that must
// be ASCII-lowercased when used.
@(private)
Family_Ref :: struct {
	text:  string,
	lower: bool, // true: text needs ASCII lowercasing
}

@(private)
infer_family :: proc(model: string) -> Family_Ref {
	t := trim_white(model)
	for i in 0 ..< len(t) {
		if t[i] == '/' {
			p := trim_white(t[:i])
			if len(p) > 0 {
				return Family_Ref{p, true}
			}
			break
		}
	}
	if prefix_lower(t, "claude") || contains_lower(t, "anthropic") {
		return {"anthropic", false}
	}
	if prefix_lower(t, "gpt") ||
	   prefix_lower(t, "codex") ||
	   prefix_lower(t, "o1") ||
	   prefix_lower(t, "o3") ||
	   prefix_lower(t, "o4") ||
	   contains_lower(t, "openai") {
		return {"openai", false}
	}
	if prefix_lower(t, "gemini") || prefix_lower(t, "gemma") || contains_lower(t, "google") {
		return {"google", false}
	}
	if prefix_lower(t, "muse") || prefix_lower(t, "llama") || contains_lower(t, "meta") {
		return {"meta", false}
	}
	if prefix_lower(t, "kiro") || prefix_lower(t, "nova") || prefix_lower(t, "titan") || contains_lower(t, "amazon") {
		return {"amazon", false}
	}
	if prefix_lower(t, "deepseek") {
		return {"deepseek", false}
	}
	if prefix_lower(t, "qwen") {
		return {"alibaba", false}
	}
	if prefix_lower(t, "mistral") || prefix_lower(t, "codestral") {
		return {"mistral", false}
	}
	if prefix_lower(t, "grok") {
		return {"xai", false}
	}
	end := len(t)
	for i in 0 ..< len(t) {
		if t[i] == '-' || t[i] == '_' || t[i] == ':' {
			end = i
			break
		}
	}
	if end == 0 {
		return {"other", false}
	}
	return Family_Ref{t[:end], true}
}

// infer_vendor_family writes the normalized family into dst when it is derived from the
// input (dst must hold at least the family length) and otherwise returns a literal.
// ok is false when dst is too short.
infer_vendor_family :: proc(model: string, dst: []u8) -> (family: string, ok: bool) {
	ref := infer_family(model)
	if !ref.lower {
		return ref.text, true
	}
	if len(ref.text) > len(dst) {
		return "", false
	}
	for i in 0 ..< len(ref.text) {
		dst[i] = lower_byte(ref.text[i])
	}
	return string(dst[:len(ref.text)]), true
}

@(private)
family_hue :: proc(ref: Family_Ref) -> f32 {
	name := ref.text
	if eq_lower(name, "anthropic") {return 0.055}
	if eq_lower(name, "amazon") {return 0.135}
	if eq_lower(name, "openai") {return 0.430}
	if eq_lower(name, "deepseek") {return 0.515}
	if eq_lower(name, "google") {return 0.595}
	if eq_lower(name, "xai") {return 0.675}
	if eq_lower(name, "meta") {return 0.765}
	if eq_lower(name, "alibaba") {return 0.895}
	if eq_lower(name, "mistral") {return 0.975}
	return f32(hash_lower(name) & 0xffff) / 65536.0
}

// vendor_family_base_hue: well-separated hue for known vendor names (exact lowercase
// match, as the archived match arms) and a deterministic hash hue otherwise.
vendor_family_base_hue :: proc(vendor: string) -> f32 {
	switch vendor {
	case "anthropic":
		return 0.055
	case "amazon":
		return 0.135
	case "openai":
		return 0.430
	case "deepseek":
		return 0.515
	case "google":
		return 0.595
	case "xai":
		return 0.675
	case "meta":
		return 0.765
	case "alibaba":
		return 0.895
	case "mistral":
		return 0.975
	}
	return f32(splitmix_hash64(vendor) & 0xffff) / 65536.0
}

@(private)
clamp_nan_through :: proc "contextless" (x, lo, hi: f32) -> f32 {
	r := x
	if r < lo {
		r = lo
	}
	if r > hi {
		r = hi
	}
	return r
}

// deterministic_family_color: key-specific color around base_hue (+-0.038 spread).
deterministic_family_color :: proc(key: string, base_hue: f32, lightness_shift: f32, is_dark: bool) -> Hsla {
	kh := splitmix_hash64(key)
	hue_delta := (f32(kh & 0xffff) / 65535.0 - 0.5) * 0.076
	h := math.mod(base_hue + hue_delta, f32(1.0))
	if h < 0 {
		h += 1.0
	}
	s := 0.58 + f32((kh >> 16) & 0xff) / 255.0 * 0.26
	base_l: f32 = 0.34
	if is_dark {
		base_l = 0.50
	}
	l := base_l + f32((kh >> 24) & 0xff) / 255.0 * 0.18 + lightness_shift
	l = clamp_nan_through(l, 0.28, 0.74)
	return Hsla{h, s, l, 1.0}
}

// deterministic_vendor_model_color: vendor-grouped color for a model identifier.
deterministic_vendor_model_color :: proc(model_key: string, lightness_shift: f32, is_dark: bool) -> Hsla {
	ref := infer_family(model_key)
	base: f32
	if ref.lower {
		base = family_hue(ref)
	} else {
		base = vendor_family_base_hue(ref.text)
	}
	return deterministic_family_color(model_key, base, lightness_shift, is_dark)
}

// deterministic_key_color: uniform full-spectrum color for an arbitrary key.
deterministic_key_color :: proc(key: string, is_dark: bool) -> Hsla {
	h64 := splitmix_hash64(key)
	h := f32(h64 & 0xffff) / 65536.0
	s := 0.60 + f32((h64 >> 16) & 0xff) / 255.0 * 0.22
	base_l: f32 = 0.38
	if is_dark {
		base_l = 0.54
	}
	l := base_l + f32((h64 >> 24) & 0xff) / 255.0 * 0.12
	l = clamp_nan_through(l, 0.30, 0.74)
	return Hsla{h, s, l, 1.0}
}

// hsla_to_rgba converts to Gekko straight RGBA in [0, 1] once at the drawing boundary.
hsla_to_rgba :: proc(c: Hsla) -> [4]f32 {
	h := c.h
	if !(h >= 0) || h - h != 0 {
		h = 0
	}
	h = math.mod(h, f32(1.0)) // keep 1.0 and above on the wheel
	h6 := h * 6.0
	s := unit(c.s)
	l := unit(c.l)
	chroma := (1.0 - abs(2.0 * l - 1.0)) * s
	x := chroma * (1.0 - abs(math.mod(h6, f32(2.0)) - 1.0))
	m := l - chroma * 0.5
	r, g, b: f32
	switch int(h6) {
	case 0:
		r, g, b = chroma, x, 0
	case 1:
		r, g, b = x, chroma, 0
	case 2:
		r, g, b = 0, chroma, x
	case 3:
		r, g, b = 0, x, chroma
	case 4:
		r, g, b = x, 0, chroma
	case:
		r, g, b = chroma, 0, x
	}
	return [4]f32{unit(r + m), unit(g + m), unit(b + m), unit(c.a)}
}

// unit clamps to [0, 1] and maps NaN to 0 so the result is always a valid Gekko color.
@(private)
unit :: proc "contextless" (x: f32) -> f32 {
	if !(x >= 0) {
		return 0
	}
	if x > 1 {
		return 1
	}
	return x
}
