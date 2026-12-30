#+build darwin
package emaki_sprite_cache

import "core:math"

// Exact keys. Numbers compare by value (signed zero equals zero) and are never rounded; the
// text compares by length and every byte, without normalization.

key_valid :: proc(k: Key) -> bool {
	if math.is_nan(k.size) || math.is_inf(k.size) || !(k.size > 0) {
		return false
	}
	for v in k.rgba {
		if math.is_nan(v) || math.is_inf(v) {
			return false
		}
	}
	for v in k.scale {
		if math.is_nan(v) || math.is_inf(v) || !(v > 0) {
			return false
		}
	}
	return true
}

@(private)
key_equal :: #force_inline proc(e: ^Entry, k: Key) -> bool {
	return e.size == k.size && e.scale == k.scale && e.rgba == k.rgba && e.flags == k.flags && e.text == k.text
}

FNV_OFFSET :: u64(14695981039346656037)
FNV_PRIME :: u64(1099511628211)

@(private)
fnv_byte :: #force_inline proc "contextless" (h: u64, b: u8) -> u64 {
	return (h ~ u64(b)) * FNV_PRIME
}

@(private)
fnv_u64 :: proc "contextless" (h0: u64, v: u64) -> u64 {
	h := h0
	for i in 0 ..< 8 {
		h = fnv_byte(h, u8(v >> uint(8 * i)))
	}
	return h
}

@(private)
fnv_u32 :: proc "contextless" (h0: u64, v: u32) -> u64 {
	h := h0
	for i in 0 ..< 4 {
		h = fnv_byte(h, u8(v >> uint(8 * i)))
	}
	return h
}

@(private)
bits64 :: proc "contextless" (v: f64) -> u64 {
	if v == 0 {
		return 0
	}
	return transmute(u64)v
}

@(private)
bits32 :: proc "contextless" (v: f32) -> u32 {
	if v == 0 {
		return 0
	}
	return transmute(u32)v
}

@(private)
fmix64 :: proc "contextless" (k0: u64) -> u64 {
	k := k0
	k ~= k >> 33
	k *= 0xff51afd7ed558ccd
	k ~= k >> 33
	k *= 0xc4ceb9fe1a85ec53
	k ~= k >> 33
	return k
}

// FNV-1a 64 over the little-endian length, the raw text, then the canonical IEEE bits of
// size, RGBA and scales in their native widths, finished with the MurmurHash3 mixer.
key_hash :: proc "contextless" (k: Key) -> u64 {
	h := fnv_u64(FNV_OFFSET, u64(len(k.text)))
	for i in 0 ..< len(k.text) {
		h = fnv_byte(h, k.text[i])
	}
	h = fnv_u64(h, bits64(k.size))
	for v in k.rgba {
		h = fnv_u32(h, bits32(v))
	}
	for v in k.scale {
		h = fnv_u64(h, bits64(v))
	}
	// Only an emphasized key mixes its flags, so plain keys keep their hash.
	if k.flags != {} {
		h = fnv_byte(h, transmute(u8)k.flags)
	}
	return fmix64(h)
}

@(private)
hash_of :: #force_inline proc(c: ^Cache, k: Key) -> u64 {
	when ODIN_TEST {
		if c.hooks.force_hash {
			return c.hooks.hash
		}
	}
	return key_hash(k)
}
