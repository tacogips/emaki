// Package decor is the Odin port of Emaki decorations (marks, line formats,
// edit mapping, precedence) and the color palette
// (crates/emaki-core/src/{decor,palette}.rs at commit 6937479). It imports only
// ../document. No IO, GUI, Metal or editor dependency. See design.md.
//
// Offsets are absolute zero-based UTF-8 byte offsets held in `uint`. Nothing in
// this package slices document text with a decoration offset.
//
// Ownership: Decor_Store, Palette, Resolved_Lines and Decor_Index are owners.
// Each stores the caller-provided allocator it was created with, which must
// outlive it. Owners are move-only: plain struct assignment aliases storage, use
// the *_clone procedures for deep copies. *_destroy frees everything and zeroes
// the owner, and is safe on a zeroed owner. Mutations are strong: on
// .Out_Of_Memory or .Overflow the old contents, revision and borrowed views stay
// valid and unchanged. Inputs may alias current entries (the stored key, a stored
// marker string): every copy is staged before any old storage is released.
// Borrowed views (store_mark_at, mark iterators, palette lookups) expire at the
// next successful mutation or at destruction. Reads and mutations must be
// serialized by the caller.
//
// Proofs: proofs/Decor.lean proves the mapping and precedence model over Nat.
// Native f32 behavior, UTF-8 validity, allocator safety and indexing are covered
// by the unit tests and the bounded Quint replay, not by the proofs.
package decor

import "base:runtime"
import "core:math"
import "core:strings"

#assert(size_of(uint) == 8, "decor assumes 64-bit uint (Rust usize)")

// Straight (non-premultiplied) RGBA in [r, g, b, a]. Construction does not
// clamp. [4]f32 is the same type the Metal view uses for syntax colors.
Rgba :: [4]f32

// ---------------------------------------------------------------------------
// Construction and conversion

rgba_make :: proc(r, g, b, a: f32) -> Rgba {
	return Rgba{r, g, b, a}
}

// rgba_from_u8 divides each channel by 255.
rgba_from_u8 :: proc(r, g, b, a: u8) -> Rgba {
	return Rgba{f32(r) / 255.0, f32(g) / 255.0, f32(b) / 255.0, f32(a) / 255.0}
}

// clamp01 clamps to [0, 1] like Rust f32::clamp: NaN stays NaN.
clamp01 :: proc(x: f32) -> f32 {
	if x < 0 {
		return 0
	}
	if x > 1 {
		return 1
	}
	return x
}

// rgba_with_alpha replaces alpha with a value clamped to [0, 1].
rgba_with_alpha :: proc(c: Rgba, a: f32) -> Rgba {
	return Rgba{c[0], c[1], c[2], clamp01(a)}
}

// rgba_mul_alpha scales the existing alpha and clamps the product.
rgba_mul_alpha :: proc(c: Rgba, factor: f32) -> Rgba {
	return Rgba{c[0], c[1], c[2], clamp01(c[3] * factor)}
}

@(private)
hex_digit :: proc(c: u8) -> (v: u8, ok: bool) {
	switch c {
	case '0' ..= '9':
		return c - '0', true
	case 'a' ..= 'f':
		return c - 'a' + 10, true
	case 'A' ..= 'F':
		return c - 'A' + 10, true
	}
	return 0, false
}

// hex_pair mirrors Rust u8::from_str_radix(two bytes, 16): two hex digits, or a
// leading plus followed by one hex digit. A minus or any other byte (including
// every byte of a multibyte scalar) is rejected.
@(private)
hex_pair :: proc(a, b: u8) -> (v: u8, ok: bool) {
	if a == '+' {
		return hex_digit(b)
	}
	hi, ok_hi := hex_digit(a)
	lo, ok_lo := hex_digit(b)
	if !ok_hi || !ok_lo {
		return 0, false
	}
	return hi * 16 + lo, true
}

