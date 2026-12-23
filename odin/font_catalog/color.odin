package font_catalog

// Straight RGBA validation and a pure HSLA projection for the GPUI boundary
// (color.rs to_hsla). See color-contract.md for the numerical contract. Bit
// equivalence with GPUI's Into<Hsla> is not claimed.

// Rgba is straight (not premultiplied) and normalized to [0, 1].
Rgba :: [4]f32

// Hsla has hue in [0, 1) and saturation, lightness and alpha in [0, 1].
Hsla :: [4]f32

// validate_color rejects NaN, infinities and channels outside [0, 1].
validate_color :: proc "contextless" (color: Rgba) -> Status {
	for channel in color {
		if !(channel >= 0 && channel <= 1) {
			return .Invalid_Color
		}
	}
	return .Ok
}

// to_hsla converts with widened intermediates and preserves alpha exactly.
// The original RGBA stays authoritative for painting, including RGB at zero
// alpha. Invalid input is rejected.
to_hsla :: proc "contextless" (color: Rgba) -> (out: Hsla, status: Status) {
	if st := validate_color(color); st != .Ok {
		return {}, st
	}
	r, g, b := f64(color[0]), f64(color[1]), f64(color[2])
	top := max(r, g, b)
	bottom := min(r, g, b)
	delta := top - bottom
	lightness := (top + bottom) / 2
	if delta == 0 {
		return Hsla{0, 0, f32(lightness), color[3]}, .Ok
	}
	// Piecewise denominator of S = delta / D. Neither branch cancels a tiny
	// channel against one, so D >= delta > 0 for every chromatic input.
	denominator: f64
	if top + bottom <= 1 {
		denominator = top + bottom
	} else {
		denominator = (1 - top) + (1 - bottom)
		lightness = 1 - denominator / 2
	}
	saturation := delta / denominator
	sector: f64
	switch {
	case r == top:
		sector = (g - b) / delta
	case g == top:
		sector = 2 + (b - r) / delta
	case:
		sector = 4 + (r - g) / delta
	}
	hue := sector / 6
	if hue < 0 {
		hue += 1
	}
	// Narrow first because a hue just below one can round to one in f32.
	h := f32(hue)
	if h >= 1 || h < 0 {
		h = 0
	}
	s := clamp(f32(saturation), 0, 1)
	return Hsla{h, s, f32(lightness), color[3]}, .Ok
}
