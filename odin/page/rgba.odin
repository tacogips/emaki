package page

// Convert packed premultiplied RGBA8 to straight RGBA8 in place. Supply a row
// or contiguous chunk without padding. Callers own cancellation between chunks.
// A partial final pixel rejects the entire slice before any write.
unpremultiply_rgba8 :: proc "contextless" (pixels: []u8) -> bool {
	if len(pixels) % 4 != 0 {
		return false
	}
	for i := 0; i < len(pixels); i += 4 {
		a := u32(pixels[i + 3])
		if a == 255 {
			continue
		}
		if a == 0 {
			pixels[i], pixels[i + 1], pixels[i + 2] = 0, 0, 0
			continue
		}
		// straightByte in proofs/Verified.lean. The numerator is at most 65152.
		for k in 0 ..< 3 {
			n := 255 * u32(pixels[i + k]) + a / 2
			pixels[i + k] = u8(min(n / a, 255))
		}
	}
	return true
}
