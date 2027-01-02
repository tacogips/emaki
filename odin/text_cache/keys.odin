package text_cache

// Exact keys of the two cache layers. A key is plain borrowed data while it is
// a probe and is cloned only on insertion. Identity is the ordered field list:
// lengths, bytes and finite IEEE bits (signed zero normalised). Digests only
// choose a bucket; they never grant access.

import "core:unicode/utf8"

Decor_Key :: struct {
	present:   bool,
	color:     [4]f32,
	thickness: f32,
}

// One style run of the expanded text. Byte lengths partition the text.
Run_Key :: struct {
	len:       uint,
	weight:    f32,
	italic:    bool,
	color:     [4]f32,
	underline: Decor_Key,
	strike:    Decor_Key,
}

// One size fragment: a byte range of the display text and its point size.
Frag_Key :: struct {
	from, to: uint,
	size:     f32,
}

// Shape_Key identifies the width independent native shaping of one segment.
// Language and scale are part of the identity even where the current editor
// supplies the defaults (empty language, unit scale).
Shape_Key :: struct {
	text:       string,
	slot:       u8,
	family:     string,
	font_key:   u64,
	provider:   u64,
	size:       f32,
	weight:     f32,
	italic:     bool,
	tracking:   f32,
	runs:       []Run_Key,
	frags:      []Frag_Key,
	language:   string,
	scale_x:    f32,
	scale_y:    f32,
}

// Layout_Key identifies the width dependent breaking of one shape. Width is
// ignored (and not hashed) when wrapping is off.
Layout_Key :: struct {
	wrap:    bool,
	width:   f32,
	sized:   bool,
	justify: bool,
	cell:    bool, // wrapping table cells use distinct break rules
}

@(private)
finite :: proc(x: f32) -> bool {
	return x == x && x >= -max(f32) && x <= max(f32)
}

@(private)
finite4 :: proc(c: [4]f32) -> bool {
	return finite(c[0]) && finite(c[1]) && finite(c[2]) && finite(c[3])
}

@(private)
f32_bits :: proc(x: f32) -> u32 {
	if x == 0 {
		return 0
	}
	return transmute(u32)x
}

@(private)
decor_valid :: proc(d: Decor_Key) -> bool {
	return !d.present || (finite4(d.color) && finite(d.thickness))
}

// valid_shape_key is the store preflight. It never allocates and never
// touches a cache.
valid_shape_key :: proc(key: Shape_Key) -> bool {
	if !utf8.valid_string(key.text) || !utf8.valid_string(key.family) || !utf8.valid_string(key.language) {
		return false
	}
	if !finite(key.size) || !(key.size > 0) || !finite(key.weight) || !finite(key.tracking) {
		return false
	}
	if !finite(key.scale_x) || !(key.scale_x > 0) || !finite(key.scale_y) || !(key.scale_y > 0) {
		return false
	}
	covered: uint
	for run in key.runs {
		if !finite(run.weight) || !finite4(run.color) || !decor_valid(run.underline) || !decor_valid(run.strike) {
			return false
		}
		sum := covered + run.len
		if sum < covered {
			return false
		}
		covered = sum
	}
	if covered != uint(len(key.text)) {
		return false
	}
	if len(key.frags) > 0 {
		cursor: uint
		for frag in key.frags {
			if frag.from != cursor || frag.to <= frag.from || frag.to > uint(len(key.text)) {
				return false
			}
			if !finite(frag.size) || !(frag.size > 0) {
				return false
			}
			if frag.to < uint(len(key.text)) && (key.text[frag.to] & 0xC0) == 0x80 {
				return false
			}
			cursor = frag.to
		}
		if cursor != uint(len(key.text)) {
			return false
		}
	}
	return true
}

valid_layout_key :: proc(key: Layout_Key) -> bool {
	if key.wrap {
		return finite(key.width) && key.width >= 0
	}
	return true
}

// ---------------------------------------------------------------------------
// Digest. FNV-1a over lengths and fields in order.

@(private)
PRIME :: u64(0x100000001b3)
@(private)
BASIS :: u64(0xcbf29ce484222325)

@(private)
mix_u64 :: proc(h: u64, v: u64) -> u64 {
	x := h
	for i in 0 ..< 8 {
		x = (x ~ ((v >> (u64(i) * 8)) & 0xff)) * PRIME
	}
	return x
}

@(private)
mix_f32 :: proc(h: u64, v: f32) -> u64 {
	return mix_u64(h, u64(f32_bits(v)))
}

@(private)
mix_str :: proc(h: u64, s: string) -> u64 {
	x := mix_u64(h, u64(len(s)))
	for i in 0 ..< len(s) {
		x = (x ~ u64(s[i])) * PRIME
	}
	return x
}

