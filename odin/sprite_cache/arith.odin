#+build darwin
package emaki_sprite_cache

// The arithmetic decisions shared by production, the Lean statements and the oracle. Both
// are total, allocation free and never wrap.

// True when one more entry of `charge` bytes fits next to `count` live entries holding
// `retained` bytes. Negative inputs, nonpositive limits and a full count are rejected before
// any subtraction, so `limit - retained` cannot wrap.
fits_budget :: proc(count, capacity, retained, limit, charge: int) -> bool {
	if count < 0 || capacity <= 0 || limit <= 0 || retained < 0 || charge < 0 {
		return false
	}
	if count >= capacity || retained > limit {
		return false
	}
	return charge <= limit - retained
}

// Bytes of a bitmap whose rows are `stride` bytes apart, when `pixel_len` bytes exist.
// Rejects negative input, positive width with zero stride and every shape whose product or
// requirement cannot be represented. Zero stride or height retains zero bytes.
checked_pixel_bytes :: proc(width, height, stride, pixel_len: int) -> (int, bool) {
	if width < 0 || height < 0 || stride < 0 || pixel_len < 0 {
		return 0, false
	}
	if width > 0 && stride == 0 {
		return 0, false
	}
	if stride == 0 || height == 0 {
		return 0, true
	}
	if width <= 0 || width > max(int) / 4 {
		return 0, false
	}
	if stride < width * 4 {
		return 0, false
	}
	if height > max(int) / stride || height > pixel_len / stride {
		return 0, false
	}
	return stride * height, true
}