// rgba_parse_hex trims outer Unicode whitespace, requires '#', and parses RGB
// (each nibble times 17), RRGGBB or RRGGBBAA, case-insensitively. Alpha defaults
// to 255. Any failure, including non-ASCII payloads (which Rust could panic on),
// returns ok = false.
rgba_parse_hex :: proc(input: string) -> (c: Rgba, ok: bool) {
	s := strings.trim_space(input)
	if len(s) == 0 || s[0] != '#' {
		return {}, false
	}
	hex := transmute([]u8)(s[1:])
	switch len(hex) {
	case 3:
		v: [3]u8
		for i in 0 ..< 3 {
			d, dok := hex_digit(hex[i])
			if !dok {
				return {}, false
			}
			v[i] = d * 17
		}
		return rgba_from_u8(v[0], v[1], v[2], 255), true
	case 6, 8:
		v: [4]u8 = {0, 0, 0, 255}
		for i in 0 ..< len(hex) / 2 {
			p, pok := hex_pair(hex[2 * i], hex[2 * i + 1])
			if !pok {
				return {}, false
			}
			v[i] = p
		}
		return rgba_from_u8(v[0], v[1], v[2], v[3]), true
	}
	return {}, false
}

// ---------------------------------------------------------------------------
// Color math (baseline f32 operation order and coefficients)

// srgb_decode: IEC 61966-2-1 transfer, gamma-encoded to linear light.
srgb_decode :: proc(c: f32) -> f32 {
	v := clamp01(c)
	if v <= 0.04045 {
		return v / 12.92
	}
	return math.pow((v + 0.055) / 1.055, 2.4)
}

// srgb_encode: linear light to gamma-encoded.
srgb_encode :: proc(c: f32) -> f32 {
	v := clamp01(c)
	if v <= 0.0031308 {
		return v * 12.92
	}
	// The baseline divides in f32 at run time; folding 1.0/2.4 as an exact
	// constant could differ in the last bit.
	one: f32 = 1.0
	gamma: f32 = 2.4
	return 1.055 * math.pow(v, one / gamma) - 0.055
}

// WCAG 2.1 relative luminance of the decoded RGB; alpha is ignored.
relative_luminance :: proc(c: Rgba) -> f32 {
	return 0.2126 * srgb_decode(c[0]) + 0.7152 * srgb_decode(c[1]) + 0.0722 * srgb_decode(c[2])
}

// WCAG 2.1 contrast ratio in [1, 21].
contrast_ratio :: proc(a, b: Rgba) -> f32 {
	l1 := relative_luminance(a)
	l2 := relative_luminance(b)
	hi, lo := l1, l2
	if !(l1 >= l2) {
		hi, lo = l2, l1
	}
	return (hi + 0.05) / (lo + 0.05)
}

// contrasting_ink picks `dark` unless `light` has strictly higher contrast.
contrasting_ink :: proc(background, dark, light: Rgba) -> Rgba {
	if contrast_ratio(background, dark) >= contrast_ratio(background, light) {
		return dark
	}
	return light
}

@(private)
cbrt_f32 :: proc(x: f32) -> f32 {
	if x == 0 || x != x {
		return x
	}
	a := f64(abs(x))
	r := math.pow(a, 1.0 / 3.0)
	r = r - (r * r * r - a) / (3.0 * r * r) // one Newton step in f64
	if x < 0 {
		r = -r
	}
	return f32(r)
}

// to_oklab converts sRGB to Oklab [L, a, b]. Alpha is not part of the result.
to_oklab :: proc(c: Rgba) -> [3]f32 {
	r := srgb_decode(c[0])
	g := srgb_decode(c[1])
	b := srgb_decode(c[2])
	l := cbrt_f32(0.41222147 * r + 0.53633255 * g + 0.051445995 * b)
	m := cbrt_f32(0.2119035 * r + 0.6806995 * g + 0.10739696 * b)
	s := cbrt_f32(0.08830246 * r + 0.28171885 * g + 0.6299787 * b)
	return [3]f32 {
		0.21045426 * l + 0.7936178 * m - 0.004072047 * s,
		1.9779985 * l - 2.4285922 * m + 0.4505937 * s,
		0.025904037 * l + 0.78277177 * m - 0.80867577 * s,
	}
}