@(private)
mix_decor :: proc(h: u64, d: Decor_Key) -> u64 {
	x := mix_u64(h, u64(d.present))
	if d.present {
		for channel in d.color {
			x = mix_f32(x, channel)
		}
		x = mix_f32(x, d.thickness)
	}
	return x
}

@(private)
shape_digest :: proc(key: Shape_Key) -> u64 {
	x := mix_u64(BASIS, 1)
	x = mix_str(x, key.text)
	x = mix_u64(x, u64(key.slot))
	x = mix_str(x, key.family)
	x = mix_u64(x, key.font_key)
	x = mix_u64(x, key.provider)
	x = mix_f32(x, key.size)
	x = mix_f32(x, key.weight)
	x = mix_u64(x, u64(key.italic))
	x = mix_f32(x, key.tracking)
	x = mix_u64(x, u64(len(key.runs)))
	for run in key.runs {
		x = mix_u64(x, u64(run.len))
		x = mix_f32(x, run.weight)
		x = mix_u64(x, u64(run.italic))
		for channel in run.color {
			x = mix_f32(x, channel)
		}
		x = mix_decor(x, run.underline)
		x = mix_decor(x, run.strike)
	}
	x = mix_u64(x, u64(len(key.frags)))
	for frag in key.frags {
		x = mix_u64(x, u64(frag.from))
		x = mix_u64(x, u64(frag.to))
		x = mix_f32(x, frag.size)
	}
	x = mix_str(x, key.language)
	x = mix_f32(x, key.scale_x)
	x = mix_f32(x, key.scale_y)
	return x
}

@(private)
layout_digest :: proc(parent_id: u64, key: Layout_Key) -> u64 {
	x := mix_u64(BASIS, 2)
	x = mix_u64(x, parent_id)
	x = mix_u64(x, u64(key.wrap))
	if key.wrap {
		x = mix_f32(x, key.width)
	}
	x = mix_u64(x, u64(key.sized))
	x = mix_u64(x, u64(key.justify))
	if key.cell {x = mix_u64(x, 1)}
	return x
}

// ---------------------------------------------------------------------------
// Exact equality, field by field.

@(private)
color_equal :: proc(a, b: [4]f32) -> bool {
	for i in 0 ..< 4 {
		if f32_bits(a[i]) != f32_bits(b[i]) {
			return false
		}
	}
	return true
}

@(private)
decor_equal :: proc(a, b: Decor_Key) -> bool {
	if a.present != b.present {
		return false
	}
	if !a.present {
		return true
	}
	return color_equal(a.color, b.color) && f32_bits(a.thickness) == f32_bits(b.thickness)
}

shape_key_equal :: proc(a, b: Shape_Key) -> bool {
	if a.text != b.text || a.slot != b.slot || a.family != b.family || a.font_key != b.font_key || a.provider != b.provider {
		return false
	}
	if f32_bits(a.size) != f32_bits(b.size) || f32_bits(a.weight) != f32_bits(b.weight) || a.italic != b.italic {
		return false
	}
	if f32_bits(a.tracking) != f32_bits(b.tracking) || len(a.runs) != len(b.runs) || len(a.frags) != len(b.frags) {
		return false
	}
	for i in 0 ..< len(a.runs) {
		x, y := a.runs[i], b.runs[i]
		if x.len != y.len || f32_bits(x.weight) != f32_bits(y.weight) || x.italic != y.italic {
			return false
		}
		if !color_equal(x.color, y.color) || !decor_equal(x.underline, y.underline) || !decor_equal(x.strike, y.strike) {
			return false
		}
	}
	for i in 0 ..< len(a.frags) {
		x, y := a.frags[i], b.frags[i]
		if x.from != y.from || x.to != y.to || f32_bits(x.size) != f32_bits(y.size) {
			return false
		}
	}
	return a.language == b.language && f32_bits(a.scale_x) == f32_bits(b.scale_x) && f32_bits(a.scale_y) == f32_bits(b.scale_y)
}

layout_key_equal :: proc(a, b: Layout_Key) -> bool {
	if a.wrap != b.wrap || a.sized != b.sized || a.justify != b.justify || a.cell != b.cell {
		return false
	}
	return !a.wrap || f32_bits(a.width) == f32_bits(b.width)
}

// Bytes owned by a cloned key, charged to the cache.
@(private)
shape_key_bytes :: proc(key: Shape_Key) -> (bytes: u64, ok: bool) {
	runs, frags: u64
	runs, ok = mul_checked(u64(len(key.runs)), u64(size_of(Run_Key)))
	if !ok {
		return 0, false
	}
	frags, ok = mul_checked(u64(len(key.frags)), u64(size_of(Frag_Key)))
	if !ok {
		return 0, false
	}
	total := u64(len(key.text))
	for part in ([?]u64{u64(len(key.family)), u64(len(key.language)), runs, frags}) {
		total, ok = add_checked(total, part)
		if !ok {
			return 0, false
		}
	}
	return total, true
}