// from_oklab converts Oklab and alpha to sRGB with clamped encode and alpha.
from_oklab :: proc(lab: [3]f32, alpha: f32) -> Rgba {
	l := lab[0]
	a := lab[1]
	b := lab[2]
	l_ := l + 0.39633778 * a + 0.21580376 * b
	m_ := l - 0.105561346 * a - 0.06385417 * b
	s_ := l - 0.08948418 * a - 1.2914855 * b
	l3 := l_ * l_ * l_
	m3 := m_ * m_ * m_
	s3 := s_ * s_ * s_
	r := 4.0767417 * l3 - 3.3077116 * m3 + 0.23096994 * s3
	g := -1.268438 * l3 + 2.6097574 * m3 - 0.34131938 * s3
	bl := -0.0041960863 * l3 - 0.7034186 * m3 + 1.7076147 * s3
	return Rgba{srgb_encode(r), srgb_encode(g), srgb_encode(bl), clamp01(alpha)}
}

// mix_oklab blends a toward b by t (clamped) in Oklab; alpha interpolates
// separately and is clamped on reconstruction.
mix_oklab :: proc(a, b: Rgba, t: f32) -> Rgba {
	tc := clamp01(t)
	inv := 1.0 - tc
	la := to_oklab(a)
	lb := to_oklab(b)
	return from_oklab(
		[3]f32{la[0] * inv + lb[0] * tc, la[1] * inv + lb[1] * tc, la[2] * inv + lb[2] * tc},
		a[3] * inv + b[3] * tc,
	)
}

// ---------------------------------------------------------------------------
// Token defaults

Default_Token :: struct {
	name: string,
	rgb:  [3]u8,
}

// The 23 standard and seven json-* defaults, in baseline order.
@(rodata)
DEFAULT_TOKENS := [30]Default_Token {
	{"keyword", {129, 161, 193}},
	{"string", {163, 190, 140}},
	{"number", {180, 142, 173}},
	{"comment", {97, 110, 136}},
	{"operator", {129, 161, 193}},
	{"punctuation", {136, 192, 208}},
	{"type", {143, 188, 187}},
	{"function", {136, 192, 208}},
	{"variable", {216, 222, 233}},
	{"property", {143, 188, 187}},
	{"constant", {208, 135, 112}},
	{"tag", {129, 161, 193}},
	{"attribute", {143, 188, 187}},
	{"heading", {136, 192, 208}},
	{"emphasis", {235, 203, 139}},
	{"strong", {208, 135, 112}},
	{"link", {136, 192, 208}},
	{"regexp", {235, 203, 139}},
	{"escape", {235, 203, 139}},
	{"meta", {208, 135, 112}},
	{"inserted", {163, 190, 140}},
	{"deleted", {191, 97, 106}},
	{"invalid", {191, 97, 106}},
	{"json-key", {143, 188, 187}},
	{"json-string", {163, 190, 140}},
	{"json-number", {180, 142, 173}},
	{"json-bool", {129, 161, 193}},
	{"json-null", {208, 135, 112}},
	{"json-punct", {136, 192, 208}},
	{"json-invalid", {191, 97, 106}},
}

// default_token_color is the static baseline color of a tag (no allocation, no
// palette). Unknown tags report ok = false.
default_token_color :: proc(tag: string) -> (c: Rgba, ok: bool) {
	for d in DEFAULT_TOKENS {
		if d.name == tag {
			return rgba_from_u8(d.rgb[0], d.rgb[1], d.rgb[2], 255), true
		}
	}
	return {}, false
}

// ---------------------------------------------------------------------------
// Palette

Error :: enum u8 {
	None,
	Out_Of_Memory, // state unchanged
	Overflow, // size, offset or revision arithmetic would overflow; state unchanged
	Invalid_Edit, // edit.from > edit.to; state unchanged
	Stale, // index handle does not match the store, revision, document or generation
	Invalid_Argument, // e.g. ordinal out of range
}

Token_Entry :: struct {
	key:   []u8, // owned copy of the tag name
	color: Rgba,
}

// Palette holds the editor colors and an owned, independently customizable
// token table (arbitrary keys allowed). Default and fallback are the same value.
Palette :: struct {
	tokens:       [dynamic]Token_Entry, // ascending by key bytes
	text:         Rgba,
	gutter:       Rgba,
	gutter_bg:    Rgba,
	cursor:       Rgba,
	composition:  Rgba,
	label_fill:   Rgba,
	label_text:   Rgba,
	handle:       Rgba,
	selection:    Rgba,
	background:   Rgba,
	active_line:  Rgba,
	status_bg:    Rgba,
	status_text:  Rgba,
	allocator:    runtime.Allocator,
	ready:        bool,
}

@(private)
bytes_compare :: proc(a, b: string) -> int {
	n := min(len(a), len(b))
	for i in 0 ..< n {
		if a[i] != b[i] {
			return -1 if a[i] < b[i] else 1
		}
	}
	if len(a) < len(b) {
		return -1
	}
	if len(a) > len(b) {
		return 1
	}
	return 0
}

// find_sorted binary-searches a table sorted by `key` bytes. When not found,
// idx is the insertion point.
@(private)
find_sorted :: proc(items: []$T, key: string) -> (idx: int, found: bool) {
	lo, hi := 0, len(items)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		c := bytes_compare(string(items[mid].key), key)
		if c == 0 {
			return mid, true
		}
		if c < 0 {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo, false
}

@(private)
clone_key :: proc(s: string, a: runtime.Allocator) -> (k: []u8, err: Error) {
	if len(s) == 0 {
		return nil, .None
	}
	buf, merr := make([]u8, len(s), a)
	if merr != nil {
		return nil, .Out_Of_Memory
	}
	copy(buf, transmute([]u8)s)
	return buf, .None
}

@(private)
truncate :: proc(a: ^[dynamic]$T, n: int) {
	(^runtime.Raw_Dynamic_Array)(a).len = n
}

// palette_init builds the fallback palette: baseline colors and the 30 default
// token colors. `p` must be zeroed.
palette_init :: proc(p: ^Palette, allocator := context.allocator) -> Error {
	ensure(!p.ready, "palette already initialized; call palette_destroy first")
	p^ = {}
	tokens, merr := make([dynamic]Token_Entry, 0, len(DEFAULT_TOKENS), allocator)
	if merr != nil {
		return .Out_Of_Memory
	}
	p.tokens = tokens
	p.allocator = allocator
	for d in DEFAULT_TOKENS {
		key, kerr := clone_key(d.name, allocator)
		if kerr != .None {
			palette_destroy(p)
			return kerr
		}
		idx, _ := find_sorted(p.tokens[:], d.name)
		append(&p.tokens, Token_Entry{key, rgba_from_u8(d.rgb[0], d.rgb[1], d.rgb[2], 255)})
		s := p.tokens[:]
		copy(s[idx + 1:], s[idx:len(s) - 1])
		s[idx] = Token_Entry{key, rgba_from_u8(d.rgb[0], d.rgb[1], d.rgb[2], 255)}
	}
	p.text = rgba_from_u8(216, 222, 233, 255)
	p.gutter = rgba_from_u8(122, 127, 135, 255)
	p.gutter_bg = Rgba{0.039, 0.049, 0.068, 1.0}
	p.cursor = Rgba{0.9, 0.92, 0.94, 1.0}
	p.composition = Rgba{0.53, 0.75, 0.82, 1.0}
	p.label_fill = Rgba{0.15, 0.19, 0.25, 0.95}
	p.label_text = rgba_from_u8(235, 203, 139, 255)
	p.handle = Rgba{0.53, 0.75, 0.82, 1.0}
	p.selection = Rgba{0.218, 0.4, 0.582, 0.55}
	p.background = Rgba{0.047, 0.059, 0.082, 1.0}
	p.active_line = Rgba{0.10, 0.125, 0.17, 0.65}
	p.status_bg = Rgba{0.075, 0.095, 0.135, 1.0}
	p.status_text = rgba_from_u8(216, 222, 233, 255)
	p.ready = true
	return .None
}

// palette_init_fallback and palette_init_default agree on every field.
palette_init_fallback :: proc(p: ^Palette, allocator := context.allocator) -> Error {
	return palette_init(p, allocator)
}

palette_init_default :: proc(p: ^Palette, allocator := context.allocator) -> Error {
	return palette_init(p, allocator)
}

palette_destroy :: proc(p: ^Palette) {
	for e in p.tokens {
		delete(e.key, p.allocator)
	}
	delete(p.tokens)
	p^ = {}
}

// palette_clone makes an independent deep copy. `dst` must be zeroed; on failure
// it stays zeroed.
palette_clone :: proc(dst: ^Palette, src: ^Palette, allocator := context.allocator) -> Error {
	ensure(dst != src, "cannot clone palette onto itself")
	ensure(src.ready, "palette used before palette_init")
	ensure(!dst.ready, "destination palette already initialized")
	out := src^
	out.tokens = {}
	tokens, merr := make([dynamic]Token_Entry, 0, len(src.tokens), allocator)
	if merr != nil {
		return .Out_Of_Memory
	}
	out.tokens = tokens
	out.allocator = allocator
	for e in src.tokens {
		key, kerr := clone_key(string(e.key), allocator)
		if kerr != .None {
			palette_destroy(&out)
			return kerr
		}
		append(&out.tokens, Token_Entry{key, e.color})
	}
	dst^ = out
	return .None
}

// palette_token_color is an exact-string lookup returning a copy. It never
// allocates. `tag` may be any string (highlight tags are static strings).
palette_token_color :: proc(p: ^Palette, tag: string) -> (c: Rgba, ok: bool) {
	idx, found := find_sorted(p.tokens[:], tag)
	if !found {
		return {}, false
	}
	return p.tokens[idx].color, true
}

// palette_syntax_ink returns the token color, or `base` unchanged for an
// unknown tag.
palette_syntax_ink :: proc(p: ^Palette, tag: string, base: Rgba) -> Rgba {
	if c, ok := palette_token_color(p, tag); ok {
		return c
	}
	return base
}

// palette_set_token inserts or replaces a token color. `tag` may alias a stored
// key. On failure the palette is unchanged.
palette_set_token :: proc(p: ^Palette, tag: string, color: Rgba) -> Error {
	ensure(p.ready, "palette used before palette_init")
	idx, found := find_sorted(p.tokens[:], tag)
	if found {
		p.tokens[idx].color = color // no allocation
		return .None
	}
	key, kerr := clone_key(tag, p.allocator)
	if kerr != .None {
		return kerr
	}
	if cap(p.tokens) < len(p.tokens) + 1 {
		if rerr := reserve(&p.tokens, max(2 * cap(p.tokens), 4)); rerr != nil {
			delete(key, p.allocator)
			return .Out_Of_Memory
		}
	}
	append(&p.tokens, Token_Entry{key, color}) // capacity reserved
	s := p.tokens[:]
	copy(s[idx + 1:], s[idx:len(s) - 1])
	s[idx] = Token_Entry{key, color}
	return .None
}

// palette_remove_token removes a token explicitly. Reports whether it existed.
palette_remove_token :: proc(p: ^Palette, tag: string) -> bool {
	idx, found := find_sorted(p.tokens[:], tag)
	if !found {
		return false
	}
	delete(p.tokens[idx].key, p.allocator) // `tag` may alias this key; not used again
	s := p.tokens[:]
	copy(s[idx:], s[idx + 1:])
	s[len(s) - 1] = {}
	truncate(&p.tokens, len(s) - 1)
	return true
}

palette_token_count :: proc(p: ^Palette) -> int {
	return len(p.tokens)
}

// line_token_range converts a line-relative token range to absolute offsets
// with a checked addition. ok is false on overflow.
line_token_range :: proc(line_start, from, to: uint) -> (abs_from, abs_to: uint, ok: bool) {
	if from > max(uint) - line_start || to > max(uint) - line_start {
		return 0, 0, false
	}
	return line_start + from, line_start + to, true
}
